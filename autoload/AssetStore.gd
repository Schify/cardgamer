extends Node
# Card, token and board artwork, loaded from "asset packs" (autoload "AssetStore"). See packs/README.md.
#
# A pack is a folder or a .cgpack (zip) with a pack.json. It provides *sets* of faces (and backs) for cards,
# and boards. The standard 52-card deck is the set "std"; any pack that provides "std" is a skin the player may
# choose. Custom games ship packs with their own sets ("innovation", ...). Faces are PNG / JPG / WebP / SVG.
#
# Where packs come from, in lookup order of preference:
#   res://packs/<id>/        built in (the default "std" skin)
#   res://games/<id>/ and user://mods/<id>/   a mod folder that also contains pack.json
#   user://packs/*.cgpack    imported by the player
#   user://cache/*.cgpack    received from the host during a match (content-addressed)
#
# Everything is read from memory (zip entries, bytes): nothing is ever extracted to disk or executed.

signal changed                              # a pack appeared/was removed or the skin changed: redraw faces
signal progress(pack_id: String, got: int, total: int)

const BUILTIN_DIR := "res://packs"
const MOD_DIRS := ["res://games", "user://mods"]
const USER_DIR := "user://packs"
const CACHE_DIR := "user://cache"
const SETTINGS := "user://assets.cfg"
const MAX_PACK_BYTES := 32 * 1024 * 1024      # compressed size of a .cgpack we accept
const MAX_UNPACKED_BYTES := 96 * 1024 * 1024
const MAX_FILE_BYTES := 8 * 1024 * 1024
const MAX_FILES := 2000
const MAX_PX := 4096
const IMG_EXT := ["png", "jpg", "jpeg", "webp", "svg"]
const SND_EXT := ["wav", "ogg", "mp3"]
const MAX_SOUND_BYTES := 2 * 1024 * 1024
const MAX_SOUND_SECONDS := 15.0
const ID_RE := "^[a-z0-9][a-z0-9_\\-]{0,47}$"
const STD_BACK_FALLBACK_H := 726

var ref_height := STD_BACK_FALLBACK_H       # pixel height every card face is normalised to
var packs := {}                             # id -> {manifest, kind ("dir"|"zip"), path, builtin, received, hash}
var skin := {}                              # set -> pack id the player prefers for faces
var skin_back := {}                         # set -> pack id the player prefers for backs
var required: Array = []                    # pack ids of the running match, highest priority first
var _tex := {}                              # cache key -> Texture2D
var _snd := {}                              # sound name -> AudioStream (or null)
var _snd_re := RegEx.new()
var _zips := {}                             # pack id -> ZIPReader
var _re := RegEx.new()

func _ready() -> void:
	_re.compile(ID_RE)
	_snd_re.compile("^[A-Za-z0-9_\\-/.]+$")
	var back := load("res://texture/cards/back.png") as Texture2D
	if back != null:
		ref_height = back.get_height()
	_load_settings()
	scan()

# ------------------------------------------------------------------ registry
func scan() -> void:
	packs.clear()
	_zips.clear()
	_tex.clear()
	_snd.clear()
	_scan_dir(BUILTIN_DIR, true)
	for base in MOD_DIRS:
		_scan_dir(base, base.begins_with("res://"))
	_scan_zips(USER_DIR, false)
	_scan_zips(CACHE_DIR, true)
	changed.emit()

func _scan_dir(base: String, builtin: bool) -> void:
	var d := DirAccess.open(base)
	if d == null:
		return
	for sub in d.get_directories():
		var dir := "%s/%s" % [base, sub]
		if FileAccess.file_exists(dir + "/pack.json"):
			register_dir(dir, builtin)

func _scan_zips(base: String, received: bool) -> void:
	var d := DirAccess.open(base)
	if d == null:
		return
	for f in d.get_files():
		if f.ends_with(".cgpack"):
			register_zip("%s/%s" % [base, f], received)

func _read_manifest_text(text: String) -> Dictionary:
	var j := JSON.new()
	if j.parse(text) != OK:
		return {}
	return j.data if j.data is Dictionary else {}

