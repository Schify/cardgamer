extends Node
# Host-authoritative engine for Lua card games.
#  * Only the HOST runs Lua. Clients never need the Lua addon: they receive per-seat, already
#    redacted "ops" (reliable RPC) and render them in scenes/table_view.gd.
#  * Clients send actions (click/drop/button) to the host; the Lua mod validates them.
#  * The fast layer (Net.fx_drag, unreliable) still carries cosmetic drag motion only.
# Autoload order matters: RTCManager, Net, GameEngine.

signal batch_ready
signal undo_asked(seat: int, name: String, lost: int)   # host: a player asks to take back their last move

const MOD_DIRS := ["res://games", "user://mods"]
const CORE_FILES := ["res://lua/json.lua", "res://lua/cg_core.lua"]
const PT := preload("res://scenes/pack_transfer.gd")
const ModMeta := preload("res://scenes/mod_meta.gd")
const RoomState := preload("res://scenes/room_state.gd")
const SaveGame := preload("res://scenes/save_game.gd")
const TICK_SEC := 0.25
const GRACE_SEC := 20.0   # a dropped player's seat is held this long before a bot takes over

var active := false
var local_seat := 0
var seat_count := 0
var seat_names: Array = []
var view: Node = null           # TableView registers itself here
var queue: Array = []           # op batches waiting for the view: [{ops, digest}]

var mod_id := ""                # the running game (host)
var game_id := ""               # the running game's id on every device (used to remember per-game choices)
var mod_name := ""
var match_seats := 0            # count and options of the running match, reused by Restart (host)
var match_options := {}
var notice := ""                # one-shot text for the menu: why we are back there ("The host ended the match")
var bot_pace := "normal"        # host setting; see BOT_PACE
const BOT_PACE := {"slow": 1.2, "normal": 0.6, "fast": 0.2, "instant": 0.0}

var _vm: LuaVM
var _log: Array = []            # every state-changing call to Lua since the start: [{f, d, n}]   (host; this is the save game)
var _start_args := {}           # what `start` was called with                                                      (host)
var _replaying := false
var _mod := {}                  # the running game's mod.json entry (host), to rebuild the game for undo
var _undo_ask := {}             # pending request {seat, at}                (host)
var _undo_last := {}            # peer -> msec of their last request        (host)
var _peer_seat := {}            # peer id -> seat   (host only)
var _seat_peer := {}            # seat -> peer id   (host only; bots have none)
var _tick_acc := 0.0
var _last_view_req := 0
var _info := {}                 # what _begin() needs: {n, names, seat_of_peer}   (host)
var _peer_token := {}           # peer id -> token, from _hello                    (host)
var _token_seat := {}           # token -> seat, fixed when the match starts      (host)
var _pack_want := {}            # hash -> pack id we asked the host for                       (client)
var _pack_rx := {}              # hash -> PackTransfer.Receiver                                (client)
var _pack_sending := {}         # peer id -> true while a pack is being sent to them           (host)
var _barred := {}               # tokens of kicked players: they cannot take their seat back (host)
var room := {"rows": [], "game": {}}   # what the host last told us about the room (clients); the host builds it fresh
var lobby_choice := {}          # host: the game, count and options picked in the lobby, shown to everybody
var _ready_peers := {}          # peer id -> true: "I am ready" toggles (host)
var _room_acc := 0.0
var _grace := {}                # seat -> seconds left before a bot takes over    (host)

func _ready() -> void:
	RTCManager.peer_disconnected.connect(_on_peer_left)

# ---------- mods ----------
func list_mods() -> Array:
	var out: Array = []
	for base in MOD_DIRS:
		var d := DirAccess.open(base)
		if d == null:
			continue
		for sub in d.get_directories():
			var p := "%s/%s/mod.json" % [base, sub]
			if not FileAccess.file_exists(p):
				continue
			var m = JSON.parse_string(FileAccess.get_file_as_string(p))
			if m is Dictionary and m.has("id"):
				m["dir"] = "%s/%s" % [base, sub]
				out.append(m)
	return out

