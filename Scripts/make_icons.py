#!/usr/bin/env python3
"""Generate EqDebug's icon set as 32x32, 32-bit, uncompressed TGA files.

Vanilla 1.12 loads TGA and BLP, needs power-of-two sizes, and cannot render SVG.
Each icon is a white glyph on transparent black: the interface tints it with
SetVertexColor, so one file serves every state (normal, hover, selected,
disabled). Glyphs are drawn at 4x and averaged down, so edges are smooth.

    python Scripts/make_icons.py            # writes EqDebug/Assets/Icons/*.tga
    python Scripts/make_icons.py --sheet    # also writes Docs/img/icons.png

Needs Pillow at development time only. The generated files are committed, so
nobody needs Pillow to install or package the addon.
"""
from __future__ import annotations

import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "EqDebug" / "Assets" / "Icons"
SIZE = 32
SS = 4                      # supersampling factor
C = SIZE * SS               # canvas edge
W = (255, 255, 255, 255)


def s(v: float) -> float:
    """A coordinate on the 32 grid, scaled to the canvas."""
    return v * SS


def canvas():
    im = Image.new("RGBA", (C, C), (255, 255, 255, 0))
    return im, ImageDraw.Draw(im)


def line(d, pts, width):
    d.line([(s(x), s(y)) for x, y in pts], fill=W, width=int(s(width)), joint="curve")
    r = s(width) / 2
    for x, y in (pts[0], pts[-1]):
        d.ellipse([s(x) - r, s(y) - r, s(x) + r, s(y) + r], fill=W)


def ring(d, cx, cy, r, width):
    d.ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], outline=W, width=int(s(width)))


def disc(d, cx, cy, r):
    d.ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], fill=W)


def poly(d, pts):
    d.polygon([(s(x), s(y)) for x, y in pts], fill=W)


def rect(d, x0, y0, x1, y1):
    d.rectangle([s(x0), s(y0), s(x1), s(y1)], fill=W)


def clear(d, x0, y0, x1, y1):
    d.rectangle([s(x0), s(y0), s(x1), s(y1)], fill=(255, 255, 255, 0))


# --- glyphs ---------------------------------------------------------------

def record(d):
    disc(d, 16, 16, 9)


def dot(d):
    disc(d, 16, 16, 12)


def pause(d):
    rect(d, 9, 7, 13.5, 25)
    rect(d, 18.5, 7, 23, 25)


def play(d):
    poly(d, [(10, 6), (26, 16), (10, 26)])


def stop(d):
    rect(d, 8, 8, 24, 24)


def reset(d):
    # an anticlockwise arrow
    d.arc([s(6), s(6), s(26), s(26)], start=-60, end=235, fill=W, width=int(s(3)))
    poly(d, [(5.5, 4), (5.5, 13.5), (15, 12)])


def wrench(d):
    # handle and an open-ended head
    line(d, [(8, 25), (19, 14)], 4.5)
    ring(d, 21, 11, 5.2, 3.6)
    clear_poly = [(21, 11), (28, 3), (30, 8)]
    d.polygon([(s(x), s(y)) for x, y in clear_poly], fill=(255, 255, 255, 0))


def history(d):
    ring(d, 16, 16, 11, 2.6)
    line(d, [(16, 9), (16, 16), (21, 19)], 2.4)


def export(d):
    # a tray with an arrow leaving it
    line(d, [(7, 17), (7, 25), (25, 25), (25, 17)], 2.6)
    line(d, [(16, 20), (16, 5)], 2.8)
    poly(d, [(9.5, 11), (16, 4), (22.5, 11)])


def collect(d):
    # a bin
    rect(d, 6, 8, 26, 10.5)
    rect(d, 12, 5, 20, 8)
    poly(d, [(8.5, 12), (23.5, 12), (22, 27), (10, 27)])
    clear(d, 13.2, 14.5, 14.8, 24.5)
    clear(d, 17.2, 14.5, 18.8, 24.5)


