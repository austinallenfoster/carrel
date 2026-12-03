#!/bin/bash
# The boot menu's hand-off to Linux, on a real (virtual) screen: Haint Blue's own boot menu
# scripts (06_carrel_screen, and 09_carrel's "Start Haint Blue" entry) in GRUB under UEFI,
# with the entry stopped where Linux would start. The screen must show the power-on page
# (logo and "Press Esc") first, then plain paper by the time Linux would take over.
# (In 1.34 and 1.35 the entry set the picture but never drew it: the "Press Esc" page stayed up.)
# Needs: grub-efi-amd64-bin (grub-mkstandalone), qemu-system-x86, ovmf, socat, python3-pil.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
W=$(mktemp -d)
trap 'pkill -f "$W/mon" 2>/dev/null; rm -rf "$W"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
OVMF_CODE=$(ls /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd 2>/dev/null | head -n 1)
OVMF_VARS=$(ls /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd 2>/dev/null | head -n 1)
[[ -n $OVMF_CODE && -n $OVMF_VARS ]] || fail "no OVMF firmware"

G=$W/mem/boot/grub
mkdir -p "$G/fonts"
CARREL_BOOT_PARTS=package/usr/share/carrel/boot python3 -I package/usr/lib/carrel/bin/carrel-boot-screen \
  --size 1280x800 --out "$G/carrel" >/dev/null || fail "carrel-boot-screen"
cp /usr/share/grub/unicode.pf2 "$G/fonts/"
{
  # The power-on screen, as update-grub writes it (its check for the installed pictures aside).
  sed 's|^\[ -f /boot/grub/carrel/splash.png \] .*||' package/etc/grub.d/06_carrel_screen | sh
  echo "menuentry 'Start Haint Blue' {"
  # The entry's own picture line, exactly as 09_carrel writes it.
  eval "$(grep 'carrel/paper.png' package/etc/grub.d/09_carrel)"
  echo "	set gfxpayload=keep"
  echo "	while true; do set linux_would_start=1; done"
  echo "}"
} > "$G/grub.cfg"
grep -q 'menuentry' "$G/grub.cfg" || fail "no boot entry"
files=()
while IFS= read -r f; do files+=("boot/grub/${f#"$G"/}=$f"); done < <(find "$G" -type f)
grub-mkstandalone -O x86_64-efi -o "$W/BOOTX64.EFI" \
  --modules="part_gpt fat png gfxterm gfxmenu all_video font sleep test echo" "${files[@]}" \
  || fail "grub-mkstandalone"
mkdir -p "$W/esp/EFI/BOOT" && cp "$W/BOOTX64.EFI" "$W/esp/EFI/BOOT/"
cp "$OVMF_VARS" "$W/vars.fd"
qemu-system-x86_64 -m 512 -machine q35 -display none -vga std -net none \
  -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" -drive if=pflash,format=raw,file="$W/vars.fd" \
  -drive format=raw,file=fat:rw:"$W/esp" -monitor unix:"$W/mon",server,nowait >/dev/null 2>&1 &
for i in $(seq 1 40); do
  echo "screendump $W/f$i.ppm" | socat - UNIX-CONNECT:"$W/mon" >/dev/null 2>&1
  sleep 0.5
done
python3 -I -W ignore - "$W" <<'PY' || exit 1
import glob, os, sys
from PIL import Image
w = sys.argv[1]
PAPER = (246, 244, 239)
frames = sorted(glob.glob(f"{w}/f*.ppm"), key=lambda p: int(os.path.basename(p)[1:-4]))
def kind(p):
    im = Image.open(p).convert("RGB")
    px = im.getdata()
    paper = sum(1 for c in px if max(abs(c[i] - PAPER[i]) for i in range(3)) <= 3)
    if paper == len(px):
        return "paper"
    if paper > 0.9 * len(px):
        return "logo"        # the paper page with something on it: the power-on screen
    return "other"           # firmware, black
seq = [kind(p) for p in frames if os.path.getsize(p) > 0]
print("frames:", " ".join(seq))
if "logo" not in seq:
    sys.exit("FAIL: the power-on page (logo, Press Esc) never showed")
if seq[-1] != "paper":
    sys.exit("FAIL: the screen as Linux would start is not plain paper: " + seq[-1])
if "logo" in seq[seq.index("paper"):]:
    sys.exit("FAIL: the logo page came back after the plain paper")
print("PASS: power-on page, then plain paper as Linux starts")
PY
