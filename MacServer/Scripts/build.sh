#!/bin/bash
# Builds Churn Server.app into build/. server.json says exactly which server it
# carries; CHURN_PIECES is a folder with that server's `churn` program.
#   CHURN_PIECES=<folder> Scripts/build.sh [Debug|Release] [xcodebuild settings…]
set -euo pipefail
cd "$(dirname "$0")/.."
config=${1:-Debug}; shift || true
guest=App/Resources/Guest
rm -rf $guest; mkdir -p $guest
cp Guest/user-data Guest/first-start.sh Guest/start.sh Guest/docker.asc server.json $guest/
mv $guest/server.json $guest/release.json
cp "${CHURN_PIECES:?the folder with the churn program}/churn" $guest/churn
want=$(plutil -extract churnSHA256 raw server.json)
echo "$want  $guest/churn" | shasum -a 256 -c - >/dev/null || { echo "churn isn't the one in server.json" >&2; exit 1; }
xcodegen generate -q
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode-27.app/Contents/Developer}
~/.local/bin/build-slot xcodebuild -project ChurnServer.xcodeproj -scheme ChurnServer -configuration "$config" \
  -derivedDataPath build -destination 'platform=macOS,arch=arm64' -quiet "$@" build
echo "build/Build/Products/$config/Churn Server.app"
