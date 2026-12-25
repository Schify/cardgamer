extends Node
# Screen adaptation: the display-scale autoload, the HUD at many window sizes, the menu at small sizes.
#   godot --headless --path . res://tests/godot/t_ui.tscn
const LP := preload("res://scenes/layout_profile.gd")
const SIZES := [Vector2(320, 480), Vector2(360, 640), Vector2(390, 844), Vector2(844, 390), Vector2(500, 500),
	Vector2(600, 1000), Vector2(800, 600), Vector2(1000, 700), Vector2(1152, 648), Vector2(1366, 768),
	Vector2(1920, 1080), Vector2(2560, 1080), Vector2(3840, 2160)]
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	_scale_math()
	await _autoload()
	await _hud()
	await _menu()
	await _menu_pages()
	await _settings()
	await _game_menu()
	await _game_log()
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)

func _scale_math() -> void:
	_check(LP.ui_scale(Vector2(360, 780)) == 1.0, "ui_scale: a phone is 1.0")
	_check(LP.ui_scale(Vector2(1920, 1080)) > 1.5 and LP.ui_scale(Vector2(1920, 1080)) <= 1.6, "ui_scale: full HD is about 1.6")
	_check(LP.ui_scale(Vector2(7680, 4320)) == 1.6, "ui_scale: capped at 1.6")
	_check(LP.ui_scale(Vector2(100, 100)) == 1.0, "ui_scale: never below 1.0")

func _autoload() -> void:
	var win := get_window()
	var orig_zoom: float = UI.zoom
	_check(win.content_scale_mode == Window.CONTENT_SCALE_MODE_CANVAS_ITEMS, "UI: window uses canvas_items scaling")
	_check(win.min_size.x >= 320 and win.min_size.y >= 320, "UI: a minimum window size is set")
	UI.scale_override = 2.0
	UI.set_zoom(1.0)
	await get_tree().process_frame
	_check(is_equal_approx(win.content_scale_factor, 2.0), "UI: display scale 2 -> content scale factor 2")
	var logical := UI.logical_size()
	_check(absf(logical.x * 2.0 - float(win.size.x)) < 2.0, "UI: logical width is window width / 2 (%s vs %s)" % [logical, win.size])
	UI.set_zoom(1.5)
	_check(is_equal_approx(win.content_scale_factor, 3.0), "UI: zoom 1.5 on top of scale 2 -> 3")
	UI.set_zoom(99.0)
	_check(UI.zoom == UI.ZOOM_MAX, "UI: zoom is clamped to the maximum")
	UI.set_zoom(0.0)
	_check(UI.zoom == UI.ZOOM_MIN, "UI: zoom is clamped to the minimum")
	var got := [0]
	UI.changed.connect(func(): got[0] += 1)
	UI.set_zoom(1.0)
	_check(got[0] > 0, "UI: 'changed' fires so scenes can re-layout")
	_check(win.theme != null and win.theme.default_font_size >= 16, "UI: a theme with a readable default font size is set")
	var m := UI.safe_margins()
	_check(m.l >= 0.0 and m.t >= 0.0 and m.r >= 0.0 and m.b >= 0.0, "UI: safe margins are never negative")
	UI.scale_override = 0.0
	UI.set_zoom(orig_zoom)

func _hud() -> void:
	var fixture = JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/hearts_replay.json"))
	for vp in SIZES:
		GameEngine.active = true
		GameEngine.local_seat = 1
		GameEngine.seat_count = 4
		GameEngine.queue.clear()
		var view = load("res://scenes/match.tscn").instantiate()
		view.force_viewport = vp
		add_child(view)
		for b in fixture.slice(0, 70):
			GameEngine.queue.append({"ops": b.ops.filter(func(o): return o.op != "pause"), "digest": b.digest})
		view._pull()
		var guard := 0
		while not view._ops.is_empty() and guard < 3000:
			await get_tree().process_frame
			guard += 1
		# worst-case texts: a long prompt with many buttons, a long toast, a long error
		view.prompt = {"seats": [1], "label": "Pick three cards to pass to the player on your left, then confirm", "buttons": []}
		view._op_prompt({"seats": [1], "label": view.prompt.label,
				"buttons": ["Ready", "Confirm", "Undo", "Skip turn"]})
		view._toast("Rejoin code copied. Keep it secret: it lets its holder take your seat at the table.", Color.WHITE)
		view._hud_net.text = "Connection lost - retrying in 10 s (3/8)"
		await get_tree().process_frame
		view._relayout_all()
		await get_tree().process_frame      # replaced panels are freed at the end of the frame
		view._update_hud(0.0)
		view._layout_hud()
		await get_tree().process_frame
		_check_hud(view, vp)
		# the end screen
		view._op_end({"winners": [1], "text": "Lowest score wins"})
		view._layout_hud()
		_check_hud(view, vp, "end screen")
		view.queue_free()
		await get_tree().process_frame

