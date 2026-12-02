# Sift brand

<img src="../Resources/Brand/Sift-128.png" width="128" height="128" alt="A blue-black tape folds into an S on an off-white tile.">

A single length of recording tape folds into an **S**. Its ends form two straight rules. A darker reverse gives the fold its depth. The blue-black ink belongs to the icon. Inside the app, use the person’s system accent and selection colors.

## Artwork

| File | Use |
| --- | --- |
| [Sift.icns](../Resources/Brand/Sift.icns) | The build script copies this file to `Contents/Resources/AppIcon.icns`. The app’s `CFBundleIconFile` is `AppIcon`. |
| [Sift-1024.png](../Resources/Brand/Sift-1024.png) | Transparent sRGB master for the README, release notes and other raster placements. |
| [Sift.svg](../Resources/Brand/Sift.svg) | Original editable vector. Retain the transparent padding when placing the entire app icon. |
| [Sift-16.svg](../Resources/Brand/Sift-16.svg) | Optical drawing for the 16-pixel representation. The upper and lower strokes meet full pixel rows. |

The tile grades from white to `#E4E6E5`. The lit tape face starts at `#355F78`, and the reverse turns to `#163B53`. The artwork is drawn from Bézier paths in this repository.

## Export and verification

Run [export-icon.sh](../Resources/Brand/export-icon.sh) on macOS to regenerate the PNG master, 128 px preview and ICNS with `sips` and `iconutil`. The ICNS carries 1× and 2× representations at 16, 32, 128, 256 and 512 points.

The exports were regenerated from the vector sources and compared byte for byte on the same Mac. All ten ICNS representations were decoded and checked for dimensions and transparency. The 1024-pixel representation also matched the PNG master pixel for pixel. The artwork was inspected against light and dark backgrounds down to 16 pixels. Finder and Dock placement in the packaged app require an integration check.
