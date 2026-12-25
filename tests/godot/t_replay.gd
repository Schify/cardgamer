extends Node
# Replays recorded host batches (tests/fixtures/*.json, made by tests/lua/record_replay.lua) through the
# real TableView and checks, after every batch:
#   * the view's zone digest equals the host's digest
#   * every card node is in the right group, face-up exactly when its identity is known
#   * no hidden identity is known (no leaks)
#   godot --headless --path . res://tests/godot/t_replay.tscn
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	var dir := DirAccess.open("res://tests/fixtures")
	var files: Array = []
	if dir != null:
		for f in dir.get_files():
			if f.ends_with("_replay.json"):
				files.append(f)
	_check(not files.is_empty(), "replay fixtures found")
	# the same traffic on a desktop, a phone upright and a phone on its side
	for vp in [Vector2(1152, 648), Vector2(390, 844), Vector2(844, 390)]:
		for f in files:
			await _replay("res://tests/fixtures/" + f, vp)
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)

func _replay(path: String, vp: Vector2) -> void:
	var tag := "%s @%dx%d" % [path.get_file(), int(vp.x), int(vp.y)]
	GameEngine.active = true
	# fixtures named *_seatN_* are the view of seat N; the others are seat 1's
	var rx := RegEx.create_from_string("_seat(\\d)_")
	var sm := rx.search(path.get_file())
	GameEngine.local_seat = int(sm.get_string(1)) if sm != null else 1
	GameEngine.queue.clear()
	var batches = JSON.parse_string(FileAccess.get_file_as_string(path))
	GameEngine.seat_count = 0          # the number of seats is whatever the recorded game had (its first "players" op)
	if batches is Array:
		for b in batches:
			for o in b.ops:
				if o.op == "players" and GameEngine.seat_count == 0:
					GameEngine.seat_count = o.players.size()
	_check(GameEngine.seat_count >= 2, "%s: seat count read from the recording (%d)" % [tag, GameEngine.seat_count])
	_check(batches is Array and batches.size() > 0, "%s: loaded %d batches" % [tag, batches.size() if batches is Array else 0])
	if not batches is Array:
		return
	Sfx.played.clear()
	Sfx._last.clear()
	var view = load("res://scenes/match.tscn").instantiate()
	view.force_viewport = vp
	add_child(view)
	var mism := 0
	var hand_seen := false
	var problems: Array = []
	var checked := 0
	var last_btn: Array = []
	var btn_checks := 0
	var btn_bad := 0
	for b in batches:
		for o in b.ops:
			if o.op == "buttons":
				last_btn = o.list
		var ops: Array = b.ops.filter(func(o): return o.op != "pause")   # don't wait in real time
		GameEngine.queue.append({"ops": ops, "digest": b.digest})
		view._pull()
		var guard := 0
		while not view._ops.is_empty() and guard < 5000:
			await get_tree().process_frame
			guard += 1
		await get_tree().process_frame
		var shown: Array = view._hud_buttons.get_children().filter(func(n): return not n.is_queued_for_deletion())
		var same: bool = shown.size() == last_btn.size()
		for i in mini(shown.size(), last_btn.size()):
			same = same and shown[i].text == str(last_btn[i].label) and shown[i].disabled == (not bool(last_btn[i].enabled))
		if last_btn.size() > 0:
			btn_checks += 1
		if not same:
			btn_bad += 1
		checked += _visual_check(view, problems)
		_layout_check(view, vp, problems)
		if not hand_seen:
			hand_seen = _my_hand_check(view, vp, tag)
		if view.digest() != b.digest:
			mism += 1
			if mism <= 2:
				print("  digest mismatch\n    view: ", view.digest(), "\n    host: ", b.digest)
	await get_tree().process_frame
	_check(mism == 0, "%s: digest matched after all batches (%d mismatches)" % [tag, mism])
	_check(problems.is_empty(), "%s: %d card visuals consistent (%d problems)" % [tag, checked, problems.size()])
	for p in problems.slice(0, 5):
		print("  PROBLEM: ", p)
	_check(view.finished, "%s: the game's end was shown" % tag)
	var want_panels := 0 if str(view._profile.get("opponents", {}).get("style", "")) == "none" else GameEngine.seat_count - 1
	_check(view._panels.size() == want_panels, "%s: one opponent panel per opponent (%d of %d seats)" % [tag, view._panels.size(), GameEngine.seat_count])
	_check(view._profile.get("class") == ("mobile" if min(vp.x, vp.y) < 600.0 or vp.x < 720.0 else "desktop"), "%s: profile class matches the screen" % tag)
	var hints := 0
	for b in batches:
		for o in b.ops:
			if o.op == "playable" and not o.uids.is_empty():
				hints += 1
	_check(hints > 0, "%s: contains playable hints (%d); re-record fixtures if this fails" % [tag, hints])
	if path.contains("hearts_replay"):
		# the hand of a finished game is empty: the rules of arranging only need the zone definitions
		_check(not view.has_own_hand(), "%s: nothing can be rearranged once the game is over" % tag)
		view.finished = false
		_check(view.has_own_hand(), "%s: the player has a hand they may arrange" % tag)
		view.finished = true

	_check(btn_bad == 0, "%s: the HUD buttons always match the host's (%d mismatches, %d non-empty states)" % [tag, btn_bad, btn_checks])
	if path.contains("hearts_replay"):
		_check(btn_checks > 0, "%s: the traffic contains script-defined buttons" % tag)
	var wants_log := 0
	for b in batches:
		for o in b.ops:
			if o.op == "log":
				wants_log += 1
	if wants_log > 0:
		_check(view.has_log() and view._log.size() > 0, "%s: the game log was filled (%d entries of %d sent)" % [tag, view._log.size(), wants_log])
	var wants_sound := 0
	for b in batches:
		for o in b.ops:
			if o.op == "sound":
				wants_sound += 1
	if wants_sound > 0:
		_check(Sfx.played.size() > 0, "%s: sound ops reached the player (%d in the traffic)" % [tag, wants_sound])
	_check(hand_seen, "%s: my hand was on screen at some point and was placed correctly" % tag)
	view.queue_free()
	await get_tree().process_frame

