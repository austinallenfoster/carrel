#!/bin/bash
# Installs Haint Blue from the installer image into a UEFI virtual machine with NO network at all,
# pressing keys the way a person would, then checks the result from outside and boots it.
#
#   tests/iso-test.sh usb   the image as a USB stick; the "Mac" has an old macOS layout
#                           (EFI + APFS partitions) that must be erased completely
#   tests/iso-test.sh app   the Mac app's layout: macOS partitions plus the installer's own
#                           partition (CARRELINST, FAT) at the end of the disk, holding the
#                           payload files and carrel-os.iso. Haint Blue replaces macOS, keeps
#                           CARRELINST through the install, and removes it on first start.
#
# The internal disk is SATA (/dev/sda, like a MacBook's) and the stick is USB. Results,
# screenshots and the installer's log go to $OUT.
# Needs: qemu-system-x86, ovmf, socat, imagemagick, dosfstools, mtools, e2fsprogs, KVM.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SCENARIO=${1:-usb}
V=$(cat VERSION)
ISO=$PWD/dist/carrel-os-$V.iso
PAYLOAD=$PWD/dist/carrel-mac-payload-$V.tar.gz
OUT=${OUT:-$PWD/iso-results/$SCENARIO}
WORK=${WORK:-$PWD/iso-work/$SCENARIO}
OVMF_CODE=${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}
DISK=$WORK/disk.raw
rm -rf "$OUT" "$WORK"; mkdir -p "$OUT" "$WORK"
REPORT=$OUT/report.md
fail=0
log()   { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$OUT/log.txt"; }
pass()  { echo "- ✅ $*" >> "$REPORT"; log "PASS $*"; }
flunk() { echo "- ❌ $*" >> "$REPORT"; log "FAIL $*"; fail=1; }
warn()  { echo "- ⚠️ $*" >> "$REPORT"; log "WARN $*"; }   # a known issue being worked on: reported, not blocking
mon()   { echo "$1" | socat - "UNIX-CONNECT:$WORK/mon.sock" >/dev/null 2>&1; }
shot()  { mon "screendump $WORK/s.ppm"; sleep 0.5; convert "$WORK/s.ppm" "$OUT/$1.png" 2>/dev/null; rm -f "$WORK/s.ppm"; }
key()   { mon "sendkey $1"; sleep 0.4; }
running() { [[ -f $WORK/qemu.pid ]] && kill -0 "$(cat "$WORK/qemu.pid")" 2>/dev/null; }

# --- the "Mac" ---------------------------------------------------------------------------
truncate -s 20G "$DISK"
if [[ $SCENARIO == app ]]; then
  # Apple's EFI partition, macOS (APFS), then the Mac app's installer partition (4.5 GiB).
  sfdisk -q "$DISK" <<'EOF'
label: gpt
start=2048, size=409600, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI"
start=411648, size=31457280, type=7C3457EF-0000-11AA-AA11-00306543ECAC, name="Macintosh HD"
start=31868928, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="CARRELINST"
EOF
  start=$((31868928 * 512)); size=$(( $(stat -c %s "$DISK") - start - 34 * 512 ))
  log "Building the installer partition (CARRELINST) from the payload and the image"
  mkfs.vfat -F 32 -n CARRELINST -C "$WORK/inst.img" $((size / 1024)) >/dev/null
  mkdir -p "$WORK/payload"; tar -xzf "$PAYLOAD" -C "$WORK/payload"
  export MTOOLS_SKIP_CHECK=1
  mcopy -s -i "$WORK/inst.img" "$WORK/payload/EFI" "$WORK/payload/boot" "$WORK/payload/install" ::/
  mcopy -i "$WORK/inst.img" "$ISO" ::/carrel-os.iso
  dd if="$WORK/inst.img" of="$DISK" bs=4M seek="$start" oflag=seek_bytes conv=notrunc,sparse status=none
  rm -f "$WORK/inst.img"
  # The startup entry: the installer's boot file in Apple's EFI partition too, which every UEFI
  # firmware (this VM's included) looks in; on a Mac, Option-boot also finds it on CARRELINST.
  mkfs.vfat -F 32 -n EFI -C "$WORK/esp.img" $((409600 / 2)) >/dev/null
  mcopy -s -i "$WORK/esp.img" "$WORK/payload/EFI" ::/
  dd if="$WORK/esp.img" of="$DISK" bs=4M seek=$((2048 * 512)) oflag=seek_bytes conv=notrunc status=none
  rm -f "$WORK/esp.img"
else
  # An old Mac's layout: EFI partition and macOS.
  sfdisk -q "$DISK" <<'EOF'
label: gpt
start=2048, size=409600, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI"
start=411648, type=7C3457EF-0000-11AA-AA11-00306543ECAC, name="Macintosh HD"
EOF
fi
sfdisk -d "$DISK" > "$OUT/partitions-before.txt"
cp "$OVMF_VARS" "$WORK/vars.fd"

boot() {   # phase, extra qemu args...
  local phase=$1; shift
  rm -f "$WORK/qemu.pid" "$WORK/mon.sock"
  qemu-system-x86_64 -enable-kvm -cpu host -smp 2 -m 2048 -machine q35 \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
    -device ahci,id=ahci -drive "id=disk,file=$DISK,format=raw,if=none" -device ide-hd,drive=disk,bus=ahci.0,bootindex=1 \
    -nic none -device virtio-vga -display none -no-reboot \
    -monitor "unix:$WORK/mon.sock,server,nowait" -serial "file:$OUT/serial-$phase.log" \
    -pidfile "$WORK/qemu.pid" -daemonize "$@"
  sleep 2
}
wait_off() {   # seconds, shot prefix; screenshots every minute while it runs
  local limit=$1 start=$SECONDS n=0
  while running; do
    if (( SECONDS - start >= limit )); then return 1; fi
    # The install failed: its screen waits for an answer, so stop waiting (a minute for the log).
    if [[ $2 == 4-install ]] && grep -aq 'carrel: Haint Blue install failed' "$OUT/serial-install.log" 2>/dev/null; then
      sleep 60; return 1
    fi
    sleep 20
    if (( (SECONDS - start) / 60 > n )); then n=$(( (SECONDS - start) / 60 )); shot "$2-$(printf %02d "$n")min"; fi
  done
  return 0
}

# --- install -------------------------------------------------------------------------------
log "Installing ($SCENARIO), no network"
if [[ $SCENARIO == usb ]]; then
  boot install -device qemu-xhci -drive "if=none,id=stick,format=raw,readonly=on,file=$ISO" \
    -device usb-storage,drive=stick,removable=on,bootindex=0
else
  boot install
fi
sleep 25; shot "1-boot-menu"
key ret                                     # "Erase this Mac and install Haint Blue"
sleep 8; shot "1b-starting"                 # Haint Blue's screen already, not the installer's
sleep 92; shot "2-erase-question"
if grep -aq 'carrel: install screen on (from the start)' "$OUT/serial-install.log"; then
  pass "Install screen up from the installer's first moments"
else
  flunk "Install screen not up from the start: $(grep -a 'carrel: install screen' "$OUT/serial-install.log" | tr -d '\r' | head -n 1)"
fi
if grep -aq 'carrel: install screen on' "$OUT/serial-install.log"; then
  pass "Haint Blue's install screen came up (the erase question on paper)"
  key e                                     # "Press E to erase this Mac and install Haint Blue"
else
  flunk "Haint Blue's install screen didn't come up: $(grep -a 'carrel: install screen' "$OUT/serial-install.log" | tr -d '\r' | tail -n 1)"
  key down; key ret                         # the installer's own question: pick "Erase…"
fi
# Right after the answer the installer loads its parts and once switched the screen back to
# its own blue one: every shot from here should still be Haint Blue's paper.
for t in 03 08 14; do sleep 5; shot "3a-after-e-${t}s"; done
sleep 5; shot "3-installing"
sleep 100; shot "3-installing-2min"
blue=""
for n in 1b-starting 3a-after-e-03s 3a-after-e-08s 3a-after-e-14s 3-installing 3-installing-2min; do
  m=$(convert "$OUT/$n.png" -resize 1x1\! -format '%[fx:int(255*r)]' info: 2>/dev/null || echo 0)
  (( m > 200 )) || blue+=" $n"
done
if [[ -z $blue ]]; then pass "Paper the whole way from the boot menu into the install (no installer screen)"
else warn "The installer's own screen showed through:$blue"; grep -a "carrel-screen:" "$OUT/serial-install.log" | tr -d "\r" | head -n 20 | while read -r l; do log "  $l"; done; fi
if wait_off 2100 "4-install"; then pass "Installer finished and restarted (no network at all)"; else
  shot "4-install-stuck"
  if grep -aq 'carrel: Haint Blue install failed' "$OUT/serial-install.log"; then
    flunk "Haint Blue's install failed; the end of its log:"
    grep -a 'carrel:   ' "$OUT/serial-install.log" | tr -d '\r' | while IFS= read -r l; do log "  ${l#carrel:   }"; done
  else flunk "Installer didn't finish in 35 minutes"; fi
  mon quit; sleep 2; fi
grep -a 'carrel:' "$OUT/serial-install.log" | tr -d '\r' > "$OUT/installer-carrel-serial.txt" || true
if grep -aq 'carrel: install screen off' "$OUT/serial-install.log"; then
  flunk "The install screen came off during the install: $(grep -a 'carrel: install screen off' "$OUT/serial-install.log" | tr -d '\r' | tail -n 1)"
elif grep -aq 'carrel: install screen on' "$OUT/serial-install.log"; then
  pass "The install screen stayed up to the end"
fi
cat "$OUT/installer-carrel-serial.txt" >> "$OUT/log.txt"

# --- look at the installed disk from outside ----------------------------------------------
sfdisk -d "$DISK" > "$OUT/partitions-installed.txt" 2>&1
cat "$OUT/partitions-installed.txt" >> "$OUT/log.txt"
root_line=$(grep -i 'type=0FC63DAF-8483-4772-8E79-3D69D8477DE4' "$OUT/partitions-installed.txt" | head -n 1)
esp_lines=$(grep -ic 'type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B' "$OUT/partitions-installed.txt")
if grep -qi '7C3457EF-0000-11AA-AA11-00306543ECAC' "$OUT/partitions-installed.txt"; then flunk "macOS partition still there"; else pass "macOS partitions gone"; fi
if [[ -n $root_line && $esp_lines == 1 ]]; then pass "New layout: one EFI partition and Haint Blue's system partition"; else flunk "Unexpected layout (see partitions-installed.txt)"; fi
if [[ $SCENARIO == app ]]; then
  if grep -q 'name="CARRELINST"' "$OUT/partitions-installed.txt"; then pass "Installer partition kept through the install"; else flunk "Installer partition lost during the install"; fi
fi
rs=$(sed -n 's/.*start= *\([0-9]*\).*/\1/p' <<<"$root_line"); rz=$(sed -n 's/.*size= *\([0-9]*\).*/\1/p' <<<"$root_line")
if [[ -n $rs && -n $rz ]]; then
  dd if="$DISK" of="$WORK/root.img" bs=4M skip=$((rs * 512)) count=$((rz * 512)) iflag=skip_bytes,count_bytes conv=sparse status=none
  df_() { debugfs -R "$1" "$WORK/root.img" 2>/dev/null; }
  df_ "cat /var/log/carrel-install.log" > "$OUT/carrel-install.log"
  df_ "cat /var/log/installer/syslog" > "$OUT/installer-syslog.txt"
  [[ -s $OUT/installer-syslog.txt ]] || df_ "cat /var/log/installer/syslog-carrel-failed" > "$OUT/installer-syslog.txt"
  for f in carrel-ui carrel-ui-failed carrel-ui-failed-noudev; do
    df_ "cat /var/log/installer/$f.log" > "$OUT/installer-$f.log" 2>/dev/null || true
    [[ -s $OUT/installer-$f.log ]] || rm -f "$OUT/installer-$f.log"
  done
  grep -E 'carrel|partman-auto|iso-scan' "$OUT/installer-syslog.txt" | grep -v 'kernel:' | tail -n 60 > "$OUT/installer-carrel-lines.txt" || true
  status=$(df_ "cat /var/lib/dpkg/status")
  if grep -A2 -x 'Package: carrel' <<<"$status" | grep -q 'install ok installed'; then pass "Haint Blue $(grep -A8 -x 'Package: carrel' <<<"$status" | sed -n 's/^Version: //p') installed"; else flunk "Haint Blue not installed (see carrel-install.log)"; fi
  for p in sway libwlroots-0.18; do
    pv=$(awk -v p="Package: $p" '$0 == p {f = 1} f && /^Version: / {print $2; exit} f && /^$/ {f = 0}' <<<"$status")
    if [[ $pv == *+carrel* ]]; then pass "Haint Blue's $p installed ($pv)"; else flunk "Not Haint Blue's $p (${pv:-missing})"; fi
  done
  kver=$(df_ "ls /lib/modules" | grep -o '[0-9][^ ]*-amd64' | head -n 1)
  df_ "ls -l /lib/modules/$kver/updates/dkms" > "$OUT/dkms-modules.txt" 2>&1
  # Broadcom's driver only goes on Macs with a Broadcom Wi-Fi chip (its license); this virtual
  # machine has none. (The image's build checks its folders can install it offline, and the
  # VM test's fresh install checks it builds.)
  if grep -q 'wl\.ko' "$OUT/dkms-modules.txt" || grep -A2 -x 'Package: broadcom-sta-dkms' <<<"$status" | grep -q 'ok installed'; then
    flunk "Broadcom's Wi-Fi driver installed on a machine without a Broadcom chip"
  else pass "No Broadcom driver without a Broadcom Wi-Fi chip"; fi
  if grep -A2 -x 'Package: linux-image-amd64' <<<"$status" | grep -q 'hold ok installed'; then pass "Kernel updates held"; else flunk "Kernel updates not held"; fi
  if df_ "cat /etc/apt/sources.list.d/debian.sources" | grep -q 'non-free'; then pass "Debian's online sources set up for later updates"; else flunk "Online sources missing"; fi
  if df_ "ls /var/cache" | grep -q 'carrel-repo\|carrel-wifi'; then flunk "Install leftovers in /var/cache"; else pass "Package folders cleaned up"; fi
  if df_ "cat /var/lib/carrel/admin-user" | grep -qx keeper && df_ "cat /etc/group" | grep -q '^sudo:.*keeper'; then pass "Keyholder account 'keeper' set up"; else flunk "Keyholder account missing"; fi
  if df_ "stat /usr/share/doc/carrel/LICENSES.txt" | grep -q Inode; then
    pass "Open-source notices on the machine"; else flunk "Notices missing"; fi
  rm -f "$WORK/root.img"
else
  flunk "No Haint Blue system partition to look at"
fi

# --- first start -----------------------------------------------------------------------------
log "First start"
boot firstboot
# The startup screen: paper with the logo, after the black power-on screen (silent start).
paper_at() { [[ $(convert "$WORK/peek.ppm" -crop 1x1+"$1"+"$2" -depth 8 txt:- 2>/dev/null | grep -o '#[0-9A-F]\{6\}' | head -n 1) == "#F6F4EF" ]]; }
peek() { rm -f "$WORK/peek.ppm"; mon "screendump $WORK/peek.ppm"; sleep 0.3; [[ -s $WORK/peek.ppm ]]; }
# Looked at about every 0.4 seconds for 24 seconds (every third look kept as 5-boot-NN.png):
# the logo is up for one to three seconds before the first start's welcome, in this VM.
paper_shots=0 looks=0
for i in $(seq 1 60); do
  sleep 0.1
  peek || continue
  looks=$((looks + 1))
  (( i % 3 == 0 )) && convert "$WORK/peek.ppm" "$OUT/5-boot-$(printf %02d $((i / 3))).png" 2>/dev/null
  paper_at 4 4 && paper_shots=$((paper_shots + 1))
done
if (( paper_shots >= 2 )); then pass "Haint Blue's startup screen (paper with the logo) ($paper_shots of $looks early looks)"; else flunk "No paper power-on screen ($paper_shots of $looks looks; see 5-boot-*.png)"; fi
sleep 70; shot "5-first-start"
sleep 80; shot "6-first-start-later"
sleep 150                                   # the system log reaches the disk every 5 minutes
mon quit; sleep 3
sfdisk -d "$DISK" > "$OUT/partitions-after-first-start.txt" 2>&1
# The first start's log, from the disk: Haint Blue's services, and anything that failed.
line=$(grep -i 'type=0FC63DAF-8483-4772-8E79-3D69D8477DE4' "$OUT/partitions-after-first-start.txt" | head -n 1)
s0=$(sed -n 's/.*start= *\([0-9]*\).*/\1/p' <<<"$line"); z0=$(sed -n 's/.*size= *\([0-9]*\).*/\1/p' <<<"$line")
if [[ -n $s0 && -n $z0 ]]; then
  dd if="$DISK" of="$WORK/root.img" bs=4M skip=$((s0 * 512)) count=$((z0 * 512)) iflag=skip_bytes,count_bytes conv=sparse status=none
  jdir=$(debugfs -R "ls /var/log/journal" "$WORK/root.img" 2>/dev/null | grep -o '[0-9a-f]\{32\}' | head -n 1)
  if [[ -n $jdir ]]; then
    mkdir -p "$WORK/journal"
    debugfs -R "rdump /var/log/journal/$jdir $WORK/journal" "$WORK/root.img" >/dev/null 2>&1
    journalctl -D "$WORK/journal/$jdir" --no-pager -o short-monotonic -u carrel-installer-cleanup -u greetd -u carrel-panel > "$OUT/journal-first-start.txt" 2>&1
    journalctl -D "$WORK/journal/$jdir" --no-pager -p warning > "$OUT/journal-first-start-warnings.txt" 2>&1
  fi
  rm -rf "$WORK/root.img" "$WORK/journal"
fi
if [[ $SCENARIO == app ]]; then
  if grep -q 'name="CARRELINST"' "$OUT/partitions-after-first-start.txt"; then flunk "Installer partition still there after first start"; else pass "Installer partition removed on first start"; fi
  last_sector=$(( $(stat -c %s "$DISK") / 512 - 34 ))
  line=$(grep -i 'type=0FC63DAF-8483-4772-8E79-3D69D8477DE4' "$OUT/partitions-after-first-start.txt" | head -n 1)
  s=$(sed -n 's/.*start= *\([0-9]*\).*/\1/p' <<<"$line"); z=$(sed -n 's/.*size= *\([0-9]*\).*/\1/p' <<<"$line")
  if [[ -n $s && -n $z ]] && (( s + z > last_sector - 4096 )); then pass "Haint Blue's partition grew to the end of the disk"; else flunk "Haint Blue's partition didn't grow (see partitions-after-first-start.txt)"; fi
fi
# The first-start screen: the panel (light) over the paper logo screen, with the dark top bar.
# The dark top bar across the top: mostly #1C1B19 along a row through it.
bar=$(convert "$OUT/6-first-start-later.png" -crop 1280x1+0+4 -depth 8 txt:- 2>/dev/null | grep -c '#1C1B19')
if (( ${bar:-0} > 800 )); then pass "Haint Blue's screen came up on first start"; else flunk "Haint Blue's screen not up on first start ($bar bar pixels)"; fi
if grep -q 'carrel-installer-cleanup.service: Failed\|Failed to start carrel' "$OUT/journal-first-start.txt" 2>/dev/null; then
  flunk "A Haint Blue service failed on first start (see journal-first-start.txt)"; else pass "No Haint Blue service failed on first start"; fi

# --- the boot menu: Esc at the power-on screen ------------------------------------------
if [[ $SCENARIO == usb ]]; then
  log "Boot menu (Esc at power-on)"
  # The silent start gives a second for Esc on a black screen; a virtual machine's screenshots
  # are too slow to be sure of it, so the installed disk gets the keyholders' setting for a
  # longer window (carrel_esc_wait, in GRUB's environment), five seconds. (Test disk only.)
  line=$(sfdisk -d "$DISK" | grep -i 'type=0FC63DAF-8483-4772-8E79-3D69D8477DE4' | head -n 1)
  s0=$(sed -n 's/.*start= *\([0-9]*\).*/\1/p' <<<"$line"); z0=$(sed -n 's/.*size= *\([0-9]*\).*/\1/p' <<<"$line")
  rm -f "$WORK/grubenv"; grub-editenv "$WORK/grubenv" create; grub-editenv "$WORK/grubenv" set carrel_esc_wait=5
  if loop=$(sudo losetup --show -f -o $((s0 * 512)) --sizelimit $((z0 * 512)) "$DISK"); then
    { sudo e2fsck -fy "$loop" 2>&1 || true; } > "$OUT/menu-fsck.txt"
    sudo debugfs -w -R "rm /boot/grub/grubenv" "$loop" >/dev/null 2>&1 || true
    printf 'write %s /boot/grub/grubenv\nsif /boot/grub/grubenv mode 0100644\n' "$WORK/grubenv" | sudo debugfs -w -f - "$loop" >/dev/null 2>&1
    sudo debugfs -R "cat /boot/grub/grubenv" "$loop" 2>/dev/null | grep -q carrel_esc_wait=5 && log "Esc window set to five seconds for this test"
    sudo losetup -d "$loop"
  fi
  boot menu
  seen=0 blacks=0
  black_at() { [[ $(convert "$WORK/peek.ppm" -crop 1x1+"$1"+"$2" -depth 8 txt:- 2>/dev/null | grep -o '#[0-9A-F]\{6\}' | head -n 1) == "#000000" ]]; }
  dark_at() { [[ $(convert "$WORK/peek.ppm" -crop 1x1+"$1"+"$2" -depth 8 txt:- 2>/dev/null | grep -o '#[0-9A-F]\{6\}' | head -n 1) == "#1F1E1B" ]]; }
  for _ in $(seq 80); do   # Esc on the black power-on screen (not before: it would open the VM's firmware setup)
    sleep 0.4
    peek || continue
    if dark_at 4 4; then seen=1; break; fi
    # Esc once the screen has been black for three looks in a row: the boot menu's black waits
    # five seconds here, while the VM firmware's own black moments are brief (Esc there would
    # open its setup). The firmware's logo can come and go between two looks, so it's not waited for.
    if black_at 4 4; then (( ++blacks >= 3 )) && key esc; else blacks=0; fi
  done
  if [[ $seen == 1 ]]; then
    sleep 2; shot "7-boot-menu"
    # The menu on its dark page, the chosen line's highlight (a lighter band) there.
    hl=$(convert "$OUT/7-boot-menu.png" -depth 8 txt:- 2>/dev/null | grep -c '#35332F' || true)
    if (( ${hl:-0} > 1000 )); then pass "Esc at power-on shows Haint Blue's boot menu"; else flunk "No boot menu after Esc (see 7-boot-menu.png)"; fi
    key ret                                 # "Start Haint Blue"
    sleep 90; shot "8-started-from-menu"
    bar=$(convert "$OUT/8-started-from-menu.png" -crop 1280x1+0+4 -depth 8 txt:- 2>/dev/null | grep -c '#1C1B19')
    if (( ${bar:-0} > 800 )); then pass "Start Haint Blue from the boot menu works"; else flunk "Haint Blue didn't start from the boot menu (see 8-started-from-menu.png)"; fi
  else
    flunk "No boot menu after Esc on the black power-on screen (see 5-boot-*.png)"
  fi
  mon quit; sleep 2
fi

# --- a normal start, filmed: the logo screen from the boot menu's picture until the app -------
# About ten frames a second from power-on (tests/boot-film.py), with a network this time so
# Docs can open. Every frame between the first paper frame and the app must be the logo screen.
if [[ $SCENARIO == usb ]]; then
  log "A normal start, filmed"
  # As on a Mac that's been set up: the app to open is chosen (here Docs), so it opens
  # straight away instead of the first-start questions.
  line=$(sfdisk -d "$DISK" | grep -i 'type=0FC63DAF-8483-4772-8E79-3D69D8477DE4' | head -n 1)
  s0=$(sed -n 's/.*start= *\([0-9]*\).*/\1/p' <<<"$line"); z0=$(sed -n 's/.*size= *\([0-9]*\).*/\1/p' <<<"$line")
  printf 'docs\n' > "$WORK/default-app"
  if loop=$(sudo losetup --show -f -o $((s0 * 512)) --sizelimit $((z0 * 512)) "$DISK"); then
    # The last start was stopped, not shut down: its journal is replayed first (here, not at the
    # next start, where replaying it would undo the change below).
    { sudo e2fsck -fy "$loop" 2>&1 || true; } > "$OUT/film-fsck.txt"
    sudo debugfs -w -R "rm /var/lib/carrel/default-app" "$loop" >/dev/null 2>&1 || true
    printf 'write %s /var/lib/carrel/default-app\nsif /var/lib/carrel/default-app mode 0100644\n' "$WORK/default-app" \
      | sudo debugfs -w -f - "$loop" >/dev/null 2>&1
    if [[ $(sudo debugfs -R "cat /var/lib/carrel/default-app" "$loop" 2>/dev/null) == docs ]]; then log "Default app set: docs"; else log "WARN couldn't set the default app"; fi
    # Haint Blue's own startup picture (carrel-splash) at this start too, as on a Mac (where it
    # follows the backlight curtain, Intel only): carrel_splash=force in GRUB's environment puts
    # carrel.splash=force on the kernel's command line. The film then shows the hand-overs
    # (the picture, the boot screen, sway) for black frames and jumps. (Test disk only.)
    rm -f "$WORK/grubenv-film"; grub-editenv "$WORK/grubenv-film" create; grub-editenv "$WORK/grubenv-film" set carrel_splash=force
    sudo debugfs -w -R "rm /boot/grub/grubenv" "$loop" >/dev/null 2>&1 || true
    printf 'write %s /boot/grub/grubenv\nsif /boot/grub/grubenv mode 0100644\n' "$WORK/grubenv-film" | sudo debugfs -w -f - "$loop" >/dev/null 2>&1
    sudo debugfs -R "cat /boot/grub/grubenv" "$loop" 2>/dev/null | grep -q carrel_splash=force && log "Film: the startup picture forced on (carrel.splash=force)"
    # This virtual machine's graphics are drawn in software, in tiles, and its virtual screen
    # shows a frame while it's still being drawn (a Mac's Intel graphics show a frame once it's
    # drawn). For the film, sway draws with its plain CPU renderer, which finishes each frame
    # before showing it, so the film shows what a Mac shows. (Test disk only.)
    sudo debugfs -R "cat /usr/lib/carrel/bin/carrel-session" "$loop" 2>/dev/null \
      | sed 's|^exec sway |export WLR_RENDERER=pixman\nexec sway |' > "$WORK/carrel-session"
    if grep -q '^export WLR_RENDERER=pixman' "$WORK/carrel-session"; then
      sudo debugfs -w -R "rm /usr/lib/carrel/bin/carrel-session" "$loop" >/dev/null 2>&1
      printf 'write %s /usr/lib/carrel/bin/carrel-session\nsif /usr/lib/carrel/bin/carrel-session mode 0100755\n' "$WORK/carrel-session" \
        | sudo debugfs -w -f - "$loop" >/dev/null 2>&1
      log "Film: sway draws with its CPU renderer (this VM's software graphics show half-drawn frames)"
    fi
    sudo losetup -d "$loop"
  fi
  boot film -nic user,model=virtio-net-pci
  rc=0; python3 -I tests/boot-film.py "$WORK/mon.sock" "$OUT/boot-film" 240 > "$OUT/boot-film.txt" 2>&1 || rc=$?
  cat "$OUT/boot-film.txt"
  case $rc in
    0) pass "Startup stays on the logo screen until the app ($(grep -c . "$OUT/boot-film/frames.csv") frames filmed)" ;;
    1) flunk "Startup leaves the logo screen before the app: $(tail -n 1 "$OUT/boot-film.txt")" ;;
    *) flunk "Filmed start: $(tail -n 1 "$OUT/boot-film.txt")" ;;
  esac
  mon quit; sleep 2
fi

echo "" >> "$REPORT"
if [[ $fail == 0 ]]; then echo "**RESULT: PASSED**" >> "$REPORT"; else echo "**RESULT: FAILED**" >> "$REPORT"; fi
sed -i "1i ## Installer image test: $SCENARIO ($(date -u +%F\ %H:%MZ), carrel-os-$V.iso)\n" "$REPORT"
exit $fail
