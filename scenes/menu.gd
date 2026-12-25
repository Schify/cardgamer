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
const Clip := preload("res://scenes/clip.gd")
const SaveGame := preload("res://scenes/save_game.gd")
const Downloads := preload("res://scenes/downloads.gd")
var _app_btn: Button
var _app_box: VBoxContainer
var _saves_box: VBoxContainer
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
var _man_offer: TextEdit          # join: my code, to send to the host
var _man_reply_in: TextEdit       # join: the host's reply
var _man_in: TextEdit             # host: a player's code
var _man_out: TextEdit            # host: my reply for that player
var _server_edit: LineEdit
var _turn_url: LineEdit
var _turn_user: LineEdit
var _turn_pass: LineEdit
var _rejoin_copy: Button
var _invite_btn: Button
var _code_btn: Button
var _server_paste: Control
var _status_copy: Button
var _about_packs: Label
var _man_box: VBoxContainer       # host: the whole add-a-player block, in the lobby
var _lobby_ready: CheckButton
var _lobby_clock := 0.0
var _rejoin_btn: Button
var _rejoin_box: Control

func _ready():
	load("res://scenes/menu_style.gd").apply(self)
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
	title.add_theme_font_size_override("font_size", 40)
	title.add_theme_color_override("font_color", load("res://scenes/menu_style.gd").COLORS.accent)
	_col.add_child(title)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_col.add_child(status)
	_status_copy = Button.new()
	_status_copy.text = "Copy this message"
	_status_copy.visible = false
	_status_copy.pressed.connect(func(): Clip.copy(status.text))
	_col.add_child(_status_copy)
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
	_build_manual()
	_build_manual_join()
	_build_connecting()
	_build_lobby()
	_build_about()
	_build_saves()
	_build_app()
	_fetch_downloads()
	RTCManager.manual_blob_ready.connect(_on_blob)

	get_viewport().size_changed.connect(_fit)
	UI.changed.connect(_fit)
	Session.status.connect(_on_session_status)
	RTCManager.signaling_status.connect(func(t): status.text = t)
	RTCManager.link_state.connect(func(_id, t): status.text = "Link: " + t)
	RTCManager.connection_failed.connect(func(_id, r): status.text = r)
	RTCManager.coordination_failed.connect(func(r): _fail("Failed: " + r))
	if GameEngine.notice != "":
		status.text = GameEngine.notice
		GameEngine.notice = ""
	# the web page was refreshed/opened with a rejoin link in its URL: go straight back in
	if Session.consume_auto_rejoin():
		_connecting = true
		Session.rejoin()
	# the page was opened from an invitation link: show the join page with room (and server) filled in
	if not Session.invite.is_empty():
		code.text = Session.invite.room
		if Session.invite.has("server"):
			_server_edit.text = Session.invite.server
			_server_edit.visible = true
		_page = "online"
		status.text = "Invitation to room %s%s. Enter your name and press Join." % [Session.invite.room, " on " + Session.invite.server if Session.invite.has("server") else ""]
		Session.invite = {}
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

func _save_turn() -> void:
	var err := Session.set_turn(_turn_url.text, _turn_user.text, _turn_pass.text)
	if err != "":
		status.text = err

# Connecting needs a WebRTC implementation (the web export has one; desktop and Android need the webrtc-native extension).
func _need_webrtc() -> bool:
	if RTCManager.webrtc_available():
		return true
	status.text = "WebRTC is not available in this build. Desktop and Android exports need the godot-webrtc-native extension (the web export has it built in)."
	return false

# the coordination server to use: what the player typed (ws:// or wss:// only), else the default
# the room this lobby page is about: the one we host, or the one we joined
func _current_room() -> String:
	return Session.hosting_room if RTCManager.is_host else Session.room_code

# a "Paste" button for a one-line box (the browser's own paste into the canvas is unreliable)
func _paste_for(parent: Control, edit: LineEdit) -> void:
	_button(parent, "Paste into the box above", func():
		Clip.paste(func(text: String, ok: bool):
			if ok:
				edit.text = text.strip_edges().left(300)
				edit.text_changed.emit(edit.text)
			else:
				status.text = "The browser did not allow reading the clipboard. Click in the box and press Ctrl+V (Cmd+V) instead."))

# The standard server: bridge.<this site> in the web build, otherwise the built-in address.
func _standard_server() -> String:
	var d := Session.default_bridge()
	return d if d != "" else SIGNAL_URL

