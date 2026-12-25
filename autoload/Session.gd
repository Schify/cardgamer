extends Node
# Player identity + reconnection (client side). Autoload order: RTCManager, Net, Session, GameEngine.
#
# Identity is a random secret TOKEN. The host maps token -> seat, so a player who comes back with a
# new WebRTC peer id still gets the old seat. The token and the room live in three places, so a
# refresh/restart survives whichever of them still works:
#   1. user://session.cfg   - native: a file; web: IndexedDB (lost in private windows / cleared data)
#   2. the page URL         - web only: #rejoin=ROOM~TOKEN written with history.replaceState, so F5
#                             and bookmarks work even when storage is blocked; also a shareable link
#   3. the REJOIN CODE      - "ROOM~TOKEN" text the player can copy and paste on any device
# The token is a bearer secret: whoever has the code/link can take the seat (the old connection
# is kicked), so treat it like a password.

signal status(text: String, final: bool)

const PATH := "user://session.cfg"
const MAX_TRIES := 8
const ROOM_TTL_SEC := 6.0 * 3600.0     # saved rooms older than this are not offered any more
const ATTEMPT_TIMEOUT := 20.0
const SEP := "~"

var token := ""
var player_name := ""
var bridge_url := ""
var room_code := ""
var hosting_room := ""                 # the room code while we are the host (set when the bridge created it)
var retry_base := 2.0
var connected := false                 # linked to the host right now (client side)
var turn_url := ""                     # optional relay server (TURN) for strict networks: "turn:host:3478" (or turns:)
var turn_user := ""
var turn_pass := ""
var relay_drags := true                # send/forward the live card-drag motion over relayed links (it is the chatty part)
var manual := false                    # connected by copy/paste codes instead of the bridge: no automatic rejoin
var auto_rejoin := false               # set when the page URL carried a rejoin link

var _room_time := 0.0
var _want := false
var _retry_first := false
var _ever_connected := false
var _tries := 0
var _attempt := 0
var _retry_pending := false

func _ready() -> void:
	_load()
	_read_url_hash()
	_read_invite_query()
	RTCManager.peer_connected.connect(_on_peer_up)
	RTCManager.peer_disconnected.connect(_on_peer_down)
	RTCManager.coordination_failed.connect(_on_coord_failed)
	RTCManager.joined_room.connect(func(_id): _persist())
	RTCManager.room_created.connect(func(c): hosting_room = c)

# ---------- public API ----------
func has_room() -> bool:
	return room_code != "" and Time.get_unix_time_from_system() - _room_time < ROOM_TTL_SEC

func rejoin_code() -> String:
	return "" if room_code == "" else room_code + SEP + token

# Only turn:/turns: addresses are accepted (the URL is handed to the WebRTC library). Returns "" or what is wrong.
static func check_turn_url(u: String) -> String:
	u = u.strip_edges()
	if u == "":
		return ""
	if u.length() > 200 or not (u.begins_with("turn:") or u.begins_with("turns:")) or u.contains(" "):
		return "A relay address looks like turn:example.com:3478"
	return ""

func set_turn(url: String, user: String, pw: String) -> String:
	var err := check_turn_url(url)
	if err != "":
		return err
	turn_url = url.strip_edges()
	turn_user = user.strip_edges().left(128)
	turn_pass = pw.left(256)
	_save()
	_apply_turn()
	return ""

func _apply_turn() -> void:
	if turn_url != "":
		RTCManager.configure_turn([turn_url], turn_user, turn_pass)
	else:
		RTCManager.ice_servers = [{"urls": ["stun:stun.l.google.com:19302"]}]

static func clean_policy(p: String) -> String:
	return p if p in ["auto", "relay", "direct"] else "auto"

func set_policy(p: String) -> void:
	RTCManager.ice_policy = clean_policy(p)
	_save()

func set_relay_drags(v: bool) -> void:
	relay_drags = v
	_save()

func set_player_name(n: String) -> void:
	player_name = n.strip_edges().left(24)
	_save()

# First join of a room typed in by the user. A wrong code fails at once instead of retrying.
func join(url: String, code: String, retry_first := false) -> void:
	bridge_url = url
	room_code = code.strip_edges()
	_begin_connecting(retry_first)

