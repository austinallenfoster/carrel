#!/usr/bin/env python3
"""Haint Blue's start and shut-down sounds, made from scratch (no recordings, nobody else's
sounds): a quiet theremin-like whistle that slides up at the start and slides down and away at
shut down, in a dark hall. The other three that were tried (a ghost's breath, glass, wind
through a doorway) are here too, for trying again.

    make-sounds.py OUT_DIR               start.wav and shutdown.wav (what the package carries)
    make-sounds.py --all OUT_DIR         all four, each as NAME-start.wav and NAME-shutdown.wav

Needs numpy and scipy. 48 kHz, 16-bit stereo."""
import sys, os
import numpy as np
from scipy import signal
from scipy.io import wavfile

SR = 48000
rng = np.random.default_rng(7)


def t_of(sec):
    return np.arange(int(sec * SR)) / SR


def env(n, a, d, shape=2.0):
    """Attack a s, then a slow fall over the rest; smooth (raised-cosine) edges."""
    x = np.arange(n) / SR
    e = np.ones(n)
    ai = x < a
    e[ai] = 0.5 - 0.5 * np.cos(np.pi * x[ai] / a)
    di = x >= a
    e[di] = np.clip(1 - (x[di] - a) / d, 0, 1) ** shape
    return e


def bandpass(x, lo, hi, order=2):
    sos = signal.butter(order, [lo, hi], btype="band", fs=SR, output="sos")
    return signal.sosfilt(sos, x)


def lowpass(x, f, order=2):
    return signal.sosfilt(signal.butter(order, f, btype="low", fs=SR, output="sos"), x)


def highpass(x, f, order=2):
    return signal.sosfilt(signal.butter(order, f, btype="high", fs=SR, output="sos"), x)


def sweep_band(x, centers, q=6.0, block=512):
    """A band-pass whose centre moves (a vowel or a gust through a gap)."""
    out = np.zeros_like(x)
    zi = None
    for i in range(0, len(x), block):
        c = centers[min(i, len(centers) - 1)]
        bw = c / q
        sos = signal.butter(2, [max(c - bw / 2, 30), c + bw / 2], btype="band", fs=SR, output="sos")
        if zi is None:
            zi = np.zeros((sos.shape[0], 2))
        out[i:i + block], zi = signal.sosfilt(sos, x[i:i + block], zi=zi)
    return out


def reverb(x, seconds=2.8, wet=0.55, tone=3500, predelay=0.03, echoes=()):
    """A dark hall: decaying filtered noise, stereo, plus a few far echoes."""
    n = int(seconds * SR)
    tt = np.arange(n) / SR
    out = []
    for ch in range(2):
        ir = rng.standard_normal(n) * np.exp(-tt * 6.9 / seconds)
        ir = lowpass(ir, tone)
        ir[: int(predelay * SR)] = 0
        ir /= np.sqrt(np.sum(ir ** 2))
        y = signal.fftconvolve(x, ir)
        out.append(y)
    L = len(out[0])
    dry = np.zeros(L)
    dry[: len(x)] = x
    st = np.stack([dry * (1 - wet) + out[0] * wet, dry * (1 - wet) + out[1] * wet], axis=1)
    for delay, gain, pan in echoes:
        d = int(delay * SR)
        e = np.zeros(L)
        k = min(len(x), L - d)
        e[d:d + k] = x[:k]
        e = lowpass(e, 2200)
        st[:, 0] += e * gain * (1 - pan)
        st[:, 1] += e * gain * pan
    return st


def finish(st, peak_db=-10.0, tail_fade=0.4, longest=None):
    st = st - st.mean(axis=0)
    # trim trailing silence, fade the very end
    level = np.abs(st).max(axis=1)
    last = np.nonzero(level > 10 ** (-46 / 20) * level.max())[0][-1]
    st = st[: last + 1]
    if longest:   # a shut-down sound is waited for: keep it short, its echo fading early
        st = st[: int(longest * SR)]
        tail_fade = max(tail_fade, 0.7)
    f = int(tail_fade * SR)
    st[-f:] *= np.linspace(1, 0, f)[:, None] ** 2
    st *= 10 ** (peak_db / 20) / np.abs(st).max()
    return st


