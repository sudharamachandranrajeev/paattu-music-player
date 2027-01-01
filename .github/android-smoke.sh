#!/usr/bin/env bash
# Release workflow: installs the APK on the emulator, starts Paattu and checks
# it's still up 20 s later with no crash in the log. Leaves a screenshot and
# the log in $1.
set -euo pipefail

out=${1:-smoke}
mkdir -p "$out"
# The phone build: the TV one is ARM only, and the emulator is x86_64.
phones=(dist/*-android.apk)
[[ ${#phones[@]} == 1 && -f ${phones[0]} ]]
apk=${phones[0]}
# Exercise Android's real signature and package replacement checks before
# publishing. Never uninstall or clear data if replacement is refused.
if [[ ${GITHUB_REF:-} == refs/tags/v1.5.0 ]]; then
  previous=$(mktemp --suffix=.apk)
  curl --fail --location --retry 3 --output "$previous" \
    https://github.com/sudharamachandranrajeev/paattu-music-player/releases/download/v1.4.0/Paattu-1.4.0-android.apk
  echo "472aa85ef3a3adf620d9dcef8f344af6b6ea767e5480adc0e42e4a845fdd6aec  $previous" | sha256sum --check -
  adb install "$previous"
  rm "$previous"
  details=$(adb shell dumpsys package dev.paattu.paattu)
  grep -Eq 'versionCode=10400([[:space:]]|$)' <<< "$details"
  echo "Verified official Paattu 1.4.0 installed (build 10400)"
  python3 .github/android-fixture.py seed
  adb shell pm grant dev.paattu.paattu android.permission.POST_NOTIFICATIONS
fi
adb install -r "$apk"
if [[ ${GITHUB_REF:-} == refs/tags/v1.5.0 ]]; then
  details=$(adb shell dumpsys package dev.paattu.paattu)
  grep -Eq 'versionCode=10500([[:space:]]|$)' <<< "$details"
  echo "Verified in-place replacement of official Paattu 1.4.0 with build 10500"
  python3 .github/android-fixture.py verify
fi
adb logcat -c
adb shell am start -W -n dev.paattu.paattu/.MainActivity
sleep 20
adb exec-out screencap -p >"$out/android.png" || true
adb logcat -d >"$out/logcat.txt"
[[ -s "$out/logcat.txt" ]] || { echo "::error::Missing Android startup log"; exit 1; }

if ! adb shell pidof dev.paattu.paattu >/dev/null; then
  grep -E 'AndroidRuntime|FATAL|flutter' "$out/logcat.txt" | tail -80 || true
  echo "::error::Paattu isn't running 20 s after it started"
  exit 1
fi
if grep -qE 'FATAL EXCEPTION|Unhandled Exception' "$out/logcat.txt"; then
  grep -E -A20 'FATAL EXCEPTION|Unhandled Exception' "$out/logcat.txt" | head -80
  echo "::error::Paattu threw an exception at start"
  exit 1
fi
# The media notification (and the lock screen and launcher widgets with it)
# never appears when resource shrinking drops audio_service's drawables:
# AudioService then fails on every state change (app/.../res/raw/keep.xml).
if grep -qE 'must specify an icon resource id|Resources[$]NotFoundException' "$out/logcat.txt"; then
  grep -E -A6 'must specify an icon resource id|Resources[$]NotFoundException' "$out/logcat.txt" | head -40
  echo "::error::the media notification can't be built (a drawable is missing from the APK)"
  exit 1
fi
grep -E ' flutter ' "$out/logcat.txt" | tail -20 || true
echo "Paattu is up on the emulator"
if [[ ${GITHUB_REF:-} == refs/tags/v1.5.0 ]]; then
  python3 .github/android-fixture.py verify
fi