# ---------- host: start a match ----------
# A fresh Lua VM with the core and the game loaded. "" or an error text.
func _boot(mod: Dictionary) -> String:
	_vm = LuaVM.new()
	for f in CORE_FILES:
		var err := _vm.run(FileAccess.get_file_as_string(f))
		if err != "":
			return "Lua core failed: " + err
	var files := {}
	for f in mod.get("files", ["game.lua"]):
		files[f] = FileAccess.get_file_as_string("%s/%s" % [mod.dir, f])
	var loaded := _call("load", {"files": files, "entry": mod.get("entry", "game.lua")})
	if not loaded.get("ok", false):
		return "Mod failed to load: %s" % loaded.get("error", "?")
	return ""

# ---------- save games ----------
# The save is the record of every call the host made to the game (see SaveGame). Host only.
func can_save() -> bool:
	return multiplayer.is_server() and active and _vm != null and not _start_args.is_empty()

func make_save() -> Dictionary:
	if not can_save():
		return {}
	var digests := {}
	for seat in seat_count:
		for b in _call("view", {"seat": seat + 1}).get("batches", []):
			digests[str(seat + 1)] = str(b.digest)
	return SaveGame.make(mod_id, mod_name, _start_args, _log, digests, match_seats)

# Host: continue a saved game. The people here take the saved human seats in the order they joined (host first);
# human seats nobody takes are treated as players who left (a bot takes over where the game has one).
func load_save(data: Dictionary) -> String:
	if not multiplayer.is_server():
		return "Only the host can load a game"
	if not LuaVM.available():
		return "Install the Lua GDExtension addon on the host (clients don't need it)"
	var bad := SaveGame.validate(data)
	if bad != "":
		return bad
	var mod := {}
	for m in list_mods():
		if m.id == str(data.game):
			mod = m
	if mod.is_empty():
		return "This save is for the game '%s', which is not installed" % data.game
	var humans: Array = [1]
	var peers := Array(multiplayer.get_peers())
	peers.sort()
	humans.append_array(peers)
	var seats: Array = []
	var next := 0
	for p in data.start.players:
		if p.bot:
			seats.append({"name": p.name, "bot": true, "peer": 0})
		elif next < humans.size():
			seats.append({"name": p.name, "bot": false, "peer": humans[next]})
			next += 1
		else:
			seats.append({"name": p.name, "bot": false, "peer": 0})
	if next < humans.size():
		return "This game has %d human seats but %d people are here" % [next, humans.size()]
	var err := _boot(mod)
	if err != "":
		return err
	return _launch(mod, data.start.options, seats, int(data.start.seed), data.calls, data.digests)

# Returns "" on success or an error text. Works offline too (you + bots).
func start_match(want_id: String, want_seats := 0, want_options := {}) -> String:
	if not multiplayer.is_server():
		return "Only the host can start a match"
	if not LuaVM.available():
		return "Install the Lua GDExtension addon on the host (clients don't need it)"
	var mod := {}
	for m in list_mods():
		if m.id == want_id:
			mod = m
	if mod.is_empty():
		return "Unknown game '%s'" % want_id

	var humans: Array = [1]
	var peers := Array(multiplayer.get_peers())
	peers.sort()
	humans.append_array(peers)
	var pc := ModMeta.pick_count(mod, humans.size(), want_seats)
	if pc.error != "":
		return pc.error
	var n: int = pc.n
	var options := ModMeta.normalize_options(mod, want_options)

	var berr := _boot(mod)
	if berr != "":
		return berr

	# candidates: the humans in the order they joined (host first), then bots. The script may reorder them (game.seating).
	var cand: Array = []
	for i in n:
		if i < humans.size():
			cand.append({"name": str(RTCManager.player_names.get(humans[i], Session.player_name if humans[i] == 1 and Session.player_name != "" else "Player %d" % (i + 1))),
				"bot": false, "peer": humans[i]})
		else:
			cand.append({"name": "Bot %d" % (i - humans.size() + 1), "bot": true, "peer": 0})
	var plan := _call("plan", {"players": cand.map(func(c): return {"name": c.name, "bot": c.bot}), "options": options})
	if plan.has("error"):
		return str(plan.error)
	var order: Array = plan.get("order", [])
	if order.size() != n:
		return "The game could not seat the players"
	var seats: Array = []
	for i in n:
		seats.append(cand[int(order[i]) - 1])
	return _launch(mod, options, seats, randi(), [], {})
	return ""