def save(d):
    rect(d, 5, 5, 27, 27)
    clear(d, 10, 5, 22, 13)          # label window
    rect(d, 18, 6.5, 20.5, 11.5)     # shutter
    clear(d, 9, 17, 23, 27)
    rect(d, 11, 19, 21, 27)


def settings(d):
    # a gear: eight teeth around a ring
    for i in range(8):
        a = i * math.pi / 4
        cx, cy = 16 + math.cos(a) * 11, 16 + math.sin(a) * 11
        px, py = -math.sin(a), math.cos(a)
        ux, uy = math.cos(a), math.sin(a)
        poly(d, [
            (cx + px * 2.6 - ux * 3, cy + py * 2.6 - uy * 3), (cx - px * 2.6 - ux * 3, cy - py * 2.6 - uy * 3),
            (cx - px * 2.1 + ux * 1.5, cy - py * 2.1 + uy * 1.5), (cx + px * 2.1 + ux * 1.5, cy + py * 2.1 + uy * 1.5),
        ])
    disc(d, 16, 16, 10)
    d.ellipse([s(11.5), s(11.5), s(20.5), s(20.5)], fill=(255, 255, 255, 0))


def close(d):
    line(d, [(8, 8), (24, 24)], 3.2)
    line(d, [(24, 8), (8, 24)], 3.2)


def filt(d):
    poly(d, [(5, 7), (27, 7), (19, 17), (19, 26), (13, 23), (13, 17)])


def clear_icon(d):
    ring(d, 16, 16, 11, 2.6)
    line(d, [(10.5, 16), (21.5, 16)], 2.8)


def grip(d):
    for i in range(3):
        o = i * 7
        line(d, [(27, 14 + o), (14 + o, 27)], 2.2)


ICONS = {
    "record": record, "dot": dot, "pause": pause, "play": play, "stop": stop, "reset": reset,
    "wrench": wrench, "history": history, "export": export, "collect": collect, "save": save,
    "settings": settings, "close": close, "filter": filt, "clear": clear_icon, "grip": grip,
}


def render(name: str) -> Image.Image:
    im, d = canvas()
    ICONS[name](d)
    small = im.resize((SIZE, SIZE), Image.LANCZOS)
    # keep glyphs pure white and put the shape in the alpha channel, so tinting is exact
    px = small.load()
    for y in range(SIZE):
        for x in range(SIZE):
            a = px[x, y][3]
            px[x, y] = (255, 255, 255, a)
    return small


def write_tga(path: Path, im: Image.Image) -> None:
    """Uncompressed 32-bit TGA, bottom-left origin, 8 alpha bits: the form every
    1.12 client reads. Written by hand so the bytes do not depend on a Pillow release."""
    w, h = im.size
    header = bytes([0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0]) + w.to_bytes(2, "little") + h.to_bytes(2, "little") + bytes([32, 0x08])
    px = im.convert("RGBA").load()
    rows = []
    for y in range(h - 1, -1, -1):             # bottom row first
        row = bytearray()
        for x in range(w):
            r, g, b, a = px[x, y]
            row += bytes([b, g, r, a])
        rows.append(bytes(row))
    path.write_bytes(header + b"".join(rows))


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    images = {}
    for name in ICONS:
        im = render(name)
        write_tga(OUT / f"{name}.tga", im)
        images[name] = im
    print(f"wrote {len(images)} icons to {OUT}")
    if "--sheet" in sys.argv:
        sheet_dir = ROOT / "Docs" / "img"
        sheet_dir.mkdir(parents=True, exist_ok=True)
        cols = 8
        rows = (len(images) + cols - 1) // cols
        sheet = Image.new("RGBA", (cols * 48, rows * 48), (6, 19, 45, 255))
        for i, (name, im) in enumerate(images.items()):
            x, y = (i % cols) * 48 + 8, (i // cols) * 48 + 8
            sheet.alpha_composite(im, (x, y))
        sheet = sheet.resize((sheet.width * 2, sheet.height * 2), Image.NEAREST)
        sheet.save(sheet_dir / "icons.png")
        print("wrote", sheet_dir / "icons.png")
    return 0


if __name__ == "__main__":
    sys.exit(main())