def voice(t, f0, vib=4.5, vib_depth=0.012, formants=((350, 1.0), (800, 0.35)), breath=0.25):
    """A soft hollow 'oo': a few harmonics shaped by formants, a little vibrato and breath."""
    ph = 2 * np.pi * np.cumsum(f0 * (1 + vib_depth * np.sin(2 * np.pi * vib * t))) / SR
    y = np.zeros_like(t)
    for k in range(1, 7):
        fk = np.mean(f0) * k
        g = sum(a * np.exp(-((fk - fc) / (fc * 0.45)) ** 2) for fc, a in formants)
        y += g * np.sin(k * ph) / k
    nz = sweep_band(rng.standard_normal(len(t)), np.full(len(t), formants[0][0]), q=3)
    return y + breath * nz / (np.abs(nz).max() + 1e-9) * np.abs(y).max()


def glide(t, f_start, f_peak, f_end, peak_at):
    """Pitch that rises to a peak and falls (smooth)."""
    x = t / t[-1]
    up = f_start + (f_peak - f_start) * np.sin(np.pi / 2 * np.clip(x / peak_at, 0, 1))
    down = f_peak + (f_end - f_peak) * np.sin(np.pi / 2 * np.clip((x - peak_at) / (1 - peak_at), 0, 1))
    return np.where(x < peak_at, up, down)


def wind(t, c0, c1, q=4.0):
    c = np.geomspace(c0, c1, len(t))
    return sweep_band(rng.standard_normal(len(t)), c, q=q)


def glass(t, freqs, detune=0.6, a=0.35, step=0.12):
    """Bowed-glass tones: slow swell, beating pairs, soft overtone."""
    y = np.zeros_like(t)
    for i, f in enumerate(freqs):
        delay = i * step
        tt = np.clip(t - delay, 0, None)
        d = int(delay * SR)
        e = np.zeros(len(t))
        e[d:] = env(len(t) - d, a, t[-1] - delay - a, 1.6)
        for d in (-detune, detune):
            y += e * (np.sin(2 * np.pi * (f + d) * tt) + 0.12 * np.sin(2 * np.pi * 2 * (f + d) * tt))
    return y


# ---------------------------------------------------------------- start sounds
def start_breath():
    """A: the ghost's 'oooh' — breathy voice that rises a little and sighs down, in a hall."""
    t = t_of(1.9)
    f0 = glide(t, 196, 233, 175, 0.35)                # G3 → B♭3 → F3
    y = voice(t, f0, formants=((330, 1.0), (750, 0.25)), breath=0.55) * env(len(t), 0.45, 1.45, 1.8)
    air = wind(t, 500, 900, q=3) * env(len(t), 0.6, 1.3, 2) * 0.35 * np.abs(y).max() / 0.3
    return finish(reverb(y + air * 0.3, 3.2, wet=0.6, tone=2600, echoes=((0.42, 0.18, 0.2), (0.81, 0.1, 0.8))))


def start_glass():
    """B: two glassy tones swelling in, like a wet finger on a glass rim, with a far echo."""
    t = t_of(2.2)
    y = glass(t, [440.0, 659.25], detune=0.7, a=0.55)  # A4 + E5
    y = lowpass(y, 3000)
    air = wind(t, 1800, 1200, q=2) * env(len(t), 0.5, 1.6, 2) * 0.06 * np.abs(y).max()
    return finish(reverb(y + air, 3.6, wet=0.65, tone=3200, echoes=((0.5, 0.2, 0.25), (1.0, 0.1, 0.75))))


