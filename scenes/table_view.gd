extends Node2D
class_name TableView
# Client-side renderer for Lua games. It keeps a MODEL (which uids are in which zone, which
# identities this seat may know) that is updated by the host's ops, and drives the existing
# Card / CardGroup nodes towards it. Layout is adaptive: seats are spread on an ellipse around
# the table with the local seat at the bottom, sizes follow the viewport and the card count.

@export var card_scene: PackedScene
@export var card_group_scene: PackedScene

const LP := preload("res://scenes/layout_profile.gd")
const DROP_RADIUS := 220.0

var zones := {}        # zone name -> {"def": Dictionary, "group": CardGroup, "uids": Array}
var card_zone := {}    # uid -> zone name
var ident := {}        # uid -> {suit, rank} or {set, id, pub, ...}   (only what this seat is allowed to know)
var card_back := {}    # uid -> back reference the host sent ("set:key"), if the card has its own
var slot := {}         # uid -> seat that last moved it deliberately (for "around" layouts)
var cards := {}        # uid -> Card
var players: Array = []
var vars := {}
var prompt := {}
var finished := false

var _ops: Array = []
var _wait := 0.0
var _zone_counter := 0
var _toast_left := 0.0
var _deadline := 0.0
var _stage := ""
var _end_text := ""
var _hud_status: Label
var _hud_scores: Label
var _hud_toast: Label
var _hud_buttons: HFlowContainer
var _hud_end: Button
var _hud_net: Label
var _hud_menu: Button
var _menu_open: Node
var _hud_copy: Button
var _hud_layer: CanvasLayer
var _layout_raw: Dictionary = {}      # the mod's layout as sent by the host (all profiles)
var _profile: Dictionary = {}         # resolved for this screen
var force_viewport := Vector2.ZERO    # tests: pretend the screen has this size
var _panels := {}                     # seat -> PanelContainer (opponent portrayal)
var _panel_labels := {}               # seat -> Label
var _bar: HBoxContainer
var _panels_dirty := true
var _hud_sig := ""
var _board_rect := Rect2()            # where the board image is drawn (empty: no board)
var _board_spots := {}
var _board_node: TextureRect

func _ready() -> void:
	GameEngine.view = self
	_profile = LP.resolve({}, _vp())
	AssetStore.changed.connect(_refresh_faces)
	AssetStore.progress.connect(_on_pack_progress)
	_build_hud()
	get_viewport().size_changed.connect(_relayout_all)
	GameEngine.batch_ready.connect(_pull)
	GameEngine.undo_asked.connect(_on_undo_asked)
	Session.status.connect(_on_net_status)
	_pull()

func _pull() -> void:
	while not GameEngine.queue.is_empty():
		var b: Dictionary = GameEngine.queue.pop_front()
		_ops.append_array(b.ops)
		_ops.append({"op": "_digest", "d": b.digest})

func _process(delta: float) -> void:
	_wait = maxf(0.0, _wait - delta)
	var guard := 0
	while _wait <= 0.0 and not _ops.is_empty() and guard < 400:
		_apply(_ops.pop_front())
		guard += 1
	if _panels_dirty:
		_panels_dirty = false
		_refresh_panels()
	_update_hud(delta)

# ---------------------------------------------------------------- ops
func _apply(o: Dictionary) -> void:
	match o.op:
		"reset": _op_reset()
		"logall": _log = o.entries; _log_on = true; _log_cap()
		"log": _op_log(o)
		"players": players = o.players; _refresh_scores(); _rebuild_panels()
		"pinfo": _op_pinfo(o); _panels_dirty = true
		"zone": _op_zone(o)
		"move": _op_move(o); _panels_dirty = true
		"reveal": _op_reveal(o)
		"conceal": _op_conceal(o)
		"order": _op_order(o)
		"handrule": _host_has_rule = not (o.get("rule", []) as Array).is_empty()
		"destroy": _op_destroy(o); _panels_dirty = true
		"var": vars[o.key] = o.value; _refresh_scores()
		"pvar": _player(int(o.seat)).get_or_add("vars", {})[o.key] = o.value; _refresh_scores(); _panels_dirty = true
		"points": _player(int(o.seat))["points"] = int(o.points); _refresh_scores(); _panels_dirty = true
		"stage": _stage = str(o.get("label", o.name)); _send_saved_rule.call_deferred()
		"prompt": _op_prompt(o); _panels_dirty = true
		"playable": _op_playable(o)
		"buttons": _op_buttons(o)
		"layout": _op_layout(o)
		"sound": Sfx.play(str(o.name), float(o.volume) if o.get("volume") != null else -1.0)
		"msg": _toast(str(o.text), Color.WHITE)
		"error": _toast(str(o.text), Color(1, 0.55, 0.5))
		"pause": _wait = maxf(_wait, float(o.t))
		"end": _op_end(o)
		"_digest": _check_digest(str(o.d))

# ---- the game log (only games with log = true in Lua have one)
signal log_added(entry: Dictionary)
var _log: Array = []
var _log_on := false
const LOG_MAX := 1000

func _log_cap() -> void:
	while _log.size() > LOG_MAX:
		_log.pop_front()

func _op_log(o: Dictionary) -> void:
	_log_on = true
	var e := {"id": int(o.get("id", 0)), "text": str(o.get("text", "")), "kind": str(o.get("kind", "info")),
		"by": int(o.get("by", 0)), "stage": str(o.get("stage", ""))}
	if o.get("kind") == null:
		e.kind = "info"
	_log.append(e)
	_log_cap()
	log_added.emit(e)

func has_log() -> bool:
	return _log_on

var _log_open: Node = null
# ---- arranging one's own hand
var _hand_btn: Button
var _host_has_rule := false
var _rule_sent := false
const REORDER_RADIUS := 280.0

func _can_reorder(zname: String) -> bool:
	if finished or zname == "" or not zones.has(zname):
		return false
	var d: Dictionary = zones[zname].def
	return int(d.get("owner", 0)) == GameEngine.local_seat and str(d.get("visible", "")) == "owner" and d.get("reorder", true) != false