# Reconnect to the saved room (after a refresh, crash, or lost connection).
func rejoin() -> void:
	if room_code == "":
		status.emit("Nothing to rejoin", true)
		return
	_begin_connecting(true)

# Manual path: adopt "ROOM~TOKEN" pasted by the player (e.g. from another device or a private
# window) and reconnect with it. Returns false if the text isn't a rejoin code.
func apply_rejoin_code(text: String, url := "") -> bool:
	var parsed := parse_rejoin_code(text)
	if parsed.is_empty():
		return false
	room_code = parsed.room
	token = parsed.token
	if url != "":
		bridge_url = url
	_save()
	rejoin()
	return true

# Pure parser for "ROOM~TOKEN" (also used for the URL fragment). Returns {} when malformed.
static func parse_rejoin_code(text: String) -> Dictionary:
	var parts := text.strip_edges().split(SEP)
	if parts.size() != 2 or parts[0] == "" or parts[1].length() < 16 or parts[1].length() > 64:
		return {}
	return {"room": parts[0], "token": parts[1]}

# Pure parser for the page fragment "#rejoin=<uri-encoded ROOM~TOKEN>". Returns {} when absent/malformed.
static func parse_fragment(h: String) -> Dictionary:
	if not h.begins_with("#rejoin="):
		return {}
	return parse_rejoin_code(h.trim_prefix("#rejoin=").uri_decode())

# The host refused us for good (e.g. "match already in progress").
func stop(reason: String) -> void:
	_want = false
	status.emit(reason, true)

# No server: the menu runs the copy/paste exchange (RTCManager.manual_*). We only note that this is the mode,
# so the lobby opens when the link comes up and a lost link is not retried (a new code exchange is needed).
func begin_manual_host() -> void:
	manual = true
	hosting_room = ""
	room_code = ""
	_save()

func begin_manual_client() -> void:
	manual = true
	_want = true
	_retry_first = false
	_ever_connected = false
	connected = false
	room_code = ""
	_save()

# The player left on purpose: forget the room so nothing tries to bring them back.
func forget() -> void:
	_want = false
	manual = false
	hosting_room = ""
	connected = false
	room_code = ""
	_save()
	_write_url_hash()

# ---------- connecting / retrying ----------
func _begin_connecting(retry_first: bool) -> void:
	_want = true
	_retry_first = retry_first
	_ever_connected = false
	_tries = 0
	_start_attempt()

func _start_attempt() -> void:
	_retry_pending = false
	if not _want:
		return
	_attempt += 1
	var mine := _attempt
	connected = false
	RTCManager.reset()
	RTCManager.start_as_client()
	RTCManager.try_coordination_join(bridge_url, room_code)
	status.emit("Connecting to room %s..." % room_code, false)
	await get_tree().create_timer(ATTEMPT_TIMEOUT).timeout
	if _want and mine == _attempt and not connected:
		_schedule_retry("timed out")

func _schedule_retry(why: String) -> void:
	if not _want or _retry_pending:
		return
	if not _ever_connected and not _retry_first:
		_want = false
		status.emit("Could not join: " + why, true)
		return
	_tries += 1
	if _tries > MAX_TRIES:
		_want = false
		status.emit("Could not reconnect (%s). Check the room is still open." % why, true)
		return
	var delay := minf(retry_base * _tries, 15.0)
	status.emit("%s - retrying in %d s (%d/%d)" % [why.capitalize(), ceili(delay), _tries, MAX_TRIES], false)
	_retry_pending = true
	await get_tree().create_timer(delay).timeout
	_start_attempt()

func _on_peer_up(id: int) -> void:
	if id != 1 or RTCManager.is_host or not _want:
		return
	connected = true
	_ever_connected = true
	_tries = 0
	status.emit("Connected", false)
	GameEngine.send_hello()

func _on_peer_down(id: int) -> void:
	if id == 1 and _want and connected and not RTCManager.is_host:
		connected = false
		if manual:
			_want = false
			status.emit("Connection lost. Exchange new codes with the host to come back.", true)
		else:
			_schedule_retry("connection lost")

func _on_coord_failed(reason: String) -> void:
	if _want and not connected:
		_schedule_retry(reason)