func register_dir(dir: String, builtin: bool) -> Dictionary:
	var m := _read_manifest_text(FileAccess.get_file_as_string(dir + "/pack.json"))
	var errs := validate_manifest(m)
	if not errs.is_empty():
		push_warning("pack %s ignored: %s" % [dir, "; ".join(errs)])
		return {"ok": false, "errors": errs}
	var root := dir
	if builtin and str(m.get("root", "")).begins_with("res://"):
		root = str(m.root)       # the stock deck keeps its PNGs where they always were
	return _add({"manifest": m, "kind": "dir", "path": root, "builtin": builtin, "received": false, "hash": ""})

func register_zip(path: String, received: bool) -> Dictionary:
	var z := ZIPReader.new()
	if z.open(path) != OK:
		return {"ok": false, "errors": ["cannot open the zip"]}
	var errs: Array = []
	var files := z.get_files()
	if files.size() > MAX_FILES + 1:
		errs.append("too many files")
	for f in files:
		if not _safe_entry(str(f)):
			errs.append("unsafe entry name '%s'" % f)
	if not files.has("pack.json"):
		errs.append("no pack.json")
	var m := {}
	if errs.is_empty():
		m = _read_manifest_text(z.read_file("pack.json").get_string_from_utf8())
		errs = validate_manifest(m)
	z.close()
	if not errs.is_empty():
		return {"ok": false, "errors": errs}
	return _add({"manifest": m, "kind": "zip", "path": path, "builtin": false, "received": received, "hash": ""})

func _add(p: Dictionary) -> Dictionary:
	var id := str(p.manifest.id)
	var old = packs.get(id)
	if old != null:
		# an installed pack of the same id: the higher version wins, a built-in one wins ties
		var nv := int(p.manifest.version)
		var ov := int(old.manifest.version)
		if nv < ov or (nv == ov and (old.builtin or not p.builtin)):
			return {"ok": true, "id": id, "kept_existing": true}
		_zips.erase(id)
		_drop_cache_of(id)
	packs[id] = p
	return {"ok": true, "id": id}

func _drop_cache_of(id: String) -> void:
	_snd.clear()
	for k in _tex.keys():
		if str(k).begins_with(id + "|"):
			_tex.erase(k)

# ------------------------------------------------------------------ manifest validation
static func _ext(path: String) -> String:
	return path.get_extension().to_lower()

static func _safe_entry(name: String) -> bool:
	return name != "" and name.length() <= 200 and not name.begins_with("/") and not name.contains("..") \
		and not name.contains("\\") and not name.contains(":") and not name.contains("\u0000")

static func _safe_sound_path(p) -> bool:
	return p is String and _safe_entry(p) and SND_EXT.has(_ext(p))

static func _content_ext(path: String) -> bool:     # files that belong to a pack's content (hash, transfer)
	var e := _ext(path)
	return IMG_EXT.has(e) or SND_EXT.has(e)

static func _safe_image_path(p) -> bool:
	return p is String and _safe_entry(p) and IMG_EXT.has(_ext(p))

