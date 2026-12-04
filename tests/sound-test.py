#!/usr/bin/env python3
"""carrel-sound (the volume keys, the speaker in the top bar, the start and shut-down sounds)
against a pretend mixer: which sound card it picks, the volume in 16 steps, the mute key, when
the sounds play and when they don't; and the top bar's speaker (carrel-status)."""
import json
import os
import subprocess
import sys
import tempfile
import time

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "package")
SOUND = os.path.join(ROOT, "usr/lib/carrel/bin/carrel-sound")
STATUS = os.path.join(ROOT, "usr/lib/carrel/bin/carrel-status")

AMIXER = r'''#!/usr/bin/env python3
import json, os, sys
st = os.environ["FAKE_MIXER"]
m = json.load(open(st))
a = sys.argv[1:]
card = a[a.index("-c") + 1]
open(os.environ["FAKE_LOG"], "a").write("amixer " + " ".join(a) + "\n")
if card not in m["cards"]:
    sys.exit(1)
if "scontrols" in a:
    for n in m["controls"]:
        print(f"Simple mixer control '{n}',0")
    sys.exit(0)
if "sget" in a:
    print(f"  Mono: Playback 40 [{m['pct']}%] [-20.00dB] [{'off' if m['muted'] else 'on'}]")
    sys.exit(0)
if "sset" in a:
    v = a[a.index("sset") + 2:]
    for x in v:
        if x.endswith("%"):
            m["pct"] = int(x[:-1])
        elif x == "unmute":
            m["muted"] = False
        elif x == "toggle":
            m["muted"] = not m["muted"]
    json.dump(m, open(st, "w"))
'''
APLAY = '#!/bin/sh\necho "aplay $*" >> "$FAKE_LOG"\n'
SWAYMSG = '#!/bin/sh\necho "swaymsg $*" >> "$FAKE_LOG"\n'

fails = 0


def check(ok, what):
    global fails
    print(("PASS " if ok else "FAIL ") + what)
    fails += 0 if ok else 1


