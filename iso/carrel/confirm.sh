#!/bin/sh
# Carrel installer, first step: one plain question before anything is erased.
# Runs inside the Debian installer (preseed/early_command), so plain sh and debconf only.
. /usr/share/debconf/confmodule
debconf-loadtemplate carrel /cdrom/carrel/carrel.templates
db_fset carrel/confirm-erase seen false
db_input critical carrel/confirm-erase || true
db_go || true
db_get carrel/confirm-erase
if [ "$RET" != erase ]; then
  logger -t carrel "Install cancelled at the erase question"
  db_input critical carrel/cancelled || true
  db_go || true
  reboot
  sleep 600
fi
logger -t carrel "Erase confirmed"
