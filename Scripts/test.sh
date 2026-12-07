#!/usr/bin/env bash
# Everything automated, as TESTING.md describes: ChurnKit's unit tests, then
# the UI tests for iPhone, iPad and Apple TV against the apps' demo Churn.
#
#   Scripts/test.sh            # all of it
#   Scripts/test.sh unit       # ChurnKit only (seconds; also what CI runs)
#   Scripts/test.sh phone      # iPhone and iPad UI tests
#   Scripts/test.sh tv         # Apple TV UI tests
#
# Simulators by name; override with IPHONE_SIM, IPAD_SIM and TV_SIM.
# Heavy steps go through build-slot when it is installed, so parallel agents
# don't overload the machine.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WHAT="${1:-all}"
IPHONE_SIM="${IPHONE_SIM:-iPhone 17 Pro}"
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

ui() {
  local scheme=$1; shift
  echo "== $scheme UI tests on: $*"
  local platform=iOS dests=()
  [ "$scheme" = Churn ] && platform=tvOS
  for sim in "$@"; do dests+=(-destination "platform=$platform Simulator,name=$sim"); done
  slot xcodebuild test -project "$ROOT/App/Churn.xcodeproj" -scheme "$scheme" "${dests[@]}" \
    -derivedDataPath "$DERIVED" -quiet
}

case "$WHAT" in
  unit) unit ;;
  phone) project; ui ChurnPhone "$IPHONE_SIM" "$IPAD_SIM" ;;
  tv) project; ui Churn "$TV_SIM" ;;
  all) unit; project; ui ChurnPhone "$IPHONE_SIM" "$IPAD_SIM"; ui Churn "$TV_SIM" ;;
  *) echo "usage: Scripts/test.sh [all|unit|phone|tv]" >&2; exit 2 ;;
esac
echo "== passed: $WHAT"