func validate_manifest(m: Dictionary) -> Array:
	var errs: Array = []
	if m.is_empty():
		return ["pack.json is missing or not a JSON object"]
	if not (m.get("id") is String and _re.search(m.id) != null):
		errs.append("id must be lowercase letters, digits, '-' or '_' (max 48)")
	if not (m.get("version") is float or m.get("version") is int) or int(m.get("version", 0)) < 1:
		errs.append("version must be a whole number >= 1")
	if m.has("name") and not (m.name is String and m.name.length() <= 80):
		errs.append("name must be text of at most 80 characters")
	var sounds = m.get("sounds", {})
	if not sounds is Dictionary:
		errs.append("sounds must be an object")
	else:
		for sn in sounds:
			if not (str(sn).length() <= 64 and _snd_re.search(str(sn)) != null):
				errs.append("sound name '%s' must be letters, digits, _ - / ." % sn)
			elif not _safe_sound_path(sounds[sn]):
				errs.append("sound '%s': path must be a relative .wav, .ogg or .mp3 file" % sn)
	var sets = m.get("sets", {})
	if not sets is Dictionary:
		return errs + ["sets must be an object"]
	for sn in sets:
		if _re.search(str(sn)) == null:
			errs.append("set name '%s' is not allowed" % sn)
			continue
		var s = sets[sn]
		if not s is Dictionary:
			errs.append("set '%s' must be an object" % sn)
			continue
		var sc = s.get("scale", 1.0)
		if not (sc is float or sc is int) or float(sc) < 0.05 or float(sc) > 4.0:
			errs.append("set '%s': scale must be between 0.05 and 4" % sn)
		var faces = s.get("faces", {})
		if not faces is Dictionary or faces.size() > 5000:
			errs.append("set '%s': faces must be an object with at most 5000 entries" % sn)
		else:
			for k in faces:
				if str(k).length() > 96 or not _safe_image_path(faces[k]):
					errs.append("set '%s': bad face '%s'" % [sn, str(k).left(40)])
					break
		var backs = s.get("backs", {})
		if not backs is Dictionary:
			errs.append("set '%s': backs must be an object" % sn)
		else:
			for k in backs:
				if not _safe_image_path(backs[k]):
					errs.append("set '%s': bad back '%s'" % [sn, str(k).left(40)])
					break
		if s.has("back") and not _safe_image_path(s.back):
			errs.append("set '%s': bad back image" % sn)
		if s.has("pattern"):
			var pt = s.pattern
			if not (pt is String and pt.length() <= 200 and not pt.contains("..") and not pt.begins_with("/") \
					and IMG_EXT.has(_ext(pt.replace("{suffix}", "").replace("{", "").replace("}", "")))):
				errs.append("set '%s': bad pattern" % sn)
	var boards = m.get("boards", {})
	if not boards is Dictionary:
		errs.append("boards must be an object")
	else:
		for bn in boards:
			var b = boards[bn]
			if not (b is Dictionary and _safe_image_path(b.get("image"))):
				errs.append("board '%s' needs an image" % bn)
				continue
			for v in ["desktop", "mobile"]:
				if b.has(v) and not _safe_image_path(b[v]):
					errs.append("board '%s': bad %s image" % [bn, v])
			for key in ["spots", "spots_desktop", "spots_mobile"]:
				var spots = b.get(key, {})
				if not spots is Dictionary:
					errs.append("board '%s': %s must be an object" % [bn, key])
					continue
				for sp in spots:
					var xy = spots[sp]
					if not (xy is Array and xy.size() == 2 and (xy[0] is float or xy[0] is int) and (xy[1] is float or xy[1] is int)
							and float(xy[0]) >= 0.0 and float(xy[0]) <= 1.0 and float(xy[1]) >= 0.0 and float(xy[1]) <= 1.0):
						errs.append("board '%s': spot '%s' must be [x, y] between 0 and 1" % [bn, sp])
	return errs

# ------------------------------------------------------------------ reading pack files
func _zip_of(p: Dictionary) -> ZIPReader:
	var id := str(p.manifest.id)
	var z: ZIPReader = _zips.get(id)
	if z == null:
		z = ZIPReader.new()
		if z.open(p.path) != OK:
			return null
		_zips[id] = z
	return z

func read_file(p: Dictionary, rel: String) -> PackedByteArray:
	if not _safe_entry(rel):
		return PackedByteArray()
	var b := PackedByteArray()
	if p.kind == "zip":
		var z := _zip_of(p)
		if z != null and z.file_exists(rel):
			b = z.read_file(rel)
	else:
		var path := "%s/%s" % [p.path, rel]
		if FileAccess.file_exists(path):
			b = FileAccess.get_file_as_bytes(path)
	return b if b.size() <= MAX_FILE_BYTES else PackedByteArray()

# every file of a pack that belongs to its content (images + pack.json), relative paths, sorted
func list_files(p: Dictionary) -> Array:
	var out: Array = []
	if p.kind == "zip":
		var z := _zip_of(p)
		if z != null:
			for f in z.get_files():
				if _safe_entry(str(f)) and (f == "pack.json" or _content_ext(str(f))):
					out.append(str(f))
	else:
		_walk(p.path, "", out)
	out.sort()
	return out

