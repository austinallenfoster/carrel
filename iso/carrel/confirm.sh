#!/bin/sh
# Carrel installer, first step: one plain question before anything is erased.
# Runs inside the Debian installer (preseed/early_command), so plain sh and debconf only.
. /usr/share/debconf/confmodule
# Also to the serial port: the VM tests read it (a Mac has none; then it goes nowhere).
log() { logger -t carrel "$*"; echo "carrel: $*" > /dev/ttyS0 2>/dev/null || true; }
debconf-loadtemplate carrel /cdrom/carrel/carrel.templates
db_settitle carrel/title
log "cmdline: $(cat /proc/cmdline)"
db_fset carrel/confirm-erase seen false
db_input critical carrel/confirm-erase || true
db_go || true
db_get carrel/confirm-erase
if [ "$RET" != erase ]; then
  log "Install cancelled at the erase question"
  db_input critical carrel/cancelled || true
  db_go || true
  reboot
  sleep 600
fi
log "Erase confirmed"