with tempfile.TemporaryDirectory() as tmp:
    bindir = os.path.join(tmp, "bin")
    os.makedirs(bindir)
    for name, body in (("amixer", AMIXER), ("aplay", APLAY), ("swaymsg", SWAYMSG)):
        path = os.path.join(bindir, name)
        open(path, "w").write(body)
        os.chmod(path, 0o755)
    sounds = os.path.join(tmp, "sounds")
    os.makedirs(sounds)
    for n in ("start", "shutdown"):
        open(os.path.join(sounds, n + ".wav"), "w").write("RIFF")
    state_dir = os.path.join(tmp, "state")
    os.makedirs(state_dir)
    run_dir = os.path.join(tmp, "run")
    os.makedirs(run_dir)
    cards = os.path.join(tmp, "cards")
    mixer = os.path.join(tmp, "mixer.json")
    log = os.path.join(tmp, "log")
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], FAKE_MIXER=mixer, FAKE_LOG=log,
               CARREL_ASOUND_CARDS=cards, CARREL_SOUNDS=sounds, CARREL_STATE=state_dir,
               XDG_RUNTIME_DIR=run_dir)

    def setup(card_lines, pct=50, muted=False, controls=("Master", "PCM"), card_ids=("PCH",)):
        open(cards, "w").write("\n".join(card_lines) + "\n")
        json.dump({"cards": list(card_ids), "controls": list(controls), "pct": pct, "muted": muted}, open(mixer, "w"))
        open(log, "w").close()

    def sound(*args):
        p = subprocess.run([sys.executable, "-I", SOUND, *args], env=env, capture_output=True, text=True)
        return p.returncode, p.stdout

    def mixer_now():
        return json.load(open(mixer))

    def logged():
        return open(log).read()

    # A 2015 Air: the display port's card first, the speakers' (PCH) second.
    two = [" 0 [HDMI           ]: HDA-Intel - HDA Intel HDMI", "                      HDA Intel HDMI at 0xc1610000 irq 48",
           " 1 [PCH            ]: HDA-Intel - HDA Intel PCH", "                      HDA Intel PCH at 0xc1614000 irq 47"]
    setup(two, pct=50, card_ids=("HDMI", "PCH"))
    rc, out = sound("state")
    st = json.loads(out)
    check(st["card"] == "PCH" and st["level"] == 8 and not st["muted"], f"the speakers' card, not the display's; half volume is step 8 ({out.strip()})")
    sound("up")
    check(mixer_now()["pct"] == round(9 * 100 / 16), "up: one step of 16")
    check("send_tick carrel-volume" in logged() and os.path.exists(os.path.join(run_dir, "carrel-volume")), "a volume key tells the top bar")
    for _ in range(12):
        sound("up")
    check(mixer_now()["pct"] == 100, "up stops at the top")
    sound("mute")
    check(mixer_now()["muted"], "the mute key turns the sound off")
    sound("down")
    check(not mixer_now()["muted"] and mixer_now()["pct"] == round(15 * 100 / 16), "down turns it back on, a step quieter (as on a Mac)")
    sound("mute"); sound("mute")
    check(not mixer_now()["muted"], "mute twice: back on")

    # One card that isn't called PCH (a 2011 Air's, say), and a PC with only a display's card.
    setup([" 0 [Intel          ]: HDA-Intel - HDA Intel"], card_ids=("Intel",))
    check(json.loads(sound("state")[1])["card"] == "Intel", "a single card, whatever its name")
    setup([" 0 [HDMI           ]: HDA-Intel - HDA Intel HDMI"], card_ids=("HDMI",))
    check(json.loads(sound("state")[1])["card"] == "HDMI", "only a display's card: that one")
    open(cards, "w").write("--- no soundcards ---\n")
    rc, out = sound("state")
    check(json.loads(out)["card"] is None and sound("up")[0] == 1, "no sound card: nothing to change, no error")
    check(sound("play", "start")[0] == 0 and "aplay" not in logged(), "no sound card: no sound, quietly")

    # When the sounds play.
    setup(two, pct=50, card_ids=("HDMI", "PCH"))
    sound("play", "start")
    check(f"aplay -q -D default:CARD=PCH {sounds}/start.wav" in logged(), "the start sound plays, on the speakers")
    setup(two, pct=50, muted=True, card_ids=("HDMI", "PCH"))
    sound("play", "start")
    check("aplay" not in logged(), "no sound while the sound is off")
    setup(two, pct=0, card_ids=("HDMI", "PCH"))
    sound("play", "shutdown")
    check("aplay" not in logged(), "no sound at volume 0")
    setup(two, pct=50, card_ids=("HDMI", "PCH"))
    json.dump({"sounds": False}, open(os.path.join(state_dir, "sound.json"), "w"))
    sound("play", "shutdown")
    check("aplay" not in logged(), "no sound with the sounds off in the panel")
    json.dump({"sounds": True}, open(os.path.join(state_dir, "sound.json"), "w"))
    sound("play", "shutdown")
    check("shutdown.wav" in logged(), "the shut-down sound plays with the sounds back on")
    sound("play", "../../etc/passwd")
    check("passwd" not in logged(), "only its own two sounds")

    # The top bar's speaker.
    def bar(state):
        e = dict(env, CARREL_SOUND_STATE=json.dumps(state), CARREL_CONF="/nonexistent",
                 CARREL_POWER=os.path.join(tmp, "nopower"))
        p = subprocess.run([sys.executable, STATUS, "--once"], env=e, capture_output=True, text=True, timeout=60)
        blocks = {b["name"]: b for b in json.loads(p.stdout)}
        return blocks.get("sound", {}).get("full_text", "")
    check(bar({"card": "PCH", "level": 8, "muted": False, "changed": 0}) == "", "sound on: no speaker in the bar")
    on = bar({"card": "PCH", "level": 8, "muted": False, "changed": time.time()})
    check("" in on and "" in on, "after a volume key: the speaker and the volume (step 8)")
    off = bar({"card": "PCH", "level": 8, "muted": True, "changed": 0})
    check("" in off and "" not in off, "sound off: the speaker with a slash stays")
    check("" in bar({"card": "PCH", "level": 0, "muted": False, "changed": 0}), "all the way down counts as off")
    check(bar({"card": None, "level": None, "muted": False, "changed": time.time()}) == "", "no sound card: no speaker")

sys.exit(1 if fails else 0)