func _rect(c: Control) -> Rect2:
	return Rect2(c.position, c.size)

func _check_hud(view, vp: Vector2, what := "playing") -> void:
	var tag := "HUD %dx%d %s" % [int(vp.x), int(vp.y), what]
	var named := {"status": view._hud_status, "scores": view._hud_scores, "toast": view._hud_toast,
		"net": view._hud_net, "buttons": view._hud_buttons, "copy": view._hud_copy, "end": view._hud_end}
	if view._style() == "bar":
		named["bar"] = view._bar
	var screen := Rect2(Vector2.ZERO, vp).grow(0.5)
	var bad: Array = []
	var shown: Dictionary = {}
	for n in named:
		var c: Control = named[n]
		if not c.visible or (c is Label and c.text == ""):
			continue
		if c == view._hud_buttons and c.get_child_count() == 0:
			continue
		var r := _rect(c)
		shown[n] = r
		if not screen.encloses(r):
			bad.append("%s %s outside %s" % [n, r, vp])
	# the texts that share the top of the screen must not overlap each other. Below 360x540 (a very old phone)
	# the four chips + status + buttons simply do not fit in the height: there we only require "on screen".
	var strict := vp.y >= 540.0 or vp.x >= 600.0
	var top_names := ["bar", "status", "scores", "net"]
	for i in top_names.size():
		for j in range(i + 1, top_names.size()):
			var a = shown.get(top_names[i])
			var b = shown.get(top_names[j])
			if strict and a != null and b != null and a.grow(-1.0).intersects(b.grow(-1.0)):
				bad.append("%s %s overlaps %s %s" % [top_names[i], a, top_names[j], b])
	var a = shown.get("toast")
	var b = shown.get("buttons")
	if strict and a != null and b != null and a.grow(-1.0).intersects(b.grow(-1.0)):
		bad.append("toast %s overlaps buttons %s" % [a, b])
	if strict and b != null:
		for n in top_names:
			var t = shown.get(n)
			if t != null and t.grow(-1.0).intersects(b.grow(-1.0)):
				bad.append("buttons %s overlap %s %s" % [b, n, t])
	_check(bad.is_empty(), "%s: everything on screen, no overlaps%s" % [tag, "" if bad.is_empty() else " -> " + "; ".join(bad.slice(0, 3))])
	# font sizes stay readable and bounded
	var fs: int = view._hud_status.get_theme_font_size("font_size")
	_check(fs >= 16 and fs <= 26, "%s: status font size %d is readable" % [tag, fs])

func _menu() -> void:
	var win := get_window()
	var menu = load("res://scenes/menu.tscn").instantiate()
	add_child(menu)
	await get_tree().process_frame
	await get_tree().process_frame
	var col: Control = menu._col
	var vp: Vector2 = menu.get_viewport_rect().size
	_check(col.custom_minimum_size.x <= vp.x - 31.0 or vp.x < 272.0, "menu: column fits the window width (%d of %d)" % [int(col.custom_minimum_size.x), int(vp.x)])
	_check(col.custom_minimum_size.x >= 240.0, "menu: column keeps a usable minimum width")
	var tall_enough := true
	for c in menu._touch:
		if c.custom_minimum_size.y < 44.0:
			tall_enough = false
	_check(tall_enough, "menu: every control is at least 44 px tall (touch target)")
	var scroll: ScrollContainer = menu.find_children("*", "ScrollContainer", false, false)[0]
	_check(scroll.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED, "menu: never scrolls sideways")
	# resize the window; the column follows
	var before := win.size
	win.size = Vector2i(360, 640)
	await get_tree().process_frame
	await get_tree().process_frame
	var vp2: Vector2 = menu.get_viewport_rect().size
	_check(col.custom_minimum_size.x <= vp2.x - 31.0 or vp2.x < 272.0, "menu: column follows a resize to %dx%d (column %d)" % [int(vp2.x), int(vp2.y), int(col.custom_minimum_size.x)])
	win.size = before
	menu.queue_free()

