#!/usr/bin/env bash
# Everything automated, as TESTING.md describes: ChurnKit's unit tests, the
# apps' own unit tests, then the UI tests for iPhone, iPad and Apple TV
# against the apps' demo Churn, and the Mac app's unit tests.
#
#   Scripts/test.sh            # all of it
#   Scripts/test.sh unit       # ChurnKit only (seconds; also what CI runs)
#   Scripts/test.sh apps       # the apps' unit tests, iPhone, Mac and Apple TV (a few minutes)
#   Scripts/test.sh phone-unit # the iPhone app's unit tests (a few minutes)
#   Scripts/test.sh iphone     # iPhone only, unit and UI tests
#   Scripts/test.sh ipad       # iPad only, unit and UI tests
#   Scripts/test.sh phone      # iPhone and iPad: unit and UI tests
#   Scripts/test.sh tv         # Apple TV: unit and UI tests
#   Scripts/test.sh mac        # Mac: unit tests (runs on this Mac, no simulator)
#   Scripts/test.sh firetv     # Fire TV: unit tests, lint, and the remote on Android 7.1 and 12
#
# Simulators by name; override with IPHONE_SIM, IPAD_SIM and TV_SIM.
# Heavy steps go through build-slot when it is installed, so parallel agents
# don't overload the machine.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WHAT="${1:-all}"
IPHONE_SIM="${IPHONE_SIM:-iPhone 18 Pro}"
IPAD_SIM="${IPAD_SIM:-iPad Pro 13-inch (M5)}"
TV_SIM="${TV_SIM:-Apple TV 4K (4th generation)}"
DERIVED="${DERIVED_DATA:-$ROOT/build-test}"
slot() { if command -v build-slot >/dev/null; then build-slot "$@"; else "$@"; fi; }

unit() {
  echo "== ChurnKit unit tests"
  (cd "$ROOT/Packages/ChurnKit" && slot swift test --parallel)
}

project() {
  (cd "$ROOT/App" && xcodegen generate -q)
}

# The app's unit tests only (its UI tests are slower and need the demo).
appunit() {
  local scheme=$1 target=$2 platform=$3 sim=$4
  echo "== $target on: $sim"
  slot xcodebuild test -project "$ROOT/App/Churn.xcodeproj" -scheme "$scheme" \
    -destination "platform=$platform Simulator,name=$sim" -only-testing:"$target" \
    -derivedDataPath "$DERIVED" -quiet
}

# The iPhone app's unit tests in three groups, each in parallel and random order. Hundreds of
# tests starting video players and sign-ins together can starve the main actor they share.
# The last group is everything not named here, so a new suite always runs.
phoneunit() {
  local playback=() startup=() remaining=(-only-testing:ChurnPhoneTests) suite
  for suite in PhonePlayerTests CompletionHistoryTests; do
    playback+=("-only-testing:ChurnPhoneTests/$suite"); remaining+=("-skip-testing:ChurnPhoneTests/$suite")
  done
  for suite in PhoneAtHomeTests PhonePairingTests PhoneOnItsWayTests DemoServerTests DiscoveryTests \
    PhoneQueueRecoveryTests PlayOnTVWireTests; do
    startup+=("-only-testing:ChurnPhoneTests/$suite"); remaining+=("-skip-testing:ChurnPhoneTests/$suite")
  done
  phonegroup playback "${playback[@]}"
  phonegroup startup "${startup[@]}"
  phonegroup remaining "${remaining[@]}"
}

phonegroup() {
  local name=$1 result status=0; shift
  mkdir -p "$DERIVED"
  result="$(mktemp -d "$DERIVED/phone-$name.XXXXXX")/Tests.xcresult"
  echo "== ChurnPhoneTests, $name, on: $IPHONE_SIM"
  slot xcodebuild test -project "$ROOT/App/Churn.xcodeproj" -scheme ChurnPhone \
    -destination "platform=iOS Simulator,name=$IPHONE_SIM" "$@" \
    -derivedDataPath "$DERIVED" -resultBundlePath "$result" -quiet || status=$?
  # xcodebuild can succeed having run nothing, so count what passed.
  xcrun xcresulttool get test-results summary --path "$result" |
    jq -ce '{passedTests, failedTests, failures: [.testFailures[]? | {testName, failureText}]},
      if .passedTests > 0 and .failedTests == 0 then empty else error("not all passed") end' || status=1
  return "$status"
}

mac() {
  slot "$ROOT/Scripts/test-mac.sh" "$DERIVED"
}

ui() {
  local scheme=$1; shift
  # With one simulator slot Xcode can finish the first destination and
  # never start the second. Give each its own complete run in that mode.
  if [[ "${BUILD_SLOT_SIMULATORS:-}" = 1 && $# -gt 1 ]]; then
    local device
    for device in "$@"; do ui "$scheme" "$device"; done
    return
  fi
  echo "== $scheme unit and UI tests on: $*"
  local platform=iOS dests=()
  # Even one parallel worker creates a clone that can lose iPad ⌘T.
  # Run on the named device itself when only one simulator was requested.
  if [[ $# -eq 1 && "$scheme" = ChurnPhone ]]; then
    dests+=(-parallel-testing-enabled NO)
  fi
  [ "$scheme" = Churn ] && platform=tvOS
  for sim in "$@"; do dests+=(-destination "platform=$platform Simulator,name=$sim"); done
  # A UI test takes under a minute. One that hangs fails after three, by name,
  # with its recording, instead of holding up the rest.
  slot xcodebuild test -project "$ROOT/App/Churn.xcodeproj" -scheme "$scheme" "${dests[@]}" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 180 -maximum-test-execution-time-allowance 180 \
    -derivedDataPath "$DERIVED" -quiet
}

firetv() {
  slot "$ROOT/Scripts/test-firetv.sh"
}

case "$WHAT" in
  unit) unit ;;
  apps) project; appunit ChurnPhone ChurnPhoneTests iOS "$IPHONE_SIM"; mac; appunit Churn ChurnTVTests tvOS "$TV_SIM" ;;
  phone-unit) project; phoneunit ;;
  iphone) project; ui ChurnPhone "$IPHONE_SIM" ;;
  ipad) project; ui ChurnPhone "$IPAD_SIM" ;;
  phone) project; ui ChurnPhone "$IPHONE_SIM" "$IPAD_SIM" ;;
  tv) project; ui Churn "$TV_SIM" ;;
  mac) project; mac ;;
  firetv) firetv ;;
  all) unit; project; ui ChurnPhone "$IPHONE_SIM" "$IPAD_SIM"; ui Churn "$TV_SIM"; mac
    if [ -d "${ANDROID_HOME:-$HOME/Library/Android/sdk}" ]; then firetv; else echo "== NOT RUN: Fire TV, as the Android SDK isn't installed"; fi ;;
  *) echo "usage: Scripts/test.sh [all|unit|apps|phone-unit|phone|iphone|ipad|tv|mac|firetv]" >&2; exit 2 ;;
esac
echo "== passed: $WHAT"
