extends RefCounted
# What mod.json says about player counts and options. Pure functions (no Lua), so the menu/lobby can use them and tests can check them.
#   "players": [3, 4, 5]                 allowed counts, or  {"min": 3, "max": 6}
#   "min_players"/"max_players"          older spelling of the same (a continuous range)
#   "player_notes": {"3": "The 2 of diamonds is removed"}      shown in the lobby for that count
#   "options": [{"id": "target", "label": "Play to", "values": [50, 100], "default": 100}]
# Options are flat: values are numbers, strings or booleans. Lua reads them as g.options.<id>.
const MAX_COUNT := 12
const MAX_OPTIONS := 8
const MAX_VALUES := 12

static func counts(mod: Dictionary) -> Array:
	var out: Array = []
	var p = mod.get("players")
	if p is Dictionary and p.has("min"):
		var lo := clampi(int(p.get("min", 2)), 1, MAX_COUNT)
		var hi := clampi(int(p.get("max", lo)), lo, MAX_COUNT)
		for n in range(lo, hi + 1):
			out.append(n)
	elif p is Array:
		for v in p:
			if (v is int or v is float) and int(v) >= 1 and int(v) <= MAX_COUNT and not out.has(int(v)):
				out.append(int(v))
		out.sort()
	if out.is_empty():
		var lo2 := clampi(int(mod.get("min_players", 2)), 1, MAX_COUNT)
		var hi2 := clampi(int(mod.get("max_players", lo2)), lo2, MAX_COUNT)
		for n in range(lo2, hi2 + 1):
			out.append(n)
	return out

# The number of seats for this many humans: `want` if the game allows it, else the smallest allowed count that fits everybody.
# Returns {n, error}. error is "" on success.
static func pick_count(mod: Dictionary, humans: int, want := 0) -> Dictionary:
	var allowed := counts(mod)
	var biggest: int = allowed[allowed.size() - 1]
	if humans > biggest:
		return {"n": 0, "error": "%d people are here but %s supports at most %d" % [humans, str(mod.get("name", "this game")), biggest]}
	if want > 0:
		if not allowed.has(want):
			return {"n": 0, "error": "%s is not played with %d players" % [str(mod.get("name", "This game")), want]}
		if want < humans:
			return {"n": 0, "error": "%d people are here: pick at least %d players" % [humans, humans]}
		return {"n": want, "error": ""}
	for c in allowed:
		if c >= humans:
			return {"n": c, "error": ""}
	return {"n": 0, "error": "no allowed player count fits"}

# the count the menu preselects: "default_players" if the game allows it, else the largest count up to 4, else the smallest
static func default_count(mod: Dictionary) -> int:
	var allowed := counts(mod)
	var d := int(mod.get("default_players", 0))
	if allowed.has(d):
		return d
	var best: int = allowed[0]
	for c in allowed:
		if c <= 4:
			best = c
	return best

static func note_for(mod: Dictionary, n: int) -> String:
	var notes = mod.get("player_notes")
	return str(notes.get(str(n), "")) if notes is Dictionary else ""

# Option definitions, cleaned: [{id, label, values: [..], default}]
static func option_defs(mod: Dictionary) -> Array:
	var out: Array = []
	var raw = mod.get("options")
	if not raw is Array:
		return out
	for o in raw:
		if out.size() >= MAX_OPTIONS or not o is Dictionary:
			continue
		var id := str(o.get("id", ""))
		var vals = o.get("values")
		if id == "" or id.length() > 32 or not _id_ok(id) or not vals is Array or vals.is_empty():
			continue
		var clean: Array = []
		for v in vals:
			if (v is int or v is float or v is String or v is bool) and clean.size() < MAX_VALUES:
				clean.append(_norm(v))
		if clean.is_empty():
			continue
		var d = _norm(o.get("default", clean[0]))
		if not clean.has(d):
			d = clean[0]
		out.append({"id": id, "label": str(o.get("label", id)), "values": clean, "default": d})
	return out

# What the player chose, forced to what the game offers (unknown ids dropped, bad values -> default).
static func normalize_options(mod: Dictionary, given) -> Dictionary:
	var res := {}
	var g: Dictionary = given if given is Dictionary else {}
	for d in option_defs(mod):
		var v = _norm(g.get(d.id, d.default))
		res[d.id] = v if d.values.has(v) else d.default
	return res

static func _id_ok(id: String) -> bool:
	for i in id.length():
		var c := id.unicode_at(i)
		if not ((c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95):
			return false
	return true

# JSON numbers are floats; whole ones compare as ints so 100 == 100.0 in value lists
static func _norm(v):
	if v is float and v == floorf(v) and absf(v) < 1.0e9:
		return int(v)
	return v
