extends Node
# Unit tests for the pure layout logic (scenes/layout_profile.gd):
#   godot --headless --path . res://tests/godot/t_layout.tscn
const LP := preload("res://scenes/layout_profile.gd")
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	_classify()
	_resolve()
	_units()
	_frames()
	_zone_opts()
	_board()
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)

func _classify() -> void:
	var d := LP.classify(Vector2(1920, 1080))
	_check(d.cls == "desktop" and d.orient == "landscape", "1920x1080 is desktop landscape")
	d = LP.classify(Vector2(390, 844))
	_check(d.cls == "mobile" and d.orient == "portrait", "390x844 is mobile portrait")
	d = LP.classify(Vector2(844, 390))
	_check(d.cls == "mobile" and d.orient == "landscape", "844x390 (phone on its side) is mobile landscape")
	d = LP.classify(Vector2(1024, 768))
	_check(d.cls == "desktop", "a 1024x768 tablet/window is desktop")
	d = LP.classify(Vector2(700, 900))
	_check(d.cls == "mobile", "a window narrower than 720 px is mobile")
	d = LP.classify(Vector2(1000, 560))
	_check(d.cls == "mobile", "a short window (< 600 px high) is mobile")

func _resolve() -> void:
	var p := LP.resolve({}, Vector2(1152, 648))
	_check(p.seats.shape == "ellipse" and p.opponents.style == "panel", "no mod layout: built-in desktop (ellipse, panels)")
	p = LP.resolve({}, Vector2(390, 844))
	_check(p.seats.shape == "row" and p.opponents.style == "bar", "no mod layout: built-in mobile (row, bar)")
	var mod := {
		"all": {"opponents": {"show": ["name"]}},
		"desktop": {"scores": "hidden"},
		"mobile": {"zones": {"hand": {"mine": {"scale": 0.3}}}},
		"portrait": {"seats": {"top": 0.2}},
		"landscape": {"seats": {"top": 0.05}},
	}
	p = LP.resolve(mod, Vector2(1152, 648))
	_check(p.scores == "hidden" and p.opponents.show == ["name"] and p.opponents.style == "panel", "desktop: all + desktop merged over built-in")
	_check(p.seats.top == 0.05 and p.seats.shape == "ellipse", "desktop landscape: orientation profile merged last, other keys kept")
	p = LP.resolve(mod, Vector2(390, 844))
	_check(p.zones.hand.mine.scale == 0.3 and p.seats.top == 0.2 and p.seats.shape == "row", "mobile portrait: mobile + portrait merged")
	_check(p.scores == "compact", "mobile keeps the built-in scores mode when the mod does not set it")
	_check(p.opponents.show == ["name"], "'all' applies to mobile too")
	var before := mod.duplicate(true)
	LP.resolve(mod, Vector2(390, 844))
	_check(mod == before, "resolving never modifies the mod's data")
	p = LP.resolve({"mobile": [], "all": []}, Vector2(390, 844))
	_check(p.seats.shape == "row", "empty Lua tables arrive as [] and are ignored")
	p = LP.resolve("garbage", Vector2(390, 844))
	_check(p.seats.shape == "row", "a non-dictionary layout is ignored")
	var m := LP.merge({"a": {"x": 1, "y": 2}, "l": [1, 2]}, {"a": {"y": 3}, "l": [9]})
	_check(m.a.x == 1 and m.a.y == 3 and m.l == [9], "merge: dictionaries deep, arrays replaced")

func _units() -> void:
	var d := LP.resolve({}, Vector2(1152, 648))
	_check(is_equal_approx(LP.unit(d, Vector2(1152, 648)), 1.0), "desktop reference screen has unit 1")
	_check(is_equal_approx(LP.unit(d, Vector2(2304, 1296)), 2.0), "double size, unit 2")
	var m := LP.resolve({}, Vector2(480, 854))
	_check(is_equal_approx(LP.unit(m, Vector2(480, 854)), 1.0), "mobile portrait reference screen has unit 1")
	var u := LP.unit(LP.resolve({"mobile": {"ref": {"w": 240, "h": 427}}}, Vector2(480, 854)), Vector2(480, 854))
	_check(is_equal_approx(u, 2.0), "a mod can set its own reference size")
	_check(LP.unit(LP.resolve({"mobile": {"ref": {"w": 0, "h": -1}}}, Vector2(480, 854)), Vector2(480, 854)) > 0.0, "a nonsense reference size is ignored")

