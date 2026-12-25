extends Control
const RoomState := preload("res://scenes/room_state.gd")
const SaveGame := preload("res://scenes/save_game.gd")
# The in-game menu (opened with the Menu button or Esc): resume, who is here, host controls, settings, leave.
# It only calls GameEngine functions; the host-only ones check again on the host, so hiding a button is not the security.
# Content: Resume / Players (host: Remove) / Game (host: bot speed, restart, end for everyone) / Rejoin code / Settings / Leave.

signal closed

var view                              # the TableView (for the player list and finished state)
var _col: VBoxContainer
var _touch: Array = []
var _scroll: ScrollContainer
var _panel: PanelContainer
var _settings_box: Control
var _confirm: ConfirmationDialog
var _pace: OptionButton
const PACES := ["slow", "normal", "fast", "instant"]

func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.gui_input.connect(func(e): if e is InputEventMouseButton and e.pressed: close())
	add_child(dim)
	_panel = PanelContainer.new()
	add_child(_panel)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_panel.add_child(_scroll)
	_col = VBoxContainer.new()
	_col.add_theme_constant_override("separation", 8)
	_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_col)
	_confirm = ConfirmationDialog.new()
	add_child(_confirm)
	_build()
	_fit()
	get_viewport().size_changed.connect(_fit)
	UI.changed.connect(_fit)

func close() -> void:
	closed.emit()
	queue_free()

func _input(e: InputEvent) -> void:
	if e.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		close()

# The panel is centred, never larger than the window, and scrolls when the content is taller.
func _fit() -> void:
	var vp := get_viewport_rect().size
	var w := clampf(vp.x - 24.0, 240.0, 520.0 * UI.k)
	var h := minf(vp.y - 24.0, _col.get_combined_minimum_size().y + 24.0)
	_panel.size = Vector2(w, h)
	_panel.position = ((vp - _panel.size) * 0.5).floor()
	for c in _touch:
		c.custom_minimum_size.y = 44.0 * UI.k

func _btn(text: String, cb: Callable, style := "") -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if style == "danger":
		b.add_theme_color_override("font_color", Color(1, 0.55, 0.5))
	_col.add_child(b)
	_touch.append(b)
	return b

func _header(text: String) -> void:
	_col.add_child(HSeparator.new())
	var l := Label.new()
	l.text = text
	l.modulate = Color(1, 1, 1, 0.6)
	_col.add_child(l)

func _ask(text: String, cb: Callable) -> void:
	_confirm.dialog_text = text
	for c in _confirm.confirmed.get_connections():
		_confirm.confirmed.disconnect(c.callable)
	_confirm.confirmed.connect(cb)
	_confirm.popup_centered(Vector2i(int(minf(360.0 * UI.k, get_viewport_rect().size.x - 20.0)), 0))

func _is_host() -> bool:
	return multiplayer.is_server()