func _walk(base: String, rel: String, out: Array) -> void:
	var d := DirAccess.open(base + ("/" + rel if rel != "" else ""))
	if d == null:
		return
	for f in d.get_files():
		var r := f if rel == "" else rel + "/" + f
		if f == "pack.json" and rel == "" or _content_ext(f):
			out.append(r)
	for sub in d.get_directories():
		if out.size() > MAX_FILES:
			return
		_walk(base, sub if rel == "" else rel + "/" + sub, out)

# Hash of what a pack contains, independent of how it is stored (folder or zip, zip timestamps...).
func content_hash(p: Dictionary) -> String:
	if p.hash != "":
		return p.hash
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	var total := 0
	for rel in list_files(p):
		var b := read_file(p, rel)
		total += b.size()
		if total > MAX_UNPACKED_BYTES:
			return ""
		# GDScript strings cannot hold a NUL, so the separator is appended as a byte
		var line: PackedByteArray = rel.to_utf8_buffer()
		line.append(0)
		line.append_array(_sha(b).to_utf8_buffer())
		line.append(10)
		ctx.update(line)
	p.hash = ctx.finish().hex_encode()
	return p.hash

func _sha(b: PackedByteArray) -> String:
	var c := HashingContext.new()
	c.start(HashingContext.HASH_SHA256)
	c.update(b)
	return c.finish().hex_encode()

# ------------------------------------------------------------------ faces, backs, boards
static func ident_key(ident: Dictionary) -> Array:
	if ident.has("set"):
		return [str(ident.set), str(ident.get("id", ""))]
	return ["std", "%s:%d" % [str(ident.get("suit", "")), int(ident.get("rank", 0))]]

func _candidates(set_name: String, back: bool) -> Array:
	var order: Array = []
	var pref = (skin_back if back else skin).get(set_name)
	if pref != null:
		order.append(pref)
	for id in required:
		order.append(id)
	var rest: Array = packs.keys()
	rest.sort_custom(func(a, b):
		if packs[a].builtin != packs[b].builtin:
			return packs[a].builtin
		return a < b)
	order.append_array(rest)
	var seen := {}
	var out: Array = []
	for id in order:
		if packs.has(id) and not seen.has(id):
			seen[id] = true
			out.append(packs[id])
	return out

# ---------------------------------------------------------------- sounds
# A sound by name ("notify", "your_turn", ...): the first installed pack that provides it, required packs first.
# Returns null when nobody has it (callers just stay silent).
func sound(name: String) -> AudioStream:
	if _snd.has(name):
		return _snd[name]
	var st: AudioStream = null
	for p in _candidates("", false):
		var rel := str((p.manifest.get("sounds", {}) as Dictionary).get(name, ""))
		if rel != "":
			st = decode_sound(read_file(p, rel), _ext(rel))
			if st != null:
				break
	_snd[name] = st
	return st

func has_sound(name: String) -> bool:
	return sound(name) != null

# bytes -> stream. Size and length are capped; garbage gives null, never an error.
static func decode_sound(b: PackedByteArray, ext: String) -> AudioStream:
	if b.size() < 16 or b.size() > MAX_SOUND_BYTES:
		return null
	var st: AudioStream = null
	match ext:
		"wav": st = _decode_wav(b)
		"ogg":
			if b.slice(0, 4).get_string_from_ascii() != "OggS":
				return null                 # the decoders print errors on junk; check the magic first
			st = AudioStreamOggVorbis.load_from_buffer(b)
		"mp3":
			if not (b.slice(0, 3).get_string_from_ascii() == "ID3" or (b[0] == 0xFF and (b[1] & 0xE0) == 0xE0)):
				return null
			var m := AudioStreamMP3.new()
			m.data = b
			st = m
	if st == null or st.get_length() <= 0.0 or st.get_length() > MAX_SOUND_SECONDS:
		return null
	return st

