#!/usr/bin/python3 -I
"""Films a virtual machine's screen while it starts, as many frames a second as QEMU gives
(about 10), and says whether the startup stayed on Haint Blue's logo screen from the moment it
first appeared until the app was up.

    tests/boot-film.py <QEMU monitor socket> <output folder> [seconds]

Each frame is sorted into one of:
  firmware  anything before the first paper frame (the Mac's own logo, here the VM's firmware)
  paper     Haint Blue's paper screen with the logo (the boot menu's, the splash, Sway's)
  bar       the Haint Blue screen with its dark top bar, but no app yet (paper below the bar)
  app       the top bar with an app below it (the end of startup)
  black     nearly black
  other     anything else (text on the screen, a half-drawn picture, another colour)

Writes frames.csv (time, kind and measurements of every frame), small pictures of every frame,
full-size pictures of the first frame of each run and of every "other" frame, and summary.txt.
Exit code 0 when every frame from the first paper frame to the first app frame was "paper" (or
"bar"), 1 otherwise, 2 when the app never showed up.
"""
import csv
import os
import socket
import sys
import time

from PIL import Image

PAPER = (246, 244, 239)
BAR = (28, 27, 25)


def near(p, ref, tol):
    return all(abs(a - b) <= tol for a, b in zip(p, ref))


class Monitor:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(path)
        self.read_prompt()

    def read_prompt(self):
        buf = b""
        while not buf.endswith(b"(qemu) "):
            chunk = self.s.recv(65536)
            if not chunk:
                raise EOFError("monitor closed")
            buf += chunk
        return buf

    def cmd(self, line):
        self.s.sendall(line.encode() + b"\n")
        return self.read_prompt()


def classify(im):
    w, h = im.size
    small = im.resize((96, 60), Image.BILINEAR)
    px = list(small.getdata())
    n = len(px)
    paper = sum(near(p, PAPER, 10) for p in px) / n
    mean = sum(sum(p) for p in px) / (3 * n)
    # The top bar: a row 6 pixels down almost all bar-coloured, and a row just under the bar
    # not (a screen that's dark all over isn't the bar).
    step = max(1, w // 200)
    row = [im.getpixel((x, 6)) for x in range(0, w, step)]
    under = [im.getpixel((x, 34)) for x in range(0, w, step)]
    bar = sum(near(p, BAR, 12) for p in row) / len(row)
    if sum(near(p, BAR, 12) for p in under) / len(under) > 0.5:
        bar = 0.0
    # Below the bar: paper (the logo screen) or something else (an app).
    below = im.crop((0, 40, w, h)).resize((96, 56), Image.BILINEAR)
    bpx = list(below.getdata())
    below_paper = sum(near(p, PAPER, 10) for p in bpx) / len(bpx)
    if mean < 25:
        kind = "black"
    elif bar > 0.85:
        kind = "bar" if below_paper > 0.85 else "app"
    elif paper > 0.85:
        kind = "paper"
    else:
        kind = "other"
    return kind, round(paper, 3), round(mean, 1), round(bar, 3), round(below_paper, 3)


def main():
    sock, out = sys.argv[1], sys.argv[2]
    seconds = float(sys.argv[3]) if len(sys.argv) > 3 else 240
    os.makedirs(os.path.join(out, "frames"), exist_ok=True)
    tmp = "/dev/shm/boot-film.ppm" if os.path.isdir("/dev/shm") else "/tmp/boot-film.ppm"
    t0 = time.monotonic()
    mon = None
    while mon is None and time.monotonic() - t0 < 30:
        try:
            mon = Monitor(sock)
        except OSError:
            time.sleep(0.2)
    if mon is None:
        print("no monitor")
        return 3
    rows, last_kind, seen_paper, app_at = [], None, False, None
    i = 0
    while time.monotonic() - t0 < seconds:
        try:
            mon.cmd(f"screendump {tmp}")
            im = Image.open(tmp).convert("RGB")
        except (OSError, EOFError):
            time.sleep(0.1)
            continue
        t = time.monotonic() - t0
        kind, paper, mean, bar, below = classify(im)
        if kind == "paper":
            seen_paper = True
        if not seen_paper and kind != "paper":
            kind = "firmware" if kind != "app" else kind
        rows.append((f"{t:.2f}", kind, paper, mean, bar, below))
        im.resize((320, im.size[1] * 320 // im.size[0])).save(os.path.join(out, "frames", f"{i:04d}-{t:06.2f}-{kind}.png"))
        if kind != last_kind or kind == "other":
            im.save(os.path.join(out, f"full-{i:04d}-{t:06.2f}-{kind}.png"))
        last_kind = kind
        i += 1
        if kind == "app":
            if app_at is None:
                app_at = t
            elif t - app_at > 15:
                break
        else:
            app_at = None if kind != "app" else app_at
    with open(os.path.join(out, "frames.csv"), "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["seconds", "kind", "paper", "mean", "bar", "below_bar_paper"])
        w.writerows(rows)
    # Runs of the same kind, and the verdict.
    runs = []
    for t, kind, *_ in rows:
        if runs and runs[-1][0] == kind:
            runs[-1][2], runs[-1][3] = t, runs[-1][3] + 1
        else:
            runs.append([kind, t, t, 1])
    first_paper = next((k for k, r in enumerate(rows) if r[1] == "paper"), None)
    first_app = next((k for k, r in enumerate(rows) if r[1] == "app"), None)
    bad = []
    if first_paper is not None:
        end = first_app if first_app is not None else len(rows)
        bad = [r for r in rows[first_paper:end] if r[1] not in ("paper", "bar")]
    lines = [f"{len(rows)} frames in {rows[-1][0] if rows else 0} s ({len(rows) / max(float(rows[-1][0]), 1):.1f} a second)" if rows else "no frames"]
    lines += [f"  {k:8} {s:>7}s – {e:>7}s  ({n} frames)" for k, s, e, n in runs]
    if first_app is None:
        lines.append("RESULT: the app never showed up")
        code = 2
    elif bad:
        lines.append(f"RESULT: {len(bad)} frames between the logo and the app weren't the logo screen: "
                     + ", ".join(f"{r[0]}s {r[1]}" for r in bad[:12]))
        code = 1
    else:
        lines.append("RESULT: the logo screen from its first frame until the app")
        code = 0
    open(os.path.join(out, "summary.txt"), "w").write("\n".join(lines) + "\n")
    print("\n".join(lines))
    return code


if __name__ == "__main__":
    sys.exit(main())
