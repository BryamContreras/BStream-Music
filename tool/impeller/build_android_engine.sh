#!/usr/bin/env bash
# Build a mode-matched arm64 engine from the exact pinned Flutter source.
set -euo pipefail
if [[ $# -lt 3 || $# -gt 4 || ( "$1" != profile && "$1" != release ) ]]; then
  echo "Usage: $0 <profile|release> <isolated Flutter 3.47.9 checkout> <output libflutter.so> [variant from candidate_sources.py]" >&2
  exit 2
fi
mode="$1"
checkout="$(realpath "$2")"
output="$(realpath -m "$3")"
dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
identity="$(mktemp)"
trap 'rm -f "$identity"' EXIT
variant_args=()
if [[ $# == 4 ]]; then variant_args+=(--variant "$4"); fi
python3 "$dir/candidate_sources.py" "$mode" "${variant_args[@]}" --prepare "$checkout" > "$identity"
git -C "$checkout" diff --check
depot_tools="${BSTREAM_DEPOT_TOOLS:-$(dirname "$checkout")/depot_tools}"
if [[ -d "$depot_tools" ]]; then export PATH="$depot_tools:$PATH"; fi
command -v vpython3 >/dev/null || {
  echo "depot_tools must be on PATH or specified in BSTREAM_DEPOT_TOOLS." >&2; exit 1;
}
export DEPOT_TOOLS_UPDATE=0
export NINJA_STATUS='[%f/%t %e s] '
cd "$checkout/engine/src"
target="bstream_android_${mode}_arm64"
flutter/tools/gn --target-dir "$target" --runtime-mode "$mode" --android --android-cpu arm64 --no-rbe --no-goma
ninja_bin="${BSTREAM_NINJA_BIN:-$checkout/third_party/ninja/ninja}"
if [[ ! -x "$ninja_bin" ]]; then ninja_bin=/usr/bin/ninja; fi
if [[ ! -x "$ninja_bin" ]]; then
  echo "The pinned CIPD Ninja or system Ninja executable is required." >&2
  exit 1
fi
out="out/$target"
"$ninja_bin" -C "$out" -j "${BSTREAM_ENGINE_JOBS:-12}" flutter/shell/platform/android:flutter_shell_native
mkdir -p "$(dirname "$output")"
cp "$out/lib.stripped/libflutter.so" "$output"
sha256sum "$output"
python3 - "$output" "$identity" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
library, identity = map(Path, sys.argv[1:])
facts = json.loads(identity.read_bytes())
facts["librarySha256"] = hashlib.sha256(library.read_bytes()).hexdigest()
library.with_suffix(library.suffix + ".json").write_text(json.dumps(facts, indent=2) + "\n")
PY
