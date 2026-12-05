"""Fail-closed verification of one signed Android distribution APK.

Previous APKs must be trusted published predecessors for this variant's upgrade
path. Engine references must come from the approved candidate ARM64 binary or
a pinned Flutter Release JAR/digest for that ABI. APKs can contain
AGP-stripped libraries even when the corresponding official JAR is unstripped;
in that case provide the independently verified stripped SHA-256 digest with
`--official-engine`. This verifier does not download, sign, install, or modify
any APK.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile


DEFAULT_PACKAGE = "com.bstream.bstream_music"
ELF_ABIS = {
    # EI_CLASS and e_machine (little endian).
    "armeabi-v7a": (1, 40),
    "arm64-v8a": (2, 183),
    "x86": (1, 3),
    "x86_64": (2, 62),
}
SHA256 = re.compile(r"[0-9a-fA-F]{64}\Z")
NATIVE_ENTRY = re.compile(r"lib/([^/]+)/([^/]+\.so)\Z")
CERT_PEM = re.compile(
    r"-----BEGIN CERTIFICATE-----\s+[A-Za-z0-9+/=\s]+?-----END CERTIFICATE-----"
)


class VerificationError(RuntimeError):
    """An input or a compatibility assertion could not be verified."""


def require(condition, message):
    if not condition:
        raise VerificationError(message)


def sha256_file(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def digest_text(value):
    require(bool(SHA256.fullmatch(value)), "SHA-256 must contain 64 hex digits")
    return value.lower()


def run_tool(*args):
    result = subprocess.run(
        [str(arg) for arg in args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    detail = (result.stderr.strip() or result.stdout.strip())[-2000:]
    require(result.returncode == 0, f"{Path(args[0]).name} {args[1]} failed ({result.returncode}): {detail}")
    return result.stdout


def parse_badging(text):
    packages = re.findall(r"^package:\s*(.*)$", text, re.MULTILINE)
    require(len(packages) == 1, "Expected a single aapt2 package record")
    attributes = re.findall(r"([A-Za-z][A-Za-z0-9_]*)='([^']*)'", packages[0])
    require(len(attributes) == len(dict(attributes)), "Ambiguous package metadata")
    attrs = dict(attributes)
    require(all(key in attrs for key in ("name", "versionCode", "versionName")), "Missing package metadata")
    require(bool(attrs["name"]) and bool(attrs["versionName"]), "Empty package/version name")
    require(bool(re.fullmatch(r"[0-9]+", attrs["versionCode"])), "Invalid versionCode")
    code = int(attrs["versionCode"])
    # This application's distribution scheme uses ordinary signed-32-bit
    # manifest version codes. Do not silently compare just the low word.
    require(0 < code <= 2_147_483_647 and attrs.get("versionCodeMajor", "0") == "0",
            "Unsupported versionCode or nonzero versionCodeMajor")
    native_records = re.findall(r"^native-code:\s*(.*)$", text, re.MULTILINE)
    require(len(native_records) <= 1, "Ambiguous aapt2 native-code metadata")
    native = []
    if native_records:
        body = native_records[0]
        native = re.findall(r"'([^']+)'", body)
        require(not re.sub(r"'[^']+'", "", body).strip(), "Malformed aapt2 native-code metadata")
        require(len(native) == len(set(native)), "Duplicate ABI in aapt2 metadata")
    require(not re.search(r"^application-debuggable(?:\s|$)", text, re.MULTILINE),
            "Release APK is debuggable")
    return {
        "package": attrs["name"],
        "versionCode": code,
        "versionName": attrs["versionName"],
        "badgingAbis": sorted(native),
    }


def verified_certificate_sha256(text):
    """Hash apksigner-verified X.509 DER, not display-dependent text labels."""
    pems = CERT_PEM.findall(text)
    require(
        pems and len(pems) == text.count("-----BEGIN CERTIFICATE-----")
        and len(pems) == text.count("-----END CERTIFICATE-----"),
        "Missing or malformed apksigner certificate PEM",
    )
    try:
        digests = {
            hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
            for pem in pems
        }
    except (ValueError, ssl.SSLError) as error:
        raise VerificationError("Cannot decode verified signing certificate") from error
    # Repeated certificates for platform ranges are fine; different current
    # signers/lineages are intentionally rejected for this exact-cert policy.
    require(len(digests) == 1, "Expected one distinct verified signing certificate")
    return next(iter(digests))


def apk_metadata(path, aapt2, apksigner):
    data = parse_badging(run_tool(aapt2, "dump", "badging", path))
    data["certificateSha256"] = verified_certificate_sha256(
        run_tool(apksigner, "verify", "--print-certs-pem", path)
    )
    data["apkSha256"] = sha256_file(path)
    data["file"] = path.name
    return data


def verify_impeller_backend(text, expected):
    """Verify an explicit preference or require the engine's default policy."""
    elements = []
    stack = []
    for line in text.splitlines():
        element = re.match(r"^(\s*)E: ([\w.-]+)(?:\s|$)", line)
        if element:
            indent, name = len(element[1]), element[2]
            while stack and stack[-1]["indent"] >= indent:
                stack.pop()
            node = {"indent": indent, "name": name,
                    "parent": stack[-1] if stack else None, "attrs": {}}
            elements.append(node)
            stack.append(node)
            continue
        attr = re.match(
            r'^\s*A: (?:http://schemas\.android\.com/apk/res/android:|android:)'
            r'(name|value)\(0x[0-9a-fA-F]+\)="([^"]*)"(?:\s|$)', line
        )
        if attr and stack and stack[-1]["name"] == "meta-data":
            attrs = stack[-1]["attrs"]
            require(attr[1] not in attrs, "Duplicate Android meta-data attribute")
            attrs[attr[1]] = attr[2]
    applications = [
        node for node in elements if node["name"] == "application"
        and node["parent"] is not None and node["parent"]["name"] == "manifest"
    ]
    require(len(applications) == 1, "Expected one Android manifest application")
    metadata = [
        node["attrs"] for node in elements
        if node["name"] == "meta-data"
        and node["parent"] is applications[0]
    ]
    matches = [attrs.get("value") for attrs in metadata
               if attrs.get("name") == "io.flutter.embedding.android.ImpellerBackend"]
    if expected == "auto":
        require(not matches, f"Expected automatic Impeller backend (no preference); got {matches}")
        require(not any(attrs.get("name") == "io.flutter.embedding.android.EnableImpeller"
                        for attrs in metadata),
                "Expected automatic engine policy (no EnableImpeller override)")
        return "auto"
    require(matches == [expected],
            f"Expected one application-level ImpellerBackend={expected}; got {matches}")
    return expected