# Minimal RIFF/WAVE reader: PCM, 8 or 16 bit, mono or stereo (what a notification needs).
static func _decode_wav(b: PackedByteArray) -> AudioStreamWAV:
	if b.size() < 44 or b.slice(0, 4).get_string_from_ascii() != "RIFF" or b.slice(8, 12).get_string_from_ascii() != "WAVE":
		return null
	var pos := 12
	var chans := 0
	var rate := 0
	var bits := 0
	var data := PackedByteArray()
	while pos + 8 <= b.size():
		var id := b.slice(pos, pos + 4).get_string_from_ascii()
		var n := b.decode_u32(pos + 4)
		var body := pos + 8
		if id == "fmt " and n >= 16 and body + 16 <= b.size():
			if b.decode_u16(body) != 1:
				return null           # PCM only
			chans = b.decode_u16(body + 2)
			rate = b.decode_u32(body + 4)
			bits = b.decode_u16(body + 14)
		elif id == "data":
			data = b.slice(body, mini(body + n, b.size()))
			break
		pos = body + n + (n & 1)
	if (chans != 1 and chans != 2) or rate < 8000 or rate > 48000 or (bits != 8 and bits != 16) or data.is_empty():
		return null
	var w := AudioStreamWAV.new()
	w.mix_rate = rate
	w.stereo = chans == 2
	if bits == 16:
		w.format = AudioStreamWAV.FORMAT_16_BITS
		data.resize(data.size() - data.size() % (2 * chans))
	else:
		w.format = AudioStreamWAV.FORMAT_8_BITS          # WAV stores 8 bit unsigned, Godot signed
		for i in data.size():
			data[i] = (data[i] - 128) & 255
	w.data = data
	return w

func _face_rel(p: Dictionary, set_name: String, key: String) -> String:
	var s = (p.manifest.get("sets", {}) as Dictionary).get(set_name)
	if not s is Dictionary:
		return ""
	var faces: Dictionary = s.get("faces", {})
	if faces.has(key):
		return str(faces[key])
	var pt := str(s.get("pattern", ""))
	if pt == "":
		return ""
	var rank_name := key
	var suit := ""
	var rank := 0
	if set_name == "std" and key.contains(":"):
		var parts := key.split(":")
		suit = parts[0]
		rank = int(parts[1])
		rank_name = str((s.get("rank_names", {}) as Dictionary).get(str(rank), str(rank)))
	var suffix := str((s.get("suffix", {}) as Dictionary).get(str(rank), ""))
	var rel := pt.replace("{suit}", suit).replace("{rank}", str(rank)).replace("{rankname}", rank_name) \
		.replace("{suffix}", suffix).replace("{id}", key)
	return rel if _safe_entry(rel) else ""

func _back_rel(p: Dictionary, set_name: String, key: String) -> String:
	var s = (p.manifest.get("sets", {}) as Dictionary).get(set_name)
	if not s is Dictionary:
		return ""
	if key != "" and (s.get("backs", {}) as Dictionary).has(key):
		return str(s.backs[key])
	if key == "" and s.has("back"):
		return str(s.back)
	return ""

func has_face(set_name: String, key: String) -> bool:
	for p in _candidates(set_name, false):
		if _face_rel(p, set_name, key) != "":
			return true
	return false

# The texture of a face, or null when no installed pack provides it (the card then shows a text placeholder).
func face(set_name: String, key: String) -> Texture2D:
	var ck := "face|%s|%s|%s" % [set_name, key, skin.get(set_name, "")]
	if _tex.has(ck):
		return _tex[ck]
	for p in _candidates(set_name, false):
		var rel := _face_rel(p, set_name, key)
		if rel != "":
			var t := _load(p, rel, _set_scale(p, set_name))
			if t != null:
				_tex[ck] = t
				return t
	return null

# back_ref: "" (the set's default back), "key" (a back of card_set) or "set:key"
func back(back_ref: String, card_set := "std") -> Texture2D:
	var set_name := card_set
	var key := back_ref
	if back_ref.contains(":"):
		set_name = back_ref.get_slice(":", 0)
		key = back_ref.get_slice(":", 1)
	var ck := "back|%s|%s|%s" % [set_name, key, skin_back.get(set_name, "")]
	if _tex.has(ck):
		return _tex[ck]
	for p in _candidates(set_name, true):
		var rel := _back_rel(p, set_name, key)
		if rel != "":
			var t := _load(p, rel, _set_scale(p, set_name))
			if t != null:
				_tex[ck] = t
				return t
	if set_name != "std" or key != "":
		return back("", "std")          # nothing found: the standard back is better than a hole
	return null

