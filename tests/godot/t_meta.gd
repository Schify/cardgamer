extends Node
# mod.json player counts and options (ModMeta), and the players_N layout profile. No Lua needed.
const ModMeta := preload("res://scenes/mod_meta.gd")
const LayoutProfile := preload("res://scenes/layout_profile.gd")
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	_check(ModMeta.counts({"players": [5, 3, 4, 4]}) == [3, 4, 5], "counts: a list is sorted and de-duplicated")
	_check(ModMeta.counts({"players": {"min": 2, "max": 4}}) == [2, 3, 4], "counts: a range")
	_check(ModMeta.counts({"min_players": 3, "max_players": 5}) == [3, 4, 5], "counts: the old min/max spelling")
	_check(ModMeta.counts({}) == [2], "counts: default is two players")
	_check(ModMeta.counts({"players": [2, 4, 6]}) == [2, 4, 6], "counts: gaps are kept")
	_check(ModMeta.counts({"players": ["x", -1, 0, 99, 3.0]}) == [3], "counts: junk entries are dropped")
	_check(ModMeta.counts({"players": "many"}) == [2], "counts: a wrong type falls back")
	var hearts := {"name": "Hearts", "players": [3, 4, 5]}
	_check(ModMeta.pick_count(hearts, 1).n == 3, "pick: one human -> the smallest allowed count")
	_check(ModMeta.pick_count(hearts, 4).n == 4, "pick: four humans -> four seats")
	_check(ModMeta.pick_count(hearts, 1, 5).n == 5, "pick: the chosen count is used")
	_check(ModMeta.pick_count(hearts, 1, 6).error != "", "pick: a count the game does not allow is refused")
	_check(ModMeta.pick_count(hearts, 5, 3).error != "", "pick: fewer seats than humans is refused")
	_check(ModMeta.pick_count(hearts, 6).error != "", "pick: more humans than the largest count is refused")
	_check(ModMeta.pick_count({"players": [2, 4]}, 3).n == 4, "pick: 3 humans in a 2-or-4 game -> 4 seats")
	_check(ModMeta.pick_count({"players": [2, 4]}, 1, 3).error != "", "pick: the gap is not selectable")
	_check(ModMeta.note_for({"player_notes": {"3": "no 2 of diamonds"}}, 3) == "no 2 of diamonds" and ModMeta.note_for({}, 3) == "", "notes per count")

	var mod := {"options": [
		{"id": "target", "label": "Play to", "values": [50, 100], "default": 100},
		{"id": "variant", "values": ["classic", "fast"]},
		{"id": "bad id", "values": [1]}, {"id": "empty", "values": []}, {"id": "nested", "values": [[1]]},
		{"id": "odd", "values": [1, 2], "default": 7}, "junk"]}
	var defs := ModMeta.option_defs(mod)
	var ids: Array = defs.map(func(d): return d.id)
	_check(ids == ["target", "variant", "odd"], "options: invalid definitions are dropped (%s)" % str(ids))
	_check(defs[1].label == "variant" and defs[1].default == "classic", "options: label and default fall back")
	_check(defs[2].default == 1, "options: a default that is not one of the values becomes the first value")
	_check(ModMeta.normalize_options(mod, {"target": 50.0, "variant": "fast", "evil": 1}) == {"target": 50, "variant": "fast", "odd": 1}, "options: chosen values pass, unknown ids vanish")
	_check(ModMeta.normalize_options(mod, {"target": 75, "variant": 3})["target"] == 100, "options: a value the game does not offer becomes the default")
	_check(ModMeta.normalize_options(mod, "garbage").size() == 3, "options: garbage input gives the defaults")
	_check(ModMeta.normalize_options({}, {"a": 1}).is_empty(), "options: a game without options has none")
	var many := {"options": []}
	for i in 20:
		many.options.append({"id": "o%d" % i, "values": [1]})
	_check(ModMeta.option_defs(many).size() == ModMeta.MAX_OPTIONS, "options: capped")

	# the layout profile for the player count comes after 'all' and before the device class
	var mod_layout := {"all": {"scores": "full"}, "players_3": {"scores": "compact", "seats": {"shape": "row"}}, "players_5": {"scores": "hidden"}}
	var vp := Vector2(1152, 648)
	_check(LayoutProfile.resolve(mod_layout, vp, 3).scores == "compact", "layout: players_3 applies with 3 seats")
	_check(LayoutProfile.resolve(mod_layout, vp, 4).scores == "full", "layout: nothing for 4 seats -> all")
	_check(LayoutProfile.resolve(mod_layout, vp, 5).scores == "hidden", "layout: players_5 applies with 5 seats")
	_check(LayoutProfile.resolve(mod_layout, vp, 0).scores == "full", "layout: unknown count -> all")
	var both := {"players_3": {"scores": "compact"}, "desktop": {"scores": "full"}}
	_check(LayoutProfile.resolve(both, vp, 3).scores == "full", "layout: the device class is more specific than the count")
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)