func _frames() -> void:
	var vp := Vector2(1000, 800)
	var ell := LP.resolve({}, Vector2(1152, 648))
	var me := LP.seat_frame(ell, 0, 4, vp)
	_check(is_equal_approx(me.base.x, 500.0) and me.base.y > 400.0 and is_zero_approx(me.rot), "ellipse: I sit at the bottom, upright")
	var across := LP.seat_frame(ell, 2, 4, vp)
	_check(across.base.y < 400.0 and absf(across.base.x - 500.0) < 1.0, "ellipse: the seat across sits at the top")
	var row := LP.resolve({}, Vector2(390, 844))
	var vp2 := Vector2(390, 844)
	var xs: Array = []
	for rel in range(1, 4):
		var f := LP.seat_frame(row, rel, 4, vp2)
		xs.append(f.base.x)
		_check(is_zero_approx(f.rot) and f.base.y < vp2.y * 0.3, "row: opponent %d is upright near the top" % rel)
	_check(xs[0] < xs[1] and xs[1] < xs[2] and xs[2] < vp2.x and xs[0] > 0.0, "row: opponents are spread left to right inside the screen")
	var me2 := LP.seat_frame(row, 0, 4, vp2)
	_check(me2.base.y > vp2.y * 0.7 and is_zero_approx(me2.rot), "row: I still sit at the bottom")
	for n in [2, 3, 5, 6]:
		var ok := true
		for rel in n:
			var f := LP.seat_frame(row, rel, n, vp2)
			if f.base.x < 0 or f.base.x > vp2.x or f.base.y < 0 or f.base.y > vp2.y:
				ok = false
		_check(ok, "row: all %d seats are on screen" % n)
	for rel in 4:   # the "side" anchor (r=1, lat=1) must stay on screen for every seat of the ellipse
		var fr := LP.seat_frame(ell, rel, 4, Vector2(1152, 648))
		var sp := LP.seat_point(fr, 1.0, 1.0, Vector2(1152, 648))
		_check(sp.x >= 0 and sp.y >= 0 and sp.x <= 1152 and sp.y <= 648, "ellipse seat %d: side anchor is on screen (%s)" % [rel, sp])
	var f := LP.seat_frame(ell, 0, 4, vp)
	_check(LP.seat_point(f, 1.0, 0.0, vp).is_equal_approx(f.base), "seat_point r=1 is the seat's base")
	_check(LP.seat_point(f, 0.0, 0.0, vp).is_equal_approx(vp / 2.0), "seat_point r=0 is the table centre")
	_check(LP.seat_point(f, 1.0, 1.0, vp).x > f.base.x, "seat_point lat moves along the seat's axis")

func _zone_opts() -> void:
	var hand := {"name": "hand:2", "base": "hand", "owner": 2, "visible": "owner"}
	var open := {"name": "meld:2", "base": "meld", "owner": 2, "visible": "all"}
	var mobile := LP.resolve({}, Vector2(390, 844))
	_check(LP.zone_opts(mobile, hand, false).get("as") == "count", "mobile bar: opponents' hidden zones become counts")
	_check(not LP.zone_opts(mobile, hand, true).has("as"), "mobile bar: my own zones stay cards")
	_check(not LP.zone_opts(mobile, open, false).has("as"), "mobile bar: open opponent zones stay cards")
	var desktop := LP.resolve({}, Vector2(1152, 648))
	_check(not LP.zone_opts(desktop, hand, false).has("as"), "desktop: opponents' hands are drawn")
	var custom := LP.resolve({"mobile": {"zones": {"hand": {"scale": 0.1, "mine": {"scale": 0.25, "layout": "row"},
			"other": {"as": "cards", "spread": 40}}}}}, Vector2(390, 844))
	var mine := LP.zone_opts(custom, {"name": "hand:1", "base": "hand", "owner": 1, "visible": "owner"}, true)
	_check(mine.scale == 0.25 and mine.layout == "row", "mine overrides the zone's general options")
	var other := LP.zone_opts(custom, hand, false)
	_check(other.scale == 0.1 and other.as == "cards" and other.spread == 40, "other overrides, and an explicit 'as' beats the mobile default")
	var glob := LP.zone_opts(LP.resolve({"all": {"zones": {"trick": {"mine": {"scale": 9}, "scale": 0.2}}}}, Vector2(390, 844)),
			{"name": "trick", "base": "trick", "owner": 0}, false)
	_check(glob.scale == 0.2 and not glob.has("mine"), "global zones use the general options only")

func _board() -> void:
	var vp := Vector2(1000, 500)
	var wide := LP.board_rect(Vector2(200, 100), vp, "contain")
	_check(wide.size == Vector2(1000, 500) and wide.position == Vector2.ZERO, "board contain: same aspect fills the screen")
	var tall := LP.board_rect(Vector2(100, 200), vp, "contain")
	_check(is_equal_approx(tall.size.y, 500.0) and is_equal_approx(tall.size.x, 250.0) and is_equal_approx(tall.position.x, 375.0), "board contain: a tall image is centred with margins")
	var cov := LP.board_rect(Vector2(100, 200), vp, "cover")
	_check(is_equal_approx(cov.size.x, 1000.0) and is_equal_approx(cov.size.y, 2000.0), "board cover: fills the width and crops")
	_check(LP.board_rect(Vector2(100, 200), vp, "stretch") == Rect2(Vector2.ZERO, vp), "board stretch: exactly the screen")
	_check(LP.board_rect(Vector2.ZERO, vp, "contain") == Rect2(Vector2.ZERO, vp), "board: a zero-size image does not divide by zero")
	var r := Rect2(Vector2(100, 50), Vector2(400, 200))
	_check(LP.spot_point(r, [0.5, 0.5]).is_equal_approx(Vector2(300, 150)), "spot_point: the middle of the board")
	_check(LP.spot_point(r, [0.0, 1.0]).is_equal_approx(Vector2(100, 250)), "spot_point: a corner")
	_check(LP.spot_point(r, "junk").is_equal_approx(Vector2(300, 150)), "spot_point: junk falls back to the middle")
	var p := LP.resolve({"all": {"board": {"image": "x", "fit": "cover"}}, "mobile": {"board": {"image": "y"}}}, Vector2(390, 844))
	_check(p.board.image == "y" and p.board.fit == "cover", "board settings merge like the rest of the profile")