def checked_zip_names(archive):
    names = archive.namelist()
    require(len(names) == len(set(names)), "Archive contains duplicate ZIP entry names")
    return set(names)


def validate_elf_header(header, abi, name):
    elf_class, machine = ELF_ABIS[abi]
    require(
        len(header) >= 20 and header[:4] == b"\x7fELF"
        and header[4] == elf_class and header[5] == 1
        and int.from_bytes(header[16:18], "little") == 3
        and int.from_bytes(header[18:20], "little") == machine,
        f"{name} is not a little-endian shared ELF for {abi}",
    )


def engine_digest(stream, abi, name):
    header = stream.read(64)
    validate_elf_header(header, abi, name)
    digest = hashlib.sha256(header)
    while chunk := stream.read(1024 * 1024):
        digest.update(chunk)
    return digest.hexdigest()


def approved_library(path, abi):
    with path.open("rb") as stream:
        digest = engine_digest(stream, abi, path.name)
    return {"kind": "approvedLibrary", "file": path.name, "sha256": digest}


def approved_engine_jar(path, abi):
    entry = f"lib/{abi}/libflutter.so"
    with ZipFile(path) as archive:
        names = checked_zip_names(archive)
        require(entry in names, f"Approved engine JAR does not contain {entry}")
        with archive.open(entry) as stream:
            digest = engine_digest(stream, abi, entry)
    return {
        "kind": "trustedEngineJar",
        "file": path.name,
        "jarSha256": sha256_file(path),
        "sha256": digest,
    }


def apk_native_engines(path, expected_abis):
    with ZipFile(path) as archive:
        names = checked_zip_names(archive)
        native = {name: NATIVE_ENTRY.fullmatch(name) for name in names}
        require(
            not any(name.startswith("lib/") and name.endswith(".so") and match is None
                    for name, match in native.items()),
            "Unexpected native library entry layout",
        )
        abis = {match[1] for match in native.values() if match}
        require(abis == expected_abis,
                f"APK native ABIs differ: expected {sorted(expected_abis)}, got {sorted(abis)}")
        require(not any(re.match(r"lib/[^/]+/libVkLayer_(?:bstream|impeller)", n, re.I) for n in names),
                "APK contains a lab-only Vulkan layer")
        engines = {}
        for abi in sorted(abis):
            entry = f"lib/{abi}/libflutter.so"
            aot = f"lib/{abi}/libapp.so"
            require(entry in names and aot in names, f"Missing engine or Dart AOT for {abi}")
            with archive.open(entry) as stream:
                engine_sha = engine_digest(stream, abi, entry)
            with archive.open(aot) as stream:
                validate_elf_header(stream.read(64), abi, aot)
            engines[abi] = engine_sha
    return engines