# Seat the players and start (calls = []) or restore (calls = a saved log) the match. seats are in seat order:
# [{name, bot, peer}]. Returns "" or an error text.
func _launch(mod: Dictionary, options: Dictionary, seats: Array, seed: int, calls: Array, digests: Dictionary) -> String:
	var want_id := str(mod.id)
	var n := seats.size()
	var peers := Array(multiplayer.get_peers())
	_mod = mod
	mod_id = want_id
	mod_name = str(mod.get("name", want_id))
	match_seats = n
	match_options = options
	_peer_seat.clear()
	_seat_peer.clear()
	_token_seat.clear()
	_barred.clear()
	_grace.clear()
	_log.clear()
	_tick_acc = 0.0
	var players: Array = []
	var names: Array = []
	var seat_of_peer := {}
	for i in n:
		var seat := i + 1
		var c: Dictionary = seats[i]
		players.append({"name": c.name, "bot": c.bot})
		names.append(c.name)
		if not c.bot and int(c.peer) != 0:
			_peer_seat[c.peer] = seat
			_seat_peer[seat] = c.peer
			seat_of_peer[c.peer] = seat
			var tk: String = _peer_token.get(c.peer, "")
			if tk != "":
				_token_seat[tk] = seat
	# asset packs this game needs: mod.json "packs" (default: the standard deck), plus a pack.json in the mod folder
	var pack_ids: Array = []
	for pid in mod.get("packs", ["std"]):
		pack_ids.append(str(pid))
	for pid in AssetStore.packs:
		if str(AssetStore.packs[pid].path) == str(mod.dir) and not pack_ids.has(pid):
			pack_ids.append(pid)
	var info := {"n": n, "names": names, "seat_of_peer": seat_of_peer, "packs": AssetStore.describe(pack_ids), "game": want_id}
	_info = info
	_begin(info)
	for peer in peers:
		_begin_remote.rpc_id(peer, _info_for(peer))
	_start_args = {"players": players, "seed": seed, "options": options}
	if calls.is_empty():
		_dispatch(_call("start", _start_args))
		return ""
	# restoring: run the saved calls on the fresh game; nobody sees the ops, everybody gets a snapshot afterwards
	var err := _replay(calls)
	if err != "":
		return err
	for seat in n:
		var res := _call("view", {"seat": seat + 1})
		for b in res.get("batches", []):
			if digests.has(str(seat + 1)) and str(digests[str(seat + 1)]) != str(b.digest):
				return "This save no longer plays back the same (the game or the engine changed since it was saved)"
		_dispatch(res)
	# human seats nobody is sitting in: handled like players who did not come back
	for i in n:
		if not seats[i].bot and int(seats[i].peer) == 0:
			_dispatch(_call("event", {"name": "disconnect", "seat": i + 1}))
	return ""

func _replay(calls: Array) -> String:
	_replaying = true
	var r := _call("start", _start_args)
	if r.has("error"):
		_replaying = false
		return "Replay failed: " + str(r.error)
	for e in calls:
		for k in int(e.get("n", 1)):
			var res := _call(str(e.f), e.d)
			if res.has("error"):
				_replaying = false
				return "Replay failed: " + str(res.error)
	_replaying = false
	_log = calls.duplicate(true)
	return ""

# What one player is told when a match starts: the match, and which seat is THEIRS. The host says it outright;
# a client never works it out from its own connection id (which can differ from the id the host knows it by).
func _info_for(peer: int) -> Dictionary:
	var d := _info.duplicate()
	d["seat"] = int(_info.seat_of_peer.get(peer, 0))
	return d

