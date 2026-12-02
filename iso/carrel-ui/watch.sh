#!/bin/sh
# Haint Blue's install screen, the progress bar: follows the installer's own log (and Haint Blue's
# install log once that starts) and tells the screen which step it's on and how far along.
# The bar only moves forward, creeps along inside a long step so it never looks frozen, and
# the screen comes off if nothing at all happens for 15 minutes (the installer may be
# waiting on someone), or if a step fails.
. "${UI_SRC:-/cdrom/carrel/ui}/ui.sh"
cd /
syslog=${UI_SYSLOG:-/var/log/syslog}             # (overridable for tests/ui-watch.sh)
ilog=${UI_ILOG:-/target/var/log/carrel-install.log}
cur=10           # tenths of a percent
quiet_since=$(date +%s)
last_sig=
step=start

count() { c=$(grep -c "$1" "$2" 2>/dev/null); echo "${c:-0}"; }

while :; do
  # Where is the installer? (lo/hi: the step's share of the bar, tenths of a percent;
  # at: how far inside the step, in thousandths, when that can be counted)
  menu=$(grep "Menu item '" "$syslog" | tail -n 1 | sed "s/.*Menu item '\([^']*\)'.*/\1/")
  at=-1
  if grep -q 'finish-install.d/94save-logs' "$syslog"; then
    step="done"; lo=1000; hi=1000
  elif grep -q 'carrel: Haint Blue installed' "$syslog"; then
    step=finish; lo=960; hi=990
  elif grep -q 'carrel: installing Haint Blue into the new system' "$syslog"; then
    step=apps; lo=380; hi=920
    n=$(sed -n 's/.* \([0-9][0-9]*\) newly installed.*/\1/p' "$ilog" 2>/dev/null | tail -n 1)
    if [ -n "$n" ] && [ "$n" -gt 0 ]; then
      u=$(count '^Unpacking ' "$ilog"); s=$(count '^Setting up ' "$ilog")
      at=$(( (u + s) * 1000 / (2 * n) ))
      b=$(grep -n '^Setting up broadcom-sta-dkms' "$ilog" 2>/dev/null | cut -d: -f1)
      l=$(grep -n '^Setting up ' "$ilog" 2>/dev/null | tail -n 1 | cut -d: -f1)
      grep -q '^Setting up carrel ' "$ilog" 2>/dev/null && { step=finish; lo=920; hi=960; at=-1; }
      # Broadcom's driver is installed after Haint Blue itself, on Macs with a Broadcom chip.
      [ -n "$b" ] && [ "$b" = "$l" ] && step=wifi
    fi
  else
    case $menu in
      finish-install) step=apps; lo=370; hi=380 ;;
      grub-installer) step=boot; lo=330; hi=370 ;;
      apt-setup-udeb|pkgsel) step=system; lo=300; hi=330 ;;
      bootstrap-base)
        step=system; lo=60; hi=300
        at=$(( $(count 'debootstrap: \(Unpacking\|Setting up\) ' "$syslog") * 1000 / 320 )) ;;
      partman*) step=erase; lo=20; hi=60 ;;
      *) step=start; lo=10; hi=20 ;;
    esac
  fi
  [ "$at" -gt 1000 ] && at=1000
  want=$lo
  [ "$at" -ge 0 ] && want=$(( lo + (hi - lo) * at / 1000 ))
  if [ "$want" -gt "$cur" ]; then
    cur=$want
  elif [ "$cur" -lt "$hi" ]; then
    cur=$(( cur + (hi - cur) / 40 ))   # creep, slower as it nears the step's end
  fi
  [ "$cur" -lt "$lo" ] && cur=$lo

  ui_status "s:$step"
  ui_status "p:$((cur / 10))"
  [ "$step" = "done" ] && exit 0

  # Something went wrong, or nothing at all is happening: show the installer's own screen.
  if grep -q 'failed with error code' "$syslog"; then
    ui_off "a step failed: $(grep 'failed with error code' "$syslog" | tail -n 1)"
    exit 0
  fi
  sig="$(wc -c < "$syslog") $(cat "$ilog" 2>/dev/null | wc -c)"
  now=$(date +%s)
  if [ "$sig" != "$last_sig" ]; then last_sig=$sig; quiet_since=$now
  elif [ $((now - quiet_since)) -gt 900 ]; then
    ui_off "nothing happened for 15 minutes"
    exit 0
  fi
  ui_on || exit 0
  sleep "${UI_TICK:-2}"
done