# wherever I sit, my own hand is at the bottom of MY screen, upright, and mine to play; other seats' hands are not drawn there.
# Returns true once it has looked at a hand.
func _my_hand_check(view, vp: Vector2, tag: String) -> bool:
	for zn in view.zones:
		var z = view.zones[zn]
		var d: Dictionary = z.def
		if int(d.get("owner", 0)) == GameEngine.local_seat and str(d.get("visible")) == "owner" and z.uids.size() >= 5:
			var g: CardGroup = z.group
			_check(view._rel(GameEngine.local_seat) == 0, "%s: my seat is at relative position 0" % tag)
			_check(g.position.y > vp.y * 0.55 and absf(g.rotation) < 0.01, "%s: my hand (%s) is at the bottom, upright (y %d of %d, rot %.2f)" % [tag, zn, int(g.position.y), int(vp.y), g.rotation])
			_check(view._may_touch(d, GameEngine.local_seat), "%s: my hand can be played" % tag)
			var other_seen := false
			for on in view.zones:
				var od: Dictionary = view.zones[on].def
				var ow := int(od.get("owner", 0))
				if ow > 0 and ow != GameEngine.local_seat and str(od.get("visible")) == "owner":
					other_seen = true
					_check(not view._may_touch(od, ow), "%s: %s cannot be played by me" % [tag, on])
					_check(view.zones[on].group.position.y < vp.y * 0.55 or view.zones[on].group.rotation != 0.0 or view._rel(ow) != 0, "%s: %s is not in my place" % [tag, on])
			_check(other_seen, "%s: there were other hands to compare with" % tag)
			return true
	return false

func _visual_check(view, problems: Array) -> int:
	var checked := 0
	for zn in view.zones:
		var z = view.zones[zn]
		var g: CardGroup = z.group
		if g.cards.size() != z.uids.size():
			problems.append("%s: group.cards %d vs uids %d" % [zn, g.cards.size(), z.uids.size()])
		var owner := int(z.def.get("owner", 0))
		for uid in z.uids:
			var c: Card = view.cards[uid]
			var known: bool = view.ident.has(uid)
			checked += 1
			if c.face_up != known:
				problems.append("%s uid %d face_up %s but identity known %s" % [zn, uid, c.face_up, known])
			if owner > 0 and owner != GameEngine.local_seat and str(z.def.get("visible")) == "owner" and known:
				problems.append("LEAK in %s uid %d" % [zn, uid])
			var want: int = view.hint_of(uid)
			if c.hint != want:
				problems.append("%s uid %d hint %d, expected %d" % [zn, uid, c.hint, want])
			if c.hint > 0 and not (view._hint_uids.has(uid) and view._hint_zones.has(zn)):
				problems.append("%s uid %d glows without a hint" % [zn, uid])
			if c.get_parent() != g:
				problems.append("%s uid %d parented wrongly" % [zn, uid])
	return checked

# every visible zone and every panel must be on the screen
func _layout_check(view, vp: Vector2, problems: Array) -> void:
	var mr := Rect2(view._hud_menu.position, view._hud_menu.size)
	if mr.position.x < -1.0 or mr.position.y < -1.0 or mr.end.x > vp.x + 1.0 or mr.end.y > vp.y + 1.0:
		problems.append("the Menu button is off screen: %s in %s" % [mr, vp])
	for pn in view._panels.values():
		if pn.visible and Rect2(pn.global_position, pn.size).intersects(mr.grow(-1.0)):
			problems.append("an opponent panel overlaps the Menu button at %s" % vp)
	var br := Rect2(view._hud_buttons.position, view._hud_buttons.size)
	if view._hud_buttons.get_child_count() > 0 and (br.position.x < -1.0 or br.position.y < -1.0 or br.end.x > vp.x + 1.0 or br.end.y > vp.y + 1.0):
		problems.append("script buttons are off screen: %s in %s" % [br, vp])
	for zn in view.zones:
		var z = view.zones[zn]
		var g: CardGroup = z.group
		if not g.visible:
			continue
		var p: Vector2 = g.position
		if p.x < 0.0 or p.y < 0.0 or p.x > vp.x or p.y > vp.y:
			problems.append("zone %s is off screen at %s (screen %s)" % [zn, p, vp])
	for seat in view._panels:
		var pc: Control = view._panels[seat]
		if view._style() == "panel":
			var r := Rect2(pc.position, pc.size)
			if r.position.x < -1.0 or r.position.y < -1.0 or r.end.x > vp.x + 1.0 or r.end.y > vp.y + 1.0:
				problems.append("panel of seat %d is off screen: %s (screen %s)" % [seat, r, vp])