func _build() -> void:
	var title := Label.new()
	title.text = GameEngine.mod_name if _is_host() and GameEngine.mod_name != "" else "Game menu"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 22)
	_col.add_child(title)
	_btn("Resume", close)
	if view != null and view.has_log():
		_btn("Game log (L)", func():
			close()
			view.open_log())

	if view != null and view.has_method("has_own_hand") and view.has_own_hand():
		_btn("Arrange my hand…", func():
			close()
			view.open_sort())

	_header("Players")
	var you := Label.new()
	you.text = "You are seat %d of %d" % [GameEngine.local_seat, GameEngine.seat_count]
	you.modulate = Color(1, 1, 1, 0.55)
	_col.add_child(you)
	for p in GameEngine.roster():
		var row := HBoxContainer.new()
		var tag := ""
		var info = view._player(int(p.seat)) if view != null else {}
		if info.get("bot", false):
			tag = " (bot)"
		elif info.get("away", false):
			tag = " (away)"
		var l := Label.new()
		l.text = "%s%s%s" % ["> " if p.me else "", p.name, tag]
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.clip_text = true
		row.add_child(l)
		if not info.get("bot", false):
			var pl := Label.new()
			var pr := {"host": p.host, "state": "away" if info.get("away", false) else "connected", "ping": p.ping, "relay": p.relay}
			pl.text = RoomState.ping_text(pr)
			pl.modulate = RoomState.ping_color(float(p.ping)) if not p.host and not info.get("away", false) else Color(1, 1, 1, 0.6)
			row.add_child(pl)
		if _is_host() and int(p.peer) != 0 and not p.me:
			var seat := int(p.seat)
			var k := Button.new()
			k.text = "Remove"
			k.pressed.connect(func(): _ask("Remove %s from the match? A bot takes over their seat." % p.name, func():
				GameEngine.kick(seat)
				close()))
			row.add_child(k)
			_touch.append(k)
		_col.add_child(row)

	if _is_host():
		_header("Game (host)")
		var prow := HBoxContainer.new()
		var pl := Label.new()
		pl.text = "Bot speed"
		pl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		prow.add_child(pl)
		_pace = OptionButton.new()
		for n in PACES:
			_pace.add_item(n.capitalize())
		_pace.select(maxi(PACES.find(GameEngine.bot_pace), 0))
		_pace.item_selected.connect(func(i): GameEngine.set_bot_pace(PACES[i]))
		prow.add_child(_pace)
		_touch.append(_pace)
		_col.add_child(prow)
		_btn("Restart game", func(): _ask("Start this game again from the beginning?", func():
			var err := GameEngine.restart()
			if err != "":
				view._toast(err, Color(1, 0.6, 0.5))
			else:
				close()))
		_btn("Undo last move", func(): _ask("Take back the last move? Everyone sees the game go back one step.", func():
			var err := GameEngine.undo(0, "The host")
			if err != "":
				view._toast(err, Color(1, 0.6, 0.5))
			else:
				close()))
		_btn("Save game", func():
			var d := GameEngine.make_save()
			if d.is_empty():
				view._toast("Nothing to save", Color(1, 0.6, 0.5))
				return
			var w := SaveGame.write(d)
			if w.has("error"):
				view._toast(w.error, Color(1, 0.6, 0.5))
				return
			if OS.has_feature("web"):
				JavaScriptBridge.download_buffer(SaveGame.to_text(d).to_utf8_buffer(), w.path.get_file(), "application/json")
			view._toast("Saved: %s. The file holds every hidden card: keep it private." % w.path.get_file(), Color.WHITE))
		_btn("Copy save to clipboard", func():
			var d := GameEngine.make_save()
			if not d.is_empty():
				load("res://scenes/clip.gd").copy(SaveGame.to_text(d))
				view._toast("Save copied. Keep it private.", Color.WHITE))
		_btn("End match for everyone", func(): _ask("End the match for everyone and go back to the lobby?", func(): GameEngine.end_match()), "danger")

	if not _is_host():
		_header("Game")
		_btn("Ask the host to undo my last move", func():
			GameEngine.request_undo()
			view._toast("Asked the host", Color.WHITE)
			close())

	if Session.room_code != "":
		_header("Connection")
		_btn("Copy rejoin code", func():
			load("res://scenes/clip.gd").copy(Session.rejoin_code())
			view._toast("Rejoin code copied. Keep it secret: it lets its holder take your seat.", Color.WHITE))

	_header("Settings")
	var toggle := _btn("Show settings", func(): pass)
	_settings_box = load("res://scenes/settings_panel.gd").new()
	_settings_box.visible = false
	_col.add_child(_settings_box)
	_touch.append_array(_settings_box.touch)
	toggle.pressed.connect(func():
		_settings_box.visible = not _settings_box.visible
		toggle.text = "Hide settings" if _settings_box.visible else "Show settings"
		_fit.call_deferred())

	_header("Leave")
	var host_text := "You are the host: leaving closes the room and ends the match for everybody. Leave?"
	_btn("Leave game", func(): _ask(host_text if _is_host() and RTCManager.is_host and not multiplayer.get_peers().is_empty()
		else "Leave the match and go back to the main menu?", func(): GameEngine.leave()), "danger")
