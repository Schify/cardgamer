extends RefCounted
# Who is in the room and how good their connection is. Pure helpers (no nodes, no network) so they can be tested.
#
# The host builds the room state and sends it to everybody about once a second; clients only DISPLAY it.
# Because it comes over the network it is sanitised on arrival: types, lengths and counts are forced into range.
#
#   room = { "rows": [row...], "game": {id, name, count, options} }
#   row  = { id (peer id, 0 = nobody connected), seat (0 in the lobby), name, host, ready, ping (ms, -1 unknown),
#            relay (bool), state: "connected" | "away" }

const MAX_ROWS := 16
const GOOD_MS := 60
const OK_MS := 120

static func ping_class(ms: float) -> String:
	if ms < 0.0:
		return "none"
	if ms < GOOD_MS:
		return "good"
	if ms < OK_MS:
		return "ok"
	return "bad"

static func ping_color(ms: float) -> Color:
	match ping_class(ms):
		"good":
			return Color(0.45, 0.85, 0.5)
		"ok":
			return Color(0.95, 0.8, 0.35)
		"bad":
			return Color(0.95, 0.45, 0.4)
	return Color(0.65, 0.65, 0.65)

# "34 ms", "34 ms relay", "..." while there is no measurement yet, "host" for the host's own row
static func ping_text(row: Dictionary) -> String:
	if bool(row.get("host", false)):
		return "host"
	if str(row.get("state", "connected")) == "away":
		return "away"
	var ms := float(row.get("ping", -1.0))
	if ms < 0.0:
		return "..."
	var link := str(row.get("link", ""))
	if link == "" and bool(row.get("relay", false)):
		link = "probably relay"
	return "%d ms%s" % [int(round(ms)), (" " + link) if link != "" else ""]

static func _s(v, n: int) -> String:
	return str(v).strip_edges().left(n) if (v is String or v is int or v is float) else ""

static func _b(v) -> bool:
	return v is bool and v

static func _clean_row(r) -> Dictionary:
	if not (r is Dictionary):
		return {}
	var ping := -1.0
	var p = r.get("ping", -1)
	if (p is int or p is float) and is_finite(float(p)):
		ping = clampf(float(p), -1.0, 9999.0)
	var state := "away" if str(r.get("state", "")) == "away" else "connected"
	return {"id": clampi(int(r.get("id", 0)) if (r.get("id", 0) is int or r.get("id", 0) is float) else 0, 0, 2147483647),
		"seat": clampi(int(r.get("seat", 0)) if (r.get("seat", 0) is int or r.get("seat", 0) is float) else 0, 0, 64),
		"name": _s(r.get("name", ""), 24), "host": _b(r.get("host", false)), "ready": _b(r.get("ready", false)),
		"ping": ping, "relay": _b(r.get("relay", false)), "state": state,
		"link": str(r.get("link", "")) if str(r.get("link", "")) in ["relay", "direct", "probably relay"] else ""}

static func sanitize(d) -> Dictionary:
	var out := {"rows": [], "game": {}}
	if not (d is Dictionary):
		return out
	var rows = d.get("rows", [])
	if rows is Array:
		for r in rows:
			var c := _clean_row(r)
			if not c.is_empty() and out.rows.size() < MAX_ROWS:
				out.rows.append(c)
	var g = d.get("game", {})
	if g is Dictionary:
		var opts := {}
		var o = g.get("options", {})
		if o is Dictionary:
			for k in o:
				if opts.size() < 12 and (k is String) and (o[k] is String or o[k] is int or o[k] is float or o[k] is bool):
					opts[str(k).left(32)] = o[k] if not (o[k] is String) else str(o[k]).left(32)
		var cnt = g.get("count", 0)
		out.game = {"id": _s(g.get("id", ""), 48), "name": _s(g.get("name", ""), 48),
			"count": clampi(int(cnt) if (cnt is int or cnt is float) else 0, 0, 64), "options": opts}
	return out

# "Hearts - 4 players - target 100"
static func game_text(game: Dictionary, labels := {}) -> String:
	if str(game.get("name", "")) == "":
		return ""
	var parts: Array = [str(game.name)]
	if int(game.get("count", 0)) > 0:
		parts.append("%d players" % int(game.count))
	var o: Dictionary = game.get("options", {})
	var keys := o.keys()
	keys.sort()
	for k in keys:
		parts.append("%s %s" % [str(labels.get(k, k)), str(o[k])])
	return " · ".join(parts)

static func row_for_seat(rows: Array, seat: int) -> Dictionary:
	for r in rows:
		if int(r.get("seat", 0)) == seat and seat != 0:
			return r
	return {}
