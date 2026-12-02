#!/bin/bash
# LibreOffice Writer with Haint Blue's settings, in a Debian 13 container (CI: writer-lab.yml):
# that Writer starts with haint-blue.xcd, the settings it locks really hold (read back through
# LibreOffice's own settings service), and pictures of focus mode and the paper look.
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
  imagemagick fonts-dejavu-core fonts-liberation2 dbus-x11 procps >/dev/null || { echo "apt failed"; exit 1; }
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
# Learning (not a test): what LibreOffice keeps when the status bar and the sidebar go off.
rm -rf /tmp/learn-profile
su writer -c "cd $H && DISPLAY=:99 SAL_USE_VCLPLUGIN=gtk3 GDK_BACKEND=x11 dbus-launch soffice -env:UserInstallation=file:///tmp/learn-profile --nologo --norestore --accept='socket,host=127.0.0.1,port=2003;urp;'" >/dev/null 2>&1 &
sleep 10
python3 "$SRC/tests/writer-learn.py" > "$OUT/learn.txt" 2>&1
sleep 5; pkill -u writer -f soffice.bin
grep -o '<item[^>]*>' /tmp/learn-profile/user/registrymodifications.xcu | grep -iE 'statusbar|sidebar|WindowState|dockingwindow' > "$OUT/learn-items.txt" 2>/dev/null
grep -iE 'statusbar|sidebar|dockingwindow' /tmp/learn-profile/user/registrymodifications.xcu > "$OUT/learn-lines.txt" 2>/dev/null
cp /tmp/learn-profile/user/registrymodifications.xcu "$OUT/learn-registry.xcu" 2>/dev/null

echo; if (( fails )); then echo "$fails FAILED"; exit 1; else echo "ALL WRITER CHECKS PASSED"; fi