# a small button at the right end of my hand opens the arrange panel
func _place_hand_button(zname: String) -> void:
	if not _can_reorder(zname):
		if _hand_btn != null:
			_hand_btn.visible = false
		return
	if _hand_btn == null:
		_hand_btn = Button.new()
		_hand_btn.text = "⇅"
		_hand_btn.tooltip_text = "Arrange my hand"
		_hand_btn.focus_mode = Control.FOCUS_NONE
		_hand_btn.modulate = Color(1, 1, 1, 0.65)
		_hand_btn.pressed.connect(open_sort)
		_hud_layer.add_child(_hand_btn)
	var g: CardGroup = zones[zname].group
	var ui := _ui()
	var side := 40.0 * ui
	_hand_btn.add_theme_font_size_override("font_size", int(18.0 * ui))
	_hand_btn.custom_minimum_size = Vector2(side, side)
	_hand_btn.size = Vector2(side, side)
	var right := g.global_position.x
	var half := 0.0
	for c in g.cards:
		var card := c as Card
		var w := 100.0 * _unit() * 0.15
		var sp := card.get_node_or_null("Sprite2D") as Sprite2D
		if sp != null and sp.texture != null:
			w = sp.texture.get_size().x * card.scale_factor
		right = maxf(right, g.to_global(card.anchor_position).x + w * 0.5)
		half = maxf(half, w)
	var vp := _vp()
	_hand_btn.position = Vector2(clampf(right + 6.0 * ui, 0.0, vp.x - side), clampf(g.global_position.y - side * 0.6, 0.0, vp.y - side))
	_hand_btn.visible = not finished and zones[zname].uids.size() > 0

func has_own_hand() -> bool:
	for n in zones:
		if _can_reorder(n):
			return true
	return false

# what the game offers for arranging my hand (the Lua zone option `arrange`), {} when it says nothing
func arrange_spec() -> Dictionary:
	for n in zones:
		if _can_reorder(n):
			var a = zones[n].def.get("arrange")
			return a if a is Dictionary else {}
	return {}

# suits of the cards I know (for the sort panel)
func seen_suits() -> Array:
	var out: Array = []
	for uid in ident:
		var sv = ident[uid].get("suit")
		if sv is String and not out.has(sv):
			out.append(sv)
	return out

func send_sort_rule(rule: Array, once := false) -> void:
	GameEngine.submit("__sortrule", {"rule": rule})
	if once:   # sort now, but do not keep sorting new cards
		GameEngine.submit("__sortrule", {"rule": []})

func open_sort() -> void:
	if not has_own_hand():
		return
	var layer := CanvasLayer.new()
	layer.layer = 31
	add_child(layer)
	var p: Control = load("res://scenes/sort_panel.gd").new()
	p.view = self
	p.closed.connect(layer.queue_free)
	layer.add_child(p)

# the first time this match is on screen: a rule the player chose earlier is sent to the host
func _send_saved_rule() -> void:
	if _rule_sent or not has_own_hand():
		return
	_rule_sent = true
	var H := load("res://scenes/hand_rule.gd")
	var spec := arrange_spec()
	if not _host_has_rule and H.has_saved(GameEngine.game_id):
		GameEngine.submit("__sortrule", {"rule": H.build(H.load_state(GameEngine.game_id, spec), spec)})

func open_log() -> void:
	if not _log_on or (_log_open != null and is_instance_valid(_log_open)):
		return
	var layer := CanvasLayer.new()
	layer.layer = 31
	add_child(layer)
	var g: Control = load("res://scenes/game_log.gd").new()
	g.view = self
	g.closed.connect(layer.queue_free)
	layer.add_child(g)
	_log_open = layer

func _player(seat: int) -> Dictionary:
	return players[seat - 1] if seat >= 1 and seat <= players.size() else {}

func _op_pinfo(o: Dictionary) -> void:
	var p := _player(int(o.seat))
	if not p.is_empty():
		p["bot"] = bool(o.get("bot", false))
		p["away"] = bool(o.get("away", false))
		_refresh_scores()

func _op_reset() -> void:
	for z in zones.values():
		z.group.queue_free()
	for c in cards.values():
		c.queue_free()
	zones.clear(); card_zone.clear(); ident.clear(); slot.clear(); cards.clear(); card_back.clear()
	Net.cards.clear()
	_hint_zones.clear(); _hint_uids.clear()
	_layout_raw = {}
	_profile = LP.resolve({}, _vp())
	finished = false

func _op_zone(o: Dictionary) -> void:
	var g: CardGroup = card_group_scene.instantiate()
	_zone_counter += 1
	g.name = "zone_%d" % _zone_counter
	g.follow_face = false
	add_child(g)
	g.get_node("Center").visible = false
	zones[str(o.name)] = {"def": o, "group": g, "uids": []}
	_relayout(str(o.name))

func _op_move(o: Dictionary) -> void:
	var uid := int(o.uid)
	var zname := str(o.to)
	if not zones.has(zname):
		return
	if not cards.has(uid):
		_spawn(uid, zname)
	var old: String = card_zone.get(uid, "")
	if old != "" and zones.has(old):
		zones[old].uids.erase(uid)
	var z: Dictionary = zones[zname]
	var idx := clampi(int(o.get("index", z.uids.size() + 1)) - 1, 0, z.uids.size())
	z.uids.insert(idx, uid)
	card_zone[uid] = zname
	if o.has("suit") or o.has("set"):
		ident[uid] = _ident_of(o)
	else:
		ident.erase(uid)
	if o.get("back") != null:
		card_back[uid] = str(o.back)
	else:
		card_back.erase(uid)
	if o.get("by") != null:
		slot[uid] = int(o.by)
	_apply_face(uid)
	_apply_hint(uid)
	_relayout(zname)
	if old != "" and old != zname and zones.has(old):
		_relayout(old)

