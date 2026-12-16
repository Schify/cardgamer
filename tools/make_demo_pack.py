#!/usr/bin/env python3
"""Generates the artwork of games/demo_custom (24 creature cards, a back, a gem token and two boards) as SVG.
Run from the project root:  python3 tools/make_demo_pack.py
It is also an example of 'generating your own cards': any script that writes SVG/PNG files and a pack.json
produces a pack (see packs/README.md). Godot's SVG loader draws shapes but not <text>, so the cards show their
power as pips; a missing/unsupported image falls back to a labelled placeholder."""
import json, math, os, struct, wave

OUT = "games/demo_custom"
ELEMENTS = {  # name: (colour, dark colour, shape)
    "fire": ("#e8653a", "#7a2410", "tri"), "water": ("#3a8fe8", "#10407a", "drop"),
    "earth": ("#8a6a3a", "#3f2e12", "sq"), "air": ("#9fd8e8", "#2c6070", "ring"),
    "light": ("#f3d65a", "#8a6d10", "star"), "shadow": ("#7a52a8", "#2d1648", "moon")}
W, H = 300, 435

def shape(kind, cx, cy, r, fill):
    if kind == "tri":
        pts = [(cx, cy - r), (cx + r * .9, cy + r * .7), (cx - r * .9, cy + r * .7)]
        return '<polygon points="%s" fill="%s"/>' % (" ".join("%.1f,%.1f" % p for p in pts), fill)
    if kind == "drop":
        return '<path d="M%.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f A %.1f %.1f 0 1 1 %.1f %.1f C %.1f %.1f %.1f %.1f %.1f %.1f Z" fill="%s"/>' % (
            cx, cy - r, cx + r * .2, cy - r * .5, cx + r, cy - r * .1, cx + r * .9, cy + r * .3, r, r, cx - r * .9, cy + r * .3,
            cx - r, cy - r * .1, cx - r * .2, cy - r * .5, cx, cy - r, fill)
    if kind == "sq":
        return '<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="6" fill="%s"/>' % (cx - r * .8, cy - r * .8, r * 1.6, r * 1.6, fill)
    if kind == "ring":
        return '<circle cx="%.1f" cy="%.1f" r="%.1f" fill="none" stroke="%s" stroke-width="%.1f"/>' % (cx, cy, r * .75, fill, r * .3)
    if kind == "star":
        pts = []
        for i in range(10):
            a = -math.pi / 2 + i * math.pi / 5
            rr = r if i % 2 == 0 else r * .45
            pts.append((cx + rr * math.cos(a), cy + rr * math.sin(a)))
        return '<polygon points="%s" fill="%s"/>' % (" ".join("%.1f,%.1f" % p for p in pts), fill)
    return '<circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s"/><circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s"/>' % (cx, cy, r * .85, fill, cx + r * .4, cy - r * .1, r * .7, "#2d1648")

def face(el, power):
    c, d, kind = ELEMENTS[el]
    s = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % (W, H, W, H),
         '<rect x="4" y="4" width="%d" height="%d" rx="22" fill="#fbf6ea" stroke="%s" stroke-width="8"/>' % (W - 8, H - 8, d),
         '<rect x="22" y="22" width="%d" height="%d" rx="14" fill="%s"/>' % (W - 44, 250, c),
         shape(kind, W / 2, 147, 78, "#fbf6ea")]
    for i in range(power):          # the power as pips along the bottom
        s.append('<circle cx="%.1f" cy="368" r="20" fill="%s" stroke="%s" stroke-width="4"/>' % (W / 2 + (i - (power - 1) / 2) * 52, c, d))
    s.append("</svg>")
    return "\n".join(s)

