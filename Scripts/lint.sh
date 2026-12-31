#!/usr/bin/env bash
# The apps' lint: a few rules for real faults, failing only on new ones. Seconds, no build.
#   Scripts/lint.sh          check
#   Scripts/lint.sh fixed    after fixing old problems, take them off the lists (refuses to add any)
set -euo pipefail
cd "$(dirname "$0")/.."
failed=0
notes="$(mktemp)"
trap 'rm -f "$notes"' EXIT
for name in .swiftlint .swiftlint-tests; do
  swiftlint lint --strict --quiet --config "$name.yml" --baseline "$name-baseline.json" 2>"$notes" || failed=1
  # A rule that is misspelt or broken is only a remark to swiftlint, and would never run.
  if [ -s "$notes" ]; then cat "$notes" >&2; failed=1; fi
done
[ "$failed" = 0 ] || exit 1
if [ "${1:-}" = fixed ]; then
  for name in .swiftlint .swiftlint-tests; do
    swiftlint lint --quiet --config "$name.yml" --write-baseline "$name-baseline.json" >/dev/null || true
  done
fi