func _begin(info: Dictionary) -> void:
	active = true
	seat_count = int(info.n)
	seat_names = info.names
	game_id = str(info.get("game", "")).left(48)
	local_seat = int(info.seat) if info.has("seat") else int(info.seat_of_peer.get(multiplayer.get_unique_id(), 0))
	print("[match] seat %d of %d (connection id %d)" % [local_seat, seat_count, multiplayer.get_unique_id() if multiplayer.multiplayer_peer != null else 0])
	if local_seat < 1 or local_seat > seat_count:
		push_error("no seat for this player in the match info")
		_back_to_menu.call_deferred("The host did not give you a seat. Join the room again.")
		return
	_sync_packs(info.get("packs", []))
	queue.clear()
	view = null
	Net.cards.clear()
	Net.groups.clear()
	get_tree().change_scene_to_file("res://scenes/match.tscn")

@rpc("authority", "call_remote", "reliable")
func _begin_remote(info: Dictionary) -> void:
	_begin(info)

# ---------- leaving, ending, restarting ----------
# Forget everything about the running match on this device (does not touch the connection).
func _reset_match() -> void:
	active = false
	view = null
	queue.clear()
	_vm = null
	_info = {}
	_peer_seat.clear()
	_seat_peer.clear()
	_grace.clear()
	_undo_ask = {}
	room = {"rows": [], "game": {}}
	_pack_want.clear()
	_pack_rx.clear()
	_pack_sending.clear()
	Net.cards.clear()
	Net.groups.clear()
	AssetStore.set_required([])

# Host: end the match for everybody but keep the room open: all return to the lobby (menu), a new game can be started.
func end_match(reason := "The host ended the match") -> void:
	if not multiplayer.is_server():
		return
	if not Array(multiplayer.get_peers()).is_empty():
		_match_over.rpc(reason)
	_back_to_menu(reason)

@rpc("authority", "call_remote", "reliable")
func _match_over(reason: String) -> void:
	_back_to_menu(reason)

func _back_to_menu(reason: String) -> void:
	_reset_match()
	notice = reason
	get_tree().change_scene_to_file("res://scenes/menu.tscn")

# Host: start the same game again with the people who are here.
func restart() -> String:
	if not multiplayer.is_server() or mod_id == "":
		return "Only the host can restart"
	return start_match(mod_id, match_seats, match_options)

# Leave for good: close the connection and forget the room. The host leaving closes the match for everybody.
func leave(reason := "") -> void:
	if multiplayer.is_server() and RTCManager.is_host and active and not Array(multiplayer.get_peers()).is_empty():
		_match_over.rpc("The host closed the room")
		await get_tree().create_timer(0.3).timeout        # let the message out before the link goes
	Session.forget()
	RTCManager.reset()
	_reset_match()
	notice = reason
	get_tree().change_scene_to_file("res://scenes/menu.tscn")

# Host: remove a player. They are told, their seat is taken over by a bot right away and they cannot rejoin this match.
func kick(seat: int) -> void:
	if not multiplayer.is_server() or _vm == null or not _seat_peer.has(seat):
		return
	var peer: int = _seat_peer[seat]
	_kicked.rpc_id(peer, "The host removed you from the match")
	_barred[str(_peer_token.get(peer, ""))] = true
	_peer_seat.erase(peer)
	_seat_peer.erase(seat)
	_grace.erase(seat)
	_dispatch(_call("event", {"name": "disconnect", "seat": seat}))
	await get_tree().create_timer(0.3).timeout
	if RTCManager.multiplayer_peer != null:
		RTCManager.multiplayer_peer.disconnect_peer(peer)

@rpc("authority", "call_remote", "reliable")
func _kicked(reason: String) -> void:
	Session.forget()
	RTCManager.reset()
	_back_to_menu(reason)

# Host: pace of the bots (BOT_PACE keys). Takes effect immediately.
func set_bot_pace(name: String) -> void:
	if not BOT_PACE.has(name):
		return
	bot_pace = name
	if multiplayer.is_server() and _vm != null:
		_call("config", {"bot_delay": BOT_PACE[name]})

