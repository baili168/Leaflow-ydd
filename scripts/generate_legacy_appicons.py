#!/usr/bin/env python3
"""Generate the classic iOS app icon catalog from the repository's app artwork."""
import json
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "Leaflow/Assets.xcassets/AppIcon.appiconset"
SLOTS = {
    "iphone": [(20, 2), (20, 3), (29, 2), (29, 3), (40, 2), (40, 3), (60, 2), (60, 3)],
    "ipad": [(20, 1), (20, 2), (29, 1), (29, 2), (40, 1), (40, 2), (76, 1), (76, 2), (83.5, 2)],
    "ios-marketing": [(1024, 1)],
}


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with Image.open(ROOT / "assets/app-icon.png") as source:
        artwork = source.convert("RGBA")
        # Classic app icons must be opaque; the system supplies their corner mask.
        background = Image.new("RGBA", artwork.size, (10, 103, 119, 255))
        background.alpha_composite(artwork)
        artwork = background.convert("RGB")
        images = []
        for idiom, slots in SLOTS.items():
            for size, scale in slots:
                pixels = int(size * scale)
                filename = f"icon-{pixels}.png"
                artwork.resize((pixels, pixels), Image.Resampling.LANCZOS).save(OUTPUT / filename)
                images.append({"idiom": idiom, "size": f"{size}x{size}", "scale": f"{scale}x", "filename": filename})
    (OUTPUT / "Contents.json").write_text(
        json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
