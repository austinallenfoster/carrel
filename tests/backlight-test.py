#!/usr/bin/env python3
"""carrel-backlight against a pretend /sys and /run: after a backlight curtain the startup's
restore only notes the brightness and the screen stays dark; the session's lift fades it up
(through brightnessctl) once; the safety net lights a screen still dark; and with no curtain the
restore fades in as before."""
import os
import threading
import time
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
BL = os.path.join(HERE, "..", "package/usr/lib/carrel/bin/carrel-backlight")
fails = 0


def check(ok, what):
    global fails
    print(("ok    " if ok else "FAIL  ") + what)
    fails += 0 if ok else 1


# brightnessctl (as logind does it for the session) and sysfs both write "brightness"; a real
# panel's actual_brightness follows it.
BRIGHTNESSCTL = r'''#!/bin/sh
echo "brightnessctl $*" >> "$LOG"
for v; do :; done
echo "$v" > "$CARREL_SYS/class/backlight/intel_backlight/brightness"
echo "$v" > "$CARREL_SYS/class/backlight/intel_backlight/actual_brightness"
'''
LOGGER = '#!/bin/sh\necho "logger $*" >> "$LOG"\n'
UDEVADM = '#!/bin/sh\necho ID_PATH=pci-0000:00:02.0\n'
SB = '#!/bin/sh\necho "systemd-backlight $*" >> "$LOG"\n'
# grub-editenv FILE create | list | set NAME=VALUE, on a plain text file
GRUB_EDITENV = r'''#!/bin/sh
f=$1; shift
case $1 in
  create) : > "$f" ;;
  list) cat "$f" ;;
  set) echo "grub-editenv set $2" >> "$LOG"; grep -v "^${2%%=*}=" "$f" > "$f.new" 2>/dev/null; echo "$2" >> "$f.new"; mv "$f.new" "$f" ;;
esac
'''


def setup(tmp, *, actual, curtain=True, saved="2000"):
    root = tempfile.mkdtemp(dir=tmp)
    sysd = os.path.join(root, "sys/class/backlight/intel_backlight")
    os.makedirs(sysd)
    for name, val in (("max_brightness", "2777"), ("brightness", str(actual)), ("actual_brightness", str(actual))):
        open(os.path.join(sysd, name), "w").write(val + "\n")
    run = os.path.join(root, "run")
    os.makedirs(run)
    if curtain:
        open(os.path.join(run, "carrel-curtain"), "w").write("mode=pch\nduty=1228\nmax=2777\n")
    savedd = os.path.join(root, "saved")
    os.makedirs(savedd)
    if saved is not None:
        open(os.path.join(savedd, "pci-0000:00:02.0:backlight:intel_backlight"), "w").write(saved + "\n")
    bindir = os.path.join(root, "bin")
    os.makedirs(bindir)
    for name, body in (("brightnessctl", BRIGHTNESSCTL), ("logger", LOGGER), ("udevadm", UDEVADM), ("sb", SB),
                       ("grub-editenv", GRUB_EDITENV)):
        open(os.path.join(bindir, name), "w").write(body)
        os.chmod(os.path.join(bindir, name), 0o755)
    user_run = os.path.join(root, "user")
    os.makedirs(user_run)
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], CARREL_SYS=os.path.join(root, "sys"),
               CARREL_RUN=run, CARREL_SAVED=savedd, CARREL_SB=os.path.join(bindir, "sb"),
               XDG_RUNTIME_DIR=user_run, LOG=os.path.join(root, "log"), CARREL_GRUBENV=os.path.join(root, "grubenv"))
    open(env["LOG"], "w").close()
    return root, env, sysd


def bl(env, *args):
    return subprocess.run(["bash", BL, *args], env=env, capture_output=True, text=True, timeout=30)


def read(path):
    try:
        return open(path).read().strip()
    except OSError:
        return ""


