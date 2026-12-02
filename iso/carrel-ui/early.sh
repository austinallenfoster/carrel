# Haint Blue: its install screen from the installer's first moments. The Debian installer
# runs this with its own start-up steps (/lib/debian-installer-startup.d), before it loads
# the rest of itself from the drive, so after the boot menu the Mac goes straight to Haint
# Blue's paper screen. Haint Blue's first step (confirm.sh) takes the screen over from here.
# If that step hasn't come in 3 minutes (the installer may be asking something), the screen
# steps aside and the installer's own screen shows. No graphics yet: nothing happens here,
# and confirm.sh starts the screen itself a little later.
# Sourced (not run) by the installer: no exit, nothing left behind on failure.
# Only once, even if the start-up steps run again.
if ! grep -q 'carrel/ui=off' /proc/cmdline && [ -e /dev/fb0 ] && [ -x /usr/lib/carrel-ui/carrel-screen ] \
   && ! { [ -f /tmp/carrel-ui/pid ] && kill -0 "$(cat /tmp/carrel-ui/pid)" 2>/dev/null; }; then
  mkdir -p /tmp/carrel-ui
  : > /tmp/carrel-ui/cmd
  : > /tmp/carrel-ui/keys
  # In a session of its own, so nothing that ends the installer's start-up takes it along.
  ss=; command -v setsid >/dev/null 2>&1 && ss=setsid
  $ss /usr/lib/carrel-ui/carrel-screen run /usr/lib/carrel-ui/theme /tmp/carrel-ui/cmd /tmp/carrel-ui/keys \
    > /tmp/carrel-ui/early.log 2>&1 &
  echo $! > /tmp/carrel-ui/pid
  (
    sleep 180
    if [ ! -f /tmp/carrel-ui/claimed ]; then
      echo quit >> /tmp/carrel-ui/cmd
      sleep 3
      kill -9 "$(cat /tmp/carrel-ui/pid)" 2>/dev/null
      /usr/lib/carrel-ui/carrel-screen restore
    fi
  ) > /dev/null 2>&1 &
fi
