extends RefCounted
# Pure functions (no scene tree): pick and merge the layout profile for a screen, and turn it into
# seat frames and per-zone options. Used by table_view.gd and unit-tested in tests/godot/t_layout.gd.
#
# A mod gives { all=, desktop=, mobile=, portrait=, landscape= } (see games/README.md). The effective profile is
#   built-in[class]  <-  mod.all  <-  mod[class]  <-  mod[orientation]
# where class is "desktop" or "mobile" (compact screens) and orientation is "portrait" or "landscape".

const REF_DESKTOP := Vector2(1152, 648)
const REF_PORTRAIT := Vector2(480, 854)
const REF_COMPACT_LANDSCAPE := Vector2(854, 400)

# a screen is "compact" (mobile) when its short side is under 600 px or it is narrower than 720 px
static func classify(vp: Vector2) -> Dictionary:
	var compact: bool = minf(vp.x, vp.y) < 600.0 or vp.x < 720.0
	var portrait: bool = vp.y > vp.x
	return {"cls": "mobile" if compact else "desktop", "orient": "portrait" if portrait else "landscape"}

static func builtin(cls: String) -> Dictionary:
	if cls == "mobile":
		return {
			"seats": {"shape": "row"},
			"opponents": {"style": "bar", "show": ["name", "points", "count"]},
			"scores": "compact",
			"zones": {},
		}
	return {
		"seats": {"shape": "ellipse"},
		"opponents": {"style": "panel", "show": ["name", "points", "count"], "r": 0.78},
		"scores": "full",
		"zones": {},
	}

# deep merge: dictionaries merge key by key, anything else (arrays, numbers, strings) is replaced
static func merge(a: Dictionary, b) -> Dictionary:
	var out := a.duplicate(true)
	if not b is Dictionary:      # the Lua JSON encoder turns an empty table into []
		return out
	for k in b:
		if out.get(k) is Dictionary and b[k] is Dictionary:
			out[k] = merge(out[k], b[k])
		elif b[k] is Dictionary or b[k] is Array:
			out[k] = b[k].duplicate(true)
		else:
			out[k] = b[k]
	return out

static func resolve(mod_layout, vp: Vector2, players := 0) -> Dictionary:
	var c := classify(vp)
	var ml: Dictionary = mod_layout if mod_layout is Dictionary else {}
	var p := builtin(c.cls)
	for key in ["all", "players_%d" % players, c.cls, c.orient]:     # later wins; players_N only exists for the count in play
		p = merge(p, ml.get(key))
	p["class"] = c.cls
	p["orientation"] = c.orient
	return p

# "unit": how much bigger or smaller than the reference screen this screen is
static func unit(profile: Dictionary, vp: Vector2) -> float:
	var ref := REF_DESKTOP
	if profile.get("class") == "mobile":
		ref = REF_PORTRAIT if profile.get("orientation") == "portrait" else REF_COMPACT_LANDSCAPE
	var r = profile.get("ref")
	if r is Dictionary and float(r.get("w", 0)) > 0.0 and float(r.get("h", 0)) > 0.0:
		ref = Vector2(float(r.w), float(r.h))
	return minf(vp.x / ref.x, vp.y / ref.y)

# Where a seat sits. rel = 0 for the local player, then 1..n-1 clockwise (ellipse) or left to right (row).
# Returns {base, rot, axis, latw}: base is where the seat's own zones go (anchor r=1), rot the card
# orientation, axis the direction of "lat" offsets and latw the pixel size of lat=1.
static func seat_frame(profile: Dictionary, rel: int, n: int, vp: Vector2) -> Dictionary:
	var center := vp / 2.0
	var shape := str((profile.get("seats", {}) as Dictionary).get("shape", "ellipse"))
	n = maxi(n, 1)
	if shape == "row" and rel > 0 and n > 1:
		var m := n - 1
		var x := (float(rel - 1) + 0.5) / float(m) * vp.x
		var top := float((profile.get("seats", {}) as Dictionary).get("top", 0.12))
		return {"base": Vector2(x, vp.y * top), "rot": 0.0, "axis": Vector2(1, 0), "latw": vp.x / float(m) * 0.35}
	var a := TAU * float(rel) / float(n)
	if shape == "row":
		a = 0.0
	var axis := Vector2(cos(a), sin(a))
	return {
		"base": center + Vector2(-sin(a) * vp.x * 0.38, cos(a) * vp.y * 0.36),
		"rot": a,
		"axis": axis,
		# a sideways step is 30% of the screen along the seat's own axis: width for top/bottom seats, height for left/right
		"latw": Vector2(axis.x * vp.x * 0.30, axis.y * vp.y * 0.30).length(),
	}

# Position of something at (r, lat) in a seat's frame: r scales the base towards the table centre.
static func seat_point(frame: Dictionary, r: float, lat: float, vp: Vector2) -> Vector2:
	var center := vp / 2.0
	var pt: Vector2 = center + (frame.base - center) * r + frame.axis * lat * float(frame.latw)
	# seats at diagonal angles (3 or 5 players) have a sideways axis that points at a screen edge: keep the point on screen
	return Vector2(clampf(pt.x, vp.x * 0.03, vp.x * 0.97), clampf(pt.y, vp.y * 0.03, vp.y * 0.97))

# Effective options of a zone under a profile. def is the zone op sent by the host.
# Result keys (all optional): anchor, scale, layout, spread, as ("cards"|"count"|"hidden"), rotate
static func zone_opts(profile: Dictionary, def: Dictionary, mine: bool) -> Dictionary:
	var owner := int(def.get("owner", 0))
	var zp = (profile.get("zones", {}) as Dictionary).get(str(def.get("base", def.get("name", ""))))
	var o := {}
	if zp is Dictionary:
		for k in zp:
			if k != "mine" and k != "other":
				o[k] = zp[k]
		var sub = zp.get("mine" if mine else "other")
		if owner > 0 and sub is Dictionary:
			for k in sub:
				o[k] = sub[k]
	# a bar of opponent chips replaces their face-down cards by counts, unless the mod says otherwise
	if not o.has("as") and owner > 0 and not mine \
			and str((profile.get("opponents", {}) as Dictionary).get("style", "")) == "bar" \
			and str(def.get("visible", "all")) != "all":
		o["as"] = "count"
	return o

# Scale for text and touch targets from the logical screen size: 1.0 up to a 600 px short side, growing to 1.6
# on big screens, so text stays readable on a 4K monitor and buttons stay tappable on a phone.
static func ui_scale(vp: Vector2) -> float:
	return clampf(minf(vp.x, vp.y) / 600.0, 1.0, 1.6)

# Where a board image goes on the screen. fit: "contain" (all visible, default), "cover" (fills the screen,
# may crop) or "stretch". Returns the rectangle the image occupies.
static func board_rect(tex: Vector2, vp: Vector2, fit: String) -> Rect2:
	if tex.x <= 0.0 or tex.y <= 0.0:
		return Rect2(Vector2.ZERO, vp)
	if fit == "stretch":
		return Rect2(Vector2.ZERO, vp)
	var k := maxf(vp.x / tex.x, vp.y / tex.y) if fit == "cover" else minf(vp.x / tex.x, vp.y / tex.y)
	var sz := tex * k
	return Rect2((vp - sz) / 2.0, sz)

# a named spot of a board ([x, y] between 0 and 1 of the image) in screen coordinates
static func spot_point(rect: Rect2, xy) -> Vector2:
	if xy is Array and xy.size() == 2:
		return rect.position + Vector2(float(xy[0]) * rect.size.x, float(xy[1]) * rect.size.y)
	return rect.position + rect.size / 2.0
