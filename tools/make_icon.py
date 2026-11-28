"""Clodex's app icon from the owner's picture (26.11.2026): the rounded square cut out, the white field around it filled
with the square's own edge colour, so the 1024×1024 picture is opaque everywhere — macOS 26 rounds the corners itself and
puts a transparent-cornered icon on a grey plate (a lesson of an earlier app). Then every size of AppIcon.appiconset.

Usage: python3 -B tools/make_icon.py SOURCE.webp|png
"""
import json
from pathlib import Path
import sys

from PIL import Image, ImageDraw, ImageFilter

ICONSET = Path(__file__).resolve().parents[1] / "Clodex" / "Assets.xcassets" / "AppIcon.appiconset"
SIZES = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]


def square(src):
    """The owner's picture is a rounded square on a transparent field: the square is where alpha is high."""
    rgba = src.convert("RGBA")
    alpha = rgba.getchannel("A")
    left, top, right, bottom = alpha.point(lambda v: 255 if v > 200 else 0).getbbox()
    inset = round(0.010 * (right - left))                # the square's darker rim stays out
    box = (left + inset, top + inset, right - inset, bottom - inset)
    img, alpha = rgba.convert("RGB").crop(box), alpha.crop(box)
    side = min(img.size)
    img, alpha = img.resize((side, side), Image.LANCZOS), alpha.resize((side, side), Image.LANCZOS)
    # the rounded corners (transparent or soft) and the rim inside them: filled from their opaque neighbours
    keep = alpha.point(lambda v: 255 if v > 250 else 0).filter(ImageFilter.MinFilter(9))
    filled = img.copy()
    for radius in (4, 12, 32, 80, 200):
        num = Image.composite(filled, Image.new("RGB", img.size), keep).filter(ImageFilter.GaussianBlur(radius))
        den = keep.filter(ImageFilter.GaussianBlur(radius))
        n, d, f, k = num.load(), den.load(), filled.load(), keep.load()
        for y in range(side):
            for x in range(side):
                if not k[x, y] and d[x, y] > 4:
                    scale = 255 / d[x, y]
                    r, g, b = n[x, y]
                    f[x, y] = (min(255, int(r * scale)), min(255, int(g * scale)), min(255, int(b * scale)))
                    k[x, y] = 255
    return filled.resize((1024, 1024), Image.LANCZOS)


def main():
    icon = square(Image.open(sys.argv[1]))
    ICONSET.mkdir(parents=True, exist_ok=True)
    images = []
    for size, scale in SIZES:
        name = f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
        icon.resize((size * scale, size * scale), Image.LANCZOS).save(ICONSET / name)
        images.append({"idiom": "mac", "size": f"{size}x{size}", "scale": f"{scale}x", "filename": name})
    (ICONSET / "Contents.json").write_text(json.dumps({"images": images, "info": {"version": 1, "author": "xcode"}},
                                                      indent=1))
    (ICONSET.parent / "Contents.json").write_text(json.dumps({"info": {"version": 1, "author": "xcode"}}, indent=1))
    print(ICONSET)


if __name__ == "__main__":
    main()