def parse_assignments(values, option):
    out = {}
    for value in values:
        abi, sep, item = value.partition("=")
        require(sep and abi in ELF_ABIS and bool(item), f"{option} requires ABI=VALUE")
        require(abi not in out, f"Duplicate {option} reference for {abi}")
        out[abi] = item
    return out


def approved_engines(abis, arm64_library, official_hashes, engine_jars):
    require(bool(abis) and abis <= ELF_ABIS.keys(), "Expected ABI list is empty or unsupported")
    result = {}
    if arm64_library is not None:
        require("arm64-v8a" in abis, "ARM64 library supplied for an APK without ARM64")
        result["arm64-v8a"] = approved_library(arm64_library, "arm64-v8a")
    for abi, digest in official_hashes.items():
        require(abi in abis and abi not in result, f"Unexpected/duplicate approved engine for {abi}")
        result[abi] = {"kind": "trustedOfficialDigest", "sha256": digest_text(digest)}
    for abi, jar in engine_jars.items():
        require(abi in abis and abi not in result, f"Unexpected/duplicate approved engine for {abi}")
        result[abi] = approved_engine_jar(Path(jar), abi)
    require(result.keys() == abis, f"Missing approved native engine reference for {sorted(abis - result.keys())}")
    return result


def verify_release(candidate, previous, abis, approved, aapt2, apksigner,
                   expected_package=DEFAULT_PACKAGE, expected_version_code=None,
                   expected_version_name=None, expected_cert_sha256=None,
                   minimum_previous_version_code=None, expected_impeller_backend=None):
    if expected_cert_sha256 is not None:
        expected_cert_sha256 = digest_text(expected_cert_sha256)
    if minimum_previous_version_code is not None:
        require(0 < minimum_previous_version_code < 2_147_483_647, "Invalid previous versionCode floor")
    require(bool(previous) or (expected_cert_sha256 is not None and minimum_previous_version_code is not None),
            "Provide trusted previous APKs or both independent certificate and previous-versionCode anchors")
    require(len({p.resolve() for p in previous}) == len(previous), "Duplicate predecessor APK")
    require(candidate.resolve() not in {p.resolve() for p in previous}, "Candidate is also a predecessor")
    require(set(approved) == abis and bool(abis), "Native engine approval set differs from requested ABIs")
    current = apk_metadata(candidate, aapt2, apksigner)
    prior = [apk_metadata(path, aapt2, apksigner) for path in previous]
    require(current["package"] == expected_package, "Unexpected candidate package ID")
    require(all(old["package"] == expected_package for old in prior), "Previous APK package ID differs")
    require(all(old["certificateSha256"] == current["certificateSha256"] for old in prior),
            "Signing certificate SHA-256 differs from a published predecessor")
    if expected_cert_sha256 is not None:
        require(current["certificateSha256"] == expected_cert_sha256,
                "Signing certificate SHA-256 differs from independent release anchor")
    require(all(current["versionCode"] > old["versionCode"] for old in prior),
            "Candidate versionCode must be strictly greater than each supplied predecessor")
    if minimum_previous_version_code is not None:
        require(current["versionCode"] > minimum_previous_version_code,
                "Candidate versionCode must be strictly greater than the previous-versionCode floor")
    if expected_version_code is not None:
        require(current["versionCode"] == expected_version_code, "Unexpected candidate versionCode")
    if expected_version_name is not None:
        require(current["versionName"] == expected_version_name, "Unexpected candidate versionName")
    require(set(current["badgingAbis"]) == abis, "AAPT2 ABI set differs from expected ABI set")
    engines = apk_native_engines(candidate, abis)
    for abi, digest in engines.items():
        require(digest == approved[abi]["sha256"], f"libflutter.so SHA-256 differs from approved {abi} engine")
    if expected_impeller_backend is not None:
        current["impellerBackendPreference"] = verify_impeller_backend(
            run_tool(aapt2, "dump", "xmltree", "--file", "AndroidManifest.xml", candidate),
            expected_impeller_backend,
        )
    predecessor_max = max((old["versionCode"] for old in prior), default=None)
    floor = max(value for value in (predecessor_max, minimum_previous_version_code) if value is not None)
    return {
        "verified": True,
        "candidate": current,
        "previous": prior,
        "abis": sorted(abis),
        "engines": {
            abi: {"actualSha256": engines[abi], "approved": approved[abi]}
            for abi in sorted(abis)
        },
        "versionCodeIncreaseFromHighestPredecessor": current["versionCode"] - predecessor_max if predecessor_max is not None else None,
        "minimumPreviousVersionCode": minimum_previous_version_code,
        "effectivePreviousVersionCodeFloor": floor,
        "versionCodeIncreaseFromFloor": current["versionCode"] - floor,
        "expectedCertificateSha256": expected_cert_sha256,
        "certificatePolicy": "exact apksigner-verified certificate SHA-256",
        "scope": (
            "Signed package ID, strictly increasing manifest versionCode for supplied "
            "upgrade paths and independent prior-code floor, exact certificate, ABI set, Flutter engine and Dart AOT "
            "ELF presence. Each libflutter.so must match its separately trusted "
            "reference byte-for-byte. Does not verify installation, runtime behavior, "
            "or sameness of app/plugin payload across different app releases."
        ),
    }


