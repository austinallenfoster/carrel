#!/bin/bash
# Boots a real Debian 13 virtual machine (QEMU/KVM), installs Haint Blue into it,
# reboots, and checks that it comes up as a Haint Blue machine. Saves screenshots
# (including a strip of frames across startup) and a report to $OUT.
#
#   tests/vm-test.sh fresh     a brand-new install from the package
#   tests/vm-test.sh migrate   install Haint Blue 1.4 (the script version) first, lock it,
#                              then update to the package the way `carrel update` does
#
# Needs: qemu-system-x86, qemu-utils, cloud-image-utils, socat, imagemagick,
# openssh-client, KVM. Built for GitHub's Ubuntu runners.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SCENARIO=${1:-fresh}
OUT=${OUT:-$PWD/vm-results/$SCENARIO}
# The look add-on version the package carries (the signed one, package/usr/lib/carrel/paper.crx).
ADDON_VER=$(grep -o "updatecheck [^>]*version=.[0-9.]*" package/usr/lib/carrel/paper-update.xml | grep -o "[0-9.]*$")
WORK=${WORK:-$PWD/vm-work/$SCENARIO}
IMAGE_URL=${IMAGE_URL:-https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2}
DEB=$(ls dist/carrel_*_all.deb | tail -n 1)
SWAY_DEB=$(ls dist/sway-haint-blue_*_amd64.deb | tail -n 1)   # tools/build-sway.sh
WLROOTS_DEB=$(ls dist/libwlroots-haint-blue_*_amd64.deb | tail -n 1)   # tools/build-wlroots.sh
mkdir -p "$OUT" "$WORK"
REPORT="$OUT/report.md"
: > "$REPORT"
fail=0

