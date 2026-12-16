extends Node
# Static checks: every script and scene loads (with autoloads registered), every mod manifest is sane.
#   godot --headless --path . res://tests/godot/t_parse.tscn
const ModMeta := preload("res://scenes/mod_meta.gd")
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	for p in ["res://autoload/LuaVM.gd", "res://autoload/GameEngine.gd", "res://autoload/Net.gd",
			"res://autoload/Session.gd", "res://autoload/UI.gd", "res://autoload/RTCManager.gd", "res://scenes/table_view.gd",
			"res://scenes/menu.gd", "res://scenes/settings.gd", "res://autoload/Sfx.gd", "res://scenes/layout_profile.gd", "res://scenes/mod_meta.gd", "res://scenes/pack_transfer.gd", "res://autoload/AssetStore.gd", "res://object_scripts/card.gd", "res://object_scripts/card_group.gd",
			"res://object_scripts/table.gd"]:
		var s = load(p)
		_check(s != null and s.can_instantiate(), "script parses: " + p)
	for p in ["res://scenes/menu.tscn", "res://scenes/settings.tscn", "res://scenes/match.tscn"]:
		var sc = load(p)
		_check(sc is PackedScene and (sc as PackedScene).can_instantiate(), "scene loads: " + p)
	_check_mods()
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)

func _check_mods() -> void:
	var dir := DirAccess.open("res://games")
	_check(dir != null, "res://games exists")
	if dir == null:
		return
	var n := 0
	for id in dir.get_directories():
		var mp := "res://games/%s/mod.json" % id
		if not FileAccess.file_exists(mp):
			continue
		n += 1
		var m = JSON.parse_string(FileAccess.get_file_as_string(mp))
		_check(m is Dictionary, "%s: mod.json is valid JSON" % id)
		if not m is Dictionary:
			continue
		for k in ["id", "name", "entry", "files"]:
			_check(m.has(k), "%s: mod.json has '%s'" % [id, k])
		_check(m.has("players") or (m.has("min_players") and m.has("max_players")), "%s: mod.json says how many players (players, or min_players and max_players)" % id)
		if not (m.has("files") and m.has("entry")):
			continue
		_check(str(m.id) == id, "%s: id matches the folder name" % id)
		var cnt: Array = ModMeta.counts(m)
		_check(not cnt.is_empty() and int(cnt[0]) >= 1, "%s: allowed player counts are sane (%s)" % [id, str(cnt)])
		if m.has("players"):
			_check(m.players is Array or (m.players is Dictionary and m.players.has("min")), "%s: 'players' is a list or {min, max}" % id)
		for d in (m.get("options", []) if m.get("options") is Array else []):
			_check(d is Dictionary and d.has("id") and d.has("values"), "%s: every option has an id and values" % id)
		_check(ModMeta.option_defs(m).size() == (m.get("options", []) as Array).size(), "%s: all options are valid" % id)
		_check(m.files.has(m.entry), "%s: entry is listed in files" % id)
		for f in m.files:
			_check(FileAccess.file_exists("res://games/%s/%s" % [id, f]), "%s: file exists: %s" % [id, f])
	_check(n > 0, "at least one mod found (%d)" % n)
