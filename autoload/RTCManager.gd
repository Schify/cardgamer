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
signal link_state(remote_id: int, text: String)          # human-readable progress of a link while it is being set up
signal connection_failed(remote_id: int, reason: String) # a link that was being set up did not come up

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

# ---- which kinds of ICE candidates this device offers and accepts ("auto" | "relay" | "direct")
# "relay": only TURN candidates are used, so the link is certainly relayed. "direct": relay candidates are dropped.
# The WebRTC classes expose no "which path won", so forcing a policy is the one way to be sure what a link is.
var ice_policy := "auto"
var _remote_types: Dictionary = {}   # peer id -> {"host": n, "srflx": n, "relay": n, ...} of what that peer offered us

static func candidate_type(line: String) -> String:
	var i := line.find(" typ ")
	if i < 0:
		return ""
	var rest := line.substr(i + 5).strip_edges()
	return rest.split(" ")[0].to_lower()

static func policy_allows(policy: String, typ: String) -> bool:
	match policy:
		"relay":
			return typ == "relay"
		"direct":
			return typ != "relay"
	return true

# an SDP without the candidate lines this policy does not allow
static func filter_sdp(sdp: String, policy: String) -> String:
	if policy == "auto" or not sdp.contains("a=candidate:"):
		return sdp
	var out: PackedStringArray = []
	for l in sdp.split("\n"):
		var t := l.strip_edges()
		if t.begins_with("a=candidate:") and not policy_allows(policy, candidate_type(t)):
			continue
		out.append(l)
	return "\n".join(out)

static func filter_candidates(cands: Array, policy: String) -> Array:
	if policy == "auto":
		return cands
	return cands.filter(func(c): return policy_allows(policy, candidate_type(str(c.get("name", "")))))

# counts of candidate types in a list and an SDP
static func count_types(cands: Array, sdp := "") -> Dictionary:
	var n := {}
	for c in cands:
		var t := candidate_type(str(c.get("name", "")))
		if t != "":
			n[t] = int(n.get(t, 0)) + 1
	for l in sdp.split("\n"):
		var t2 := l.strip_edges()
		if t2.begins_with("a=candidate:"):
			var k := candidate_type(t2)
			if k != "":
				n[k] = int(n.get(k, 0)) + 1
	return n

# "relay" / "direct" when we know, "" when it is only a guess. A link is certainly relayed when either side offers only relay
# candidates; it is certainly direct only when our own policy forbids relays.
func link_kind(id: int) -> String:
	if ice_policy == "relay":
		return "relay"
	var t: Dictionary = _remote_types.get(id, {})
	if not t.is_empty() and int(t.get("relay", 0)) == t.values().reduce(func(a, b): return a + b, 0):
		return "relay"
	if ice_policy == "direct":
		return "direct"
	return ""

func _note_remote(id: int, cands: Array, sdp := "") -> void:
	_remote_types[id] = count_types(cands, sdp)

# What to show next to a player: "relay", "direct", "probably relay" or "" (looks direct).
func link_label(id: int) -> String:
	var k := link_kind(id)
	if k != "":
		return k
	return "probably relay" if is_peer_likely_relay(id) else ""

func is_peer_likely_relay(id: int) -> bool:
	return _relay_guess.get(id, false)

const LINK_TIMEOUT_SEC := 25.0      # after both descriptions are exchanged, the link should be up within this
const CONN_NAMES := ["new", "connecting", "connected", "disconnected", "failed", "closed"]
const GATHER_NAMES := ["new", "gathering", "complete"]
const FAIL_HINT := " If you are on different networks (for example a phone on mobile data), a relay (TURN) server is usually needed: see 'Server address' on the Play online page."

# Is a WebRTC implementation present in this build? Desktop and Android need the godot-webrtc-native extension;
# the web export has WebRTC built in. Without it nothing below can work, and Godot may only print obscure errors.
static func webrtc_available() -> bool:
	var pc := WebRTCPeerConnection.new()
	var err := pc.initialize({"iceServers": []})
	return err == OK

var last_error := ""                # why the last manual step was refused ("" = it was not)

func _log(text: String) -> void:
	print("[rtc] ", text)

var _coord_socket := WebSocketPeer.new()
var _coord_connected := false
var _coord_ever_open := false
var _coord_connect_started_at := 0.0
const COORD_CONNECT_TIMEOUT_SEC := 6.0
var _coord_room_code := ""
var _coord_url := ""


var _user_ice: Array = []    # relay entered by the player in the menu
var _bridge_ice: Array = []  # relay handed out by the signaling bridge (short-lived credentials)


