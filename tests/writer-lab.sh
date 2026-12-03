#!/bin/bash
# LibreOffice Writer with Haint Blue's settings, in a Debian 13 container (CI: writer-lab.yml):
# that Writer starts with haint-blue.xcd, the settings it locks really hold (read back through
# LibreOffice's own settings service), pictures of focus mode and the paper look, and, under
# sway with Haint Blue's own settings and carrel-writer: documents as tabs, and closing the last
# document giving a new empty one without the start screen.
#   tests/writer-lab.sh OUTDIR     (as root, in debian:trixie)
set -uo pipefail
OUT=${1:-writer-lab}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
SRC=$(cd "$(dirname "$0")/.." && pwd)
fails=0
ok()   { echo "ok    $*"; }
bad()  { echo "FAIL  $*"; fails=$((fails + 1)); }
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update && apt-get -qq install -y --no-install-recommends libreoffice-writer libreoffice-gtk3 \
  libreoffice-style-colibre libreoffice-style-sifr hunspell-en-us python3 python3-uno xvfb xauth \
  imagemagick fonts-dejavu-core fonts-liberation2 dbus-x11 procps sway grim python3-gi gir1.2-gtk-3.0 xdotool >/dev/null || { echo "apt failed"; exit 1; }
soffice --version | tee "$OUT/version.txt"
install -m 0644 "$SRC/package/usr/lib/libreoffice/share/registry/haint-blue.xcd" /usr/lib/libreoffice/share/registry/
mkdir -p /var/lib/carrel
id writer >/dev/null 2>&1 || useradd -m writer
H=/home/writer
PROFILE="file://$H/.config/carrel-writer"

