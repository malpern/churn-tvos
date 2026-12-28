#!/bin/bash
# Makes everything a release of the self-updating Churn for Mac needs, in dist/, and publishes
# nothing: the app signed with Developer ID and notarized by Apple, a disk image
# to install from, and the signed list of updates the app reads.
#   CHURN_PIECES=<folder> Scripts/release.sh <version> <build number>
# SKIP_NOTARY=1 leaves Apple out, to try the rest.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?version, such as 1.0}; build=${2:?build number, higher than the last}
# The update key stays out of arguments, files and logs. CHURN_UPDATE_PRIVATE_KEY
# or, on our own Mac, the encrypted secrets file. Never the Keychain, which
# stops an unattended release to ask for a password.
export SOPS_AGE_KEY_FILE=${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
update_key=${CHURN_UPDATE_PRIVATE_KEY:-$(sops -d "${CHURN_SECRETS:-$HOME/dotfiles/secrets.env}" | sed -n 's/^CHURN_SERVER_SPARKLE_PRIVATE_KEY=//p')}
export -n CHURN_UPDATE_PRIVATE_KEY 2>/dev/null || true
[[ -n $update_key ]] || { echo "no update signing key" >&2; exit 1; }
tools=build/SourcePackages/artifacts/sparkle/Sparkle/bin
identity=${SIGN_IDENTITY:-Developer ID Application}
out=dist/$version
[[ ! -e $out ]] || { echo "$out is there already" >&2; exit 1; }
[[ -z $(git status --porcelain -- .) ]] || { echo "commit first: a release is made from a commit" >&2; exit 1; }
if [[ -f appcast.xml ]]; then
  last=$(sed -n 's:.*<sparkle\:version>\([0-9]*\)</sparkle\:version>.*:\1:p' appcast.xml | sort -n | tail -1)
  [[ $build -gt ${last:-0} ]] || { echo "build number must be above $last" >&2; exit 1; }
fi

Scripts/build.sh Release MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build"
app="$PWD/build/Build/Products/Release/Churn.app"
plist="$app/Contents/Info.plist"

# An app with the wrong key could never be updated again.
public=$(printf %s "$update_key" | xcrun swift Scripts/public-key.swift)
[[ -n $public && $(plutil -extract SUPublicEDKey raw "$plist") == "$public" ]] \
  || { echo "the app's update key doesn't match the signing key" >&2; exit 1; }

# Inside out: Sparkle's helpers, then Sparkle, the installer, and the app.
sign() { codesign --force --timestamp --options runtime --sign "$identity" "$@"; }
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign --entitlements App/Churn.entitlements "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$out/updates"
notarize() {
  [[ -z ${SKIP_NOTARY:-} ]] || return 0
  xcrun notarytool submit "$1" --wait --key "${NOTARY_KEY:?}" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER:?}"
}
zip="$out/updates/Churn-$version.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
notarize "$zip"
if [[ -z ${SKIP_NOTARY:-} ]]; then
  xcrun stapler staple "$app"
  rm "$zip"; ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
fi

# The image people download: the app, and Applications to drop it on.
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Churn.app"; ln -s /Applications "$stage/Applications"
python3 Scripts/dmg-window.py "$stage/.DS_Store"
dmg="$out/Churn.dmg"
hdiutil create -quiet -volname "Churn" -srcfolder "$stage" -format ULFO "$dmg"
codesign --timestamp --sign "$identity" "$dmg"
notarize "$dmg"
[[ -n ${SKIP_NOTARY:-} ]] || { xcrun stapler staple "$dmg"; spctl --assess --type execute "$app"; }

[[ ! -f appcast.xml ]] || cp appcast.xml "$out/updates/"
printf %s "$update_key" | $tools/generate_appcast --ed-key-file - \
  --download-url-prefix "${CHURN_DOWNLOADS:-https://github.com/malpern/churn-tvos/releases/download/mac-server-$version/}" "$out/updates"
grep -q "sparkle-signatures\|edSignature" "$out/updates/appcast.xml"
echo "Ready in MacServer/$out. Publishing is a separate step."