func _op_reveal(o: Dictionary) -> void:
	var uid := int(o.uid)
	ident[uid] = _ident_of(o)
	if cards.has(uid):
		_apply_face(uid)

func _op_conceal(o: Dictionary) -> void:
	var uid := int(o.uid)
	ident.erase(uid)
	if cards.has(uid):
		_apply_face(uid)

func _op_order(o: Dictionary) -> void:
	var zname := str(o.zone)
	if not zones.has(zname):
		return
	var list: Array = []
	for u in o.uids:
		list.append(int(u))
	zones[zname].uids = list
	_relayout(zname)

func _op_destroy(o: Dictionary) -> void:
	var touched := {}
	for u in o.uids:
		var uid := int(u)
		var zname: String = card_zone.get(uid, "")
		if zname != "" and zones.has(zname):
			zones[zname].uids.erase(uid)
			touched[zname] = true
		if cards.has(uid):
			var c: Card = cards[uid]
			if zname != "" and zones.has(zname):
				zones[zname].group.cards.erase(c)
			c.queue_free()
			cards.erase(uid)
		Net.cards.erase(uid)
		card_zone.erase(uid); ident.erase(uid); slot.erase(uid); card_back.erase(uid)
	for zname in touched:
		_relayout(zname)

# ---- playable-card hints (private to this seat; sent by the host) ----
var _hint_zones := {}     # zone name -> true: cards in these zones are glowing or dimmed
var _hint_uids := {}      # uid -> true: glowing

func _op_playable(o: Dictionary) -> void:
	_hint_zones.clear()
	_hint_uids.clear()
	for z in o.get("zones", []):
		_hint_zones[str(z)] = true
	for u in o.get("uids", []):
		_hint_uids[int(u)] = true
	for uid in cards:
		_apply_hint(uid)

func hint_of(uid: int) -> int:
	if finished or not _hint_zones.has(card_zone.get(uid, "")):
		return 0
	return 1 if _hint_uids.has(uid) else -1

func _apply_hint(uid: int) -> void:
	if cards.has(uid):
		(cards[uid] as Card).set_hint(hint_of(uid))

var _was_my_turn := false

func _op_prompt(o: Dictionary) -> void:
	prompt = o
	_deadline = Time.get_ticks_msec() / 1000.0 + float(o.timeout) if o.get("timeout") != null else 0.0
	var mine := _is_my_turn()
	if mine and not _was_my_turn and not finished and Sfx.your_turn:
		Sfx.play("your_turn")
	_was_my_turn = mine

# Buttons defined by the script for this seat (op "buttons": [{id, label, enabled, style, confirm}]).
# The host decides what is shown and enabled and re-checks every press, so this is only drawing.
func _op_buttons(o: Dictionary) -> void:
	for b in _hud_buttons.get_children():
		b.queue_free()
	if finished:
		return
	for d in o.get("list", []):
		var btn := Button.new()
		btn.text = str(d.get("label", d.get("id", "?")))
		btn.disabled = not bool(d.get("enabled", true))
		match str(d.get("style", "")):
			"primary": btn.add_theme_color_override("font_color", Color(1, 0.9, 0.5))
			"danger": btn.add_theme_color_override("font_color", Color(1, 0.55, 0.5))
		var id := str(d.id)
		var ask = d.get("confirm")
		btn.pressed.connect(func(): _press_button(id, str(ask) if ask != null else ""))
		_hud_buttons.add_child(btn)
	_hud_sig = ""          # re-measure the HUD next frame

# Host: a player asks to take their last move back. Nothing happens without the host's yes.
func _on_undo_asked(seat: int, pname: String, lost: int) -> void:
	var dlg := ConfirmationDialog.new()
	dlg.dialog_text = "%s asks to take back their last move.%s\nAllow it?" % [pname, "" if lost <= 1 else " (%d moves, theirs and the ones after, would be taken back)" % lost]
	dlg.confirmed.connect(func(): GameEngine.answer_undo(true))
	dlg.canceled.connect(func(): GameEngine.answer_undo(false))
	dlg.confirmed.connect(dlg.queue_free)
	dlg.canceled.connect(dlg.queue_free)
	add_child(dlg)
	dlg.popup_centered()

func _press_button(id: String, confirm_text: String) -> void:
	if confirm_text == "":
		GameEngine.submit("__button", {"id": id})
		return
	var dlg := ConfirmationDialog.new()
	dlg.dialog_text = confirm_text
	dlg.confirmed.connect(func(): GameEngine.submit("__button", {"id": id}))
	dlg.canceled.connect(dlg.queue_free)
	dlg.confirmed.connect(dlg.queue_free)
	add_child(dlg)
	dlg.popup_centered()

func _op_end(o: Dictionary) -> void:
	if _hand_btn != null:
		_hand_btn.visible = false
	finished = true
	for uid in cards:
		_apply_hint(uid)
	var names: Array = []
	for s in o.get("winners", []):
		names.append(str(_player(int(s)).get("name", "?")))
	_end_text = "Game over - " + ("winner: " + ", ".join(names) if not names.is_empty() else "no winner")
	if o.get("text") != null:
		_end_text += "\n" + str(o.text)
	_hud_end.visible = true
	for b in _hud_buttons.get_children():
		b.queue_free()

# the instruction for this seat: its own entry of prompt.labels, else the shared label, else the stage name
func _my_label() -> String:
	var labels = prompt.get("labels")
	if labels is Dictionary and labels.has(str(GameEngine.local_seat)):
		return str(labels[str(GameEngine.local_seat)])
	return str(prompt.label) if prompt.get("label") != null else _stage

func _is_done() -> bool:
	for s in prompt.get("done", []) if prompt.get("done") != null else []:
		if int(s) == GameEngine.local_seat:
			return true
	return false

func _is_my_turn() -> bool:
	for s in prompt.get("seats", []):
		if int(s) == GameEngine.local_seat:
			return true
	return false

