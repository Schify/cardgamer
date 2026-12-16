extends Node
# AssetStore: manifests, loading from folders and zips, normalisation, skins, hashing, limits.
#   godot --headless --path . res://tests/godot/t_assets.tscn
const TMP := "user://test_packs"
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	_cleanup()
	await _run()
	_cleanup()
	AssetStore.skin.clear()
	AssetStore.skin_back.clear()
	AssetStore.scan()
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)

func _cleanup() -> void:
	for base in [TMP, "user://test_cache", "user://test_dir"]:
		var d := DirAccess.open(base)
		if d == null:
			continue
		_rm(base)

func _rm(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for f in d.get_files():
		DirAccess.remove_absolute(path + "/" + f)
	for s in d.get_directories():
		_rm(path + "/" + s)
	DirAccess.remove_absolute(path)

func _png(w: int, h: int, c := Color.RED) -> PackedByteArray:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(c)
	return img.save_png_to_buffer()

func _svg(w: int, h: int) -> PackedByteArray:
	return ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d"><rect width="%d" height="%d" fill="#336699"/></svg>' % [w, h, w, h]).to_utf8_buffer()

func _zip(files: Dictionary) -> PackedByteArray:
	DirAccess.make_dir_recursive_absolute(TMP)
	var path := TMP + "/build.zip"
	var z := ZIPPacker.new()
	z.open(path)
	for name in files:
		z.start_file(name)
		z.write_file(files[name])
		z.close_file()
	z.close()
	var b := FileAccess.get_file_as_bytes(path)
	DirAccess.remove_absolute(path)
	return b

func _manifest(id: String, sets := {}, extra := {}) -> PackedByteArray:
	var m := {"id": id, "version": 1, "name": id.capitalize(), "sets": sets}
	m.merge(extra)
	return JSON.stringify(m).to_utf8_buffer()

func _run() -> void:
	_validation()
	_builtin()
	await _custom_pack()
	_dir_vs_zip()
	_limits()
	_skins()
	_boards()
	_describe()
	_demo_pack()
	_hash_crosscheck()
	_sounds()

func _validation() -> void:
	var ok := {"id": "my-pack", "version": 1, "sets": {"s": {"faces": {"a": "a.png"}, "back": "b.svg", "scale": 0.5}}}
	_check(AssetStore.validate_manifest(ok).is_empty(), "manifest: a good one validates")
	var cases := {
		"empty": {},
		"no id": {"version": 1},
		"upper-case id": {"id": "Bad", "version": 1},
		"id too long": {"id": "a".repeat(49), "version": 1},
		"no version": {"id": "x"},
		"version 0": {"id": "x", "version": 0},
		"sets not object": {"id": "x", "version": 1, "sets": []},
		"bad set name": {"id": "x", "version": 1, "sets": {"A B": {}}},
		"scale too big": {"id": "x", "version": 1, "sets": {"s": {"scale": 9}}},
		"scale zero": {"id": "x", "version": 1, "sets": {"s": {"scale": 0}}},
		"face path traversal": {"id": "x", "version": 1, "sets": {"s": {"faces": {"a": "../a.png"}}}},
		"face absolute": {"id": "x", "version": 1, "sets": {"s": {"faces": {"a": "/etc/a.png"}}}},
		"face url": {"id": "x", "version": 1, "sets": {"s": {"faces": {"a": "http://x/a.png"}}}},
		"face script": {"id": "x", "version": 1, "sets": {"s": {"faces": {"a": "a.gd"}}}},
		"face backslash": {"id": "x", "version": 1, "sets": {"s": {"faces": {"a": "a\\b.png"}}}},
		"back traversal": {"id": "x", "version": 1, "sets": {"s": {"back": "../b.png"}}},
		"pattern traversal": {"id": "x", "version": 1, "sets": {"s": {"pattern": "../{id}.png"}}},
		"board without image": {"id": "x", "version": 1, "boards": {"b": {}}},
		"spot outside": {"id": "x", "version": 1, "boards": {"b": {"image": "b.png", "spots": {"s": [2, 0.5]}}}},
		"spot shape": {"id": "x", "version": 1, "boards": {"b": {"image": "b.png", "spots": {"s": [0.5]}}}},
	}
	for n in cases:
		_check(not AssetStore.validate_manifest(cases[n]).is_empty(), "manifest: rejected - " + n)

func _builtin() -> void:
	_check(AssetStore.packs.has("std") and AssetStore.packs.std.builtin, "the stock 'std' pack is registered as built-in")
	_check(AssetStore.ref_height > 100, "reference card height is read from the stock back (%d)" % AssetStore.ref_height)
	var q = AssetStore.face("std", "hearts:12")
	var direct = load("res://texture/cards/queen_of_hearts2.png")
	_check(q != null and q == direct, "std queen of hearts resolves to the same texture as before (the '2' file)")
	_check(AssetStore.face("std", "spades:14") == load("res://texture/cards/ace_of_spades.png"), "std ace of spades")
	_check(AssetStore.face("std", "clubs:7") == load("res://texture/cards/7_of_clubs.png"), "std seven of clubs")
	_check(AssetStore.back("") != null, "the standard back loads")
	_check(AssetStore.face("std", "hearts:99") == null, "an unknown standard face is null, not an error")
	_check(AssetStore.face("nonexistent", "a") == null, "an unknown set is null")
	_check(AssetStore.back("nonexistent:x", "std") != null, "an unknown back falls back to the standard back")
	_check(AssetStore.ident_key({"suit": "hearts", "rank": 12}) == ["std", "hearts:12"], "ident_key: standard card")
	_check(AssetStore.ident_key({"set": "innov", "id": "printing", "suit": "x", "rank": 1}) == ["innov", "printing"], "ident_key: custom card wins")
	_check(AssetStore.placeholder("innov") != null and AssetStore.placeholder("innov").get_height() == AssetStore.ref_height, "placeholder has the reference height")

func _custom_pack() -> void:
	var h := AssetStore.ref_height
	var manifest := _manifest("innov-test", {"innov": {
		"faces": {"png": "f/a.png", "svg": "f/b.svg", "jpg": "f/c.jpg", "webp": "f/d.webp", "wide": "f/wide.png"},
		"backs": {"age1": "b/1.png"}, "back": "b/default.png"},
		"tokens": {"scale": 0.5, "faces": {"coin": "t/coin.png"}}})
	var jpg := Image.create(80, 120, false, Image.FORMAT_RGB8)
	jpg.fill(Color.GREEN)
	var webp := Image.create(60, 90, false, Image.FORMAT_RGBA8)
	webp.fill(Color.BLUE)
	var bytes := _zip({
		"pack.json": manifest, "f/a.png": _png(100, 200), "f/b.svg": _svg(300, 400), "f/c.jpg": jpg.save_jpg_to_buffer(0.9),
		"f/d.webp": webp.save_webp_to_buffer(true), "f/wide.png": _png(400, 200), "b/1.png": _png(50, 80), "b/default.png": _png(50, 80, Color.BLACK),
		"t/coin.png": _png(64, 64, Color.YELLOW),
	})
	var r := AssetStore.install_bytes(bytes, "", "user://test_cache")
	_check(r.get("ok", false) and r.id == "innov-test", "install a zip pack: %s" % str(r))
	_check(AssetStore.packs.has("innov-test"), "the installed pack is registered")
	for k in ["png", "svg", "jpg", "webp"]:
		var t = AssetStore.face("innov", k)
		_check(t != null and t.get_height() == h, "%s face loads and is normalised to the reference height (%s)" % [k, str(t.get_size()) if t else "null"])
	var wide = AssetStore.face("innov", "wide")
	_check(wide != null and wide.get_height() == h and wide.get_width() == h * 2, "a wide image keeps its aspect ratio")
	var coin = AssetStore.face("tokens", "coin")
	_check(coin != null and coin.get_height() == int(round(h * 0.5)), "set scale 0.5 halves the size (%s)" % str(coin.get_size() if coin else null))
	_check(AssetStore.back("age1", "innov") != null and AssetStore.back("innov:age1") != null, "named backs, with and without the set prefix")
	_check(AssetStore.back("", "innov") != AssetStore.back("", "std"), "a set's default back differs from the standard one")
	_check(AssetStore.back("innov:missing") == AssetStore.back("", "std"), "a missing back key falls back to the standard back")
	_check(AssetStore.face("innov", "nope") == null, "a face the pack does not have is null")
	_check(AssetStore.has_face("innov", "png") and not AssetStore.has_face("innov", "nope"), "has_face")
	var hash := str(r.hash)
	var again := AssetStore.install_bytes(bytes, hash, "user://test_cache")
	_check(again.get("ok", false), "installing the same pack twice is fine")
	_check(AssetStore.has_pack("innov-test", hash) and not AssetStore.has_pack("innov-test", "0".repeat(64)), "has_pack checks the content hash")

func _dir_vs_zip() -> void:
	# a folder pack and the zip made from it must have the same content hash, or transfers would never verify
	var dir := "user://test_dir/mypack"
	DirAccess.make_dir_recursive_absolute(dir + "/img")
	for f in {"pack.json": _manifest("dirpack", {"dd": {"faces": {"a": "img/a.png"}}}), "img/a.png": _png(30, 40), "img/b.svg": _svg(10, 10)}.keys():
		pass
	var files := {"pack.json": _manifest("dirpack", {"dd": {"faces": {"a": "img/a.png"}}}), "img/a.png": _png(30, 40), "img/b.svg": _svg(10, 10)}
	for f in files:
		var fa := FileAccess.open(dir + "/" + f, FileAccess.WRITE)
		fa.store_buffer(files[f])
		fa.close()
	var nofa := FileAccess.open(dir + "/game.lua", FileAccess.WRITE)     # not part of a pack
	nofa.store_string("print('x')")
	nofa.close()
	var r := AssetStore.register_dir(dir, false)
	_check(r.get("ok", false), "a folder with pack.json registers as a pack")
	var files_listed: Array = AssetStore.list_files(AssetStore.packs.dirpack)
	_check(files_listed == ["img/a.png", "img/b.svg", "pack.json"], "list_files: images + pack.json only, sorted (%s)" % str(files_listed))
	var zb := AssetStore.export_bytes("dirpack")
	_check(zb.size() > 0, "a folder pack can be exported as a zip")
	var dir_hash := AssetStore.content_hash(AssetStore.packs.dirpack)
	AssetStore.packs.erase("dirpack")
	var inst := AssetStore.install_bytes(zb, dir_hash, "user://test_cache")
	_check(inst.get("ok", false) and inst.hash == dir_hash, "the exported zip verifies against the folder's hash")
	var bad := AssetStore.install_bytes(zb, "f".repeat(64), "user://test_cache")
	_check(not bad.get("ok", true), "a wrong announced hash is refused")

func _limits() -> void:
	var good := _manifest("limit-test", {"s": {"faces": {"a": "a.png"}}})
	_check(not AssetStore.install_bytes(PackedByteArray([1, 2, 3, 4]), "", "user://test_cache").get("ok", true), "garbage bytes are refused")
	_check(not AssetStore.install_bytes(_zip({"a.png": _png(4, 4)}), "", "user://test_cache").get("ok", true), "a zip without pack.json is refused")
	_check(not AssetStore.install_bytes(_zip({"pack.json": good, "../evil.png": _png(4, 4)}), "", "user://test_cache").get("ok", true), "a zip with '..' in an entry name is refused")
	_check(not AssetStore.install_bytes(_zip({"pack.json": good, "/abs.png": _png(4, 4)}), "", "user://test_cache").get("ok", true), "a zip with an absolute entry name is refused")
	_check(not AssetStore.install_bytes(_zip({"pack.json": "{bad json".to_utf8_buffer()}), "", "user://test_cache").get("ok", true), "a broken pack.json is refused")
	var huge := PackedByteArray()
	huge.resize(AssetStore.MAX_PACK_BYTES + 1)
	_check(not AssetStore.install_bytes(huge, "", "user://test_cache").get("ok", true), "a pack over the size limit is refused")
	# a PNG that claims to be 9000x9000 must not be decoded
	var png := _png(8, 8)
	png[16] = 0; png[17] = 0; png[18] = 0x23; png[19] = 0x28        # width 9000
	png[20] = 0; png[21] = 0; png[22] = 0x23; png[23] = 0x28        # height 9000
	_check(AssetStore.png_size(png) == Vector2i(9000, 9000), "png_size reads the header")
	var bomb := AssetStore.install_bytes(_zip({"pack.json": _manifest("bomb-test", {"s": {"faces": {"a": "a.png"}}}), "a.png": png}), "", "user://test_cache")
	_check(bomb.get("ok", false), "the pack itself installs (images are only decoded when used)")
	_check(AssetStore.face("s", "a") == null, "an oversized image is refused when used")
	_check(AssetStore.png_size(PackedByteArray([1, 2, 3])) == Vector2i.ZERO, "png_size of garbage is zero")
	# images that are not what their extension says
	var fake := AssetStore.install_bytes(_zip({"pack.json": _manifest("fake-test", {"f": {"faces": {"a": "a.png"}}}), "a.png": "not an image".to_utf8_buffer()}), "", "user://test_cache")
	_check(fake.get("ok", false) and AssetStore.face("f", "a") == null, "a file that is not an image gives null, no crash")

func _skins() -> void:
	var m1 := _manifest("skin-a", {"std": {"faces": {"hearts:12": "q.png"}, "back": "b.png"}}, {"name": "Skin A"})
	var m2 := _manifest("skin-b", {"std": {"faces": {"hearts:12": "q.svg"}, "back": "b.png"}}, {"name": "Skin B"})
	AssetStore.install_bytes(_zip({"pack.json": m1, "q.png": _png(50, 70, Color.RED), "b.png": _png(50, 70, Color.BLACK)}), "", "user://test_cache")
	AssetStore.install_bytes(_zip({"pack.json": m2, "q.svg": _svg(50, 70), "b.png": _png(50, 70, Color.WHITE)}), "", "user://test_cache")
	var ids: Array = []
	for s in AssetStore.skins_for("std"):
		ids.append(s.id)
	_check(ids.has("std") and ids.has("skin-a") and ids.has("skin-b"), "skins_for('std') lists the stock deck and imported ones: %s" % str(ids))
	_check(ids[0] == "std", "the built-in skin is listed first")
	var default_q = AssetStore.face("std", "hearts:12")
	AssetStore.set_skin("std", "skin-a")
	var qa = AssetStore.face("std", "hearts:12")
	_check(qa != default_q and qa != null, "choosing a skin changes the face")
	_check(AssetStore.face("std", "spades:3") == load("res://texture/cards/3_of_spades.png"), "cards the skin lacks fall back to the next pack")
	AssetStore.set_skin("std", "skin-b")
	_check(AssetStore.face("std", "hearts:12") != qa, "another skin, another face")
	AssetStore.set_skin("std", "")
	_check(AssetStore.face("std", "hearts:12") == default_q, "clearing the skin restores the stock deck")
	var cfg := ConfigFile.new()
	AssetStore.set_skin("std", "skin-a")
	cfg.load(AssetStore.SETTINGS)
	_check(str(cfg.get_value("skin", "std", "")) == "skin-a", "the choice is saved")
	AssetStore.set_skin("std", "no-such-pack")
	_check(not AssetStore.skin.has("std"), "an unknown pack id clears the skin instead of breaking cards")

func _boards() -> void:
	var m := _manifest("board-test", {}, {"boards": {"main": {"image": "b.png", "mobile": "bm.png", "spots": {"deck": [0.25, 0.5]}}}})
	AssetStore.install_bytes(_zip({"pack.json": m, "b.png": _png(200, 100), "bm.png": _png(100, 200)}), "", "user://test_cache")
	var d := AssetStore.board("main", "desktop")
	var mo := AssetStore.board("board-test/main", "mobile")
	_check(not d.is_empty() and d.texture.get_size() == Vector2(200, 100), "board: desktop image")
	_check(not mo.is_empty() and mo.texture.get_size() == Vector2(100, 200), "board: mobile variant, addressed with the pack id")
	_check(d.spots.deck == [0.25, 0.5], "board: spots come with it")
	_check(AssetStore.board("nope").is_empty(), "board: unknown board is empty")

func _describe() -> void:
	var descr := AssetStore.describe(["std", "skin-a", "does-not-exist"])
	_check(descr.size() == 2 and descr[0].builtin and not descr[0].has("hash"), "describe: built-in packs are announced without a hash")
	_check(descr[1].id == "skin-a" and str(descr[1].hash).length() == 64, "describe: others carry their content hash")
	_check(AssetStore.missing(descr).is_empty(), "missing: nothing is missing when we have it all")
	var ask := [{"id": "unknown-pack", "version": 1, "hash": "a".repeat(64)}, {"id": "std", "builtin": true},
		{"id": "skin-a", "version": 1, "hash": "b".repeat(64)}]
	var miss := AssetStore.missing(ask)
	_check(miss.size() == 2 and miss[0].id == "unknown-pack" and miss[1].id == "skin-a", "missing: unknown packs and different hashes are requested, built-ins never")
	_check(AssetStore.export_bytes("std").is_empty(), "built-in packs are never exported")

func _demo_pack() -> void:
	var pk = AssetStore.packs.get("demo-creatures")
	_check(pk != null, "demo pack: found under res://games/demo_custom")
	if pk == null:
		return
	var files := {}
	for rel in AssetStore.list_files(pk):
		files[rel] = AssetStore.read_file(pk, rel)
	_check(files.has("pack.json") and files.size() == 24 + 2 + 2 + 1 + 1, "demo pack: 24 faces, back, gem, 2 boards, a sound and the manifest (%d files)" % files.size())
	for key in ["fire_1", "shadow_4"]:
		var t = AssetStore.face("creatures", key)
		_check(t != null and t.get_size().y > 100.0, "demo pack: svg face '%s' rasterises" % key)
	var tok = AssetStore.face("tokens", "gem")
	var card = AssetStore.face("creatures", "fire_1")
	_check(tok != null and card != null and tok.get_size().y < card.get_size().y, "demo pack: tokens are smaller than cards (set scale)")
	_check(AssetStore.back("creatures:main", "creatures") != null, "demo pack: its back resolves")
	var d := AssetStore.board("arena", "desktop")
	var m := AssetStore.board("arena", "mobile")
	_check(not d.is_empty() and not m.is_empty() and d.texture.get_size().x > d.texture.get_size().y and m.texture.get_size().y > m.texture.get_size().x, "demo pack: landscape and portrait board")
	_check(d.spots.has("arena") and m.spots.arena != d.spots.arena, "demo pack: spots differ per variant")
	# a copy of the same files as a zip must hash identically and install from bytes (the path a client takes)
	var h := AssetStore.content_hash(pk)
	var res := AssetStore.install_bytes(_zip(files), h, "user://test_cache")
	_check(res.get("ok", false), "demo pack: installs from a zip with the announced hash")
	_check(not AssetStore.install_bytes(_zip(files), "0".repeat(64), "user://test_cache").get("ok", false), "demo pack: wrong hash is refused")

# The same literal two-file pack hashed by tools/pack.py (python): the algorithms must agree.
func _hash_crosscheck() -> void:
	var files := {
		"pack.json": '{"id":"hash-check","version":1,"sets":{}}'.to_utf8_buffer(),
		"a.svg": '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>'.to_utf8_buffer()}
	var r := AssetStore.install_bytes(_zip(files), "e514965035a7b251b355a047933ecd2d2701f8d92ca060cf742aba916d3b17b6", "user://test_cache")
	_check(r.get("ok", false), "hash: Godot and tools/pack.py compute the same content hash")

# ---------------------------------------------------------------- sounds
func _wav(rate := 22050, chans := 1, bits := 16, samples := 2205, fmt := 1) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(samples * chans * (bits / 8))
	for i in data.size():
		data[i] = (i * 7) & 255
	var hdr := PackedByteArray()
	hdr.resize(44)
	hdr.encode_u32(4, 36 + data.size())
	hdr.encode_u32(16, 16)
	hdr.encode_u16(20, fmt)
	hdr.encode_u16(22, chans)
	hdr.encode_u32(24, rate)
	hdr.encode_u32(28, rate * chans * bits / 8)
	hdr.encode_u16(32, chans * bits / 8)
	hdr.encode_u16(34, bits)
	hdr.encode_u32(40, data.size())
	for i in 4:
		hdr[i] = "RIFF".unicode_at(i)
		hdr[8 + i] = "WAVE".unicode_at(i)
		hdr[12 + i] = "fmt ".unicode_at(i)
		hdr[36 + i] = "data".unicode_at(i)
	hdr.append_array(data)
	return hdr

func _sounds() -> void:
	var w := AssetStore.decode_sound(_wav(), "wav")
	_check(w != null and absf(w.get_length() - 0.1) < 0.01, "sound: a 16 bit mono wav decodes (0.1 s)")
	_check(AssetStore.decode_sound(_wav(44100, 2, 16, 4410), "wav") != null, "sound: stereo wav")
	_check(AssetStore.decode_sound(_wav(22050, 1, 8), "wav") != null, "sound: 8 bit wav")
	_check(AssetStore.decode_sound(_wav(22050, 1, 16, 22050 * 20), "wav") == null, "sound: over 15 seconds is refused")
	_check(AssetStore.decode_sound(_wav(22050, 1, 16, 2205, 3), "wav") == null, "sound: non-PCM wav is refused")
	_check(AssetStore.decode_sound(_wav(1000), "wav") == null, "sound: absurd sample rate is refused")
	_check(AssetStore.decode_sound(_wav(22050, 6), "wav") == null, "sound: more than 2 channels is refused")
	_check(AssetStore.decode_sound("this is not audio at all, really".to_utf8_buffer(), "wav") == null, "sound: garbage wav is refused")
	_check(AssetStore.decode_sound("this is not audio at all, really".to_utf8_buffer(), "ogg") == null, "sound: garbage ogg is refused")
	_check(AssetStore.decode_sound("this is not audio at all, really".to_utf8_buffer(), "mp3") == null, "sound: garbage mp3 is refused")
	_check(AssetStore.decode_sound(PackedByteArray(), "wav") == null, "sound: empty is refused")
	var big := _wav()
	big.resize(AssetStore.MAX_SOUND_BYTES + 10)
	_check(AssetStore.decode_sound(big, "wav") == null, "sound: oversized file is refused")
	_check(AssetStore.decode_sound(FileAccess.get_file_as_bytes("res://tests/fixtures/tone.ogg"), "ogg") != null, "sound: ogg vorbis decodes")
	_check(AssetStore.decode_sound(FileAccess.get_file_as_bytes("res://tests/fixtures/tone.mp3"), "mp3") != null, "sound: mp3 decodes")
	# the built-in sounds
	for n in ["notify", "your_turn", "card", "deal", "tick", "error", "win", "lose"]:
		_check(AssetStore.sound(n) != null, "builtin sound '%s' loads" % n)
	var demo = AssetStore.packs.get("demo-creatures")
	_check(demo != null and AssetStore.sound("gem") != null, "the demo pack's own sound 'gem' loads")
	_check(AssetStore.sound("no-such-sound") == null, "unknown sound is null")
	# manifest validation
	var base := {"id": "snd-test", "version": 1}
	_check(AssetStore.validate_manifest(base.merged({"sounds": {"ping": "s/ping.wav"}})).is_empty(), "manifest: sounds are valid")
	_check(not AssetStore.validate_manifest(base.merged({"sounds": {"ping": "../ping.wav"}})).is_empty(), "manifest: sound path with .. is refused")
	_check(not AssetStore.validate_manifest(base.merged({"sounds": {"ping": "ping.exe"}})).is_empty(), "manifest: sound extension is checked")
	_check(not AssetStore.validate_manifest(base.merged({"sounds": {"bad name": "a.wav"}})).is_empty(), "manifest: sound names are checked")
	_check(not AssetStore.validate_manifest(base.merged({"sounds": []})).is_empty(), "manifest: sounds must be an object")
	# a pack's sounds override the builtin ones when the game requires that pack, travel in the zip and are hashed
	var man := _manifest("snd-test", {}, {"sounds": {"notify": "s/n.wav", "extra": "s/e.wav"}})
	var files := {"pack.json": man, "s/n.wav": _wav(22050, 1, 16, 4410), "s/e.wav": _wav()}
	var r := AssetStore.install_bytes(_zip(files), "", "user://test_cache")
	_check(r.get("ok", false), "sound pack installs")
	_check(AssetStore.sound("extra") != null, "pack sound is found by name")
	AssetStore.set_required(["snd-test"])
	_check(absf(AssetStore.sound("notify").get_length() - 0.2) < 0.01, "a required pack's sound beats the built-in one")
	AssetStore.set_required([])
	var sfx = AssetStore.packs.get("sfx")
	_check(sfx != null and AssetStore.list_files(sfx).has("sounds/notify.wav") and AssetStore.list_files(sfx).has("pack.json"), "sound files are part of a pack's content (hash, transfer)")
	# playback API (no device needed): volume, mute, rate limit, unknown names
	Sfx.enabled = true
	Sfx.volume = 0.5
	Sfx.played.clear()
	Sfx._last.clear()
	_check(Sfx.play("tick") and Sfx.played == ["tick"], "Sfx: plays a known sound")
	_check(not Sfx.play("tick"), "Sfx: the same sound is not machine-gunned")
	_check(not Sfx.play("nope-nothing"), "Sfx: unknown sound is silent, not an error")
	Sfx.enabled = false
	_check(not Sfx.play("notify"), "Sfx: muted")
	Sfx.enabled = true
	Sfx.volume = 0.0
	_check(not Sfx.play("notify"), "Sfx: volume 0 is silent")
	Sfx.volume = 0.8
