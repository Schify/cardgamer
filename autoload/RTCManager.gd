extends Node
# Autoloaded as "RTCManager".
#
# Sets up a STAR topology over WebRTC: the host is always peer id 1 and is
# the only peer every client connects to (clients never connect to each
# other). This is exactly what WebRTCMultiplayerPeer needs — you just
# never call add_peer() between two non-host clients.
#
# Two ways to get the SDP/ICE handshake between a joining client and the
# host:
#   1) COORDINATION SERVER — a tiny signaling relay (see /bridge) forwards
#      offer/answer/candidates between host and client automatically.
#   2) MANUAL — if no coordination server is reachable, each side builds a
#      single copy-paste-able blob (base64 JSON containing the SDP *and*
#      all ICE candidates, gathered after ICE-gathering completes so
#      there's no live back-and-forth needed). Two blobs are exchanged by
#      hand: client's offer blob -> host, host's answer blob -> client.
#
# Once connected, game logic should talk over Godot's normal high-level
# multiplayer RPCs (@rpc annotated functions) — this class only gets the
# transport up and reports basic health (peer connect/disconnect, and a
# ping-based guess at whether a given peer link is direct or TURN-relayed).

signal peer_connected(id: int)
signal peer_disconnected(id: int)
signal signaling_status(text: String)
signal manual_blob_ready(remote_id: int, role: String, blob: String)  # role: "offer" or "answer"
signal relay_guess_updated(id: int, is_likely_relay: bool, avg_rtt_ms: float)
signal coordination_failed(reason: String)
signal room_created(code: String)  # host, coordination mode
signal joined_room(client_id: int)  # client, coordination mode

const HOST_ID := 1
const PING_INTERVAL_SEC := 2.0
const RTT_SAMPLE_WINDOW := 8
# Tune this for your network. Direct/STUN-assisted LAN or home connections
# are typically single-digit to ~60ms; a TURN relay hop routinely adds
# 60-150ms+ depending on relay location. This is a heuristic, not proof.
const RELAY_RTT_THRESHOLD_MS := 120.0

var ice_servers: Array = [
	{"urls": ["stun:stun.l.google.com:19302"]},
]

var is_host := false
var self_id := 0
var multiplayer_peer: WebRTCMultiplayerPeer
var player_names: Dictionary = {}  # peer_id -> String

var _next_manual_client_id := 2  # host hands these out when no coordination server is used
var _pending_handshakes: Dictionary = {}  # remote_id -> {pc, candidates, role, desc_type, sdp, done}
var _rtt_samples: Dictionary = {}         # peer_id -> Array[float]
var _ping_sent_at: Dictionary = {}        # peer_id -> ticks_msec
var _relay_guess: Dictionary = {}         # peer_id -> bool (true = probably TURN-relayed)

# Best-effort guess at whether a peer's link is going through a TURN relay.
# Defaults to false (assume direct) until enough ping samples come in —
# a few seconds after connecting. This is a heuristic based on RTT, not a
# ground-truth signal; see the caveats in the chat history / README.
# Average round-trip time to a peer in ms, or -1 until the first pong. Only the host has one per player.
func peer_ping(id: int) -> float:
	var samples: Array = _rtt_samples.get(id, [])
	if samples.is_empty():
		return -1.0
	var sum := 0.0
	for v in samples:
		sum += float(v)
	return sum / samples.size()

func is_peer_likely_relay(id: int) -> bool:
	return _relay_guess.get(id, false)

var _coord_socket := WebSocketPeer.new()
var _coord_connected := false
var _coord_ever_open := false
var _coord_connect_started_at := 0.0
const COORD_CONNECT_TIMEOUT_SEC := 6.0
var _coord_room_code := ""


func configure_turn(urls: Array, username: String, credential: String) -> void:
	ice_servers = [
		{"urls": ["stun:stun.l.google.com:19302"]},
		{"urls": urls, "username": username, "credential": credential},
	]


# Tear everything down so start_as_client()/start_as_host() can be called again
# (used by Session for reconnecting). Safe to call at any time.
func reset() -> void:
	var mp := get_tree().get_multiplayer()
	if mp.peer_connected.is_connected(_on_mp_peer_connected):
		mp.peer_connected.disconnect(_on_mp_peer_connected)
	if mp.peer_disconnected.is_connected(_on_mp_peer_disconnected):
		mp.peer_disconnected.disconnect(_on_mp_peer_disconnected)
	if multiplayer_peer != null:
		multiplayer_peer.close()
	mp.multiplayer_peer = null
	multiplayer_peer = null
	_coord_socket.close()
	_coord_socket = WebSocketPeer.new()
	_coord_connected = false
	_coord_ever_open = false
	_coord_connect_started_at = 0.0
	_pending_handshakes.clear()
	_rtt_samples.clear()
	_ping_sent_at.clear()
	_relay_guess.clear()
	_next_manual_client_id = 2
	self_id = 0
	is_host = false