# The host sends the same digest to every seat: zone contents as uid lists. Cheap and enough
# to catch any lost/duplicated op. On mismatch we ask for a full snapshot of our own view.
func digest() -> String:
	var names := zones.keys()
	names.sort()
	var out := ""
	for n in names:
		var ids: Array = []
		var all_known := true
		for u in zones[n].uids:
			ids.append(int(u))
			if not ident.has(int(u)):
				all_known = false
		if not all_known:
			ids.sort()          # somebody else's hand: only who is in it counts, not the order (it is private)
		var strs: Array = []
		for u in ids:
			strs.append(str(u))
		out += "%s=%s;" % [n, ",".join(strs)]
	return out

func _check_digest(d: String) -> void:
	if digest() != d:
		push_warning("table digest mismatch - requesting resync")
		GameEngine.request_view()

# ---------------------------------------------------------------- cards
func _spawn(uid: int, zname: String) -> void:
	var c: Card = card_scene.instantiate()
	c.use_assets = true
	c.face_up = false
	c.update_card_face()          # the sprite needs a texture before _ready()
	c.id = uid
	c.turn_speed = 6.0
	Net.cards[uid] = c
	add_child(c)
	c.global_position = zones[zname].group.global_position
	cards[uid] = c
	c.get_node("Highlight").visible = false   # glow only for playable cards

# what the host told us about a card: a standard card (suit, rank) and/or a custom one (set, id, pub)
func _ident_of(o: Dictionary) -> Dictionary:
	var d := {}
	if o.has("suit"):
		d["suit"] = str(o.suit)
		d["rank"] = int(o.rank)
	if o.has("set"):
		d["set"] = str(o.set)
		d["id"] = str(o.get("id", ""))
		d["pub"] = o.get("pub", {})
	return d

func _apply_face(uid: int) -> void:
	var c: Card = cards[uid]
	c.use_assets = true
	if ident.has(uid):
		var d: Dictionary = ident[uid]
		var key := AssetStore.ident_key(d)
		c.asset_set = key[0]
		c.asset_key = key[1]
		c.suit = str(d.get("suit", ""))
		c.rank = int(d.get("rank", 0))
		var pub = d.get("pub")
		c.label_text = str(pub.get("title", "")) if pub is Dictionary else ""
		if c.label_text == "" and d.has("set"):
			c.label_text = str(d.id).replace("_", " ")
		c.face_up = true
	else:
		c.face_up = false
		var zn: String = card_zone.get(uid, "")
		var ref := str(card_back.get(uid, ""))
		if ref == "" and zones.has(zn):
			ref = str(zones[zn].def.get("back", ""))
		c.back_ref = ref
		c.back_set = "std"
	c.update_card_face()

func _on_pack_progress(id: String, got: int, total: int) -> void:
	if got < 0:
		_toast("Card art '%s' could not be downloaded; placeholders are shown." % id, Color(1, 0.6, 0.5))
		return
	_hud_net.text = "" if got >= total else "Downloading card art '%s': %d%%" % [id, int(100.0 * float(got) / float(maxi(total, 1)))]

func _refresh_faces() -> void:
	_update_board()
	for n in zones:
		_relayout(n)
	for uid in cards:
		_apply_face(uid)

# ---------------------------------------------------------------- adaptive layout
func _vp() -> Vector2:
	return force_viewport if force_viewport != Vector2.ZERO else get_viewport_rect().size

func _unit() -> float:
	return LP.unit(_profile, _vp())

func _ui() -> float:      # scale for HUD text and buttons (from the logical screen size)
	return LP.ui_scale(_vp())

func _rel(seat: int) -> int:
	return posmod(seat - GameEngine.local_seat, maxi(GameEngine.seat_count, 1))

func _frame(seat: int) -> Dictionary:
	return LP.seat_frame(_profile, _rel(seat), GameEngine.seat_count, _vp())

func _num(d: Dictionary, key: String, fallback: float) -> float:
	var v = d.get(key)
	return float(v) if v != null else fallback

func _seat_anchor(a) -> Dictionary:
	if a is Dictionary:
		return {"r": _num(a, "r", 1.0), "lat": _num(a, "lat", 0.0)}
	match str(a):
		"inner": return {"r": 0.55, "lat": 0.0}
		"side": return {"r": 1.0, "lat": 1.0}
		_: return {"r": 1.0, "lat": 0.0}

func _global_anchor(a, vp: Vector2) -> Vector2:
	if a is String and str(a).begins_with("board:") and _board_spots.has(str(a).substr(6)):
		var pt := LP.spot_point(_board_rect, _board_spots[str(a).substr(6)])
		return Vector2(clampf(pt.x, vp.x * 0.08, vp.x * 0.92), clampf(pt.y, vp.y * 0.1, vp.y * 0.9))   # 'cover' can crop a spot away
	if a is Dictionary:
		return Vector2(_num(a, "x", 0.5) * vp.x, _num(a, "y", 0.5) * vp.y)
	match str(a):
		"left": return Vector2(vp.x * 0.14, vp.y * 0.5)
		"right": return Vector2(vp.x * 0.86, vp.y * 0.5)
		"top": return Vector2(vp.x * 0.5, vp.y * 0.18)
		"bottom": return Vector2(vp.x * 0.5, vp.y * 0.82)
		_: return vp / 2.0

# The board is part of the layout profile: board = { image = "pack/key", fit = "contain" | "cover" | "stretch" }.
# Its named spots can be used as zone anchors: anchor = "board:spot".
func _update_board() -> void:
	_board_spots = {}
	_board_rect = Rect2()
	var b = _profile.get("board")
	if _board_node == null:
		return
	if not b is Dictionary or str(b.get("image", "")) == "":
		_board_node.visible = false
		return
	var data := AssetStore.board(str(b.image), "mobile" if _vp().y > _vp().x else "desktop")   # the image follows the orientation, not the device class
	if data.is_empty():
		_board_node.visible = false
		return
	var tex: Texture2D = data.texture
	_board_rect = LP.board_rect(tex.get_size(), _vp(), str(b.get("fit", "contain")))
	_board_spots = data.spots
	_board_node.texture = tex
	_board_node.position = _board_rect.position
	_board_node.size = _board_rect.size
	_board_node.modulate = Color(1, 1, 1, clampf(float(b.get("opacity", 1.0)), 0.0, 1.0))
	_board_node.visible = true