func _set_scale(p: Dictionary, set_name: String) -> float:
	var s = (p.manifest.get("sets", {}) as Dictionary).get(set_name, {})
	return float(s.get("scale", 1.0)) if s is Dictionary else 1.0

# Textures keep pixel sizes consistent: every card face is scaled to ref_height * set scale, so a
# 4000 px scan and a 300 px icon sheet end up the same size on the table.
func _load(p: Dictionary, rel: String, scale: float) -> Texture2D:
	var ck := "%s|%s" % [p.manifest.id, rel]
	if _tex.has(ck):
		return _tex[ck]
	var target_h := maxi(8, int(round(float(ref_height) * scale)))
	var tex: Texture2D = null
	if str(p.path).begins_with("res://") and p.kind == "dir":
		var rpath := "%s/%s" % [p.path, rel]
		var res := (load(rpath) as Texture2D) if ResourceLoader.exists(rpath) else null
		if res != null:
			tex = _normalise_res(res, target_h, scale)
	else:
		tex = _from_bytes(read_file(p, rel), _ext(rel), target_h)
	if tex != null:
		_tex[ck] = tex
	return tex

func _normalise_res(t: Texture2D, target_h: int, scale: float) -> Texture2D:
	if t.get_height() == target_h or (scale == 1.0 and t.get_height() == ref_height):
		return t
	var img := t.get_image()
	if img == null or img.is_compressed():
		return t
	return _finish(img, target_h)

static func png_size(b: PackedByteArray) -> Vector2i:
	# PNG header: 8 byte signature, then the IHDR chunk with big-endian width and height at 16 and 20
	if b.size() < 24 or b[1] != 0x50 or b[2] != 0x4E or b[3] != 0x47:
		return Vector2i.ZERO
	return Vector2i((b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19], (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23])

func _from_bytes(b: PackedByteArray, ext: String, target_h: int) -> Texture2D:
	if b.is_empty():
		return null
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	match ext:
		"png":
			var sz := png_size(b)
			if sz.x <= 0 or sz.x > MAX_PX or sz.y > MAX_PX:     # refuse decompression bombs before decoding
				return null
			err = img.load_png_from_buffer(b)
		"jpg", "jpeg":
			err = img.load_jpg_from_buffer(b)
		"webp":
			err = img.load_webp_from_buffer(b)
		"svg":
			err = img.load_svg_from_buffer(b, 1.0)
			if err == OK and img.get_height() > 0 and img.get_height() != target_h:
				# rasterise again at the size we need: vector art stays sharp at any scale
				var f := minf(float(target_h) / float(img.get_height()), float(MAX_PX) / float(maxi(img.get_width(), 1)))
				err = img.load_svg_from_buffer(b, clampf(f, 0.05, 16.0))
	if err != OK or img.is_empty() or img.get_width() > MAX_PX or img.get_height() > MAX_PX:
		return null
	return _finish(img, target_h)

func _finish(img: Image, target_h: int) -> Texture2D:
	if img.get_height() != target_h and target_h > 0:
		var w := maxi(1, int(round(float(img.get_width()) * float(target_h) / float(img.get_height()))))
		img.resize(w, target_h, Image.INTERPOLATE_LANCZOS)
	if not img.has_mipmaps():
		img.generate_mipmaps()           # always: a face that needed no resize must filter as smoothly when drawn slanted
	return ImageTexture.create_from_image(img)

