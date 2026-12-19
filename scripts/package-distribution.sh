#!/bin/bash
# Package the supplied signed app, preserving any stapled ticket in the copy.
# Select a Python venv with Resources/Installer/requirements.txt via SIFT_DMG_PYTHON.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIFT_SIGN_IDENTITY:?Set SIFT_SIGN_IDENTITY to your Developer ID Application identity}"
app="${SIFT_APP_OUTPUT:-$PWD/build/Sift.app}"
out="${SIFT_DIST_DIR:-$PWD/dist}"
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
arch=$(lipo -archs "$app/Contents/MacOS/Sift")
[[ "$version" =~ ^[0-9.]+$ && "$build" =~ ^[0-9]+$ && "$arch" == arm64 ]] || {
  echo 'Expected a versioned Apple Silicon release build.' >&2
  exit 1
}
name="Sift-$version-$build-$arch.dmg"
mkdir -p "$out"
tmp=$(mktemp -d "$out/.package.XXXXXX")
mounted=false
cleanup() {
  if $mounted; then hdiutil detach "$tmp/mounted" -quiet || return; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
team=""
verify_identity() {
  local signature signer
  signature=$(codesign --display --verbose=4 "$1" 2>&1)
  grep -q '^Authority=Developer ID Application:' <<<"$signature"
  grep -q '^Timestamp=' <<<"$signature"
  signer=$(sed -n 's/^TeamIdentifier=//p' <<<"$signature")
  [[ -n "$signer" && "$signer" != 'not set' ]]
  if [[ -z "$team" ]]; then team="$signer"; fi
  [[ "$signer" == "$team" ]]
  if [[ "$1" != *.dmg ]]; then grep -q 'flags=.*(runtime)' <<<"$signature"; fi
  codesign --verify --strict "$1"
}
codesign --verify --deep --strict "$app"
verify_identity "$app"
for binary in "$app/Contents/Helpers"/sift-{mcp,speakers} "$app/Contents/Helpers/SiftSummaryRuntime/"*; do
  verify_identity "$binary"
  lipo -verify_arch arm64 "$binary"
done
test -s "$app/Contents/Resources/Sift-LICENSE"
test -s "$app/Contents/Resources/AppIcon.icns"
mkdir "$tmp/mounted"
scripts/create-installer-image.sh "$app" "Sift $version" "$tmp/$name"
codesign --sign "$SIFT_SIGN_IDENTITY" --timestamp "$tmp/$name"
verify_identity "$tmp/$name"
hdiutil verify -quiet "$tmp/$name"
hdiutil attach -readonly -mountpoint "$tmp/mounted" -nobrowse -noautoopen -quiet "$tmp/$name"
mounted=true
codesign --verify --deep --strict "$tmp/mounted/Sift.app"
cmp "$app/Contents/MacOS/Sift" "$tmp/mounted/Sift.app/Contents/MacOS/Sift"
"${SIFT_DMG_PYTHON:-python3}" scripts/installer-layout.py verify "$tmp/mounted"
cmp Resources/Installer/Background.tiff "$tmp/mounted/.background/Installer.tiff"
cmp "$app/Contents/Resources/AppIcon.icns" "$tmp/mounted/.VolumeIcon.icns"
python3 scripts/test-mcp.py "$tmp/mounted/Sift.app/Contents/Helpers/sift-mcp"
hdiutil detach "$tmp/mounted" -quiet
mounted=false
(cd "$tmp" && shasum -a 256 "$name" > "$name.sha256")
mv "$tmp/$name" "$tmp/$name.sha256" "$out/"
(cd "$out" && shasum -a 256 -c "$name.sha256")
printf 'Developer ID signed, not notarized: %s/%s\n' "$out" "$name"
