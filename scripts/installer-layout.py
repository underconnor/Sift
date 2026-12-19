#!/usr/bin/env python3
"""Write Finder's per-volume settings and read them back from the final image."""
import os
from pathlib import Path
import sys

try:
    from ds_store import DSStore
    from mac_alias import Alias
except ImportError:
    sys.exit("Install Resources/Installer/requirements.txt into the packaging Python environment (SIFT_DMG_PYTHON).")

WINDOW = {
    "WindowBounds": "{{140, 140}, {564, 374}}",
    "ShowToolbar": False,
    "ShowSidebar": False,
    "ContainerShowSidebar": False,
    "ShowStatusBar": False,
    "ShowPathbar": False,
    "ShowTabView": False,
    "PreviewPaneVisibility": False,
    "SidebarWidth": 0,
}
ICONS = {
    "viewOptionsVersion": 1,
    "backgroundType": 2,
    # Finder ignores the entire icon view plist if the RGB defaults are absent.
    "backgroundColorRed": 1.0,
    "backgroundColorGreen": 1.0,
    "backgroundColorBlue": 1.0,
    "arrangeBy": "none",
    "labelOnBottom": True,
    "iconSize": 96.0,
    "textSize": 13.0,
    "showIconPreview": False,
    "showItemInfo": False,
    "gridOffsetX": 0.0,
    "gridOffsetY": 0.0,
    "gridSpacing": 100.0,
    "scrollPositionX": 0.0,
    "scrollPositionY": 0.0,
}
POSITIONS = {"Sift.app": (151, 186), "Applications": (413, 186)}
BACKGROUND = ".background/Installer.tiff"


def write_layout(mount):
    alias = Alias.for_file(str(mount / BACKGROUND))
    # Keep temp build paths out of the shipped alias; retain the volume name, creation date and CNIDs.
    alias.volume.posix_path = b"/Volumes/" + alias.volume.name
    with DSStore.open(str(mount / ".DS_Store"), "w+") as store:
        root = store["."]
        root["vSrn"] = ("long", 1)
        root["icvl"] = ("type", b"icnv")
        root["bwsp"] = WINDOW
        root["icvp"] = {**ICONS, "backgroundImageAlias": alias.to_bytes()}
        for filename, point in POSITIONS.items():
            store[filename]["Iloc"] = point


def verify_layout(mount):
    with DSStore.open(str(mount / ".DS_Store"), "r") as store:
        root = store["."]
        options = root["icvp"]
        alias = Alias.from_bytes(options.pop("backgroundImageAlias"))
        correct = (
            root["icvl"] == (b"type", b"icnv")
            and root["bwsp"] == WINDOW and options == ICONS
            and all(store[name]["Iloc"] == point for name, point in POSITIONS.items())
            and alias.target.posix_path == "/" + BACKGROUND
            and alias.target.cnid == (mount / BACKGROUND).stat().st_ino
            and alias.volume.posix_path == "/Volumes/" + alias.volume.name
        )
        if not correct:
            sys.exit("Invalid Finder window, icon locations or background reference on the mounted image.")
    if os.readlink(mount / "Applications") != "/Applications" or not (mount / "Sift.app").is_dir():
        sys.exit("Missing installer items on the mounted image.")
    print("Verified 564 × 374 Finder icon view, both installation items and the embedded background alias.")


if __name__ == "__main__":
    action, mount_path = sys.argv[1:]
    mount = Path(mount_path).resolve()
    if not os.path.ismount(mount):
        sys.exit("Pass a mounted image root.")
    if action == "write":
        write_layout(mount)
    elif action == "verify":
        verify_layout(mount)
    else:
        sys.exit("Expected write or verify.")
