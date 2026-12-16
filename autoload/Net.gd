extends Node
# Two-layer card sync on top of RTCManager's star topology (host = peer 1).
#  FAST     : unreliable_ordered RPCs, cosmetic only (drag positions).
#  RELIABLE : host-authoritative actions (req -> validate -> apply on everyone),
#             plus snapshot/hash resync so game state never drifts.
# Offline (no peer): act() runs the action locally, so the game works unchanged.

const SUITS := ["hearts", "spades", "diamonds", "clubs"]
const ACTIONS := ["move", "flip", "release", "order"]
const FAST_MS := 33

var cards := {}   # id -> Card
var groups := {}  # group name -> CardGroup
var _last_fast := 0

func _ready():
	var t := Timer.new()
	t.wait_time = 3.0
	t.timeout.connect(_tick)
	add_child(t)
	t.start()

func is_online() -> bool:
	return multiplayer.multiplayer_peer is WebRTCMultiplayerPeer

func is_host() -> bool:
	return !is_online() or multiplayer.is_server()

func card_id(suit, rank) -> int:
	return SUITS.find(suit) * 16 + rank

# ---------- FAST layer (cosmetic, lossy) ----------
func send_drag(id, gpos):
	var now := Time.get_ticks_msec()
	if !is_online() or now - _last_fast < FAST_MS:
		return
	_last_fast = now
	fx_drag.rpc(id, gpos)

@rpc("any_peer", "unreliable_ordered")
func fx_drag(id, gpos):
	if multiplayer.is_server():  # star topology: host relays to the other clients
		var sender := multiplayer.get_remote_sender_id()
		for p in multiplayer.get_peers():
			if p != sender:
				fx_drag.rpc_id(p, id, gpos)
	var c = cards.get(id)
	if c:
		c.remote_drag(gpos)

# ---------- RELIABLE layer (host authoritative) ----------
func act(action: String, args: Array):
	if !is_online():
		callv("_" + action, args)
	elif multiplayer.is_server():
		apply.rpc(action, args)
	else:
		req.rpc_id(1, action, args)

@rpc("any_peer", "reliable")
func req(action: String, args: Array):
	if !multiplayer.is_server() or not action in ACTIONS:
		return
	# TODO rules check: whose turn / legal move, via multiplayer.get_remote_sender_id()
	apply.rpc(action, args)

@rpc("authority", "call_local", "reliable")
func apply(action: String, args: Array):
	if action in ACTIONS:
		callv("_" + action, args)

func _move(id, g):
	if !cards.has(id) or !groups.has(g):
		return
	cards[id].remote_until = 0
	groups[g].move_card(cards[id])

func _flip(id, up):
	var c = cards.get(id)
	if c:
		c.face_up = up
		c.update_card_face()

func _release(id, free, gpos):
	var c = cards.get(id)
	if !c or c.dragging:
		return
	c.remote_until = 0
	if free:
		c.anchor_position = c.get_parent().to_local(gpos)
	elif c.get_parent() is CardGroup:
		c.get_parent().layout_cards()

func _order(g, entries):  # entries: [[id, face_up], ...]
	if !groups.has(g):
		return
	var grp = groups[g]
	var list := []
	for e in entries:
		var c = cards.get(e[0])
		if !c:
			continue
		if c.get_parent() != grp:
			grp.move_card(c)
		c.face_up = e[1]
		c.update_card_face()
		list.append(c)
	grp.cards = list
	for i in list.size():
		grp.move_child(list[i], i)
	grp.layout_cards()

func shuffle(g):  # host only; everyone (host included) applies the resulting order
	if !is_host():
		return
	var list = g.cards.duplicate()
	list.shuffle()
	act("order", [str(g.name), list.map(func(c): return [c.id, c.face_up])])

# ---------- sync / anti-drift ----------
func _entries(g) -> Array:
	return g.cards.map(func(c): return [c.id, c.face_up])

func _snap() -> Array:
	var k = groups.keys()
	k.sort()
	return k.map(func(n): return [n, _entries(groups[n])])

func table_ready():
	if is_online() and !multiplayer.is_server():
		req_snapshot.rpc_id(1)

@rpc("any_peer", "reliable")
func req_snapshot():
	if multiplayer.is_server():
		apply_snapshot.rpc_id(multiplayer.get_remote_sender_id(), _snap())

@rpc("authority", "reliable")
func apply_snapshot(s):
	for e in s:
		_order(e[0], e[1])

func _tick():
	if GameEngine.active:
		return  # Lua games have per-seat hidden state; GameEngine does its own digest check
	if is_online() and multiplayer.is_server():
		check_hash.rpc(str(_snap()).hash())

@rpc("authority", "reliable")
func check_hash(h):
	if str(_snap()).hash() != h:
		req_snapshot.rpc_id(1)

@rpc("authority", "call_local", "reliable")
func start_game():
	cards.clear()
	groups.clear()
	get_tree().change_scene_to_file("res://scenes/game_manager.tscn")