settings() {   # look focus(on|off)
  echo "$1" > /var/lib/carrel/look; echo "$2" > /var/lib/carrel/focus
  su writer -c "HOME=$H python3 -I -c '
src = open(\"$SRC/package/usr/lib/carrel/bin/carrel-writer\").read()
m = {}; exec(compile(src, \"carrel-writer\", \"exec\"), m)
import os; os.makedirs(m[\"BACKUPS\"], exist_ok=True)
m[\"write_settings\"](\"$1\", \"$2\" == \"on\")'"
}

Xvfb :99 -screen 0 1440x900x24 >/dev/null 2>&1 &
sleep 2
picture() {   # name
  su writer -c "cd $H && DISPLAY=:99 SAL_USE_VCLPLUGIN=gtk3 GDK_BACKEND=x11 dbus-launch soffice -env:UserInstallation=$PROFILE --nologo --writer" >"$OUT/$1.log" 2>&1 &
  sleep 30
  DISPLAY=:99 import -window root "$OUT/$1.png" 2>/dev/null
  pkill -u writer -f soffice.bin; sleep 3; pkill -9 -u writer -f soffice.bin; sleep 1
  if pgrep -u writer soffice.bin >/dev/null; then bad "$1: Writer didn't close"; fi
  if grep -qi "error\|exception" "$OUT/$1.log"; then echo "      (log: $(head -c 300 "$OUT/$1.log"))"; fi
}
settings paper on;  picture focus-paper
settings color off; picture regular-color
cp "$H/.config/carrel-writer/user/registrymodifications.xcu" "$OUT/" 2>/dev/null

# The effective settings, read through LibreOffice itself (a separate headless copy).
su writer -c "HOME=$H soffice -env:UserInstallation=$PROFILE --headless --invisible --norestore \
  --accept='socket,host=127.0.0.1,port=2002;urp;' >/dev/null 2>&1 &"
sleep 12
python3 - "$OUT" <<'PY' | tee "$OUT/settings.txt"
import sys, uno
from com.sun.star.beans import PropertyValue
ctx = uno.getComponentContext()
res = ctx.ServiceManager.createInstanceWithContext("com.sun.star.bridge.UnoUrlResolver", ctx)
remote = res.resolve("uno:socket,host=127.0.0.1,port=2002;urp;StarOffice.ComponentContext")
prov = remote.ServiceManager.createInstanceWithContext("com.sun.star.configuration.ConfigurationProvider", remote)
def get(path, prop):
    pv = PropertyValue(); pv.Name = "nodepath"; pv.Value = path
    try:
        node = prov.createInstanceWithArguments("com.sun.star.configuration.ConfigurationAccess", (pv,))
        return node.getPropertyValue(prop)
    except Exception as e:
        return f"ERROR {e.__class__.__name__}"
checks = [
  ("/org.openoffice.Office.Common/Security/Scripting", "MacroSecurityLevel", 3),
  ("/org.openoffice.Office.Common/Save/Document", "CreateBackup", True),
  ("/org.openoffice.Office.Recovery/AutoSave", "Enabled", True),
  ("/org.openoffice.Office.Recovery/AutoSave", "TimeIntervall", 2),
  ("/org.openoffice.Office.Recovery/AutoSave", "UserAutoSaveEnabled", True),
  ("/org.openoffice.Office.ExtensionManager/ExtensionSecurity", "DisableExtensionInstallation", True),
  ("/org.openoffice.Setup/Office/Factories/org.openoffice.Setup:Factory['com.sun.star.text.TextDocument']", "ooSetupFactoryDefaultFilter", "MS Word 2007 XML"),
  ("/org.openoffice.Office.Common/Misc", "ShowTipOfTheDay", False),
  ("/org.openoffice.Office.Common/Misc", "SymbolStyle", "colibre"),
  ("/org.openoffice.Office.Writer/Layout/Window", "HorizontalRuler", True),
  ("/org.openoffice.Office.Paths/Paths/org.openoffice.Office.Paths:NamedPath['Work']", "WritePath", "file:///home/writer/Writing"),
  ("/org.openoffice.Office.Paths/Paths/org.openoffice.Office.Paths:NamedPath['Backup']", "WritePath", "file:///home/writer/Writing/Backups"),
]
bad = 0
for path, prop, want in checks:
    got = get(path, prop)
    good = got == want
    bad += not good
    print(("ok    " if good else "FAIL  ") + f"{path.split('/')[-1]}/{prop} = {got!r}" + ("" if good else f" (wanted {want!r})"))
sys.exit(1 if bad else 0)
PY
[[ ${PIPESTATUS[0]} == 0 ]] && ok "Writer's settings hold" || bad "Some Writer settings don't hold (settings.txt)"
pkill -u writer -f soffice.bin
# The pictures show Writer (a window, not an empty screen).
for p in focus-paper regular-color; do
  n=$(convert "$OUT/$p.png" -format '%k' info: 2>/dev/null || echo 0)
  if (( n > 50 )); then ok "$p: Writer drew a window ($n colors)"; else bad "$p: empty screen"; fi
done
# Documents as tabs, under sway with Haint Blue's own window settings and carrel-writer itself.
XR=/tmp/xdg-writer; mkdir -p "$XR"; chown writer "$XR"; chmod 700 "$XR"
{ echo 'output * bg #f6f4ef solid_color'; echo 'output HEADLESS-1 resolution 1366x768'
  echo 'assign [app_id="^libreoffice-"] workspace writer'
  echo 'bar { position top
    height 22
    mode dock
    status_command echo
  }'
  grep -E '^(default_border|default_floating_border|hide_edge_borders|client\.|font |titlebar_|title_align|for_window \[app_id="\^libreoffice|(assign|no_focus|for_window) \[app_id="\^io)' \
    "$SRC/package/usr/lib/carrel/sway.conf"; } > /tmp/sway-lab.conf
# carrel-writer starts the tab bar from where Haint Blue installs it.
mkdir -p /usr/lib/carrel/bin && cp "$SRC/package/usr/lib/carrel/bin/carrel-writer-tabs" /usr/lib/carrel/bin/
cp /tmp/sway-lab.conf "$OUT/sway-lab.conf"
su writer -c "XDG_RUNTIME_DIR=$XR WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway -c /tmp/sway-lab.conf" > "$OUT/sway.log" 2>&1 &
sleep 4
SOCK=$(compgen -G "$XR/sway-ipc.*.sock" | head -n 1)
WD=$(cd "$XR" && for f in wayland-[0-9]*; do [[ $f == *.lock ]] || echo "$f"; done | head -n 1)
[[ -n $SOCK && -n $WD ]] && ok "sway running headless" || bad "sway didn't start (sway.log)"
asw() { su writer -c "XDG_RUNTIME_DIR=$XR SWAYSOCK=$SOCK WAYLAND_DISPLAY=$WD $*"; }
shot() { asw "grim /tmp/$1.png"; cp "/tmp/$1.png" "$OUT/"; }
asw "swaymsg workspace writer" >/dev/null
tree() { asw "swaymsg -t get_tree" > "$OUT/$1.json"; python3 - "$OUT/$1.json" <<'PY'
import json, sys
def walk(n, out):
    if (n.get("app_id") or "").startswith("libreoffice"):
        out.append(f'{n["app_id"]}|{n.get("name")}|tab={n.get("deco_rect", {}).get("height", 0)}|opacity={n.get("opacity", 1)}|top={n.get("rect", {}).get("y")}')
    if (n.get("app_id") or "") == "io.carrel.writer-tabs":
        r = n.get("rect", {})
        out.append(f'tabbar|y={r.get("y")}|h={r.get("height")}|w={r.get("width")}|visible={n.get("visible")}')
    for c in n.get("nodes", []) + n.get("floating_nodes", []):
        walk(c, out)
    return out
print("\n".join(walk(json.load(open(sys.argv[1])), [])))
PY
}
# Two documents in the Writing folder (the newer one opens at start).
su writer -c "mkdir -p $H/Writing && cd $H/Writing && printf 'Chapter one.\n' > 'Chapter One.txt' && printf 'Notes.\n' > 'Notes & Ideas.txt' \
  && soffice -env:UserInstallation=file:///tmp/convert-profile --headless --convert-to odt 'Chapter One.txt' 'Notes & Ideas.txt' >/dev/null 2>&1 \
  && rm -f *.txt && touch 'Notes & Ideas.odt'"
ls "$H/Writing"
settings paper on
su writer -c "cd $H && HOME=$H XDG_RUNTIME_DIR=$XR SWAYSOCK=$SOCK WAYLAND_DISPLAY=$WD dbus-launch python3 -I $SRC/package/usr/lib/carrel/bin/carrel-writer" > "$OUT/carrel-writer.out" 2>&1 &
sleep 40
t=$(tree tabs-1); echo "$t" > "$OUT/tabs-1.txt"; shot tabs-1
if [[ $(grep -c '^libreoffice-writer|' <<<"$t") == 1 ]] && grep -q 'tab=0|' <<<"$t" && ! grep -q '^tabbar|.*visible=True' <<<"$t"; then ok "One document: no tab bar"; else bad "One document: $t"; fi
su writer -c "cd $H/Writing && HOME=$H XDG_RUNTIME_DIR=$XR WAYLAND_DISPLAY=$WD SAL_USE_VCLPLUGIN=gtk3 GDK_BACKEND=wayland soffice -env:UserInstallation=file://$H/.config/carrel-writer --nologo '$H/Writing/Chapter One.odt'" >/dev/null 2>&1 &
sleep 15
t=$(tree tabs-2); echo "$t" > "$OUT/tabs-2.txt"; shot tabs-2
if [[ $(grep -c '^libreoffice-writer|' <<<"$t") == 2 ]] && grep -q '^tabbar|y=22|h=34|w=1366|visible=True' <<<"$t"; then ok "Two documents: Haint Blue's tab bar, across the top"; else bad "Two documents: $t"; fi
# The documents start below the tab bar (room made for it), not under it.
if ! grep '^libreoffice-writer|' <<<"$t" | grep -qv '|top=\(5[6-9]\|[6-9][0-9]\)$'; then ok "Two documents: below the tab bar"; else bad "Documents under the tab bar: $t"; fi
# Clicking the tabs. A headless sway has no mouse, so a second copy of the tab bar runs on the
# X screen (Xvfb), talking to the same sway, and xdotool clicks it: GTK's own click handling
# (where a ✕ inside a tab's button never got a click) and what each click does to Writer.
XT=/tmp/xdg-tabs; mkdir -p "$XT"; chown writer "$XT"; chmod 700 "$XT"
su writer -c "XDG_RUNTIME_DIR=$XT SWAYSOCK=$SOCK DISPLAY=:99 GDK_BACKEND=x11 python3 -I $SRC/package/usr/lib/carrel/bin/carrel-writer-tabs" > "$OUT/tabs-x11.log" 2>&1 &
sleep 6
DISPLAY=:99 import -window root "$OUT/tabs-x11.png" 2>/dev/null
cp "$XT/carrel-writer-tabs.json" "$OUT/" 2>/dev/null
spot() {   # back|front tab|close -> "x y" on the X screen
  python3 -c '
import json, sys
tabs = json.load(open(sys.argv[1]))
t = next(t for t in tabs if t["front"] == (sys.argv[2] == "front"))
print(*t[sys.argv[3]])' "$XT/carrel-writer-tabs.json" "$1" "$2" 2>/dev/null
}
front_name() { python3 -c 'import json,sys; print(next(t["name"] for t in json.load(open(sys.argv[1])) if t["front"]))' "$XT/carrel-writer-tabs.json" 2>/dev/null; }
before=$(front_name); xy=$(spot back tab)
if [[ -n $xy ]]; then
  DISPLAY=:99 xdotool mousemove $xy click 1; sleep 3
  after=$(front_name)
  if [[ -n $after && $after != "$before" ]]; then ok "Clicking a tab shows that document ($before -> $after)"; else bad "Clicking a tab didn't switch ($before -> $after)"; fi
else bad "The tab bar didn't say where its tabs are (carrel-writer-tabs.json)"; fi
# Its ✕ closes that document (an unchanged one closes without asking).
xy=$(spot front close)
[[ -n $xy ]] && DISPLAY=:99 xdotool mousemove $xy click 1
sleep 6
t=$(tree tabs-3); echo "$t" > "$OUT/tabs-3.txt"; shot tabs-3
if [[ $(grep -c '^libreoffice-writer|' <<<"$t") == 1 ]]; then ok "A tab's ✕ closes its document"; else bad "A tab's ✕ didn't close it: $t"; fi
if [[ $(grep -c '^libreoffice-writer|' <<<"$t") == 1 ]] && grep -q 'tab=0|' <<<"$t" && ! grep -q '^tabbar|.*visible=True' <<<"$t"; then ok "Back to one document: tab bar gone"; else bad "After closing one: $t"; fi
# (Closing the last document with LibreOffice's own ✕ needs a mouse on sway's screen:
# tests/writer-tabs-test.py checks what carrel-writer does then.)
if grep -q 'libreoffice-startcenter|.*opacity=1' "$OUT"/tabs-*.txt; then bad "A start screen showed"; else ok "No start screen showed"; fi
cp "$XR/carrel-writer.log" "$OUT/" 2>/dev/null
pkill -u writer -f soffice.bin; pkill -u writer -f carrel-writer-tabs; pkill -u writer sway

echo; if (( fails )); then echo "$fails FAILED"; exit 1; else echo "ALL WRITER CHECKS PASSED"; fi
