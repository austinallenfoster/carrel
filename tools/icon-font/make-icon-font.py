#!/usr/bin/env python3
"""Build the small icon font for the top bar ("Haint Blue Icons", an internal name). The ghost is
Haint Blue's (tools/logo/ghost.svg); the other icons are pixel art, drawn so that at the
bar's icon size (12.1 pt, as carrel-status asks for it) one pixel here is one pixel on
screen: crisp, no blur.

  U+16D2  Bluetooth (ᛒ, which the usual fonts don't include; a line drawing, not pixels)
  U+E000  the ghost (opens the panel)
  U+E001  Wi-Fi                      U+E003  charging bolt
  U+E010 to U+E01D  the battery, empty to full (14 steps)
  U+E020  Docs   U+E021  Word   U+E022  LibreOffice Writer   (a page with its letter:
          plain shapes of Haint Blue's own, not the companies' logos)
  U+E004  the speaker, sounding        U+E005  the speaker with a slash (sound off)
  U+E030 to U+E040  the volume, empty to full (16 steps)

Usage: make-icon-font.py OUT.ttf"""
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

UNITS = 1000
PIXEL = 62          # font units per pixel: 1000/62 = 16.1 px per em = 12.1 pt at 96 dpi
SIDE = 40           # space either side of each icon, in font units


WIFI = """
.....#####.....
...##.....##...
.##.........##.
#....#####....#
...##.....##...
..#.........#..
.....#####.....
....#.....#....
...............
.......#.......
......###......
.......#.......
"""

BOLT = """
....##
...##.
..##..
.####.
..##..
.##...
##....
"""

SPEAKER = """
......#.
.....##.
....#.#.
####..#.
#.....#.
#.....#.
####..#.
....#.#.
.....##.
......#.
"""


def speaker(sounding):
    """The speaker: with two waves while it sounds, or crossed by a slash (a pixel of
    space beside the slash, so it reads as a slash, not part of the speaker)."""
    body = SPEAKER.strip().splitlines()
    if sounding:
        w, h = 15, 12
        grid = [["."] * w for _ in range(h)]
        for y, row in enumerate(body):
            for x, c in enumerate(row):
                if c == "#":
                    grid[y + 1][x] = "#"
        for x, y in ((9, 4), (10, 5), (10, 6), (9, 7),
                     (11, 2), (12, 3), (13, 4), (13, 5), (13, 6), (13, 7), (12, 8), (11, 9)):
            grid[y + 1][x] = "#"
    else:
        w = h = 12
        grid = [["."] * w for _ in range(h)]
        for y, row in enumerate(body):
            for x, c in enumerate(row):
                if c == "#":
                    grid[y + 1][x + 2] = "#"
        for i in range(h):
            if i + 1 < w:
                grid[i][i + 1] = "."
            grid[i][i] = "#"
    return "\n".join("".join(r) for r in grid)


# The volume: a bar two pixels a step, solid as far as the volume goes and a thin line after.
VOLUME_STEPS = 16


def volume(level):
    w, h = 2 * VOLUME_STEPS, 5
    rows = []
    for y in range(h):
        row = ""
        for x in range(w):
            filled = x < 2 * level
            end = x in (0, w - 1)
            if filled:
                on = not (end and y in (0, h - 1))   # rounded ends
            else:
                on = y == h // 2
            row += "#" if on else "."
        rows.append(row)
    return "\n".join(rows)


# The battery: an outline with a nub, filled from the left in 13 steps.
BATTERY_W, BATTERY_H, BATTERY_INNER = 19, 10, 13


def battery(level):
    rows = []
    for y in range(BATTERY_H):
        row = ""
        for x in range(BATTERY_W):
            edge = y in (0, BATTERY_H - 1) and x <= BATTERY_W - 3
            side = x in (0, BATTERY_W - 3)
            nub = x >= BATTERY_W - 2 and 3 <= y <= BATTERY_H - 4
            inside = 2 <= x < 2 + level and 2 <= y <= BATTERY_H - 3
            row += "#" if edge or side or nub or inside else "."
        rows.append(row)
    return "\n".join(rows)


LETTERS = {
    "D": ["####.", "#...#", "#...#", "#...#", "#...#", "####."],
    "W": ["#...#", "#...#", "#.#.#", "#.#.#", "##.##", "#...#"],
    "L": ["#....", "#....", "#....", "#....", "#....", "#####"],
}


