#!/usr/bin/env bash
# Verify a real signed APK replacement on a disposable emulator only.
# Usage: verify_android_upgrade.sh OLD.apk NEW.apk EXPECTED_VERSION_CODE
set -euo pipefail
if [[ $# != 3 ]]; then
  echo "Usage: $0 OLD.apk NEW.apk EXPECTED_VERSION_CODE" >&2
  exit 2
fi
old="$1"
new="$2"
expected="$3"
package=com.bstream.bstream_music
# The CI action establishes ANDROID_SERIAL. Local testers may also set an
# isolated server port, but this script never selects connected hardware.
serial="${ANDROID_SERIAL:?Set ANDROID_SERIAL to the disposable emulator}"
[[ "$serial" =~ ^emulator-[0-9]+$ ]]
adb_cmd=(adb)
if [[ -n "${ANDROID_ADB_SERVER_PORT:-}" ]]; then
  adb_cmd+=(-P "$ANDROID_ADB_SERVER_PORT")
fi
adb_cmd+=(-s "$serial")
device() { "${adb_cmd[@]}" "$@"; }
property() { device shell getprop "$1" | tr -d '\r'; }

test "$(property ro.kernel.qemu)" = 1
# Google APIs images used by the controlled CI emulator support adb root.
# It is only used here to write a synthetic app-private sentinel, not to
# override installer checks or touch any user's existing data.
device root
device wait-for-device
test "$(device shell id -u | tr -d '\r')" = 0

if device shell pm path "$package" | grep -q '^package:'; then
  echo "The upgrade test requires a fresh, disposable emulator." >&2
  exit 1
fi
device install "$old"
get_package_info() { device shell dumpsys package "$package" | tr -d '\r'; }
old_info="$(get_package_info)"
old_uid="$(sed -nE 's/^[[:space:]]*userId=([0-9]+).*$/\1/p' <<< "$old_info" | head -n1)"
# Android versions may label the application UID appId instead of userId.
if [[ -z "$old_uid" ]]; then
  old_uid="$(sed -nE 's/^[[:space:]]*appId=([0-9]+).*$/\1/p' <<< "$old_info" | head -n1)"
fi
old_version="$(sed -nE 's/^[[:space:]]*versionCode=([0-9]+).*$/\1/p' <<< "$old_info" | head -n1)"
first_install="$(sed -nE 's/^[[:space:]]*firstInstallTime=(.*)$/\1/p' <<< "$old_info" | head -n1)"
data_dir="/data/user/0/$package"
sentinel="$data_dir/files/bstream_ci_upgrade_sentinel"
test -n "$first_install"
[[ "$old_uid" =~ ^[0-9]+$ && "$old_version" =~ ^[0-9]+$ && "$expected" =~ ^[0-9]+$ ]]
test "$expected" -gt "$old_version"
token="bstream-ci-upgrade-$RANDOM-$RANDOM"
device shell "mkdir -p '$data_dir/files' && chown '$old_uid:$old_uid' '$data_dir/files' && chmod 700 '$data_dir/files' && printf '%s' '$token' > '$sentinel' && chown '$old_uid:$old_uid' '$sentinel' && chmod 600 '$sentinel'"

# Only normal PackageManager upgrade; no uninstall, clear, downgrade, or
# signature bypass. Install must succeed with the original application's UID.
device install -r "$new"
new_info="$(get_package_info)"
new_uid="$(sed -nE 's/^[[:space:]]*userId=([0-9]+).*$/\1/p' <<< "$new_info" | head -n1)"
if [[ -z "$new_uid" ]]; then
  new_uid="$(sed -nE 's/^[[:space:]]*appId=([0-9]+).*$/\1/p' <<< "$new_info" | head -n1)"
fi
new_version="$(sed -nE 's/^[[:space:]]*versionCode=([0-9]+).*$/\1/p' <<< "$new_info" | head -n1)"
new_first_install="$(sed -nE 's/^[[:space:]]*firstInstallTime=(.*)$/\1/p' <<< "$new_info" | head -n1)"
test "$new_version" = "$expected"
test "$new_uid" = "$old_uid"
test "$new_first_install" = "$first_install"
test "$(device shell cat "$sentinel" | tr -d '\r')" = "$token"
echo "Verified in-place update $old_version -> $new_version; UID, first-install time and app-private sentinel preserved."