func _url() -> String:
	var typed := _server_edit.text if _server_edit != null else ""
	var u := Session.normalize_server_url(typed)
	if u == "":
		u = _standard_server()
		if typed.strip_edges() != "":
			status.text = "That is not a server address, using %s" % u
	elif _server_edit != null and _server_edit.text != u:
		_server_edit.text = u   # show what was understood
	Session.bridge_url = u
	return u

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
	_app_btn = _button(p, "Get the app", func(): _goto("app"))
	_app_btn.visible = false
	_button(p, "Sandbox (no rules)", func(): Net.start_game())
	_button(p, "About and licenses", func(): _goto("about"))

func _build_bots() -> void:
	var p := _page_box("bots")
	_bots_pick = _make_picker(p)
	_button(p, "Start", func(): _start_from(_bots_pick))
	_button(p, "Load saved game…", func(): _goto("saves"))
	_button(p, "Back", func(): _goto("home"))

func _build_online() -> void:
	var p := _page_box("online")
	_button(p, "Host a room", func():
		if not _need_webrtc():
			return
		_connecting = true
		Session.hosting_room = ""   # never show or copy the code of an earlier room
		RTCManager.start_as_host()
		RTCManager.try_coordination_host(_url())
		_apply(false))
	p.add_child(HSeparator.new())
	code.placeholder_text = "room code"
	p.add_child(code)
	_wide(code)
	_paste_for(p, code)
	_button(p, "Join this room", func():
		if not _need_webrtc():
			return
		_connecting = true
		Session.join(_url(), code.text)
		_apply(false))
	p.add_child(HSeparator.new())
	_button(p, "No server: connect with copy/paste codes…", func(): _goto("manual"))
	var srv := _button(p, "Server address…", func(): pass)
	_server_edit = LineEdit.new()
	_server_edit.text = Session.bridge_url if Session.bridge_url != "" and Session.bridge_url != SIGNAL_URL else _standard_server()
	_server_edit.placeholder_text = "wss://your-server/"
	_server_edit.visible = false
	p.add_child(_server_edit)
	_wide(_server_edit)
	_paste_for(p, _server_edit)
	_server_paste = p.get_child(p.get_child_count() - 1)
	_server_paste.visible = false
	_turn_url = LineEdit.new()
	_turn_url.placeholder_text = "own relay (optional; the bridge normally provides one)"
	_turn_url.text = Session.turn_url
	_turn_user = LineEdit.new()
	_turn_user.placeholder_text = "relay user"
	_turn_user.text = Session.turn_user
	_turn_pass = LineEdit.new()
	_turn_pass.placeholder_text = "relay password"
	_turn_pass.secret = true
	_turn_pass.text = Session.turn_pass
	for e in [_turn_url, _turn_user, _turn_pass]:
		e.visible = false
		e.text_changed.connect(func(_t): _save_turn())
		p.add_child(e)
		_wide(e)
	srv.pressed.connect(func():
		var v := not _server_edit.visible
		for e in [_server_edit, _server_paste, _turn_url, _turn_user, _turn_pass]:
			e.visible = v)
	p.add_child(HSeparator.new())
	var toggle := _button(p, "I have a rejoin code…", func(): pass)
	_rejoin_box = VBoxContainer.new()
	_rejoin_box.visible = false
	p.add_child(_rejoin_box)
	rejoin_edit.placeholder_text = "paste it here (ROOM~SECRET)"
	_rejoin_box.add_child(rejoin_edit)
	_wide(rejoin_edit)
	_paste_for(_rejoin_box, rejoin_edit)
	_button(_rejoin_box, "Rejoin with this code", func():
		if Session.apply_rejoin_code(rejoin_edit.text, _url()):
			_connecting = true
			_apply(false)
		else:
			status.text = "That is not a rejoin code")
	toggle.pressed.connect(func(): _rejoin_box.visible = not _rejoin_box.visible)
	_button(p, "Back", func(): _goto("home"))

