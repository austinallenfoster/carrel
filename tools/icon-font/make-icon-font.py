#!/usr/bin/env python3
"""Build the small icon font for the top bar: the Bluetooth symbol (ᛒ, U+16D2), which
the usual fonts don't include, and Carrel's pixel quill (U+E000), which opens the panel.
Usage: make-icon-font.py OUT.ttf"""
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

STROKE = 84
# The Bluetooth mark as one zigzag line (font units; 1000 per em, letters ~730 tall).
POINTS = [(130, 190), (540, 560), (340, 740), (340, -10), (540, 170), (130, 540)]

# The quill from the boot-screen logo, as pixels (# = filled), top row first.
QUILL = """
...........##
.........####
........#####
.......#####.
......######.
.....#####...
....#####....
....####.....
...####......
...##........
..#..........
.#...........
#............
"""
PIXEL = 62          # font units per pixel
QUILL_BOTTOM = -60  # a touch below the baseline, like the logo's quill


def square(pen, x, y, size):
    # clockwise, for TrueType
    pen.moveTo((x, y))
    pen.lineTo((x, y + size))
    pen.lineTo((x + size, y + size))
    pen.lineTo((x + size, y))
    pen.closePath()


def quill_glyph():
    rows = [r for r in QUILL.strip().splitlines()]
    pen = TTGlyphPen(None)
    for i, row in enumerate(rows):
        y = QUILL_BOTTOM + (len(rows) - 1 - i) * PIXEL
        for j, c in enumerate(row):
            if c == "#":
                square(pen, 40 + j * PIXEL, y, PIXEL)
    width = 40 * 2 + max(len(r) for r in rows) * PIXEL
    return pen.glyph(), width


def segment(pen, a, b, w):
    (x1, y1), (x2, y2) = a, b
    dx, dy = x2 - x1, y2 - y1
    n = (dx * dx + dy * dy) ** 0.5
    ux, uy = dx / n, dy / n
    h = w / 2
    x1, y1, x2, y2 = x1 - ux * h, y1 - uy * h, x2 + ux * h, y2 + uy * h   # square ends fill the corners
    px, py = -uy * h, ux * h
    quad = [(x1 + px, y1 + py), (x2 + px, y2 + py), (x2 - px, y2 - py), (x1 - px, y1 - py)]
    # TrueType wants clockwise outer contours
    area = sum(quad[i][0] * quad[(i + 1) % 4][1] - quad[(i + 1) % 4][0] * quad[i][1] for i in range(4))
    if area > 0:
        quad.reverse()
    pen.moveTo(tuple(round(v) for v in quad[0]))
    for pt in quad[1:]:
        pen.lineTo(tuple(round(v) for v in pt))
    pen.closePath()


def main(out):
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder([".notdef", "bluetooth", "quill"])
    fb.setupCharacterMap({0x16D2: "bluetooth", 0xE000: "quill"})
    empty = TTGlyphPen(None)
    pen = TTGlyphPen(None)
    for a, b in zip(POINTS, POINTS[1:]):
        segment(pen, a, b, STROKE)
    quill, quill_width = quill_glyph()
    fb.setupGlyf({".notdef": empty.glyph(), "bluetooth": pen.glyph(), "quill": quill})
    fb.setupHorizontalMetrics({".notdef": (500, 0), "bluetooth": (680, 80), "quill": (quill_width, 40)})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({"familyName": "Carrel Icons", "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
    fb.setupPost()
    fb.save(out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "carrel-icons.ttf")
