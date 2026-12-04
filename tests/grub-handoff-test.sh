#!/bin/bash
# The boot menu's hand-off to Linux, on a real (virtual) screen: Haint Blue's own boot menu
# scripts (06_carrel_screen, and 09_carrel's "Start Haint Blue" entry) in GRUB under UEFI,
# with the entry stopped where Linux would start. The silent start (1.43): the screen is plain
# black from the firmware to where Linux would take over, with nothing on it (no logo, no
# "Press Esc"); the Haint Blue screen is the first thing to show.
# (In 1.34 and 1.35 the entry set the picture but never drew it: the "Press Esc" page stayed up.)
# Then again with Esc pressed on the power-on page: the boot menu, on the panel's dark grey.
# And once more choosing the maintenance entry (as locked: a keyholder password): the prompt in
# a lighter grey box over the menu's page, so it stands out.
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
  --size 1280x800 --out "$G/carrel" >/dev/null || fail "carrel-boot-screen"   # the test screen's size
cp /usr/share/grub/unicode.pf2 "$G/fonts/"
{
  echo "set gfxmode=1280x800"
  # Locked, as carrel lock leaves it: the keyholder's password for anything but the normal start.
  echo 'set superusers="keeper"'
  echo 'password keeper test'
  # The power-on screen, as update-grub writes it (its check for the installed pictures aside).
  # (Its one-second window for Esc made four here, to press it reliably in a virtual machine.)
  sed 's|^\[ -f /boot/grub/carrel/splash.png \] .*||' package/etc/grub.d/06_carrel_screen | sh | sed 's/set carrel_wait=1$/set carrel_wait=4/'
  echo "menuentry 'Start Haint Blue' --unrestricted {"
  # The entry's own picture line, exactly as 09_carrel writes it.
  eval "$(grep 'carrel/paper.png' package/etc/grub.d/09_carrel)"
  echo "	set gfxpayload=keep"
  echo "	while true; do set linux_would_start=1; done"
  echo "}"
  echo "menuentry 'Haint Blue maintenance (keyholder only)' {"
  echo "	while true; do set maintenance_would_start=1; done"
  echo "}"
} > "$G/grub.cfg"
grep -q 'menuentry' "$G/grub.cfg" || fail "no boot entry"
files=()
while IFS= read -r f; do files+=("boot/grub/${f#"$G"/}=$f"); done < <(find "$G" -type f)
grub-mkstandalone -O x86_64-efi -o "$W/BOOTX64.EFI" \
  --modules="part_gpt fat png gfxterm gfxmenu all_video font sleep test echo" "${files[@]}" \
  || fail "grub-mkstandalone"
mkdir -p "$W/esp/EFI/BOOT" && cp "$W/BOOTX64.EFI" "$W/esp/EFI/BOOT/"

# What a screen shows: black (plain), paper (plain), logo (the paper page with something on it), dark (the
# boot menu's page, with something on it), other (firmware, black).
cat > "$W/kind.py" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB").resize((320, 200))
px = list(im.getdata())
near = lambda ref: sum(1 for c in px if max(abs(c[i] - ref[i]) for i in range(3)) <= 3)
paper, dark = near((246, 244, 239)), near((31, 30, 27))
black = near((0, 0, 0))
print("black" if black == len(px) else "paper" if paper == len(px) else "logo" if paper > 0.9 * len(px)
      else "dark" if 0.85 * len(px) < dark < len(px) else "other")
PY

# boot NAME [esc]: frames twice a second for 20 seconds; their kinds into $W/NAME.seq.
boot() {
  local name=$1 esc=${2:-} sent=0 k seen_firmware='' prev='' black2=''
  rm -rf "$W/esp-$name"; cp -r "$W/esp" "$W/esp-$name"
  cp "$OVMF_VARS" "$W/vars-$name.fd"
  qemu-system-x86_64 -m 512 -machine q35 -display none -vga std -net none \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" -drive if=pflash,format=raw,file="$W/vars-$name.fd" \
    -drive format=raw,file=fat:rw:"$W/esp-$name" -monitor unix:"$W/mon-$name",server,nowait >/dev/null 2>&1 &
  local pid=$!
  : > "$W/$name.seq"
  for i in $(seq 1 40); do
    sleep 0.5
    echo "screendump $W/$name-$i.ppm" | socat - UNIX-CONNECT:"$W/mon-$name" >/dev/null 2>&1
    [[ -s $W/$name-$i.ppm ]] || continue
    k=$(python3 -I -W ignore "$W/kind.py" "$W/$name-$i.ppm")
    echo "$k" >> "$W/$name.seq"
    [[ $k == other ]] && seen_firmware=1
    # Esc only on the boot menu's black: two black frames in a row (the firmware has brief black
    # moments of its own, and Esc in one opens its own menu), again until the menu shows.
    if [[ $k == black && ${prev:-} == black ]]; then black2=1; else black2=; fi
    prev=$k
    if [[ -n $esc && -n $black2 && -n ${seen_firmware:-} && $sent == 0 ]]; then
      echo "sendkey esc" | socat - UNIX-CONNECT:"$W/mon-$name" >/dev/null 2>&1
    elif [[ -n $esc && $k == dark && $sent == 0 ]]; then
      sent=1
    fi
    if [[ $esc == maintenance && $k == dark && $sent == 1 ]]; then
      sleep 1
      for key in down ret; do echo "sendkey $key" | socat - UNIX-CONNECT:"$W/mon-$name" >/dev/null 2>&1; sleep 0.3; done
      sent=2
    fi
  done
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  echo "$name: $(tr '\n' ' ' < "$W/$name.seq")"
}

boot start
seq=$(tr '\n' ' ' < "$W/start.seq")
[[ $seq == *black* ]] || fail "the power-on screen never showed plain black"
[[ $(tail -n 1 "$W/start.seq") == black ]] || fail "the screen as Linux would start is not plain black"
[[ ${seq#*black} != *logo* && ${seq#*black} != *paper* ]] || fail "something showed on the black (the logo or paper page)"
echo "PASS: silent start: plain black from the firmware to where Linux takes over"

boot menu esc
[[ $(tail -n 1 "$W/menu.seq") == dark ]] || fail "Esc: the boot menu isn't on the dark page"
last=$(ls -1 "$W"/menu-*.ppm | sort -t- -k2 -n | tail -n 1)
[[ -n ${SHOTS:-} ]] && python3 -I -W ignore -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])' "$last" "$SHOTS/boot-menu.png"
echo "PASS: Esc shows the boot menu on the dark page"

boot prompt maintenance
last=$(ls -1 "$W"/prompt-*.ppm | sort -t- -k2 -n | tail -n 1)
[[ -n ${SHOTS:-} ]] && python3 -I -W ignore -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])' "$last" "$SHOTS/maintenance-prompt.png"
python3 -I -W ignore - "$last" <<'PY' || fail "the keyholder's prompt isn't in its lighter box"
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size
px = list(im.crop(((w - 640) // 2, (h - 384) // 2, (w + 640) // 2, (h + 384) // 2)).getdata())
box = sum(1 for c in px if max(abs(c[0] - 61), abs(c[1] - 58), abs(c[2] - 53)) <= 3)
light = sum(1 for c in px if min(c) > 140)                           # the prompt's text
print(f"box {box / len(px):.3f}, text {light}")
sys.exit(0 if box > 0.9 * len(px) and light > 50 else 1)
PY
echo "PASS: the keyholder's password prompt in a lighter box over the menu"