# ---- connecting without a server: players swap two codes by hand (chat, mail, anything that carries text)
func _code_box(parent: Control, editable: bool, hint: String) -> TextEdit:
	var t := TextEdit.new()
	t.editable = editable
	t.placeholder_text = hint
	t.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	t.custom_minimum_size.y = 80.0
	parent.add_child(t)
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# the length under the box: the same code must show the same number on both devices
	var n := Label.new()
	n.modulate = Color(1, 1, 1, 0.6)
	parent.add_child(n)
	t.set_meta("counter", n)
	t.text_changed.connect(func(): _count_code(t))
	_count_code(t)
	if editable:
		_button(parent, "Paste from clipboard", func():
			Clip.paste(func(text: String, ok: bool):
				if ok:
					t.text = text
					_count_code(t)
				else:
					status.text = "The browser did not allow reading the clipboard. Click in the box and press Ctrl+V (Cmd+V) instead."))
	return t

func _count_code(t: TextEdit) -> void:
	var n: Label = t.get_meta("counter")
	n.text = "%d characters" % t.text.length() if t.text != "" else ""

func _set_code(t: TextEdit, text: String) -> void:
	t.text = text
	_count_code(t)

func _build_manual() -> void:
	var p := _page_box("manual")
	_note(p, "Without a server, the host and each player swap two codes by hand. The first player takes a minute; later ones the same. Connection quality depends on both networks (no relay server is used unless configured).")
	_button(p, "I am the host", func():
		if not _need_webrtc():
			return
		RTCManager.reset()
		Session.forget()
		Session.begin_manual_host()
		RTCManager.start_as_host()
		_apply(false))
	_button(p, "I am joining a host", func():
		RTCManager.reset()
		Session.forget()
		_set_code(_man_offer, "")
		_set_code(_man_reply_in, "")
		_goto("manual_join"))
	_button(p, "Back", func(): _goto("online"))

func _build_manual_join() -> void:
	var p := _page_box("manual_join")
	_note(p, "1. Make your code and send it to the host.")
	_button(p, "Make my code", func():
		if not _need_webrtc():
			return
		Session.forget()
		RTCManager.reset()
		Session.begin_manual_client()
		RTCManager.start_as_client()
		RTCManager.manual_create_join_offer()
		_set_code(_man_offer, "")
		_man_offer.placeholder_text = "preparing (a few seconds)…")
	_man_offer = _code_box(p, false, "your code appears here")
	_button(p, "Copy my code", func(): Clip.copy(_man_offer.text); status.text = "Code copied (%d characters)" % _man_offer.text.length())
	_note(p, "2. Paste the host's reply here.")
	_man_reply_in = _code_box(p, true, "paste the host's reply")
	_button(p, "Connect", func():
		if _man_reply_in.text.strip_edges() == "":
			status.text = "Paste the host's reply first"
			return
		var err := RTCManager.manual_accept_answer(_man_reply_in.text)
		status.text = err if err != "" else "Connecting… (up to 25 seconds; progress is shown here)")
	_button(p, "Back", func():
		Session.forget()
		RTCManager.reset()
		_goto("manual"))

# host, in the lobby: paste a player's code, send back the reply
func _build_manual_host(p: Control) -> void:
	_man_box = VBoxContainer.new()
	p.add_child(_man_box)
	_note(_man_box, "Add a player: paste their code, then send them the reply.")
	_man_in = _code_box(_man_box, true, "paste the player's code")
	_button(_man_box, "Make reply", func():
		_set_code(_man_out, "")
		if RTCManager.manual_accept_join_offer(_man_in.text) < 0:
			status.text = RTCManager.last_error
		else:
			_man_out.placeholder_text = "preparing (a few seconds)…")
	_man_out = _code_box(_man_box, false, "the reply appears here")
	_button(_man_box, "Copy reply", func(): Clip.copy(_man_out.text); status.text = "Reply copied (%d characters)" % _man_out.text.length())

