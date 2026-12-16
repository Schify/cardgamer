extends Node
# Regression test for Session:  godot --headless --path . res://tests/godot/t_session.tscn
# Prints TOKEN <hex>: run it twice and the token must be identical (it persisted to user://).
var _log: Array = []
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _wait_final(timeout_s := 40.0) -> void:
	var t := 0.0
	while t < timeout_s and (_log.is_empty() or not _log[-1][1]):
		await get_tree().create_timer(0.05).timeout
		t += 0.05

func _pure_tests() -> void:
	var tok := "0123456789abcdef0123456789abcdef"
	var r := Session.parse_rejoin_code("  ROOM1~" + tok + "\n")
	_check(r.get("room") == "ROOM1" and r.get("token") == tok, "parse: surrounding whitespace is ignored")
	_check(Session.parse_rejoin_code("ROOM1~" + "a".repeat(15)).is_empty(), "parse: 15-char secret rejected")
	_check(not Session.parse_rejoin_code("ROOM1~" + "a".repeat(16)).is_empty(), "parse: 16-char secret accepted")
	_check(not Session.parse_rejoin_code("ROOM1~" + "a".repeat(64)).is_empty(), "parse: 64-char secret accepted")
	_check(Session.parse_rejoin_code("ROOM1~" + "a".repeat(65)).is_empty(), "parse: 65-char secret rejected")
	_check(Session.parse_rejoin_code("A~B~" + tok).is_empty(), "parse: extra separators rejected")
	_check(Session.parse_rejoin_code("").is_empty(), "parse: empty text rejected")
	_check(Session.parse_rejoin_code("~" + tok).is_empty(), "parse: empty room rejected")
	var f := Session.parse_fragment("#rejoin=" + ("ROOM1~" + tok).uri_encode())
	_check(f.get("room") == "ROOM1" and f.get("token") == tok, "fragment: uri-encoded code round-trips")
	_check(Session.parse_fragment("#other=1").is_empty(), "fragment: unrelated hash ignored")
	_check(Session.parse_fragment("").is_empty(), "fragment: empty hash ignored")
	_check(Session.parse_fragment("#rejoin=garbage").is_empty(), "fragment: malformed code ignored")
	var t1 := Session._new_token()
	var t2 := Session._new_token()
	_check(t1.length() == 32 and t1 != t2 and t1.is_valid_hex_number(false), "tokens are 32 hex chars and unique")

func _ready() -> void:
	_pure_tests()
	var orig_token := Session.token
	print("TOKEN ", orig_token)
	_check(orig_token.length() >= 16, "token generated (%d chars)" % orig_token.length())
	Session.status.connect(func(text, final): _log.append([text, final]))
	Session.retry_base = 0.01
	var dead := "ws://127.0.0.1:1"   # nothing listens here: the bridge is unreachable

	# manual rejoin codes: only well-formed ones are accepted
	_check(not Session.apply_rejoin_code("garbage", dead), "rejects text without separator")
	_check(not Session.apply_rejoin_code("ROOM~short", dead), "rejects a too-short secret")
	_check(not Session.apply_rejoin_code("~" + "a".repeat(32), dead), "rejects an empty room")
	_check(Session.token == orig_token, "rejected codes leave the token alone")

	# a first join with a wrong room/bridge fails at once, no retry storm
	_log.clear()
	Session.join(dead, "NOPE")
	await _wait_final()
	_check(not _log.is_empty() and _log[-1][1] and _log[-1][0].begins_with("Could not join"), "first join fails immediately: '%s'" % (_log[-1][0] if not _log.is_empty() else "-"))
	_check(not _log.any(func(e): return str(e[0]).contains("retrying")), "no retries for a first join")

	# a valid pasted code is adopted and retried with backoff, then gives up cleanly
	_log.clear()
	var code := "ROOM42~" + "b".repeat(32)
	_check(Session.apply_rejoin_code(code, dead), "accepts a well-formed rejoin code")
	_check(Session.token == "b".repeat(32) and Session.room_code == "ROOM42", "code adopted: token + room")
	_check(Session.rejoin_code() == code, "rejoin_code() round-trips")
	await _wait_final()
	var retries := _log.filter(func(e): return str(e[0]).contains("retrying")).size()
	_check(retries == Session.MAX_TRIES, "retried %d times (max %d)" % [retries, Session.MAX_TRIES])
	_check(_log[-1][1] and _log[-1][0].begins_with("Could not reconnect"), "gave up with a final status: '%s'" % _log[-1][0])

	# RTCManager can be reset repeatedly without leaking signal connections
	for i in 3:
		RTCManager.reset()
		RTCManager.start_as_client()
	RTCManager.reset()
	var mp := get_tree().get_multiplayer()
	_check(mp.peer_connected.get_connections().size() == 0, "no dangling multiplayer signal connections after reset")

	# forget() clears the room
	Session.forget()
	_check(Session.room_code == "" and not Session.has_room(), "forget() clears the saved room")

	# name handling + room expiry
	Session.set_player_name("   " + "x".repeat(40) + "  ")
	_check(Session.player_name.length() == 24, "player name is trimmed and capped at 24 chars")
	Session.room_code = "R"
	Session._room_time = Time.get_unix_time_from_system()
	_check(Session.has_room(), "a fresh room is offered for rejoin")
	Session._room_time = Time.get_unix_time_from_system() - Session.ROOM_TTL_SEC - 1.0
	_check(not Session.has_room(), "a room older than the TTL is not offered")
	Session.forget()

	# forget() during a retry cycle stops it
	_log.clear()
	_check(Session.apply_rejoin_code("ROOM9~" + "c".repeat(32), dead), "adopt a code for the cancel test")
	await get_tree().create_timer(0.3).timeout
	Session.forget()
	var n_before := _log.size()
	await get_tree().create_timer(1.0).timeout
	_check(_log.size() == n_before, "no status updates after forget() (retry loop stopped)")

	# restore the real identity so the persistence check across runs is meaningful
	Session.token = orig_token
	Session._save()
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)
