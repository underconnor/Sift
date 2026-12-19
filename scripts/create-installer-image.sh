#!/bin/bash
# Build the image layout. package-distribution.sh signs and verifies the release artifact.
set -euo pipefail
app=$1
volume=$2
image=$3
root=$(cd "$(dirname "$0")/.." && pwd)
python="${SIFT_DMG_PYTHON:-python3}"
work=$(mktemp -d)
mount="$work/volume"
mounted=false
cleanup() {
  if $mounted; then hdiutil detach "$mount" -quiet || return; fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir "$mount"
size_kb=$(du -sk "$app" | cut -f1)
# Allow for HFS+ metadata, the volume art, and allocation-block rounding.
hdiutil create -quiet -type SPARSE -size "$((size_kb + 32768))k" -fs HFS+ -volname "$volume" "$work/Sift.sparseimage"
hdiutil attach -readwrite -mountpoint "$mount" -nobrowse -noautoopen -quiet "$work/Sift.sparseimage"
mounted=true
touch "$mount/.metadata_never_index"
ditto --noqtn "$app" "$mount/Sift.app"
ln -s /Applications "$mount/Applications"
mkdir "$mount/.background"
cp "$root/Resources/Installer/Background.tiff" "$mount/.background/Installer.tiff"
cp "$app/Contents/Resources/AppIcon.icns" "$mount/.VolumeIcon.icns"
/usr/bin/SetFile -a C "$mount"
"$python" "$root/scripts/installer-layout.py" write "$mount"
hdiutil detach "$mount" -quiet
mounted=false
hdiutil convert -quiet -format UDZO "$work/Sift.sparseimage" -o "$image"