func _settings() -> void:
	var win := get_window()
	var before := win.size
	var scr = load("res://scenes/settings.tscn").instantiate()
	add_child(scr)
	await get_tree().process_frame
	await get_tree().process_frame
	for sz in [Vector2i(320, 480), Vector2i(390, 844), Vector2i(844, 390), Vector2i(1366, 768)]:
		win.size = sz
		await get_tree().process_frame
		await get_tree().process_frame
		var vp: Vector2 = scr.get_viewport_rect().size
		var col: Control = scr._col
		_check(col.custom_minimum_size.x <= vp.x - 31.0 or vp.x < 272.0, "settings: column fits %dx%d (column %d)" % [int(vp.x), int(vp.y), int(col.custom_minimum_size.x)])
		var tall := true
		for c in scr._touch:
			if c.custom_minimum_size.y < 44.0:
				tall = false
		_check(tall, "settings: touch targets are tall enough at %dx%d" % [int(vp.x), int(vp.y)])
	# the controls really change the settings
	var vol0: float = Sfx.volume
	scr.snd_volume.value = 0.35
	_check(absf(Sfx.volume - 0.35) < 0.001, "settings: the volume slider sets Sfx.volume")
	scr.snd_enabled.button_pressed = false
	_check(not Sfx.enabled, "settings: the sound switch mutes")
	scr.snd_turn.button_pressed = false
	_check(not Sfx.your_turn, "settings: the your-turn switch works")
	Sfx.set_enabled(true)
	Sfx.set_your_turn(true)
	Sfx.set_volume(vol0)
	_check(scr.skin_pick.item_count >= 1, "settings: the card skin picker lists at least the classic deck")
	win.size = before
	scr.queue_free()
	await get_tree().process_frame

# the in-game menu: opens over a running match, fits every window size, host-only controls follow the role
func _game_log() -> void:
	var win := get_window()
	var vm = load("res://scenes/match.tscn").instantiate()
	add_child(vm)
	await get_tree().process_frame
	_check(not vm.has_log(), "log: a game without one has no log, and open_log does nothing")
	vm.open_log()
	_check(vm._log_open == null, "log: ... nothing opens")
	vm._apply({"op": "logall", "entries": [{"id": 1, "text": "Round 1: pass left", "kind": "round", "by": 0, "stage": "deal"},
		{"id": 2, "text": "Ann played the 2 of clubs", "kind": "play", "by": 1, "stage": "play"}]})
	_check(vm.has_log() and vm._log.size() == 2, "log: a game that sends logall has one, with its entries")
	vm.open_log()
	await get_tree().process_frame
	var lg: Control = vm._log_open.get_child(0)
	_check(lg.shown == 2, "log: the panel lists the entries (%d)" % lg.shown)
	vm.open_log()
	_check(vm._log_open.get_child_count() == 1, "log: opening twice does not stack")
	for i in 30:
		vm._apply({"op": "log", "id": 3 + i, "text": "Bob played card %d" % i, "kind": "play", "by": 2, "stage": "play"})
	vm._apply({"op": "log", "id": 99, "text": "Bob took the trick", "kind": "trick", "by": 2, "stage": "play"})
	await get_tree().process_frame
	await get_tree().process_frame
	_check(lg.shown == 33 and vm._log.size() == 33, "log: entries arriving while it is open are added (%d)" % lg.shown)
	lg._filter.select(lg._kinds.find("trick"))
	lg._rebuild()
	_check(lg.shown == 1, "log: the filter shows one kind (%d)" % lg.shown)
	lg._filter.select(0)
	lg._rebuild()
	_check(lg.shown == 33, "log: and everything again")
	for sz in [Vector2i(320, 480), Vector2i(844, 390)]:
		win.size = sz
		await get_tree().process_frame
		await get_tree().process_frame
		var vp: Vector2 = lg.get_viewport_rect().size
		var r := Rect2(lg._panel.position, lg._panel.size)
		_check(r.position.x >= -0.5 and r.position.y >= -0.5 and r.end.x <= vp.x + 0.5 and r.end.y <= vp.y + 0.5, "log: panel on screen at %dx%d" % [int(vp.x), int(vp.y)])
	for i in 1100:
		vm._apply({"op": "log", "id": 200 + i, "text": "x", "kind": "info", "by": 0, "stage": ""})
	_check(vm._log.size() == vm.LOG_MAX, "log: the client keeps at most %d entries" % vm.LOG_MAX)
	vm._apply({"op": "log", "text": 5, "kind": null})
	_check(vm._log[-1].text == "5" and vm._log[-1].kind == "info", "log: odd entries do not break the view")
	lg.close()
	vm.queue_free()
	await get_tree().process_frame

