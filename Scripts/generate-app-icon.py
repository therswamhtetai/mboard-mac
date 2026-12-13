#!/usr/bin/env python3
"""Generate MBoardApp/AppIcon.icon (macOS Icon Composer bundle) in Notion-style B&W.

Light mode: pure white tile with the original MBoard double-arch 'm' in crisp black (#111111).
Dark mode:  Notion-style inverted near-black tile (#191919) with the 'm' in pure white (#FFFFFF).
"""

from __future__ import annotations

import json
import shutil
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
APP_DIR = ROOT_DIR / "MBoardApp"
ICON_BUNDLE = APP_DIR / "AppIcon.icon"
ASSETS_DIR = ICON_BUNDLE / "Assets"
LEGACY_ICONSET = APP_DIR / "Assets.xcassets" / "AppIcon.appiconset"

# Closed outline of MBoard's original double-arch 'm' on a 1024x1024 canvas
# (bounding box x=211..813, y=311..712; stroke width 106, rounded bottom caps r=53,
# arch centers at (388, 488) and (636, 488) with R_in=71, R_out=177).
MBOARD_MARK_PATH = (
    "M 211 659 "
    "V 488 "
    "A 177 177 0 0 1 512 361.7 "
    "A 177 177 0 0 1 813 488 "
    "V 659 "
    "A 53 53 0 0 1 707 659 "
    "V 488 "
    "A 71 71 0 0 0 565 488 "
    "V 659 "
    "A 53 53 0 0 1 459 659 "
    "V 488 "
    "A 71 71 0 0 0 317 488 "
    "V 659 "
    "A 53 53 0 0 1 211 659 Z"
)


def _svg_document(fill_hex: str) -> str:
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
        f'  <path d="{MBOARD_MARK_PATH}" fill="{fill_hex}"/>\n'
        "</svg>\n"
    )


def main() -> int:
    # Remove legacy teal AppIcon.appiconset so AppIcon.icon is the sole AppIcon source.
    if LEGACY_ICONSET.exists():
        shutil.rmtree(LEGACY_ICONSET)

    contents_assets = APP_DIR / "Assets.xcassets" / "Contents.json"
    contents_assets.parent.mkdir(parents=True, exist_ok=True)
    contents_assets.write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )

    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    (ASSETS_DIR / "mark-light.svg").write_text(_svg_document("#111111"), encoding="utf-8")
    (ASSETS_DIR / "mark-dark.svg").write_text(_svg_document("#FFFFFF"), encoding="utf-8")

    icon_doc = {
        "fill-specializations": [
            {
                "value": {
                    "solid": "extended-srgb:1.00000,1.00000,1.00000,1.00000",
                }
            },
            {
                "appearance": "dark",
                "value": {
                    "solid": "extended-srgb:0.09804,0.09804,0.09804,1.00000",
                },
            },
        ],
        "groups": [
            {
                "layers": [
                    {
                        "name": "MBoard Light Mark",
                        "image-name": "mark-light.svg",
                        "hidden-specializations": [
                            {"value": False},
                            {"appearance": "dark", "value": True},
                            {"appearance": "tinted", "value": True},
                        ],
                    },
                    {
                        "name": "MBoard Dark Mark",
                        "image-name": "mark-dark.svg",
                        "hidden-specializations": [
                            {"value": True},
                            {"appearance": "dark", "value": False},
                            {"appearance": "tinted", "value": False},
                        ],
                    },
                ],
                "shadow": {"kind": "none", "opacity": 0.0},
                "translucency": {"enabled": False, "value": 0.0},
            }
        ],
        "supported-platforms": {
            "squares": ["macOS"],
        },
    }
    (ICON_BUNDLE / "icon.json").write_text(
        json.dumps(icon_doc, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"Generated Notion B&W light/dark Icon Composer bundle at {ICON_BUNDLE}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