def back():
    s = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % (W, H, W, H),
         '<rect x="4" y="4" width="%d" height="%d" rx="22" fill="#1d2b53" stroke="#fbf6ea" stroke-width="8"/>' % (W - 8, H - 8)]
    for i in range(7):
        for j in range(10):
            s.append('<circle cx="%d" cy="%d" r="9" fill="#2f4a8f"/>' % (40 + i * 36.7, 50 + j * 37.5))
    s.append('<circle cx="150" cy="217" r="52" fill="#fbf6ea"/><circle cx="150" cy="217" r="38" fill="#1d2b53"/>')
    s.append("</svg>")
    return "\n".join(s)

def gem():
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">'
            '<polygon points="64,8 116,52 64,120 12,52" fill="#4fd1c5" stroke="#0b5e57" stroke-width="6"/>'
            '<polygon points="64,8 90,52 64,120 38,52" fill="#8af0e6"/></svg>')

def board(w, h, spots):
    s = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % (w, h, w, h),
         '<rect width="%d" height="%d" fill="#17402a"/>' % (w, h),
         '<rect x="12" y="12" width="%d" height="%d" rx="40" fill="none" stroke="#c9a14a" stroke-width="10"/>' % (w - 24, h - 24)]
    for name, (x, y) in spots.items():
        rx, ry = (min(w, h) * (.26 if name == "arena" else .09),) * 2
        if name == "arena":
            s.append('<ellipse cx="%d" cy="%d" rx="%d" ry="%d" fill="#1f5a3a" stroke="#c9a14a" stroke-width="6" stroke-dasharray="24 16"/>' % (x * w, y * h, rx * 1.3, ry))
        else:
            s.append('<rect x="%d" y="%d" width="%d" height="%d" rx="18" fill="#1f5a3a" stroke="#c9a14a" stroke-width="6"/>' % (x * w - rx * .8, y * h - rx * 1.1, rx * 1.6, rx * 2.2))
    s.append("</svg>")
    return "\n".join(s)

def gem_sound(path):    # a little two-note chime: packs can bring sounds too
    rate, out = 22050, []
    for f, d in ((1175, 0.09), (1568, 0.25)):
        for i in range(int(rate * d)):
            t = i / rate
            out.append(0.4 * math.sin(2 * math.pi * f * t) * min(1, t / 0.004) * math.exp(-6 * t / d))
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<h", int(v * 32767)) for v in out))

def main():
    os.makedirs(OUT + "/art", exist_ok=True)
    faces = {}
    for el in ELEMENTS:
        for p in range(1, 5):
            rel = "art/%s_%d.svg" % (el, p)
            open("%s/%s" % (OUT, rel), "w").write(face(el, p))
            faces["%s_%d" % (el, p)] = rel
    os.makedirs(OUT + "/sounds", exist_ok=True)
    gem_sound(OUT + "/sounds/gem.wav")
    open(OUT + "/art/back.svg", "w").write(back())
    open(OUT + "/art/gem.svg", "w").write(gem())
    spots_d = {"deck": (0.16, 0.5), "arena": (0.56, 0.5)}
    spots_m = {"deck": (0.5, 0.2), "arena": (0.5, 0.5)}
    open(OUT + "/art/board.svg", "w").write(board(1600, 900, spots_d))
    open(OUT + "/art/board_m.svg", "w").write(board(900, 1600, spots_m))
    pack = {"id": "demo-creatures", "version": 1, "name": "Creature Duel", "license": "CC0, generated by tools/make_demo_pack.py",
            "sets": {"creatures": {"faces": faces, "backs": {"main": "art/back.svg"}, "back": "art/back.svg"},
                     "tokens": {"scale": 0.35, "faces": {"gem": "art/gem.svg"}}},
            "sounds": {"gem": "sounds/gem.wav"},
            "boards": {"arena": {"image": "art/board.svg", "mobile": "art/board_m.svg",
                                  "spots": {k: list(v) for k, v in spots_d.items()},
                                  "spots_mobile": {k: list(v) for k, v in spots_m.items()}}}}
    json.dump(pack, open(OUT + "/pack.json", "w"), indent=1)
    print("wrote %d faces, back, gem, 2 boards and pack.json to %s" % (len(faces), OUT))

if __name__ == "__main__":
    main()