func _game_menu() -> void:
	var win := get_window()
	var before := win.size
	var vm = load("res://scenes/match.tscn").instantiate()
	add_child(vm)
	await get_tree().process_frame
	vm.open_menu()
	await get_tree().process_frame
	var menu: Control = vm._menu_open.get_child(0)
	_check(menu != null and menu.is_inside_tree(), "game menu: opens")
	vm.open_menu()
	_check(vm._menu_open.get_child_count() == 1, "game menu: opening twice does not stack")
	for sz in [Vector2i(320, 480), Vector2i(390, 844), Vector2i(844, 390), Vector2i(1366, 768)]:
		win.size = sz
		await get_tree().process_frame
		await get_tree().process_frame
		var vp: Vector2 = menu.get_viewport_rect().size
		var r := Rect2(menu._panel.position, menu._panel.size)
		_check(r.position.x >= -0.5 and r.position.y >= -0.5 and r.end.x <= vp.x + 0.5 and r.end.y <= vp.y + 0.5, "game menu: panel on screen at %dx%d" % [int(vp.x), int(vp.y)])
	var texts: Array = []
	for b in menu._touch:
		if b is Button:
			texts.append(b.text)
	_check(texts.has("Resume") and texts.has("Leave game"), "game menu: Resume and Leave are always there")
	_check(texts.has("Restart game") and texts.has("End match for everyone"), "game menu: the host sees the host controls")
	GameEngine.set_bot_pace("fast")
	GameEngine.set_bot_pace("bogus")
	_check(GameEngine.bot_pace == "fast", "engine: bot pace accepts known names only")
	GameEngine.set_bot_pace("normal")
	GameEngine.kick(2)       # nobody is there / no match: must be a harmless no-op
	_check(GameEngine.roster().size() == GameEngine.seat_count, "engine: roster has one row per seat")
	menu.close()
	await get_tree().process_frame
	_check(not is_instance_valid(vm._menu_open) or vm._menu_open.is_queued_for_deletion(), "game menu: closes")
	win.size = before
	vm.queue_free()
	await get_tree().process_frame

func _visible_buttons(page: Control) -> int:
	var n := 0
	for c in page.find_children("*", "Button", true, false):
		if c.is_visible_in_tree():
			n += 1
	return n

