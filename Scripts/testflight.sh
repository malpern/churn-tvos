#!/usr/bin/env bash
# Archive Churn for tvOS (or, with CHURN_PLATFORM=ios, the iPhone app) and upload
# it to TestFlight, signed with the team's Apple Distribution identity and the
# "Churn tvOS App Store" ("Churn iOS App Store") profile, and authenticated with
# an App Store Connect API key.
#
#   ASC_KEY_ID=… ASC_ISSUER_ID=… Scripts/testflight.sh <build-number>
#   Scripts/testflight.sh <build-number> --archive    # archive and package only
#   CHURN_PLATFORM=ios Scripts/testflight.sh <build-number>
#
# Build numbers are counted per platform, so the iPhone's start again at 1.
#
# Optional: SIGN_KEYCHAIN and SIGN_KEYCHAIN_PASSWORD_FILE name a keychain that holds
# the distribution identity. Signing from an ssh session can't answer the login
# keychain's prompts, so a separate keychain unlocked from a file keeps it unattended.
# CHURN_SERVER, if set, is built in as the address setup tries first, so a
# household's own copy finds its Churn without typing (ServerDiscovery.swift).
# Each upload needs a build number higher than the last.
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:$PATH"
BUILD="${1:?usage: testflight.sh <build-number> [--archive]}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${CHURN_PLATFORM:-tvos}"
case "$PLATFORM" in
  tvos) SCHEME=Churn DEST="generic/platform=tvOS" ALTOOL_TYPE=appletvos ;;
  ios) SCHEME=ChurnPhone DEST="generic/platform=iOS" ALTOOL_TYPE=ios ;;
  *) echo "CHURN_PLATFORM is tvos or ios" >&2; exit 2 ;;
esac
OUT="$ROOT/build-tf/$PLATFORM"
# App Store Connect refuses builds from a beta SDK; prefer a release Xcode.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  for x in /Applications/Xcode-27.app /Applications/Xcode.app; do
    [ -d "$x" ] && { export DEVELOPER_DIR="$x/Contents/Developer"; break; }
  done
fi
echo "using $(xcodebuild -version | head -1)"
SIGN_FLAGS=()
if [ -n "${SIGN_KEYCHAIN:-}" ]; then
  security unlock-keychain -p "$(cat "${SIGN_KEYCHAIN_PASSWORD_FILE:?}")" "$SIGN_KEYCHAIN"
  security list-keychains -d user -s "$SIGN_KEYCHAIN" "$HOME/Library/Keychains/login.keychain-db"
  SIGN_FLAGS=(OTHER_CODE_SIGN_FLAGS="--keychain $SIGN_KEYCHAIN")
fi
command -v xcodegen >/dev/null && (cd "$ROOT/App" && xcodegen -q)
rm -rf "$OUT"; mkdir -p "$OUT"
echo "archiving $PLATFORM build ${BUILD}…"
# Signing settings for the app are in project.yml's Release configuration; the
# package's resource bundles take none.
xcodebuild -project "$ROOT/App/Churn.xcodeproj" -scheme "$SCHEME" -configuration Release \
  -destination "$DEST" -archivePath "$OUT/Churn.xcarchive" -derivedDataPath "$OUT/dd" \
  CURRENT_PROJECT_VERSION="$BUILD" CHURN_SERVER="${CHURN_SERVER:-}" "${SIGN_FLAGS[@]}" archive 2>&1 \
  | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)"
# The archive is already signed for the App Store, so the .ipa is just the app
# under Payload/ (an export would re-sign through the login keychain).
APP="$OUT/Churn.xcarchive/Products/Applications/Churn.app"
mkdir -p "$OUT/export/Payload" && cp -R "$APP" "$OUT/export/Payload/"
codesign --verify --strict --deep "$OUT/export/Payload/Churn.app"
if [ "$PLATFORM" = tvos ]; then
codesign -d --entitlements :- "$OUT/export/Payload/Churn.app" 2>/dev/null | grep -q "user-management" \
  || { echo "the app is missing the user-management entitlement" >&2; exit 1; }
# The Top Shelf reads what the app saves through their shared App Group.
SHELF="$OUT/export/Payload/Churn.app/PlugIns/ChurnTopShelf.appex"
[ -d "$SHELF" ] || { echo "the Top Shelf extension is missing" >&2; exit 1; }
for target in "$OUT/export/Payload/Churn.app" "$SHELF"; do
  codesign -d --entitlements :- "$target" 2>/dev/null | grep -q "group.com.malpern.churn" \
    || { echo "$(basename "$target") is missing the App Group" >&2; exit 1; }
done
fi
(cd "$OUT/export" && zip -qr Churn.ipa Payload)
[ "${2:-}" = "--archive" ] && { echo "packaged: $OUT/export/Churn.ipa"; exit 0; }
echo "uploading $(du -h "$OUT/export/Churn.ipa" | cut -f1)…"
xcrun altool --upload-app -f "$OUT/export/Churn.ipa" -t "$ALTOOL_TYPE" \
  --apiKey "${ASC_KEY_ID:?}" --apiIssuer "${ASC_ISSUER_ID:?}" 2>&1 | grep -vE "^$" | tail -6
