#!/usr/bin/env python3
"""Haint Blue's brand pictures, from the ghost (tools/logo/ghost.svg) and Libre Caslon
(tools/logo/fonts, SIL Open Font License): the logo every startup screen shows
(package/usr/share/plymouth/themes/carrel/logo.png, which the boot menu, the installer and
the Mac app take theirs from) and the Mac app's icon (macapp/icon.png).
Needs: Pillow, rsvg-convert. Run from the repository root; then the scripts that build on
the logo: make-boot-parts.py, make-grub-theme.py, make-install-theme.py."""
import re
import subprocess
from PIL import Image, ImageDraw, ImageFont

INK, HAINT, PORCH = "#1d1c1a", "#7fb6bb", "#b8dee0"
DISPLAY = "tools/logo/fonts/LibreCaslonDisplay.ttf"
PATH = re.search(r' d="([^"]+)"', open("tools/logo/ghost.svg").read()).group(1)


def ghost(height, color, fade=True):
    """The ghost as a picture, `height` px tall; fade: its hem fades out, like a haint."""
    w = round(height * 150 / 194)
    fill = "url(#f)" if fade else color
    defs = (f'<defs><linearGradient id="f" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{color}"/>'
            f'<stop offset="0.62" stop-color="{color}"/><stop offset="1" stop-color="{color}" stop-opacity="0.15"/>'
            '</linearGradient></defs>') if fade else ""
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 150 194" width="{w}" height="{height}">'
           f'{defs}<path fill="{fill}" d="{PATH}"/></svg>')
    png = subprocess.run(["rsvg-convert"], input=svg.encode(), capture_output=True, check=True).stdout
    from io import BytesIO
    return Image.open(BytesIO(png)).convert("RGBA")


def logo(size=136):
    """"Haint Blue" in Libre Caslon Display, the ghost beside it, on transparent."""
    f = ImageFont.truetype(DISPLAY, size)
    l, t, r, b = f.getbbox("Haint Blue")
    asc, desc = f.getmetrics()
    g = ghost(round(size * 1.22), HAINT)
    gap = round(size * 0.2)
    pad = 8
    W = (r - l) + gap + g.width + pad * 2
    base = max(g.height - round(size * 0.04), asc) + pad      # baseline: the ghost's hem rests a touch below it
    H = base + desc + pad
    im = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(im).text((pad - l, base), "Haint Blue", font=f, fill=INK, anchor="ls")
    im.alpha_composite(g, (W - pad - g.width, base + round(size * 0.04) - g.height))
    return im.crop(im.getbbox())


def icon():
    """The Mac app's icon: the pale ghost on an ink tile (macOS draws its own shadow)."""
    S = 1024
    im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(im).rounded_rectangle([100, 100, S - 101, S - 101], radius=185, fill=INK)
    g = ghost(560, PORCH)
    im.alpha_composite(g, ((S - g.width) // 2 + 12, (S - g.height) // 2 + 22))
    return im


if __name__ == "__main__":
    logo().save("package/usr/share/plymouth/themes/carrel/logo.png")
    icon().save("macapp/icon.png")
    print("logo and Mac icon written")