def page(letter):
    """A page with a folded corner and a letter in it, 11 wide by 14 tall."""
    w, h, fold = 11, 14, 4
    grid = [["."] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            on_edge = x == 0 or y == h - 1 or (x == w - 1 and y >= fold) or (y == 0 and x <= w - 1 - fold)
            diagonal = x - (w - 1 - fold) == y and 0 <= y <= fold
            fold_line = (y == fold and x >= w - 1 - fold) or (x == w - 1 - fold and y <= fold)
            if on_edge or diagonal or fold_line:
                grid[y][x] = "#"
    for i, row in enumerate(LETTERS[letter]):
        for j, c in enumerate(row):
            if c == "#":
                grid[6 + i][3 + j] = "#"
    return "\n".join("".join(r) for r in grid)


def square(pen, x, y, size):
    pen.moveTo((x, y))           # clockwise, for TrueType
    pen.lineTo((x, y + size))
    pen.lineTo((x + size, y + size))
    pen.lineTo((x + size, y))
    pen.closePath()


def pixel_glyph(art, bottom):
    rows = art.strip().splitlines()
    pen = TTGlyphPen(None)
    for i, row in enumerate(rows):
        y = bottom + (len(rows) - 1 - i) * PIXEL
        for j, c in enumerate(row):
            if c == "#":
                square(pen, SIDE + j * PIXEL, y, PIXEL)
    return pen.glyph(), SIDE * 2 + max(len(r) for r in rows) * PIXEL


# Bluetooth: one zigzag line (font units; letters ~730 tall).
BT_STROKE = 84
BT_POINTS = [(130, 190), (540, 560), (340, 740), (340, -10), (540, 170), (130, 540)]


def segment(pen, a, b, w):
    (x1, y1), (x2, y2) = a, b
    dx, dy = x2 - x1, y2 - y1
    n = (dx * dx + dy * dy) ** 0.5
    ux, uy = dx / n, dy / n
    h = w / 2
    x1, y1, x2, y2 = x1 - ux * h, y1 - uy * h, x2 + ux * h, y2 + uy * h   # square ends fill the corners
    px, py = -uy * h, ux * h
    quad = [(x1 + px, y1 + py), (x2 + px, y2 + py), (x2 - px, y2 - py), (x1 - px, y1 - py)]
    area = sum(quad[i][0] * quad[(i + 1) % 4][1] - quad[(i + 1) % 4][0] * quad[i][1] for i in range(4))
    if area > 0:
        quad.reverse()
    pen.moveTo(tuple(round(v) for v in quad[0]))
    for pt in quad[1:]:
        pen.lineTo(tuple(round(v) for v in pt))
    pen.closePath()


def ghost_glyph():
    """Haint Blue's ghost from tools/logo/ghost.svg, 14 px tall at the bar's icon size."""
    import os, re
    from fontTools.pens.cu2quPen import Cu2QuPen
    from fontTools.pens.transformPen import TransformPen
    from fontTools.svgLib.path import parse_path
    svg = open(os.path.join(os.path.dirname(__file__), "..", "logo", "ghost.svg")).read()
    d = re.search(r' d="([^"]+)"', svg).group(1)
    scale, bottom = 870 / 194, -110
    pen = TTGlyphPen(None)
    # SVG runs top-down, fonts bottom-up: flip, and stand the hem on `bottom`
    tp = TransformPen(Cu2QuPen(pen, 1.0, reverse_direction=True), (scale, 0, 0, -scale, SIDE, bottom + 194 * scale))
    parse_path(d, tp)
    return pen.glyph(), round(150 * scale) + SIDE * 2


def main(out):
    # name: (codepoint, pixel art, bottom in font units). Bottoms put each icon's middle
    # on the middle of the bar's text.
    icons = {
        "wifi": (0xE001, WIFI, -124),
        "bolt": (0xE003, BOLT, 0),
        "doc-docs": (0xE020, page("D"), -186),
        "doc-word": (0xE021, page("W"), -186),
        "doc-libreoffice": (0xE022, page("L"), -186),
        "speaker": (0xE004, speaker(True), -124),
        "speaker-off": (0xE005, speaker(False), -124),
    }
    for level in range(VOLUME_STEPS + 1):
        icons[f"volume{level}"] = (0xE030 + level, volume(level), 124)
    for level in range(BATTERY_INNER + 1):
        icons[f"battery{level}"] = (0xE010 + level, battery(level), -62)
    order = [".notdef", "bluetooth", "ghost"] + list(icons)
    fb = FontBuilder(UNITS, isTTF=True)
    fb.setupGlyphOrder(order)
    cmap = {0x16D2: "bluetooth"}
    glyphs = {".notdef": TTGlyphPen(None).glyph()}
    metrics = {".notdef": (500, 0)}
    pen = TTGlyphPen(None)
    for a, b in zip(BT_POINTS, BT_POINTS[1:]):
        segment(pen, a, b, BT_STROKE)
    glyphs["bluetooth"], metrics["bluetooth"] = pen.glyph(), (680, 80)
    glyphs["ghost"], width = ghost_glyph()
    metrics["ghost"] = (width, SIDE)
    cmap[0xE000] = "ghost"
    for name, (cp, art, bottom) in icons.items():
        glyph, width = pixel_glyph(art, bottom)
        glyphs[name], metrics[name] = glyph, (width, SIDE)
        cmap[cp] = name
    fb.setupCharacterMap(cmap)
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({"familyName": "Haint Blue Icons", "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
    fb.setupPost()
    fb.save(out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "carrel-icons.ttf")
