extends RefCounted
# A player's way of arranging their hand: which sort keys count, in which order and direction, and the order of the
# suits (a list the player arranges by dragging suit chips). What a game offers comes from the Lua zone option
# `arrange` (see games/README.md); without one the keys are suit and rank. build() turns the choice into the plain-data
# rule the host understands (cg.clean_sort_rule in lua/cg_core.lua). The choice is remembered per game on this device.

const DEFAULT_SUITS := ["clubs", "diamonds", "spades", "hearts"]
const SYMBOL := {"clubs": "♣", "diamonds": "♦", "spades": "♠", "hearts": "♥"}
const CFG := "user://hand_rule.cfg"
const BUILTIN := {"suit": "Suit", "rank": "Rank", "color": "Colour", "id": "Card"}

# the keys a game offers: [{name, kind, label}]
static func offered_keys(spec: Dictionary) -> Array:
	var out: Array = []
	var ks = spec.get("keys")
	if ks is Array:
		for k in ks:
			if k is Dictionary and k.get("name") is String and k.get("kind") is String:
				out.append({"name": str(k.name).left(24), "kind": str(k.kind), "label": str(k.get("label", k.name)).left(40)})
	if out.is_empty():
		out = [{"name": "suit", "kind": "suit", "label": "Suit"}, {"name": "rank", "kind": "rank", "label": "Rank"}]
	return out

static func default_suits(spec: Dictionary) -> Array:
	var out: Array = []
	var ss = spec.get("suits")
	if ss is Array:
		for v in ss:
			if v is String and v != "" and v.length() <= 24 and not out.has(v) and out.size() < 16:
				out.append(v)
	return out if not out.is_empty() else DEFAULT_SUITS.duplicate()

# state = {suits: [..], keys: [{name, dir, on}], keep: bool}
static func default_state(spec := {}) -> Dictionary:
	var keys: Array = []
	for k in offered_keys(spec):
		keys.append({"name": k.name, "dir": "asc", "on": k.kind == "suit" or k.kind == "rank"})
	return {"suits": default_suits(spec), "keys": keys, "keep": true}

# anything (a saved file, a message) turned into a valid state for this game
static func clean_state(s, spec := {}) -> Dictionary:
	var out := default_state(spec)
	if not (s is Dictionary):
		return out
	var suits: Array = []
	if s.get("suits") is Array:
		for v in s.suits:
			if v is String and v != "" and v.length() <= 24 and not suits.has(v) and suits.size() < 16:
				suits.append(v)
	if not suits.is_empty():
		out.suits = suits
	var offered := {}
	for k in offered_keys(spec):
		offered[k.name] = true
	var keys: Array = []
	var seen := {}
	if s.get("keys") is Array:
		for k in s.keys:
			if k is Dictionary and k.get("name") is String and offered.has(k.name) and not seen.has(k.name):
				seen[k.name] = true
				var on = k.get("on", false)
				keys.append({"name": k.name, "dir": "desc" if k.get("dir") == "desc" else "asc", "on": on is bool and on})
	if not keys.is_empty():
		for k in out.keys:     # offered keys the saved choice does not know yet go last, switched off
			if not seen.has(k.name):
				keys.append({"name": k.name, "dir": "asc", "on": false})
		out.keys = keys
	var keep = s.get("keep", true)
	out.keep = not (keep is bool) or keep
	return out

static func _kind_of(name: String, spec: Dictionary) -> String:
	for k in offered_keys(spec):
		if k.name == name:
			return k.kind
	return ""

# the rule sent to the host
static func build(state: Dictionary, spec := {}) -> Array:
	var st := clean_state(state, spec)
	var rule: Array = []
	for k in st.keys:
		if not k.on:
			continue
		match _kind_of(k.name, spec):
			"suit": rule.append({"key": "suit", "order": st.suits.duplicate(), "dir": k.dir})
			"rank": rule.append({"key": "rank", "dir": k.dir})
			"color": rule.append({"key": "color", "dir": k.dir})
			"id": rule.append({"key": "id", "dir": k.dir})
			"field": rule.append({"key": "field", "field": k.name, "dir": k.dir})
			"named": rule.append({"key": "named", "name": k.name, "dir": k.dir})
	return rule.slice(0, 4)     # the host takes at most four keys

# the suit list extended with suits seen in the game that are not in it yet (custom decks)
static func with_suits(state: Dictionary, seen: Array, spec := {}) -> Dictionary:
	var st := clean_state(state, spec)
	for v in seen:
		if v is String and v != "" and v.length() <= 24 and not st.suits.has(v) and st.suits.size() < 16:
			st.suits.append(v)
	return st

static func symbol(suit: String, spec := {}) -> String:
	var m = spec.get("symbols")
	if m is Dictionary and m.get(suit) is String:
		return str(m[suit])
	return SYMBOL.get(suit, suit.left(3))

static func label_of(name: String, spec: Dictionary) -> String:
	for k in offered_keys(spec):
		if k.name == name:
			return k.label
	return BUILTIN.get(name, name)

# black and red suits alternate, which makes runs easier to see
static func alternate(state: Dictionary, spec := {}) -> Dictionary:
	var st := clean_state(state, spec)
	var black: Array = []
	var red: Array = []
	for v in st.suits:
		if v == "hearts" or v == "diamonds":
			red.append(v)
		else:
			black.append(v)
	var mixed: Array = []
	for i in maxi(black.size(), red.size()):
		if i < black.size():
			mixed.append(black[i])
		if i < red.size():
			mixed.append(red[i])
	st.suits = mixed
	return st

static func move_suit(state: Dictionary, from: int, to: int, spec := {}) -> Dictionary:
	var st := clean_state(state, spec)
	if from < 0 or from >= st.suits.size():
		return st
	var v = st.suits[from]
	st.suits.remove_at(from)
	st.suits.insert(clampi(to, 0, st.suits.size()), v)
	return st

static func move_key(state: Dictionary, from: int, to: int, spec := {}) -> Dictionary:
	var st := clean_state(state, spec)
	if from < 0 or from >= st.keys.size():
		return st
	var v = st.keys[from]
	st.keys.remove_at(from)
	st.keys.insert(clampi(to, 0, st.keys.size()), v)
	return st

static func _section(mod_id: String) -> String:
	var out := ""
	for ch in mod_id.left(48):
		out += ch if (ch.unicode_at(0) < 128 and (ch.is_valid_identifier() or ch == "-" or ch.is_valid_int())) else "_"
	return "game_" + out

static func load_state(mod_id: String, spec := {}) -> Dictionary:
	var c := ConfigFile.new()
	if c.load(CFG) != OK:
		return default_state(spec)
	return clean_state(JSON.parse_string(str(c.get_value(_section(mod_id), "state", "{}"))), spec)

static func has_saved(mod_id: String) -> bool:
	var c := ConfigFile.new()
	return c.load(CFG) == OK and bool(c.get_value(_section(mod_id), "active", false))

static func save_state(mod_id: String, state: Dictionary, active: bool, spec := {}) -> void:
	var c := ConfigFile.new()
	c.load(CFG)
	c.set_value(_section(mod_id), "state", JSON.stringify(clean_state(state, spec)))
	c.set_value(_section(mod_id), "active", active)
	c.save(CFG)
