#!/usr/bin/env python3
"""Draws the Haint Blue install screen's pictures into iso/carrel-ui/theme/: the logo, the
progress bar's track and fill, the ghost riding its tip, and every message (the install
screen has no font of its own, so each line of text is a picture). Run from the repo root,
after make-brand.py."""
import importlib.util
from PIL import Image, ImageDraw, ImageFont

spec = importlib.util.spec_from_file_location("brand", "tools/logo/make-brand.py")
brand = importlib.util.module_from_spec(spec); spec.loader.exec_module(brand)

OUT = "iso/carrel-ui/theme/"
INK, MUTED, TRACK, HAINT = (29, 28, 26), (111, 106, 97), (222, 218, 209), (127, 182, 187)
SANS = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
SANS_BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
SERIF = "tools/logo/fonts/LibreCaslonText.ttf"
DISPLAY = "tools/logo/fonts/LibreCaslonDisplay.ttf"
BAR_W, BAR_H = 520, 4

logo = Image.open("package/usr/share/plymouth/themes/carrel/logo.png").convert("RGBA")
s = 480 / logo.width
logo.resize((round(logo.width * s), round(logo.height * s)), Image.LANCZOS).save(OUT + "logo.png")

def bar(color, name):
    im = Image.new("RGBA", (BAR_W, BAR_H), (0, 0, 0, 0))
    ImageDraw.Draw(im).rounded_rectangle([0, 0, BAR_W - 1, BAR_H - 1], radius=BAR_H // 2, fill=color + (255,))
    im.save(OUT + name)
bar(TRACK, "track.png")
Image.new("RGBA", (4, BAR_H), HAINT + (255,)).save(OUT + "fill.png")
# The ghost at the bar's tip, in the logo's haint blue, its hem trailing back along the filled
# part and fluttering (ghost-0.png to ghost-7.png; ghost.png: the first, still).
frames = brand.ghost_frames(40, brand.HAINT)
for i, g in enumerate(frames):
    g.save(OUT + f"ghost-{i}.png")
frames[0].save(OUT + "ghost.png")

def text(name, lines, width=780):
    """lines: [(text, font file, size, color, gap_after)] -> a centered block of text."""
    rendered = []
    for t, font, size, color, gap in lines:
        f = ImageFont.truetype(font, size)
        asc, desc = f.getmetrics()
        rendered.append((t, f, color, asc, asc + desc + gap))
    h = sum(r[4] for r in rendered) + 4
    im = Image.new("RGBA", (width, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    y = 0
    for t, f, color, asc, lh in rendered:
        d.text((width / 2, y + asc), t, font=f, fill=color + (255,), anchor="ms")
        y += lh
    im = im.crop((0, 0, width, im.getbbox()[3] + 2))
    im.save(OUT + f"msg-{name}.png")

steps = {
    "start": "Getting ready…",
    "erase": "Erasing the drive…",
    "system": "Setting up Haint Blue’s system…",
    "boot": "Making this Mac start Haint Blue…",
    "apps": "Copying your writing apps…",
    "wifi": "Setting up Wi-Fi…",
    "finish": "Almost done…",
    "done": "Done. Restarting into Haint Blue…",
}
for k, t in steps.items():
    text(k, [(t, SERIF, 26, INK, 0)])
text("footer", [("Keep this Mac plugged in. It restarts by itself when it’s done.", SANS, 15, MUTED, 0)])
text("question", [
    ("Erase this Mac and install Haint Blue?", DISPLAY, 40, INK, 22),
    ("Everything on this Mac’s drive will be erased: macOS, apps, files and photos.", SANS, 16, INK, 6),
    ("Haint Blue then installs by itself in about 10 to 20 minutes, with no internet needed.", SANS, 16, INK, 30),
    ("Press  E  to erase this Mac and install Haint Blue", SANS_BOLD, 18, INK, 10),
    ("Press  Q  to leave this Mac as it is", SANS, 18, MUTED, 0),
])
text("cancelled", [
    ("Nothing was changed.", DISPLAY, 36, INK, 16),
    ("This Mac will restart now. If you started from a USB stick, take it out.", SANS, 16, MUTED, 0),
])
print("install screen pictures written")
