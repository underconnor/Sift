#!/bin/sh
# Render the original artwork using tools included with macOS.
set -eu
brand_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/sift-icon.XXXXXXXX")
trap 'rm -rf "$work_dir"' EXIT
iconset="$work_dir/Sift.iconset"
mkdir "$iconset"

sips -s format png "$brand_dir/Sift.svg" --out "$work_dir/master.png" >/dev/null
for points in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((points * scale))
        suffix=""
        if [ "$scale" -eq 2 ]; then suffix="@2x"; fi
        output="$iconset/icon_${points}x${points}$suffix.png"
        if [ "$pixels" -eq 16 ]; then
            sips -s format png "$brand_dir/Sift-16.svg" --out "$output" >/dev/null
        elif [ "$pixels" -eq 1024 ]; then
            cp "$work_dir/master.png" "$output"
        else
            sips -z "$pixels" "$pixels" "$work_dir/master.png" --out "$output" >/dev/null
        fi
    done
done

iconutil -c icns -o "$work_dir/Sift.icns" "$iconset"
cp "$work_dir/master.png" "$brand_dir/Sift-1024.png"
cp "$iconset/icon_128x128.png" "$brand_dir/Sift-128.png"
cp "$work_dir/Sift.icns" "$brand_dir/Sift.icns"
