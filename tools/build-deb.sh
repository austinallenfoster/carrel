#!/bin/bash
# Builds dist/carrel_<version>_all.deb from package/ (version from VERSION).
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1
VERSION=$(cat VERSION)
grep -qx "CARREL_VERSION=\"$VERSION\"" carrel-setup.sh \
  || { echo "carrel-setup.sh's CARREL_VERSION doesn't match VERSION ($VERSION)" >&2; exit 1; }

BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT
ROOT="$BUILD/carrel"
cp -a package "$ROOT"
find "$ROOT" -name __pycache__ -prune -exec rm -rf {} +
rm -f "$ROOT/DEBIAN/control.in"

# carrel-curtain runs in the startup image, which has no Python: C, built static (a Mac is
# always x86-64; the package is "all" for everything else in it).
gcc -static -O2 -Wall -Wextra -Werror -o "$ROOT/usr/lib/carrel/bin/carrel-curtain" tools/curtain/carrel-curtain.c
strip "$ROOT/usr/lib/carrel/bin/carrel-curtain"
gcc -static -O2 -Wall -Wextra -Werror -Wformat=2 -o "$ROOT/usr/lib/carrel/bin/carrel-splash" tools/curtain/carrel-splash.c
strip "$ROOT/usr/lib/carrel/bin/carrel-splash"

# Permissions: everything readable; programs executable.
find "$ROOT" -type d -exec chmod 0755 {} +
find "$ROOT" -type f -exec chmod 0644 {} +
chmod 0755 "$ROOT"/DEBIAN/{postinst,prerm,postrm} "$ROOT"/usr/sbin/carrel \
  "$ROOT"/usr/lib/carrel/bin/* "$ROOT"/usr/lib/carrel/{carrel-apply,migrate-from-script,panel-server.py,installer-cleanup} \
  "$ROOT"/usr/lib/systemd/system-sleep/carrel-wifi "$ROOT"/etc/grub.d/* \
  "$ROOT"/usr/share/initramfs-tools/scripts/init-top/carrel-curtain "$ROOT"/usr/share/initramfs-tools/hooks/*
# (The startup image's hooks must be executable, or update-initramfs skips them with a warning:
# carrel-graphics, from 1.22 to 1.49, never ran.)

# Files under /etc are the keyholder's to edit: dpkg keeps their changes on update.
(cd "$ROOT" && find etc -type f | sed 's#^#/#' | sort) > "$ROOT/DEBIAN/conffiles"

size=$(du -sk --exclude=DEBIAN "$ROOT" | cut -f1)
sed "s/@VERSION@/$VERSION/" package/DEBIAN/control.in > "$ROOT/DEBIAN/control"
echo "Installed-Size: $size" >> "$ROOT/DEBIAN/control"

mkdir -p dist
out="dist/carrel_${VERSION}_all.deb"
SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || date +%s)} \
  dpkg-deb --root-owner-group -Zxz --build "$ROOT" "$out" >/dev/null
echo "$out"
