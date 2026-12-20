#!/usr/bin/env python3
"""Draw the CookShelf icon (an open cookbook with a bookmark ribbon and a heart)
and write every size the app needs: docs/icon.svg, the Android launcher icons
and the web icons. Needs Pillow:  python scripts/make_icons.py
"""

import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "app/android/app/src/main/res"
WEB = ROOT / "app/web"

TOP, BOTTOM = (242, 161, 74), (180, 80, 26)  # background gradient
UP = -40  # moves the drawing so it is centred in the 512 square


def mirror(points):
    return [(512 - x, y) for x, y in points]


def heart(cx, cy, size):
    points = []
    for step in range(72):
        t = 2 * math.pi * step / 72
        x = 16 * math.sin(t) ** 3
        y = 13 * math.cos(t) - 5 * math.cos(2 * t) - 2 * math.cos(3 * t) - math.cos(4 * t)
        points.append((cx + x * size / 34, cy - y * size / 34))
    return points


def band(x1, y1, x2, y2, thickness=9):
    return [(x1, y1 - thickness / 2), (x2, y2 - thickness / 2), (x2, y2 + thickness / 2), (x1, y1 + thickness / 2)]


COVER_LEFT = [(104, 168), (256, 196), (256, 388), (104, 360)]
PAGE_LEFT = [(118, 176), (256, 204), (256, 370), (118, 348)]
SHAPES = [  # (points, colour), back to front, in a 512 square
    (COVER_LEFT, "#5a2e17"),
    (mirror(COVER_LEFT), "#5a2e17"),
    (PAGE_LEFT, "#fff3e0"),
    (mirror(PAGE_LEFT), "#fffaf0"),
    ([(250, 204), (262, 204), (262, 370), (250, 370)], "#e6c9a3"),
    (band(142, 222, 238, 240), "#d9a679"),
    (band(142, 256, 238, 274), "#d9a679"),
    (band(142, 290, 238, 308), "#d9a679"),
    (band(142, 324, 214, 338), "#d9a679"),
    (heart(326, 252, 74), "#d64541"),
    (band(282, 306, 372, 290), "#d9a679"),
    (band(282, 336, 350, 323), "#d9a679"),
    ([(296, 366), (332, 366), (332, 428), (314, 412), (296, 428)], "#d64541"),  # ribbon
]


def shifted(points):
    return [(x, y + UP) for x, y in points]


def background(size):
    image = Image.new("RGB", (size, size))
    pixels = image.load()
    for y in range(size):
        for x in range(size):
            t = (x + y) / (2 * size - 2)
            pixels[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM))
    return image


def foreground(size, scale=1.0):
    """The book on a transparent square, `scale` of its natural size."""
    factor = 4  # drawn large, then shrunk, for smooth edges
    big = size * factor
    layer = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    k = big / 512 * scale
    offset = big * (1 - scale) / 2
    for points, colour in SHAPES:
        draw.polygon([(x * k + offset, y * k + offset) for x, y in shifted(points)], fill=colour)
    return layer.resize((size, size), Image.LANCZOS)


def rounded(image, radius_ratio=112 / 512):
    size = image.size[0]
    mask = Image.new("L", (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1), radius=size * 4 * radius_ratio, fill=255)
    out = image.convert("RGBA")
    out.putalpha(mask.resize((size, size), Image.LANCZOS))
    return out


def full(size, scale=1.0, round_corners=True):
    image = background(size).convert("RGBA")
    image.alpha_composite(foreground(size, scale))
    return rounded(image) if round_corners else image


def svg():
    def d(points):
        return "M" + " L".join(f"{x:.1f} {y:.1f}" for x, y in shifted(points)) + " Z"

    paths = "".join(f'<path d="{d(p)}" fill="{c}"/>' for p, c in SHAPES)
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512"><defs>'
        '<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">'
        f'<stop offset="0" stop-color="#{TOP[0]:02x}{TOP[1]:02x}{TOP[2]:02x}"/>'
        f'<stop offset="1" stop-color="#{BOTTOM[0]:02x}{BOTTOM[1]:02x}{BOTTOM[2]:02x}"/>'
        f'</linearGradient></defs><rect width="512" height="512" rx="112" fill="url(#bg)"/>{paths}</svg>\n'
    )


def main():
    (ROOT / "docs/icon.svg").write_text(svg())
    for folder, launcher, layers in [("mdpi", 48, 108), ("hdpi", 72, 162), ("xhdpi", 96, 216),
                                     ("xxhdpi", 144, 324), ("xxxhdpi", 192, 432)]:
        target = RES / f"mipmap-{folder}"
        full(launcher).save(target / "ic_launcher.png")
        background(layers).save(target / "ic_launcher_background.png")
        # Adaptive icons crop to about two thirds: keep the book inside.
        foreground(layers, 0.9).save(target / "ic_launcher_foreground.png")
    for size in (192, 512):
        full(size).save(WEB / "icons" / f"Icon-{size}.png")
        full(size, 0.85, round_corners=False).save(WEB / "icons" / f"Icon-maskable-{size}.png")
    full(64).save(WEB / "favicon.png")


if __name__ == "__main__":
    main()
