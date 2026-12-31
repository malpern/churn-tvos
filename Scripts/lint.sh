#!/usr/bin/env bash
# The apps' lint: a few rules for real faults, failing only on new ones. Seconds, no build.
#   Scripts/lint.sh          check
#   Scripts/lint.sh fixed    after fixing old problems, take them off the lists (refuses to add any)
set -euo pipefail
cd "$(dirname "$0")/.."
failed=0
for name in .swiftlint .swiftlint-tests; do
  swiftlint lint --strict --quiet --config "$name.yml" --baseline "$name-baseline.json" || failed=1
done
[ "$failed" = 0 ] || exit 1
if [ "${1:-}" = fixed ]; then
  for name in .swiftlint .swiftlint-tests; do
    swiftlint lint --quiet --config "$name.yml" --write-baseline "$name-baseline.json" >/dev/null || true
  done
fi