# --- Host / client bootstrap --------------------------------------------

func start_as_host() -> void:
	is_host = true
	self_id = HOST_ID
	multiplayer_peer = WebRTCMultiplayerPeer.new()
	multiplayer_peer.create_server()
	get_tree().get_multiplayer().multiplayer_peer = multiplayer_peer
	_connect_mp_signals()
	set_process(true)

func start_as_client() -> void:
	is_host = false
	multiplayer_peer = WebRTCMultiplayerPeer.new()
	set_process(true)
	# self_id is intentionally NOT set here. In coordination mode the
	# bridge assigns the real id (see room_joined below); in manual mode
	# we pick a random one right before generating the offer. Locking in
	# create_client() too early, then changing self_id later, would leave
	# the WebRTCMultiplayerPeer configured with a stale id.

func _connect_mp_signals() -> void:
	var mp := get_tree().get_multiplayer()
	if not mp.peer_connected.is_connected(_on_mp_peer_connected):
		mp.peer_connected.connect(_on_mp_peer_connected)
	if not mp.peer_disconnected.is_connected(_on_mp_peer_disconnected):
		mp.peer_disconnected.connect(_on_mp_peer_disconnected)

func _finalize_client_id(id: int) -> void:
	if self_id != 0:
		return  # already finalized, don't reconfigure mid-handshake
	self_id = id
	multiplayer_peer.create_client(self_id)
	get_tree().get_multiplayer().multiplayer_peer = multiplayer_peer
	_connect_mp_signals()


# --- Coordination-server signaling (automatic) ---------------------------

func try_coordination_host(bridge_url: String) -> void:
	_coord_socket = WebSocketPeer.new()
	_coord_connected = false
	_coord_ever_open = false
	_coord_connect_started_at = Time.get_ticks_msec() / 1000.0
	var err = _coord_socket.connect_to_url(bridge_url)
	if err != OK:
		coordination_failed.emit("Could not reach bridge server (bad URL?)")
		return
	signaling_status.emit("Connecting to coordination server...")
	set_process(true)
	# once open, _process() sends create_room automatically (see below)

func try_coordination_join(bridge_url: String, room_code: String) -> void:
	_coord_room_code = room_code
	_coord_socket = WebSocketPeer.new()
	_coord_connected = false
	_coord_ever_open = false
	_coord_connect_started_at = Time.get_ticks_msec() / 1000.0
	var err = _coord_socket.connect_to_url(bridge_url)
	if err != OK:
		coordination_failed.emit("Could not reach bridge server (bad URL?)")
		return
	signaling_status.emit("Connecting to coordination server...")
	set_process(true)

func _coord_send(data: Dictionary) -> void:
	_coord_socket.send_text(JSON.stringify(data))

func _handle_coord_message(data: Dictionary) -> void:
	match data.get("type", ""):
		"room_created":
			room_created.emit(data.get("room", ""))
			signaling_status.emit("Room ready. Share the code with players.")
		"peer_join":
			# A client joined the bridge's room; host starts the handshake
			# by waiting for that client's offer (client is the initiator).
			var cid = int(data.get("client_id", 0))
			signaling_status.emit("Player connecting (id %d)..." % cid)
		"room_joined":
			var cid = int(data.get("client_id", 0))
			_finalize_client_id(cid)
			joined_room.emit(cid)
			_begin_client_offer(HOST_ID)
		"signal":
			var from_id = int(data.get("from", 0)) if data.get("from") != "host" else HOST_ID
			var payload: Dictionary = data.get("payload", {})
			_handle_incoming_signal(from_id, payload)
		"peer_left":
			var cid = int(data.get("client_id", 0))
			signaling_status.emit("Player %d disconnected during signaling" % cid)
		"error":
			coordination_failed.emit(str(data.get("message", "bridge error")))


# --- Manual (copy-paste) signaling ---------------------------------------

# CLIENT SIDE, step 1: build an offer blob to send to the host out-of-band.
func manual_create_join_offer() -> void:
	_finalize_client_id(randi_range(2, 2000000000))
	_begin_client_offer(HOST_ID)

