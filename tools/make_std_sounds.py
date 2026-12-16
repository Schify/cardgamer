#!/usr/bin/env python3
"""Generates the small notification sounds of the built-in pack (packs/sfx/sounds/*.wav): 16 bit mono 22.05 kHz,
simple enveloped tones, so they are original and tiny.  Run from the project root:  python3 tools/make_std_sounds.py"""
import math, os, struct, wave

RATE = 22050
OUT = "packs/sfx/sounds"

def tone(freqs, dur, vol=0.45, decay=5.0, glide=0.0):
    n = int(RATE * dur)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, t / 0.005) * math.exp(-decay * t / dur)
        v = 0.0
        for f in freqs:
            v += math.sin(2 * math.pi * (f * (1 + glide * t / dur)) * t)
        out.append(vol * env * v / len(freqs))
    return out

def seq(*parts):
    r = []
    for p in parts:
        r += p
    return r

def noise_tick(dur=0.05):
    import random
    rnd = random.Random(3)
    n = int(RATE * dur)
    return [0.35 * (rnd.random() * 2 - 1) * math.exp(-40 * i / n) for i in range(n)]

SOUNDS = {
    "notify": seq(tone([880], 0.12), tone([1320], 0.2)),
    "your_turn": seq(tone([660], 0.1), tone([880], 0.1), tone([1100], 0.22)),
    "card": noise_tick(0.06),
    "deal": seq(noise_tick(0.04), [0.0] * 900, noise_tick(0.04)),
    "tick": tone([1500], 0.04, decay=8),
    "error": tone([200, 210], 0.25, vol=0.5, decay=3),
    "win": seq(tone([523], 0.12), tone([659], 0.12), tone([784], 0.12), tone([1046], 0.35)),
    "lose": seq(tone([392], 0.18), tone([330], 0.18), tone([262], 0.35)),
}

os.makedirs(OUT, exist_ok=True)
for name, samples in SOUNDS.items():
    with wave.open("%s/%s.wav" % (OUT, name), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in samples))
print("wrote", len(SOUNDS), "sounds to", OUT)