func _on_blob(_id: int, role: String, blob: String) -> void:
	if role == "offer":
		_set_code(_man_offer, blob)
	else:
		_set_code(_man_out, blob)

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
	_build_manual_host(p)
	_lobby_game = _note(p, "")
	_lobby_ready = CheckButton.new()
	_lobby_ready.text = "I am ready"
	_lobby_ready.toggled.connect(func(v): GameEngine.set_ready(v))
	p.add_child(_lobby_ready)
	_touch.append(_lobby_ready)
	_lobby_wait = _note(p, "Waiting for the host to start the game…")
	_lobby_pick = _make_picker(p)
	_button(_lobby_pick.box, "Start game", func(): _start_from(_lobby_pick))
	_button(_lobby_pick.box, "Load saved game…", func(): _goto("saves"))
	_rejoin_copy = _button(p, "Copy rejoin code", func():
		Clip.copy(Session.rejoin_code())
		status.text = "Rejoin code copied (keep it secret)")
	_invite_btn = _button(p, "Copy invite link", func():
		var srv := Session.bridge_url if Session.bridge_url != _standard_server() else ""
		var link := Session.make_invite_link(Session.page_base_url(), _current_room(), srv)
		Clip.copy(link)
		status.text = "Invite link copied for room %s. Anyone with it can ask to join this room." % _current_room())
	_code_btn = _button(p, "Copy room code", func():
		Clip.copy(_current_room())
		status.text = "Room code copied: %s" % _current_room())
	_button(p, "Leave room", func(): GameEngine.leave())

# ---- native builds offered by the web page (downloads/downloads.json next to index.html)
func _build_app() -> void:
	var p := _page_box("app")
	_note(p, "Install the app for a smoother experience. Android: allow installing from this source when asked.")
	_app_box = VBoxContainer.new()
	_app_box.add_theme_constant_override("separation", 6)
	p.add_child(_app_box)
	_button(p, "Back", func(): _goto("home"))

func _fetch_downloads() -> void:
	if not OS.has_feature("web"):
		return
	var page := Session.page_base_url()
	var base := Downloads.folder(page)
	if base == "":
		return
	var req := HTTPRequest.new()
	req.timeout = 8.0
	add_child(req)
	req.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray):
		req.queue_free()
		if result != HTTPRequest.RESULT_SUCCESS or code != 200:
			return
		var items := Downloads.parse(body.get_string_from_utf8(), page)
		if items.is_empty():
			return
		for it in items:
			_button(_app_box, "Download " + it.text, func(): OS.shell_open(it.url))
		_app_btn.visible = true)
	req.request(base + "downloads/downloads.json")

# ---- saved games (host side; a lobby host and an offline player are both "the host")
func _build_saves() -> void:
	var p := _page_box("saves")
	_note(p, "Saved games continue where you left off. The people in the room now take the saved human seats in the order they joined; empty seats are handled like players who left.")
	_saves_box = VBoxContainer.new()
	_saves_box.add_theme_constant_override("separation", 6)
	p.add_child(_saves_box)
	_button(p, "Import a save from the clipboard", func():
		Clip.paste(func(text: String, ok: bool):
			if not ok:
				status.text = "The browser did not allow reading the clipboard."
				return
			var d := SaveGame.parse(text)
			if d.has("error"):
				status.text = d.error
				return
			var w := SaveGame.write(d)
			status.text = str(w.error) if w.has("error") else "Imported"
			_refresh_saves()))
	_button(p, "Back", func(): _goto("lobby" if Session.hosting_room != "" or Session.manual else "bots"))

func _refresh_saves() -> void:
	for c in _saves_box.get_children():
		c.queue_free()
	var list := SaveGame.list_saves()
	if list.is_empty():
		_note(_saves_box, "No saved games yet. Use Save game in the game menu.")
	for e in list:
		var row := VBoxContainer.new()
		var l := Label.new()
		l.text = "%s - %s (%d of %d seats human)" % [e.name, str(e.saved).replace("T", " "), e.humans, e.players]
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		row.add_child(l)
		var hb := HBoxContainer.new()
		var load_b := Button.new()
		load_b.text = "Load"
		load_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		load_b.pressed.connect(func():
			var f := FileAccess.open(e.path, FileAccess.READ)
			var d := SaveGame.parse(f.get_as_text()) if f != null else {"error": "Could not read the save"}
			var err: String = d.error if d.has("error") else GameEngine.load_save(d)
			if err != "":
				status.text = err)
		hb.add_child(load_b)
		var del_b := Button.new()
		del_b.text = "Delete"
		del_b.pressed.connect(func():
			SaveGame.delete(e.path)
			_refresh_saves())
		hb.add_child(del_b)
		_touch.append(load_b)
		_touch.append(del_b)
		row.add_child(hb)
		_saves_box.add_child(row)

