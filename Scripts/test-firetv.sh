#!/usr/bin/env bash
# The Fire TV app's checks: unit tests, lint, the build that ships, then real presses of the remote
# on two Android emulators at once: 7.1, as on the 2018 Fire TV Stick 4K, and 12.
#
# It makes its emulators the first time, starts them without a window, and stops those it started.
# FireTV/README.md lists what must be installed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ADB="$ANDROID_HOME/platform-tools/adb"
APP=com.malpern.churn.tv.debug # never the app a person uses
SCREENS="$ROOT/FireTV/app/build/screens"
WORK="$(mktemp -d)"
STARTED=()
finish() {
  # By process: `adb emu kill` talks to a port that another program may hold.
  for pid in ${STARTED[@]+"${STARTED[@]}"}; do kill "$pid" 2>/dev/null || true; done
  for pid in ${STARTED[@]+"${STARTED[@]}"}; do wait "$pid" 2>/dev/null || true; done
  rm -rf "$WORK"
}
trap finish EXIT

# name, port, system image
start() {
  local name=$1 port=$2 image=$3
  if "$ADB" -s "emulator-$port" get-state >/dev/null 2>&1; then return; fi
  if ! "$ANDROID_HOME/emulator/emulator" -list-avds | grep -qx "$name"; then
    echo no | "$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n "$name" -k "$image" -d tv_1080p >/dev/null
  fi
  # As much memory as the 2018 stick has.
  "$ANDROID_HOME/emulator/emulator" -avd "$name" -port "$port" -memory 1536 \
    -no-window -no-audio -no-snapshot -no-boot-anim >"$WORK/$name.log" 2>&1 &
  STARTED+=($!)
}

ready() {
  local serial=$1
  for _ in $(seq 90); do
    [ "$("$ADB" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && return
    sleep 1
  done
  echo "$serial didn't start in 90 seconds" >&2
  return 1
}

remote() {
  local serial=$1 out="$WORK/$1.txt" apk="$ROOT/FireTV/app/build/outputs/apk"
  ready "$serial"
  "$ADB" -s "$serial" uninstall "$APP" >/dev/null 2>&1 || true
  # Just after starting, Android can remove the app but leave its folder, which the new one can't write to.
  local folder="/sdcard/Android/data/$APP"
  for _ in $(seq 30); do
    [ "$("$ADB" -s "$serial" shell "ls -d /sdcard/Android/data >/dev/null 2>&1 && rm -rf $folder && [ ! -e $folder ] && echo clear" 2>/dev/null | tr -d '\r')" = clear ] && break
    sleep 1
  done
  "$ADB" -s "$serial" install -r "$apk/debug/app-debug.apk" >/dev/null
  "$ADB" -s "$serial" install -r "$apk/androidTest/debug/app-debug-androidTest.apk" >/dev/null
  # `am instrument` succeeds even when tests fail, so its words decide.
  "$ADB" -s "$serial" shell am instrument -w "$APP.test/androidx.test.runner.AndroidJUnitRunner" >"$out" 2>&1 || true
  # Pictures of the screens, for a person to look at.
  rm -rf "$SCREENS/$serial" && mkdir -p "$SCREENS/$serial"
  "$ADB" -s "$serial" pull "/sdcard/Android/data/$APP/files/screens/." "$SCREENS/$serial" >/dev/null 2>&1 || echo "$serial: no pictures"
  if grep -Eq '^OK \([1-9]' "$out"; then echo "$serial: $(grep '^OK' "$out")"; else echo "$serial: FAILED"; cat "$out"; return 1; fi
}

echo "== Fire TV on: Android 7.1, Android 12"
start churn_firetv_12 5580 'system-images;android-31;android-tv;arm64-v8a'
start churn_firetv_7 5582 'system-images;android-25;default;arm64-v8a'
(cd "$ROOT/FireTV" && ./gradlew --console=plain -q testDebugUnitTest lintDebug assembleDebug assembleDebugAndroidTest assembleRelease)
remote emulator-5580 & first=$!
remote emulator-5582 & second=$!
failed=0
wait $first || failed=1
wait $second || failed=1
echo "Pictures of the screens: $SCREENS"
exit $failed
