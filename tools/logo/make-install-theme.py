#!/usr/bin/env python3
"""Draws the Carrel install screen's pictures into iso/carrel-ui/theme/: the logo, the
progress bar's track and fill, the pixel quill at its tip, and every message (the install
screen has no font of its own, so each line of text is a picture). Run from the repo root."""
from PIL import Image, ImageDraw, ImageFont

OUT = "iso/carrel-ui/theme/"
INK, MUTED, TRACK = (29, 28, 26), (138, 133, 123), (222, 218, 209)
FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
BAR_W, BAR_H = 520, 6

logo = Image.open("package/usr/share/plymouth/themes/carrel/logo.png").convert("RGBA")
s = 440 / logo.width
logo.resize((round(logo.width * s), round(logo.height * s)), Image.NEAREST).save(OUT + "logo.png")

def bar(color, name):
    im = Image.new("RGBA", (BAR_W, BAR_H), (0, 0, 0, 0))
    ImageDraw.Draw(im).rounded_rectangle([0, 0, BAR_W - 1, BAR_H - 1], radius=BAR_H // 2, fill=color + (255,))
    im.save(OUT + name)
bar(TRACK, "track.png")
fill = Image.new("RGBA", (4, BAR_H), INK + (255,)); fill.save(OUT + "fill.png")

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
""".strip().splitlines()
px = 4
q = Image.new("RGBA", (len(QUILL[0]) * px, len(QUILL) * px), (0, 0, 0, 0))
d = ImageDraw.Draw(q)
for i, row in enumerate(QUILL):
    for j, c in enumerate(row):
        if c == "#":
            d.rectangle([j * px, i * px, (j + 1) * px - 1, (i + 1) * px - 1], fill=INK + (255,))
q.save(OUT + "quill.png")

def text(name, lines, width=760):
    """lines: [(text, size, bold, color, gap_after)] -> a centered block of text."""
    rendered = []
    for t, size, bold, color, gap in lines:
        f = ImageFont.truetype(BOLD if bold else FONT, size)
        box = f.getbbox(t or " ")
        rendered.append((t, f, color, box[3] - box[1] + gap, box))
    h = sum(r[3] for r in rendered) + 4
    im = Image.new("RGBA", (width, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    y = 0
    for t, f, color, lh, box in rendered:
        w = f.getlength(t)
        d.text(((width - w) / 2, y - box[1]), t, font=f, fill=color + (255,))
        y += lh
    im.save(OUT + f"msg-{name}.png")

steps = {
    "start": "Getting ready…",
    "erase": "Erasing the drive…",
    "system": "Setting up Carrel's system…",
    "boot": "Making this Mac start Carrel…",
    "apps": "Copying your writing apps…",
    "wifi": "Setting up Wi-Fi…",
    "finish": "Almost done…",
    "done": "Done. Restarting into Carrel…",
}
for k, t in steps.items():
    text(k, [(t, 22, False, INK, 0)])
text("footer", [("Keep this Mac plugged in. It restarts by itself when it's done.", 15, False, MUTED, 0)])
text("question", [
    ("Erase this Mac and install Carrel?", 26, True, INK, 22),
    ("Everything on this Mac's drive will be erased: macOS, apps, files and photos.", 16, False, INK, 8),
    ("Carrel then installs by itself in about 10 to 20 minutes, with no internet needed.", 16, False, INK, 30),
    ("Press  E  to erase this Mac and install Carrel", 18, True, INK, 12),
    ("Press  Q  to leave this Mac as it is", 18, False, MUTED, 0),
])
text("cancelled", [
    ("Nothing was changed.", 24, True, INK, 14),
    ("This Mac will restart now. If you started from a USB stick, take it out.", 16, False, MUTED, 0),
])
print("install screen pictures written")
