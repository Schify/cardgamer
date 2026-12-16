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
	_check(RoomState.ping_text({"ping": 34.4}) == "34 ms" and RoomState.ping_text({"ping": 150.0, "relay": true}) == "150 ms relay", "ping text, with relay marker")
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
	print("RESULT: %s" % ("PASS" if _fails == 0 else "%d FAILED" % _fails))
	get_tree().quit(_fails)
