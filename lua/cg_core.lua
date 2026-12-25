-- cg_core.lua -- card-game engine core. Runs on the HOST only; clients just render ops.
--
-- A game is a finite state machine:  game.states[name] = {
--     label    = "shown in the HUD",
--     enter    = function(g) end,            -- runs when the state is entered
--     exit     = function(g) end,
--     actions  = { name = function(g, p, args) ... end },   -- player input (see below)
--     on_done  = function(g) end,            -- every expected seat has called g:done()
--     timeout  = seconds, on_timeout = function(g, seats) end,
-- }
-- Concurrency: g:expect("all") lets several seats act in any order; g:done(seat) ticks
-- them off and on_done fires when the last one is done. Turn-based play is simply
-- g:expect(seat) and handing the turn on.  g:go(name) switches state (deferred until
-- the current handler returns, so chains like deal -> pass -> play run in one go).
--
-- Action handlers get (g, p, args): p is the acting player; args.card is already
-- resolved to a card object. Return false, "reason" to reject; anything else accepts.
-- Only expected seats may act (unless the action is declared {run=fn, anyone=true}).
-- ALWAYS check ownership yourself: a hostile client can send any card uid.
--
-- The engine talks to Godot through ONE function: cg_rpc(name, json) -> json.

local json = assert(CG_JSON, "load lua/json.lua first")
local unpack = table.unpack or unpack

local cg = { VERSION = 1 }
local Game, Zone, Card = {}, {}, {}
Game.__index, Zone.__index, Card.__index = Game, Zone, Card

local def            -- game definition registered by the mod via cg.game{}
local G              -- running instance
local mod_files = {} -- name -> source (for require)
local logbuf = {}