# HOST SIDE, step 1: paste the client's offer blob, get back an answer blob.
func manual_accept_join_offer(blob: String) -> int:
	var parsed = _decode_blob(blob)
	if parsed == null:
		return -1
	var remote_id = _next_manual_client_id
	_next_manual_client_id += 1

	var pc := WebRTCPeerConnection.new()
	pc.initialize({"iceServers": ice_servers})
	multiplayer_peer.add_peer(pc, remote_id)

	_pending_handshakes[remote_id] = {
		"pc": pc, "candidates": [], "role": "answer", "done": false
	}
	pc.session_description_created.connect(_on_sdp_created.bind(remote_id))
	pc.ice_candidate_created.connect(_on_ice_candidate.bind(remote_id))

	# WebRTCPeerConnection has no separate create_answer() call — setting a
	# remote description of type "offer" makes it generate the answer on
	# its own and fire session_description_created(type="answer", ...).
	pc.set_remote_description("offer", parsed.get("sdp", ""))
	for c in parsed.get("candidates", []):
		pc.add_ice_candidate(c.get("media", ""), int(c.get("index", 0)), c.get("name", ""))
	return remote_id

# CLIENT SIDE, step 2: paste the host's answer blob to complete the connection.
func manual_accept_answer(blob: String) -> void:
	var parsed = _decode_blob(blob)
	if parsed == null:
		return
	var handshake = _pending_handshakes.get(HOST_ID)
	if handshake == null:
		return
	var pc: WebRTCPeerConnection = handshake["pc"]
	pc.set_remote_description("answer", parsed.get("sdp", ""))
	for c in parsed.get("candidates", []):
		pc.add_ice_candidate(c.get("media", ""), int(c.get("index", 0)), c.get("name", ""))


func _begin_client_offer(remote_id: int) -> void:
	var pc := WebRTCPeerConnection.new()
	pc.initialize({"iceServers": ice_servers})
	multiplayer_peer.add_peer(pc, remote_id)

	_pending_handshakes[remote_id] = {
		"pc": pc, "candidates": [], "role": "offer", "done": false
	}
	pc.session_description_created.connect(_on_sdp_created.bind(remote_id))
	pc.ice_candidate_created.connect(_on_ice_candidate.bind(remote_id))
	pc.create_offer()


func _on_sdp_created(type_: String, sdp: String, remote_id: int) -> void:
	var handshake = _pending_handshakes.get(remote_id)
	if handshake == null:
		return
	var pc: WebRTCPeerConnection = handshake["pc"]
	pc.set_local_description(type_, sdp)
	handshake["desc_type"] = type_
	handshake["sdp"] = sdp

func _on_ice_candidate(media: String, index: int, name: String, remote_id: int) -> void:
	var handshake = _pending_handshakes.get(remote_id)
	if handshake == null:
		return
	handshake["candidates"].append({"media": media, "index": index, "name": name})


func _handle_incoming_signal(from_id: int, payload: Dictionary) -> void:
	# Used by coordination mode: payload is {"type":"offer"/"answer", "sdp":..., "candidates":[...]}
	var type_ = payload.get("type", "")
	if type_ == "offer":
		# We are the host receiving a client's offer.
		var pc := WebRTCPeerConnection.new()
		pc.initialize({"iceServers": ice_servers})
		multiplayer_peer.add_peer(pc, from_id)
		_pending_handshakes[from_id] = {"pc": pc, "candidates": [], "role": "answer", "done": false}
		pc.session_description_created.connect(_on_sdp_created.bind(from_id))
		pc.ice_candidate_created.connect(_on_ice_candidate.bind(from_id))
		pc.set_remote_description("offer", payload.get("sdp", ""))
		for c in payload.get("candidates", []):
			pc.add_ice_candidate(c.get("media", ""), int(c.get("index", 0)), c.get("name", ""))
		# The answer is generated automatically by set_remote_description
		# above; _on_sdp_created will fire once it's ready.
		call_deferred("_flush_coord_signal_when_ready", from_id)
	elif type_ == "answer":
		var handshake = _pending_handshakes.get(from_id)
		if handshake == null:
			return
		var pc: WebRTCPeerConnection = handshake["pc"]
		pc.set_remote_description("answer", payload.get("sdp", ""))
		for c in payload.get("candidates", []):
			pc.add_ice_candidate(c.get("media", ""), int(c.get("index", 0)), c.get("name", ""))


func _flush_coord_signal_when_ready(remote_id: int) -> void:
	# Poll until this handshake's local description + full ICE gathering
	# is ready, then ship it over the coordination socket in one message.
	var handshake = _pending_handshakes.get(remote_id)
	if handshake == null or handshake.get("done", false):
		return
	var pc: WebRTCPeerConnection = handshake["pc"]
	if handshake.has("sdp") and pc.get_gathering_state() == WebRTCPeerConnection.GATHERING_STATE_COMPLETE:
		handshake["done"] = true
		_coord_send({
			"type": "signal",
			"target": remote_id,
			"from": "host" if is_host else self_id,
			"payload": {
				"type": handshake["desc_type"],
				"sdp": handshake["sdp"],
				"candidates": handshake["candidates"],
			},
		})
	else:
		call_deferred("_flush_coord_signal_when_ready", remote_id)