func configure_turn(urls: Array, username: String, credential: String) -> void:
	_user_ice = [{"urls": urls, "username": username, "credential": credential}]
	_rebuild_ice()


func _rebuild_ice() -> void:
	ice_servers = [{"urls": ["stun:stun.l.google.com:19302"]}]
	ice_servers.append_array(_user_ice)
	ice_servers.append_array(_bridge_ice)


# The bridge may hand out STUN/TURN servers. They come from the network, so they are
# filtered: only stun:/stuns:/turn:/turns: URLs, bounded sizes, at most 4 entries.
static func sanitize_ice_servers(raw) -> Array:
	var out: Array = []
	if not (raw is Array):
		return out
	for e in raw:
		if out.size() >= 4:
			break
		if not (e is Dictionary):
			continue
		var urls: Array = []
		var u = e.get("urls", [])
		if u is String:
			u = [u]
		if not (u is Array):
			continue
		for one in u:
			if urls.size() >= 6:
				break
			if one is String and one.length() <= 200:
				for pre in ["stun:", "stuns:", "turn:", "turns:"]:
					if one.begins_with(pre):
						urls.append(one)
						break
		if urls.is_empty():
			continue
		var entry := {"urls": urls}
		var uname = e.get("username", "")
		var cred = e.get("credential", "")
		if uname is String and cred is String and uname.length() <= 200 and cred.length() <= 200 and uname != "":
			entry["username"] = uname
			entry["credential"] = cred
		out.append(entry)
	return out


func _take_bridge_ice(data: Dictionary) -> void:
	if data.has("ice_servers"):
		_bridge_ice = sanitize_ice_servers(data["ice_servers"])
		_rebuild_ice()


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
	# NOT null: with no peer at all Godot treats the player as "not the server" and no match can be started.
	# The offline peer is what the engine has before any connection: unique id 1, no other peers.
	mp.multiplayer_peer = OfflineMultiplayerPeer.new()
	multiplayer_peer = null
	_coord_socket.close()
	_coord_socket = WebSocketPeer.new()
	_coord_connected = false
	_coord_ever_open = false
	_coord_connect_started_at = 0.0
	_pending_handshakes.clear()
	_rtt_samples.clear()
	_remote_types.clear()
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
	_coord_url = bridge_url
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
	_coord_url = bridge_url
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
			_take_bridge_ice(data)
			room_created.emit(data.get("room", ""))
			signaling_status.emit("Room ready. Share the code with players.")
		"peer_join":
			# A client joined the bridge's room; host starts the handshake
			# by waiting for that client's offer (client is the initiator).
			_take_bridge_ice(data)
			var cid = int(data.get("client_id", 0))
			signaling_status.emit("Player connecting (id %d)..." % cid)
		"room_joined":
			_take_bridge_ice(data)
			var cid = int(data.get("client_id", 0))
			_finalize_client_id(cid)
			joined_room.emit(cid)
			_begin_client_offer(HOST_ID, true)
		"signal":
			var from = data.get("from", 0)
			var from_id = HOST_ID if str(from) == "host" else int(from)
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
# Returns the player's connection id, or -1 (see last_error).
func manual_accept_join_offer(blob: String) -> int:
	last_error = ""
	if multiplayer_peer == null or not is_host:
		last_error = "Start hosting first"
		return -1
	var parsed = _decode_blob(blob)
	if parsed == null:
		last_error = decode_error
		return -1
	if parsed.type != "offer":
		last_error = "That is a reply code, not a player's code. Paste the code the player made."
		return -1
	# The player's own id travels in their code, so both sides call the connection by the same number
	# (Godot's multiplayer needs that). Older codes without one get the next free number.
	var remote_id: int = int(parsed.get("id", 0))
	if remote_id < 2 or remote_id > 2147483646 or multiplayer_peer.has_peer(remote_id):
		if remote_id != 0:
			last_error = "This code was already used. Ask the player for a new one."
			return -1
		remote_id = _next_manual_client_id
		while multiplayer_peer.has_peer(remote_id):
			remote_id += 1
		_next_manual_client_id = remote_id + 1

	var pc := WebRTCPeerConnection.new()
	if pc.initialize({"iceServers": ice_servers}) != OK:
		last_error = "WebRTC is not available in this build (the webrtc-native extension is missing)"
		return -1
	if multiplayer_peer.add_peer(pc, remote_id) != OK:
		last_error = "Could not add the player (connection id %d)" % remote_id
		return -1

	_pending_handshakes[remote_id] = {
		"pc": pc, "candidates": [], "role": "answer", "done": false, "coord": false, "t0": Time.get_ticks_msec()
	}
	pc.session_description_created.connect(_on_sdp_created.bind(remote_id))
	pc.ice_candidate_created.connect(_on_ice_candidate.bind(remote_id))

	# WebRTCPeerConnection has no separate create_answer() call: setting a
	# remote description of type "offer" makes it generate the answer on
	# its own and fire session_description_created(type="answer", ...).
	_note_remote(remote_id, parsed.candidates, parsed.sdp)
	parsed["candidates"] = filter_candidates(parsed.candidates, ice_policy)
	parsed["sdp"] = filter_sdp(parsed.sdp, ice_policy)
	var err := pc.set_remote_description("offer", parsed.sdp)
	if err != OK:
		last_error = "The player's code was refused by WebRTC (error %d)" % err
		_pending_handshakes.erase(remote_id)
		return -1
	_pending_handshakes[remote_id]["remote_at"] = Time.get_ticks_msec()
	for c in parsed.candidates:
		pc.add_ice_candidate(c.media, int(c.index), c.name)
	_log("host: accepted player %d's code (%d candidates)" % [remote_id, parsed.candidates.size()])
	return remote_id