# Plain coloured card used while an image is missing; the card draws its id as text on top.
func placeholder(set_name: String, portrait := true) -> Texture2D:
	var ck := "ph|%s|%s" % [set_name, portrait]
	if _tex.has(ck):
		return _tex[ck]
	var h := ref_height
	var w := int(round(float(h) * (0.69 if portrait else 1.45)))
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var hue := float(abs(set_name.hash()) % 360) / 360.0
	img.fill(Color.from_hsv(hue, 0.25, 0.92))
	for i in range(0, 6):                                   # a simple border
		img.fill_rect(Rect2i(i, i, w - 2 * i, 1), Color(0.15, 0.15, 0.2))
		img.fill_rect(Rect2i(i, h - 1 - i, w - 2 * i, 1), Color(0.15, 0.15, 0.2))
		img.fill_rect(Rect2i(i, i, 1, h - 2 * i), Color(0.15, 0.15, 0.2))
		img.fill_rect(Rect2i(w - 1 - i, i, 1, h - 2 * i), Color(0.15, 0.15, 0.2))
	img.generate_mipmaps()
	var t := ImageTexture.create_from_image(img)
	_tex[ck] = t
	return t

# boards: ref is "board" or "pack/board"; variant "desktop" | "mobile" picks an alternative image if the pack has one
func board(ref: String, variant := "desktop") -> Dictionary:
	var pid := ""
	var bn := ref
	if ref.contains("/"):
		pid = ref.get_slice("/", 0)
		bn = ref.get_slice("/", 1)
	var order: Array = [packs[pid]] if packs.has(pid) else _candidates("", false)
	for p in order:
		var b = (p.manifest.get("boards", {}) as Dictionary).get(bn)
		if b is Dictionary:
			var rel := str(b.get(variant, b.image))
			var ck := "board|%s|%s|%s" % [p.manifest.id, bn, rel]
			var tex: Texture2D = _tex.get(ck)
			if tex == null:
				var bytes := read_file(p, rel) if not (str(p.path).begins_with("res://") and p.kind == "dir") else PackedByteArray()
				if str(p.path).begins_with("res://") and p.kind == "dir":
					var rp := "%s/%s" % [p.path, rel]
					tex = (load(rp) as Texture2D) if ResourceLoader.exists(rp) else null
				else:
					tex = _from_bytes(bytes, _ext(rel), 0)
				if tex != null:
					_tex[ck] = tex
			if tex != null:
				return {"texture": tex, "spots": b.get("spots_" + variant, b.get("spots", {})), "pack": str(p.manifest.id)}
	return {}

# ------------------------------------------------------------------ skins and settings
func skins_for(set_name: String) -> Array:
	var out: Array = []
	for id in packs:
		var s = (packs[id].manifest.get("sets", {}) as Dictionary).get(set_name)
		if s is Dictionary:
			out.append({"id": id, "name": str(packs[id].manifest.get("name", id)), "builtin": packs[id].builtin})
	out.sort_custom(func(a, b):
		if a.builtin != b.builtin:
			return a.builtin
		return a.name < b.name)
	return out

func set_skin(set_name: String, pack_id: String, backs := true) -> void:
	if pack_id == "" or not packs.has(pack_id):
		skin.erase(set_name)
		skin_back.erase(set_name)
	else:
		skin[set_name] = pack_id
		if backs:
			skin_back[set_name] = pack_id
	_save_settings()
	changed.emit()

func _load_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	for k in cfg.get_section_keys("skin") if cfg.has_section("skin") else []:
		skin[k] = str(cfg.get_value("skin", k))
	for k in cfg.get_section_keys("skin_back") if cfg.has_section("skin_back") else []:
		skin_back[k] = str(cfg.get_value("skin_back", k))

func _save_settings() -> void:
	var cfg := ConfigFile.new()
	for k in skin:
		cfg.set_value("skin", k, skin[k])
	for k in skin_back:
		cfg.set_value("skin_back", k, skin_back[k])
	cfg.save(SETTINGS)

# ------------------------------------------------------------------ importing and sharing packs
# Import a pack the player has as a file (.cgpack / .zip). Returns {ok, id, error}.
func import_file(path: String) -> Dictionary:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return {"ok": false, "error": "cannot read the file"}
	return install_bytes(bytes, "", USER_DIR)