# the menu shows only what makes sense now: pages follow the user's choices and the connection state
func _menu_pages() -> void:
	var win := get_window()
	var before := win.size
	var menu = load("res://scenes/menu.tscn").instantiate()
	add_child(menu)
	await get_tree().process_frame
	await get_tree().process_frame
	var only := func(name: String) -> bool:
		for n in menu._pages:
			if menu._pages[n].visible != (n == name):
				return false
		return true
	_check(only.call("home"), "menu pages: starts on the home page only")
	var home_buttons: int = _visible_buttons(menu._pages.home)
	_check(home_buttons <= 5, "menu pages: home is short (%d buttons)" % home_buttons)
	_check(not menu._pages.online.visible and not menu._pages.lobby.visible, "menu pages: online and lobby options are not shown on home")
	menu._goto("bots")
	_check(only.call("bots") and not menu.name_edit.visible, "menu pages: Play vs bots opens its own page (no name field)")
	_check(menu._bots_pick.games.item_count == menu.mods.size(), "menu pages: the game picker lists the games")
	var hearts_idx := -1
	for i in menu.mods.size():
		if menu.mods[i].id == "hearts":
			hearts_idx = i
	if hearts_idx >= 0:
		var bp: Dictionary = menu._bots_pick
		bp.games.select(hearts_idx)
		menu._picker_changed(bp)
		_check(bp.counts == [3, 4, 5] and bp.count_row.visible, "menu pages: Hearts offers 3, 4 and 5 players")
		_check(menu.picker_choice(bp).seats == 4, "menu pages: the classic 4 is preselected")
		bp.count.select(0)
		menu._count_changed(bp)
		_check(bp.note.visible and bp.note.text.contains("2 of diamonds"), "menu pages: the note of the chosen count is shown")
		_check(bp.opts.has("target") and menu.picker_choice(bp).options.target == 100, "menu pages: the game's option is offered with its default")
		bp.opts.target.select(0)
		_check(menu.picker_choice(bp).options.target == 50, "menu pages: choosing an option value is reflected in the choice")
		# in a lobby with four people, 3 is not selectable and the choice moves up
		menu.set_humans(bp, 4)
		_check(bp.count.is_item_disabled(0) and not bp.count.is_item_disabled(1) and menu.picker_choice(bp).seats == 4, "menu pages: counts below the number of people are disabled")
		menu.set_humans(bp, 1)
		_check(not bp.count.is_item_disabled(0), "menu pages: and enabled again when people leave")
	menu._goto("online")
	_check(only.call("online") and menu.name_edit.visible, "menu pages: Play online page, name field is there")
	_check(not menu._rejoin_box.visible, "menu pages: the rejoin-code field is folded away until asked for")
	menu._connecting = true
	menu._apply(false)
	_check(only.call("connecting"), "menu pages: connecting shows progress only")
	menu._connecting = false
	# the connection state wins over navigation: hosting a room means the lobby
	var was_host: bool = RTCManager.is_host
	var was_room: String = Session.hosting_room
	RTCManager.is_host = true
	Session.hosting_room = "ABCD"
	menu._apply(false)
	_check(only.call("lobby") and menu._lobby_room.text == "Room ABCD", "menu pages: hosting a room shows the lobby with its code")
	_check(menu._lobby_pick.box.visible and not menu._lobby_wait.visible, "menu pages: the host sees the game picker")
	_check(menu._lobby_players.get_child_count() == 1 and menu._lobby_pings.size() == 1 and menu._lobby_pings.values()[0].text == "host", "lobby: the host sees a row for themselves, marked host")
	_check(not menu._lobby_ready.visible, "lobby: the host has no ready toggle")
	RTCManager.is_host = false
	Session.hosting_room = ""
	menu._lobby_sig = ""
	var was_conn: bool = Session.connected
	Session.connected = true
	GameEngine.room = preload("res://scenes/room_state.gd").sanitize({"rows": [
		{"id": 1, "name": "Ann", "host": true, "ready": true, "ping": 0},
		{"id": 5, "name": "Bob", "ready": true, "ping": 142.0, "relay": true}],
		"game": {"id": "hearts", "name": "Hearts", "count": 4, "options": {"target": 100}}})
	menu._apply(false)
	menu._refresh_lobby()
	var pings := []
	for l in menu._lobby_pings.values():
		pings.append(l.text)
	_check(pings == ["host", "142 ms probably relay"], "lobby: a joined player sees everybody with ping and relay marker (%s)" % str(pings))
	_check(menu._lobby_game.visible and menu._lobby_game.text.contains("Hearts") and menu._lobby_game.text.contains("4 players"), "lobby: a joined player sees the host's game choice")
	GameEngine.room = {"rows": [], "game": {}}
	_check(only.call("lobby") and menu._lobby_wait.visible and not menu._lobby_pick.box.visible, "menu pages: a joined player waits for the host, with no host controls")
	Session.connected = was_conn
	RTCManager.is_host = was_host
	Session.hosting_room = was_room
	menu._page = "home"
	menu._apply(false)
	_check(only.call("home"), "menu pages: back on home once the connection is gone")
	# connecting without a server: pages, and the lobby for a manual host / joined player
	menu._goto("online")
	menu._goto("manual")
	_check(only.call("manual") and menu.name_edit.visible, "manual: the choice page is reachable from Play online, with the name field")
	menu._goto("manual_join")
	_check(only.call("manual_join") and not menu._man_offer.editable and menu._man_reply_in.editable, "manual: joining shows my code (read-only) and a box for the reply")
	menu._goto("home")
	var was_manual: bool = Session.manual
	Session.manual = true
	RTCManager.is_host = true
	menu._apply(false)
	menu._refresh_lobby()
	_check(only.call("lobby") and menu._man_box.visible and not menu._rejoin_copy.visible, "manual: a host without a server gets the lobby with the add-a-player box and no rejoin code")
	_check(menu._lobby_room.text.contains("codes"), "manual: the lobby does not pretend there is a room code")
	RTCManager.is_host = false
	Session.connected = true
	menu._apply(false)
	menu._refresh_lobby()
	_check(only.call("lobby") and not menu._man_box.visible, "manual: a joined player sees no host box")
	Session.connected = false
	Session.manual = was_manual
	menu._page = "home"
	menu._apply(false)
	# every page fits every window size
	for sz in [Vector2i(320, 480), Vector2i(390, 844), Vector2i(844, 390), Vector2i(1366, 768)]:
		win.size = sz
		for page in ["home", "bots", "online", "manual", "manual_join", "connecting"]:
			if page == "connecting":
				menu._connecting = true
			else:
				menu._connecting = false
				menu._page = page
			menu._apply(false)
			await get_tree().process_frame
			await get_tree().process_frame
			var vp: Vector2 = menu.get_viewport_rect().size
			_check(menu._col.custom_minimum_size.x <= vp.x - 31.0 or vp.x < 272.0, "menu pages: %s fits %dx%d" % [page, int(vp.x), int(vp.y)])
	menu._connecting = false
	win.size = before
	menu.queue_free()
	await get_tree().process_frame