# ---------- persistence ----------
func _load() -> void:
	var cfg := ConfigFile.new()
	cfg.load(PATH)  # a missing file is fine
	token = str(cfg.get_value("id", "token", ""))
	if token.length() < 16:
		token = _new_token()
	player_name = str(cfg.get_value("id", "name", ""))
	if player_name == "":
		player_name = "Player %d" % (100 + randi() % 900)
	bridge_url = str(cfg.get_value("room", "url", ""))
	room_code = str(cfg.get_value("room", "code", ""))
	turn_url = str(cfg.get_value("turn", "url", ""))
	turn_user = str(cfg.get_value("turn", "user", ""))
	turn_pass = str(cfg.get_value("turn", "pass", ""))
	_apply_turn()
	RTCManager.ice_policy = clean_policy(str(cfg.get_value("net", "policy", "auto")))
	relay_drags = bool(cfg.get_value("net", "relay_drags", true))
	_room_time = float(cfg.get_value("room", "time", 0.0))
	_save()

func _save() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("id", "token", token)
	cfg.set_value("id", "name", player_name)
	cfg.set_value("room", "url", bridge_url)
	cfg.set_value("room", "code", room_code)
	cfg.set_value("turn", "url", turn_url)
	cfg.set_value("turn", "user", turn_user)
	cfg.set_value("turn", "pass", turn_pass)
	cfg.set_value("room", "time", _room_time)
	cfg.set_value("net", "policy", RTCManager.ice_policy)
	cfg.set_value("net", "relay_drags", relay_drags)
	cfg.save(PATH)

func _persist() -> void:      # called once the bridge confirmed we are in the room
	_room_time = Time.get_unix_time_from_system()
	_save()
	_write_url_hash()

func _new_token() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	return bytes.hex_encode() if bytes.size() == 16 else "%08x%08x%08x%08x" % [randi(), randi(), randi(), randi()]

# ---------- invitation links (web): https://page/?room=ABC234&server=wss%3A%2F%2Fbridge.example ----------
# The query comes from whoever made the link, so it is untrusted: the room must look like a room code and the
# server must be ws:// or wss://. The menu shows both and still waits for the player to press Join.
const INVITE_ALPHABET := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

static func parse_invite_query(query: String) -> Dictionary:
	var out := {}
	var q := query.trim_prefix("?")
	if q.length() > 800:
		return out
	for part in q.split("&", false):
		var kv := part.split("=", true, 1)
		if kv.size() != 2:
			continue
		var key := kv[0].uri_decode()
		var val := kv[1].uri_decode().strip_edges()
		if key == "j":                       # current form: one opaque token, see encode_invite
			var d := decode_invite(val)
			if not d.is_empty():
				return d
		elif key == "room":                  # older readable form, still accepted
			val = val.to_upper()
			if is_room_code(val):
				out["room"] = val
		elif key == "server":
			if is_ws_url(val):
				out["server"] = val
	if not out.has("room"):
		return {}
	return out

static func is_room_code(v: String) -> bool:
	return v.length() == 6 and _all_in(v, INVITE_ALPHABET)

static func is_ws_url(v: String) -> bool:
	return v.length() > 8 and v.length() <= 200 and (v.begins_with("wss://") or v.begins_with("ws://")) and not v.contains(" ")

# The room and (when it is not the standard one) the server travel as one opaque token. This only keeps the link
# short and tidy; it is not a secret, anyone can decode it.
static func encode_invite(room: String, server := "") -> String:
	var raw := room + ("|" + server if server != "" else "")
	return Marshalls.utf8_to_base64(raw).replace("+", "-").replace("/", "_").replace("=", "")

static func decode_invite(token: String) -> Dictionary:
	if token.length() < 8 or token.length() > 400:
		return {}
	var b := token.replace("-", "+").replace("_", "/")
	while b.length() % 4 != 0:
		b += "="
	var raw := Marshalls.base64_to_utf8(b)
	var parts := raw.split("|", true, 1)
	var room := parts[0].to_upper()
	if not is_room_code(room):
		return {}
	var out := {"room": room}
	if parts.size() == 2:
		if not is_ws_url(parts[1]):
			return {}
		out["server"] = parts[1]
	return out