with tempfile.TemporaryDirectory() as tmp:
    # A curtain, a saved brightness: noted, still dark.
    root, env, sysd = setup(tmp, actual=0)
    bl(env, "load", "backlight:intel_backlight")
    lift = read(os.path.join(root, "run/carrel-curtain-lift"))
    check(lift == "device=intel_backlight\nwant=2000" and read(os.path.join(sysd, "brightness")) == "0",
          f"after a curtain: the brightness to come back to noted, the screen left dark ({lift!r})")
    check("dark until Haint Blue's startup screen" in read(env["LOG"]), "and said so in the log")

    # The session lifts it once the startup screen is on the panel (sway's word): a fade up
    # through brightnessctl, to the saved brightness, once.

    shown = os.path.join(env["XDG_RUNTIME_DIR"], "carrel-startup-shown")
    t0 = time.time()
    started = os.path.join(env["XDG_RUNTIME_DIR"], "carrel-start-ran")
    open(started, "w").close()   # carrel-start began first: no cue by itself
    threading.Timer(0.6, lambda: open(shown, "w").write("sway\n")).start()
    bl(env, "lift")
    waited = time.time() - t0
    check(waited >= 0.6, f"lift: waits for sway's word, not carrel-start's beginning ({waited:.2f}s)")
    check("cue: sway, waited" in read(env["LOG"]), "the log names the cue and the wait")
    steps = [l for l in read(env["LOG"]).splitlines() if l.startswith("brightnessctl")]
    values = [int(l.split()[-1]) for l in steps]
    check(len(values) >= 8 and values == sorted(values) and values[-1] == 2000 and values[0] > 0,
          f"lift: a fade up in {len(values)} steps to 2000 ({values[:3]}...{values[-2:]})")
    check(all("-d intel_backlight set" in l for l in steps), "through brightnessctl, on the screen's backlight")
    open(env["LOG"], "w").close()
    open(os.path.join(sysd, "actual_brightness"), "w").write("0\n")
    bl(env, "lift")
    check("brightnessctl" not in read(env["LOG"]), "lift: only once a session (a second start of the session's script does nothing)")

    # A sway that never says: 1.5 seconds after carrel-start began.
    root, env, sysd = setup(tmp, actual=0)
    bl(env, "load", "backlight:intel_backlight")
    open(os.path.join(env["XDG_RUNTIME_DIR"], "carrel-start-ran"), "w").close()
    t0 = time.time()
    bl(env, "lift")
    waited = time.time() - t0
    check(1.4 <= waited < 4 and "cue: carrel-start" in read(env["LOG"]), f"no word from sway: lifted 1.5 s after carrel-start began ({waited:.2f}s)")

    # Lifted already (the safety net got there first): nothing.
    root, env, sysd = setup(tmp, actual=0)
    bl(env, "load", "backlight:intel_backlight")
    open(os.path.join(sysd, "actual_brightness"), "w").write("2000\n")
    open(os.path.join(env["XDG_RUNTIME_DIR"], "carrel-startup-shown"), "w").write("sway\n")
    bl(env, "lift")
    check("brightnessctl" not in read(env["LOG"]), "lift: the screen lit already, nothing")

    # The safety net: still dark, lit to the noted brightness; lit, left alone.
    root, env, sysd = setup(tmp, actual=0)
    bl(env, "load", "backlight:intel_backlight")
    bl(env, "check")
    check(read(os.path.join(sysd, "brightness")) == "2000" and "still dark" in read(env["LOG"]), "check: still dark, lit to 2000")
    root, env, sysd = setup(tmp, actual=1500)
    bl(env, "check")
    check(read(os.path.join(sysd, "brightness")) == "1500", "check: lit, left alone")

    # The first start after installing (nothing saved): the firmware's brightness.
    root, env, sysd = setup(tmp, actual=0, saved=None)
    bl(env, "load", "backlight:intel_backlight")
    check(read(os.path.join(root, "run/carrel-curtain-lift")).endswith("want=1228"), "nothing saved: back to the firmware's brightness (1228)")

    # The startup picture shown early (carrel-splash lifted the curtain to the firmware's
    # brightness): Linux's restore fades on to the saved brightness, nothing left for the session.
    root, env, sysd = setup(tmp, actual=1228)
    open(os.path.join(root, "run/carrel-splash-shown"), "w").close()
    bl(env, "load", "backlight:intel_backlight")
    check(read(os.path.join(sysd, "brightness")) == "2000" and not os.path.exists(os.path.join(root, "run/carrel-curtain-lift")),
          "after carrel-splash: faded on to the saved brightness at startup, nothing for the session to lift")
    # carrel-splash lifted it to the saved brightness already (as it does from 1.62): nothing
    # to fade, and no half-second wait on the way to the session.
    root, env, sysd = setup(tmp, actual=2000)
    open(os.path.join(root, "run/carrel-splash-shown"), "w").close()
    t = time.monotonic()
    bl(env, "load", "backlight:intel_backlight")
    took = time.monotonic() - t
    check(read(os.path.join(sysd, "brightness")).strip() in ("", "2000") and "already at 2000" in read(env["LOG"])
          and not os.path.exists(os.path.join(root, "run/carrel-curtain-lift")) and took < 0.3,
          f"after carrel-splash, already at the saved brightness: no fade, no wait ({took:.2f} s)")

    # At shut down: the screen's brightness into GRUB's environment (for the next start's
    # startup picture), once; not nearly dark; nothing for the keyboard's light.
    root, env, sysd = setup(tmp, actual=1500)
    bl(env, "remember", "backlight:intel_backlight")
    check(read(env["CARREL_GRUBENV"]) == "carrel_brightness=1500", f"remember: the brightness in GRUB's environment ({read(env['CARREL_GRUBENV'])!r})")
    open(env["LOG"], "w").close()
    bl(env, "remember", "backlight:intel_backlight")
    check("grub-editenv set" not in read(env["LOG"]), "remember: not written again when it hasn't changed")
    open(os.path.join(sysd, "brightness"), "w").write("10\n")
    bl(env, "remember", "backlight:intel_backlight")
    check(read(env["CARREL_GRUBENV"]) == f"carrel_brightness={2777 // 20}", "remember: never nearly dark (5% at least)")
    bl(env, "remember", "leds:smc::kbd_backlight")
    check(read(env["CARREL_GRUBENV"]) == f"carrel_brightness={2777 // 20}", "remember: only the screen's")

    # No curtain (a maintenance start, or not a Mac): the fade in at startup, as before.
    root, env, sysd = setup(tmp, actual=1228, curtain=False)
    bl(env, "load", "backlight:intel_backlight")
    check(read(os.path.join(sysd, "brightness")) == "2000" and not os.path.exists(os.path.join(root, "run/carrel-curtain-lift")),
          "no curtain: faded to the saved brightness at startup, as before")
    root, env, sysd = setup(tmp, actual=1228, curtain=False, saved=None)
    bl(env, "load", "backlight:intel_backlight")
    check("systemd-backlight load backlight:intel_backlight" in read(env["LOG"]), "no curtain, nothing saved: systemd-backlight's own")
    bl(env, "load", "leds:smc::kbd_backlight")
    check("systemd-backlight load leds:smc::kbd_backlight" in read(env["LOG"]), "the keyboard's light: systemd-backlight's own")

sys.exit(1 if fails else 0)
