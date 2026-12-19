#!/bin/bash
# Start with a signed release app. Retain the notarization receipts outside the app.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIFT_SIGN_IDENTITY:?Set a Developer ID Application signing identity}"
: "${SIFT_NOTARY_PROFILE:?Set the notarytool Keychain profile name}"
app="${SIFT_APP_OUTPUT:-$PWD/build/Sift.app}"
out="${SIFT_DIST_DIR:-$PWD/dist}"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9.]+$ && "$build" =~ ^[0-9]+$ ]]
dmg="Sift-$version-$build-arm64.dmg"
mkdir -p "$out"
receipts=$(mktemp -d "$out/.notary.XXXXXX")
echo "Receipts in $receipts"
scripts/verify-microphone.sh "$app"
codesign --verify --strict --deep "$app"
signature=$(codesign -dv --verbose=4 "$app" 2>&1)
grep -q '^Authority=Developer ID Application:' <<<"$signature"
grep -q 'flags=.*(runtime)' <<<"$signature"
submit() {
  echo "Submitting $2"
  xcrun notarytool submit "$1" --keychain-profile "$SIFT_NOTARY_PROFILE" --wait --timeout 20m --output-format json > "$receipts/$2.json"
  python3 - "$receipts/$2.json" <<'PY'
import json, sys
with open(sys.argv[1]) as receipt:
    result = json.load(receipt)
print(result["status"])
if result["status"] != "Accepted":
    sys.exit("Check notarytool log for " + result["id"])
PY
}
ditto -c -k --keepParent --norsrc "$app" "$receipts/app.zip"
submit "$receipts/app.zip" app
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --strict --deep "$app"
spctl --assess --type execute "$app"
ditto -c -k --keepParent --norsrc "$app" "$out/Sift-$version.zip"
scripts/package-distribution.sh
submit "$out/$dmg" dmg
xcrun stapler staple "$out/$dmg"
xcrun stapler validate "$out/$dmg"
codesign --verify --strict "$out/$dmg"
spctl --assess --type open --context context:primary-signature "$out/$dmg"
hdiutil verify -quiet "$out/$dmg"
(cd "$out" && shasum -a 256 "$dmg" > "$dmg.sha256" && shasum -a 256 -c "$dmg.sha256")
echo "Notarized and verified $out/$dmg"