func _op_layout(o: Dictionary) -> void:
	_layout_raw = o.get("profiles", {}) if o.get("profiles") is Dictionary else {}
	_relayout_all()

# screen size changed (rotation, window resize) or the layout arrived: re-pick the profile and redo everything
func _relayout_all() -> void:
	_profile = LP.resolve(_layout_raw, _vp(), players.size())
	_update_board()
	_rebuild_panels()
	_layout_hud()
	for n in zones:
		_relayout(n)

func _relayout(zname: String) -> void:
	var z: Dictionary = zones[zname]
	var d: Dictionary = z.def
	var g: CardGroup = z.group
	var vp := _vp()
	var unit := _unit()
	var owner := int(d.get("owner", 0))
	var mine := owner == GameEngine.local_seat
	var eff := LP.zone_opts(_profile, d, mine)
	z["eff"] = eff
	var shown := str(eff.get("as", "cards")) == "cards"
	g.visible = shown

	# position / orientation
	var anchor = eff.get("anchor", d.get("anchor"))
	if owner > 0:
		var f := _frame(owner)
		var anc := _seat_anchor(anchor)
		g.position = LP.seat_point(f, float(anc.r), float(anc.lat), vp)
		g.rotation = float(f.rot) if bool(eff.get("rotate", true)) else 0.0
	else:
		g.position = _global_anchor(anchor, vp)
		g.rotation = 0.0

	# size and spacing follow the screen and how many cards must fit
	var layout := str(eff.get("layout", d.get("layout", "stack")))
	var sc := _num(eff, "scale", _num(d, "scale", 0.15 if (mine or owner == 0) else 0.10)) * unit
	var n := maxi(z.uids.size(), 2)
	var base := _num(eff, "spread", 300.0 if mine else 120.0)
	g.curved = layout == "fan"
	g.x_offset = 0.0 if layout == "stack" or layout == "around" else minf(base, vp.x * 0.5 / (float(n) * sc))
	g.layout_fn = Callable(self, "_layout_around").bind(zname) if layout == "around" else Callable()
	g.set_scale_factor(sc)

	# nodes follow the model: parent, order, interactivity
	var list: Array = []
	for uid in z.uids:
		var c: Card = cards[uid]
		if c.get_parent() != g:
			g.move_card(c)
		c.drag_enabled = shown and (_may_touch(d, owner) or _can_reorder(zname))
		list.append(c)
	g.cards = list
	for i in list.size():
		g.move_child(list[i], i)
	g.layout_cards()
	_place_hand_button(zname)

func _may_touch(d: Dictionary, owner: int) -> bool:
	if finished:
		return false
	match str(d.get("interact", "owner")):
		"all": return d.get("click") != null or d.get("drop") != null
		"none": return false
		_: return owner == GameEngine.local_seat and (d.get("click") != null or d.get("drop") != null)

func _layout_around(zname: String) -> void:
	var g: CardGroup = zones[zname].group
	var u := _unit()
	var vp := _vp()
	for c in g.cards:
		var seat := int(slot.get(c.id, GameEngine.local_seat))
		# a card sits between the table centre and the seat that played it
		var f := _frame(seat)
		var towards: Vector2 = (f.base - vp / 2.0)
		var dir := Vector2(towards.x / maxf(vp.x * 0.38, 1.0), towards.y / maxf(vp.y * 0.36, 1.0))
		c.anchor_position = Vector2(dir.x * 120.0, dir.y * 90.0) * u
		c.anchor_rotation = 0.0

# ---------------------------------------------------------------- input from Card.gd
func card_clicked(card: Card) -> void:
	if finished:
		return
	var zname: String = card_zone.get(card.id, "")
	if zname == "":
		return
	var act = zones[zname].def.get("click")
	if act != null:
		GameEngine.submit(str(act), {"card": card.id, "zone": zname})

func card_dropped(card: Card) -> void:
	if finished:
		return
	var best := ""
	var best_d := DROP_RADIUS * _unit()
	var from: String = card_zone.get(card.id, "")
	for zname in zones:
		var d: Dictionary = zones[zname].def
		if d.get("drop") == null or zname == from:
			continue
		var dist: float = zones[zname].group.global_position.distance_to(card.global_position)
		if dist < best_d:
			best_d = dist
			best = zname
	if _can_reorder(from):
		var dh: float = zones[from].group.global_position.distance_to(card.global_position)
		if dh < REORDER_RADIUS * _unit() and (best == "" or dh < best_d):
			_reorder_drop(from, card)
			return
	if best != "":
		GameEngine.submit(str(zones[best].def.drop), {"card": card.id, "zone": best, "from": from})

# a card of my own hand was dropped on the hand: it goes where it was let go, and the host is told
func _reorder_drop(zname: String, card: Card) -> void:
	var z: Dictionary = zones[zname]
	var g: CardGroup = z.group
	var x: float = g.to_local(card.global_position).x
	var others: Array = []
	for u in z.uids:
		if int(u) != card.id:
			others.append(int(u))
	var idx := 0
	for u in others:
		if g.to_local((cards[u] as Card).global_position).x < x:
			idx += 1
	others.insert(idx, card.id)
	var cur: Array = []
	for u in z.uids:
		cur.append(int(u))
	if others != cur:
		z.uids = others
		GameEngine.submit("__reorder", {"zone": zname, "uids": others})
	_relayout(zname)

# ---------------------------------------------------------------- HUD
func _on_net_status(text: String, final: bool) -> void:
	_hud_net.text = "" if text == "Connected" else text
	if final:
		finished = true
		_end_text = text
		_hud_end.visible = true