# ---- about: disclaimer, engine licenses, what each loaded pack says about its own license
const ABOUT_TEXT := "CardGamer is provided as is, without warranty of any kind. Use it at your own risk.\n\nOnline play connects players directly to each other (WebRTC). The people you play with can see your network address, as with any peer-to-peer game. A relay or signaling server only helps you find each other; it does not see the game. Do not share rejoin codes or relay passwords.\n\nGame mods and asset packs are made by their authors, are not reviewed or endorsed by this project, and keep their own licenses. Packs hold images, sounds and data only; mods run in a restricted Lua sandbox on the host's device only.\n\nThird-party software used: Godot Engine (MIT), the Lua GDExtension and Lua (MIT), godot-webrtc-native (MIT). Full texts below and in LICENSES.md."

func _build_about() -> void:
	var p := _page_box("about")
	var intro := _note(p, ABOUT_TEXT)
	intro.modulate = Color(1, 1, 1, 0.9)
	p.add_child(HSeparator.new())
	_note(p, "Content in use")
	_about_packs = _note(p, "")
	p.add_child(HSeparator.new())
	var box := VBoxContainer.new()
	box.visible = false
	p.add_child(box)
	var godot_txt := TextEdit.new()
	godot_txt.editable = false
	godot_txt.custom_minimum_size = Vector2(0, 260)
	godot_txt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(godot_txt)
	_button(p, "Show engine license texts", func():
		if godot_txt.text == "":
			godot_txt.text = about_engine_text()
		box.visible = not box.visible)
	_button(p, "Back", func(): _goto("home"))

# Godot ships its own license/copyright data; showing it satisfies the engine's notice requirement.
static func about_engine_text() -> String:
	var t := "Godot Engine %s\n\n" % Engine.get_version_info().get("string", "")
	t += Engine.get_license_text() + "\n\n"
	var info := Engine.get_license_info()
	for k in info.keys():
		t += "---- %s ----\n%s\n\n" % [k, info[k]]
	return t

# one line per pack: name, version and the license the pack declares (packs without one are marked)
static func about_pack_lines(manifests: Array) -> String:
	var lines := PackedStringArray()
	for m in manifests:
		if not (m is Dictionary):
			continue
		var lic := str(m.get("license", "")).strip_edges().left(200)
		lines.append("%s: %s" % [str(m.get("name", m.get("id", "?"))).left(60), lic if lic != "" else "no license stated"])
	return "\n".join(lines) if not lines.is_empty() else "(none)"

# ---------------------------------------------------------------- which page, and keeping it right
func _desired() -> String:
	if _page == "saves" and RTCManager.is_host:
		return "saves"
	if RTCManager.is_host and (Session.hosting_room != "" or Session.manual):
		return "lobby"
	if Session.connected and not RTCManager.is_host:
		return "lobby"
	if _connecting:
		return "connecting"
	return _page

func _pack_manifests() -> Array:
	var out: Array = []
	for m in mods:
		out.append({"name": m.get("name", m.get("id", "?")), "license": m.get("license", "")})
	for id in AssetStore.packs:
		out.append(AssetStore.packs[id].manifest)
	return out

func _apply(force: bool) -> void:
	var want := _desired()
	if want == "lobby":
		_connecting = false
	if want == _shown and not force:
		return
	_shown = want
	for n in _pages:
		_pages[n].visible = n == want
	if want == "saves":
		_refresh_saves()
	if want == "about":
		_about_packs.text = about_pack_lines(_pack_manifests())
	_head_name.visible = want == "home" or want == "online" or want == "manual" or want == "manual_join"
	_rejoin_btn.text = "Rejoin last room (%s)" % Session.room_code
	_rejoin_btn.visible = Session.has_room() and not RTCManager.is_host
	if want == "lobby":
		_lobby_sig = ""
		_refresh_lobby()
	_fit.call_deferred()

func _process(delta: float) -> void:
	_apply(false)
	_status_copy.visible = status.text.length() > 40   # long messages such as errors are the ones worth copying
	if _shown == "lobby":
		_lobby_clock += delta
		if _lobby_clock > 0.4:
			_lobby_clock = 0.0
			_refresh_lobby()

func _refresh_lobby() -> void:
	var host := RTCManager.is_host
	var room := Session.hosting_room if host else Session.room_code
	_man_box.visible = host and Session.manual
	_rejoin_copy.visible = not Session.manual
	_code_btn.visible = not Session.manual and room != ""
	_invite_btn.visible = not Session.manual and Session.page_base_url() != "" and room != ""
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
		_lobby_room.text = "Room %s" % room if room != "" else "Room (connected by codes)"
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