# CLIENT SIDE, step 2: paste the host's answer blob to complete the connection. Returns "" or what is wrong.
func manual_accept_answer(blob: String) -> String:
	last_error = ""
	var parsed = _decode_blob(blob)
	if parsed == null:
		last_error = decode_error
	elif parsed.type != "answer":
		last_error = "That is a player's code, not the host's reply."
	elif not _pending_handshakes.has(HOST_ID):
		last_error = "Make your code first (and use the reply to that code: a new code needs a new reply)."
	else:
		var handshake: Dictionary = _pending_handshakes[HOST_ID]
		if not handshake.has("sdp"):
			last_error = "Your code is not ready yet. Wait until it appears."
		elif handshake.has("remote_at"):
			last_error = "This reply was already used. Make a new code for a new attempt."
		else:
			var pc: WebRTCPeerConnection = handshake["pc"]
			_note_remote(HOST_ID, parsed.candidates, parsed.sdp)
			parsed["candidates"] = filter_candidates(parsed.candidates, ice_policy)
			parsed["sdp"] = filter_sdp(parsed.sdp, ice_policy)
			var err := pc.set_remote_description("answer", parsed.sdp)
			if err != OK:
				last_error = "The reply was refused by WebRTC (error %d). Is it the reply to THIS code?" % err
			else:
				handshake["remote_at"] = Time.get_ticks_msec()
				for c in parsed.candidates:
					pc.add_ice_candidate(c.media, int(c.index), c.name)
				_log("client: accepted the host's reply (%d candidates)" % parsed.candidates.size())
	return last_error


func _begin_client_offer(remote_id: int, coord := false) -> void:
	var pc := WebRTCPeerConnection.new()
	pc.initialize({"iceServers": ice_servers})
	multiplayer_peer.add_peer(pc, remote_id)

	_pending_handshakes[remote_id] = {
		"pc": pc, "candidates": [], "role": "offer", "done": false, "coord": coord, "t0": Time.get_ticks_msec()
	}
	pc.session_description_created.connect(_on_sdp_created.bind(remote_id))
	pc.ice_candidate_created.connect(_on_ice_candidate.bind(remote_id))
	pc.create_offer()
	# a bridge handshake is sent from _process once the offer is complete (see _flush_coord_signal_when_ready)


func _on_sdp_created(type_: String, sdp: String, remote_id: int) -> void:
	var handshake = _pending_handshakes.get(remote_id)
	if handshake == null:
		return
	var pc: WebRTCPeerConnection = handshake["pc"]
	pc.set_local_description(type_, sdp)
	handshake["desc_type"] = type_
	handshake["sdp"] = filter_sdp(sdp, ice_policy)

func _on_ice_candidate(media: String, index: int, name: String, remote_id: int) -> void:
	var handshake = _pending_handshakes.get(remote_id)
	if handshake == null:
		return
	if not policy_allows(ice_policy, candidate_type(name)):
		return
	handshake["candidates"].append({"media": media, "index": index, "name": name})


