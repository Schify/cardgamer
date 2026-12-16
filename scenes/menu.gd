extends Control
# Main menu as a few small pages instead of one long list. Only what makes sense right now is shown:
#   home        Play vs bots / Play online / Rejoin last room (only if there is one) / Settings / Sandbox
#   bots        pick a game and the number of players, Start
#   online      Host a room / Join with a code / Rejoin with a rejoin code
#   connecting  progress text and Cancel
#   lobby       (automatic while you are in a room, also when a match ended) the room, who is here,
#               host: pick a game and Start, everybody: copy rejoin code, Leave room
# Page choice is computed from the connection state every frame (_desired), so a refresh, a kick or the end of a
# match always lands on the right page. Layout: Scroll > Center > column, as before.
const SIGNAL_URL := "ws://localhost:8080"  # use wss://yourdomain/signal in production

var status := Label.new()
var code := LineEdit.new()
var name_edit := LineEdit.new()
var rejoin_edit := LineEdit.new()
var mods: Array = []

var _col: VBoxContainer
var _touch: Array = []              # controls that get a comfortable minimum height
var _pages := {}                    # name -> VBoxContainer
var _page := "home"                 # where the user navigated to
var _shown := ""
var _connecting := false
const ModMeta := preload("res://scenes/mod_meta.gd")
const RoomState := preload("res://scenes/room_state.gd")
var _head_name: Control
var _bots_pick: Dictionary          # {box, games, info, seats}
var _lobby_pick: Dictionary
var _lobby_room: Label
var _lobby_players: VBoxContainer
var _lobby_wait: Label
var _lobby_sig := ""
var _lobby_pings := {}          # row key -> Label, updated in place so a changing ping does not rebuild the list
var _lobby_game: Label
var _lobby_ready: CheckButton
var _lobby_clock := 0.0
var _rejoin_btn: Button
var _rejoin_box: Control

func _ready():
	var scroll := ScrollContainer.new()
	scroll.set_anchors_preset(Control.PRESET_FULL_RECT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(center)
	_col = VBoxContainer.new()
	_col.add_theme_constant_override("separation", 8)
	center.add_child(_col)

	var title := Label.new()
	title.text = "CardGamer"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 32)
	_col.add_child(title)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_col.add_child(status)
	name_edit.placeholder_text = "your name"
	name_edit.text = Session.player_name
	name_edit.text_changed.connect(func(t2): Session.set_player_name(t2))
	_col.add_child(name_edit)
	_head_name = name_edit
	_wide(name_edit)

	mods = GameEngine.list_mods()
	_build_home()
	_build_bots()
	_build_online()
	_build_connecting()
	_build_lobby()

	get_viewport().size_changed.connect(_fit)
	UI.changed.connect(_fit)
	Session.status.connect(_on_session_status)
	RTCManager.signaling_status.connect(func(t): status.text = t)
	RTCManager.coordination_failed.connect(func(r): _fail("Failed: " + r))
	if GameEngine.notice != "":
		status.text = GameEngine.notice
		GameEngine.notice = ""
	# the web page was refreshed/opened with a rejoin link in its URL: go straight back in
	if Session.consume_auto_rejoin():
		_connecting = true
		Session.rejoin()
	_apply(true)

# ---------------------------------------------------------------- building blocks
func _wide(c: Control) -> void:
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_touch.append(c)

func _page_box(name: String) -> VBoxContainer:
	var b := VBoxContainer.new()
	b.add_theme_constant_override("separation", 8)
	b.visible = false
	_col.add_child(b)
	_pages[name] = b
	return b

