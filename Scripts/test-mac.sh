#!/usr/bin/env bash
# Shared by Scripts/test.sh mac and the TestFlight wrapper. The caller
# already holds a build slot and has generated the Xcode project.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${1:?expected a derived data directory}"
mkdir -p "$DERIVED"
RESULT="$(mktemp -d "$DERIVED/playback.XXXXXX")/Mac.xcresult"

echo "== ChurnMacTests on this Mac"
xcodebuild test -project "$ROOT/App/Churn.xcodeproj" -scheme ChurnMac \
  -destination "platform=macOS" -derivedDataPath "$DERIVED" -resultBundlePath "$RESULT" -quiet || {
  status=$?
  # Parallel xcodebuild output often lists just the case names. Include
  # the actual assertion or test host failure in the CI and release logs.
  if [ -d "$RESULT" ]; then
    xcrun xcresulttool get test-results summary --path "$RESULT" || true
  fi
  exit "$status"
}

# xcodebuild can return success if a suite is skipped or left out of the target.
# Check this run's result bundle before allowing a Mac archive.
python3 - "$RESULT" <<'PY'
import json
import subprocess
import sys

report = json.loads(subprocess.check_output([
    "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", sys.argv[1],
]))

def cases(nodes):
    for node in nodes:
        if node.get("nodeType") == "Test Case" and node.get("result") == "Passed":
            yield node.get("nodeIdentifier")
        yield from cases(node.get("children", []))

required = {
    "PlaybackRegressionTests/windowedResumeAndSpaceAfterSeeking()",
    "PlaybackRegressionTests/fullScreenResumeAndSpaceAfterSeeking()",
    "PlaybackRegressionTests/pointerIdleDuringFullScreenExit()",
}
missing = required.difference(cases(report["testNodes"]))
if missing:
    sys.exit("error: Missing passing Mac playback tests: " + ", ".join(sorted(missing)))
print("== Mac playback regressions passed")
PY
