# Haint Blue's install screen: paper, the logo, and a progress bar with the ghost at its tip, drawn by
# carrel-screen (src/carrel-screen.c) on its own console (tty5) over the Debian installer,
# whose own screens keep running, untouched, on tty1. Sourced by the installer steps
# (confirm.sh, partition.sh, late.sh) and the progress watcher (watch.sh).
#
# It is only ever a cover: whenever the installer has something to say (a question, an
# error), the cover comes off first (ui_off) and the installer's own screen shows. If the
# graphics don't allow it, nothing changes: the plain installer screens are shown instead.
# carrel/ui=off on the installer's command line turns it off altogether.
UI=${UI:-/tmp/carrel-ui}
UI_SRC=${UI_SRC:-/cdrom/carrel/ui}
ui_log() { logger -t carrel "$*"; echo "carrel: $*" > /dev/ttyS0 2>/dev/null || true; }
ui_on() { [ -f "$UI/on" ]; }
ui_status() { ui_on && echo "$1" >> "$UI/cmd"; return 0; }
ui_alive() { [ -f "$UI/pid" ] && kill -0 "$(cat "$UI/pid")" 2>/dev/null; }

ui_start() {
  grep -q 'carrel/ui=off' /proc/cmdline && return 1
  [ -x "$UI_SRC/carrel-screen" ] || return 1
  ui_on && return 0
  # Already up since the installer's first moments (early.sh): take it over as it is.
  if [ ! -f "$UI/claimed" ] && ui_alive && grep -q 'carrel-screen: ready' "$UI/early.log" 2>/dev/null; then
    : > "$UI/claimed"; : > "$UI/on"
    ui_log "install screen on (from the start): $(sed -n 's/carrel-screen: ready //p' "$UI/early.log")"
    return 0
  fi
  [ -e /dev/fb0 ] || { ui_log "install screen: no frame buffer"; return 1; }
  mkdir -p "$UI"
  : > "$UI/claimed"   # (an early screen that never came up: this one is ours now)
  : > "$UI/cmd"; : > "$UI/keys"
  ss=; command -v setsid >/dev/null 2>&1 && ss=setsid   # its own session: outlives the step that started it
  $ss "$UI_SRC/carrel-screen" run "$UI_SRC/theme" "$UI/cmd" "$UI/keys" > /var/log/carrel-ui.log 2>&1 &
  echo $! > "$UI/pid"
  i=0
  while [ $i -lt 10 ]; do
    if grep -q 'carrel-screen: ready' /var/log/carrel-ui.log; then
      : > "$UI/on"; ui_log "install screen on: $(sed -n 's/carrel-screen: ready //p' /var/log/carrel-ui.log)"
      return 0
    fi
    ui_alive || break
    sleep 1; i=$((i + 1))
  done
  ui_log "install screen: didn't start: $(tail -n 2 /var/log/carrel-ui.log | tr '\n' ' ')"
  ui_stop
  return 1
}

ui_stop() {   # the screen away, whatever state it's in, and the installer's console back
  echo quit >> "$UI/cmd"
  i=0
  while ui_alive && [ $i -lt 4 ]; do sleep 1; i=$((i + 1)); done
  if ui_alive; then kill -9 "$(cat "$UI/pid")" 2>/dev/null; ui_log "install screen: had to be stopped"; fi
  "$UI_SRC/carrel-screen" restore 2>/dev/null
  rm -f "$UI/pid"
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
  : > "$UI/keys"
  while :; do
    case $(tail -n 1 "$UI/keys") in
      e|E) return 0 ;;
      q|Q) return 1 ;;
    esac
    ui_alive || return 2
    sleep 1
  done
}

ui_watch() {   # (re)start the progress watcher; it stops itself when the install ends
  ui_on || return 0
  [ -f "$UI/watch.pid" ] && kill "$(cat "$UI/watch.pid")" 2>/dev/null
  sh "$UI_SRC/watch.sh" < /dev/null > /dev/null 2>&1 &
  echo $! > "$UI/watch.pid"
}
