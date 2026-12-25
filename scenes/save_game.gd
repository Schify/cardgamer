extends RefCounted
# Save games. A save is not a dump of the game's tables: it is the RECORD of what the host told the Lua game
# (start with its seed, then every action, connection event, timer step), and loading plays that record back on a
# fresh game. That works for every mod, including ones that keep private state in Lua, and needs no support from them,
# as long as they are deterministic (use g:rand, not os.time; the core already enforces the seeded RNG).
#
# The file is JSON:
#   {format, version, game, name, saved, start:{players,seed,options}, calls:[{f,d,n?}], digests:{seat:digest}}
# It contains the seed and so every hidden card: keep it to yourself, like the deck itself.
# Loading never trusts the file: shape, sizes and call names are checked here, the engine re-validates every action.

const FORMAT := "cardgamer-save"
const VERSION := 1
const LOGGED := ["action", "event", "tick", "config"]
const MAX_BYTES := 8 * 1024 * 1024
const MAX_CALLS := 200000
const MAX_SEATS := 16
const DIR := "user://saves"

static func log_call(log: Array, fn: String, data: Dictionary) -> void:
	if fn == "tick" and not log.is_empty():
		var last: Dictionary = log[log.size() - 1]
		if last.f == "tick" and last.d == data:
			last["n"] = int(last.get("n", 1)) + 1
			return
	log.append({"f": fn, "d": data.duplicate(true)})

static func make(game: String, name: String, start: Dictionary, log: Array, digests: Dictionary, _seats: int) -> Dictionary:
	return {"format": FORMAT, "version": VERSION, "game": game, "name": name,
		"saved": Time.get_datetime_string_from_system(false, true),
		"start": start.duplicate(true), "calls": log.duplicate(true), "digests": digests}

static func validate(d: Dictionary) -> String:
	if d.get("format", "") != FORMAT:
		return "This is not a CardGamer save"
	if not (d.get("version") is float or d.get("version") is int) or int(d.version) > VERSION:
		return "This save was made by a newer version"
	if not d.get("game") is String or str(d.game) == "" or str(d.game).length() > 64:
		return "The save has no game"
	var st = d.get("start")
	if not st is Dictionary or not st.get("players") is Array or not st.get("options") is Dictionary:
		return "The save is damaged (start)"
	if not (st.get("seed") is float or st.get("seed") is int):
		return "The save is damaged (seed)"
	var np: int = st.players.size()
	if np < 1 or np > MAX_SEATS:
		return "The save is damaged (players)"
	for p in st.players:
		if not p is Dictionary or not p.get("name") is String or not p.get("bot") is bool or str(p.name).length() > 64:
			return "The save is damaged (player)"
	if not d.get("calls") is Array or d.calls.size() > MAX_CALLS:
		return "The save is damaged (calls)"
	if not d.get("digests") is Dictionary:
		return "The save is damaged (digests)"
	for e in d.calls:
		if not e is Dictionary or not LOGGED.has(e.get("f")) or not e.get("d") is Dictionary:
			return "The save is damaged (call)"
		var n = e.get("n", 1)
		if not (n is float or n is int) or int(n) < 1 or int(n) > 1000000:
			return "The save is damaged (count)"
		if e.f != "tick" and e.has("n") and int(n) != 1:
			return "The save is damaged (count)"
	return ""

static func parse(text: String) -> Dictionary:
	if text.length() > MAX_BYTES:
		return {"error": "That save file is too large"}
	var v = JSON.parse_string(text)
	if not v is Dictionary:
		return {"error": "That is not a save file"}
	var bad := validate(v)
	if bad != "":
		return {"error": bad}
	return v

static func to_text(d: Dictionary) -> String:
	return JSON.stringify(d)

static func _safe(s: String) -> String:
	var out := ""
	for c in s.to_lower():
		out += c if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") else "_"
	return out.left(24)

# Write into user://saves. Returns {path} or {error}.
static func write(d: Dictionary) -> Dictionary:
	DirAccess.make_dir_recursive_absolute(DIR)
	var stamp := Time.get_datetime_string_from_system(false, true).replace(":", "").replace("-", "").replace("T", "_").replace(" ", "_")
	var path := "%s/%s_%s.json" % [DIR, _safe(str(d.game)), stamp]
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return {"error": "Could not write the save (%s)" % error_string(FileAccess.get_open_error())}
	f.store_string(to_text(d))
	f.close()
	return {"path": path}

# [{path, name, game, saved, humans}] newest first; unreadable files are skipped.
static func list_saves() -> Array:
	var out: Array = []
	var dir := DirAccess.open(DIR)
	if dir == null:
		return out
	for fn in dir.get_files():
		if not fn.ends_with(".json"):
			continue
		var p := "%s/%s" % [DIR, fn]
		var f := FileAccess.open(p, FileAccess.READ)
		if f == null or f.get_length() > MAX_BYTES:
			continue
		var d := parse(f.get_as_text())
		if d.has("error"):
			continue
		var humans := 0
		for pl in d.start.players:
			if not pl.bot:
				humans += 1
		out.append({"path": p, "name": str(d.get("name", d.game)), "game": d.game, "saved": str(d.get("saved", "")), "humans": humans, "players": d.start.players.size()})
	out.sort_custom(func(a, b): return a.path > b.path)
	return out

static func delete(path: String) -> void:
	if path.begins_with(DIR + "/") and not ".." in path:
		DirAccess.remove_absolute(path)

# ---- undo helpers: which logged call is "the last move"
# Hand tidying is not a move.
static func is_move(e: Dictionary) -> bool:
	if e.f != "action":
		return false
	var name := str(e.d.get("name", ""))
	return name != "__reorder" and name != "__sortrule"

# Index of the last move (of `seat`, or anybody when seat is 0), -1 if none.
static func last_move(log: Array, seat := 0) -> int:
	for i in range(log.size() - 1, -1, -1):
		var e: Dictionary = log[i]
		if is_move(e) and (seat == 0 or int(e.d.get("seat", 0)) == seat):
			return i
	return -1

# Moves from index on (that is how many a rollback to there loses).
static func moves_after(log: Array, idx: int) -> int:
	var n := 0
	for i in range(idx, log.size()):
		if is_move(log[i]):
			n += 1
	return n
