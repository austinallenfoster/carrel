#!/bin/sh
# Haint Blue installer, last step: install Haint Blue into the new system from the image's own
# package folder (no internet), with the same setup script the online install uses.
. /usr/share/debconf/confmodule
. /cdrom/carrel/ui/ui.sh
log() { logger -t carrel "$*"; echo "carrel: $*" > /dev/ttyS0 2>/dev/null || true; }
db_settitle carrel/title
repo=/var/cache/carrel-repo
wifi=/var/cache/carrel-wifi
mkdir -p "/target$repo" "/target$wifi"
cp -a /cdrom/carrel/repo/. "/target$repo/"
cp /cdrom/carrel/carrel-setup.sh "/target$repo/"
# The Broadcom Wi-Fi driver is a separate folder: on the image (carrel/wifi), or put next to
# the image on the installer partition by the Mac app (carrel-wifi), which can fetch it from
# Debian itself.
if [ -f /cdrom/carrel/wifi/Packages.gz ]; then
  cp -a /cdrom/carrel/wifi/. "/target$wifi/"
elif [ -f /hd-media/carrel-wifi/Packages.gz ]; then
  cp -a /hd-media/carrel-wifi/. "/target$wifi/"
else
  log "no Wi-Fi driver folder found"
fi
log "installing Haint Blue into the new system"
mkdir -p /target/var/log/installer
cp /var/log/carrel-ui*.log /target/var/log/installer/ 2>/dev/null || true
folders=$repo
[ -f "/target$wifi/Packages.gz" ] && folders="$repo $wifi"
if in-target env CARREL_OFFLINE_REPO="$folders" CARREL_ADMIN_USER=keeper \
     sh -c "bash $repo/carrel-setup.sh install > /var/log/carrel-install.log 2>&1"; then
  log "Haint Blue installed"
  rm -rf "/target$repo" "/target$wifi"
else
  log "Haint Blue install failed (see /var/log/carrel-install.log)"
  tail -n 25 /target/var/log/carrel-install.log 2>/dev/null | while IFS= read -r l; do log "  $l"; done
  mkdir -p /target/var/log/installer && cp /var/log/syslog /target/var/log/installer/syslog-carrel-failed 2>/dev/null
  rm -rf "/target$repo" "/target$wifi"
  ui_off "Haint Blue's install failed"
  debconf-loadtemplate carrel /cdrom/carrel/carrel.templates
  db_input critical carrel/install-failed || true
  db_go || true
fi