local function log(...)
	local t = {}
	for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end
	logbuf[#logbuf + 1] = table.concat(t, " ")
end

local function remove(list, item)
	for i = 1, #list do
		if list[i] == item then table.remove(list, i); return true end
	end
	return false
end

local function seat_list(set)
	local r = {}
	for s in pairs(set) do r[#r + 1] = s end
	table.sort(r)
	return r
end

---------------------------------------------------------------------------
-- Cards
---------------------------------------------------------------------------
local RANK_NAMES = { [11] = "jack", [12] = "queen", [13] = "king", [14] = "ace" }

function Card:name()
	if self.set then return self.set .. ":" .. self.id end
	return (RANK_NAMES[self.rank] or tostring(self.rank)) .. "_of_" .. tostring(self.suit)
end
function Card:owner() return self.zone and self.zone.owner or 0 end

cg.deck = {}
-- cg.card_name(card) -> "the 7 of clubs", "the ace of spades" (standard cards; custom cards give their id or "a card")
local RANK_WORDS = { [11] = "jack", [12] = "queen", [13] = "king", [14] = "ace", [1] = "ace" }
function cg.card_name(c)
	if type(c) ~= "table" then return "a card" end
	if c.suit ~= nil and c.rank ~= nil then return ("the %s of %s"):format(RANK_WORDS[c.rank] or tostring(c.rank), tostring(c.suit)) end
	if c.id ~= nil then return tostring(c.id) end
	return "a card"
end

-- cg.deck.standard{ ranks = {2..14}, suits = {...}, copies = 1 } -> list of {suit, rank}
function cg.deck.standard(o)
	o = o or {}
	local ranks = o.ranks
	if not ranks then ranks = {}; for r = 2, 14 do ranks[#ranks + 1] = r end end
	local suits = o.suits or { "clubs", "diamonds", "spades", "hearts" }
	local specs = {}
	for _ = 1, o.copies or 1 do
		for _, s in ipairs(suits) do
			for _, r in ipairs(ranks) do specs[#specs + 1] = { suit = s, rank = r } end
		end
	end
	return specs
end

-- cg.deck.set("innovation", { {id="printing", pub={age=3}}, ... }, {copies=1}) -> specs for g:create
-- A card of a custom set has set/id (what the client draws from an asset pack), `pub` (public data shown with
-- the face, e.g. icons, text) and optional `data` (host-only). `back` picks a card back, see games/README.md.
function cg.deck.set(set, list, o)
	o = o or {}
	local specs = {}
	for _ = 1, o.copies or 1 do
		for _, c in ipairs(list) do
			specs[#specs + 1] = { set = set, id = c.id, pub = c.pub, data = c.data, back = c.back or o.back,
				suit = c.suit, rank = c.rank }
		end
	end
	return specs
end

cg.sort = {}
-- comparator for zone sort=: by suit order then rank
function cg.sort.by_suit_rank(o)
	o = o or {}
	local order = {}
	for i, s in ipairs(o.suits or { "clubs", "diamonds", "spades", "hearts" }) do order[s] = i end
	return function(a, b)
		local sa, sb = order[a.suit] or 99, order[b.suit] or 99
		if sa ~= sb then return sa < sb end
		if o.descending then return a.rank > b.rank end
		return a.rank < b.rank
	end
end

cg.trick = {}
-- cards of `hand` that may be played: must follow lead_suit when possible
function cg.trick.legal(hand, lead_suit)
	local all, follow = {}, {}
	for _, c in ipairs(hand) do
		all[#all + 1] = c
		if lead_suit and c.suit == lead_suit then follow[#follow + 1] = c end
	end
	if #follow > 0 then return follow end
	return all
end
-- plays = { {seat=, card=}, ... } in play order. opts: trump = suit, rank = fn(card) -> number
-- Returns winning seat, winning card.
function cg.trick.winner(plays, opts)
	opts = opts or {}
	local lead = plays[1].card.suit
	local rv = opts.rank or function(c) return c.rank end
	local function strength(c)
		if opts.trump and c.suit == opts.trump then return 1000 + rv(c) end
		if c.suit == lead then return rv(c) end
		return -math.huge
	end
	local best = plays[1]
	for i = 2, #plays do
		if strength(plays[i].card) > strength(best.card) then best = plays[i] end
	end
	return best.seat, best.card
end

---------------------------------------------------------------------------
-- Zones
---------------------------------------------------------------------------
function Zone:count() return #self.cards end
function Zone:top() return self.cards[#self.cards] end
function Zone:at(i) return self.cards[i] end
function Zone:list() local r = {}; for i, c in ipairs(self.cards) do r[i] = c end; return r end
function Zone:find(fn) for _, c in ipairs(self.cards) do if fn(c) then return c end end end

-- g:zone("hand", { per_seat = true, layout = "fan", visible = "owner", ... })
--   layout:  "stack" | "fan" | "row" | "around" (cards placed towards the seat that played them)
--   visible: "all" | "owner" | "none" | "top" | function(card, seat) -> bool
--   click / drop: action name sent when the local player clicks a card / drops one on the zone
--   back:    card back for face-down cards here ("set:key" of an asset pack; a card's own `back` wins)
--   interact: who may pick cards up here: "owner" (default) | "all" | "none"
--   anchor:  global zones: "center"|"left"|"right"|"top"|"bottom"|{x=,y=} (fractions of the screen)
--            per-seat zones: "hand" (default) | "inner" | "side" | {r=, lat=}
--   scale:   card scale at the reference screen size (multiplied by the screen unit);  label: text for the HUD
--   (how zones and opponents are drawn on desktop / mobile: see game.layout, g:set_layout)
-- Screen layout (pure data, evaluated on each client): game.layout = { all=, desktop=, mobile=,
-- portrait=, landscape= }, each profile { seats=, zones=, opponents=, scores=, ref= }. See games/README.md.
local LAYOUT_KEYS = { all = true, desktop = true, mobile = true, portrait = true, landscape = true,
	seats = true, zones = true, opponents = true, scores = true, ref = true, board = true }
local function clean_layout(v, depth, path)
	local t = type(v)
	if t == "string" or t == "boolean" then return v end
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return nil end
		return v
	end
	if t ~= "table" or depth > 7 then return nil end
	local out = {}
	for k, x in pairs(v) do
		if type(k) == "number" or type(k) == "string" then
			local c = clean_layout(x, depth + 1, path .. "." .. tostring(k))
			if c ~= nil then out[k] = c end
		end
	end
	return out
end

function Game:set_layout(l)
	if type(l) ~= "table" then error("g:set_layout needs a table", 2) end
	-- a flat table (seats=/zones=/... at the top level) applies to every screen
	if l.seats or l.zones or l.opponents or l.scores or l.ref or l.board then l = { all = l } end
	for k in pairs(l) do
		if not LAYOUT_KEYS[k] and not tostring(k):match("^players_%d+$") then log("layout: unknown profile '" .. tostring(k) .. "' ignored") end
	end
	self.layout = clean_layout(l, 0, "layout")
	self:_emit({ op = "layout", profiles = self.layout })
end

function Game:zone(name, o)
	o = o or {}
	if o.per_seat then
		for s = 1, self.n do self:_mkzone(name .. ":" .. s, name, s, o) end
	else
		self:_mkzone(name, name, 0, o)
	end
end

function Game:_mkzone(full, base, owner, o)
	local z = setmetatable({
		name = full, base = base, owner = owner, cards = {}, game = self,
		visible = o.visible or "all", layout = o.layout or "stack", sort = o.sort,
		playable = o.playable,
	}, Zone)
	self.zones[full] = z
	self.zone_order[#self.zone_order + 1] = z
	self:_emit(self:_zone_op(z, o))
	return z
end

function Game:_zone_op(z, o)
	o = o or z.opts
	z.opts = o
	if o.arrange ~= nil and z.arrange == nil then z.arrange = cg.clean_arrange(o.arrange) end
	return { op = "zone", name = z.name, base = z.base, owner = z.owner, layout = z.layout,
		anchor = o.anchor, scale = o.scale, click = o.click, drop = o.drop, back = o.back,
		interact = o.interact or "owner", label = o.label or z.base, reorder = o.reorder ~= false,
		arrange = z.arrange and z.arrange.pub or nil,
		visible = type(z.visible) == "string" and z.visible or "custom" }
end

function Game:_zone(z)
	if type(z) == "string" then
		local r = self.zones[z]
		if not r then error("unknown zone '" .. z .. "'", 3) end
		return r
	end
	return z
end

-- g:z("hand", 2) -> zone "hand:2";  g:z("trick") -> global zone
function Game:z(base, seat)
	if type(seat) == "table" then seat = seat.seat end
	local name = seat and (base .. ":" .. seat) or base
	local z = self.zones[name]
	if not z then error("unknown zone '" .. name .. "'", 2) end
	return z
end

---------------------------------------------------------------------------
-- Visibility / ops
---------------------------------------------------------------------------
function Game:_emit(op)
	for s = 1, self.n do local o = self.out[s]; o[#o + 1] = op end
end
function Game:_emit_to(seat, op)
	local o = self.out[seat]
	if o then o[#o + 1] = op end
end

function Game:_can_see(card, seat)
	if card.shown[seat] then return true end
	local z, v = card.zone, card.zone.visible
	if v == "all" then return true
	elseif v == "owner" then return z.owner == seat
	elseif v == "none" then return false
	elseif v == "top" then return z.cards[#z.cards] == card
	elseif type(v) == "function" then return v(card, seat, self) and true or false
	end
	return false
end

-- what a client may learn about a card it can see: the face. `back` is public by definition.
local function put_ident(op, c)
	if c.set then op.set = c.set; op.id = c.id; op.pub = c.pub end
	if c.suit ~= nil then op.suit = c.suit end
	if c.rank ~= nil then op.rank = c.rank end
	return op
end

function Game:_emit_move(card, idx)
	for s = 1, self.n do
		local vis = self:_can_see(card, s)
		card.known[s] = vis
		local z = card.zone
		-- somebody else's hand: where in the hand the card sits is private (it follows that player's own order)
		local private = z.visible == "owner" and z.owner ~= 0 and z.owner ~= s
		local op = { op = "move", uid = card.uid, to = z.name, index = (not private) and idx or nil, by = card.slot, back = card.back }
		if vis then put_ident(op, card) end
		self:_emit_to(s, op)
	end
end

-- tell each seat about visibility changes of cards in `z` (e.g. "top" zones)
function Game:_refresh_zone(z)
	for _, c in ipairs(z.cards) do self:_refresh_card(c) end
end
function Game:_refresh_card(c)
	for s = 1, self.n do
		local v = self:_can_see(c, s)
		if v ~= (c.known[s] or false) then
			c.known[s] = v
			self:_emit_to(s, v and put_ident({ op = "reveal", uid = c.uid }, c)
				or { op = "conceal", uid = c.uid })
		end
	end
end

local function seats_set(g, seats)
	local set = {}
	if seats == "all" then for s = 1, g.n do set[s] = true end
	elseif type(seats) == "number" then set[seats] = true
	elseif type(seats) == "table" then for _, s in ipairs(seats) do set[s] = true end end
	return set
end

-- g:reveal(card, "all" | seat | {seats}): show a card to extra seats until it moves
function Game:reveal(card, seats)
	for s in pairs(seats_set(self, seats)) do card.shown[s] = true end
	self:_refresh_card(card)
end
function Game:conceal(card)
	card.shown = {}
	self:_refresh_card(card)
end

---------------------------------------------------------------------------
-- Card movement
---------------------------------------------------------------------------
-- g:create(zone, specs): make new cards (uid order is decoupled from identity so clients
-- can't infer anything from uids).
function Game:create(zone, specs, o)
	zone = self:_zone(zone)
	local order = {}
	for i, sp in ipairs(specs) do order[i] = sp end
	for i = #order, 2, -1 do local j = self:rand(i); order[i], order[j] = order[j], order[i] end
	local made = {}
	for _, sp in ipairs(order) do
		if type(sp) ~= "table" then error("g:create: every card spec must be a table", 2) end
		if sp.set ~= nil then
			if type(sp.set) ~= "string" or type(sp.id) ~= "string" or sp.set == "" or sp.id == "" or #sp.set > 48 or #sp.id > 96 then
				error("g:create: a custom card needs string set and id (set up to 48, id up to 96 characters)", 2)
			end
		elseif sp.suit == nil or sp.rank == nil then
			error("g:create: a card needs suit and rank, or set and id", 2)
		end
		if sp.back ~= nil and (type(sp.back) ~= "string" or #sp.back > 96) then error("g:create: back must be a short string", 2) end
		local c = setmetatable({ uid = self.next_uid, suit = sp.suit, rank = sp.rank, set = sp.set, id = sp.id,
			pub = sp.pub ~= nil and clean_layout(sp.pub, 0, "pub") or nil, back = sp.back,
			known = {}, shown = {}, data = sp.data }, Card)
		self.next_uid = self.next_uid + 1
		self.cards[c.uid] = c
		self:move(c, zone, o)
		made[#made + 1] = c
	end
	return made
end

-- g:move(card, zone, { by = seat, index = n, delay = seconds, keep_shown = bool })
function Game:move(card, zone, o)
	o = o or {}
	zone = self:_zone(zone)
	local old = card.zone
	if old then remove(old.cards, card) end
	if not o.keep_shown then card.shown = {} end
	card.zone = zone
	local cs, idx = zone.cards, nil
	local rule_cmp = self:_rule_cmp(zone)
	if o.index then
		idx = math.max(1, math.min(o.index, #cs + 1))
	elseif rule_cmp then          -- the owner's own sort rule beats the game's sort for their hand
		idx = #cs + 1
		for i = 1, #cs do if rule_cmp(card, cs[i]) then idx = i; break end end
	elseif zone.sort then
		idx = #cs + 1
		for i = 1, #cs do if zone.sort(card, cs[i]) then idx = i; break end end
	else
		idx = #cs + 1
	end
	table.insert(cs, idx, card)
	if o.by then card.slot = o.by end
	self:_emit_move(card, idx)
	if old and old ~= zone then self:_refresh_zone(old) end
	self:_refresh_zone(zone)
	if o.delay then self:pause(o.delay) end
end

---------------------------------------------------------------------------
-- Hand order. A player may rearrange the cards of a hand they own (a per-seat zone whose cards only the owner sees);
-- the host keeps that order in zone.cards, so scripts see it (zone:at(i), zone:list()), it survives a reconnect,
-- and only the owner is ever told about it. A game can forbid it per zone with reorder = false.
---------------------------------------------------------------------------
local function hand_like(z) return z.owner ~= 0 and z.visible == "owner" end

local MAX_RULE_KEYS, MAX_SUITS = 4, 16
local RULE_KEYS = { suit = true, rank = true, color = true, id = true, field = true, named = true }
local RED = { hearts = true, diamonds = true, h = true, d = true }

-- rule = { {key="suit", order={"clubs","hearts",...}, dir="asc"|"desc"}, {key="rank", dir="desc"}, ... }
-- Returns a cleaned copy, or nil and a reason. Only plain data is accepted.
function cg.clean_sort_rule(rule)
	if type(rule) ~= "table" then return nil, "a sort rule is a list" end
	local out = {}
	for i, k in ipairs(rule) do
		if i > MAX_RULE_KEYS then return nil, "too many sort keys" end
		if type(k) ~= "table" or not RULE_KEYS[k.key] then return nil, "unknown sort key" end
		local e = { key = k.key, dir = (k.dir == "desc") and "desc" or "asc" }
		if k.key == "field" or k.key == "named" then
			local nm = k.key == "field" and k.field or k.name
			if type(nm) ~= "string" or nm == "" or #nm > 24 then return nil, "bad sort key name" end
			e[k.key == "field" and "field" or "name"] = nm
		end
		if (k.key == "suit" or k.key == "color") and k.order ~= nil then
			if type(k.order) ~= "table" or #k.order > MAX_SUITS then return nil, "bad order list" end
			e.order = {}
			for j, v in ipairs(k.order) do
				if type(v) ~= "string" or #v > 24 then return nil, "bad order list" end
				e.order[j] = v
			end
		end
		out[#out + 1] = e
	end
	return out
end

local function key_value(card, k)
	if k.key == "field" then
		local v = type(card.data) == "table" and card.data[k.field]
		if type(v) == "number" or type(v) == "string" then return v end
		return 0
	end
	if k.key == "rank" then return type(card.rank) == "number" and card.rank or 0 end
	if k.key == "id" then return tostring(card.id or "") end
	local name = tostring(card.suit or "")
	if k.key == "color" then name = RED[name] and "red" or "black" end
	if k.order then
		for i, v in ipairs(k.order) do if v == name then return i end end
		return #k.order + 1
	end
	return name
end

-- comparator for a rule (strict "a goes before b"). arrange = the zone's cleaned arrange spec, for named sorts
function cg.sort_rule_cmp(rule, arrange)
	if not rule or #rule == 0 then return nil end
	return function(a, b)
		for _, k in ipairs(rule) do
			if k.key == "named" then
				local f = arrange and arrange.fns[k.name]
				if f then
					local ok1, ab = pcall(f, a, b)
					local ok2, ba = pcall(f, b, a)
					ab, ba = ok1 and ab, ok2 and ba
					if ab and not ba then return k.dir ~= "desc" end
					if ba and not ab then return k.dir == "desc" end
				end
			else
				local va, vb = key_value(a, k), key_value(b, k)
				if type(va) ~= type(vb) then va, vb = tostring(va), tostring(vb) end
				if va ~= vb then
					if k.dir == "desc" then return va > vb end
					return va < vb
				end
			end
		end
		return false
	end
end

-- zone option arrange = { suits=, symbols=, keys=, fields=, sorts=, labels=, presets= } : what the player's "arrange my hand"
-- panel offers for this zone. Only plain data goes to clients; named sort functions stay on the host.
local ARRANGE_BUILTIN = { suit = "Suit", rank = "Rank", color = "Colour", id = "Card" }
local function short(v, n) return type(v) == "string" and #v <= n and v or nil end
function cg.clean_arrange(a)
	if type(a) ~= "table" then return nil end
	local pub, fns = {}, {}
	pub.suits = {}
	for i, v in ipairs(type(a.suits) == "table" and a.suits or {}) do
		if i > MAX_SUITS then break end
		pub.suits[#pub.suits + 1] = short(v, 24)
	end
	pub.symbols = {}
	for k, v in pairs(type(a.symbols) == "table" and a.symbols or {}) do
		if short(k, 24) and short(v, 8) then pub.symbols[k] = v end
	end
	local labels = {}
	for k, v in pairs(type(a.labels) == "table" and a.labels or {}) do
		if short(k, 24) and short(v, 40) then labels[k] = v end
	end
	local fields, sorts = {}, {}
	for _, f in ipairs(type(a.fields) == "table" and a.fields or {}) do if short(f, 24) and #fields < 8 then fields[f] = true end end
	local names = {}
	for name, f in pairs(type(a.sorts) == "table" and a.sorts or {}) do
		if short(name, 24) and type(f) == "function" and #names < 8 then fns[name] = f; names[#names + 1] = name end
	end
	table.sort(names)
	-- the keys the panel offers, in its default priority: given by keys = {...}, else suit, rank, then every field and sort
	local want = {}
	if type(a.keys) == "table" then
		for _, k in ipairs(a.keys) do want[#want + 1] = k end
	else
		want = { "suit", "rank" }
		for _, f in ipairs(type(a.fields) == "table" and a.fields or {}) do want[#want + 1] = f end
		for _, n in ipairs(names) do want[#want + 1] = n end
	end
	pub.keys = {}
	for _, k in ipairs(want) do
		if short(k, 24) and #pub.keys < 10 then
			local kind = ARRANGE_BUILTIN[k] and k or (fields[k] and "field") or (fns[k] and "named") or nil
			if kind then
				pub.keys[#pub.keys + 1] = { name = k, kind = kind, label = labels[k] or ARRANGE_BUILTIN[k] or k }
			end
		end
	end
	pub.presets = {}
	for _, p in ipairs(type(a.presets) == "table" and a.presets or {}) do
		if #pub.presets < 8 and type(p) == "table" and short(p.label, 40) then
			local rule = cg.clean_sort_rule(p.rule)
			if rule then pub.presets[#pub.presets + 1] = { label = p.label, rule = rule } end
		end
	end
	return { pub = pub, fns = fns, fields = fields }
end

-- a rule may only use what the zone offers: field keys need the field listed, named keys need that sort
function cg.rule_allowed(rule, arrange)
	for _, k in ipairs(rule) do
		if k.key == "field" and not (arrange and arrange.fields[k.field]) then return false, "that sort is not offered here" end
		if k.key == "named" and not (arrange and arrange.fns[k.name]) then return false, "that sort is not offered here" end
	end
	return true
end

function Game:_rule_cmp(zone)
	local r = self.hand_rules and zone.owner ~= 0 and self.hand_rules[zone.owner]
	if r and hand_like(zone) and zone.opts.reorder ~= false then return cg.sort_rule_cmp(r, zone.arrange) end
end

-- the seat's sort rule (a copy), for scripts: g:hand_rule(seat); nil when they have none
function Game:hand_rule(seat)
	local r = self.hand_rules and self.hand_rules[seat]
	return r and cg.clean_sort_rule(r) or nil
end

local function stable_sort(list, cmp)      -- table.sort is not stable
	local idx = {}
	for i, c in ipairs(list) do idx[c] = i end
	table.sort(list, function(a, b)
		if cmp(a, b) then return true end
		if cmp(b, a) then return false end
		return idx[a] < idx[b]
	end)
end

function Game:_set_hand_rule(seat, rule)
	local clean, why = cg.clean_sort_rule(rule)
	if not clean then return false, why end
	for _, z in ipairs(self.zone_order) do      -- every hand of the seat must offer what the rule uses
		if z.owner == seat and hand_like(z) and z.opts.reorder ~= false then
			local ok, w = cg.rule_allowed(clean, z.arrange)
			if not ok then return false, w end
		end
	end
	self.hand_rules = self.hand_rules or {}
	self.hand_rules[seat] = #clean > 0 and clean or nil
	self:_emit_to(seat, { op = "handrule", rule = self:hand_rule(seat) or {} })
	for _, z in ipairs(self.zone_order) do
		if z.owner == seat and hand_like(z) and z.opts.reorder ~= false then
			local cmp = cg.sort_rule_cmp(clean, z.arrange)
			if cmp then stable_sort(z.cards, cmp) end
			self:_emit_order(z)
		end
	end
	return true
end

-- the owner dragged the cards of one hand into a new order: args = { zone = "hand:2", uids = {..} }
function Game:_reorder(seat, args)
	local z = type(args) == "table" and type(args.zone) == "string" and self.zones[args.zone]
	if not z or z.owner ~= seat or not hand_like(z) or z.opts.reorder == false then return false, "you cannot rearrange that" end
	local uids = args.uids
	if type(uids) ~= "table" or #uids ~= #z.cards or #uids > 400 then return false, "that order does not match the hand" end
	local seen, new = {}, {}
	for i, u in ipairs(uids) do
		local c = type(u) == "number" and self.cards[math.floor(u)]
		if not c or c.zone ~= z or seen[c] then return false, "that order does not match the hand" end
		seen[c] = true
		new[i] = c
	end
	z.cards = new
	self:_emit_order(z)
	return true
end


-- g:deal(from, "hand", n, { start = seat, delay = 0.05 }): n cards to every seat's zone
function Game:deal(from, to, n, o)
	o = o or {}
	from = self:_zone(from)
	local seat = o.start or 1
	for _ = 1, n do
		for _ = 1, self.n do
			local c = from:top()
			if not c then return end
			self:move(c, self:z(to, seat), { delay = o.delay })
			seat = self:next_seat(seat)
		end
	end
end

function Game:shuffle(zone)
	zone = self:_zone(zone)
	local c = zone.cards
	for i = #c, 2, -1 do local j = self:rand(i); c[i], c[j] = c[j], c[i] end
	self:_emit_order(zone)
end

-- re-sort a zone with its sort comparator
function Game:sort(zone)
	zone = self:_zone(zone)
	if zone.sort then table.sort(zone.cards, zone.sort) end
	self:_emit_order(zone)
end

function Game:_emit_order(zone)
	local uids = {}
	for i, c in ipairs(zone.cards) do uids[i] = c.uid end
	for s = 1, self.n do
		if self:_zone_ordered_for(zone, s) then self:_emit_to(s, { op = "order", zone = zone.name, uids = uids }) end
	end
end

-- g:destroy(card | {cards} | zone): remove cards from the game
function Game:destroy(x)
	local list
	if getmetatable(x) == Zone then list = x:list()
	elseif getmetatable(x) == Card then list = { x }
	else list = x end
	local uids, zs = {}, {}
	for _, c in ipairs(list) do
		if c.zone then remove(c.zone.cards, c); zs[c.zone] = true end
		self.cards[c.uid] = nil
		uids[#uids + 1] = c.uid
	end
	if #uids == 0 then return end
	self:_emit({ op = "destroy", uids = uids })
	for z in pairs(zs) do self:_refresh_zone(z) end
end
function Game:destroy_all()
	local list = {}
	for _, c in pairs(self.cards) do list[#list + 1] = c end
	self:destroy(list)
end

function Game:owns(seat, card) return card.zone ~= nil and card.zone.owner == seat end

---------------------------------------------------------------------------
-- Players, points, variables, helpers
---------------------------------------------------------------------------
function Game:seats() local r = {}; for s = 1, self.n do r[s] = s end; return r end
function Game:next_seat(seat, step) return ((seat - 1 + (step or 1)) % self.n) + 1 end
function Game:rand(n) if n then return math.random(n) end return math.random() end

function Game:add_points(seat, d)
	local p = self.players[seat]
	p.points = p.points + d
	self:_emit({ op = "points", seat = seat, points = p.points })
end
function Game:set_points(seat, v) self:add_points(seat, v - self.players[seat].points) end

-- shared, synced variables shown to everyone (scratch/private data lives in g.s)
function Game:set(key, value) self.vars[key] = value; self:_emit({ op = "var", key = key, value = value }) end
function Game:get(key) return self.vars[key] end
function Game:pset(seat, key, value)
	self.players[seat].vars[key] = value
	self:_emit({ op = "pvar", seat = seat, key = key, value = value })
end

-- ---- game log (optional): cg.game{ log = true } or log = { keep = 300, announce = false }
-- Players can open it from the game menu / Log button and read what happened. Entries are kept on the host (the last `keep`,
-- default 400) and sent as they happen; a reconnecting player gets the ones they were allowed to see.
--   g:log("Ann played the 7 of clubs")                       everybody
--   g:log("You passed 3 cards", { seats = 2 })               only seat 2 (a number or a list of seats)
--   g:log(text, { kind = "play", by = 3 })                   kind: a short label shown as a tag ("play", "score", "info"); by: the acting seat
-- g:announce() is logged too (unless log.announce == false). Without `log` in cg.game these calls do nothing.
local function log_cfg()
	local c = def and def.log
	if not c then return nil end
	if c == true then return { keep = 400, announce = true } end
	if type(c) ~= "table" then return nil end
	local keep = tonumber(c.keep) or 400
	return { keep = math.max(20, math.min(2000, math.floor(keep))), announce = c.announce ~= false }
end

local function clean_text(t, n)
	t = tostring(t):gsub("[%c]", " ")
	if #t > n then t = t:sub(1, n) end
	return t
end

local function seat_set(self, v)
	if v == nil then return nil end
	local set, any = {}, false
	if type(v) == "number" then v = { v } end
	if type(v) ~= "table" then return nil end
	for _, s in ipairs(v) do
		if type(s) == "number" and self.players[s] then set[s] = true; any = true end
	end
	return any and set or false      -- false: addressed to nobody that exists
end

function Game:log(text, o)
	local cfg = log_cfg()
	if not cfg then return end
	o = type(o) == "table" and o or {}
	local to = seat_set(self, o.seats)
	if to == false then return end
	self.log_n = (self.log_n or 0) + 1
	local e = { id = self.log_n, text = clean_text(text, 200), kind = clean_text(o.kind or "info", 16),
		by = (type(o.by) == "number" and self.players[o.by]) and o.by or 0, stage = self.state or "", to = to }
	self.log_list = self.log_list or {}
	self.log_list[#self.log_list + 1] = e
	if #self.log_list > cfg.keep then table.remove(self.log_list, 1) end
	local op = { op = "log", id = e.id, text = e.text, kind = e.kind, by = e.by, stage = e.stage }
	for s = 1, self.n do
		if not to or to[s] then self:_emit_to(s, op) end
	end
end

function Game:_log_for(seat)
	local r = {}
	for _, e in ipairs(self.log_list or {}) do
		if not e.to or e.to[seat] then r[#r + 1] = { id = e.id, text = e.text, kind = e.kind, by = e.by, stage = e.stage } end
	end
	return r
end

function Game:announce(text)
	self:_emit({ op = "msg", text = tostring(text) })
	local cfg = log_cfg()
	if cfg and cfg.announce then self:log(text, { kind = "msg" }) end
end
-- g:sound("name" [, { seat = 2 | seats = {1,3}, volume = 0..1 }])
-- A short notification sound from the game's asset packs (see packs/README.md). Fire and forget: it is not part of
-- the game state, is not replayed on reconnect, and clients may mute it. Unknown names are silently ignored by clients.
function Game:sound(name, o)
	o = o or {}
	if type(name) ~= "string" or #name == 0 or #name > 64 or not name:match("^[%w_%-/%.]+$") then
		error("g:sound: the name must be a short string of letters, digits, _ - / .", 2)
	end
	local vol = o.volume
	if vol ~= nil then
		if type(vol) ~= "number" then error("g:sound: volume must be a number", 2) end
		vol = math.max(0, math.min(1, vol))
	end
	local op = { op = "sound", name = name, volume = vol }
	local targets = o.seats or (o.seat and { o.seat })
	if not targets then self:_emit(op); return end
	for _, s in ipairs(targets) do
		if type(s) == "table" then s = s.seat end
		if self.out[s] then self:_emit_to(s, op) end
	end
end
function Game:pause(t) self:_emit({ op = "pause", t = t }) end

function Game:winners(lowest)
	local best, res = nil, {}
	for s = 1, self.n do
		local pts = self.players[s].points
		if best == nil or (lowest and pts < best) or (not lowest and pts > best) then best = pts; res = { s }
		elseif pts == best then res[#res + 1] = s end
	end
	return res
end

function Game:end_game(o)
	o = o or {}
	self.finished, self.waiting, self._next = true, {}, nil
	self.result = { winners = o.winners or self:winners(o.lowest), text = o.text }
	self:_emit_prompt()
	self:_emit({ op = "end", winners = self.result.winners, text = o.text })
end

function Game:_emit_pinfo(p)
	self:_emit({ op = "pinfo", seat = p.seat, bot = p.bot, away = p.away or false })
end

function Game:_players_info()
	local r = {}
	for s = 1, self.n do
		local p = self.players[s]
		r[s] = { seat = s, name = p.name, points = p.points, bot = p.bot, away = p.away or false, vars = p.vars }
	end
	return r
end

---------------------------------------------------------------------------
-- State machine
---------------------------------------------------------------------------
function Game:go(name)
	if not def.states[name] then error("go: unknown state '" .. tostring(name) .. "'", 2) end
	self._next = name
end

-- g:expect(seat | {seats} | "all", { label=, labels={[seat]="..."}, wait_label=, buttons={"name",...}, timeout=seconds })
-- Parallel phase: every listed seat may act at once, in any order; g:done(seat) ticks a seat off and on_done fires
-- when the last one is done. Seats that are not listed wait. `labels` gives individual seats their own instruction
-- (a seat without one gets `label`), `wait_label` is what the others see. See g:reopen for "change my mind".
function Game:expect(seats, o)
	self.waiting = seats_set(self, seats)
	self.done_seats = {}
	self.prompt_opts = o or {}
	self._done_fire = false
	if o and o.timeout then self.timer = { left = o.timeout } end
	self:_emit_prompt()
end

function Game:done(seat)
	if type(seat) == "table" then seat = seat.seat end
	if not self.waiting[seat] then return end
	self.waiting[seat] = nil
	self.done_seats = self.done_seats or {}
	self.done_seats[seat] = true
	self:_emit_prompt()
	if next(self.waiting) == nil then self._done_fire = true end
end

-- g:reopen(seat): a seat that already called g:done() takes it back and is expected again (e.g. "I picked my 3
-- cards but want to swap one"). Only possible while somebody else is still pending: once the last seat is done the
-- phase is over. An action must be declared { run = fn, after_done = true } to be callable by a finished seat.
function Game:reopen(seat)
	if type(seat) == "table" then seat = seat.seat end
	if self.finished or self._done_fire or self._next or not (self.done_seats and self.done_seats[seat]) then return false end
	self.done_seats[seat] = nil
	self.waiting[seat] = true
	self:_emit_prompt()
	return true
end
function Game:is_done(seat) return (self.done_seats and self.done_seats[seat]) == true end

-- g:expect_more(seat | {seats} | "all"): bring further seats into the running parallel phase (not those already done)
function Game:expect_more(seats, label)
	for s in pairs(seats_set(self, seats)) do
		if not (self.done_seats and self.done_seats[s]) then self.waiting[s] = true end
	end
	if label then
		self.prompt_opts = self.prompt_opts or {}
		self.prompt_opts.labels = self.prompt_opts.labels or {}
		for s in pairs(seats_set(self, seats)) do self.prompt_opts.labels[s] = label end
	end
	self._done_fire = false
	self:_emit_prompt()
end

function Game:is_expected(seat) return self.waiting[seat] == true end
function Game:waiting_list() return seat_list(self.waiting) end

-- Playable-card hints. Private to each seat, never part of the digest.
--   zone option  playable = function(g, card, seat) -> bool   evaluated automatically for every seat that
--                is currently expected to act; true cards glow, the other cards of that zone are dimmed
--   g:mark(seat, cards|zone [, more])  manual override for a seat (until g:unmark(seat))
--   g:unmark(seat)                     back to the automatic hints
function Game:mark(seat, ...)
	local uids, zones, seen = {}, {}, {}
	local function add(c)
		if getmetatable(c) == Card then
			uids[#uids + 1] = c.uid
			if c.zone and not seen[c.zone.name] then seen[c.zone.name] = true; zones[#zones + 1] = c.zone.name end
		end
	end
	for _, a in ipairs({ ... }) do
		if getmetatable(a) == Zone then
			if not seen[a.name] then seen[a.name] = true; zones[#zones + 1] = a.name end
		elseif type(a) == "table" and getmetatable(a) ~= Card then
			for _, c in ipairs(a) do add(c) end
		else
			add(a)
		end
	end
	self.manual_marks = self.manual_marks or {}
	table.sort(uids); table.sort(zones)
	self.manual_marks[seat] = { zones = zones, uids = uids }
end

function Game:unmark(seat)
	if self.manual_marks then self.manual_marks[seat] = nil end
end

function Game:_marks_for(seat)
	local m = self.manual_marks and self.manual_marks[seat]
	if m then return m end
	if self.finished or not self.waiting[seat] then return { zones = {}, uids = {} } end
	local zones, uids = {}, {}
	for _, z in ipairs(self.zone_order) do
		if z.playable and (z.owner == 0 or z.owner == seat) then
			zones[#zones + 1] = z.name
			for _, c in ipairs(z.cards) do
				local ok, res = pcall(z.playable, self, c, seat)
				if not ok then log("playable() error: " .. tostring(res)); res = false end
				if res then uids[#uids + 1] = c.uid end
			end
		end
	end
	table.sort(uids)
	return { zones = zones, uids = uids }
end

local function marks_key(m) return table.concat(m.zones, ",") .. "|" .. table.concat(m.uids, ",") end

function Game:_refresh_marks()
	self.sent_marks = self.sent_marks or {}
	for seat = 1, self.n do
		local p = self.players[seat]
		if p and not p.bot then
			local m = self:_marks_for(seat)
			local k = marks_key(m)
			if self.sent_marks[seat] ~= k and not (self.sent_marks[seat] == nil and #m.zones == 0) then
				self.sent_marks[seat] = k
				self:_emit_to(seat, { op = "playable", zones = m.zones, uids = m.uids })
			end
		end
	end
end

local function tb(m)
	if debug and debug.traceback then return debug.traceback(tostring(m), 2) end
	return tostring(m)
end

---------------------------------------------------------------------------
-- Buttons defined by the script (private to each seat, drawn by the client next to the status line)
---------------------------------------------------------------------------
-- g:button(seats, id, { label=, action=, args=, enabled=, when=, style=, confirm= })
--   seats    "all" | seat | {seats}
--   id       short name, unique per game state (registering the same id again replaces the button)
--   label    text, or function(g, seat) -> text (re-evaluated whenever the game moves on, e.g. "Pass (2/3)")
--   action   the state action it triggers (default: the id); args: flat table of strings/numbers/booleans passed to it
--   enabled  bool or function(g, seat) -> bool; a disabled button is greyed out and the host refuses its press
--   when     "expected" (default: only while the seat is expected to act) | "done" | "always" | function(g, seat) -> bool
--   style    "primary" | "danger" | nil;  confirm = "Are you sure?" asks first.
-- Buttons vanish when the game state changes. The press goes through the normal action rules (a hostile client can
-- send any id: the host looks the button up for that seat and ignores anything that is not shown and enabled).
local BTN_WHEN = { expected = true, done = true, always = true }
function Game:button(seats, id, o)
	o = o or {}
	if type(id) ~= "string" or not id:match("^[%w_%-]+$") or #id > 32 then error("g:button: id must be a short name (letters, digits, _ -)", 2) end
	if type(o.label) ~= "string" and type(o.label) ~= "function" then error("g:button '" .. id .. "': label must be text or a function", 2) end
	local act = o.action or id
	if type(act) ~= "string" then error("g:button '" .. id .. "': action must be a name", 2) end
	local when = o.when or "expected"
	if not (BTN_WHEN[when] or type(when) == "function") then error("g:button '" .. id .. "': when must be expected, done, always or a function", 2) end
	local args = {}
	if o.args ~= nil then
		if type(o.args) ~= "table" then error("g:button '" .. id .. "': args must be a table", 2) end
		for k, v in pairs(o.args) do
			local tv = type(v)
			if type(k) ~= "string" or not (tv == "string" or tv == "number" or tv == "boolean") then
				error("g:button '" .. id .. "': args holds flat string keys with string/number/boolean values", 2)
			end
			args[k] = v
		end
	end
	local d = { id = id, seats = seats_set(self, seats), label = o.label, action = act, args = args, enabled = o.enabled,
		when = when, style = (o.style == "primary" or o.style == "danger") and o.style or nil,
		confirm = type(o.confirm) == "string" and o.confirm:sub(1, 120) or nil }
	for i, b in ipairs(self.btn_list) do if b.id == id then self.btn_list[i] = d; return end end
	if #self.btn_list >= 12 then error("g:button: at most 12 buttons per state", 2) end
	self.btn_list[#self.btn_list + 1] = d
end
function Game:remove_button(id)
	for i, b in ipairs(self.btn_list) do if b.id == id then table.remove(self.btn_list, i); return end end
end
function Game:clear_buttons() self.btn_list = {} end

local function eval(g, v, seat, default)
	if type(v) ~= "function" then if v == nil then return default end return v end
	local ok, r = xpcall(function() return v(g, seat) end, tb)
	if not ok then g:_fatal(r); return default end
	return r
end

-- the buttons one seat currently sees: { {id,label,enabled,style,confirm,action,args}, ... }
function Game:_buttons_for(seat)
	local out = {}
	if self.finished or self.crashed then return out end
	local waiting, done = self.waiting[seat], self.done_seats and self.done_seats[seat]
	for _, o in ipairs(self.prompt_opts and self.prompt_opts.buttons or {}) do      -- the plain list form of g:expect
		if waiting and type(o) == "string" then out[#out + 1] = { id = o, label = o:sub(1, 1):upper() .. o:sub(2), enabled = true, action = o, args = {} } end
	end
	for _, d in ipairs(self.btn_list) do
		if d.seats[seat] then
			local show
			if d.when == "expected" then show = waiting
			elseif d.when == "done" then show = done
			elseif d.when == "always" then show = true
			else show = eval(self, d.when, seat, false) end
			if show then
				local label = eval(self, d.label, seat, d.id)
				out[#out + 1] = { id = d.id, label = tostring(label):sub(1, 60), enabled = eval(self, d.enabled, seat, true) and true or false,
					style = d.style, confirm = d.confirm, action = d.action, args = d.args }
			end
		end
	end
	return out
end

local function buttons_key(list)
	local t = {}
	for i, b in ipairs(list) do t[i] = table.concat({ b.id, b.label, tostring(b.enabled), b.style or "", b.confirm or "" }, "\1") end
	return table.concat(t, "\2")
end
local function buttons_wire(list)       -- what leaves the host: nothing about actions
	local w = {}
	for i, b in ipairs(list) do w[i] = { id = b.id, label = b.label, enabled = b.enabled, style = b.style, confirm = b.confirm } end
	return w
end

function Game:_refresh_buttons()
	self.sent_btn = self.sent_btn or {}
	for seat = 1, self.n do
		local p = self.players[seat]
		if p and not p.bot then
			local list = self:_buttons_for(seat)
			local k = buttons_key(list)
			if (self.sent_btn[seat] or "") ~= k then
				self.sent_btn[seat] = k
				self:_emit_to(seat, { op = "buttons", list = buttons_wire(list) })
			end
		end
	end
end

function Game:_prompt_op()
	local o = self.prompt_opts or {}
	local labels
	if o.labels then
		labels = {}
		for s, t in pairs(o.labels) do labels[tostring(s)] = tostring(t) end
	end
	return { op = "prompt", seats = seat_list(self.waiting), label = o.label, buttons = o.buttons,
		labels = labels, wait_label = o.wait_label, done = seat_list(self.done_seats or {}),
		timeout = self.timer and self.timer.left or nil }
end
function Game:_emit_prompt() self:_emit(self:_prompt_op()) end

function Game:_fatal(err)
	log("SCRIPT ERROR: " .. tostring(err))
	if self.crashed then return end
	self.crashed, self.finished, self.waiting = true, true, {}
	self:_emit({ op = "msg", text = "Game script error (see host log)", kind = "error" })
	self:_emit({ op = "end", winners = {}, text = "Game aborted: script error", error = true })
end

function Game:_call(fn, ...)
	if self.crashed then return false end
	local args = { n = select("#", ...), ... }
	local ok, err = xpcall(function() return fn(unpack(args, 1, args.n)) end, tb)
	if not ok then self:_fatal(err); return false end
	return true
end

function Game:_run_bot()
	if not def.bot or self.finished then return false end
	for _, seat in ipairs(seat_list(self.waiting)) do
		if self.players[seat].bot then
			local ok, name, args = xpcall(function() return def.bot(self, seat) end, tb)
			if not ok then self:_fatal(name); return false end
			if not name then log("bot " .. seat .. " has no action in state " .. tostring(self.state)); return false end
			self:pause(self.bot_delay or 0.6)
			local acted, err = self:_do_action(seat, name, args or {})
			if not acted then log("bot " .. seat .. " illegal action '" .. name .. "': " .. tostring(err)); return false end
			return true
		end
	end
	return false
end

function Game:_settle()
	local guard = 0
	while not self.finished do
		guard = guard + 1
		if guard > 5000 then self:_fatal("state machine ran 5000 steps without waiting for input (infinite loop?)"); return end
		if self._next then
			local nx = self._next
			self._next = nil
			local old = def.states[self.state]
			if old and old.exit then self:_call(old.exit, self) end
			self.state, self.waiting, self.prompt_opts, self._done_fire, self.timer = nx, {}, nil, false, nil
			self.done_seats, self.btn_list = {}, {}
			local st = def.states[nx]
			self:_emit({ op = "stage", name = nx, label = st.label or nx })
			if st.timeout then self.timer = { left = st.timeout } end
			self:_emit_prompt()
			if st.enter then self:_call(st.enter, self) end
		elseif self._done_fire then
			self._done_fire = false
			local st = def.states[self.state]
			if st.on_done then self:_call(st.on_done, self) end
		elseif not self:_run_bot() then
			break
		end
	end
	self:_refresh_marks()
	self:_refresh_buttons()
end

function Game:_do_action(seat, name, args)
	if self.finished then return false, "game is over" end
	if type(seat) ~= "number" or not self.players[seat] then return false, "unknown seat" end
	if name == "__button" then               -- a pressed button: only what this seat is shown (and enabled) is accepted
		local id = type(args) == "table" and args.id or nil
		local found
		for _, b in ipairs(self:_buttons_for(seat)) do if b.id == id then found = b end end
		if not found then return false, "that button is not available" end
		if not found.enabled then return false, "that button is not enabled right now" end
		name, args = found.action, found.args
	end
	if name == "__reorder" or name == "__sortrule" then      -- hand arrangement: always the player's own business
		local ok, why
		if name == "__reorder" then ok, why = self:_reorder(seat, args)
		else ok, why = self:_set_hand_rule(seat, type(args) == "table" and args.rule or nil) end
		if not ok then
			-- put the player's screen back to what the host has
			for _, z in ipairs(self.zone_order) do
				if z.owner == seat and hand_like(z) then self:_emit_order(z) end
			end
		end
		return ok, why
	end
	local st = def.states[self.state]
	local h = st and st.actions and st.actions[name]
	if not h then return false, "not possible right now" end
	local fn, anyone, after_done = h, false, false
	if type(h) == "table" then fn, anyone, after_done = h.run, h.anyone, h.after_done end
	if not anyone and not self.waiting[seat] and not (after_done and self.done_seats and self.done_seats[seat]) then
		return false, "not your turn"
	end
	args = type(args) == "table" and args or {}
	if args.card ~= nil and getmetatable(args.card) ~= Card then
		-- from a client this is a uid (number or numeric string); anything else is hostile
		local uid = type(args.card) ~= "table" and tonumber(args.card) or nil
		args.card = uid and self.cards[uid] or nil
		if not args.card then return false, "no such card" end
	end
	local ok, r1, r2 = xpcall(function() return fn(self, self.players[seat], args) end, tb)
	if not ok then self:_fatal(r1); return false, "script error" end
	if r1 == false then return false, r2 or "illegal move" end
	return true
end

---------------------------------------------------------------------------
-- Public registration API
---------------------------------------------------------------------------
-- cg.game{ id=, name=, min_players=, max_players=, start="state", states={}, setup=fn, bot=fn,
--          on_disconnect=fn }
-- Allowed player counts: players = {3, 4, 5} (a list) or { min = 3, max = 6 }; the old min_players/max_players still work.
-- mod.json carries the same data (the menu reads it without running Lua); both must agree, Lua has the last word.
local function count_list(d)
	local p, list = d.players, {}
	if type(p) == "table" and p.min then
		for n = p.min, p.max or p.min do list[#list + 1] = n end
	elseif type(p) == "table" then
		for _, n in ipairs(p) do list[#list + 1] = n end
	else
		for n = d.min_players or 2, d.max_players or d.min_players or 2 do list[#list + 1] = n end
	end
	table.sort(list)
	return list
end

-- Optional hooks:
--   game.seating = function(players, n, options) -> { i1, i2, ... }   seat order: a permutation of 1..n over the given
--                  list ({name=, bot=}; humans first in the order they joined). Default: as given.
function cg.game(d)
	d.states = d.states or {}
	d.counts = count_list(d)
	d.min_players, d.max_players = d.counts[1] or 2, d.counts[#d.counts] or 2
	def = d
	return d
end

local function count_ok(n)
	for _, c in ipairs(def.counts) do if c == n then return true end end
	return false
end

-- Options the script itself declares: options = { { id = "target", values = { 50, 100 }, default = 100 }, ... }
-- (mod.json lists the same for the menu; this makes the script work on its own, e.g. in tests or as a single shared file).
-- A missing or unknown value becomes the default, so g.options.<id> is always one of the declared values.
local function with_defaults(r)
	for _, o in ipairs(def and def.options or {}) do
		if type(o) == "table" and type(o.id) == "string" and type(o.values) == "table" then
			local ok = false
			for _, v in ipairs(o.values) do if v == r[o.id] then ok = true end end
			if not ok then
				local d = o.default
				if d == nil then d = o.values[1] end
				r[o.id] = d
			end
		end
	end
	return r
end

local function flat_options(o)
	local r = {}
	if type(o) == "table" then
		for k, v in pairs(o) do
			local tv = type(v)
			if type(k) == "string" and (tv == "string" or tv == "number" or tv == "boolean") then r[k] = v end
		end
	end
	return with_defaults(r)
end

---------------------------------------------------------------------------
-- Sandbox for mods
---------------------------------------------------------------------------
local function load_in_env(src, name, env)
	if setfenv then
		local f, e = loadstring(src, name)
		if f then setfenv(f, env) end
		return f, e
	end
	return load(src, name, "t", env)
end

local function copy(t) local r = {}; for k, v in pairs(t) do r[k] = v end; return r end

local function make_env()
	local env = {
		cg = cg, pairs = pairs, ipairs = ipairs, next = next, select = select, type = type,
		tostring = tostring, tonumber = tonumber, pcall = pcall, error = error, assert = assert,
		setmetatable = setmetatable, getmetatable = getmetatable, rawget = rawget, rawset = rawset,
		rawequal = rawequal, unpack = unpack,
		math = copy(math), string = copy(string), table = copy(table),
		print = function(...) log("[mod]", ...) end,
	}
	env.math.randomseed = nil -- the host owns the RNG
	env.string.dump = nil
	-- getmetatable("") would hand mods the real, shared string table
	env.getmetatable = function(x) if type(x) == "string" then return nil end return getmetatable(x) end
	env._G = env
	local loaded = {}
	env.require = function(name)
		if loaded[name] ~= nil then return loaded[name] end
		local src = mod_files[name .. ".lua"] or mod_files[name]
		if not src then error("module '" .. name .. "' not found in this mod", 2) end
		local f, e = load_in_env(src, "@" .. name, env)
		if not f then error(e, 0) end
		local r = f()
		if r == nil then r = true end
		loaded[name] = r
		return r
	end
	return env
end

---------------------------------------------------------------------------
-- Host entry points (called through cg_rpc)
---------------------------------------------------------------------------
-- A checksum of the table as one seat sees it. The order of a zone only counts when the seat can see every card in it:
-- the order of somebody else's hand is private (players may rearrange their hand), so there only the membership counts.
function Game:_zone_ordered_for(z, seat)
	for _, c in ipairs(z.cards) do
		if not self:_can_see(c, seat) then return false end
	end
	return true
end

function Game:_digest(seat)
	local names = {}
	for name in pairs(self.zones) do names[#names + 1] = name end
	table.sort(names)
	local parts = {}
	for _, name in ipairs(names) do
		local z = self.zones[name]
		local ids = {}
		for i, c in ipairs(z.cards) do ids[i] = c.uid end
		if not self:_zone_ordered_for(z, seat) then table.sort(ids) end
		for i, u in ipairs(ids) do ids[i] = tostring(u) end
		parts[#parts + 1] = name .. "=" .. table.concat(ids, ",") .. ";"
	end
	return table.concat(parts)
end

function Game:_snapshot(seat)
	local ops = { { op = "reset" }, { op = "players", players = self:_players_info() } }
	if log_cfg() then ops[#ops + 1] = { op = "logall", entries = self:_log_for(seat) } end
	if self.layout then ops[#ops + 1] = { op = "layout", profiles = self.layout } end
	for _, z in ipairs(self.zone_order) do ops[#ops + 1] = self:_zone_op(z, z.opts) end
	for _, z in ipairs(self.zone_order) do
		local private = z.visible == "owner" and z.owner ~= 0 and z.owner ~= seat
		local list = z.cards
		if private then                       -- somebody else's hand: no order, cards go out sorted by uid
			list = z:list()
			table.sort(list, function(a, b) return a.uid < b.uid end)
		end
		for i, c in ipairs(list) do
			local vis = self:_can_see(c, seat)
			c.known[seat] = vis
			local op = { op = "move", uid = c.uid, to = z.name, index = (not private) and i or nil, by = c.slot, back = c.back }
			if vis then put_ident(op, c) end
			ops[#ops + 1] = op
		end
	end
	for k, v in pairs(self.vars) do ops[#ops + 1] = { op = "var", key = k, value = v } end
	if self.hand_rules and self.hand_rules[seat] then ops[#ops + 1] = { op = "handrule", rule = self:hand_rule(seat) } end
	if self.state then
		local st = def.states[self.state]
		ops[#ops + 1] = { op = "stage", name = self.state, label = st and st.label or self.state }
	end
	ops[#ops + 1] = self:_prompt_op()
	local m = self:_marks_for(seat)
	if #m.zones > 0 then ops[#ops + 1] = { op = "playable", zones = m.zones, uids = m.uids } end
	self.sent_marks = self.sent_marks or {}
	self.sent_marks[seat] = marks_key(m)
	local bl = self:_buttons_for(seat)
	if #bl > 0 then ops[#ops + 1] = { op = "buttons", list = buttons_wire(bl) } end
	self.sent_btn = self.sent_btn or {}
	self.sent_btn[seat] = buttons_key(bl)
	if self.finished and self.result then
		ops[#ops + 1] = { op = "end", winners = self.result.winners, text = self.result.text }
	end
	return ops
end

local function flush()
	local batches = {}
	if G then
		for s = 1, G.n do
			local ops = G.out[s]
			if #ops > 0 then
				batches[#batches + 1] = { seat = s, ops = ops, digest = G:_digest(s) }
				G.out[s] = {}
			end
		end
	end
	local res = { batches = batches, log = logbuf }
	logbuf = {}
	return res
end

local api = {}

function api.load(d)
	mod_files, def, G = d.files or {}, nil, nil
	local env = make_env()
	local src = mod_files[d.entry]
	if not src then return { ok = false, error = "entry file '" .. tostring(d.entry) .. "' missing" } end
	local f, e = load_in_env(src, "@" .. d.entry, env)
	if not f then return { ok = false, error = tostring(e) } end
	local ok, err = xpcall(f, tb)
	if not ok then return { ok = false, error = tostring(err) } end
	if not def then return { ok = false, error = "the mod never called cg.game{...}" } end
	return { ok = true, meta = { id = def.id, name = def.name, min_players = def.min_players,
		max_players = def.max_players, players = def.counts } }
end

-- Before the match: check the count and let the script decide who sits where.
-- in: { players = { {name=, bot=}, ... }, options = {...} }   out: { order = { index, ... } }
function api.plan(d)
	assert(def, "no game loaded")
	local list = d.players or {}
	local n = #list
	if not count_ok(n) then
		error(("this game is played with %s players, not %d"):format(table.concat(def.counts, ", "), n), 0)
	end
	local order = {}
	for i = 1, n do order[i] = i end
	if def.seating then
		local ok, r = xpcall(function() return def.seating(list, n, flat_options(d.options)) end, tb)
		if not ok then error("seating: " .. tostring(r), 0) end
		if r ~= nil then
			local seen = {}
			if type(r) ~= "table" or #r ~= n then error("seating must return a list of all " .. n .. " players", 0) end
			for i = 1, n do
				local v = r[i]
				if type(v) ~= "number" or v < 1 or v > n or v ~= math.floor(v) or seen[v] then
					error("seating must be a permutation of 1.." .. n, 0)
				end
				seen[v] = true
			end
			order = r
		end
	end
	return { order = order }
end

function api.start(d)
	assert(def, "no game loaded")
	math.randomseed(d.seed or 1)
	local n = #d.players
	if not count_ok(n) then
		error(("this game is played with %s players, not %d"):format(table.concat(def.counts, ", "), n), 0)
	end
	G = setmetatable({ n = n, options = flat_options(d.options), players = {}, zones = {}, zone_order = {}, cards = {}, next_uid = 1,
		vars = {}, s = {}, out = {}, waiting = {}, done_seats = {}, btn_list = {}, finished = false }, Game)
	for i, p in ipairs(d.players) do
		G.players[i] = { seat = i, name = p.name or ("Player " .. i), bot = p.bot or false, points = 0, vars = {} }
		G.out[i] = {}
	end
	G:_emit({ op = "players", players = G:_players_info() })
	if log_cfg() then G:_emit({ op = "logall", entries = {} }) end    -- tells the clients that this game has a log
	if def.layout then G:set_layout(def.layout) end
	if def.setup then G:_call(def.setup, G) end
	if not G.crashed then G:go(def.start); G:_settle() end
	return flush()
end

function api.action(d)
	if not G then return flush() end
	local ok, err = G:_do_action(d.seat, d.name, d.args)
	if not ok then G:_emit_to(d.seat, { op = "error", text = err }) end
	G:_settle()
	return flush()
end

-- Host settings changed during the game (menu). Only engine-level knobs, validated here.
function api.config(d)
	if G and type(d) == "table" and type(d.bot_delay) == "number" and d.bot_delay == d.bot_delay then
		G.bot_delay = math.max(0, math.min(3, d.bot_delay))
	end
	return flush()
end

function api.tick(d)
	if G and not G.finished and G.timer then
		G.timer.left = G.timer.left - (d.dt or 0)
		if G.timer.left <= 0 then
			G.timer = nil
			local st = def.states[G.state]
			if st and st.on_timeout then G:_call(st.on_timeout, G, seat_list(G.waiting)); G:_settle() end
		end
	end
	return flush()
end

function api.view(d)
	local res = { batches = {}, log = {} }
	if G and (type(d.seat) ~= "number" or not G.players[d.seat]) then error("no such seat", 0) end
	if G then
		res.batches[1] = { seat = d.seat, ops = G:_snapshot(d.seat), digest = G:_digest(d.seat), reset = true }
	end
	return res
end

-- Connection events from the host. Flow: "away" (link dropped, seat is held for the player) ->
-- "disconnect" (grace period over: a bot takes over if the game has one) -> "reconnect" (the player
-- is back and takes the seat again; a replacing bot steps down).
function api.event(d)
	local p = G and G.players[d.seat]
	if p and not G.finished then
		if d.name == "away" then
			p.away = true
			G:announce(p.name .. " lost connection - their seat is held")
		elseif d.name == "disconnect" then
			p.away = true
			if def.on_disconnect then
				G:_call(def.on_disconnect, G, p)
			elseif def.bot then
				p.bot, p.replaced = true, true
				G:announce(p.name .. " did not return - a bot takes over")
			else
				G:announce(p.name .. " left the game")
			end
		elseif d.name == "reconnect" then
			p.away = false
			if p.replaced then p.bot, p.replaced = false, nil end
			if def.on_reconnect then G:_call(def.on_reconnect, G, p) end
			G:announce(p.name .. " is back")
		end
		G:_emit_pinfo(p)
		G:_settle()
	end
	return flush()
end

-- introspection for tools/tests: declared zone visibility
function api.meta()
	local zs = {}
	if G then for name, z in pairs(G.zones) do zs[name] = { owner = z.owner, visible = type(z.visible) == "string" and z.visible or "custom" } end end
	return { zones = zs }
end

function cg_rpc(name, payload)
	local ok, res = xpcall(function()
		if not api[name] then error("unknown rpc '" .. tostring(name) .. "'") end
		return api[name](payload and payload ~= "" and json.decode(payload) or {})
	end, tb)
	if not ok then return json.encode({ error = tostring(res), batches = {}, log = logbuf }) end
	return json.encode(res)
end

CG = cg
return cg
