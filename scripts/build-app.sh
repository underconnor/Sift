#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${CONFIGURATION:-release}"
swift build -c "$configuration" --product Sift
swift build -c "$configuration" --product sift-mcp
swift build -c "$configuration" --product sift-speakers
binary_dir="$(swift build -c "$configuration" --show-bin-path)"
app_dir="${SIFT_APP_OUTPUT:-$PWD/build/Sift.app}"
if [ -d "$app_dir" ]; then
  rm -rf "$app_dir/Contents"
fi
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Helpers"
cp "$binary_dir/Sift" "$app_dir/Contents/MacOS/Sift"
cp "$binary_dir/sift-mcp" "$app_dir/Contents/Helpers/sift-mcp"
cp "$binary_dir/sift-speakers" "$app_dir/Contents/Helpers/sift-speakers"
# Keep dependency assets inside the sealed Resources directory.
for resource in "$binary_dir"/*.bundle; do
  [ -d "$resource" ] || continue
  cp -R "$resource" "$app_dir/Contents/Resources/"
done
scripts/build-summary-helper.sh "$app_dir/Contents/Helpers/SiftSummaryRuntime"
mkdir -p "$app_dir/Contents/Resources/ThirdParty"
for notice in "$app_dir/Contents/Helpers/SiftSummaryRuntime"/LICENSE* "$app_dir/Contents/Helpers/SiftSummaryRuntime"/NOTICE*; do
  [ -f "$notice" ] || continue
  mv "$notice" "$app_dir/Contents/Resources/ThirdParty/llama-$(basename "$notice")"
done
cp .build/checkouts/argmax-oss-swift/LICENSE "$app_dir/Contents/Resources/ThirdParty/Argmax-LICENSE"
cp .build/checkouts/argmax-oss-swift/NOTICES "$app_dir/Contents/Resources/ThirdParty/Argmax-NOTICES"
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
if [ -f Resources/Brand/Sift.icns ]; then
  cp Resources/Brand/Sift.icns "$app_dir/Contents/Resources/AppIcon.icns"
fi
if [ "$configuration" = release ]; then
  strip -x "$app_dir/Contents/MacOS/Sift" "$app_dir/Contents/Helpers/sift-mcp" "$app_dir/Contents/Helpers/sift-speakers"
fi
codesign --force --sign "${SIFT_SIGN_IDENTITY:--}" "$app_dir/Contents/Helpers/sift-mcp"
codesign --force --sign "${SIFT_SIGN_IDENTITY:--}" "$app_dir/Contents/Helpers/sift-speakers"
codesign --force --sign "${SIFT_SIGN_IDENTITY:--}" "$app_dir"
codesign --verify --deep --strict "$app_dir"
plutil -lint "$app_dir/Contents/Info.plist"
printf 'Built %s\n' "$app_dir"
