#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${CONFIGURATION:-release}"
swift build -c "$configuration" --product Sift
swift build -c "$configuration" --product sift-mcp
binary_dir="$(swift build -c "$configuration" --show-bin-path)"
app_dir="$PWD/build/Sift.app"
if [ -d "$app_dir" ]; then
  rm -rf "$app_dir/Contents"
fi
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Helpers"
cp "$binary_dir/Sift" "$app_dir/Contents/MacOS/Sift"
cp "$binary_dir/sift-mcp" "$app_dir/Contents/Helpers/sift-mcp"
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
if [ -f Resources/Brand/Sift.icns ]; then
  cp Resources/Brand/Sift.icns "$app_dir/Contents/Resources/AppIcon.icns"
fi
if [ "$configuration" = release ]; then
  strip -x "$app_dir/Contents/MacOS/Sift" "$app_dir/Contents/Helpers/sift-mcp"
fi
codesign --force --sign "${SIFT_SIGN_IDENTITY:--}" "$app_dir/Contents/Helpers/sift-mcp"
codesign --force --sign "${SIFT_SIGN_IDENTITY:--}" "$app_dir"
codesign --verify --deep --strict "$app_dir"
plutil -lint "$app_dir/Contents/Info.plist"
printf 'Built %s\n' "$app_dir"