# Install pack bytes (a zip). expected_hash: the content hash the sender announced ("" = no check).
func install_bytes(bytes: PackedByteArray, expected_hash := "", dir := CACHE_DIR) -> Dictionary:
	if bytes.size() > MAX_PACK_BYTES:
		return {"ok": false, "error": "pack is larger than %d MB" % (MAX_PACK_BYTES / 1048576)}
	DirAccess.make_dir_recursive_absolute(dir)
	var tmp := "%s/incoming_%d.tmp" % [dir, Time.get_ticks_usec()]
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "cannot write to %s" % dir}
	f.store_buffer(bytes)
	f.close()
	var probe := ZIPReader.new()
	if probe.open(tmp) != OK:
		DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "not a zip file"}
	probe.close()
	var p := {"manifest": {}, "kind": "zip", "path": tmp, "builtin": false, "received": dir == CACHE_DIR, "hash": ""}
	var z := ZIPReader.new()
	z.open(tmp)
	var errs: Array = []
	if z.get_files().size() > MAX_FILES + 1:
		errs.append("too many files")
	for e in z.get_files():
		if not _safe_entry(str(e)):
			errs.append("unsafe entry name")
	if z.file_exists("pack.json") and errs.is_empty():
		p.manifest = _read_manifest_text(z.read_file("pack.json").get_string_from_utf8())
		errs = validate_manifest(p.manifest)
	elif errs.is_empty():
		errs = ["no pack.json"]
	z.close()
	if not errs.is_empty():
		DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "; ".join(errs)}
	var h := content_hash(p)
	_zips.erase("")
	if h == "" or (expected_hash != "" and h != expected_hash):
		DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "the pack does not match its announced hash (damaged or tampered)"}
	var final := "%s/%s.cgpack" % [dir, h]
	if FileAccess.file_exists(final):
		DirAccess.remove_absolute(tmp)
	else:
		DirAccess.rename_absolute(tmp, final)
	var r := register_zip(final, dir == CACHE_DIR)
	if r.get("ok", false):
		var reg = packs.get(str(r.id))
		if reg != null:
			reg.hash = h
		_drop_cache_of(str(r.id))
		changed.emit()
		r["hash"] = h
	return r

# A pack as a .cgpack zip (what the host sends). Folder packs are zipped on the fly.
func export_bytes(pack_id: String) -> PackedByteArray:
	var p = packs.get(pack_id)
	if p == null or p.builtin:
		return PackedByteArray()
	if p.kind == "zip":
		return FileAccess.get_file_as_bytes(p.path)
	var tmp := "user://export_%d.zip" % Time.get_ticks_usec()
	var zp := ZIPPacker.new()
	if zp.open(tmp) != OK:
		return PackedByteArray()
	for rel in list_files(p):
		zp.start_file(rel)
		zp.write_file(read_file(p, rel))
		zp.close_file()
	zp.close()
	var bytes := FileAccess.get_file_as_bytes(tmp)
	DirAccess.remove_absolute(tmp)
	return bytes

# What the host announces for the packs a match needs.
func describe(ids: Array) -> Array:
	var out: Array = []
	for id in ids:
		var p = packs.get(str(id))
		if p == null:
			continue
		var d := {"id": str(id), "version": int(p.manifest.version), "builtin": bool(p.builtin)}
		if not p.builtin:
			d["hash"] = content_hash(p)
		out.append(d)
	return out

func has_pack(id: String, hash := "") -> bool:
	var p = packs.get(id)
	if p == null:
		return false
	return p.builtin or hash == "" or content_hash(p) == hash

# Announced packs this device still lacks (built-in ones are never transferred).
func missing(descr: Array) -> Array:
	var out: Array = []
	for d in descr:
		if d is Dictionary and not d.get("builtin", false) and not has_pack(str(d.id), str(d.get("hash", ""))):
			out.append(d)
	return out

func set_required(ids: Array) -> void:
	required = ids.duplicate()
	_tex.clear()
	_snd.clear()
	changed.emit()

func clear_cache() -> void:
	var d := DirAccess.open(CACHE_DIR)
	if d != null:
		for f in d.get_files():
			DirAccess.remove_absolute("%s/%s" % [CACHE_DIR, f])
	scan()