func _decode_blob(blob: String):
	var raw = Marshalls.base64_to_utf8(blob.strip_edges())
	if raw == "":
		return null
	var parsed = JSON.parse_string(raw)
	if not (parsed is Dictionary):
		return null
	return parsed

func _encode_blob(desc_type: String, sdp: String, candidates: Array) -> String:
	var payload = {"type": desc_type, "sdp": sdp, "candidates": candidates}
	return Marshalls.utf8_to_base64(JSON.stringify(payload))


# --- Per-frame: poll manual handshakes for gathering completion, ping peers

var _ping_timer := 0.0

func _process(delta: float) -> void:
	_coord_socket.poll()
	var coord_state = _coord_socket.get_ready_state()
	if coord_state == WebSocketPeer.STATE_OPEN and not _coord_connected:
		_coord_connected = true
		_coord_ever_open = true
		if is_host:
			_coord_send({"type": "create_room"})
		else:
			_coord_send({"type": "join_room", "room": _coord_room_code})
	if coord_state == WebSocketPeer.STATE_OPEN:
		while _coord_socket.get_available_packet_count() > 0:
			var packet = _coord_socket.get_packet().get_string_from_utf8()
			var parsed = JSON.parse_string(packet)
			if parsed is Dictionary:
				_handle_coord_message(parsed)
	elif coord_state == WebSocketPeer.STATE_CLOSED:
		if _coord_connected:
			# Was open, dropped mid-session.
			_coord_connected = false
		elif not _coord_ever_open and _coord_connect_started_at > 0.0:
			# Never got past the handshake at all — connect_to_url() only
			# queues the attempt, so this is the actual failure signal.
			_coord_connect_started_at = 0.0
			coordination_failed.emit("Bridge connection closed before it opened — check it's running and the URL/port are correct")
	elif coord_state == WebSocketPeer.STATE_CONNECTING and not _coord_ever_open and _coord_connect_started_at > 0.0:
		var elapsed = (Time.get_ticks_msec() / 1000.0) - _coord_connect_started_at
		if elapsed > COORD_CONNECT_TIMEOUT_SEC:
			_coord_connect_started_at = 0.0
			_coord_socket.close()
			coordination_failed.emit("Timed out waiting for the bridge server to respond")

	# Manual-mode: check each pending handshake for completed ICE gathering,
	# emit the copy-paste blob exactly once.
	for remote_id in _pending_handshakes.keys():
		var handshake = _pending_handshakes[remote_id]
		if handshake.get("done", false):
			continue
		if not handshake.has("sdp"):
			continue
		var pc: WebRTCPeerConnection = handshake["pc"]
		if pc.get_gathering_state() == WebRTCPeerConnection.GATHERING_STATE_COMPLETE:
			handshake["done"] = true
			var blob = _encode_blob(handshake["desc_type"], handshake["sdp"], handshake["candidates"])
			manual_blob_ready.emit(remote_id, handshake["role"], blob)

	_ping_timer += delta
	if _ping_timer >= PING_INTERVAL_SEC:
		_ping_timer = 0.0
		_send_pings()


func _send_pings() -> void:
	if multiplayer_peer == null:
		return
	for id in get_tree().get_multiplayer().get_peers():
		_ping_sent_at[id] = Time.get_ticks_msec()
		_ping_rpc.rpc_id(id)


# --- RPC-based ping (portable: works identically on native + web export) -

@rpc("any_peer", "call_remote", "unreliable")
func _ping_rpc() -> void:
	var sender = get_tree().get_multiplayer().get_remote_sender_id()
	_pong_rpc.rpc_id(sender)

@rpc("any_peer", "call_remote", "unreliable")
func _pong_rpc() -> void:
	var sender = get_tree().get_multiplayer().get_remote_sender_id()
	if not _ping_sent_at.has(sender):
		return
	var rtt = float(Time.get_ticks_msec() - _ping_sent_at[sender])
	var samples: Array = _rtt_samples.get(sender, [])
	samples.append(rtt)
	if samples.size() > RTT_SAMPLE_WINDOW:
		samples.pop_front()
	_rtt_samples[sender] = samples
	var avg = 0.0
	for v in samples:
		avg += v
	avg /= samples.size()
	var likely_relay = avg > RELAY_RTT_THRESHOLD_MS
	_relay_guess[sender] = likely_relay
	relay_guess_updated.emit(sender, likely_relay, avg)


func _on_mp_peer_connected(id: int) -> void:
	peer_connected.emit(id)

func _on_mp_peer_disconnected(id: int) -> void:
	peer_disconnected.emit(id)
	_rtt_samples.erase(id)
	_ping_sent_at.erase(id)
	player_names.erase(id)
