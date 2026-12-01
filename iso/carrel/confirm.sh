#!/bin/sh
# Haint Blue installer, first step: one plain question before anything is erased.
# Runs inside the Debian installer (preseed/early_command), so plain sh and debconf only.
# The question is asked on Haint Blue's install screen (carrel-ui) when the Mac's graphics allow,
# and as the installer's own question otherwise. Either way nothing is erased unless the
# writer picks it: the install screen needs the E key, the installer's question starts on
# "Don't erase".
. /usr/share/debconf/confmodule
. /cdrom/carrel/ui/ui.sh
# Also to the serial port: the VM tests read it (a Mac has none; then it goes nowhere).
log() { logger -t carrel "$*"; echo "carrel: $*" > /dev/ttyS0 2>/dev/null || true; }
debconf-loadtemplate carrel /cdrom/carrel/carrel.templates
db_settitle carrel/title
log "cmdline: $(cat /proc/cmdline)"

answer=2
if ui_start; then
  ui_ask_erase; answer=$?
  [ $answer = 2 ] && ui_off "couldn't read the keyboard"
fi
if [ $answer = 2 ]; then
  db_fset carrel/confirm-erase seen false
  db_input critical carrel/confirm-erase || true
  db_go || true
  db_get carrel/confirm-erase
  if [ "$RET" = erase ]; then answer=0; else answer=1; fi
fi

if [ $answer != 0 ]; then
  log "Install cancelled at the erase question"
  if ui_on; then
    ui_status c
    sleep 8
  else
    db_input critical carrel/cancelled || true
    db_go || true
  fi
  reboot
  sleep 600
fi
log "Erase confirmed"
ui_status s:start
ui_status p:1
ui_watch