func _build_hud() -> void:
	var bg := CanvasLayer.new()
	bg.layer = -10
	add_child(bg)
	var rect := ColorRect.new()
	rect.color = Color(0.07, 0.30, 0.17)
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.add_child(rect)
	_board_node = TextureRect.new()
	_board_node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_board_node.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_board_node.stretch_mode = TextureRect.STRETCH_SCALE
	_board_node.visible = false
	bg.add_child(_board_node)

	# Every HUD control is placed by _layout_hud() from the logical screen size (no anchors), and long
	# texts wrap instead of running off the screen.
	var hud := CanvasLayer.new()
	hud.layer = 10
	add_child(hud)
	_hud_layer = hud
	_hud_status = _hud_label(hud)
	_hud_scores = _hud_label(hud)
	_hud_scores.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hud_toast = _hud_label(hud)
	_hud_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hud_net = _hud_label(hud)
	_hud_net.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hud_net.modulate = Color(1, 0.8, 0.4)
	_hud_buttons = HFlowContainer.new()
	_hud_buttons.alignment = FlowContainer.ALIGNMENT_CENTER
	hud.add_child(_hud_buttons)
	_hud_copy = Button.new()
	_hud_copy.text = "Copy rejoin code"
	_hud_copy.visible = Session.room_code != ""
	_hud_copy.pressed.connect(func():
		load("res://scenes/clip.gd").copy(Session.rejoin_code())
		_toast("Rejoin code copied. Keep it secret: it lets its holder take your seat.", Color.WHITE))
	hud.add_child(_hud_copy)
	_hud_menu = Button.new()
	_hud_menu.text = "Menu"
	_hud_menu.pressed.connect(open_menu)
	hud.add_child(_hud_menu)
	_hud_end = Button.new()
	_hud_end.text = "Back to lobby" if multiplayer.is_server() else "Back to menu"
	_hud_end.visible = false
	_hud_end.pressed.connect(func():
		if multiplayer.is_server() and RTCManager.is_host and not multiplayer.get_peers().is_empty():
			GameEngine.end_match("The game is over")      # everybody returns to the lobby, the room stays open
		else:
			GameEngine.leave())
	hud.add_child(_hud_end)
	_bar = HBoxContainer.new()
	_bar.add_theme_constant_override("separation", 6)
	hud.add_child(_bar)
	_layout_hud()

# The in-game menu (Esc or the Menu button). Only one at a time; it sits above the HUD.
func open_menu() -> void:
	if _menu_open != null and is_instance_valid(_menu_open):
		return
	var layer := CanvasLayer.new()
	layer.layer = 30
	add_child(layer)
	var m: Control = load("res://scenes/game_menu.gd").new()
	m.view = self
	m.closed.connect(layer.queue_free)
	layer.add_child(m)
	_menu_open = layer

func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_L and _log_on:
		open_log()
		get_viewport().set_input_as_handled()
		return
	if e.is_action_pressed("ui_cancel"):
		open_menu()
		get_viewport().set_input_as_handled()

func _hud_label(parent: Node) -> Label:
	var l := Label.new()
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(l)
	return l

# ---------------------------------------------------------------- opponents and HUD placement
# Opponents are drawn as small panels. style "panel": one per seat, near that seat; "bar": a row of chips
# along the top (phones); "none": nothing. What a panel shows comes from profile.opponents.show.
func _opp_cfg() -> Dictionary:
	var o = _profile.get("opponents", {})
	return o if o is Dictionary else {}

func _style() -> String:
	return str(_opp_cfg().get("style", "panel"))

func _rebuild_panels() -> void:
	if _hud_layer == null:
		return
	for p in _panels.values():
		p.queue_free()
	_panels.clear()
	_panel_labels.clear()
	if _style() != "none":
		for seat in range(1, GameEngine.seat_count + 1):
			if seat == GameEngine.local_seat:
				continue
			var pc := PanelContainer.new()
			var l := Label.new()
			pc.add_child(l)
			pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
			l.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_panels[seat] = pc
			_panel_labels[seat] = l
	var order: Array = _panels.keys()
	order.sort_custom(func(a, b): return _rel(a) < _rel(b))
	for seat in order:
		var pc: PanelContainer = _panels[seat]
		if _style() == "bar":
			_bar.add_child(pc)
		else:
			_hud_layer.add_child(pc)
	_panels_dirty = true

func _panel_items() -> Array:
	var show = _opp_cfg().get("show", ["name", "points", "count"])
	return show if show is Array else ["name", "points", "count"]

func _zone_count(seat: int, base: String) -> int:
	var n := 0
	for zn in zones:
		var zd: Dictionary = zones[zn].def
		if int(zd.get("owner", 0)) == seat and (base == "" or str(zd.get("base", "")) == base):
			if base != "" or str((zones[zn].get("eff", {}) as Dictionary).get("as", "cards")) == "count":
				n += zones[zn].uids.size()
	return n

func _bar_chip_w() -> float:
	var n := maxi(_panels.size(), 1)
	return (_vp().x - 20.0 * _ui() - _menu_side() - 6.0 * float(n - 1)) / float(n)

# width the top row keeps free for the Menu button (only the opponent bar shares that row)
func _menu_side() -> float:
	if _style() != "bar" or _hud_menu == null:
		return 0.0
	return _hud_menu.get_combined_minimum_size().x + 10.0 * _ui()

