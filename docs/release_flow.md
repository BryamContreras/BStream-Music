# Build & Release Flow

This document describes the end-to-end build, verification, packaging, and GitHub Release pipeline for **PMusic / BStream Music**.

## Pipeline Architecture

```mermaid
flowchart TD
    A["Push tag vX.Y.Z or Manual Dispatch"] --> B["metadata: Validate pubspec.yaml & Tag"]
    A --> C["quality: Format, Analyze, Flutter Tests, C11 DSP, Overlay Smoke, Android Unit Tests"]
    B --> D["Android APKs (ARMv7, ARMv8, x86_64, Universal ARM)"]
    C --> D
    B --> E["iOS Unsigned IPA (arm64 + NowPlayingWidget)"]
    C --> E
    B --> F["Windows x64 Installer (Inno Setup + VC++ Runtime)"]
    C --> F
    B --> G["Linux x64 Packages (.deb & .rpm)"]
    C --> G
    B --> H["macOS Installers (arm64 & x64 .pkg)"]
    C --> H
    D --> I["release: Download Artifacts, Generate SHA256SUMS.txt, Extract CHANGELOG.md"]
    E --> I
    F --> I
    G --> I
    H --> I
    I --> J["Publish GitHub Release vX.Y.Z"]
```

## Build Requirements & Platform Outputs

| Platform | Runner | Output Artifacts |
| --- | --- | --- |
| Android | `ubuntu-latest` | `BStream-Music-<ver>-Android-Universal-ARM.apk`, `armeabi-v7a.apk`, `arm64-v8a.apk`, `x86_64.apk` |
| iOS | `macos-26` | `BStream-Music-<ver>-iOS-unsigned.ipa` |
| Windows | `windows-2022` | `BStream-Music-<ver>-Windows-x64-Setup.exe` |
| Linux | `ubuntu-22.04` | `BStream-Music-<ver>-linux-amd64.deb`, `BStream-Music-<ver>-linux-x86_64.rpm` |
| macOS | `macos-26` / `macos-26-intel` | `BStream-Music-<ver>-macOS-arm64.pkg`, `BStream-Music-<ver>-macOS-x64.pkg` |
| Integrity | `ubuntu-latest` | `SHA256SUMS.txt` |

## Android Release Signing

The workflow checks for the following repository secrets:

- `BSTREAM_ANDROID_KEYSTORE_BASE64`
- `BSTREAM_ANDROID_STORE_PASSWORD`
- `BSTREAM_ANDROID_KEY_ALIAS`
- `BSTREAM_ANDROID_KEY_PASSWORD`

When all four secrets are configured, APKs are signed with the production upload keystore. If secrets are not yet configured on a fork, the Android job automatically generates an ephemeral CI signing keystore so release APKs still build, pass `apksigner verify`, and attach to the release (note that upgrading across builds signed with different ephemeral keys requires reinstalling).

## How to Cut a Release

1. Ensure versions match across:
   - `pubspec.yaml` (`version: X.Y.Z+NNN`)
   - `lib/core/constants/app_constants.dart` (`AppConstants.appVersion`)
   - `packaging/windows/BStreamMusic.iss` (`#define MyAppVersion`)
   - `README.md` & `CHANGELOG.md`
2. Run the local pre-release quality gate:
   ```bash
   bash tool/release_flow.sh check
   ```
3. Push a matching tag to trigger the cross-platform build and automatic GitHub Release publication:
   ```bash
   bash tool/release_flow.sh release
   ```
   Or dispatch a manual release build from GitHub Actions (`publish_release=true`):
   ```bash
   bash tool/release_flow.sh release --dispatch
   ```
