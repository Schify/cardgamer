#!/usr/bin/env python3
"""Card pack tool (no Godot needed).
    python3 tools/pack.py check  <folder|file.cgpack>     validate pack.json and print the content hash
    python3 tools/pack.py build  <folder> [out.cgpack]    validate, then zip the allowed files
The content hash is the same one the game computes (see packs/README.md), so it can be compared with the
hash a host announces."""
import hashlib, json, re, sys, zipfile, os

EXT = {".png", ".jpg", ".jpeg", ".webp", ".svg", ".wav", ".ogg", ".mp3"}
SND = {".wav", ".ogg", ".mp3"}
ID_RE = re.compile(r"^[a-z0-9][a-z0-9_\-]{0,47}$")

def safe(p):
    return isinstance(p, str) and p and not p.startswith("/") and ".." not in p.split("/") and "\\" not in p and ":" not in p \
        and os.path.splitext(p)[1].lower() in EXT

def validate(m):
    errs = []
    if not isinstance(m, dict) or not ID_RE.match(str(m.get("id", ""))):
        return ["id must match " + ID_RE.pattern]
    for sn, p in (m.get("sounds") or {}).items():
        if not re.match(r"^[A-Za-z0-9_\-/.]{1,64}$", sn) or not safe(p) or os.path.splitext(p)[1].lower() not in SND:
            errs.append("sound %s: bad name or path" % sn)
    for sn, s in (m.get("sets") or {}).items():
        sc = s.get("scale", 1)
        if not isinstance(sc, (int, float)) or not 0.05 <= sc <= 4:
            errs.append("set %s: scale must be 0.05..4" % sn)
        for k, p in (s.get("faces") or {}).items():
            if not safe(p): errs.append("set %s: bad face path for %s" % (sn, k))
        for k, p in (s.get("backs") or {}).items():
            if not safe(p): errs.append("set %s: bad back path for %s" % (sn, k))
        if s.get("back") and not safe(s["back"]): errs.append("set %s: bad back" % sn)
    for bn, b in (m.get("boards") or {}).items():
        for k in ("image", "mobile", "desktop"):
            if k in b and not safe(b[k]): errs.append("board %s: bad %s" % (bn, k))
        for k in ("spots", "spots_mobile", "spots_desktop"):
            for sp, xy in (b.get(k) or {}).items():
                if not (isinstance(xy, list) and len(xy) == 2 and all(isinstance(v, (int, float)) and 0 <= v <= 1 for v in xy)):
                    errs.append("board %s: spot %s must be [x, y] in 0..1" % (bn, sp))
    return errs

def collect(src):
    files = {}
    if os.path.isdir(src):
        for root, _, names in os.walk(src):
            for n in names:
                full = os.path.join(root, n)
                rel = os.path.relpath(full, src).replace(os.sep, "/")
                if rel == "pack.json" or os.path.splitext(rel)[1].lower() in EXT:
                    files[rel] = open(full, "rb").read()
    else:
        with zipfile.ZipFile(src) as z:
            for n in z.namelist():
                if n == "pack.json" or os.path.splitext(n)[1].lower() in EXT:
                    files[n] = z.read(n)
    return files

def content_hash(files):
    h = hashlib.sha256()
    for rel in sorted(files):
        h.update(rel.encode() + b"\0" + hashlib.sha256(files[rel]).hexdigest().encode() + b"\n")
    return h.hexdigest()

def main(argv):
    if len(argv) < 3 or argv[1] not in ("check", "build"):
        sys.exit(__doc__)
    files = collect(argv[2])
    if "pack.json" not in files:
        sys.exit("no pack.json")
    m = json.loads(files["pack.json"])
    errs = validate(m)
    for p in (m.get("sounds") or {}).values():
        if p not in files: errs.append("missing file %s" % p)
    for sec in ("sets",):
        for sn, s in (m.get(sec) or {}).items():
            for p in list((s.get("faces") or {}).values()) + list((s.get("backs") or {}).values()):
                if p not in files and not m.get("root"): errs.append("missing file %s" % p)
    if errs:
        sys.exit("invalid pack:\n  " + "\n  ".join(errs))
    print("pack %s v%s: %d files, hash %s" % (m["id"], m.get("version", 1), len(files), content_hash(files)))
    if argv[1] == "build":
        out = argv[3] if len(argv) > 3 else m["id"] + ".cgpack"
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            for rel in sorted(files): z.writestr(rel, files[rel])
        print("wrote", out)

main(sys.argv)
