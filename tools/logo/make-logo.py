#!/usr/bin/env python3
"""Draw the Carrel boot logo as pixel art: "Carrel" in a script font with hard
pixel edges, the last letter running into one ink stroke that ends at a quill.
Usage: make-logo.py FONT.ttf OUT.png [pixel_size] [block_size]"""
import math
import sys
from PIL import Image, ImageDraw, ImageFont

font_file = sys.argv[1] if len(sys.argv) > 1 else "dancing-script.ttf"
DARK, MID = 59, 150

def build(with_v1=False, px=26, block=6, out="logo.png"):
    f = ImageFont.truetype(font_file, px)
    W, H = px * 12, px * 4
    ink = Image.new("L", (W, H), 0)            # 1 = dark, 2 = mid (drawn as palette indices)
    d = ImageDraw.Draw(ink); d.fontmode = "1"
    ox, oy = px // 2, px
    d.text((ox, oy), "Carrel", font=f, fill=1)
    # end of the "l": rightmost inked pixel; take the lowest pixel in that column
    probe = Image.new("L", (W, H), 0); ImageDraw.Draw(probe).text((ox, oy), "a", font=f, fill=1)
    base = probe.getbbox()[3] - 1
    # the l's own pixels: "Carrel" minus "Carre"
    pre = Image.new("L", (W, H), 0); ImageDraw.Draw(pre).text((ox, oy), "Carre", font=f, fill=1)
    edge = pre.getbbox()[2] - 2               # right edge of "Carre"; the l lives past it
    lpix = {(x, y) for y in range(H) for x in range(edge, W) if ink.getpixel((x, y)) and not pre.getpixel((x, y))}
    # bottom of the l's stem: the lowest point of the letter
    low_y = max(y for x, y in lpix)
    low_xs = sorted(x for x, y in lpix if y == low_y)
    sx, sy = max(low_xs), low_y
    # remove only the l's little upturned exit hook, so the tail is one stroke
    for (x, y) in lpix:
        if x > sx and y >= low_y - 5:
            ink.putpixel((x, y), 0)
    x0, y0 = sx, sy
    nib = (sx + int(px * 1.75), base - int(px * 0.10))
    # one smooth curve: leaves the l heading right and down, sweeps under, rises to the nib
    P = [(sx, sy), (sx + px * 0.55, sy + px * 0.42), (nib[0] - px * 0.45, sy + px * 0.50), nib]
    pts = []
    for i in range(0, 401):
        t = i / 400
        x = sum(c * P[k][0] for k, c in enumerate(((1-t)**3, 3*(1-t)**2*t, 3*(1-t)*t*t, t**3)))
        y = sum(c * P[k][1] for k, c in enumerate(((1-t)**3, 3*(1-t)**2*t, 3*(1-t)*t*t, t**3)))
        pts.append((round(x), round(y)))
        if t < 0.35:                      # thicker where it leaves the letter, thinning out like a pen
            pts.append((round(x), round(y) + 1))
    for p in pts:
        ink.putpixel(p, 1)
    # quill: shaft from nib up and to the right; feather vane drawn around it
    ang = math.radians(-62)                    # pointing up-right, fairly upright
    L = px * 1.8
    ux, uy = math.cos(ang), math.sin(ang)      # along the shaft
    nx, ny = -uy, ux                           # perpendicular
    def vane(t, side):                         # half-width of the feather at position t (0 nib .. 1 tip)
        if t < 0.30: return 0
        s = (t - 0.30) / 0.70
        w = math.sin(math.pi * (0.15 + 0.85 * s)) ** 0.6 if s < 1 else 0
        notch = 1.5 if int(t * 22) % 5 == 0 and side > 0 and 0.4 < t < 0.9 else 0   # a few split barbs
        return max(0, w * (px * (0.20 if side > 0 else 0.11)) - notch)
    cells = {}
    for yy in range(int(nib[1] - L - 4), int(nib[1] + 4)):
        for xx in range(int(nib[0] - 6), int(nib[0] + L + 6)):
            vx, vy = xx - nib[0], yy - nib[1]
            t = (vx * ux + vy * uy) / L
            dist = vx * nx + vy * ny - (px * 0.18) * t * t     # a gentle curve to the feather
            if 0 <= t <= 1:
                if abs(dist) <= 0.5: cells[(xx, yy)] = 1                      # shaft
                elif 0 < dist <= vane(t, 1) or 0 > dist >= -vane(t, -1): cells[(xx, yy)] = 2
    # outline the vane in dark: vane pixels touching empty space
    for (xx, yy), v in list(cells.items()):
        if v == 2 and any((xx+a, yy+b) not in cells for a, b in ((1,0),(-1,0),(0,1),(0,-1))):
            cells[(xx, yy)] = 1
    for (xx, yy), v in cells.items():
        if 0 <= xx < W and 0 <= yy < H: ink.putpixel((xx, yy), v)
    if with_v1:
        GLY = {"v": ["   ", "   ", "x x", "x x", " x "], "1": [" x ", "xx ", " x ", " x ", "xxx"]}
        S = 2
        vx0, vy0 = nib[0] + int(px * 0.30), base + 1
        for ch in "v1":
            for r, row in enumerate(GLY[ch]):
                for c, cell in enumerate(row):
                    if cell == "x":
                        for a in range(S):
                            for bb_ in range(S): ink.putpixel((vx0 + c*S + a, vy0 - 5*S + r*S + bb_), 2)
            vx0 += 4 * S
    # render
    b = ink.getbbox(); ink = ink.crop((b[0]-2, b[1]-2, b[2]+2, b[3]+2))
    rgba = Image.new("RGBA", ink.size, (0,0,0,0))
    for y in range(ink.height):
        for x in range(ink.width):
            v = ink.getpixel((x, y))
            if v: g = DARK if v == 1 else MID; rgba.putpixel((x, y), (g, g, g, 255))
    rgba = rgba.resize((rgba.width * block, rgba.height * block), Image.NEAREST)
    rgba.save(out); return rgba

if __name__ == "__main__":
    out = sys.argv[2] if len(sys.argv) > 2 else "logo.png"
    px = int(sys.argv[3]) if len(sys.argv) > 3 else 26
    block = int(sys.argv[4]) if len(sys.argv) > 4 else 6
    img = build(False, px, block, out)
    print(out, img.size)