# Who is in the match, for the menu: [{seat, name, me, peer, ping, relay, state}]  (ping -1 = unknown or a bot)
func roster() -> Array:
	var out: Array = []
	var rows := room_rows()
	for i in seat_count:
		var seat := i + 1
		var r := RoomState.row_for_seat(rows, seat)
		out.append({"seat": seat, "name": str(seat_names[i]) if i < seat_names.size() else "Seat %d" % seat,
			"me": seat == local_seat, "peer": int(_seat_peer.get(seat, 0)),
			"ping": float(r.get("ping", -1.0)), "relay": bool(r.get("relay", false)),
			"state": str(r.get("state", "")), "host": bool(r.get("host", false))})
	return out

# ---------- the room: who is here, how good their connection is ----------
# The host measures (RTCManager pings every peer) and broadcasts about once a second and on every change; clients display it.
func _server_up() -> bool:
	return RTCManager.is_host and multiplayer.is_server()

# Rows for the lobby and the in-game player list. Host: built from live data. Client: what the host sent.
func room_rows() -> Array:
	if _server_up():
		return _build_room().rows
	return room.rows

func room_game_text() -> String:
	var g: Dictionary = _build_room().game if _server_up() else room.game
	var labels := {}
	for m in list_mods():
		if str(m.get("id", "")) == str(g.get("id", "")):
			for od in ModMeta.option_defs(m):
				labels[od.id] = od.label
	return RoomState.game_text(g, labels)

func _build_room() -> Dictionary:
	var rows: Array = []
	var me := {"id": 1, "seat": 0, "name": Session.player_name if Session.player_name != "" else "Host", "host": true,
		"ready": true, "ping": 0.0, "relay": false, "state": "connected"}
	if active:
		me.seat = int(_peer_seat.get(1, 0))
	rows.append(me)
	for id in multiplayer.get_peers():
		rows.append({"id": id, "seat": int(_peer_seat.get(id, 0)), "name": str(RTCManager.player_names.get(id, "Player %d" % id)),
			"host": false, "ready": bool(_ready_peers.get(id, false)), "ping": RTCManager.peer_ping(id),
			"relay": RTCManager.is_peer_likely_relay(id), "link": RTCManager.link_label(id), "state": "connected"})
	if active:
		for seat in _grace:     # a dropped player whose seat is being held
			rows.append({"id": 0, "seat": int(seat), "name": str(seat_names[int(seat) - 1]) if int(seat) - 1 < seat_names.size() else "Seat %d" % seat,
				"host": false, "ready": false, "ping": -1.0, "relay": false, "state": "away"})
	var game := {}
	if active and mod_id != "":
		game = {"id": mod_id, "name": mod_name, "count": seat_count, "options": match_options}
	elif not lobby_choice.is_empty():
		game = lobby_choice
	return {"rows": rows, "game": game}

# Host: the lobby's picker, polled by the menu. Pushed to everybody when it changes.
func set_lobby_choice(c: Dictionary) -> void:
	if c == lobby_choice:
		return
	lobby_choice = c
	push_room()

func push_room() -> void:
	if not _server_up() or multiplayer.get_peers().is_empty():
		return
	var d := _build_room()
	_room_state.rpc(d)

@rpc("authority", "call_remote", "reliable")
func _room_state(d: Dictionary) -> void:
	if multiplayer.get_remote_sender_id() != 1:
		return
	room = RoomState.sanitize(d)

# Anybody: "I am ready" (only informative, the host decides when to start)
func set_ready(v: bool) -> void:
	if multiplayer.multiplayer_peer == null:
		return
	if multiplayer.is_server():
		_ready_peers[1] = v
		push_room()
	else:
		_set_ready.rpc_id(1, v)

@rpc("any_peer", "call_remote", "reliable")
func _set_ready(v: bool) -> void:
	if not multiplayer.is_server():
		return
	_ready_peers[multiplayer.get_remote_sender_id()] = v
	push_room()

func my_ready() -> bool:
	if _server_up():
		return true
	var id := multiplayer.get_unique_id() if multiplayer.multiplayer_peer != null else 0
	for r in room.rows:
		if int(r.id) == id:
			return bool(r.ready)
	return false