log()    { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$OUT/log.txt"; }
report() { printf '%s\n' "$*" >> "$REPORT"; }
pass()   { report "- ✅ $*"; log "PASS $*"; }
flunk()  { report "- ❌ $*"; log "FAIL $*"; fail=1; }

# --- the machine ---------------------------------------------------------------------
ssh_opts=(-i "$WORK/key" -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes -o ServerAliveInterval=5 -o ServerAliveCountMax=6)
vm()   { ssh "${ssh_opts[@]}" keeper@127.0.0.1 "$@"; }
vmtty() { ssh -tt "${ssh_opts[@]}" keeper@127.0.0.1 "$@"; }   # with a terminal, for password prompts
vmcp() { scp -P 2222 -i "$WORK/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$@"; }
monitor() { echo "$1" | socat - "UNIX-CONNECT:$WORK/mon.sock" >/dev/null 2>&1; }
shot() {   # name
  monitor "screendump $WORK/$1.ppm"; sleep 0.5
  convert "$WORK/$1.ppm" "$OUT/$1.png" 2>/dev/null && rm -f "$WORK/$1.ppm"
}
wait_ssh() {   # seconds
  local limit=$1 start=$SECONDS err
  while true; do
    if err=$(vm true 2>&1); then log "ssh ready after $((SECONDS - start))s"; return 0; fi
    if (( SECONDS - start >= limit )); then log "ssh still failing after ${limit}s: $err"; return 1; fi
    sleep 5
  done
}

prepare_image() {
  log "Downloading the Debian 13 image"
  [[ -f $WORK/base.qcow2 ]] || curl -fsSL -o "$WORK/base.qcow2" "$IMAGE_URL" || { flunk "Couldn't download $IMAGE_URL"; return 1; }
  qemu-img create -f qcow2 -F qcow2 -b "$WORK/base.qcow2" "$WORK/disk.qcow2" 20G >/dev/null
  rm -f "$WORK/key" "$WORK/key.pub"
  ssh-keygen -q -t ed25519 -N "" -f "$WORK/key"
  cat > "$WORK/user-data" <<EOF
#cloud-config
hostname: carrel-test
users:
  - name: keeper
    groups: [sudo]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: false
    plain_text_passwd: keeper
    ssh_authorized_keys: ["$(cat "$WORK/key.pub")"]
EOF
  printf 'instance-id: carrel-test\nlocal-hostname: carrel-test\n' > "$WORK/meta-data"
  cloud-localds "$WORK/seed.img" "$WORK/user-data" "$WORK/meta-data"
}

boot() {
  log "Starting the virtual machine"
  qemu-system-x86_64 -enable-kvm -cpu host -smp 2 -m 4096 \
    -drive "file=$WORK/disk.qcow2,if=virtio" -drive "file=$WORK/seed.img,if=virtio,format=raw" \
    -netdev user,id=n0,hostfwd=tcp::2222-:22 -device virtio-net-pci,netdev=n0 \
    -device virtio-vga -display none -device qemu-xhci,id=xhci \
    -audiodev "wav,id=snd0,path=$WORK/sound.wav" -device intel-hda -device hda-output,audiodev=snd0 \
    -monitor "unix:$WORK/mon.sock,server,nowait" -serial "file:$WORK/serial.log" \
    -pidfile "$WORK/qemu.pid" -daemonize
}

reboot_and_film() {   # prefix
  log "Rebooting; filming startup"
  vm sudo systemctl reboot >/dev/null 2>&1 || true
  sleep 3
  local i
  for i in $(seq -w 1 30); do shot "$1-boot-$i"; sleep 2; done
  # Once the paper boot screen is up, does any later picture go dark? (Reported, not failed:
  # a frame every two seconds catches some moments and misses others.)
  local seen=0 dark="" m
  for i in $(seq -w 1 30); do
    m=$(convert "$OUT/$1-boot-$i.png" -resize 1x1\! -format '%[fx:int(255*r)]' info: 2>/dev/null || echo -1)
    (( m > 150 )) && seen=1
    (( seen && m >= 0 && m < 60 )) && dark+=" $i"
  done
  if [[ -z $dark ]]; then pass "Startup stays on paper after the boot screen (no dark moment caught)"
  else report "- ⚠️ A dark moment during startup, pictures:$dark ($1-boot-NN.png)"; log "WARN dark startup frames:$dark"; fi
  wait_ssh 300 || { flunk "The machine didn't come back after rebooting"; return 1; }
  sleep 90                              # let the session start, Docs open and the add-ons install
  shot "$1-desktop"
}

# Install Haint Blue 1.4 (the last script version) from the main branch history.
install_14() {
  log "Installing Haint Blue 1.4 (script version)"
  git show c818881:carrel-setup.sh > "$WORK/carrel-setup-1.4.sh" || { flunk "Couldn't get the 1.4 script"; return 1; }
  vmcp "$WORK/carrel-setup-1.4.sh" keeper@127.0.0.1:/tmp/carrel-setup-1.4.sh
  if vm "sudo timeout 2700 bash /tmp/carrel-setup-1.4.sh install" > "$OUT/install-1.4.log" 2>&1; then pass "Haint Blue 1.4 installed"; else flunk "Haint Blue 1.4 install failed (see install-1.4.log)"; return 1; fi
}

# The keyholder lock, typed in as a keyholder would.
lock_it() {   # command
  log "Locking (keyholder passwords)"
  # Type each answer after a pause, like a person: the password prompt throws away typed-ahead input.
  if { sleep 3; printf 'YES\n'; sleep 2; printf 'boot-pass\n'; sleep 2; printf 'boot-pass\n';
       sleep 45; printf 'admin-pass\n'; sleep 3; printf 'admin-pass\n'; sleep 10; } \
       | vmtty "timeout 180 $1" > "$OUT/lock.log" 2>&1 \
     && vm "sudo grep -q password_pbkdf2 /boot/grub/grub.cfg"; then
    pass "Keyholder lock set"
  else
    flunk "Keyholder lock failed (see lock.log)"
  fi
}

# The keyholder's maintenance terminal, from the panel's Keyholder tab (as its button sends):
# refused with a wrong password; with theirs, a terminal on the Haint Blue screen, signed in as
# keeper. And the boot menu's sign-in is keeper too.
check_maintenance_terminal() {
  log "Checking the maintenance terminal"
  local api='curl -fsS -m 60 -H "X-Writerdeck: 1" -H "Content-Type: application/json"'
  if vm "$api -d '{\"password\": \"not-it\"}' http://127.0.0.1:8099/api/keyholder/terminal" | grep -q '"ok": false'; then
    pass "Maintenance terminal refused with a wrong password"; else flunk "Maintenance terminal opened with a wrong password"; fi
  vm "$api -d '{\"password\": \"admin-pass\"}' http://127.0.0.1:8099/api/keyholder/terminal" > "$OUT/maintenance-terminal.json" 2>&1
  sleep 4
  shot maintenance-terminal
  if grep -q '"ok": true' "$OUT/maintenance-terminal.json" && writer_sway "-t get_tree" 2>/dev/null | grep -q '"app_id": "io.carrel.maintenance"' \
     && vm "pgrep -u keeper -x bash >/dev/null"; then
    pass "Maintenance terminal opens from the panel, signed in as keeper"; else flunk "No maintenance terminal (maintenance-terminal.json, .png)"; fi
  # Outside the panel's sandbox (its own /tmp and /var/tmp, gone when it restarts): the same
  # files as everything else, so an update's tools work in it.
  local fpid
  fpid=$(vm "pgrep -n -x foot" 2>/dev/null)
  if [[ -n $fpid ]] && vm "sudo test \"\$(sudo readlink /proc/$fpid/ns/mnt)\" = \"\$(sudo readlink /proc/1/ns/mnt)\"" 2>/dev/null; then
    pass "The maintenance terminal sees the system's own /tmp and /var/tmp (not the panel's sandbox)"
  else flunk "The maintenance terminal runs in the panel's sandbox (foot $fpid)"; fi
  # An update restarts the panel: the terminal (with the update in it) stays open.
  vm "sudo systemctl restart carrel-panel" >/dev/null 2>&1; sleep 3
  if writer_sway "-t get_tree" 2>/dev/null | grep -q '"app_id": "io.carrel.maintenance"'; then
    pass "The maintenance terminal stays open when the panel restarts (as in an update)"; else flunk "The maintenance terminal closed with the panel"; fi
  writer_sway "'[app_id=\"io.carrel.maintenance\"] kill'" >/dev/null 2>&1; sleep 1
  if vm "sudo grep -q 'superusers=\"keeper\"' /boot/grub/grub.cfg"; then pass "The boot menu's sign-in is keeper"; else flunk "The boot menu's sign-in isn't keeper"; fi
}

# The keyholder lock, from the panel's Keyholder tab (same request its Lock button sends).
panel_lock() {
  log "Locking from the panel"
  local api='curl -fsS -m 300 -H "X-Writerdeck: 1" -H "Content-Type: application/json"'
  vm "$api -d '{\"password\": \"\"}' http://127.0.0.1:8099/api/keyholder/lock" > "$OUT/panel-lock-empty.json" 2>&1
  if grep -q '"ok": false' "$OUT/panel-lock-empty.json"; then pass "Panel refuses an empty keyholder password"; else flunk "Panel accepted an empty password"; fi
  vm "$api -d '{\"password\": \"admin-pass\"}' http://127.0.0.1:8099/api/keyholder/lock" > "$OUT/panel-lock.json" 2>&1
  if grep -q '"locked": true' "$OUT/panel-lock.json" && vm "sudo grep -q password_pbkdf2 /boot/grub/grub.cfg"; then
    pass "Keyholder lock set from the panel"; else flunk "Panel lock failed (see panel-lock.json)"; fi
  if vm "$api -d '{\"password\": \"other-pass\"}' http://127.0.0.1:8099/api/keyholder/lock" | grep -q 'already locked'; then
    pass "Panel won't lock twice"; else flunk "Panel let the lock be set again"; fi
}

laptop_network() {
  log "Handing the VM's network to NetworkManager, as on a laptop"
  vm "sudo sh -c 'mkdir -p /etc/cloud/cloud.cfg.d && echo \"network: {config: disabled}\" > /etc/cloud/cloud.cfg.d/99-carrel-test.cfg && rm -f /etc/netplan/*.yaml && systemctl disable systemd-networkd.service systemd-networkd.socket systemd-networkd-wait-online.service >/dev/null 2>&1'" || true
}

install_package() {
  log "Installing the Haint Blue package with the setup script"
  vmcp carrel-setup.sh "$DEB" "$SWAY_DEB" "$WLROOTS_DEB" keeper@127.0.0.1:/tmp/
  # Same path `carrel update` takes: the setup script's install, run as root from the admin account.
  # Broadcom's Wi-Fi driver goes only on Macs with a Broadcom Wi-Fi chip, which a virtual
  # machine never has: the fresh install pretends it has one (to check the driver installs
  # and builds), the update from 1.4 checks the driver 1.4 put everywhere comes off again.
  local wifi=none; [[ $SCENARIO == fresh ]] && wifi=broadcom
  if vm "sudo cp /tmp/carrel-setup.sh /var/tmp/carrel-update.sh && sudo CARREL_DEB=/tmp/$(basename "$DEB") CARREL_SWAY_DEB=/tmp/$(basename "$SWAY_DEB") CARREL_WLROOTS_DEB=/tmp/$(basename "$WLROOTS_DEB") CARREL_WIFI_DRIVER=$wifi timeout 2700 bash /var/tmp/carrel-update.sh install" > "$OUT/install-package.log" 2>&1; then
    pass "Haint Blue $(cat VERSION) package installed"
  else
    flunk "Package install failed (see install-package.log)"
    tail -n 25 "$OUT/install-package.log" | sed 's/^/    | /' | tee -a "$OUT/log.txt"
    return 1
  fi
}

# Talk to the writer's screen (sway) from outside, as root.
writer_sway() {   # swaymsg arguments, as one string
  local uid sock
  uid=$(vm id -u writer 2>/dev/null)
  sock=$(vm "sudo sh -c 'ls /run/user/$uid/sway-ipc.*.sock | head -n 1'" 2>/dev/null)
  vm "sudo -u writer env SWAYSOCK=$sock swaymsg $1"
}

# First start: the panel asks which app opens at power-on. Answer it the way the panel's
# buttons do, then close the panel.
first_start() {
  log "Answering the first-start question"
  mv "$OUT/pkg-desktop.png" "$OUT/pkg-welcome.png" 2>/dev/null
  if writer_sway "-t get_tree" 2>/dev/null | grep -q '"app_id": "io.carrel.panel"'; then
    pass "First start asks which app to open (panel showing)"
  else
    flunk "First start didn't ask which app to open"
  fi
  if vm "curl -fsS -H 'X-Writerdeck: 1' -H 'Content-Type: application/json' -d '{\"default\": \"docs\"}' http://127.0.0.1:8099/api/apps" | grep -q '"ok": true'; then
    pass "Chose Docs for power-on"
  else
    flunk "Couldn't choose the power-on app"
  fi
  sleep 2
  writer_sway "'[app_id=\"io.carrel.panel\"] kill'" >/dev/null 2>&1 || true
  sleep 60                              # Docs opens and the add-ons install
  shot "pkg-desktop"
  # The paper look on Google's sign-in page: the page draws (white), and nothing red is
  # left (Google's "G" has red, yellow and green; paper keeps only Haint Blue).
  local white red
  white=$(convert "$OUT/pkg-desktop.png" -crop 1280x770+0+30 -depth 8 txt:- 2>/dev/null | grep -c '#FFFFFF\|#FEFEFE\|#FDFDFD' || true)
  red=$(convert "$OUT/pkg-desktop.png" -crop 1280x770+0+30 -fx '(r-g>0.25 && r-b>0.25) ? 1 : 0' -format '%[fx:round(mean*w*h)]' info: 2>/dev/null || echo 999)
  if (( ${white:-0} > 40000 && ${red:-999} < 15 )); then pass "Paper look on the sign-in page ($red red pixels)"
  else flunk "No paper look on the sign-in page ($white white, $red red pixels; see pkg-desktop.png)"; fi
}

# The other app: Cmd+Tab's command, then what the lock blocked on Word's way to Microsoft's sign-in.
check_switching() {
  log "Switching to Word"
  writer_sway "exec /usr/lib/carrel/bin/carrel-switch next" >/dev/null 2>&1
  sleep 75                              # Word opens, signs-in redirects settle, add-ons install
  shot "word"
  local tree; tree=$(writer_sway "-t get_tree" 2>/dev/null)
  printf '%s\n' "$tree" > "$OUT/sway-tree-word.json"
  if python3 -I - "$OUT/sway-tree-word.json" <<'PY2'
import json, sys
def walk(n, ws=None):
    if n.get("type") == "workspace":
        ws = n.get("name")
    if (n.get("app_id") or "").startswith("chrome-word.cloud.microsoft") and ws == "word":
        return True
    return any(walk(c, ws) for c in n.get("nodes", []) + n.get("floating_nodes", []))
sys.exit(0 if walk(json.load(open(sys.argv[1]))) else 1)
PY2
  then pass "Cmd+Tab's switch opens Word on its own screen"; else flunk "No Word window on the word screen (see sway-tree-word.json)"; fi
  if writer_sway "-t get_workspaces" 2>/dev/null | python3 -I -c 'import json,sys; sys.exit(0 if any(w["focused"] and w["name"] == "word" for w in json.load(sys.stdin)) else 1)'; then
    pass "Word's screen is showing"; else flunk "Word's screen isn't showing"; fi
  if grep -q '"app_id": "chrome-docs.google.com' <<<"$tree"; then pass "Docs still open behind it"; else flunk "Docs closed when switching"; fi
  if vm "pgrep -u writer -f 'chromium.*--user-data-dir=/home/writer/.config/carrel-word' >/dev/null"; then pass "Word runs in its own browser profile"; else flunk "Word not in its own profile"; fi
  if vm "sudo test -d /home/writer/.config/carrel-word/Default/Extensions/ehcgponipmpiacffpejjhfacobbbnkoi/${ADDON_VER}_0"; then pass "Look add-on $ADDON_VER installed for Word"; else flunk "Look add-on $ADDON_VER not installed for Word"; fi
  vm "sudo cat /var/lib/carrel/blocked.json" > "$OUT/blocked-word-signin.json" 2>/dev/null || true
  log "Blocked on the way to Word's sign-in: $(tr -d '\n' < "$OUT/blocked-word-signin.json" | head -c 600)"
  # The blocked-sites log: open a page the lock refuses, and look for it in the log.
  writer_sway "exec 'chromium --ozone-platform=wayland --user-data-dir=/home/writer/.config/carrel-word --app=https://example.com/carrel-blocked-test'" >/dev/null 2>&1
  sleep 15
  if vm "sudo grep -q 'example.com/carrel-blocked-test' /var/lib/carrel/blocked.json"; then pass "Blocked-sites log records refused pages"; else flunk "Blocked page not in the blocked-sites log"; fi
  writer_sway "'[app_id=\"^chrome-example\"] kill'" >/dev/null 2>&1 || true
  if vm "grep -q 'Ctrl+Tab exec /usr/lib/carrel/bin/carrel-switch next' /var/lib/carrel/sway-apps.conf"; then pass "Cmd+Tab bound to the app switcher"; else flunk "Cmd+Tab not bound"; fi
  if vm "getent ahostsv4 th.bing.com" 2>/dev/null | grep -q '^0\.0\.0\.0'; then pass "Bing image search blocked"; else flunk "Bing pictures not blocked"; fi
  writer_sway "exec /usr/lib/carrel/bin/carrel-switch docs" >/dev/null 2>&1
  sleep 3
  shot "back-to-docs"
}

# The panel opens under what was clicked: the ghost's pages at the left, Wi-Fi at the right,
# both just under the top bar (sway rules from carrel-panel-place).
check_panel_place() {
  local page want
  for page in home wifi; do
    writer_sway "exec /usr/lib/carrel/bin/carrel-panel-window $page" >/dev/null 2>&1
    sleep 8
    shot "panel-$page"
    writer_sway "-t get_tree" > "$OUT/sway-tree-panel-$page.json" 2>/dev/null
    want=$([ "$page" = home ] && echo left || echo right)
    if python3 -I - "$OUT/sway-tree-panel-$page.json" "$want" <<'PY3'
import json, sys
tree, want = json.load(open(sys.argv[1])), sys.argv[2]
out = {}
def walk(n, o=None):
    if n.get("type") == "output":
        o = n["rect"]
    if (n.get("app_id") or "") == "io.carrel.panel":
        out["r"], out["o"] = n["rect"], o
    for c in n.get("nodes", []) + n.get("floating_nodes", []):
        walk(c, o)
walk(tree)
if "r" not in out:
    print("no panel window"); sys.exit(1)
r, o = out["r"], out["o"]
print(f"panel at x={r['x']} y={r['y']} w={r['width']} on a {o['width']}-wide screen")
top_ok = o["y"] + 20 <= r["y"] <= o["y"] + 40
side_ok = (r["x"] - o["x"] <= 16) if want == "left" else (o["x"] + o["width"] - (r["x"] + r["width"]) <= 16)
sys.exit(0 if top_ok and side_ok and r["x"] >= o["x"] and r["x"] + r["width"] <= o["x"] + o["width"] else 1)
PY3
    then pass "Panel from the ${page/home/ghost} opens at the $want, under the bar"
    else flunk "Panel from the ${page/home/ghost} is not at the $want under the bar"; fi
    writer_sway "'[app_id=\"io.carrel.panel\"]' kill" >/dev/null 2>&1
    sleep 2
  done
}

# LibreOffice Writer: its own screen, only Writer, no network, the documents folder and its
# backups, the look and focus settings, and Writer's documents onto a USB stick (a stick
# plugged into the virtual machine, then read back here).
check_writer() {
  log "Opening Writer"
  local api='curl -fsS -m 120 -H "X-Writerdeck: 1" -H "Content-Type: application/json"'
  if vm "$api http://127.0.0.1:8099/api/apps" | grep -q '"id": "writer".*"local": true'; then
    pass "Writer is one of the apps (local)"; else flunk "Writer not among the apps"; fi
  writer_sway "exec /usr/lib/carrel/bin/carrel-switch writer" >/dev/null 2>&1
  sleep 45
  shot "writer"
  writer_sway "-t get_tree" > "$OUT/sway-tree-writer.json" 2>/dev/null
  if python3 -I - "$OUT/sway-tree-writer.json" <<'PY2'
import json, sys
def walk(n, ws=None):
    if n.get("type") == "workspace":
        ws = n.get("name")
    if (n.get("app_id") or "") == "libreoffice-writer" and ws == "writer":
        return True
    return any(walk(c, ws) for c in n.get("nodes", []) + n.get("floating_nodes", []))
sys.exit(0 if walk(json.load(open(sys.argv[1]))) else 1)
PY2
  then pass "Writer opens on its own screen"; else flunk "No Writer window on the writer screen (see sway-tree-writer.json, writer.png)"; fi
  if grep -q '"app_id": "libreoffice-startcenter"' "$OUT/sway-tree-writer.json"; then flunk "LibreOffice's start screen is showing"; else pass "No LibreOffice start screen"; fi
  local pid
  pid=$(vm "pgrep -u writer -f soffice.bin | head -n 1")
  if [[ -n $pid ]] && [[ $(vm "sudo readlink /proc/$pid/ns/net") != "$(vm "sudo readlink /proc/1/ns/net")" ]]; then
    pass "Writer runs without network (a network space of its own)"; else flunk "Writer isn't cut off from the network (pid '$pid')"; fi
  if [[ -n $pid ]] && vm "sudo nsenter -t $pid -n ip -o link show" 2>/dev/null | grep -qv ': lo:'; then
    flunk "Writer's network space has more than loopback"; else pass "Writer's network space is empty"; fi
  if vm "dpkg -l | grep -E '^ii +libreoffice-(calc|impress|draw|base|math) '" >/dev/null; then
    flunk "Other LibreOffice programs are installed"; else pass "Only LibreOffice Writer installed (no Calc, Impress, Draw, Base, Math)"; fi
  if vm "sudo test -d /home/writer/Writing/Backups"; then pass "Writing folder with Backups"; else flunk "No Writing/Backups folder"; fi
  vm "sudo cat /home/writer/.config/carrel-writer/user/registrymodifications.xcu" > "$OUT/writer-registry.xcu" 2>/dev/null || true
  if grep -q "SymbolStyle.*<value>sifr" "$OUT/writer-registry.xcu" && grep -q "standardbar'.*Visible.*<value>false" "$OUT/writer-registry.xcu"; then
    pass "Writer set up for the paper look and focus mode"; else flunk "Writer's look/focus settings missing (see writer-registry.xcu)"; fi
  if vm "grep -q MacroSecurityLevel /usr/lib/libreoffice/share/registry/haint-blue.xcd"; then pass "Macros and add-ons switched off for Writer"; else flunk "Writer's lockdown settings missing"; fi
  # Writer's documents onto a USB stick.
  vm "sudo -u writer cp /etc/os-release '/home/writer/Writing/Chapter One.txt'"
  rm -f "$WORK/usb.img"; truncate -s 64M "$WORK/usb.img"; mkfs.vfat -n HBTEST "$WORK/usb.img" >/dev/null
  monitor "drive_add 0 if=none,id=stick,file=$WORK/usb.img,format=raw"
  monitor "device_add usb-storage,bus=xhci.0,drive=stick,id=stickdev"
  sleep 6
  vm "$api http://127.0.0.1:8099/api/usb" > "$OUT/usb-status.json" 2>&1
  if grep -q '"label": "HBTEST"' "$OUT/usb-status.json"; then pass "Panel finds the USB stick"; else flunk "Panel didn't find the USB stick (see usb-status.json)"; fi
  vm "$api -d '{}' http://127.0.0.1:8099/api/usb/copy" > "$OUT/usb-copy.json" 2>&1
  monitor "device_del stickdev"
  sleep 3
  if grep -q '"ok": true' "$OUT/usb-copy.json" && mdir -i "$WORK/usb.img" -/ -b :: 2>/dev/null | grep -q "Chapter One.txt"; then
    pass "Writer's documents copied to the USB stick (read back from the stick)"
  else
    flunk "USB copy didn't land (see usb-copy.json; on the stick: $(mdir -i "$WORK/usb.img" -/ -b :: 2>/dev/null | tr '\n' ' ' | head -c 300))"
  fi
  if vm "findmnt /run/carrel/usb" >/dev/null 2>&1; then flunk "USB stick still mounted after the copy"; else pass "USB stick let go after the copy"; fi
  writer_sway "exec /usr/lib/carrel/bin/carrel-switch docs" >/dev/null 2>&1
  sleep 3
}

# The panel's Updates tab, end to end: a stand-in "newer Haint Blue" from this commit's
# tests/fixtures, one click in the panel (no password, even on a locked Haint Blue), the update
# job, the result.
check_ui_update() {
  log "Updating from the panel"
  local sha url api='curl -fsS -H "X-Writerdeck: 1" -H "Content-Type: application/json"'
  sha=$(git rev-parse HEAD)
  url="https://raw.githubusercontent.com/austinallenfoster/haint-blue/$sha/tests/fixtures/fake-update.sh"
  vm "sudo sed -i 's#^UPDATE_URL=.*#UPDATE_URL=\"$url\"#' /etc/carrel/carrel.conf"
  vm "$api 'http://127.0.0.1:8099/api/update?check=1'" > "$OUT/update-check.json" 2>&1
  if grep -q '"available": "9.9"' "$OUT/update-check.json"; then pass "Updates tab finds a newer Haint Blue"; else flunk "Updates tab didn't find the update (see update-check.json)"; fi
  local locked; locked=$(vm "$api http://127.0.0.1:8099/api/keyholder" | grep -o '"locked": [a-z]*' || true)
  if vm "$api -d '{}' http://127.0.0.1:8099/api/update/install" | grep -q '"ok": true'; then
    pass "Update started with one click, no password ($locked)"; else flunk "Update didn't start with one click ($locked)"; fi
  local i
  for i in $(seq 1 30); do vm "sudo test -f /var/lib/carrel/update/result" && break; sleep 3; done
  vm "$api http://127.0.0.1:8099/api/update" > "$OUT/update-status.json" 2>&1
  if grep -q '"result": 0' "$OUT/update-status.json" && grep -q 'Fake update' "$OUT/update-status.json"; then
    pass "Update ran from the panel and finished"; else flunk "Update from the panel didn't finish (see update-status.json)"; fi
}

check_passkeys() {
  if vm "id -nG writer" | tr ' ' '\n' | grep -qx bluetooth; then pass "Browser can use Bluetooth (phone passkeys)"; else flunk "writer not in the bluetooth group"; fi
  if vm "grep -q '\"gds.google.com\"' /etc/chromium/policies/managed/carrel.json"; then pass "Google's passkey pages allowed"; else flunk "gds.google.com not allowed"; fi
}

# Shutting down (the panel's Shut down and Restart run carrel-paper down first): the logo comes
# back over the screen as the warm tint leaves, and the tint stays off. Then undone, to go on.
check_going_down() {
  log "Checking the screen going down"
  local uid sock
  uid=$(vm id -u writer 2>/dev/null)
  sock=$(vm "sudo sh -c 'ls /run/user/$uid/sway-ipc.*.sock | head -n 1'" 2>/dev/null)
  vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid SWAYSOCK=$sock /usr/lib/carrel/bin/carrel-paper down" >/dev/null 2>&1
  sleep 5
  shot going-down
  if python3 -I -W ignore - "$OUT/going-down.png" <<'PY'
import sys
from PIL import Image
px = list(Image.open(sys.argv[1]).convert("RGB").getdata())
paper = sum(1 for c in px if max(abs(c[0] - 246), abs(c[1] - 244), abs(c[2] - 239)) <= 3)
sys.exit(0 if 0.9 * len(px) < paper < len(px) else 1)   # the paper page, with the logo on it
PY
  then pass "Shutting down: the logo page back over the screen, untinted"; else flunk "Shutting down: the screen isn't the logo page (going-down.png)"; fi
  if vm "pgrep -u writer -x gammastep >/dev/null"; then flunk "Shutting down: the warm tint came back"
  else pass "Shutting down: the warm tint stays off"; fi
  # With the logo up: the startup progress, as carrel-start runs it, at "opening Google Docs".
  vm "sudo -u writer sh -c 'mkdir -p /tmp/progress-test && echo open docs > /tmp/progress-test/carrel-start-stage'
      sudo -u writer env XDG_RUNTIME_DIR=/tmp/progress-test SWAYSOCK=$sock timeout 6 /usr/lib/carrel/bin/carrel-start-progress >/dev/null 2>&1 &" >/dev/null 2>&1
  sleep 4
  shot startup-progress
  if python3 -I -W ignore - "$OUT/startup-progress.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size
px = list(im.crop((0, h // 2, w, h)).getdata())        # under the logo
near = lambda ref, t: sum(1 for c in px if max(abs(c[i] - ref[i]) for i in range(3)) <= t)
teal, ghost, track = near((79, 138, 143), 6), near((127, 182, 187), 6), near((222, 218, 209), 3)
print(f"teal {teal}, ghost {ghost}, track {track}")
sys.exit(0 if teal > 100 and ghost > 200 and track > 100 else 1)
PY
  then pass "Startup progress on the logo: the bar, the ghost and the step's line"; else flunk "Startup progress not drawn on the logo (startup-progress.png)"; fi
  sleep 3
  vm "sudo rm -f /run/user/$uid/carrel-going-down; sudo -u writer env SWAYSOCK=$sock swaymsg startup_cover off" >/dev/null 2>&1
  sleep 3
}

# The sound: a sound card (QEMU's Intel HD Audio, recorded to sound.wav), the volume keys
# (F10 to F12 on a Mac) and what the top bar shows, the sounds playing (heard in the recording).
check_sound() {
  log "Checking the sound"
  local uid st before after
  uid=$(vm id -u writer 2>/dev/null)
  sstate() { vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid /usr/lib/carrel/bin/carrel-sound state" 2>/dev/null; }
  level() { python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(s.get("level"), s.get("muted"))' 2>/dev/null; }
  st=$(sstate); log "sound: $st"
  if [[ $st == *'"card": "'* && $st != *'"level": null'* ]]; then pass "A sound card and its volume ($st)"
  else flunk "No sound card or volume control ($st)"; vm "cat /proc/asound/cards; amixer scontrols" 2>&1 | sed 's/^/    | /'; return; fi
  vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid /usr/lib/carrel/bin/carrel-sound down" >/dev/null 2>&1   # room to go up
  read -r l0 _ < <(sstate | level)
  monitor "sendkey volumeup"; sleep 0.3; monitor "sendkey volumeup"; sleep 0.6
  shot sound-volume
  read -r l1 m1 < <(sstate | level)
  if [[ $l0 =~ ^[0-9]+$ && $l1 =~ ^[0-9]+$ ]] && (( l1 == l0 + 2 )) && [[ $m1 == False ]]; then pass "Volume up key: two steps ($l0 to $l1 of 16)"
  else flunk "Volume up key: $l0 to $l1 (muted $m1)"; fi
  sleep 3; shot sound-after
  # The bar: the speaker and the volume right after the key, gone a couple of seconds later.
  ink() { convert "$OUT/$1.png" -crop 600x22+680+0 -fx '(r>0.7 && g>0.7) ? 1 : 0' -format '%[fx:round(mean*w*h)]' info: 2>/dev/null; }
  local a b; a=$(ink sound-volume); b=$(ink sound-after)
  if (( ${a:-0} > ${b:-0} + 40 )); then pass "The top bar shows the volume for a moment ($a then $b bright pixels)"
  else flunk "The top bar didn't show the volume (sound-volume.png: $a, sound-after.png: $b)"; fi
  monitor "sendkey audiomute"
  # The volume shows for 1.8 seconds, then the bar keeps only the speaker with a slash (looked
  # at up to three times: a busy VM redraws late).
  local c
  for _ in 1 2 3; do
    sleep 3; shot sound-muted; c=$(ink sound-muted)
    (( ${c:-0} > ${b:-0} + 12 )) && break
  done
  read -r _ m2 < <(sstate | level)
  if [[ $m2 == True ]] && (( ${c:-0} > ${b:-0} + 12 )); then pass "Mute key: sound off, and the speaker with a slash stays in the bar"
  else flunk "Mute key: muted $m2, bar $c vs $b (sound-muted.png)"; fi
  before=$(stat -c %s "$WORK/sound.wav" 2>/dev/null || echo 0)
  vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid /usr/lib/carrel/bin/carrel-sound play start" >/dev/null 2>&1
  monitor "sendkey audiomute"; sleep 1
  read -r _ m3 < <(sstate | level)
  [[ $m3 == False ]] || flunk "Mute key again: still muted"
  if vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid /usr/lib/carrel/bin/carrel-sound play start"; then pass "The start sound plays"
  else flunk "The start sound didn't play"; fi
  vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid /usr/lib/carrel/bin/carrel-sound play shutdown" >/dev/null 2>&1
  sleep 1
  after=$(stat -c %s "$WORK/sound.wav" 2>/dev/null || echo 0)
  # Heard: the recording grew, and what it got isn't silence.
  if python3 -I - "$WORK/sound.wav" "$before" <<'PY'
import array, sys
path, start = sys.argv[1], int(sys.argv[2])
with open(path, "rb") as fh:
    fh.seek(max(start, 44))
    data = fh.read()
data = data[: len(data) // 2 * 2]
a = array.array("h", data)
loud = max((abs(x) for x in a), default=0)
print(f"{len(a)} samples since, loudest {loud}")
sys.exit(0 if loud > 300 else 1)
PY
  then pass "The sounds reach the speakers ($before to $after bytes recorded)"; else flunk "Nothing heard from the sounds ($before to $after bytes)"; fi
  # Off in the panel: nothing plays (and nothing waits).
  local api='curl -fsS -m 30 -H "X-Writerdeck: 1" -H "Content-Type: application/json"'
  vm "$api -d '{\"sounds\": false}' http://127.0.0.1:8099/api/sound" > "$OUT/sound-off.json" 2>&1
  local t0=$SECONDS
  vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid /usr/lib/carrel/bin/carrel-sound play start" >/dev/null 2>&1
  if grep -q '"sounds": false' "$OUT/sound-off.json" && (( SECONDS - t0 < 2 )); then pass "Sounds off in the panel: none play"
  else flunk "Sounds off in the panel: $(cat "$OUT/sound-off.json")"; fi
  vm "$api -d '{\"sounds\": true}' http://127.0.0.1:8099/api/sound" >/dev/null 2>&1
}

# The backlight curtain for the graphics driver's takeover (on a Mac): in the startup image,
# and here (QEMU's graphics, not Intel's) it does nothing, so nothing waits on it.
check_curtain() {
  log "Checking the backlight curtain"
  local n line
  n=$(vm "sudo lsinitramfs /boot/initrd.img-\$(uname -r) | grep -c carrel-curtain" 2>/dev/null)
  if [[ $n == 2 ]]; then pass "The backlight curtain is in the startup image (its script and its program)"
  else
    flunk "The backlight curtain isn't in the startup image ($n of 2 files)"
    { echo "== in the startup image:"; vm "sudo lsinitramfs /boot/initrd.img-\$(uname -r) | grep -E 'carrel|init-top|ORDER'"
      echo "== /boot:"; vm "ls -l /boot; cat /var/lib/carrel/boot-screen.sum"
      echo "== rebuilt now:"; vm "sudo update-initramfs -u -k \$(uname -r) -v 2>&1 | grep -iE 'curtain|carrel|E:|W:|fail'"
      echo "== after:"; vm "sudo lsinitramfs /boot/initrd.img-\$(uname -r) | grep -E 'carrel'"; } > "$OUT/curtain-initramfs.txt" 2>&1
    sed 's/^/    | /' "$OUT/curtain-initramfs.txt" | head -40
  fi
  # (Its kernel-log line is filed under its own name, carrel-curtain, not the kernel's.)
  line=$(vm "sudo journalctl -b --no-pager -t carrel-curtain -o cat | head -n 1" 2>/dev/null)
  if [[ $line == *"not Intel graphics"* ]] && ! vm "test -e /run/carrel-curtain" 2>/dev/null; then
    pass "The curtain left QEMU's screen alone ($line)"
  else flunk "The curtain on QEMU's screen: '$line'"; fi
  # Haint Blue's sway says when its first frame is on the screen (the curtain lifts then).
  local uid; uid=$(vm id -u writer 2>/dev/null)
  # (The writer's runtime folder is the writer's alone: read as root.)
  local cue; cue=$(vm "sudo cat /run/user/$uid/carrel-startup-shown" 2>/dev/null)
  if [[ $cue == sway ]] && vm "sudo test -e /run/user/$uid/carrel-start-ran" 2>/dev/null; then
    pass "Sway says when the startup screen is on the panel (the curtain's cue: $cue)"
  else
    flunk "No word from sway that the startup screen is on the panel ('$cue')"
    { echo "== sway's environment:"; vm "sudo cat /proc/\$(pgrep -n -x sway)/environ | tr '\\0' '\\n' | grep -E '^SWAY_|^XDG_RUNTIME'"
      echo "== sway's word:"; vm "sudo journalctl -b --no-pager -o cat | grep -iE 'startup (picture|background|cover)' | head -n 12"
      echo "== the files:"; vm "sudo ls -la /run/user/$uid/ | grep -E 'carrel-(startup|start-ran)'"; } > "$OUT/curtain-cue.txt" 2>&1
    sed 's/^/    | /' "$OUT/curtain-cue.txt"
  fi
}

# carrel-splash (a Mac's startup picture before sway, from the startup image, after a curtain):
# in the startup image with its picture; and drawn for real on QEMU's screen, with the session
# stopped so the screen is free, as it is at that point of a Mac's start.
check_splash() {
  log "Checking the startup picture (carrel-splash)"
  local n out
  # From the installed system now (carrel-splash.service): the startup image is over too soon
  # on the Macs (1.58-1.61 ran it from there).
  n=$(vm "sudo lsinitramfs /boot/initrd.img-\$(uname -r) | grep -cE 'bin/carrel-splash\$|share/carrel/splash.rgb\$'" 2>/dev/null)
  if [[ $n == 0 ]] && vm "systemctl is-enabled carrel-splash.service" | grep -qx enabled \
     && vm "test -s /boot/grub/carrel/logo-screen.rgb"; then
    pass "carrel-splash runs from the installed system (its service on, its picture on the disk, nothing in the startup image)"
  else flunk "carrel-splash not set up to run from the installed system (in the startup image: $n; service: $(vm "systemctl is-enabled carrel-splash.service" 2>&1))"; fi
  # The picture at the size carrel-splash will use here: the connected screen's preferred mode
  # (listed first). (This machine's power-on screens are 1440x900, its screen 1280x800; on a
  # Mac both are the built-in screen's own size.)
  vm "sudo systemctl stop greetd; sleep 3
      sz=\$(for s in /sys/class/drm/card*-*/status; do [ \"\$(cat \"\$s\")\" = connected ] && head -n 1 \"\${s%/status}/modes\" && break; done)
      echo \"screen \$sz\" | sudo tee /run/splash-test.size
      sudo /usr/lib/carrel/bin/carrel-boot-screen --size \"\$sz\" --out /run/splash-test
      sudo sh -c 'gzip -dc /run/splash-test/logo-screen.rgb.gz > /run/splash-test.rgb'
      sudo sh -c 'nohup /usr/lib/carrel/bin/carrel-splash --force /run/splash-test.rgb > /run/splash-test.log 2>&1 &'; sleep 3" >/dev/null 2>&1
  shot splash-drawn
  out=$(vm "sudo cat /run/splash-test.size /run/splash-test.log" 2>/dev/null)
  local corner mid
  corner=$(convert "$OUT/splash-drawn.png" -crop 1x1+8+8 -depth 8 txt:- 2>/dev/null | grep -o '#[0-9A-F]\{6\}' | head -1)
  mid=$(convert "$OUT/splash-drawn.png" -gravity center -crop 400x200+0+0 -colorspace gray -format '%[fx:minima]' info: 2>/dev/null)
  if [[ $out == *"startup picture on screen"* && $corner == "#F6F4EF" ]] && awk "BEGIN{exit !(${mid:-1} < 0.5)}"; then
    pass "carrel-splash draws the startup picture on the screen (paper $corner, the logo in the middle)"
    # And it's gone, its picture left on the screen for sway to replace.
    if ! vm "pgrep -x carrel-splash" >/dev/null 2>&1; then pass "carrel-splash leaves nothing running (the picture stays on the screen)"
    else flunk "carrel-splash is still running after drawing"; fi
  else flunk "carrel-splash didn't draw the startup picture (corner $corner, darkest in the middle ${mid:-?}; splash-drawn.png): $out"; fi
  vm "sudo pkill -x carrel-splash; sudo rm -rf /run/splash-test.rgb /run/splash-test /run/splash-test.size; sudo systemctl start greetd" >/dev/null 2>&1
  sleep 20
}

# carrel-splash.service in a real start (carrel.splash=force for that start; see before the
# reboot): it ran after the hand-over, waited for the driver's card and screen, and put the
# picture up (or found the screen held by this machine's boot screen, which a Mac doesn't run).
check_splash_start() {
  local j
  j=$(vm "sudo journalctl -b -o short-monotonic --no-pager -t carrel-splash; echo result=\$(systemctl show -p Result --value carrel-splash.service)
          sudo grub-editenv /boot/grub/grubenv unset carrel_splash" 2>/dev/null)
  echo "$j" > "$OUT/splash-start.txt"
  if grep -q 'startup picture on screen' <<<"$j" && grep -qx 'result=success' <<<"$j"; then
    pass "carrel-splash.service puts the startup picture up in a real start ($(grep -o "the driver's card after [0-9]* ms, its screen after [0-9]*" <<<"$j" | head -n 1) ms)"
  elif grep -q "couldn't show the startup picture" <<<"$j" && grep -qx 'result=success' <<<"$j"; then
    pass "carrel-splash.service finds the screen in a real start (this machine's boot screen holds it; a Mac's runs none)"
  else flunk "carrel-splash.service in a real start: $(grep 'carrel-splash' <<<"$j" | tail -n 1 | cut -c1-160) ($(grep '^result=' <<<"$j"); splash-start.txt)"; fi
}

# carrel-splash-done with no boot screen running (as on Intel Macs, plymouth.enable=0): it
# ends well, so its unit doesn't fail at every start there.
check_splash_done_alone() {
  if vm "! /usr/bin/plymouth --ping 2>/dev/null && sudo timeout 30 /usr/lib/carrel/bin/carrel-splash-done" >/dev/null 2>&1; then
    pass "carrel-splash-done ends well with no boot screen running (Macs: plymouth.enable=0)"
  else flunk "carrel-splash-done fails with no boot screen running"; fi
}

check_running() {
  log "Checking the running machine"
  # Haint Blue's own sway (the startup picture from its first frame), kept by the apt pin.
  local sv; sv=$(vm "dpkg-query -W -f='\${Version}' sway" 2>/dev/null)
  local pol; pol=$(vm "apt-cache policy sway" 2>/dev/null)
  echo "$pol" > "$OUT/sway-policy.txt"
  if [[ $sv == *+carrel* ]] && grep -q "Candidate: $sv" <<<"$pol" && ! vm "sudo apt-get -s -o Debug::NoLocking=1 upgrade" | grep -q '^Inst sway '; then
    pass "Haint Blue's sway installed, and apt keeps it ($sv)"
  else flunk "Haint Blue's sway not kept ($sv; see sway-policy.txt)"; fi
  # And its wlroots (no needless panel off-and-on as sway takes over), kept the same way.
  local wv wpol; wv=$(vm "dpkg-query -W -f='\${Version}' libwlroots-0.18" 2>/dev/null)
  wpol=$(vm "apt-cache policy libwlroots-0.18" 2>/dev/null); echo "$wpol" >> "$OUT/sway-policy.txt"
  if [[ $wv == *+carrel* ]] && grep -q "Candidate: $wv" <<<"$wpol" && ! vm "sudo apt-get -s -o Debug::NoLocking=1 upgrade" | grep -q '^Inst libwlroots-0.18 '; then
    pass "Haint Blue's wlroots installed, and apt keeps it ($wv)"
  else flunk "Haint Blue's wlroots not kept ($wv; see sway-policy.txt)"; fi
  if vm "sudo cat /proc/\$(pgrep -u writer -x sway | head -n 1)/environ" | tr '\0' '\n' | grep -q '^SWAY_STARTUP_BACKGROUND=/boot/grub/carrel/menu.png'; then
    pass "Sway starts with the boot screen's picture"; else flunk "Sway started without the startup picture"; fi
  # The logo covers startup and was lifted (by carrel-start; this sway knows the command). The
  # screenshots below show the app and the top bar, so the cover is off.
  if writer_sway "-r startup_cover off" 2>/dev/null | grep -q '"success": *true'; then
    pass "Sway's startup cover is there to lift"; else flunk "Sway doesn't know 'startup_cover off'"; fi
  # The keyholder's one-screen startup report (to photograph): it runs, with the startup's steps.
  vm "sudo carrel boot-report" > "$OUT/boot-report.txt" 2>&1
  if grep -q '^Seconds from power-on' "$OUT/boot-report.txt" && grep -q 'Startup logo lifted' "$OUT/boot-report.txt"; then
    pass "carrel boot-report shows the startup's steps"; else flunk "carrel boot-report (see boot-report.txt)"; fi
  if vm "sudo carrel boot-report --record >/dev/null && test -e /var/lib/carrel/record-next-start"; then
    pass "carrel boot-report --record marks the next start to record"; else flunk "carrel boot-report --record"; fi
  vm "sudo rm -f /var/lib/carrel/record-next-start" || true
  # The warm tint waits for the logo to lift and arrives with it (not over the logo), and sway
  # knows the form that does both in one frame.
  if vm "sudo journalctl -b -o cat -t carrel-paper" | grep -q 'Warm tint arriving as the logo lifts'; then
    pass "Warm tint arrives as the startup logo lifts"; else flunk "Warm tint didn't wait for the logo to lift"; fi
  if writer_sway "-r startup_cover off gamma" 2>/dev/null | grep -q '"success": *true' \
     && ! writer_sway "-r startup_cover sideways" 2>/dev/null | grep -q '"success": *true'; then
    pass "Sway lifts the logo with the colour change ('startup_cover off gamma')"; else flunk "Sway doesn't know 'startup_cover off gamma'"; fi
  # The startup progress's pictures go on the logo (raised for a moment, then lifted again).
  if writer_sway "-r 'startup_cover on; startup_cover layer track 100 100 0 /usr/share/carrel/boot/progress/track.png; startup_cover layer fill 100 100 50 /usr/share/carrel/boot/progress/fill.png'" 2>/dev/null \
       | grep -o '"success": *true' | grep -c . | grep -qx 3; then
    pass "Startup progress pictures go on the logo ('startup_cover layer')"; else flunk "Sway won't put the startup progress on the logo"; fi
  writer_sway "startup_cover off" >/dev/null 2>&1
  if writer_sway "-r startup_cover layer track 100 100 0 /usr/share/carrel/boot/progress/track.png" 2>/dev/null | grep -q '"success": *true'; then
    flunk "Startup progress pictures outlive the logo"; else pass "Startup progress pictures go with the logo"; fi
  sleep 2
  # A notice (the low-battery warning) floats on top and leaves the keyboard with the app.
  local uid sock; uid=$(vm id -u writer 2>/dev/null)
  sock=$(vm "sudo sh -c 'ls /run/user/$uid/sway-ipc.*.sock | head -n 1'" 2>/dev/null)
  local wd; wd=$(vm "sudo ls /run/user/$uid" 2>/dev/null | grep -E '^wayland-[0-9]+$' | head -n 1)
  vm "sudo -u writer env XDG_RUNTIME_DIR=/run/user/$uid WAYLAND_DISPLAY=${wd:-wayland-1} SWAYSOCK=$sock setsid python3 -I /usr/lib/carrel/bin/carrel-notice 'A test notice' >/dev/null 2>&1 < /dev/null &"
  sleep 4; shot notice
  writer_sway "-t get_tree" > "$OUT/notice-tree.json" 2>/dev/null
  if python3 - "$OUT/notice-tree.json" <<'PY'
import json, sys
def walk(n, out):
    if n.get("app_id") == "io.carrel.notice":
        out.append(n)
    for c in n.get("nodes", []) + n.get("floating_nodes", []):
        walk(c, out)
    return out
tree = json.load(open(sys.argv[1]))
found = walk(tree, [])
sys.exit(0 if found and found[0].get("type") == "floating_con" and not found[0].get("focused") else 1)
PY
  then pass "A notice floats on top without taking the keyboard"; else flunk "Notice not floating, or took focus (notice.png, notice-tree.json)"; fi
  vm "sudo pkill -f carrel-notice" || true
  # The boot screen has no text plugin (it would show the kernel's log as it starts), in the
  # system or the startup image.
  if ! vm "dpkg-query -W -f='\${Status}' plymouth-label plymouth-label-ft 2>/dev/null" | grep -q 'ok installed' \
     && ! vm "sudo lsinitramfs /boot/initrd.img-\$(uname -r)" | grep -q 'plymouth/label'; then
    pass "No text plugin for the boot screen (system or startup image)"; else flunk "A Plymouth text plugin is still there"; fi
  # The boot screen starts in the startup image (FRAMEBUFFER=y), with Haint Blue's theme, so
  # it draws as soon as the graphics driver takes over.
  local initrd; initrd=$(vm "sudo lsinitramfs /boot/initrd.img-\$(uname -r)" 2>/dev/null)
  if grep -q 'sbin/plymouthd$' <<<"$initrd" && grep -q 'themes/carrel/carrel.script$' <<<"$initrd" && grep -q 'renderers/drm.so$' <<<"$initrd"; then
    pass "The boot screen is in the startup image (Plymouth, its drawing plugin, Haint Blue's theme)"
  else flunk "The boot screen isn't in the startup image"; fi
  if vm "sudo journalctl -b -o cat -u plymouth-start" | grep -q 'Started plymouth-start'; then
    log "  (plymouth-start ran in the running system as well)"; fi
  # Brightness through the Intel driver (no gmux here), not ACPI's (which dipped at every start).
  if vm "grep -qw acpi_backlight=native /proc/cmdline"; then pass "Screen brightness through the graphics driver (acpi_backlight=native)"
  else flunk "acpi_backlight=native missing from the start settings"; fi
  if vm "sudo grep -A8 \"maintenance (keyholder only)\" /boot/grub/grub.cfg | grep -qw acpi_backlight=native"; then pass "Maintenance has the same brightness control"
  else flunk "Maintenance start lacks acpi_backlight=native"; fi
  if vm "grep -qw drm_kms_helper.fbdev_emulation=0 /proc/cmdline && [ ! -e /dev/fb0 ]"; then pass "No text-console screen layer on a normal start (the driver's first picture is the boot screen's)"
  else flunk "fbdev emulation still on in a normal start"; fi
  if vm "sudo grep -A8 \"maintenance (keyholder only)\" /boot/grub/grub.cfg | grep -q fbdev_emulation"; then flunk "Maintenance start lost its text console layer"
  else pass "Maintenance keeps its text console layer"; fi
  if vm "systemctl cat systemd-backlight@backlight:intel_backlight.service 2>/dev/null | grep -q carrel-backlight"; then pass "Screen brightness comes back in a fade (carrel-backlight)"
  else flunk "systemd-backlight not set to fade the brightness in"; fi
  # The top bar is dark (#1c1b19); look at the screen's top-left corner.
  local px; px=$(convert "$OUT/pkg-desktop.png" -crop 1x1+4+4 -depth 8 txt:- 2>/dev/null | grep -o '#[0-9A-F]\{6\}' | head -n 1)
  if [[ $px == "#1C1B19" ]]; then pass "Top bar visible on screen"; else flunk "Top bar not visible on screen (top-left pixel $px)"; fi
  # The quill at the top left of the bar: some light pixels there.
  local bright; bright=$(convert "$OUT/pkg-desktop.png" -crop 24x18+2+1 -colorspace Gray -format '%[fx:maxima]' info: 2>/dev/null)
  if awk -v b="${bright:-0}" 'BEGIN { exit !(b > 0.6) }'; then pass "Quill at the top left of the bar"; else flunk "No quill at the top left of the bar (brightest $bright)"; fi
  if vm "curl -fsS -H 'X-Writerdeck: 1' -H 'Content-Type: application/json' -d '{\"scroll\": \"slow\"}' http://127.0.0.1:8099/api/touchpad" | grep -q '"scroll": "slow"' \
     && vm "grep -q '\"slow\"' /var/lib/carrel/touchpad.json"; then pass "Trackpad settings saved from the panel"; else flunk "Trackpad settings not saved"; fi
  local uid; uid=$(vm id -u writer 2>/dev/null)
  for s in greetd carrel-panel NetworkManager; do
    if vm "systemctl is-active --quiet $s"; then pass "$s running"; else flunk "$s not running"; fi
  done
  local failed; failed=$(vm "systemctl --failed --no-legend --plain" 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
  if [[ -z ${failed// } ]]; then pass "No failed services"; else flunk "Failed services: $failed"; fi
  if vm "systemctl is-system-running" 2>/dev/null | grep -qE 'running|degraded'; then pass "Startup finished"; else flunk "Startup didn't finish: $(vm systemctl is-system-running 2>&1)"; fi
  if vm "pgrep -u writer -x sway >/dev/null"; then pass "Haint Blue screen (sway) running as writer"; else flunk "sway not running as writer"; fi
  if vm "pgrep -u writer -f 'chromium.*--app=https://docs.google.com' >/dev/null"; then pass "Docs (Chromium app window) running"; else flunk "Docs not running"; fi
  local tree
  local sock; sock=$(vm "sudo sh -c 'ls /run/user/$uid/sway-ipc.*.sock | head -n 1'" 2>/dev/null)
  tree=$(vm "sudo -u writer env SWAYSOCK=$sock swaymsg -t get_tree" 2>/dev/null)
  printf '%s\n' "$tree" > "$OUT/sway-tree.json"
  vm "sudo -u writer env SWAYSOCK=$sock swaymsg -t get_bar_config bar-0" > "$OUT/sway-bar.json" 2>&1 || true
  vm "ps -u writer -o pid,args" > "$OUT/writer-processes.txt" 2>&1 || true
  if grep -q '"app_id": "chrome-docs.google.com' <<<"$tree"; then pass "Docs window on screen"; else flunk "No Docs window in the screen tree"; fi
  if grep -q '"mode": "dock"' "$OUT/sway-bar.json" && vm "pgrep -u writer -x swaybar >/dev/null"; then pass "Top bar showing"; else flunk "Top bar not showing (see sway-bar.json)"; fi
  # The bar's contents: the app icons (Docs bright), Wi-Fi, the time; nothing else in words.
  vm "sudo -u writer env SWAYSOCK=$sock python3 -I /usr/lib/carrel/bin/carrel-status --once" > "$OUT/bar-line.json" 2>&1 || true
  if python3 - "$OUT/bar-line.json" <<'PY'
import json, sys
b = {x["name"]: x for x in json.load(open(sys.argv[1]))}
assert b["app:docs"]["color"] == "#ffffff" and b["app:word"]["color"] == "#a8a397", "app icons"
assert "wifi" in b and "clock" in b and "quill" in b, "wifi/clock/quill"
assert not {"shortcuts", "paper"} & set(b), "old blocks still there"
PY
  then pass "Top bar: app icons (Docs bright), Wi-Fi and the time"; else flunk "Top bar contents wrong (see bar-line.json)"; fi
  if vm "sudo test -d /home/writer/.config/chromium/Default/Extensions/ehcgponipmpiacffpejjhfacobbbnkoi"; then pass "Paper-mode add-on installed in the browser"; else flunk "Paper-mode add-on not installed in the browser"; fi
  # sway shows its red "errors in your config file" bar with swaynag; there's no battery here to cause the other one.
  if vm "pgrep -u writer -x swaynag >/dev/null"; then flunk "sway is showing an error bar (config errors?)"; else pass "No sway error bar"; fi
  if vm "curl -fsS -H 'X-Writerdeck: 1' http://127.0.0.1:8099/api/status" > "$OUT/panel-status.json" 2>/dev/null; then pass "Panel answers on 127.0.0.1:8099"; else flunk "Panel not answering"; fi
  if vm "curl -fsS http://127.0.0.1:8099/paper-update.xml | grep -q ehcgponipmpiacffpejjhfacobbbnkoi"; then pass "Paper-mode add-on served"; else flunk "Paper-mode add-on not served"; fi
  vm "curl -fsS -H 'X-Writerdeck: 1' http://127.0.0.1:8099/api/look" > "$OUT/look.json" 2>&1 || true
  if grep -q '"look": "paper"' "$OUT/look.json" && grep -q '"focus": true' "$OUT/look.json"; then pass "Paper look and focus mode on from the start"; else flunk "Look not paper with focus mode (see look.json)"; fi
  if vm "test -f /etc/chromium/policies/managed/carrel.json && python3 -c 'import json; json.load(open(\"/etc/chromium/policies/managed/carrel.json\"))'"; then pass "Browser lock in place"; else flunk "Browser lock missing or broken"; fi
  if vm "getent ahostsv4 lh3.googleusercontent.com" 2>/dev/null | grep -q '^0\.0\.0\.0'; then pass "Internet pictures blocked"; else flunk "Picture block not active"; fi
  if vm "grep -q 'Theme=carrel' /etc/plymouth/plymouthd.conf && grep -qw splash /proc/cmdline"; then pass "Boot screen set up"; else flunk "Boot screen not set up"; fi
  if vm "sudo grep -q \"Haint Blue maintenance (keyholder only)\" /boot/grub/grub.cfg"; then pass "Maintenance entry in boot menu"; else flunk "Maintenance entry missing"; fi
  if vm "sudo grep -q \"menuentry 'Start Haint Blue'\" /boot/grub/grub.cfg && ! sudo grep -q \"menuentry 'Debian GNU/Linux\" /boot/grub/grub.cfg"; then pass "Boot menu: 'Start Haint Blue' (no Debian entries)"; else flunk "Boot menu entries wrong"; fi
  if vm "sudo grep -q 'carrel/splash.png' /boot/grub/grub.cfg && test -s /boot/grub/carrel/splash.png && grep -q x /var/lib/carrel/screen-size"; then pass "Power-on screens set up ($(vm cat /var/lib/carrel/screen-size 2>/dev/null))"; else flunk "Power-on screen not set up"; fi
  # As Linux starts, the boot menu shows plain paper (the driver's takeover can move the last
  # picture sideways for a moment; plain paper can't be seen to move).
  if vm "sudo grep -q 'carrel/black.png' /boot/grub/grub.cfg && test -s /boot/grub/carrel/black.png && sudo grep -q 'carrel_wait=1' /boot/grub/grub.cfg"; then pass "Silent start: black power-on screen and hand-off to Linux, one second for Esc"; else flunk "The silent start isn't set up in the boot menu"; fi
  if vm "grep -qw 'vt.default_red=31,214,120,200,127,190,127,236,155,230,150,225,160,210,160,250' /proc/cmdline"; then pass "Dark text console (light on the panel's grey)"; else flunk "Console palette not on the kernel command line"; fi
  if vm "apt-mark showhold | grep -qx linux-image-amd64"; then pass "Kernel updates held"; else flunk "Kernel updates not held"; fi
  if vm "id -nG writer | tr ' ' '\n' | grep -qx sudo"; then flunk "writer is an admin"; else pass "writer has no admin rights"; fi
  if vm "sudo carrel version" | grep -qx "$(cat VERSION)"; then pass "carrel version reports $(cat VERSION)"; else flunk "carrel version wrong: $(vm sudo carrel version 2>&1)"; fi
  vm "sudo carrel doctor" > "$OUT/doctor.txt" 2>&1 || true
}

check_migration() {
  log "Checking the handover from 1.4"
  local leftovers
  leftovers=$(vm "ls -d /etc/writerdeck /usr/local/lib/writerdeck /usr/local/bin/writerdeck-* /usr/local/sbin/carrel /etc/systemd/system/writerdeck-panel.service /etc/chromium/policies/managed/writerdeck.json /etc/systemd/system/plymouth-quit.service.d/carrel.conf 2>/dev/null" | tr '\n' ' ')
  if [[ -z ${leftovers// } ]]; then pass "Old 1.4 files removed"; else flunk "Old files left behind: $leftovers"; fi
  if vm "sudo sh -c 'command -v carrel'" | grep -qx /usr/sbin/carrel; then pass "carrel command is the package's"; else flunk "carrel command resolves to $(vm "sudo sh -c 'command -v carrel'")"; fi
  if vm "sudo grep -q password_pbkdf2 /boot/grub/grub.cfg && sudo grep -q -- '--unrestricted' /boot/grub/grub.cfg"; then pass "Keyholder boot password kept; normal boot still password-free"; else flunk "Boot password lost or normal boot locked"; fi
  if vm "test -f /var/lib/carrel/admin-user && grep -qx keeper /var/lib/carrel/admin-user"; then pass "Admin account record kept"; else flunk "Admin account record missing"; fi
  if vm "sudo test -f /home/writer/.config/chromium/carrel-test-marker"; then pass "Browser profile (Google sign-in) kept"; else flunk "Browser profile changed"; fi
  if vm "sudo test -f /etc/NetworkManager/system-connections/carrel-test-wifi.nmconnection"; then pass "Saved Wi-Fi networks kept"; else flunk "Saved Wi-Fi network lost"; fi
}

# --- run -------------------------------------------------------------------------------
report "## VM test: $SCENARIO ($(date -u +%F\ %H:%MZ), package $(basename "$DEB"))"
report ""
prepare_image || exit 1
boot
wait_ssh 300 || { flunk "The machine never came up"; cp "$WORK/serial.log" "$OUT/"; exit 1; }
vm "timeout 600 cloud-init status --wait" >/dev/null 2>&1 || true
pass "Debian 13 machine up"

if [[ $SCENARIO == migrate ]]; then
  install_14 || { cp "$WORK/serial.log" "$OUT/"; exit 1; }
  # Like Macs set up by older versions: Plymouth's extra themes, and the text plugin they bring
  # (with it, the boot screen showed the kernel's log as it started). The update removes them.
  vm "sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q plymouth-themes >/dev/null 2>&1" || true
  if vm "dpkg-query -W -f='\${Status}' plymouth-label 2>/dev/null" | grep -q 'ok installed'; then log "Old-install stand-in: plymouth-themes and plymouth-label installed"
  else log "WARN couldn't install plymouth-themes for the old-install stand-in"; fi
  reboot_and_film "v14"
  if vm "pgrep -u writer -x sway >/dev/null"; then pass "1.4 running before the update"; else flunk "1.4 not running before the update"; fi
  # Things the handover must keep: a signed-in browser profile and a saved Wi-Fi network.
  vm "sudo -u writer mkdir -p /home/writer/.config/chromium && sudo -u writer touch /home/writer/.config/chromium/carrel-test-marker"
  vm "sudo nmcli connection add type wifi con-name carrel-test-wifi ifname '*' ssid carrel-test-wifi >/dev/null"
  lock_it "sudo carrel lock"
fi

install_package || { cp "$WORK/serial.log" "$OUT/"; exit 1; }
if [[ $SCENARIO == fresh ]]; then
  if vm "apt-mark showmanual" | grep -qx broadcom-sta-dkms && vm "ls /lib/modules/\$(uname -r)/updates/dkms/" | grep -q 'wl\.ko'; then
    pass "Broadcom Wi-Fi driver installed (kept) and built, on a Mac with a Broadcom chip"
  else flunk "Broadcom Wi-Fi driver not installed or not built"; fi
  if vm "bash /var/tmp/carrel-update.sh wifi-driver" | grep -qx none; then pass "Without a Broadcom chip, no Broadcom driver (this test machine)"; else flunk "Driver choice wrong"; fi
else
  if vm "dpkg-query -W -f='\${Status}' broadcom-sta-dkms 2>/dev/null" | grep -q 'ok installed'; then
    flunk "Broadcom's driver still on a machine without a Broadcom chip"
  else pass "Broadcom's driver (installed everywhere by 1.4) removed: no Broadcom chip here"; fi
fi
laptop_network
# This start with the startup picture forced on (carrel.splash=force: on a Mac it follows the
# backlight curtain, Intel only), made at this machine's screen size: carrel-splash.service in a
# real start, after the hand-over to the installed system, once the driver has the screen.
vm "sz=\$(for s in /sys/class/drm/card*-*/status; do [ \"\$(cat \"\$s\")\" = connected ] && head -n 1 \"\${s%/status}/modes\" && break; done)
    sudo /usr/lib/carrel/bin/carrel-boot-screen --size \"\$sz\" --out /tmp/splash-sized >/dev/null
    sudo cp /tmp/splash-sized/logo-screen.rgb /boot/grub/carrel/logo-screen.rgb
    [ -e /boot/grub/grubenv ] || sudo grub-editenv /boot/grub/grubenv create
    sudo grub-editenv /boot/grub/grubenv set carrel_splash=force" >/dev/null 2>&1 || true
reboot_and_film "pkg"
first_start
check_splash_start
check_running
check_going_down
check_sound
check_curtain
check_splash_done_alone
check_passkeys
check_switching
check_writer
check_panel_place
[[ $SCENARIO == migrate ]] && check_migration
if [[ $SCENARIO == fresh ]]; then
  # Time zone and health check from the panel, then the lock the way the panel does it.
  api='curl -fsS -m 120 -H "X-Writerdeck: 1" -H "Content-Type: application/json"'
  if vm "$api -d '{\"timezone\": \"America/Chicago\"}' http://127.0.0.1:8099/api/timezone" | grep -q '"ok": true' \
     && vm "timedatectl show -p Timezone --value" | grep -qx America/Chicago; then pass "Time zone set from the panel"; else flunk "Time zone not set from the panel"; fi
  vm "$api http://127.0.0.1:8099/api/doctor" > "$OUT/panel-doctor.json" 2>&1
  if grep -q 'health check' "$OUT/panel-doctor.json"; then pass "Health check runs from the panel"; else flunk "Health check from the panel failed"; fi
  panel_lock
  if vm "sudo grep -q -- '--unrestricted' /boot/grub/grub.cfg"; then pass "Normal boot stays password-free after locking"; else flunk "Normal boot needs a password after locking"; fi
  check_maintenance_terminal
fi
check_ui_update
if [[ $SCENARIO == fresh ]]; then
  # A recorded start for carrel boot-report (the session restarted, as at a normal start).
  vm "sudo carrel boot-report --record >/dev/null" || true
  if vm "sudo grep -q 'plymouth.debug drm.debug=0x04' /boot/grub/grub.cfg"; then pass "--record puts the recording settings in the next start"
  else flunk "--record didn't add its settings to the boot menu"; fi
  vm "sudo systemctl restart greetd" || true
  sleep 45
  vm "sudo carrel boot-report --recorded" > "$OUT/boot-report-recorded.txt" 2>&1
  if ! vm "sudo grep -q 'plymouth.debug' /boot/grub/grub.cfg" && ! vm "test -e /var/lib/carrel/record-boot-args"; then
    pass "After a recorded start the boot menu is back to normal"; else flunk "The recording settings stayed in the boot menu"; fi
  if grep -q '^Sway and the screen (recorded start):' "$OUT/boot-report-recorded.txt" \
     && grep -qE 'Current CRTC|Requesting modeset|\(preferred\)' "$OUT/boot-report-recorded.txt"; then
    pass "A recorded start shows what sway does with the screen"; else flunk "Recorded start not in carrel boot-report (boot-report-recorded.txt)"; fi
  dbg=$(vm "sudo cat /sys/module/drm/parameters/debug" 2>&1 | tr -d '[:space:]')
  if [[ $dbg == 0 || $dbg == 0x0 ]]; then pass "The graphics driver's notes stop by themselves"
  else
    flunk "drm.debug still on after a recorded start ($dbg; see recorded-start.txt)"
    vm "sudo systemctl status --no-pager carrel-splash-done; sudo journalctl -b --no-pager -u carrel-splash-done -u greetd | tail -n 30; ls -l /run/carrel" > "$OUT/recorded-start.txt" 2>&1
    sed 's/^/    /' "$OUT/recorded-start.txt" | tail -n 25
  fi
  check_splash
fi

vm "sudo journalctl -b --no-pager -p warning" > "$OUT/journal-warnings.txt" 2>&1 || true
vm "sudo journalctl -b --no-pager -u greetd -u carrel-panel" > "$OUT/journal-carrel.txt" 2>&1 || true
cp "$WORK/serial.log" "$OUT/" 2>/dev/null || true
kill "$(cat "$WORK/qemu.pid")" 2>/dev/null || true

report ""
if [[ $fail == 0 ]]; then report "**RESULT: PASSED**"; else report "**RESULT: FAILED**"; fi
log "Done ($([[ $fail == 0 ]] && echo passed || echo failed))"
exit $fail