def start_theremin():
    """C: a quiet theremin-like whistle that slides up and wavers, haunted-house soft."""
    t = t_of(1.8)
    f = glide(t, 392, 523.25, 466.16, 0.4)              # G4 → C5 → B♭4
    vib = 1 + 0.018 * np.sin(2 * np.pi * 5.2 * t) * np.clip(t / 0.6, 0, 1)
    ph = 2 * np.pi * np.cumsum(f * vib) / SR
    y = (np.sin(ph) + 0.08 * np.sin(2 * ph)) * env(len(t), 0.4, 1.4, 1.7)
    return finish(reverb(y, 3.0, wet=0.6, tone=3000, echoes=((0.38, 0.2, 0.15), (0.76, 0.12, 0.85))))


def start_door():
    """D: wind through a doorway — a gust that whistles faintly as it passes."""
    t = t_of(2.0)
    e = env(len(t), 0.7, 1.3, 1.6)
    gust = wind(t, 380, 1100, q=7) * e
    tone_f = glide(t, 600, 740, 560, 0.45)
    whistle = np.sin(2 * np.pi * np.cumsum(tone_f) / SR) * e ** 1.5 * 0.25 * np.abs(gust).max()
    low = np.sin(2 * np.pi * 98 * t) * e * 0.15 * np.abs(gust).max()
    return finish(reverb(gust + whistle + low, 2.8, wet=0.5, tone=2400))


# ------------------------------------------------------------ shut-down sounds
def end_breath():
    """A: the 'oooh' going the other way — a lower sigh that sinks away."""
    t = t_of(1.6)
    f0 = glide(t, 220, 228, 147, 0.15)                 # A3 → D3
    y = voice(t, f0, formants=((300, 1.0), (650, 0.2)), breath=0.6) * env(len(t), 0.25, 1.35, 2.2)
    return finish(reverb(y, 3.0, wet=0.62, tone=2200, echoes=((0.45, 0.15, 0.7),)), peak_db=-11)


def end_glass():
    """B: the glass tones in reverse order, falling a step, fading out."""
    t = t_of(1.8)
    y = lowpass(glass(t, [659.25, 392.0], detune=0.7, a=0.3, step=0.4), 2600)  # E5 → G4
    return finish(reverb(y, 3.4, wet=0.65, tone=2800, echoes=((0.5, 0.15, 0.75),)), peak_db=-11)


def end_theremin():
    """C: the whistle sliding down and away."""
    t = t_of(1.5)
    f = glide(t, 466.16, 480, 293.66, 0.12)            # B♭4 → D4
    ph = 2 * np.pi * np.cumsum(f * (1 + 0.015 * np.sin(2 * np.pi * 5 * t))) / SR
    y = np.sin(ph) * env(len(t), 0.2, 1.3, 1.3)
    return finish(reverb(y, 3.0, wet=0.62, tone=2600, echoes=((0.4, 0.15, 0.8),)), peak_db=-12, longest=2.6)


def end_door():
    """D: the door's draught drawing back out."""
    t = t_of(1.6)
    e = env(len(t), 0.3, 1.3, 2.2)
    gust = wind(t, 1000, 300, q=7) * e
    return finish(reverb(gust, 2.6, wet=0.5, tone=2200), peak_db=-11)


SOUNDS = {
    "A-ghost-breath": (start_breath, end_breath),
    "B-glass": (start_glass, end_glass),
    "C-theremin": (start_theremin, end_theremin),
    "D-doorway-wind": (start_door, end_door),
}

def write(path, x):
    wavfile.write(path, SR, (np.clip(x, -1, 1) * 32767).astype(np.int16))


if __name__ == "__main__":
    args = sys.argv[1:]
    every = "--all" in args
    args = [a for a in args if a != "--all"]
    out = args[0] if args else "out"
    os.makedirs(out, exist_ok=True)
    if not every:
        write(f"{out}/start.wav", start_theremin())
        write(f"{out}/shutdown.wav", end_theremin())
        sys.exit(0)
    for name, (s, e) in SOUNDS.items():
        for kind, fn in (("start", s), ("shutdown", e)):
            x = fn()
            write(f"{out}/{name}-{kind}.wav", x)
            print(f"{name}-{kind}: {len(x) / SR:.2f} s")