func _button(parent: Control, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	parent.add_child(b)
	_wide(b)
	return b

func _goto(page: String) -> void:
	_page = page
	_apply(false)

func _note(parent: Control, text := "") -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.modulate = Color(1, 1, 1, 0.7)
	parent.add_child(l)
	return l

# game list + description + player count + the game's options (all of it read from mod.json, no Lua needed)
func _make_picker(parent: Control) -> Dictionary:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	parent.add_child(box)
	var games := OptionButton.new()
	for m in mods:
		games.add_item(str(m.name))
	box.add_child(games)
	_wide(games)
	games.fit_to_longest_item = false
	games.clip_text = true
	var info := _note(box)
	var row := HBoxContainer.new()
	var l := Label.new()
	l.text = "Players"
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	var count := OptionButton.new()
	row.add_child(count)
	_touch.append(count)
	box.add_child(row)
	var note := _note(box)
	var opts_box := VBoxContainer.new()
	opts_box.add_theme_constant_override("separation", 8)
	box.add_child(opts_box)
	var d := {"box": box, "games": games, "info": info, "count": count, "count_row": row, "note": note, "opts_box": opts_box,
		"counts": [], "opts": {}, "defs": []}
	games.item_selected.connect(func(_i): _picker_changed(d))
	count.item_selected.connect(func(_i): _count_changed(d))
	_picker_changed(d)
	return d

# a different game was chosen: new counts, new options
func _picker_changed(d: Dictionary, humans := 1) -> void:
	for c in d.opts_box.get_children():
		c.queue_free()
	d.opts = {}
	if mods.is_empty():
		d.info.text = "No games found in res://games or user://mods"
		d.count_row.visible = false
		return
	var m: Dictionary = mods[d.games.selected]
	d.info.text = str(m.get("description", ""))
	d.counts = ModMeta.counts(m)
	d.count.clear()
	for c in d.counts:
		d.count.add_item("%d players" % c)
	d.count.select(maxi(d.counts.find(ModMeta.default_count(m)), 0))
	d.count_row.visible = d.counts.size() > 1
	d.defs = ModMeta.option_defs(m)
	for od in d.defs:
		var r := HBoxContainer.new()
		var ol := Label.new()
		ol.text = str(od.label)
		ol.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		r.add_child(ol)
		var ob := OptionButton.new()
		for v in od.values:
			ob.add_item(str(v))
		ob.select(maxi(od.values.find(od.default), 0))
		r.add_child(ob)
		_touch.append(ob)
		d.opts_box.add_child(r)
		d.opts[od.id] = ob
	set_humans(d, humans)
	_count_changed(d)

# counts below the number of people in the room cannot be chosen
func set_humans(d: Dictionary, humans: int) -> void:
	var first_ok := -1
	for i in d.counts.size():
		var ok: bool = int(d.counts[i]) >= humans
		d.count.set_item_disabled(i, not ok)
		if ok and first_ok < 0:
			first_ok = i
	if first_ok >= 0 and (d.count.selected < 0 or d.count.is_item_disabled(d.count.selected)):
		d.count.select(first_ok)
	_count_changed(d)

func _count_changed(d: Dictionary) -> void:
	if mods.is_empty() or d.counts.is_empty():
		return
	var m: Dictionary = mods[d.games.selected]
	d.note.text = ModMeta.note_for(m, int(d.counts[maxi(d.count.selected, 0)]))
	d.note.visible = d.note.text != ""

# what the player chose: {seats, options}
func picker_choice(d: Dictionary) -> Dictionary:
	var opts := {}
	for od in d.defs:
		var ob: OptionButton = d.opts[od.id]
		opts[od.id] = od.values[maxi(ob.selected, 0)]
	return {"seats": int(d.counts[maxi(d.count.selected, 0)]) if not d.counts.is_empty() else 0, "options": opts}

func _start_from(d: Dictionary) -> void:
	if mods.is_empty():
		status.text = "No games found in res://games or user://mods"
		return
	var ch := picker_choice(d)
	var err := GameEngine.start_match(str(mods[d.games.selected].id), ch.seats, ch.options)
	if err != "":
		status.text = err

# ---------------------------------------------------------------- pages
func _build_home() -> void:
	var p := _page_box("home")
	_button(p, "Play vs bots", func(): _goto("bots"))
	_button(p, "Play online", func(): _goto("online"))
	_rejoin_btn = _button(p, "", func():
		_connecting = true
		Session.rejoin()
		_apply(false))
	_button(p, "Settings (cards, sound, display)", func(): get_tree().change_scene_to_file("res://scenes/settings.tscn"))
	_button(p, "Sandbox (no rules)", func(): Net.start_game())

func _build_bots() -> void:
	var p := _page_box("bots")
	_bots_pick = _make_picker(p)
	_button(p, "Start", func(): _start_from(_bots_pick))
	_button(p, "Back", func(): _goto("home"))

func _build_online() -> void:
	var p := _page_box("online")
	_button(p, "Host a room", func():
		_connecting = true
		RTCManager.start_as_host()
		RTCManager.try_coordination_host(SIGNAL_URL)
		_apply(false))
	p.add_child(HSeparator.new())
	code.placeholder_text = "room code"
	p.add_child(code)
	_wide(code)
	_button(p, "Join this room", func():
		_connecting = true
		Session.join(SIGNAL_URL, code.text)
		_apply(false))
	p.add_child(HSeparator.new())
	var toggle := _button(p, "I have a rejoin code…", func(): pass)
	_rejoin_box = VBoxContainer.new()
	_rejoin_box.visible = false
	p.add_child(_rejoin_box)
	rejoin_edit.placeholder_text = "paste it here (ROOM~SECRET)"
	_rejoin_box.add_child(rejoin_edit)
	_wide(rejoin_edit)
	_button(_rejoin_box, "Rejoin with this code", func():
		if Session.apply_rejoin_code(rejoin_edit.text, SIGNAL_URL):
			_connecting = true
			_apply(false)
		else:
			status.text = "That is not a rejoin code")
	toggle.pressed.connect(func(): _rejoin_box.visible = not _rejoin_box.visible)
	_button(p, "Back", func(): _goto("home"))

func _build_connecting() -> void:
	var p := _page_box("connecting")
	_note(p, "Connecting…")
	_button(p, "Cancel", func():
		Session.forget()
		RTCManager.reset()
		_connecting = false
		status.text = "Cancelled"
		_goto("online"))

func _build_lobby() -> void:
	var p := _page_box("lobby")
	_lobby_room = Label.new()
	_lobby_room.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lobby_room.add_theme_font_size_override("font_size", 22)
	p.add_child(_lobby_room)
	_lobby_players = VBoxContainer.new()
	p.add_child(_lobby_players)
	_lobby_game = _note(p, "")
	_lobby_ready = CheckButton.new()
	_lobby_ready.text = "I am ready"
	_lobby_ready.toggled.connect(func(v): GameEngine.set_ready(v))
	p.add_child(_lobby_ready)
	_touch.append(_lobby_ready)
	_lobby_wait = _note(p, "Waiting for the host to start the game…")
	_lobby_pick = _make_picker(p)
	_button(_lobby_pick.box, "Start game", func(): _start_from(_lobby_pick))
	_button(p, "Copy rejoin code", func():
		DisplayServer.clipboard_set(Session.rejoin_code())
		status.text = "Rejoin code copied (keep it secret)")
	_button(p, "Leave room", func(): GameEngine.leave())

# ---------------------------------------------------------------- which page, and keeping it right
func _desired() -> String:
	if RTCManager.is_host and Session.hosting_room != "":
		return "lobby"
	if Session.connected and not RTCManager.is_host:
		return "lobby"
	if _connecting:
		return "connecting"
	return _page

func _apply(force: bool) -> void:
	var want := _desired()
	if want == "lobby":
		_connecting = false
	if want == _shown and not force:
		return
	_shown = want
	for n in _pages:
		_pages[n].visible = n == want
	_head_name.visible = want == "home" or want == "online"
	_rejoin_btn.text = "Rejoin last room (%s)" % Session.room_code
	_rejoin_btn.visible = Session.has_room() and not RTCManager.is_host
	if want == "lobby":
		_lobby_sig = ""
		_refresh_lobby()
	_fit.call_deferred()

func _process(delta: float) -> void:
	_apply(false)
	if _shown == "lobby":
		_lobby_clock += delta
		if _lobby_clock > 0.4:
			_lobby_clock = 0.0
			_refresh_lobby()

func _refresh_lobby() -> void:
	var host := RTCManager.is_host
	var room := Session.hosting_room if host else Session.room_code
	var rows: Array = GameEngine.room_rows()
	if host and not mods.is_empty() and not _lobby_pick.counts.is_empty():
		var ch := picker_choice(_lobby_pick)
		var m: Dictionary = mods[_lobby_pick.games.selected]
		GameEngine.set_lobby_choice({"id": str(m.id), "name": str(m.get("name", m.id)), "count": ch.seats, "options": ch.options})
	var sig := room + "|" + str(host)
	for r in rows:
		sig += "|%s,%s,%s,%s" % [r.id, r.name, r.state, r.ready]
	if sig != _lobby_sig:
		_lobby_sig = sig
		_lobby_room.text = "Room %s" % room
		for c in _lobby_players.get_children():
			c.queue_free()
		_lobby_pings.clear()
		for r in rows:
			var row := HBoxContainer.new()
			var l := Label.new()
			l.text = "%s%s" % [r.name if r.name != "" else "Player", " (you)" if (not host and int(r.id) == multiplayer.get_unique_id()) else ""]
			l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			l.clip_text = true
			row.add_child(l)
			var rd := Label.new()
			rd.text = "ready" if r.ready and not r.host else ""
			rd.modulate = Color(0.45, 0.85, 0.5)
			row.add_child(rd)
			var pl := Label.new()
			pl.custom_minimum_size.x = 96.0 * UI.k
			pl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			row.add_child(pl)
			_lobby_pings["%s:%s" % [r.id, r.seat]] = pl
			_lobby_players.add_child(row)
		_lobby_players.visible = true
		_lobby_wait.visible = not host
		_lobby_pick.box.visible = host
		_lobby_ready.visible = not host
		if host:
			var humans := 0
			for r in rows:
				if r.state == "connected":
					humans += 1
			set_humans(_lobby_pick, humans)
		_fit.call_deferred()
	for r in rows:   # pings change every second: only the text and colour
		var pl: Label = _lobby_pings.get("%s:%s" % [r.id, r.seat])
		if pl != null:
			pl.text = RoomState.ping_text(r)
			pl.modulate = RoomState.ping_color(float(r.ping)) if not r.host and r.state == "connected" else Color(1, 1, 1, 0.6)
	var gt := GameEngine.room_game_text()
	_lobby_game.visible = not host and gt != ""
	_lobby_game.text = "Host's choice: %s" % gt
	if not host and _lobby_ready.button_pressed != GameEngine.my_ready():
		_lobby_ready.set_pressed_no_signal(GameEngine.my_ready())

func _on_session_status(text: String, final: bool) -> void:
	status.text = text
	if final and _shown != "lobby":
		_fail(text)

func _fail(text: String) -> void:
	status.text = text
	if not (Session.connected or (RTCManager.is_host and Session.hosting_room != "")):
		_connecting = false
		if _page == "home" or _page == "bots":
			_page = "online"
		_apply(false)

# column width and control height follow the logical window size
func _fit() -> void:
	var vp := get_viewport_rect().size
	var k := UI.k
	_col.custom_minimum_size.x = clampf(vp.x - 32.0, 240.0, 560.0 * k)
	for c in _touch:
		c.custom_minimum_size.y = 44.0 * k