# What a player typed as the server address, made usable: "bridge.example.com" becomes wss://bridge.example.com,
# http(s):// becomes ws(s)://, local network names and addresses get plain ws://. "" when it cannot be an address.
static func normalize_server_url(text: String) -> String:
	var t := text.strip_edges()
	if t == "" or t.length() > 200 or t.contains(" "):
		return ""
	if t.begins_with("https://"):
		t = "wss://" + t.trim_prefix("https://")
	elif t.begins_with("http://"):
		t = "ws://" + t.trim_prefix("http://")
	elif not t.contains("://"):
		t = ("ws://" if _is_local_host(t) else "wss://") + t
	# a public host on the normal web port: plain ws:// would only meet the http-to-https redirect (a 308 the
	# game cannot follow), so use wss://. An explicit other port, such as ws://example.com:8080, is kept.
	if t.begins_with("ws://") and not _is_local_host(t.trim_prefix("ws://")):
		var hostport := t.trim_prefix("ws://").get_slice("/", 0)
		if not hostport.contains(":") or hostport.ends_with(":80"):
			t = "wss://" + t.trim_prefix("ws://").replace(":80/", "/").trim_suffix(":80")
	return t if is_ws_url(t) else ""

static func _is_local_host(t: String) -> bool:
	var host := t.get_slice("/", 0).get_slice(":", 0).to_lower()
	if host == "localhost" or host.ends_with(".local") or host.ends_with(".lan") or host.begins_with("127.") or host.begins_with("10.") or host.begins_with("192.168."):
		return true
	if host.begins_with("172."):
		var n := host.get_slice(".", 1).to_int()
		return n >= 16 and n <= 31
	return false

# The web build assumes the bridge lives at bridge.<the game's own host>; Caddy decides the port.
# "" when the host is not a real domain name (localhost, an IP address): the menu then uses its own default.
static func default_bridge_for_host(host: String) -> String:
	var h := host.strip_edges().to_lower()
	if h.begins_with("www."):
		h = h.trim_prefix("www.")
	if h == "" or h.length() > 150 or not h.contains(".") or h.contains(":") or h.ends_with(".local") or h == "localhost":
		return ""
	if _all_in(h, "0123456789."):
		return ""
	if h.begins_with("bridge."):
		return "wss://" + h
	return "wss://bridge." + h

func default_bridge() -> String:
	if not OS.has_feature("web"):
		return ""
	var h = JavaScriptBridge.eval("location.hostname")
	return default_bridge_for_host(String(h)) if h is String else ""

static func _all_in(text: String, alphabet: String) -> bool:
	for ch in text:
		if not alphabet.contains(ch):
			return false
	return true

# base = the page address without query or fragment. The server is left out when it is the standard one.
static func make_invite_link(base: String, room: String, server := "") -> String:
	return base.get_slice("?", 0).get_slice("#", 0) + "?j=" + encode_invite(room, server)

var invite: Dictionary = {}   # {room, server} when the page was opened with an invitation link

func page_base_url() -> String:
	if not OS.has_feature("web"):
		return ""
	var u = JavaScriptBridge.eval("location.origin + location.pathname")
	return String(u) if u is String else ""

func _read_invite_query() -> void:
	if not OS.has_feature("web") or auto_rejoin:
		return
	var q = JavaScriptBridge.eval("window.location.search")
	invite = parse_invite_query(String(q)) if q is String else {}
	if not invite.is_empty():
		# drop the query so a refresh does not offer the same invitation again
		JavaScriptBridge.eval("history.replaceState(null, '', location.pathname + location.hash)")

# ---------- web: keep the rejoin link in the page URL ----------
func _read_url_hash() -> void:
	if not OS.has_feature("web"):
		return
	var h = JavaScriptBridge.eval("window.location.hash")
	var parsed := parse_fragment(String(h)) if h is String else {}
	if not parsed.is_empty():
		room_code = parsed.room
		token = parsed.token
		_room_time = Time.get_unix_time_from_system()
		auto_rejoin = true
		_save()

func _write_url_hash() -> void:
	if not OS.has_feature("web"):
		return
	var frag := ""
	if room_code != "":
		frag = "#rejoin=" + rejoin_code().uri_encode()
	# replaceState: no extra history entry, and the page does not reload
	JavaScriptBridge.eval("history.replaceState(null, '', location.pathname + location.search + '%s')" % frag)

# The menu calls this once: true when the page was opened/refreshed with a rejoin link.
func consume_auto_rejoin() -> bool:
	var r := auto_rejoin
	auto_rejoin = false
	return r