func _panel_parts(seat: int) -> Array:
	var p := _player(seat)
	var parts: Array = []
	for item in _panel_items():
		var it := str(item)
		if it == "name":
			var nm := str(p.get("name", "Seat %d" % seat))
			if p.get("away", false):
				nm += " (away)"
			elif p.get("bot", false) and not (_style() == "bar" and _bar_chip_w() < 140.0):
				nm += " (bot)"           # a narrow chip has no room for the tag
			parts.append(nm)
		elif it == "points":
			parts.append("%d pts" % int(p.get("points", 0)))
		elif it == "count":
			for zn in zones:
				var zd: Dictionary = zones[zn].def
				if int(zd.get("owner", 0)) == seat and str((zones[zn].get("eff", {}) as Dictionary).get("as", "cards")) == "count":
					if not zones[zn].uids.is_empty():      # "pass 0" is just noise
						parts.append("%s %d" % [str(zd.get("label", zd.get("base", ""))), zones[zn].uids.size()])
		elif it.begins_with("count:"):
			var b := it.substr(6)
			parts.append("%s %d" % [b, _zone_count(seat, b)])
		elif it.begins_with("pvar:"):
			var k := it.substr(5)
			var pv = p.get("vars")
			if pv is Dictionary and pv.has(k):
				parts.append("%s %s" % [k, _fmt(pv[k])])
	return parts

func _refresh_panels() -> void:
	var cur: Array = prompt.get("seats", []) if prompt.get("seats") != null else []
	var vp := _vp()
	var ui := _ui()
	var bar := _style() == "bar"
	var n := maxi(_panels.size(), 1)
	var gap := 6.0
	var m := 10.0 * ui
	var pad := 5.0 * ui
	# phones: every chip gets an equal share of the width; narrow chips stack their items on separate lines
	var chip_w := (vp.x - 2.0 * m - _menu_side() - gap * float(n - 1)) / float(n)
	var sep := "\n" if not bar else "  ·  "      # chips wrap by themselves
	var fsz := int(14 * ui)
	for seat in _panels:
		var pc: PanelContainer = _panels[seat]
		var l: Label = _panel_labels[seat]
		var turn: bool = cur.has(seat) or cur.has(float(seat))
		var done_mark: bool = (prompt.get("done") != null and (prompt.done.has(seat) or prompt.done.has(float(seat)))) and not finished
		l.text = ("> " if turn and not finished else ("ok " if done_mark else "")) + sep.join(_panel_parts(seat))
		l.add_theme_font_size_override("font_size", fsz)
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, 0.45)
		sb.set_corner_radius_all(6)
		sb.set_content_margin_all(pad)
		sb.border_color = Color(1, 0.85, 0.3) if turn and not finished else Color(1, 1, 1, 0.15)
		sb.set_border_width_all(2)
		pc.add_theme_stylebox_override("panel", sb)
		if bar:
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			var inner := maxf(chip_w - 2.0 * pad - 4.0, 20.0)
			var ts := l.get_theme_font("font").get_multiline_string_size(l.text, HORIZONTAL_ALIGNMENT_LEFT, inner, fsz,
					-1, TextServer.BREAK_WORD_BOUND | TextServer.BREAK_MANDATORY)
			var cfont := l.get_theme_font("font")
			var clines := maxi(1, int(round(ts.y / maxf(cfont.get_height(fsz), 1.0))))
			l.custom_minimum_size = Vector2(inner, ceilf(float(clines) * (cfont.get_height(fsz) + float(l.get_theme_constant("line_spacing")))))
			pc.custom_minimum_size = Vector2(chip_w, 0.0)
			pc.size = pc.get_combined_minimum_size()
		else:
			l.autowrap_mode = TextServer.AUTOWRAP_OFF
			l.custom_minimum_size = Vector2.ZERO
			pc.custom_minimum_size = Vector2.ZERO
			var f := _frame(seat)
			var r := float(_opp_cfg().get("r", 0.78))
			var lat := float(_opp_cfg().get("lat", 0.0))
			var pos := LP.seat_point(f, r, lat, vp)
			pc.reset_size()
			pc.position = pos - pc.size / 2.0
	_layout_hud()

# Put a control at a side of the screen. x: "l"|"c"|"r", y: "t"|"m"|"b"; dx/dy are margins towards the inside.
# max_w limits the width (texts wrap), the control's own minimum size does the rest.
func _put(c: Control, x: String, y: String, dx: float, dy: float, max_w: float) -> Rect2:
	var vp := _vp()
	max_w = minf(max_w, vp.x)
	var sz: Vector2
	if c is Label:
		# measure the wrapped text ourselves: exact, and the same in every renderer
		var l := c as Label
		var font := l.get_theme_font("font")
		var fsz := l.get_theme_font_size("font_size")
		var flags := TextServer.BREAK_WORD_BOUND | TextServer.BREAK_MANDATORY
		var ts := font.get_multiline_string_size(l.text, HORIZONTAL_ALIGNMENT_LEFT, max_w, fsz, -1, flags)
		var w := minf(ceilf(ts.x) + 4.0, max_w)
		ts = font.get_multiline_string_size(l.text, HORIZONTAL_ALIGNMENT_LEFT, w, fsz, -1, flags)   # wrap at the real width
		var fh := font.get_height(fsz)
		var lines := maxi(1, int(round(ts.y / maxf(fh, 1.0))))
		var spacing := float(l.get_theme_constant("line_spacing"))      # Label adds this between lines
		sz = Vector2(w, ceilf(float(lines) * (fh + spacing)) if l.text != "" else 0.0)
	else:
		sz = c.get_combined_minimum_size()
		sz.x = minf(sz.x, max_w)
	if c is Label:
		c.custom_minimum_size = sz     # keeps Godot from resizing the label behind our back
	c.size = sz
	var px := dx if x == "l" else ((vp.x - sz.x) / 2.0 + dx if x == "c" else vp.x - sz.x - dx)
	var py := dy if y == "t" else ((vp.y - sz.y) / 2.0 + dy if y == "m" else vp.y - sz.y - dy)
	c.position = Vector2(px, py)
	return Rect2(c.position, sz)

