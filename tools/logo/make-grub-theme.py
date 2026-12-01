#!/usr/bin/env python3
"""Draws the installer boot menu's background (paper, with the Haint Blue logo) and the
highlight for the chosen line, into iso/grub-theme/. Run from the repository root."""
from PIL import Image, ImageDraw

PAPER = (246, 244, 239)
W, H = 1440, 900   # the 13" Air; GRUB crops it to other screen shapes (the logo stays centered)

logo = Image.open("package/usr/share/plymouth/themes/carrel/logo.png").convert("RGBA")
scale = 560 / logo.width
logo = logo.resize((round(logo.width * scale), round(logo.height * scale)), Image.LANCZOS)
bg = Image.new("RGB", (W, H), PAPER)
bg.paste(logo, ((W - logo.width) // 2, int(H * 0.30) - logo.height // 2), logo)
bg.save("iso/grub-theme/background.png")

# The highlight behind the chosen menu line: a slightly darker paper band.
for part, size in (("c", (8, 8)), ("w", (8, 8)), ("e", (8, 8))):
    Image.new("RGB", size, (231, 227, 218)).save(f"iso/grub-theme/select_{part}.png")
print("iso/grub-theme written")
