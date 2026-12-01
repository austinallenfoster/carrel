# Carrel's install screen: paper, the logo, and a quill-tipped progress bar, drawn by Plymouth
# over the Debian installer (whose own screens keep running underneath). Sourced by the
# installer steps (confirm.sh, partition.sh, late.sh) and the progress watcher (watch.sh).
#
# It is only ever a cover: whenever the installer has something to say (a question, an
# error), the cover comes off first (ui_off) and the installer's own screen shows. If the
# graphics don't come up, nothing changes: the plain installer screens are shown instead.
# carrel/ui=off on the installer's command line turns it off altogether.
UI=${UI:-/tmp/carrel-ui}
UI_SRC=${UI_SRC:-/cdrom/carrel/ui}
ply() { LD_LIBRARY_PATH=$UI/lib "$UI/bin/plymouth" "$@"; }
ui_log() { logger -t carrel "$*"; echo "carrel: $*" > /dev/ttyS0 2>/dev/null || true; }
ui_on() { [ -f "$UI/on" ]; }
ui_status() { ui_on && ply update --status="$1" 2>/dev/null; return 0; }

ui_start() {
  grep -q 'carrel/ui=off' /proc/cmdline && return 1
  [ -f "$UI_SRC/plymouth.tar.gz" ] || return 1
  ui_on && return 0
  if [ ! -x "$UI/bin/plymouthd" ]; then
    mkdir -p "$UI" && tar -xzf "$UI_SRC/plymouth.tar.gz" -C "$UI" || { ui_log "install screen: unpack failed"; return 1; }
    # Plymouth looks for its plugins, its picture set and the keyboard layouts in fixed places.
    mkdir -p /usr/lib/x86_64-linux-gnu/plymouth /usr/share/plymouth/themes /etc/plymouth \
      /run/plymouth /var/lib/plymouth /usr/share/X11
    cp -a "$UI/plugins/." /usr/lib/x86_64-linux-gnu/plymouth/
    [ -e /usr/share/X11/xkb ] || ln -s "$UI/xkb" /usr/share/X11/xkb
    rm -rf /usr/share/plymouth/themes/carrel-install
    cp -a "$UI_SRC/theme" /usr/share/plymouth/themes/carrel-install
    printf '[Daemon]\nTheme=carrel-install\nShowDelay=0\n' > /etc/plymouth/plymouthd.conf
  fi
  # A screen to draw on: the kernel's graphics device, or its frame buffer.
  if ! ls /dev/dri/card* /dev/fb0 > /dev/null 2>&1; then
    ui_log "install screen: no graphics device"; return 1
  fi
  # Its own console (tty5, which the installer doesn't use), so the installer's screens on
  # tty1 are never touched: when the cover comes off, they're there exactly as they were.
  for how in "" "plymouth.ignore-udev"; do
    : > /var/log/carrel-ui.log
    LD_LIBRARY_PATH=$UI/lib "$UI/bin/plymouthd" --mode=boot --tty=/dev/tty5 \
      --kernel-command-line="splash plymouth.ignore-serial-consoles $how" \
      --debug --debug-file=/var/log/carrel-ui.log 2>/dev/null || { ui_log "install screen: plymouthd didn't start"; return 1; }
    ply show-splash 2>/dev/null
    # Only Carrel's own screen counts. If Plymouth fell back to its text mode (no usable
    # graphics), it goes away again and the installer's own screens are used.
    i=0
    while [ $i -lt 10 ]; do
      if grep -q 'splash/script/plugin.c.*executing script' /var/log/carrel-ui.log; then
        : > "$UI/on"; ui_log "install screen on${how:+ ($how)}"; return 0
      fi
      sleep 1; i=$((i + 1))
    done
    ui_log "install screen: no graphics${how:+ ($how)}: $(ls /dev/dri/card* /dev/fb* 2>/dev/null | tr '\n' ' ')"
    grep -iE 'could|fail|error|unable|renderer_open|create_devices|plugin' /var/log/carrel-ui.log \
      | grep -v 'key file' | head -n 15 | sed 's/  */ /g' | while IFS= read -r l; do ui_log "  ply: $l"; done
    cp /var/log/carrel-ui.log "/var/log/carrel-ui-failed${how:+-noudev}.log" 2>/dev/null
    ui_stop
  done
  return 1
}

ui_stop() {   # Plymouth away, whatever state it's in, and the installer's console back
  ply quit 2>/dev/null &
  q=$!
  i=0
  while kill -0 $q 2>/dev/null && [ $i -lt 5 ]; do sleep 1; i=$((i + 1)); done
  if kill -0 $q 2>/dev/null; then
    kill $q 2>/dev/null
    for p in $(pidof plymouthd 2>/dev/null); do kill -9 "$p" 2>/dev/null; done
    ui_log "install screen: plymouthd had to be stopped"
  fi
  command -v chvt > /dev/null 2>&1 && chvt 1
  return 0
}

ui_off() {   # reason
  ui_on || return 0
  rm -f "$UI/on"
  ui_stop
  ui_log "install screen off: $1"
}

# The erase question on the install screen. 0: erase, 1: leave the Mac alone, 2: the screen
# couldn't ask (then the installer's own question is asked).
ui_ask_erase() {
  ui_status q
  while :; do
    k=$(ply watch-keystroke --keys="eEqQ" 2>/dev/null) || return 2
    case $k in
      e|E) return 0 ;;
      q|Q) return 1 ;;
      '') ply --ping 2>/dev/null || return 2 ;;
    esac
  done
}

ui_watch() {   # (re)start the progress watcher; it stops itself when the install ends
  ui_on || return 0
  [ -f "$UI/watch.pid" ] && kill "$(cat "$UI/watch.pid")" 2>/dev/null
  sh "$UI_SRC/watch.sh" < /dev/null > /dev/null 2>&1 &
  echo $! > "$UI/watch.pid"
}