func _handle_incoming_signal(from_id: int, payload: Dictionary) -> void:
	# Used by coordination mode: payload is {"type":"offer"/"answer", "sdp":..., "candidates":[...]}
	var type_ = payload.get("type", "")
	_log("received %s from %s through the bridge (%d candidates)" % [type_, "the host" if from_id == HOST_ID else "player %d" % from_id, (payload.get("candidates", []) as Array).size()])
	if type_ == "offer":
		# We are the host receiving a client's offer.
		var pc := WebRTCPeerConnection.new()
		pc.initialize({"iceServers": ice_servers})
		multiplayer_peer.add_peer(pc, from_id)
		_pending_handshakes[from_id] = {"pc": pc, "candidates": [], "role": "answer", "done": false, "coord": true, "t0": Time.get_ticks_msec()}
		pc.session_description_created.connect(_on_sdp_created.bind(from_id))
		pc.ice_candidate_created.connect(_on_ice_candidate.bind(from_id))
		var in_c: Array = payload.get("candidates", [])
		_note_remote(from_id, in_c, str(payload.get("sdp", "")))
		pc.set_remote_description("offer", filter_sdp(str(payload.get("sdp", "")), ice_policy))
		for c in filter_candidates(in_c, ice_policy):
			pc.add_ice_candidate(c.get("media", ""), int(c.get("index", 0)), c.get("name", ""))
		# The answer is generated automatically by set_remote_description above; _on_sdp_created fires once it is
		# ready and _process sends it through the bridge when gathering has finished.
	elif type_ == "answer":
		var handshake = _pending_handshakes.get(from_id)
		if handshake == null:
			return
		var pc: WebRTCPeerConnection = handshake["pc"]
		var in_c2: Array = payload.get("candidates", [])
		_note_remote(from_id, in_c2, str(payload.get("sdp", "")))
		pc.set_remote_description("answer", filter_sdp(str(payload.get("sdp", "")), ice_policy))
		for c in filter_candidates(in_c2, ice_policy):
			pc.add_ice_candidate(c.get("media", ""), int(c.get("index", 0)), c.get("name", ""))


# How long to wait for ICE gathering before sending what has been found so far.
const COORD_GATHER_MAX_MS := 8000

# The handshake is ready to go out when its description exists and gathering finished, or - so that an
# unreachable STUN server cannot block it for ever - when candidates were found and the wait has run long.
static func coord_ready(has_sdp: bool, gathering_complete: bool, waited_ms: int, n_candidates: int) -> bool:
	if not has_sdp:
		return false
	return gathering_complete or (waited_ms >= COORD_GATHER_MAX_MS and n_candidates > 0)

# Called every frame from _process for handshakes that go through the bridge. It must NOT re-schedule itself
# with call_deferred: Godot runs deferred calls queued during a flush in the same frame, so that spins the main
# loop for ever and the connection (which needs the main loop to gather) never completes.
func _flush_coord_signal_when_ready(remote_id: int) -> void:
	var handshake = _pending_handshakes.get(remote_id)
	if handshake == null or handshake.get("done", false):
		return
	var pc: WebRTCPeerConnection = handshake["pc"]
	var waited := Time.get_ticks_msec() - int(handshake.get("t0", Time.get_ticks_msec()))
	if not coord_ready(handshake.has("sdp"), pc.get_gathering_state() == WebRTCPeerConnection.GATHERING_STATE_COMPLETE, waited, (handshake["candidates"] as Array).size()):
		return
	handshake["done"] = true
	_log("sending %s through the bridge (%d candidates, %d ms)" % [handshake["desc_type"], handshake["candidates"].size(), waited])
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


const JoinCode := preload("res://scenes/join_code.gd")
const MAX_BLOB_CHARS := 40000
var decode_error := ""             # why the last pasted code could not be read
const MAX_CANDIDATES := 40

