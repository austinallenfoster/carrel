#!/bin/bash
# Checks that don't need a Haint Blue machine: script syntax and lint, Python
# compile, the screen config as sway itself reads it, the service files as
# systemd reads them, the settings writer, and the package build.
# Needs: shellcheck, python3, sway, systemd (systemd-analyze), dpkg-deb.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
P=package
fail=0
step() { printf '\n== %s\n' "$*"; }
check() { if "$@"; then echo "  ok: $*"; else echo "  FAILED: $*"; fail=1; fi; }

step "Shell scripts (bash -n, shellcheck)"
shell_files=(carrel-setup.sh tools/build-deb.sh tests/*.sh "$P"/usr/sbin/carrel "$P"/usr/lib/carrel/carrel-apply
  "$P"/usr/lib/carrel/migrate-from-script "$P"/usr/lib/carrel/installer-cleanup tools/build-iso.sh tools/build-sources.sh tools/build-macapp.sh macapp/carrel-mac-helper "$P"/DEBIAN/postinst "$P"/DEBIAN/prerm "$P"/DEBIAN/postrm
  "$P"/usr/lib/carrel/apps.sh "$P"/usr/lib/carrel/bin/carrel-{session,start,switch,app,panel,watch,paper,backlight} "$P"/usr/share/initramfs-tools/scripts/init-top/carrel-curtain "$P"/usr/lib/systemd/system-sleep/carrel-wifi
  "$P"/etc/grub.d/{06_carrel_screen,09_carrel,42_carrel_maintenance})
for f in "${shell_files[@]}"; do
  case $(head -n 1 "$f") in *bash*) check bash -n "$f" ;; *) check sh -n "$f" ;; esac
done
check shellcheck -S warning -x "${shell_files[@]}"

step "Installer scripts (run by the Debian installer: plain sh)"
for f in iso/carrel/*.sh iso/carrel-ui/*.sh; do check sh -n "$f"; done
check shellcheck -s sh -S warning -e SC1091 iso/carrel/*.sh iso/carrel-ui/*.sh
check grep -q 'preseed/late_command string sh /cdrom/carrel/late.sh' iso/preseed.cfg
check tests/ui-watch.sh
check python3 -I tests/writer-tabs-test.py   # Writer's tabs and the start screen after the last ✕
check python3 -I tests/startup-disk-test.py  # the Mac startup disk: the partition id, from the table
check python3 -I tests/curtain-test.py       # the backlight curtain: which register, what it leaves alone
# No unit waits at startup in a oneshot (a target waits for the oneshots it wants).
check sh -c "! grep -lE '^ExecStart=(/usr)?/bin/sleep' package/usr/lib/systemd/system/*.service"
check python3 -I tests/backlight-test.py     # the curtain lifted: noted at startup, faded up in the session, the safety net
check python3 -I tests/sound-test.py         # the volume keys, the bar's speaker, the start and shut-down sounds
# Broadcom's Wi-Fi driver only for a Broadcom Wi-Fi chip (not Broadcom's Ethernet or card reader).
wifi_case() {   # expected, then vendor:class pairs of a pretend machine
  local want=$1 root d i=0; shift
  root=$(mktemp -d)
  for d in "$@"; do mkdir -p "$root/bus/pci/devices/$i"; echo "${d%%:*}" > "$root/bus/pci/devices/$i/vendor"; echo "${d##*:}" > "$root/bus/pci/devices/$i/class"; i=$((i + 1)); done
  [[ $(CARREL_SYSFS=$root bash carrel-setup.sh wifi-driver) == "$want" ]]; local rc=$?; rm -rf "$root"; return $rc
}
check wifi_case broadcom 0x8086:0x060000 0x14e4:0x028000        # MacBook Air: Broadcom Wi-Fi
check wifi_case none 0x14e4:0x020000 0x14e4:0x088000 0x8086:0x030000   # Broadcom Ethernet and card reader only
check wifi_case none 0x1af4:0x010000                             # a virtual machine
check tests/look-test.sh   # the look add-on on a Docs-shaped page (skips without a browser)
# The signed add-on the package ships must be the add-on in assets/paper-ext (re-sign it with
# tools/pack-paper.sh after any change there, and raise its version).
crx_stale() {
  local f
  for f in look.js bg.js manifest.json; do
    if [[ $f == manifest.json ]]; then
      [[ $(unzip -p package/usr/lib/carrel/paper.crx manifest.json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["version"])') == \
         $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' assets/paper-ext/manifest.json) ]] || { echo "paper.crx: manifest version differs"; return 1; }
    else
      diff -q <(unzip -p package/usr/lib/carrel/paper.crx "$f") <(sed 's/@@PORT@@/8099/g' "assets/paper-ext/$f") >/dev/null \
        || { echo "paper.crx: $f differs from assets/paper-ext (run tools/pack-paper.sh)"; return 1; }
    fi
  done
}
check crx_stale
if [[ -f /usr/include/png.h ]]; then   # the install screen draws (built as tools/build-iso.sh does)
  check gcc -O2 -Wall -Werror -o "${TMPDIR:-/tmp}/carrel-screen" iso/carrel-ui/src/carrel-screen.c -lpng16 -lz -lm
  for c in q c "s:apps p:60"; do
    # shellcheck disable=SC2086
    check "${TMPDIR:-/tmp}/carrel-screen" render iso/carrel-ui/theme "${TMPDIR:-/tmp}/screen.ppm" 1440 900 $c
  done
fi
for f in logo track fill ghost msg-question msg-cancelled msg-footer msg-start msg-erase msg-system msg-boot msg-apps msg-wifi msg-finish msg-done; do
  check test -s "iso/carrel-ui/theme/$f.png"
done

step "Python"
for f in "$P"/usr/lib/carrel/panel-server.py "$P"/usr/lib/carrel/bin/carrel-{status,portal,panel-window,touchpad,boot-screen}; do
  check python3 -c "import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])" "$f"
done
step "Top bar (one line, in a scratch setting: Docs, Word, Wi-Fi, a battery, the time)"
mkdir -p "${TMPDIR:-/tmp}/carrel-bat/BAT0"; echo 63 > "${TMPDIR:-/tmp}/carrel-bat/BAT0/capacity"; echo Discharging > "${TMPDIR:-/tmp}/carrel-bat/BAT0/status"
check sh -c "CARREL_CONF='$P/etc/carrel/carrel.conf' CARREL_APPS_DIR='$P/usr/lib/carrel/apps' CARREL_POWER='${TMPDIR:-/tmp}/carrel-bat' \
  timeout 30 python3 '$P/usr/lib/carrel/bin/carrel-status' --once | python3 -c '
import json, sys
b = {x[\"name\"]: x for x in json.load(sys.stdin)}
assert {\"quill\", \"app:docs\", \"app:word\", \"wifi\", \"battery\", \"clock\"} <= set(b), sorted(b)
assert chr(0xE010 + round(63 * 13 / 100)) in b[\"battery\"][\"full_text\"]
'"
check fc-scan --format '%{charset}\n' "$P/usr/share/fonts/truetype/carrel/carrel-icons.ttf"
check sh -n "$P/etc/default/grub.d/carrel.cfg"   # grub-mkconfig sources it as shell
# grub-mkconfig sources it with "set -e": it has to read through on every kind of machine (an
# Intel Mac without gmux, one with gmux, another graphics chip, not a Mac at all), with the
# boot screen switched off only on the first and the native backlight on all but gmux ones.
cfg_machines() {
  local dir apple intel gmux out want_ply want_bl
  dir=$(mktemp -d)
  for apple in 0 1; do for intel in 0 1; do for gmux in 0 1; do
    rm -rf "$dir/sys" && mkdir -p "$dir/sys/class/dmi/id" "$dir/sys/bus/pci/devices/0000:00:02.0" "$dir/sys/bus/acpi/devices"
    [ $apple = 1 ] && echo "Apple Inc." > "$dir/sys/class/dmi/id/sys_vendor" || echo "QEMU" > "$dir/sys/class/dmi/id/sys_vendor"
    [ $intel = 1 ] && echo 0x8086 > "$dir/sys/bus/pci/devices/0000:00:02.0/vendor" || echo 0x1234 > "$dir/sys/bus/pci/devices/0000:00:02.0/vendor"
    [ $gmux = 1 ] && mkdir -p "$dir/sys/bus/acpi/devices/APP000B:00"
    sed "s#/sys/#$dir/sys/#g; s#/var/lib/carrel/#$dir/state/#g" "$P/etc/default/grub.d/carrel.cfg" > "$dir/carrel.cfg"
    out=$(sh -ec ". '$dir/carrel.cfg'; echo \"\$GRUB_CMDLINE_LINUX | \$GRUB_CMDLINE_LINUX_DEFAULT\"") \
      || { echo "    carrel.cfg stops under set -e (Apple $apple, Intel $intel, gmux $gmux)"; rm -rf "$dir"; return 1; }
    want_ply=$(( apple && intel && !gmux )); want_bl=$(( !gmux ))
    case $out in *plymouth.enable=0*) [ $want_ply = 1 ] ;; *) [ $want_ply = 0 ] ;; esac \
      || { echo "    plymouth.enable=0 wrong (Apple $apple, Intel $intel, gmux $gmux): $out"; rm -rf "$dir"; return 1; }
    case $out in *acpi_backlight=native*) [ $want_bl = 1 ] ;; *) [ $want_bl = 0 ] ;; esac \
      || { echo "    acpi_backlight=native wrong (Apple $apple, Intel $intel, gmux $gmux)"; rm -rf "$dir"; return 1; }
  done; done; done
  rm -rf "$dir"
}
check cfg_machines
if command -v grub-script-check >/dev/null; then   # GRUB's own script language (no && or ||)
  sed -n "/^cat <<'GRUB'/,/^GRUB\$/p" "$P/etc/grub.d/06_carrel_screen" | sed '1d;$d' > "${TMPDIR:-/tmp}/carrel-06.cfg"
  check grub-script-check "${TMPDIR:-/tmp}/carrel-06.cfg"
fi
step "Power-on screens (carrel-boot-screen, at the 11\" and 13\" Airs' sizes)"
for size in 1366x768 1440x900; do
  check env CARREL_BOOT_PARTS="$P/usr/share/carrel/boot" python3 "$P/usr/lib/carrel/bin/carrel-boot-screen" --size "$size" --out "${TMPDIR:-/tmp}/carrel-boot-$size"
  check test -s "${TMPDIR:-/tmp}/carrel-boot-$size/splash.png"
  check grep -q "boot_menu" "${TMPDIR:-/tmp}/carrel-boot-$size/theme.txt"
done

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

step "Settings writer (carrel-apply, into a scratch folder)"
mkdir -p "$TMP/root/etc/carrel"
cp "$P/etc/carrel/carrel.conf" "$TMP/root/etc/carrel/"
sed -e "s#/etc/#$TMP/root/etc/#g; s#/var/lib/carrel#$TMP/root/var/lib/carrel#g" "$P/usr/lib/carrel/carrel-apply" > "$TMP/apply"
export CARREL_LIB_DIR=$PWD/$P/usr/lib/carrel
check bash "$TMP/apply"
policy="$TMP/root/etc/chromium/policies/managed/carrel.json"
check python3 -c '
import json, sys
p = json.load(open(sys.argv[1]))
assert "docs.google.com" in p["URLAllowlist"], "Docs not allowed"
assert "word.cloud.microsoft" in p["URLAllowlist"], "Word not allowed"
assert "officeapps.live.com" in p["URLAllowlist"], "Word editor not allowed"
assert "officeapps.live.com/x/" in p["URLBlocklist"] and "officeapps.live.com/p/" in p["URLBlocklist"], "Excel/PowerPoint editors not blocked"
assert len(p["URLAllowlist"]) == len(set(p["URLAllowlist"])), "duplicates in the allowlist"
assert not any("outlook" in u or "teams" in u or "copilot" in u for u in p["URLAllowlist"]), "Outlook/Teams/Copilot allowed"
assert "http://127.0.0.1:8099" in p["URLAllowlist"], "panel not allowed"
assert "*" in p["URLBlocklist"] and "docs.google.com/spreadsheets" in p["URLBlocklist"], "blocklist incomplete"
assert p["DeveloperToolsAvailability"] == 2
' "$policy"
check grep -q 'address=/googleusercontent.com/0.0.0.0' "$TMP/root/etc/NetworkManager/dnsmasq.d/carrel-no-pictures.conf"
check grep -q 'address=/bing.com/0.0.0.0' "$TMP/root/etc/NetworkManager/dnsmasq.d/carrel-no-pictures.conf"
check grep -q 'altwin:ctrl_win' "$TMP/root/var/lib/carrel/sway-keyboard.conf"
check grep -q 'assign \[app_id="^chrome-docs\\.google\\.com"\] workspace docs' "$TMP/root/var/lib/carrel/sway-apps.conf"
check grep -q 'assign \[app_id="^chrome-word\\.cloud\\.microsoft"\] workspace word' "$TMP/root/var/lib/carrel/sway-apps.conf"
check grep -q 'bindsym --to-code Ctrl+Tab exec /usr/lib/carrel/bin/carrel-switch next' "$TMP/root/var/lib/carrel/sway-apps.conf"
check grep -q 'carrel-session' "$TMP/root/var/lib/carrel/greetd.toml"

step "Settings writer with a 1.5 settings file the keyholder edited (kept on update)"
mkdir -p "$TMP/old/etc/carrel"
git show b2e7ed0:package/etc/carrel/carrel.conf > "$TMP/old/etc/carrel/carrel.conf"   # Haint Blue 1.5's
echo 'ALLOWED_SITES="$ALLOWED_SITES example.org"' >> "$TMP/old/etc/carrel/carrel.conf"
sed -e "s#/etc/#$TMP/old/etc/#g; s#/var/lib/carrel#$TMP/old/var/lib/carrel#g" "$P/usr/lib/carrel/carrel-apply" > "$TMP/apply-old"
check bash "$TMP/apply-old"
check python3 -c '
import json, sys
p = json.load(open(sys.argv[1]))
for site in ("docs.google.com", "word.cloud.microsoft", "example.org"):
    assert site in p["URLAllowlist"], site + " missing"
' "$TMP/old/etc/chromium/policies/managed/carrel.json"

step "Screen config (sway --validate, with the generated keyboard and app settings)"
sed -e "s#/var/lib/carrel/sway-keyboard.conf#$TMP/root/var/lib/carrel/sway-keyboard.conf#" \
    -e "s#/var/lib/carrel/sway-apps.conf#$TMP/root/var/lib/carrel/sway-apps.conf#" \
    -e "s#/usr/share/plymouth/themes/carrel/logo.png#$PWD/$P/usr/share/plymouth/themes/carrel/logo.png#" \
    "$P/usr/lib/carrel/sway.conf" > "$TMP/sway.conf"
mkdir -p "$TMP/run" && chmod 700 "$TMP/run"
if XDG_RUNTIME_DIR="$TMP/run" WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
     sway --validate -c "$TMP/sway.conf" > "$TMP/sway.log" 2>&1; then
  echo "  ok: sway accepts the config"
else
  echo "  FAILED: sway rejected the config:"; grep -E 'Error|error' "$TMP/sway.log" | sed 's/^/    /'; fail=1
fi

step "Service files (systemd-analyze verify)"
for u in "$P"/usr/lib/systemd/system/*.service; do
  out=$(systemd-analyze verify "$u" 2>&1 | grep -v -E 'Unknown key|greetd.service|plymouth|bluetooth|mbpfan|not found|Cannot add dependency|is not executable' || true)
  if [[ -z $out ]]; then echo "  ok: $(basename "$u")"; else echo "  FAILED: $(basename "$u"): $out"; fail=1; fi
done
for d in "$P"/usr/lib/systemd/system/*.service.d/*.conf; do
  # A drop-in on its own: check it parses as unit-file syntax by appending it to a stub service.
  { printf '[Unit]\nDescription=stub\n[Service]\nExecStart=/bin/true\n'; cat "$d"; } > "$TMP/stub-$(basename "$(dirname "$d")" .d)"
  out=$(systemd-analyze verify "$TMP/stub-$(basename "$(dirname "$d")" .d)" 2>&1 | grep -E 'Invalid|Failed to parse|Unknown section|bad' || true)
  if [[ -z $out ]]; then echo "  ok: $d"; else echo "  FAILED: $d: $out"; fail=1; fi
done

step "Package build"
check tools/build-deb.sh
deb="dist/carrel_$(cat VERSION)_all.deb"
check test -f "$deb"
check sh -c "dpkg-deb -c '$deb' | grep './usr/sbin/carrel' >/dev/null"
check sh -c "dpkg-deb -f '$deb' Version | grep -qx '$(cat VERSION)'"
# Everything Haint Blue runs must be executable in the package (systemd refuses the rest).
check sh -c "dpkg-deb -c '$deb' | grep -E '\./usr/lib/carrel/(installer-cleanup|carrel-apply|bin/carrel-start)\$' | grep -c '^-rwxr-xr-x' | grep -qx 3"
# The startup image's hooks and scripts, and the curtain's program, executable (update-initramfs
# skips a hook that isn't: carrel-graphics never ran before 1.50).
check sh -c "dpkg-deb -c '$deb' | grep -E '\./usr/share/initramfs-tools/(hooks|scripts/[a-z-]+)/[^/]+\$|/bin/carrel-curtain\$' | grep -v '^-rwxr-xr-x' | grep -c . | grep -qx 0"

echo
if [[ $fail == 0 ]]; then echo "ALL STATIC CHECKS PASSED"; else echo "SOME STATIC CHECKS FAILED"; fi
exit $fail