# ---------- asset packs ----------
# The host announces the packs a match needs (id, version, content hash). Built-in ones every client has;
# others are fetched from the host once and cached by hash, so a pack is downloaded at most once per device.
func _sync_packs(descr: Array) -> void:
	var ids: Array = []
	for d in descr:
		ids.append(str(d.id))
	AssetStore.set_required(ids)
	if multiplayer.is_server():
		return
	for d in AssetStore.missing(descr):
		var h := str(d.get("hash", ""))
		if h.length() == 64 and not _pack_want.has(h):
			_pack_want[h] = str(d.id)
			_req_pack.rpc_id(1, str(d.id), h)

@rpc("any_peer", "call_remote", "reliable")
func _req_pack(id: String, hash: String) -> void:
	if not multiplayer.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	if not _peer_seat.has(peer) or _pack_sending.has(peer):
		return           # only seated players, one transfer at a time
	var allowed := false
	for d in _info.get("packs", []):          # never serve anything the match did not announce
		if str(d.id) == id and str(d.get("hash", "")) == hash and not d.get("builtin", false):
			allowed = true
	if not allowed:
		return
	var bytes := AssetStore.export_bytes(id)
	if bytes.is_empty() or bytes.size() > PT.MAX_BYTES:
		return
	var parts: Array = PT.split(bytes)
	_pack_sending[peer] = true
	_pack_meta.rpc_id(peer, id, hash, bytes.size(), parts.size())
	for i in parts.size():
		if not _peer_seat.has(peer):
			break         # they left
		_pack_chunk.rpc_id(peer, hash, i, parts[i])
		if i % 6 == 5:
			await get_tree().process_frame      # do not flood the channel the game ops share
	_pack_sending.erase(peer)

@rpc("authority", "call_remote", "reliable")
func _pack_meta(id: String, hash: String, total: int, chunks: int) -> void:
	if not _pack_want.has(hash) or _pack_want[hash] != id:
		return
	var rx := PT.Receiver.new()
	var err := rx.begin(hash, total, chunks)
	if err != "":
		push_warning("pack %s refused: %s" % [id, err])
		_pack_want.erase(hash)
		return
	_pack_rx[hash] = rx

@rpc("authority", "call_remote", "reliable")
func _pack_chunk(hash: String, index: int, data: PackedByteArray) -> void:
	var rx = _pack_rx.get(hash)
	if rx == null:
		return
	var err: String = rx.add(index, data)
	var id: String = _pack_want.get(hash, "")
	if err != "":
		push_warning("pack %s failed: %s" % [id, err])
		_pack_rx.erase(hash)
		_pack_want.erase(hash)
		AssetStore.progress.emit(id, -1, 0)
		return
	AssetStore.progress.emit(id, rx.data.size(), rx.total)
	if rx.done():
		var r := AssetStore.install_bytes(rx.data, hash)
		if not r.get("ok", false):
			push_warning("pack %s rejected: %s" % [id, r.get("error", "?")])
			AssetStore.progress.emit(id, -1, 0)
		_pack_rx.erase(hash)
		_pack_want.erase(hash)

# ---------- identity and reconnection ----------
# A client announces its token whenever its link to the host comes up (lobby or mid-match).
func send_hello() -> void:
	if multiplayer.is_server():
		return
	_hello.rpc_id(1, Session.token, Session.player_name)

@rpc("any_peer", "call_remote", "reliable")
func _hello(token: String, pname: String) -> void:
	if not multiplayer.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	if token.length() < 16 or token.length() > 64:
		return
	_peer_token[peer] = token
	RTCManager.player_names[peer] = pname.strip_edges().left(24)
	push_room()
	if not active:
		return
	if _barred.has(token):
		_reject.rpc_id(peer, "The host removed you from this match")
		return
	if _token_seat.has(token):
		_rebind(peer, int(_token_seat[token]))
	else:
		_reject.rpc_id(peer, "A match is already in progress")

# The same player came back (new WebRTC peer id): give them their old seat and a fresh snapshot.
func _rebind(peer: int, seat: int) -> void:
	var old: int = _seat_peer.get(seat, 0)
	if old != 0 and old != peer:
		_peer_seat.erase(old)
		_info.seat_of_peer.erase(old)
		if multiplayer.multiplayer_peer != null:
			multiplayer.multiplayer_peer.disconnect_peer(old)   # half-open old link: drop it
	_peer_seat[peer] = seat
	_seat_peer[seat] = peer
	_info.seat_of_peer[peer] = seat
	_grace.erase(seat)
	_begin_remote.rpc_id(peer, _info_for(peer))
	_dispatch(_call("event", {"name": "reconnect", "seat": seat}))
	_dispatch(_call("view", {"seat": seat}))

