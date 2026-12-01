#!/usr/bin/env python3
"""The pieces of Haint Blue's startup screens that carrel-boot-screen puts together on each Mac,
at that Mac's own screen size: the logo (the boot screen's, unscaled, so the boot menu,
the startup splash and the Haint Blue screen all show it at the same spot and size), the
"Press Esc for maintenance" line, and the boot menu's highlight. Into
package/usr/share/carrel/boot/. Run from the repository root.

The .rgba.gz files: width and height (little-endian uint32), then RGBA bytes, gzipped:
the Mac has no picture library, and this way it needs none."""
import gzip
import struct
from PIL import Image, ImageDraw, ImageFont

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
print("boot screen parts written")
