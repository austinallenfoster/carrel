#!/usr/bin/env python3
"""The pieces of Haint Blue's startup screens that carrel-boot-screen puts together on each Mac,
at that Mac's own screen size: the logo (the boot screen's, unscaled, so the boot menu,
the startup splash and the Haint Blue screen all show it at the same spot and size), the
"Press Esc for maintenance" line, the boot menu's highlight, the logo in light ink for the
boot menu's dark page, and the startup progress pictures (progress/: the bar, the ghost's
fluttering frames, a line for each step), which carrel-start-progress lays over the logo while
the writing app opens. Into package/usr/share/carrel/boot/. Run from the repository root,
after make-brand.py.

The .rgba.gz files: width and height (little-endian uint32), then RGBA bytes, gzipped:
the Mac has no picture library, and this way it needs none."""
import gzip
import importlib.util
import os
import struct
from PIL import Image, ImageDraw, ImageFont

spec = importlib.util.spec_from_file_location("brand", "tools/logo/make-brand.py")
brand = importlib.util.module_from_spec(spec); spec.loader.exec_module(brand)

OUT = "package/usr/share/carrel/boot/"
MUTED = (138, 133, 123)


def save_rgba(im, name):
    im = im.convert("RGBA")
    with open(OUT + name, "wb") as f:   # mtime 0: the same bytes every time
        f.write(gzip.compress(struct.pack("<II", *im.size) + im.tobytes(), 9, mtime=0))


save_rgba(Image.open("package/usr/share/plymouth/themes/carrel/logo.png"), "logo.rgba.gz")

font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 15)
text = "Press Esc for maintenance"
box = font.getbbox(text)
im = Image.new("RGBA", (box[2] - box[0] + 4, box[3] - box[1] + 4), (0, 0, 0, 0))
ImageDraw.Draw(im).text((2 - box[0], 2 - box[1]), text, font=font, fill=MUTED + (255,))
save_rgba(im, "prompt.rgba.gz")

for part in "cwe":
    Image.new("RGB", (8, 8), (231, 227, 218)).save(OUT + f"select_{part}.png")

# The boot menu's dark page (the panel's colours): the logo with its words in light ink, at
# the same size and spot as the paper one, and a highlight for the chosen line.
light = brand.logo(ink="#ece8df")
dark_logo = Image.open("package/usr/share/plymouth/themes/carrel/logo.png")
assert light.size == dark_logo.size, (light.size, dark_logo.size)
save_rgba(light, "logo-light.rgba.gz")
for part in "cwe":
    Image.new("RGB", (8, 8), (53, 51, 47)).save(OUT + f"selectd_{part}.png")

# Startup progress (carrel-start-progress): the install screen's bar, the ghost at its tip with
# its hem fluttering, and a line for each step, in the screen's own pixels.
P = OUT + "progress/"
os.makedirs(P, exist_ok=True)
TRACK, TEAL, INK, LINE = (222, 218, 209), (79, 138, 143), (29, 28, 26), (111, 106, 97)
BAR_W, BAR_H = 420, 4
im = Image.new("RGBA", (BAR_W, BAR_H), (0, 0, 0, 0))
ImageDraw.Draw(im).rounded_rectangle([0, 0, BAR_W - 1, BAR_H - 1], radius=BAR_H // 2, fill=TRACK + (255,))
im.save(P + "track.png", optimize=True)
Image.new("RGBA", (4, BAR_H), TEAL + (255,)).save(P + "fill.png")   # the install screen's teal
for i, g in enumerate(brand.ghost_frames(40, brand.HAINT)):
    g.save(P + f"ghost-{i}.png", optimize=True)
serif = ImageFont.truetype("tools/logo/fonts/LibreCaslonText.ttf", 19)
steps = {
    "wifi": "Connecting to Wi-Fi…",
    "prepare": "Getting your desk ready…",
    "open-docs": "Opening Google Docs…",
    "open-word": "Opening Microsoft Word…",
    "open-writer": "Opening LibreOffice Writer…",
    "open": "Opening your writing app…",
    "page": "Almost ready…",
}
for k, t in steps.items():
    l, top, r, b = serif.getbbox(t)
    im = Image.new("RGBA", (r - l + 6, b - top + 6), (0, 0, 0, 0))
    ImageDraw.Draw(im).text((3 - l, 3 - top), t, font=serif, fill=LINE + (255,))
    im.save(P + f"msg-{k}.png", optimize=True)
print("boot screen parts written")