@rpc("authority", "call_remote", "reliable")
func _reject(text: String) -> void:
	Session.stop(text)

# ---------- actions (clients -> host) ----------
func submit(action: String, args: Dictionary = {}) -> void:
	if not active:
		return
	if multiplayer.is_server():
		_handle_submit(1, action, args)
	else:
		_submit.rpc_id(1, action, args)

@rpc("any_peer", "call_remote", "reliable")
func _submit(action: String, args: Dictionary) -> void:
	if multiplayer.is_server():
		_handle_submit(multiplayer.get_remote_sender_id(), action, args)

func _handle_submit(peer: int, action: String, args: Dictionary) -> void:
	var seat: int = _peer_seat.get(peer, 0)
	if seat == 0 or _vm == null:
		return
	_dispatch(_call("action", {"seat": seat, "name": action, "args": args}))

# ---------- ops (host -> clients) ----------
func _dispatch(res: Dictionary) -> void:
	for line in res.get("log", []):
		print("[lua] ", line)
	if res.has("error"):
		push_error("[lua] " + str(res.error))
	for b in res.get("batches", []):
		var seat := int(b.seat)
		if seat == local_seat:
			_queue_batch(b.ops, b.digest)
		elif _seat_peer.has(seat):
			_ops.rpc_id(_seat_peer[seat], b.ops, b.digest)

@rpc("authority", "call_remote", "reliable")
func _ops(ops: Array, digest: String) -> void:
	_queue_batch(ops, digest)

func _queue_batch(ops: Array, digest: String) -> void:
	queue.append({"ops": ops, "digest": digest})
	batch_ready.emit()

# A client whose digest disagrees with the host's asks for a full snapshot of its own view.
func request_view() -> void:
	var now := Time.get_ticks_msec()
	if now - _last_view_req < 1500:
		return
	_last_view_req = now
	if multiplayer.is_server():
		_dispatch(_call("view", {"seat": local_seat}))
	else:
		_req_view.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func _req_view() -> void:
	if not multiplayer.is_server() or _vm == null:
		return
	var seat: int = _peer_seat.get(multiplayer.get_remote_sender_id(), 0)
	if seat > 0:
		_dispatch(_call("view", {"seat": seat}))

# ---------- host housekeeping ----------
func _process(delta: float) -> void:
	_room_acc += delta
	if _room_acc >= 1.0:
		_room_acc = 0.0
		push_room()
	if not active or _vm == null or not multiplayer.is_server():
		return
	for seat in _grace.keys():
		_grace[seat] -= delta
		if _grace[seat] <= 0.0:
			_grace.erase(seat)
			_dispatch(_call("event", {"name": "disconnect", "seat": seat}))
	_tick_acc += delta
	# fixed steps (not "however long the frame was") so a saved game replays exactly
	var steps := 0
	while _tick_acc >= TICK_SEC and steps < 8:
		_tick_acc -= TICK_SEC
		steps += 1
		_dispatch(_call("tick", {"dt": TICK_SEC}))
	if _tick_acc > TICK_SEC:
		_tick_acc = 0.0

func _on_peer_left(id: int) -> void:
	_peer_token.erase(id)
	_ready_peers.erase(id)
	if _server_up():
		push_room.call_deferred()
	if not active or _vm == null or not _peer_seat.has(id):
		return
	var seat: int = _peer_seat[id]
	_peer_seat.erase(id)
	_seat_peer.erase(seat)
	_grace[seat] = GRACE_SEC
	_dispatch(_call("event", {"name": "away", "seat": seat}))