# status line, scores, buttons and the opponent bar depend on the profile and the screen size
func _layout_hud() -> void:
	if _hud_layer == null or _hud_status == null:
		return
	_refresh_scores()        # texts first, then measure them
	var vp := _vp()
	var ui := _ui()
	var m := 10.0 * ui
	var fs := int(16 * ui)
	for l in [_hud_status, _hud_scores, _hud_toast, _hud_net]:
		l.add_theme_font_size_override("font_size", fs)
	for b in [_hud_copy, _hud_end]:
		b.add_theme_font_size_override("font_size", fs)
		b.custom_minimum_size.y = 40.0 * ui     # a comfortable touch target
	var mobile := str(_profile.get("class")) == "mobile"
	var top := m
	# the Menu button owns the top-right corner; everything on the top row keeps clear of it
	_hud_menu.add_theme_font_size_override("font_size", fs)
	_hud_menu.custom_minimum_size = Vector2(0.0, 40.0 * ui)
	_hud_menu.size = _hud_menu.get_combined_minimum_size()
	_hud_menu.position = Vector2(vp.x - _hud_menu.size.x - m, m)
	var side := _hud_menu.size.x + m
	if _style() == "bar":
		_bar.visible = true
		var bs := _bar.get_combined_minimum_size()
		_bar.size = Vector2(vp.x - 2.0 * m - side, bs.y)
		_bar.position = Vector2(m, top)
		top += bs.y + 4.0 * ui
	else:
		_bar.visible = false

	var mode := str(_profile.get("scores", "full"))
	_hud_scores.visible = mode != "hidden"
	var sc_w := 0.0
	if mobile:
		# the status takes the full width; scores sit under it on the right
		var r1 := _put(_hud_status, "l", "t", m, top, vp.x - 2.0 * m - (side if _style() != "bar" else 0.0))
		top = maxf(r1.end.y, m + _hud_menu.size.y if _style() != "bar" else 0.0) + 2.0 * ui
		if _hud_scores.visible:
			var r2 := _put(_hud_scores, "r", "t", m, top, vp.x * 0.7)
			top = r2.end.y + 2.0 * ui
		var r3 := _put(_hud_net, "c", "t", 0.0, top, vp.x - 2.0 * m)
		_hud_copy.size = _hud_copy.get_combined_minimum_size()
		_put(_hud_copy, "l", "b", m, m, vp.x * 0.5)
	else:
		if _hud_scores.visible:
			sc_w = _put(_hud_scores, "r", "t", m, maxf(top, m + _hud_menu.size.y + 4.0 * ui), vp.x * 0.3).size.x
		var r1 := _put(_hud_status, "l", "t", m, top, vp.x - maxf(sc_w, side) - 3.0 * m)
		var r3 := _put(_hud_net, "c", "t", 0.0, r1.end.y + 2.0 * ui, vp.x * 0.6)
		_put(_hud_copy, "l", "t", m, r1.end.y + 4.0 * ui, vp.x * 0.5)

	# bottom: action buttons above the toast, both clear of the hand
	var reserve := vp.y * 0.18 if mobile else 0.0
	var tr := _put(_hud_toast, "c", "b", 0.0, 40.0 * ui + reserve, vp.x - 2.0 * m)
	_hud_buttons.custom_minimum_size.x = 0.0
	_hud_buttons.size = Vector2(vp.x - 2.0 * m, 0.0)
	_hud_buttons.size = _hud_buttons.get_combined_minimum_size()
	_hud_buttons.size.x = vp.x - 2.0 * m
	var bottom := minf(vp.y - 100.0 * ui - reserve, (tr.position.y if _hud_toast.text != "" else vp.y) - 4.0 * ui)
	_hud_buttons.position = Vector2(m, bottom - _hud_buttons.size.y)
	_put(_hud_end, "c", "m", 0.0, 0.0, vp.x - 2.0 * m)

func _toast(text: String, color: Color) -> void:
	_hud_toast.text = text
	_hud_toast.modulate = color
	_toast_left = 3.0

func _refresh_scores() -> void:
	var lines: Array = []
	var compact := str(_profile.get("scores", "full")) == "compact"
	for k in vars:
		lines.append("%s: %s" % [str(k).capitalize(), _fmt(vars[k])])
	if not lines.is_empty():
		lines.append("")
	for p in players:
		if compact and int(p.seat) != GameEngine.local_seat:
			continue          # opponents are in the bar
		var tag := " (away)" if p.get("away", false) else (" (bot)" if p.get("bot", false) else "")
		var line := "%s%s%s: %d" % ["> " if int(p.seat) == GameEngine.local_seat else "", p.name, tag, int(p.points)]
		var pv = p.get("vars")
		if pv is Dictionary:
			for k in pv:
				line += "  %s=%s" % [k, _fmt(pv[k])]
		lines.append(line)
	if compact:       # one tidy line under the status instead of a tall block
		lines = lines.filter(func(x): return x != "")
		_hud_scores.text = "  ·  ".join(lines)
	else:
		_hud_scores.text = "\n".join(lines)

# JSON numbers arrive as floats: show whole numbers without ".0"
func _fmt(v) -> String:
	if v is float and v == floorf(v):
		return str(int(v))
	return str(v)

func _update_hud(delta: float) -> void:
	var status := _stage
	if finished:
		status = _end_text
	elif _is_my_turn():
		status = "YOUR TURN  -  %s" % _my_label()
		if _deadline > 0.0:
			status += "  (%ds)" % maxi(0, int(_deadline - Time.get_ticks_msec() / 1000.0))
	elif not prompt.get("seats", []).is_empty():
		var names: Array = []
		for s in prompt.seats:
			names.append(str(_player(int(s)).get("name", "?")))
		var head: String = str(prompt.wait_label) if prompt.get("wait_label") != null else _stage
		status = "%s  -  %swaiting for %s" % [head, "you are done, " if _is_done() else "", ", ".join(names)]
	_hud_status.text = status
	var sig := "%s|%s|%s|%d|%s" % [status, _hud_toast.text, _hud_net.text, _hud_buttons.get_child_count(), _hud_scores.text]
	if sig != _hud_sig:       # text changed: wrap and place again
		_hud_sig = sig
		_layout_hud()
	if _toast_left > 0.0:
		_toast_left -= delta
		if _toast_left <= 0.0:
			_hud_toast.text = ""