# A pasted blob is untrusted text: size-limited and reduced to {type, sdp, candidates[{media,index,name}]}, or null.
func _decode_blob(blob: String):
	decode_error = ""
	var raw := ""
	var r := JoinCode.decode(blob)
	if r.ok:
		raw = r.text
	elif r.error == "not a code" and not blob.strip_edges().begins_with(JoinCode.PREFIX) and not blob.strip_edges().to_upper().begins_with(JoinCode.PREFIX):
		# an older code (plain base64): tolerate wrapping, and a "+" that turned into a space
		var text := blob
		for ws in ["\n", "\r", "\t"]:
			text = text.replace(ws, "")
		text = text.strip_edges().replace(" ", "+")
		if text.length() >= 16 and text.length() <= MAX_BLOB_CHARS and not text.contains("CG1"):
			raw = Marshalls.base64_to_utf8(text)
		if raw == "":
			decode_error = "The text is not a code (%d characters)." % r.chars
			return null
	else:
		match r.error:
			"cut off", "cut off or altered":
				decode_error = "The code is incomplete or was changed while copying: %d characters read, starting %s and ending %s. Compare with the original (its length is shown under it) and copy it again, all of it." % [r.chars, r.head, r.tail]
			"altered":
				decode_error = "The code contains characters that are not part of a code (%d characters read). Copy it again." % r.chars
			"empty":
				decode_error = "Nothing was pasted."
			_:
				decode_error = "The text is not a code (%d characters)." % r.chars
		return null
	if raw == "":
		decode_error = "The code is empty."
		return null
	var parsed = JSON.parse_string(raw)
	if not (parsed is Dictionary) or not (parsed.get("sdp", null) is String) or str(parsed.sdp).length() > 20000:
		decode_error = "The code does not contain a connection offer."
		return null
	var cands: Array = []
	var src = parsed.get("candidates", [])
	if src is Array:
		for c in src:
			if cands.size() >= MAX_CANDIDATES:
				break
			if c is Dictionary and c.get("name", null) is String and str(c.name).length() <= 400 \
					and (c.get("media", "") is String) and (c.get("index", 0) is int or c.get("index", 0) is float):
				cands.append({"media": str(c.get("media", "")).left(64), "index": clampi(int(c.get("index", 0)), 0, 64), "name": str(c.name)})
	var pid = parsed.get("id", 0)
	return {"type": str(parsed.get("type", "")).left(16), "sdp": str(parsed.sdp), "candidates": cands,
		"id": clampi(int(pid), 0, 2147483646) if (pid is int or pid is float) else 0}

func _encode_blob(desc_type: String, sdp: String, candidates: Array) -> String:
	var payload = {"type": desc_type, "sdp": sdp, "candidates": candidates}
	if desc_type == "offer" and not is_host:
		payload["id"] = self_id
	return JoinCode.encode(JSON.stringify(payload))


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
			coordination_failed.emit("Could not open a connection to %s. Check the address; a server on a normal domain needs wss:// (a redirect from http is a sign of ws://)." % _coord_url)
	elif coord_state == WebSocketPeer.STATE_CONNECTING and not _coord_ever_open and _coord_connect_started_at > 0.0:
		var elapsed = (Time.get_ticks_msec() / 1000.0) - _coord_connect_started_at
		if elapsed > COORD_CONNECT_TIMEOUT_SEC:
			_coord_connect_started_at = 0.0
			_coord_socket.close()
			coordination_failed.emit("No answer from %s within %d seconds. Check the address, the DNS name and that ports 80/443 reach the server." % [_coord_url, int(COORD_CONNECT_TIMEOUT_SEC)])

	_watch_links()

	# Manual-mode: check each pending handshake for completed ICE gathering,
	# emit the copy-paste blob exactly once.
	for remote_id in _pending_handshakes.keys():
		var handshake = _pending_handshakes[remote_id]
		if handshake.get("done", false):
			continue
		if handshake.get("coord", false):
			_flush_coord_signal_when_ready(remote_id)   # bridge handshake: sent through the bridge, not shown as a blob
			continue
		if handshake.has("sdp") == false:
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


# Follow every link that is being set up: log and report each state change, and say so when it fails or takes too long.
func _watch_links() -> void:
	for remote_id in _pending_handshakes.keys():
		var h: Dictionary = _pending_handshakes[remote_id]
		if h.get("up", false) or h.get("failed", false):
			continue
		var pc: WebRTCPeerConnection = h["pc"]
		var cs := int(pc.get_connection_state())
		var gs := int(pc.get_gathering_state())
		if cs != h.get("cs", -1) or gs != h.get("gs", -1):
			h["cs"] = cs
			h["gs"] = gs
			var text := "link %s, candidates %s" % [CONN_NAMES[clampi(cs, 0, 5)], GATHER_NAMES[clampi(gs, 0, 2)]]
			_log("peer %d: %s" % [remote_id, text])
			link_state.emit(remote_id, text)
		if cs == WebRTCPeerConnection.STATE_CONNECTED:
			h["up"] = true
			link_state.emit(remote_id, "connected")
		elif cs == WebRTCPeerConnection.STATE_FAILED or cs == WebRTCPeerConnection.STATE_CLOSED:
			h["failed"] = true
			connection_failed.emit(remote_id, "The connection could not be established." + FAIL_HINT)
		elif h.has("remote_at") and (Time.get_ticks_msec() - int(h.remote_at)) / 1000.0 > LINK_TIMEOUT_SEC:
			h["failed"] = true
			_log("peer %d: no link %d s after the codes were exchanged" % [remote_id, int(LINK_TIMEOUT_SEC)])
			connection_failed.emit(remote_id, "No connection after %d seconds." % int(LINK_TIMEOUT_SEC) + FAIL_HINT)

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