def write_receipt(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        try:
            json.dump(value, stream, indent=2)
            stream.write("\n")
        except Exception:
            stream.close()
            temporary.unlink(missing_ok=True)
            raise
    try:
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--previous", type=Path, action="append", nargs="+", default=[],
                        help="Relevant trusted published predecessor APK(s); repeatable. Otherwise both independent anchors required.")
    parser.add_argument("--abis", nargs="+", required=True, help="Exact APK ABI set (space or comma separated)")
    parser.add_argument("--arm64-library", type=Path, help="Approved custom ARM64 libflutter.so")
    parser.add_argument("--official-engine", action="append", default=[], metavar="ABI=SHA256",
                        help="Trusted stock libflutter.so digest for an ABI; repeatable")
    parser.add_argument("--engine-jar", action="append", default=[], metavar="ABI=PATH",
                        help="Trusted pinned Flutter Release engine JAR for an ABI; repeatable")
    parser.add_argument("--aapt2", type=Path, required=True)
    parser.add_argument("--apksigner", type=Path, required=True)
    parser.add_argument("--expected-package", default=DEFAULT_PACKAGE)
    parser.add_argument("--expected-version-code", type=int)
    parser.add_argument("--expected-version-name")
    parser.add_argument("--expected-cert-sha256", help="Independent trusted release signing certificate DER SHA-256")
    parser.add_argument("--minimum-previous-version-code", type=int,
                        help="Require a version code strictly greater than this historical release floor")
    parser.add_argument("--expected-impeller-backend", choices=("auto", "opengles", "vulkan"),
                        help="Require automatic engine policy or an exact application-level Impeller backend preference")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    safe_receipt = False
    try:
        previous = [path for group in args.previous for path in group]
        abis = [abi.strip() for group in args.abis for abi in group.split(",")]
        require(len(abis) == len(set(abis)) and all(abi in ELF_ABIS for abi in abis), "Invalid or duplicate expected ABI")
        hashes = parse_assignments(args.official_engine, "--official-engine")
        jars = parse_assignments(args.engine_jar, "--engine-jar")
        inputs = [args.candidate, *previous, args.aapt2, args.apksigner, *(Path(p) for p in jars.values())]
        if args.arm64_library is not None:
            inputs.append(args.arm64_library)
        require(args.output.resolve() not in {p.resolve() for p in inputs}, "Receipt path overlaps a verification input")
        safe_receipt = True
        approved = approved_engines(set(abis), args.arm64_library, hashes, jars)
        receipt = verify_release(args.candidate, previous, set(abis), approved, args.aapt2, args.apksigner,
                                 args.expected_package, args.expected_version_code, args.expected_version_name,
                                 args.expected_cert_sha256, args.minimum_previous_version_code,
                                 args.expected_impeller_backend)
        write_receipt(args.output, receipt)
    except (VerificationError, OSError, BadZipFile, ValueError, subprocess.SubprocessError) as error:
        if safe_receipt:
            try:
                write_receipt(args.output, {"verified": False, "error": str(error)})
            except OSError:
                pass
        print(f"APK verification failed: {error}", file=sys.stderr)
        return 1
    print(json.dumps(receipt, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
