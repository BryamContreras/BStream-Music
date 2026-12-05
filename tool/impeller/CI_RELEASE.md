# Android distribution engine

The Android job in `.github/workflows/desktop-builds.yml` consumes the
published [Flutter 3.47.9-custom.1 Android Release](https://github.com/BryamContreras/flutter/releases/tag/v3.47.9-custom.1),
commit `493313b446d90dc1ed8c35331d1f444ecdac09b0`. It preserves
`gaussian-overwrite-unorm-four` and the Release backend selector.
The Flutter framework and Dart SDK remain official and pinned to Flutter
3.47.9 (framework `c197ca5199e9ee5661e865596c9c07294dfab51c`,
engine artifact revision `89c39edfdfae2949f6806e4a315c0c08522238b7`,
Dart 3.13.7).

CI verifies the archive against a pinned SHA-256, checks all package files
and the manifest, and passes the extracted release path to
`android/custom-engine.gradle` for the Android project only. This adapts
the published init script's rules without registering repositories in
Flutter's included Gradle tooling build. It substitutes the exact Release embedding and native
engines for **all three ABIs**: ARMv7, ARM64, x86_64. Universal ARM includes
both custom ARM engines. The APK verifier compares the actual native ELF
payload against the approved Release JAR for each ABI and checks the
application-level Impeller backend metadata in the merged APK manifest.
It fails closed if any ABI uses a different engine. No native engine
rebuild is needed on every Actions run.

The app manifest leaves `io.flutter.embedding.android.ImpellerBackend` and
`io.flutter.embedding.android.EnableImpeller` unset. The pinned custom engine
therefore applies its own normal backend and compatibility selection instead
of preferring OpenGL ES or forcing Vulkan. CI verifies that automatic policy
in every merged APK manifest. Debug/Profile
continue using the pinned official SDK artifacts; desktop and iOS builds
are unaffected.

## Distribution compatibility

The original `com.bstream.bstream_music` application ID and the four
existing `BSTREAM_ANDROID_*` signing secrets are unchanged.
The public v1.2.9 APK plus the verified 1.3.1 Actions APKs establish
the certificate SHA-256 trust anchor. Release builds stop before APK
artifact upload if signature, version, ABI, engine bytes or automatic backend
policy verification fails. The build never creates signing keys.

All Android APKs use a single versionCode = numeric pubspec build
number + 4000, rather than individually adding Flutter split-ABI
offsets. With build number 133 this produces 4133, greater than the
highest previously distributed code (4132). Increase the pubspec
build number for every subsequent distribution. The latest published
release and retained CI predecessors are also checked against the candidate.

Before uploading the APKs, CI checks an actual x86_64 in-place upgrade
in a disposable Google APIs emulator, comparing UID, first-install time
and a synthetic app-private sentinel. This tests Android installation
and data continuity without pretending to benchmark ARM64 performance.
Release verification JSON receipts are uploaded separately. No GitHub
Release or tag is created automatically.
