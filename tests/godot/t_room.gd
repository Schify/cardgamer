extends Node
# The room roster: ping classes and text, sanitising what the host sends, the engine's offline view of it.
const RoomState := preload("res://scenes/room_state.gd")
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _ready() -> void:
	_check(RoomState.ping_class(-1) == "none" and RoomState.ping_class(10) == "good" and RoomState.ping_class(59.9) == "good", "ping classes: none / good")
	_check(RoomState.ping_class(60) == "ok" and RoomState.ping_class(119) == "ok" and RoomState.ping_class(120) == "bad", "ping classes: ok / bad boundaries")
	_check(RoomState.ping_text({"ping": 34.4}) == "34 ms" and RoomState.ping_text({"ping": 150.0, "relay": true}) == "150 ms probably relay", "ping text, with relay marker")
	_check(RoomState.ping_text({"ping": -1}) == "..." and RoomState.ping_text({"host": true, "ping": 0}) == "host" and RoomState.ping_text({"state": "away", "ping": 5}) == "away", "ping text: unknown, host, away")
	_check(RoomState.ping_color(10) != RoomState.ping_color(200), "ping colours differ")

	var good := {"rows": [{"id": 1, "seat": 0, "name": "Ann", "host": true, "ready": true, "ping": 0.0, "relay": false, "state": "connected"},
		{"id": 7, "seat": 2, "name": "Bob", "host": false, "ready": false, "ping": 41.0, "relay": true, "state": "away"}],
		"game": {"id": "hearts", "name": "Hearts", "count": 4, "options": {"target": 100}}}
	var c := RoomState.sanitize(good)
	_check(c.rows.size() == 2 and c.rows[1].name == "Bob" and c.rows[1].state == "away" and c.rows[1].relay, "sanitize keeps a valid room")
	_check(c.game.count == 4 and c.game.options.target == 100, "sanitize keeps the game choice")

	_check(RoomState.sanitize("junk").rows.is_empty() and RoomState.sanitize(null).rows.is_empty() and RoomState.sanitize(42).game.is_empty(), "sanitize: wrong types give an empty room")
	var many := []
	for i in 100:
		many.append({"id": i, "name": "x"})
	_check(RoomState.sanitize({"rows": many}).rows.size() == RoomState.MAX_ROWS, "sanitize: row count is capped")
	var evil := RoomState.sanitize({"rows": [{"name": "n".repeat(500), "ping": INF, "id": -5, "seat": 9999, "state": "<b>", "host": "yes"}, 5, "x", null, [1]],
		"game": {"name": "g".repeat(500), "count": 1e9, "options": {"a": [1], "b": "v".repeat(100), 3: 4}}})
	var r: Dictionary = evil.rows[0]
	_check(evil.rows.size() == 1, "sanitize: non-dictionary rows are dropped")
	_check(r.name.length() == 24 and r.ping == -1.0 and r.id == 0 and r.seat == 64 and r.state == "connected" and r.host == false, "sanitize: lengths, ping, ids and flags are forced into range")
	_check(evil.game.name.length() == 48 and evil.game.count == 64 and not evil.game.options.has("a") and evil.game.options.b.length() == 32 and evil.game.options.size() == 1, "sanitize: game fields are clamped, nested options dropped")
	_check(RoomState.ping_class(RoomState.sanitize({"rows": [{"ping": 1e30}]}).rows[0].ping) == "bad", "sanitize: huge pings stay finite")

	_check(RoomState.game_text({"name": "Hearts", "count": 4, "options": {"target": 100}}, {"target": "Play to"}) == "Hearts · 4 players · Play to 100", "game text uses option labels")
	_check(RoomState.game_text({}) == "", "game text: nothing chosen")
	_check(RoomState.row_for_seat(c.rows, 2).name == "Bob" and RoomState.row_for_seat(c.rows, 0).is_empty(), "row lookup by seat (seat 0 never matches)")

	# the engine offline (no connection): a client has no rows, and roster() still works with no data
	_check(GameEngine.room_rows().is_empty(), "engine: no room rows before connecting")
	GameEngine.seat_count = 2
	GameEngine.seat_names = ["A", "B"]
	GameEngine.local_seat = 1
	var ro := GameEngine.roster()
	_check(ro.size() == 2 and ro[0].ping == -1.0 and ro[1].state == "", "engine: roster rows carry ping/state, unknown offline")
	# a room sent by the host: only the host (peer 1) is believed
	GameEngine.room = RoomState.sanitize({"rows": [{"id": 3, "seat": 2, "name": "B", "ping": 25.0}]})
	_check(GameEngine.roster()[1].ping == 25.0, "engine: roster picks the ping up from the room state by seat")
	# pasted connection codes (untrusted text)
	var blob: String = RTCManager._encode_blob("offer", "v=0 sdp", [{"media": "0", "index": 0, "name": "candidate:1 1 udp 1 1.2.3.4 5 typ host"}])
	var d = RTCManager._decode_blob("  " + blob + "\n")
	_check(d != null and d.sdp == "v=0 sdp" and d.candidates.size() == 1 and d.candidates[0].index == 0, "code: a code survives a round trip (and pasted whitespace)")
	_check(RTCManager._decode_blob("") == null and RTCManager._decode_blob("hello") == null and RTCManager._decode_blob("x".repeat(50000)) == null, "code: empty, text and oversized input are refused")
	_check(RTCManager._decode_blob(Marshalls.utf8_to_base64("[1,2,3]")) == null and RTCManager._decode_blob(Marshalls.utf8_to_base64("{\"sdp\": 5}")) == null, "code: valid base64 that is not a code is refused")
	var cmany := []
	for i in 100:
		cmany.append({"media": "0", "index": 1, "name": "n"})
	cmany.append("junk")
	var big = RTCManager._decode_blob(Marshalls.utf8_to_base64(JSON.stringify({"sdp": "x", "candidates": cmany, "type": "offer", "evil": 1})))
	_check(big != null and big.candidates.size() == RTCManager.MAX_CANDIDATES and not big.has("evil"), "code: candidates are capped and unknown fields dropped")
	RTCManager.self_id = 777
	RTCManager.is_host = false
	var ob = RTCManager._decode_blob(RTCManager._encode_blob("offer", "v=0", []))
	_check(ob != null and ob.id == 777, "code: a player's offer carries the id they use, so the host registers the same number")
	RTCManager.is_host = true
	_check(RTCManager._decode_blob(RTCManager._encode_blob("answer", "v=0", [])).id == 0, "code: the host's reply carries none")
	var evil_id = RTCManager._decode_blob(Marshalls.utf8_to_base64(JSON.stringify({"sdp": "x", "id": 1e18})))
	_check(evil_id != null and evil_id.id == 2147483646, "code: an absurd id is clamped")
	RTCManager.is_host = false
	RTCManager.self_id = 0
	# a code pasted with line breaks / spaces inside (chat apps wrap long text) still works
	var wrapped := ""
	for i in blob.length():
		wrapped += blob[i]
		if i % 60 == 59:
			wrapped += "\n" if (i / 60) % 2 == 0 else "  "
	var dw = RTCManager._decode_blob(wrapped)
	_check(dw != null and dw.sdp == "v=0 sdp", "code: line breaks and spaces inside a pasted code are ignored")
	# manual steps say what is wrong instead of failing silently
	RTCManager.reset()
	_check(RTCManager.manual_accept_answer("garbage") != "" and RTCManager.manual_accept_answer("garbage").contains("not a code"), "manual: junk instead of the host's reply is explained (and how much text was read)")
	var offer_blob: String = RTCManager._encode_blob("offer", "v=0", [])
	_check(RTCManager.manual_accept_answer(offer_blob).contains("player's code"), "manual: a player's code pasted as the reply is recognised")
	var ans_blob: String = RTCManager._encode_blob("answer", "v=0", [])
	_check(RTCManager.manual_accept_answer(ans_blob).contains("Make your code first"), "manual: a reply with no code made before is explained")
	_check(RTCManager.manual_accept_join_offer(offer_blob) == -1 and RTCManager.last_error != "", "manual: accepting a player's code when not hosting is refused with a reason")
	_check(typeof(RTCManager.webrtc_available()) == TYPE_BOOL, "webrtc_available() answers without crashing")
	_check(Session.check_turn_url("") == "" and Session.check_turn_url("turn:example.com:3478") == "" and Session.check_turn_url("turns:example.com:5349") == "", "relay address: turn: and turns: are accepted")
	_check(Session.check_turn_url("http://evil") != "" and Session.check_turn_url("turn:a b") != "" and Session.check_turn_url("x".repeat(300)) != "", "relay address: anything else is refused")
	var old := [Session.turn_url, Session.turn_user, Session.turn_pass]
	_check(Session.set_turn("turn:relay.example:3478", "u", "p") == "" and RTCManager.ice_servers.size() == 2 and RTCManager.ice_servers[1].username == "u", "relay: a configured server is added next to STUN")
	_check(Session.set_turn("nonsense", "u", "p") != "" and Session.turn_url == "turn:relay.example:3478", "relay: a bad address changes nothing")
	Session.set_turn("", "", "")
	_check(RTCManager.ice_servers.size() == 1, "relay: cleared again, only STUN is left")
	Session.set_turn(old[0], old[1], old[2])
	# the copy/paste code format
	var JC = preload("res://scenes/join_code.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var all_ok := true
	for n in [0, 1, 2, 3, 4, 5, 6, 7, 31, 200]:
		var bytes := PackedByteArray()
		for i in n:
			bytes.append(rng.randi() & 255)
		all_ok = all_ok and JC.b32_decode(JC.b32_encode(bytes)) == bytes
	_check(all_ok, "code format: base32 round-trips bytes of every length")
	var sdp := "v=0\r\no=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n".repeat(30)
	var payload := JSON.stringify({"type": "offer", "sdp": sdp, "candidates": [{"media": "0", "index": 0, "name": "candidate:1 1 udp 2113937151 192.168.1.20 54321 typ host"}]})
	var code: String = JC.encode(payload)
	_check(code.begins_with("CG1") and code.length() < payload.length() * 0.5, "code format: compressed (%d characters for %d bytes of text)" % [code.length(), payload.length()])
	var only := true
	for ch in code:
		only = only and (JC.ALPHABET.contains(ch) or ch == "1" or ch == "C" or ch == "G")
	_check(only, "code format: letters and digits only, nothing a chat app can rewrite")
	_check(JC.decode(code).ok and JC.decode(code).text == payload, "code format: round trip")
	_check(JC.decode(code.to_lower()).ok and JC.decode(" " + code.substr(0, 40) + "\n- " + code.substr(40) + "  \r\n").ok, "code format: lower case, spaces, line breaks and dashes are ignored")
	_check(JC.decode(code.substr(0, code.length() - 5)).error == "cut off or altered", "code format: a code cut off at the end is recognised")
	_check(JC.decode(code.substr(0, code.length() / 2)).ok == false, "code format: half a code is refused")
	var flipped := code.substr(0, 50) + ("A" if code[50] != "A" else "B") + code.substr(51)
	_check(JC.decode(flipped).error == "cut off or altered", "code format: one changed character is detected")
	_check(JC.decode(code.substr(0, 20) + "!" + code.substr(21)).error == "altered", "code format: a foreign character is reported as such")
	_check(JC.decode("hello").error == "not a code" and JC.decode("").error == "empty" and JC.decode("x".repeat(50000)).ok == false, "code format: junk, empty and oversized input")
	var bomb := PackedByteArray()
	bomb.resize(5000000)
	var bomb_code: String = JC.PREFIX + JC.b32_encode(bomb.compress(FileAccess.COMPRESSION_DEFLATE) + JC._check(bomb.compress(FileAccess.COMPRESSION_DEFLATE)))
	_check(JC.decode(bomb_code).ok == false, "code format: a decompression bomb is refused (limit %d bytes)" % JC.MAX_JSON_BYTES)
	# old-style codes (plain base64) still work, also when a "+" turned into a space and the "=" was lost
	var old_style: String = Marshalls.utf8_to_base64(JSON.stringify({"type": "offer", "sdp": "v=0 old??>>", "candidates": []}))
	_check(RTCManager._decode_blob(old_style) != null, "old code: plain base64 is still accepted")
	_check(RTCManager._decode_blob(old_style.replace("+", " ")) != null and RTCManager._decode_blob(old_style.replace("\n", "")) != null, "old code: a '+' that became a space is repaired")
	_check(RTCManager._decode_blob(code.substr(0, 30)) == null and RTCManager.decode_error.contains("incomplete"), "decode error: a cut-off code says so, with the number of characters")
	# a real reply (reported by a player): it must decode, and the cut-off version must say what it saw
	var real := "CG1PCOKLE25N7NSAFEG74FPFZIUXMODABQ7ZELY3E2OSW5KUU63KXJ3UC3C4OKC24J4OC7VN5N7B7NHIVPOUZC5R6DQHYPPBK6DKPJORPVVVUPI2T7Q3NJWF66WHQSEQJ6J3K2FMJ4Y2BSJF5D2NWBPSNYXBMBOI4TWIYMEAQMZUBFBFJRJIOK3GESNZYMLFBQCFYCCW4FB3IOLWRKD2GKIFCASSQROHY2ANY3H4TE6E773ZJ643EZVOHCI25FI2AFCIEGYMYRY2376HYI5T6LVFSRSHBFJMQNBGLEFJPQHTHWZEBIXAQUM3CR4BPJR4XF6ZNS3EJBALHDGRYGCD3OHZF2LDF76DAW2SMVXNOCFDCX5Y4SPF3IC2GAKVFSHZAMUHTRRSQEYNEQCXSC7ZDPHLKYH4J2NWOQSKUFIHODB4NDEFE7H56J4JN2DEDPVL5G2LX3ZXSUNBXQZYAYPLVGSTIPE7CKBZHYFPGMHYKMGTDTKWND6YYVCIRCDK5F3POI5OB5HSOR3TG77TVW6W2UTO265R63MDK2P47SMG26AGYTN2DFD3X2B5A6NZDUGZ43TMVPKHHPNS7DA3TXWEP5BXHJSKEIDTRN2Y26MN6I4R4KJMAUZYK4UI7UEOCEMBEOXPAMJ4ASB4FKCBVCYFCOFCLCCFCHQSU4O4IEGSWEW2HHSDBXKHHFBURI5G5PFO6QYK23ND4K4USGOEHWMFZHM4D6O5OFTG4TPCZAZSNDIV6NRXXPXMYKWXGTKVPHFNWHNP7NRNN5GG566WTDTW5OTLY4QI3UVCUH2S2WB7UVV6FPC6TPK5XXXA4YKAZ474VR6AZKXKM62HPZS5XLN472BEHJ37H264G7OLO6JL5SL67R3H6DY2FGU6L5PZSR6TPXGHTTIIDQKVUIDWSHX73PLRZHZB7DRO5FYQ3CMFIQ"
	var rd = RTCManager._decode_blob(real)
	_check(rd != null and rd.type == "answer" and rd.candidates.size() == 8 and rd.sdp.begins_with("v=0"), "real code: a reply reported by a player decodes (%d candidates)" % (rd.candidates.size() if rd != null else -1))
	_check(RTCManager._decode_blob(real.substr(0, 812)) == null and RTCManager.decode_error.contains("812 characters read") and RTCManager.decode_error.contains("CG1PCOKLE"), "real code: the same code cut to 812 characters is reported with its length and start")
	# drag positions are sent relative to the dragger's seat and turned for the receiver
	var dvp := Vector2(1152, 648)
	var cen := dvp / 2.0
	var mine_bottom := Vector2(cen.x, dvp.y * 0.85)        # the dragger holds a card near their own edge
	var wire = Net.drag_to_wire(mine_bottom, dvp, 1, 4)
	var back = Net.drag_from_wire(wire, dvp, 1, 4)
	_check(back.distance_to(mine_bottom) < 0.01, "drag: the dragger's own seat gets the same position back")
	var left = Net.drag_from_wire(wire, dvp, 2, 4)      # receiver sits one seat after the dragger
	var top = Net.drag_from_wire(wire, dvp, 3, 4)
	var right = Net.drag_from_wire(wire, dvp, 4, 4)
	_check(top.y < cen.y - 100.0 and absf(top.x - cen.x) < 1.0, "drag: opposite seat sees the card at the TOP, not at the dragger's bottom (%s)" % str(top))
	_check(left.x > cen.x + 100.0 and absf(left.y - cen.y) < 1.0 or left.x < cen.x - 100.0 and absf(left.y - cen.y) < 1.0, "drag: a neighbour sees it at the side (%s)" % str(left))
	_check(left.x != right.x and absf((left.x - cen.x) + (right.x - cen.x)) < 1.0, "drag: the two neighbours see it on opposite sides")
	# the position matches where the table puts that seat's hand
	var LPm = preload("res://scenes/layout_profile.gd")
	var f = LPm.seat_frame({}, posmod(1 - 3, 4), 4, dvp)
	var want_dir: Vector2 = (f.base - cen).normalized()
	_check((top - cen).normalized().dot(want_dir) > 0.999, "drag: it lies on the line towards where the dragger's seat is drawn for the receiver")
	# other screens: the position is a fraction of the screen, so a phone dragger and a desktop receiver agree
	var phone := Vector2(390, 844)
	var w2 = Net.drag_to_wire(Vector2(195, 700), phone, 1, 4)
	var same_seat = Net.drag_from_wire(w2, dvp, 1, 4)
	_check(absf(same_seat.x - cen.x) < 0.01 and absf(same_seat.y / dvp.y - 700.0 / 844.0) < 0.001, "drag: screen sizes may differ, the position scales")
	_check(Net.drag_to_wire(Vector2(10, 20), dvp, 0, 4) == Vector2(10, 20) and Net.drag_from_wire(Vector2(10, 20), dvp, 2, 4) == Vector2(10, 20), "drag: without seats (sandbox) the plain position is used")
	_check(Net.drag_from_wire("x", dvp, 1, 4) == null and Net.drag_from_wire([1, 2], dvp, 1, 4) == null and Net.drag_from_wire([9, 0, 0], dvp, 1, 4) == null and Net.drag_from_wire([1, "a", 0], dvp, 1, 4) == null and Net.drag_from_wire([1, INF, 0], dvp, 1, 4) == null and Net.drag_from_wire(null, dvp, 1, 4) == null, "drag: malformed messages are ignored")
	var wild = Net.drag_from_wire([2, 1e30, -1e30], dvp, 1, 4)
	_check(wild != null and absf(wild.x) < 4000.0 and absf(wild.y) < 4000.0, "drag: absurd values are clamped to the screen")
	# each player is told THEIR seat outright
	GameEngine._info = {"n": 4, "names": ["a", "b", "c", "d"], "seat_of_peer": {1: 1, 2: 2, 3: 3}, "packs": []}
	_check(GameEngine._info_for(3).seat == 3 and GameEngine._info_for(2).seat == 2 and GameEngine._info_for(1).seat == 1, "match info: every player is told their own seat")
	_check(GameEngine._info_for(9).seat == 0 and not GameEngine._info.has("seat"), "match info: an unknown peer gets 0, and the shared info is not modified")
	GameEngine._info = {}
	# hand arrangement rules
	var HR = load("res://scenes/hand_rule.gd")
	var st: Dictionary = HR.default_state()
	var rl: Array = HR.build(st)
	_check(rl.size() == 2 and rl[0].key == "suit" and rl[0].order == ["clubs", "diamonds", "spades", "hearts"] and rl[1].key == "rank" and rl[1].dir == "asc", "hand rule: suit first, rank up by default")
	st = HR.move_suit(st, 3, 0)
	_check(st.suits == ["hearts", "clubs", "diamonds", "spades"], "hand rule: a suit chip moved to the front")
	st = HR.move_suit(st, 0, 99)
	_check(st.suits == ["clubs", "diamonds", "spades", "hearts"], "hand rule: moves are clamped")
	_check(HR.move_suit(st, 9, 0).suits == st.suits, "hand rule: a bad index changes nothing")
	var st2: Dictionary = HR.move_key(st, 1, 0)
	st2.keys[0].dir = "desc"
	var rf: Array = HR.build(st2)
	_check(rf[0].key == "rank" and rf[0].dir == "desc" and rf[1].key == "suit", "hand rule: rank first, high to low")
	st2.keys[0].on = false
	_check(HR.build(st2).size() == 1 and HR.build(st2)[0].key == "suit", "hand rule: a switched-off key is left out")
	_check(HR.alternate(st).suits == ["clubs", "diamonds", "spades", "hearts"], "hand rule: alternate colours (black, red, black, red)")
	_check(HR.alternate(HR.move_suit(st, 3, 1)).suits == ["clubs", "hearts", "spades", "diamonds"], "hand rule: alternating keeps each colour's order")
	_check(HR.clean_state({"suits": ["a", "a", 5, "b"], "keys": [{"name": "rank", "dir": "desc", "on": "yes"}, {"name": "evil"}]}).suits == ["a", "b"] and HR.clean_state("junk").suits.size() == 4, "hand rule: saved state is sanitised")
	var cs: Dictionary = HR.clean_state({"keys": [{"name": "rank", "dir": "desc", "on": "yes"}, {"name": "evil"}]})
	_check(cs.keys.size() == 2 and cs.keys[0].name == "rank" and cs.keys[0].on == false and cs.keys[1].name == "suit", "hand rule: unknown keys dropped, missing ones added last, non-bool 'on' is off")
	_check(HR.with_suits(HR.default_state(), ["stars", "hearts", 3]).suits == ["clubs", "diamonds", "spades", "hearts", "stars"], "hand rule: unseen suits are added at the end")
	_check(HR.symbol("hearts") == "♥" and HR.symbol("stars") == "sta" and HR.symbol("stars", {"symbols": {"stars": "★"}}) == "★", "hand rule: suit symbols, a game may name its own")
	var spec := {"suits": ["stars", "moons"], "keys": [{"name": "suit", "kind": "suit", "label": "Suit"}, {"name": "cost", "kind": "field", "label": "Cost"}, {"name": "value", "kind": "named", "label": "Value"}]}
	var sd: Dictionary = HR.default_state(spec)
	_check(sd.suits == ["stars", "moons"] and sd.keys.size() == 3 and sd.keys[0].on and not sd.keys[1].on, "game spec: its suits, its keys (suit on, others off)")
	sd.keys[1].on = true
	sd.keys[2].on = true
	sd.keys[2].dir = "desc"
	var sr: Array = HR.build(sd, spec)
	_check(sr.size() == 3 and sr[1] == {"key": "field", "field": "cost", "dir": "asc"} and sr[2] == {"key": "named", "name": "value", "dir": "desc"}, "game spec: field and named keys go to the host")
	_check(HR.clean_state({"keys": [{"name": "rank", "on": true}]}, spec).keys.size() == 3, "game spec: keys the game does not offer are dropped")
	_check(HR.offered_keys({}).size() == 2 and HR.offered_keys({"keys": "x"}).size() == 2, "game spec: default keys are suit and rank")
	_check(HR.load_state("../../etc/passwd").keys.size() == 2, "hand rule: odd game ids are safe")
	# after leaving a game the engine must be its own host again (playing the next game against bots)
	RTCManager.start_as_host()
	RTCManager.reset()
	_check(get_tree().get_multiplayer().is_server(), "after reset the player is an offline host again (can start another match)")
	_check(Array(get_tree().get_multiplayer().get_peers()).is_empty(), "after reset there are no peers")
	# build stamp
	var BI = load("res://autoload/BuildInfo.gd")
	_check(BI.label_text(BI.parse('{"commit": "ab12cd3+", "build": "261223.0014"}')) == "ab12cd3+ · 261223.0014" and BI.parse("junk") == {"commit": "dev", "build": "dev"} and BI.parse('{"commit": "a b\\n"}').commit == "ab", "build stamp: parsed, cleaned, falls back to dev")
	var SE = load("res://addons/build_stamp/stamp_export.gd")
	_check(SE.make_info("ab12cd3", {"year": 2026, "month": 12, "day": 3, "hour": 0, "minute": 14}) == {"commit": "ab12cd3", "build": "261203.0014"} and SE.make_info("", {"year": 2026, "month": 1, "day": 1, "hour": 23, "minute": 59}).commit == "nogit", "build stamp: build number from the export time, nogit fallback")
	_check(SE.deploy_mode("DEPLOY_HOST=x\nDEPLOY_ON_EXPORT=1\n") == "web" and SE.deploy_mode("DEPLOY_ON_EXPORT=1\nDEPLOY_BRIDGE_ON_EXPORT=1") == "all" and SE.deploy_mode("DEPLOY_BRIDGE_ON_EXPORT=1") == "" and SE.deploy_mode("# DEPLOY_ON_EXPORT=1") == "" and SE.deploy_mode("") == "" and SE.deploy_mode("DEPLOY_ON_EXPORT=\"1\"  # on") == "web" and SE.deploy_mode("export DEPLOY_ON_EXPORT=1") == "web", "deploy: only an explicit DEPLOY_ON_EXPORT=1 deploys")
	# invitation links and the about page
	var S = load("res://autoload/Session.gd")
	_check(S.parse_invite_query("?room=abc234") == {"room": "ABC234"} and S.parse_invite_query("?room=ABC234&server=wss%3A%2F%2Fb.example%2Fx") == {"room": "ABC234", "server": "wss://b.example/x"}, "invite: older readable form still accepted")
	_check(S.parse_invite_query("?room=ABC234&server=javascript:alert(1)") == {"room": "ABC234"} and S.parse_invite_query("?room=ABC234&server=wss://a b") == {"room": "ABC234"}, "invite: non-websocket or spaced server ignored")
	_check(S.parse_invite_query("?room=ABC01I").is_empty() and S.parse_invite_query("?room=ABC").is_empty() and S.parse_invite_query("").is_empty() and S.parse_invite_query("?server=wss://x.example").is_empty() and S.parse_invite_query("?room=" + "A".repeat(900)).is_empty(), "invite: bad or missing room gives nothing")
	var l1: String = S.make_invite_link("https://x.example/play/index.html?old=1#frag", "ABC234")
	_check(l1.begins_with("https://x.example/play/index.html?j=") and not l1.contains("ABC234") and not l1.contains("#"), "invite link: query and fragment replaced, room code not readable in it")
	_check(S.parse_invite_query(l1.get_slice("?", 1)) == {"room": "ABC234"}, "invite link round-trips")
	var l2: String = S.make_invite_link("https://x.example/", "ABC234", "wss://b.example/s")
	_check(not l2.contains("b.example") and S.parse_invite_query(l2.get_slice("?", 1)) == {"room": "ABC234", "server": "wss://b.example/s"}, "invite link with a custom server round-trips, server hidden")
	_check(S.decode_invite("!!!!!!!!!").is_empty() and S.decode_invite(S.encode_invite("ZZZZZZ|x")).is_empty() and S.decode_invite(Marshalls.utf8_to_base64("ABC234|http://x.example/long-enough")).is_empty(), "invite token: garbage rejected")
	_check(S.normalize_server_url("bridge.example.com") == "wss://bridge.example.com" and S.normalize_server_url("  bridge.example.com/signal/ ") == "wss://bridge.example.com/signal/", "server address: wss:// added")
	_check(S.normalize_server_url("https://b.example") == "wss://b.example" and S.normalize_server_url("http://192.168.1.5:8080") == "ws://192.168.1.5:8080" and S.normalize_server_url("wss://b.example:8443") == "wss://b.example:8443", "server address: http(s) converted, explicit schemes kept")
	_check(S.normalize_server_url("localhost:8080") == "ws://localhost:8080" and S.normalize_server_url("192.168.0.7:9") == "ws://192.168.0.7:9" and S.normalize_server_url("172.20.0.1") == "ws://172.20.0.1" and S.normalize_server_url("172.40.0.1") == "wss://172.40.0.1", "server address: local names get ws://")
	_check(S.normalize_server_url("ws://bridge.example.com") == "wss://bridge.example.com" and S.normalize_server_url("ws://bridge.example.com:80/x") == "wss://bridge.example.com/x" and S.normalize_server_url("ws://bridge.example.com:8080") == "ws://bridge.example.com:8080" and S.normalize_server_url("ws://localhost:8080") == "ws://localhost:8080", "server address: ws:// to a public name becomes wss:// (avoids the redirect), other ports and local hosts kept")
	_check(S.normalize_server_url("") == "" and S.normalize_server_url("a b") == "" and S.normalize_server_url("ftp://x.example") == "", "server address: nonsense rejected")
	_check(S.default_bridge_for_host("play.example.com") == "wss://bridge.play.example.com" and S.default_bridge_for_host("www.example.com") == "wss://bridge.example.com" and S.default_bridge_for_host("bridge.example.com") == "wss://bridge.example.com", "default bridge: bridge.<host>")
	_check(S.default_bridge_for_host("localhost") == "" and S.default_bridge_for_host("192.168.1.2") == "" and S.default_bridge_for_host("") == "" and S.default_bridge_for_host("host") == "", "default bridge: none for localhost, IPs, bare names")
	var M = load("res://scenes/menu.gd")
	_check(M.about_pack_lines([{"name": "A", "license": "CC0"}, {"id": "b"}, 5]) == "A: CC0\nb: no license stated", "about: license lines")
	_check(M.about_pack_lines([]) == "(none)" and M.about_engine_text().begins_with("Godot Engine"), "about: engine text available")
	# relay servers handed out by the bridge
	var R = load("res://autoload/RTCManager.gd")
	_check(not R.coord_ready(false, true, 99999, 5) and R.coord_ready(true, true, 0, 0) and not R.coord_ready(true, false, 100, 5) and R.coord_ready(true, false, 8000, 1) and not R.coord_ready(true, false, 8000, 0), "bridge handshake: sent when gathering is complete, or after the wait with candidates; never without a description")
	var ok1: Array = R.sanitize_ice_servers([{"urls": ["turn:h:3478", "http://evil", "turns:h:5349"], "username": "1:ab", "credential": "xyz"}, {"urls": "stun:h:3478"}, {"urls": ["file:///etc"]}, 5, {"urls": [1, null]}])
	_check(ok1.size() == 2 and ok1[0].urls == ["turn:h:3478", "turns:h:5349"] and ok1[0].username == "1:ab" and ok1[1].urls == ["stun:h:3478"] and not ok1[1].has("username"), "bridge ICE: valid entries kept, bad URLs and entries dropped")
	_check(R.sanitize_ice_servers("x").is_empty() and R.sanitize_ice_servers(null).is_empty() and R.sanitize_ice_servers([{"urls": ["turn:" + "a".repeat(300)]}]).is_empty(), "bridge ICE: wrong types and over-long URLs ignored")
	_check(R.sanitize_ice_servers([{"urls": ["stun:a"]}, {"urls": ["stun:b"]}, {"urls": ["stun:c"]}, {"urls": ["stun:d"]}, {"urls": ["stun:e"]}]).size() == 4, "bridge ICE: at most 4 entries")
	RTCManager.configure_turn(["turn:mine:3478"], "u", "p")
	RTCManager._handle_coord_message({"type": "room_created", "room": "ABCDEF", "ice_servers": [{"urls": ["turn:b:3478"], "username": "1:a", "credential": "c"}]})
	_check(RTCManager.ice_servers.size() == 3 and RTCManager.ice_servers[1].urls == ["turn:mine:3478"] and RTCManager.ice_servers[2].urls == ["turn:b:3478"], "bridge ICE: appended after the default STUN and the player's own relay")
	RTCManager._handle_coord_message({"type": "peer_join", "client_id": 2, "ice_servers": []})
	_check(RTCManager.ice_servers.size() == 2, "bridge ICE: a refreshed (empty) list replaces the old one")
	RTCManager._user_ice = []
	RTCManager._bridge_ice = []
	RTCManager._rebuild_ice()
	# save games
	var SG = load("res://scenes/save_game.gd")
	var lg: Array = []
	SG.log_call(lg, "tick", {"dt": 0.25})
	SG.log_call(lg, "tick", {"dt": 0.25})
	SG.log_call(lg, "action", {"seat": 1, "name": "x", "args": {}})
	SG.log_call(lg, "tick", {"dt": 0.25})
	_check(lg.size() == 3 and lg[0].n == 2 and not lg[1].has("n"), "save: identical ticks are run-length coded, other calls keep their order")
	var sv: Dictionary = SG.make("hearts", "Hearts", {"players": [{"name": "A", "bot": false}, {"name": "B", "bot": true}], "seed": 5, "options": {}}, lg, {"1": "d"}, 2)
	_check(SG.validate(sv) == "" and SG.validate(JSON.parse_string(SG.to_text(sv))) == "", "save: a made save validates, also after a JSON round trip")
	_check(SG.parse(SG.to_text(sv)).has("calls") and SG.parse("nonsense").has("error") and SG.parse("[1]").has("error"), "save: parse")
	var bad: Dictionary = sv.duplicate(true)
	bad.calls.append({"f": "load", "d": {}})
	_check(SG.validate(bad) != "", "save: only action/event/tick/config calls are accepted")
	bad = sv.duplicate(true)
	bad.start.players.append({"name": 5, "bot": false})
	_check(SG.validate(bad) != "", "save: wrong player types rejected")
	bad = sv.duplicate(true)
	bad.calls[0]["n"] = 99999999
	_check(SG.validate(bad) != "", "save: absurd repeat counts rejected")
	bad = sv.duplicate(true)
	bad.format = "x"
	_check(SG.validate(bad) != "" and SG.validate({}) != "", "save: wrong format rejected")
	var w: Dictionary = SG.write(sv)
	_check(w.has("path") and SG.list_saves().any(func(e): return e.path == w.path), "save: written and listed")
	var ul: Array = [{"f": "action", "d": {"seat": 1, "name": "select", "args": {}}}, {"f": "tick", "d": {"dt": 0.25}, "n": 3}, {"f": "action", "d": {"seat": 2, "name": "select", "args": {}}}, {"f": "action", "d": {"seat": 2, "name": "__reorder", "args": {}}}]
	_check(SG.last_move(ul) == 2 and SG.last_move(ul, 1) == 0 and SG.last_move(ul, 3) == -1 and SG.moves_after(ul, 0) == 2 and SG.moves_after(ul, 2) == 1, "undo: last move ignores hand tidying; counts the moves that would be lost")
	SG.delete(w.path)
	SG.delete("user://other/../x.json")
	_check(not SG.list_saves().any(func(e): return e.path == w.path), "save: deleted")
	var DL = load("res://scenes/downloads.gd")
	var dls: Array = DL.parse('{"android":{"file":"cardgamer.apk","size":47185920,"build":"261224.1200"},"linux":{"file":"../evil","size":1},"windows":{"file":"a b"},"mac":{"file":"x"}}', "https://g.example.org/play/index.html?j=abc")
	_check(dls.size() == 1 and dls[0].url == "https://g.example.org/play/downloads/cardgamer.apk" and dls[0].text.begins_with("Android (APK) (45 MB)"), "downloads: only safe file names, link built from the page folder")
	_check(DL.parse("x", "https://a.b/").is_empty() and DL.parse('{"android":{"file":"a.apk"}}', "file:///x").is_empty() and DL.folder("https://a.b") == "https://a.b/", "downloads: bad input ignored")
	var SE2 = load("res://addons/build_stamp/stamp_export.gd")
	_check(SE2.platform_of(PackedStringArray(["template_debug", "android", "arm64"])) == "android" and SE2.platform_of(PackedStringArray(["web"])) == "", "deploy: platform detection")
	var RM = RTCManager
	var hostc := "candidate:1 1 UDP 2122252543 192.168.1.5 50000 typ host"
	var relc := "candidate:2 1 UDP 41885439 203.0.113.9 60000 typ relay raddr 0.0.0.0 rport 0"
	var srfc := "candidate:3 1 UDP 1686052607 198.51.100.2 51000 typ srflx raddr 192.168.1.5 rport 50000"
	_check(RM.candidate_type(hostc) == "host" and RM.candidate_type(relc) == "relay" and RM.candidate_type(srfc) == "srflx" and RM.candidate_type("junk") == "", "ice: candidate types")
	var cl: Array = [{"name": hostc}, {"name": relc}, {"name": srfc}]
	_check(RM.filter_candidates(cl, "relay").size() == 1 and RM.filter_candidates(cl, "direct").size() == 2 and RM.filter_candidates(cl, "auto").size() == 3, "ice: policy filters candidates")
	var sdpx := "v=0\na=candidate:1 1 UDP 1 1.2.3.4 5 typ host\na=candidate:2 1 UDP 1 9.9.9.9 5 typ relay\nm=application\n"
	_check(not RM.filter_sdp(sdpx, "relay").contains("typ host") and RM.filter_sdp(sdpx, "relay").contains("typ relay") and RM.filter_sdp(sdpx, "direct").contains("typ host") and not RM.filter_sdp(sdpx, "direct").contains("typ relay") and RM.filter_sdp(sdpx, "auto") == sdpx and RM.filter_sdp(sdpx, "relay").contains("m=application"), "ice: policy filters sdp lines")
	var tc: Dictionary = RM.count_types(cl, sdpx)
	_check(tc.get("host") == 2 and tc.get("relay") == 2 and tc.get("srflx") == 1, "ice: type counts")
	var sv_policy: String = RM.ice_policy
	RM.ice_policy = "auto"
	RM._remote_types[77] = {"relay": 2}
	RM._remote_types[78] = {"relay": 1, "host": 1}
	_check(RM.link_kind(77) == "relay" and RM.link_kind(78) == "" and RM.link_label(78) == "", "ice: a peer that offered only relay candidates means a relay link")
	RM.ice_policy = "direct"
	_check(RM.link_kind(78) == "direct", "ice: direct-only policy is known to be direct")
	RM.ice_policy = "relay"
	_check(RM.link_kind(78) == "relay", "ice: relay policy is known to be relay")
	RM.ice_policy = sv_policy
	RM._remote_types.erase(77)
	RM._remote_types.erase(78)
	_check(Session.clean_policy("x") == "auto" and Session.clean_policy("relay") == "relay", "ice: policy names are validated")
	var RS = load("res://scenes/room_state.gd")
	_check(RS.ping_text({"state": "connected", "ping": 40.0, "link": "relay"}) == "40 ms relay" and RS.ping_text({"state": "connected", "ping": 40.0, "relay": true}) == "40 ms probably relay" and RS.ping_text({"state": "connected", "ping": 40.0}) == "40 ms", "room: link label in the roster")
	print("RESULT: %s" % ("PASS" if _fails == 0 else "%d FAILED" % _fails))
	get_tree().quit(_fails)