func _call(fn: String, data: Dictionary) -> Dictionary:
	if not _replaying and active and SaveGame.LOGGED.has(fn):
		SaveGame.log_call(_log, fn, data)
	var raw := _vm.rpc(fn, JSON.stringify(data))
	var parsed = JSON.parse_string(raw)
	if parsed is Dictionary:
		return parsed
	return {"error": "bad reply from Lua: " + raw.left(200), "batches": [], "log": []}

# ---------- undo ----------
# Taking a move back means rebuilding the game from the saved record without that move and everything after it.
# The host decides: the host's own menu undoes at once, a player's request waits for the host's yes.
const UNDO_ASK_GAP_MS := 5000

# Where in the log the last move (of this seat, or of anybody with seat 0) is, and how many moves would go with it.
func undo_info(seat := 0) -> Dictionary:
	var idx := SaveGame.last_move(_log, seat)
	if idx < 0:
		return {"index": -1, "lost": 0}
	return {"index": idx, "lost": SaveGame.moves_after(_log, idx)}

func can_undo(seat := 0) -> bool:
	return multiplayer.is_server() and active and _vm != null and not _mod.is_empty() and int(undo_info(seat).index) >= 0

# Host. "" or an error text.
func undo(seat := 0, who := "The host") -> String:
	if not multiplayer.is_server() or not active or _vm == null or _mod.is_empty():
		return "Only the host can undo"
	var info := undo_info(seat)
	if int(info.index) < 0:
		return "There is no move to take back"
	var keep: Array = _log.slice(0, int(info.index))
	var err := _boot(_mod)
	if err != "":
		return err
	_tick_acc = 0.0
	err = _replay(keep)
	if err != "":
		return err
	for i in _start_args.players.size():
		if not _start_args.players[i].bot and not _seat_peer.has(i + 1):
			_dispatch(_call("event", {"name": "away" if _grace.has(i + 1) else "disconnect", "seat": i + 1}))
	var text := "%s took back %s" % [who, "a move" if int(info.lost) <= 1 else "%d moves" % int(info.lost)]
	for s in seat_count:
		_dispatch(_call("view", {"seat": s + 1}))
	for peer in Array(multiplayer.get_peers()):
		_undone.rpc_id(peer, text)
	_undone(text)
	return ""

@rpc("authority", "call_remote", "reliable")
func _undone(text: String) -> void:
	if view != null and view.has_method("_toast"):
		view._toast(text, Color.WHITE)

# A player asks the host to take back their last move.
func request_undo() -> void:
	if not active or multiplayer.is_server():
		return
	_req_undo.rpc_id(1)

@rpc("any_peer", "call_remote", "reliable")
func _req_undo() -> void:
	if not multiplayer.is_server() or not active:
		return
	var peer := multiplayer.get_remote_sender_id()
	var seat: int = _peer_seat.get(peer, 0)
	var now := Time.get_ticks_msec()
	if seat == 0 or (not _undo_ask.is_empty() and now - int(_undo_ask.get("at", 0)) < 60000) or now - int(_undo_last.get(peer, -UNDO_ASK_GAP_MS)) < UNDO_ASK_GAP_MS:
		_undo_answer.rpc_id(peer, "Not now: the host is busy with another request, try again in a moment")
		return
	_undo_last[peer] = now
	var info := undo_info(seat)
	if int(info.index) < 0:
		_undo_answer.rpc_id(peer, "You have no move to take back")
		return
	_undo_ask = {"seat": seat, "at": now}
	undo_asked.emit(seat, str(seat_names[seat - 1]), int(info.lost))

# Host: the answer to a request raised through undo_asked.
func answer_undo(allow: bool) -> void:
	if _undo_ask.is_empty():
		return
	var seat := int(_undo_ask.seat)
	_undo_ask = {}
	var peer: int = _seat_peer.get(seat, 0)
	if not allow:
		if peer != 0:
			_undo_answer.rpc_id(peer, "The host said no")
		return
	var err := undo(seat, str(seat_names[seat - 1]))
	if err != "" and peer != 0:
		_undo_answer.rpc_id(peer, err)

@rpc("authority", "call_remote", "reliable")
func _undo_answer(text: String) -> void:
	if view != null and view.has_method("_toast"):
		view._toast(text, Color(1, 0.8, 0.5))
