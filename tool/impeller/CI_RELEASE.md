# Android distribution engine

The Android job in `.github/workflows/desktop-builds.yml` builds the
`gaussian-overwrite-unorm-four` Release ARM64 engine from the pinned
Flutter 3.47.9 source (framework `c197ca5199e9ee5661e865596c9c07294dfab51c`,
engine artifact revision `89c39edfdfae2949f6806e4a315c0c08522238b7`).
Only the release stack's required source patches are distributed here;
other locally investigated variants are not part of the release.

The native build is isolated and cached under the exact source-patch,
toolchain and variant identity. The app build replaces only the ARM64
Flutter Maven dependency through `create_engine_maven.py`. ARMv7 and
x86_64 retain the pinned official engines, and Universal ARM includes
both ARM architectures. The verifier checks the actual native ELF
payloads in every signed APK, not only the Gradle dependency graph.

## Distribution compatibility

The original `com.bstream.bstream_music` application ID and the four
existing `BSTREAM_ANDROID_*` signing secrets are unchanged.
The public v1.2.9 APK and the verified 1.3.1 Actions APK set establish
the certificate SHA-256 trust anchor. Release builds stop before APK
artifact upload if the signature, version, ABI or native engine
verification fails. The build never creates signing keys.

All Android APKs use a single versionCode = numeric pubspec build
number + 4000, rather than individually adding Flutter split-ABI
offsets. With build number 132 this produces 4132, greater than the
highest previously distributed code (4131). Increase the pubspec build
number for every subsequent distribution. The latest published release
is also checked against the candidate.

Before uploading the APKs, CI checks an actual x86_64 in-place upgrade
in a disposable Google APIs emulator, comparing UID, first-install time
and a synthetic app-private sentinel. This tests Android installation
and data continuity without pretending to benchmark ARM64 performance.
Release verification JSON receipts are uploaded separately. No GitHub
Release or tag is created automatically.
