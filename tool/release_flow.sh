#!/usr/bin/env bash
set -euo pipefail

# Unified local verification, tagging, and GitHub Release flow for PMusic / BStream Music.
# Usage:
#   tool/release_flow.sh check
#   tool/release_flow.sh notes [version]
#   tool/release_flow.sh tag [--push]
#   tool/release_flow.sh release [--draft] [--prerelease] [--dispatch]

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

read_pubspec_version() {
  local raw
  raw="$(sed -nE 's/^version:[[:space:]]*([^[:space:]#]+)[[:space:]]*(#.*)?$/\1/p' pubspec.yaml)"
  if [[ ! "$raw" =~ ^([0-9]+\.[0-9]+\.[0-9]+)(\+[0-9]+)?$ ]]; then
    echo "Invalid pubspec.yaml version: '$raw'" >&2
    exit 1
  fi
  printf '%s\n' "${BASH_REMATCH[1]}"
}

read_pubspec_full_version() {
  sed -nE 's/^version:[[:space:]]*([^[:space:]#]+)[[:space:]]*(#.*)?$/\1/p' pubspec.yaml
}

extract_release_notes() {
  local version="${1:-$(read_pubspec_version)}"
  awk -v ver="$version" '
    BEGIN { found = 0 }
    /^##[[:space:]]+/ {
      if (found) exit
      if ($0 ~ ("^##[[:space:]]+v?" ver "(\\+[0-9]+)?([[:space:]]|$)")) {
        found = 1
        print
        next
      }
    }
    found { print }
  ' CHANGELOG.md
}

verify_metadata_alignment() {
  local app_version full_version const_version iss_version
  app_version="$(read_pubspec_version)"
  full_version="$(read_pubspec_full_version)"
  const_version="$(sed -nE "s/^[[:space:]]*static const appVersion = '([^']+)';/\1/p" lib/core/constants/app_constants.dart)"
  iss_version="$(sed -nE 's/^[[:space:]]*#define MyAppVersion "([^"]+)"/\1/p' packaging/windows/BStreamMusic.iss)"

  if [[ "$const_version" != "$app_version" ]]; then
    echo "Version mismatch: pubspec.yaml=$app_version vs AppConstants.appVersion=$const_version" >&2
    exit 1
  fi
  if [[ "$iss_version" != "$app_version" ]]; then
    echo "Version mismatch: pubspec.yaml=$app_version vs BStreamMusic.iss=$iss_version" >&2
    exit 1
  fi
  echo "Metadata aligned: $full_version (tag v$app_version)"
}

run_checks() {
  verify_metadata_alignment
  echo "==> Checking Dart formatting..."
  dart format --output=none --set-exit-if-changed lib test integration_test test_driver tool
  echo "==> Running flutter analyze..."
  flutter analyze
  echo "==> Running flutter test..."
  flutter test
  if command -v cc >/dev/null 2>&1; then
    echo "==> Verifying portable Darwin audio DSP (C11)..."
    local dsp_bin
    dsp_bin="$(mktemp)"
    trap 'rm -f "$dsp_bin"' RETURN
    cc -std=c11 -O2 -Wall -Wextra -Werror -pedantic \
      -Ithird_party/just_audio/darwin/just_audio/Sources/just_audio/include/just_audio \
      test/native/bstream_audio_dsp_test.c \
      third_party/just_audio/darwin/just_audio/Sources/just_audio/BStreamAudioDSP.c \
      -lm -o "$dsp_bin"
    "$dsp_bin"
  fi
  if command -v node >/dev/null 2>&1; then
    echo "==> Running LIVE overlay browser smoke test..."
    node tool/live_overlay_browser_smoke.mjs
  fi
  echo "All pre-release checks passed!"
}

create_tag() {
  local push_tag=false
  for arg in "$@"; do
    case "$arg" in
      --push) push_tag=true ;;
      *) echo "Unknown flag: $arg" >&2; exit 64 ;;
    esac
  done
  verify_metadata_alignment
  local app_version tag
  app_version="$(read_pubspec_version)"
  tag="v$app_version"
  if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    echo "Tag $tag already exists locally."
  else
    git tag -a "$tag" -m "Release $tag"
    echo "Created annotated tag $tag"
  fi
  if [[ "$push_tag" == "true" ]]; then
    git push origin "$tag"
    echo "Pushed tag $tag to origin (triggers Release installers workflow)."
  fi
}

run_release() {
  local draft=false
  local prerelease=false
  local dispatch=false
  for arg in "$@"; do
    case "$arg" in
      --draft) draft=true ;;
      --prerelease) prerelease=true ;;
      --dispatch) dispatch=true ;;
      *) echo "Unknown flag: $arg" >&2; exit 64 ;;
    esac
  done
  verify_metadata_alignment
  local app_version tag
  app_version="$(read_pubspec_version)"
  tag="v$app_version"

  if [[ "$dispatch" == "true" ]]; then
    gh workflow run desktop-builds.yml \
      -f publish_release=true \
      -f draft_release="$draft" \
      -f prerelease="$prerelease"
    echo "Dispatched Release installers workflow for $tag."
  else
    create_tag --push
  fi
}

command="${1:-check}"
shift || true
case "$command" in
  check) run_checks ;;
  notes) extract_release_notes "$@" ;;
  tag) create_tag "$@" ;;
  release) run_release "$@" ;;
  *)
    echo "Usage: $0 {check|notes [version]|tag [--push]|release [--draft] [--prerelease] [--dispatch]}" >&2
    exit 64
    ;;
esac
