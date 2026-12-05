import base64
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import warnings
from zipfile import ZipFile

import verify_release_apk as verify


def elf(abi, payload=b"data"):
    cls, machine = verify.ELF_ABIS[abi]
    data = bytearray(64)
    data[:7] = bytes([0x7F, ord("E"), ord("L"), ord("F"), cls, 1, 1])
    data[16:18] = (3).to_bytes(2, "little")
    data[18:20] = machine.to_bytes(2, "little")
    return bytes(data) + payload


def pem(data):
    return "\n".join(("-----BEGIN CERTIFICATE-----", base64.b64encode(data).decode(), "-----END CERTIFICATE-----"))


class MetadataTests(unittest.TestCase):
    def test_impeller_backend_requires_exact_application_metadata(self):
        head = "E: manifest\n  E: application (line=1)\n"
        entry = (
            "    E: meta-data (line=2)\n"
            '      A: http://schemas.android.com/apk/res/android:name(0x01010003)="io.flutter.embedding.android.ImpellerBackend" (Raw: "io.flutter.embedding.android.ImpellerBackend")\n'
            '      A: android:value(0x01010024)="opengles" (Raw: "opengles")\n'
        )
        self.assertEqual(verify.verify_impeller_backend(head + entry, "opengles"), "opengles")
        for invalid in (
            head, head + entry + entry, head + entry.replace("opengles", "vulkan"),
            head + "    E: activity\n" + "\n".join("  " + line for line in entry.splitlines()),
            head + entry.replace('"opengles" (Raw: "opengles")', "@0x7f010001"),
        ):
            with self.subTest(invalid=invalid), self.assertRaises(verify.VerificationError):
                verify.verify_impeller_backend(invalid, "opengles")

    def test_automatic_impeller_policy_requires_absence_of_overrides(self):
        head = "E: manifest\n  E: application (line=1)\n"
        other = (
            "    E: meta-data (line=2)\n"
            '      A: android:name(0x01010003)="unrelated.setting"\n'
            '      A: android:value(0x01010024)="on"\n'
        )
        preference = other.replace("unrelated.setting", "io.flutter.embedding.android.ImpellerBackend")
        enable = other.replace("unrelated.setting", "io.flutter.embedding.android.EnableImpeller")
        self.assertEqual(verify.verify_impeller_backend(head + other, "auto"), "auto")
        for invalid in (
            "", "E: manifest\n", head + "  E: application\n",
            head + preference.replace('"on"', '"opengles"'),
            head + preference.replace('"on"', '"vulkan"'),
            head + preference.replace('"on"', '"auto"'),
            head + preference.replace('"on"', '@0x7f010001'),
            head + enable.replace('"on"', '(type 0x12)0x0'),
            head + enable.replace('"on"', '(type 0x12)0xffffffff'),
        ):
            with self.subTest(invalid=invalid), self.assertRaises(verify.VerificationError):
                verify.verify_impeller_backend(invalid, "auto")

    def test_badging_valid(self):
        data = verify.parse_badging(
            "package: name='com.example.app' versionCode='2132' versionName='1.3.2' compileSdkVersion='37'\n"
            "native-code: 'armeabi-v7a' 'arm64-v8a'\n"
        )
        self.assertEqual(data["versionCode"], 2132)
        self.assertEqual(data["badgingAbis"], ["arm64-v8a", "armeabi-v7a"])

    def test_badging_refuses_ambiguous_or_debug(self):
        good = "package: name='com.example.app' versionCode='2132' versionName='1.3.2'\n"
        cases = (
            "",
            good + good,
            good.replace("2132", "-1"),
            good.replace("2132", "2147483648"),
            good.rstrip() + " versionCodeMajor='1'\n",
            good.rstrip() + " versionCode='2133'\n",
            good + "application-debuggable\n",
            good + "native-code: 'arm64-v8a' 'arm64-v8a'\n",
            good + "native-code: arm64-v8a\n",
        )
        for case in cases:
            with self.subTest(case=case), self.assertRaises(verify.VerificationError):
                verify.parse_badging(case)

    def test_cert_der_sha_and_exact_single_signer(self):
        cert = b"fake test DER bytes"
        # Parsing unit test only; the production caller verifies with apksigner
        # before accepting any certificate.
        self.assertEqual(verify.verified_certificate_sha256(pem(cert) + "\n" + pem(cert)),
                         hashlib.sha256(cert).hexdigest())
        for text in ("", pem(cert) + "\n" + pem(b"other signer"), pem(cert) + "\n-----BEGIN CERTIFICATE-----"):
            with self.subTest(text=text), self.assertRaises(verify.VerificationError):
                verify.verified_certificate_sha256(text)


class ReleaseVerificationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.candidate = self.folder / "candidate.apk"
        self.old = self.folder / "old.apk"
        self.old.write_bytes(b"predecessor")
        self.arm = self.folder / "libflutter.so"
        self.arm.write_bytes(elf("arm64-v8a", b"custom"))
        self.jar = self.folder / "armeabi_v7a_release.jar"
        with ZipFile(self.jar, "w") as archive:
            archive.writestr("lib/armeabi-v7a/libflutter.so", elf("armeabi-v7a", b"stock"))
        self.abis = {"arm64-v8a", "armeabi-v7a"}
        self.approved = verify.approved_engines(self.abis, self.arm, {}, {"armeabi-v7a": str(self.jar)})
        self.certificate = "a" * 64
        self.current = {
            "package": verify.DEFAULT_PACKAGE,
            "versionCode": 2132,
            "versionName": "1.3.2",
            "badgingAbis": sorted(self.abis),
            "certificateSha256": self.certificate,
        }
        self.previous = {
            "package": verify.DEFAULT_PACKAGE,
            "versionCode": 2131,
            "versionName": "1.3.1",
            "badgingAbis": ["arm64-v8a"],
            "certificateSha256": self.certificate,
        }
        self.write_candidate()

    def write_candidate(self, *, omit=None, changed=None, extra=None):
        entries = {
            "AndroidManifest.xml": b"test",
            "lib/arm64-v8a/libflutter.so": self.arm.read_bytes(),
            "lib/arm64-v8a/libapp.so": elf("arm64-v8a"),
            "lib/armeabi-v7a/libflutter.so": elf("armeabi-v7a", b"stock"),
            "lib/armeabi-v7a/libapp.so": elf("armeabi-v7a"),
        }
        if omit:
            entries.pop(omit)
        if changed:
            entries.update(changed)
        if extra:
            entries.update(extra)
        with ZipFile(self.candidate, "w") as archive:
            for name, data in entries.items():
                archive.writestr(name, data)

    def metadata(self, path, *_):
        data = self.current if path == self.candidate else self.previous
        return {**data, "file": path.name, "apkSha256": verify.sha256_file(path)}

    def verify(self, **kwargs):
        with patch.object(verify, "apk_metadata", self.metadata):
            return verify.verify_release(self.candidate, [self.old], self.abis, self.approved,
                                         Path("aapt2"), Path("apksigner"), **kwargs)

    def test_release_universal_preserves_stock_engine(self):
        receipt = self.verify(expected_version_code=2132, expected_version_name="1.3.2")
        self.assertTrue(receipt["verified"])
        self.assertEqual(receipt["versionCodeIncreaseFromHighestPredecessor"], 1)
        self.assertEqual(receipt["engines"]["arm64-v8a"]["actualSha256"],
                         hashlib.sha256(self.arm.read_bytes()).hexdigest())
        self.assertEqual(receipt["engines"]["armeabi-v7a"]["approved"]["kind"], "trustedEngineJar")

    def test_requires_correct_package_and_signature(self):
        self.current["package"] = "com.other.app"
        with self.assertRaisesRegex(verify.VerificationError, "package"):
            self.verify()
        self.current["package"] = verify.DEFAULT_PACKAGE
        self.previous["certificateSha256"] = "b" * 64
        with self.assertRaisesRegex(verify.VerificationError, "certificate"):
            self.verify()

    def test_requires_strictly_newer_version(self):
        for code in (2130, 2131):
            self.current["versionCode"] = code
            with self.subTest(code=code), self.assertRaisesRegex(verify.VerificationError, "strictly greater"):
                self.verify()

    def test_independent_certificate_and_version_floor(self):
        self.assertEqual(self.verify(expected_cert_sha256=self.certificate.upper(),
                                     minimum_previous_version_code=2131)["versionCodeIncreaseFromFloor"], 1)
        with self.assertRaisesRegex(verify.VerificationError, "independent release anchor"):
            self.verify(expected_cert_sha256="f" * 64)
        with self.assertRaisesRegex(verify.VerificationError, "previous-versionCode floor"):
            self.verify(minimum_previous_version_code=2132)

    def test_expired_predecessor_allowed_only_with_two_independent_anchors(self):
        def anchor_verify(**kwargs):
            with patch.object(verify, "apk_metadata", self.metadata):
                return verify.verify_release(self.candidate, [], self.abis, self.approved,
                                             Path("aapt2"), Path("apksigner"), **kwargs)
        for options in ({}, {"expected_cert_sha256": self.certificate}, {"minimum_previous_version_code": 2131}):
            with self.subTest(options=options), self.assertRaisesRegex(verify.VerificationError, "both independent"):
                anchor_verify(**options)
        receipt = anchor_verify(expected_cert_sha256=self.certificate, minimum_previous_version_code=2131)
        self.assertEqual(receipt["previous"], [])
        self.assertIsNone(receipt["versionCodeIncreaseFromHighestPredecessor"])
        self.assertEqual(receipt["versionCodeIncreaseFromFloor"], 1)

    def test_requires_expected_version_and_abi(self):
        with self.assertRaisesRegex(verify.VerificationError, "versionCode"):
            self.verify(expected_version_code=2133)
        with self.assertRaisesRegex(verify.VerificationError, "versionName"):
            self.verify(expected_version_name="1.3.3")
        self.current["badgingAbis"] = ["arm64-v8a"]
        with self.assertRaisesRegex(verify.VerificationError, "AAPT2 ABI"):
            self.verify()

    def test_preferred_backend_is_checked_in_final_apk(self):
        tree = (
            "E: manifest\n  E: application\n    E: meta-data\n"
            '      A: android:name(0x01010003)="io.flutter.embedding.android.ImpellerBackend"\n'
            '      A: android:value(0x01010024)="opengles"\n'
        )
        with patch.object(verify, "run_tool", return_value=tree) as run:
            receipt = self.verify(expected_impeller_backend="opengles")
            self.assertEqual(receipt["candidate"]["impellerBackendPreference"], "opengles")
            run.assert_called_once_with(Path("aapt2"), "dump", "xmltree", "--file",
                                        "AndroidManifest.xml", self.candidate)
            with self.assertRaises(verify.VerificationError):
                self.verify(expected_impeller_backend="vulkan")

    def test_automatic_backend_is_checked_in_final_apk(self):
        tree = "E: manifest\n  E: application\n"
        with patch.object(verify, "run_tool", return_value=tree) as run:
            receipt = self.verify(expected_impeller_backend="auto")
            self.assertEqual(receipt["candidate"]["impellerBackendPreference"], "auto")
            run.assert_called_once_with(Path("aapt2"), "dump", "xmltree", "--file",
                                        "AndroidManifest.xml", self.candidate)
        override = (
            "    E: meta-data\n"
            '      A: android:name(0x01010003)="io.flutter.embedding.android.ImpellerBackend"\n'
            '      A: android:value(0x01010024)="vulkan"\n'
        )
        with patch.object(verify, "run_tool", return_value=tree + override):
            with self.assertRaisesRegex(verify.VerificationError, "automatic Impeller backend"):
                self.verify(expected_impeller_backend="auto")

    def test_requires_correct_engines_for_all_abis(self):
        for abi in self.abis:
            self.write_candidate(changed={f"lib/{abi}/libflutter.so": elf(abi, b"wrong engine")})
            with self.subTest(abi=abi), self.assertRaisesRegex(verify.VerificationError, f"approved {abi} engine"):
                self.verify()

    def test_requires_aot_library_and_elf_architecture(self):
        self.write_candidate(omit="lib/armeabi-v7a/libapp.so")
        with self.assertRaisesRegex(verify.VerificationError, "Missing engine or Dart AOT"):
            self.verify()
        self.write_candidate(changed={"lib/arm64-v8a/libflutter.so": elf("x86_64")})
        with self.assertRaisesRegex(verify.VerificationError, "not a little-endian shared ELF"):
            self.verify()

    def test_refuses_extra_abi_or_lab_layer(self):
        self.write_candidate(extra={"lib/x86_64/libflutter.so": elf("x86_64")})
        with self.assertRaisesRegex(verify.VerificationError, "native ABIs differ"):
            self.verify()
        self.write_candidate(extra={"lib/arm64-v8a/libVkLayer_impeller_architecture.so": elf("arm64-v8a")})
        with self.assertRaisesRegex(verify.VerificationError, "lab-only Vulkan layer"):
            self.verify()

    def test_refuses_duplicate_native_entry(self):
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with ZipFile(self.candidate, "a") as archive:
                archive.writestr("lib/arm64-v8a/libflutter.so", elf("arm64-v8a"))
        with self.assertRaisesRegex(verify.VerificationError, "duplicate ZIP entry"):
            self.verify()

    def test_requires_each_approved_engine_once(self):
        with self.assertRaisesRegex(verify.VerificationError, "Missing approved"):
            verify.approved_engines(self.abis, self.arm, {}, {})
        with self.assertRaisesRegex(verify.VerificationError, "duplicate approved"):
            verify.approved_engines(self.abis, self.arm, {"arm64-v8a": "a" * 64}, {})
        with self.assertRaisesRegex(verify.VerificationError, "64 hex"):
            verify.approved_engines(self.abis, self.arm, {"armeabi-v7a": "not-a-hash"}, {})

    def test_cli_preserves_input_if_receipt_path_overlaps(self):
        original = self.candidate.read_bytes()
        args = ["--candidate", str(self.candidate), "--previous", str(self.old),
                "--abis", "arm64-v8a,armeabi-v7a", "--arm64-library", str(self.arm),
                "--engine-jar", f"armeabi-v7a={self.jar}", "--aapt2", "aapt2",
                "--apksigner", "apksigner", "--output", str(self.candidate)]
        with patch("builtins.print"):
            self.assertEqual(verify.main(args), 1)
        self.assertEqual(self.candidate.read_bytes(), original)

    def test_cli_failure_receipt_replaces_stale_success(self):
        receipt = self.folder / "identity.json"
        receipt.write_text('{"verified": true}', encoding="utf-8")
        args = ["--candidate", str(self.candidate), "--previous", str(self.old),
                "--abis", "arm64-v8a,armeabi-v7a", "--arm64-library", str(self.arm),
                "--aapt2", "aapt2", "--apksigner", "apksigner", "--output", str(receipt)]
        with patch("builtins.print"):
            self.assertEqual(verify.main(args), 1)
        self.assertFalse(json.loads(receipt.read_text())["verified"])


if __name__ == "__main__":
    unittest.main()
