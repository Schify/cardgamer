-- Hand order: players rearrange their own hand, the host keeps the order, nobody else learns it.
local H = T.HOOK_MOD
local cg = CG

T.group("core: rearranging a hand")

local function hand_game(hand_opts)
	T.reset_hooks()
	CG.setup_hook = function(g)
		g:zone("hand", hand_opts or { per_seat = true, visible = "owner" })
		g:zone("table", { visible = "all" })
	end
	return T.start(H, 3)
end

local function deal(gm, n)
	gm:run(function(g)
		g:create("table", cg.deck.standard())
		for _ = 1, n do for s = 1, 3 do g:move(g:z("table"):top(), g:z("hand", s)) end end
	end)
end

local function host_order(gm, seat)
	local out = {}
	gm:run(function(g) for i, c in ipairs(g:z("hand", seat):list()) do out[i] = c.uid end end)
	return out
end

local function reversed(list)
	local r = {}
	for i = #list, 1, -1 do r[#r + 1] = list[i] end
	return r
end

T.test("hand order: the owner's new order is kept by the host and seen by scripts", function()
	local gm = hand_game()
	deal(gm, 5)
	local before = host_order(gm, 2)
	gm:act(2, "__reorder", { zone = "hand:2", uids = reversed(before) })
	T.eq(host_order(gm, 2), reversed(before))
	T.eq(gm:zone(2, "hand:2"), reversed(before), "the owner's screen follows")
end)

T.test("hand order: others get no order and no hint of the change", function()
	local gm = hand_game()
	deal(gm, 5)
	local before = host_order(gm, 2)
	local seen1, seen3 = #gm.log[1], #gm.log[3]
	gm:act(2, "__reorder", { zone = "hand:2", uids = reversed(before) })
	for i = seen1 + 1, #gm.log[1] do T.ok(gm.log[1][i].op ~= "order", "seat 1 was sent an order op") end
	for i = seen3 + 1, #gm.log[3] do T.ok(gm.log[3][i].op ~= "order", "seat 3 was sent an order op") end
end)

T.test("hand order: a hostile request is refused and the screen is put back", function()
	local gm = hand_game()
	deal(gm, 5)
	local mine, theirs = host_order(gm, 2), host_order(gm, 1)
	local function refused(args, why)
		gm:act(2, "__reorder", args)
		T.eq(host_order(gm, 2), mine, why)
		T.eq(gm:zone(2, "hand:2"), mine, why .. " (screen)")
	end
	refused({ zone = "hand:1", uids = theirs }, "somebody else's hand")
	refused({ zone = "table", uids = {} }, "a public zone")
	refused({ zone = "hand:2", uids = { mine[1], mine[2] } }, "too few cards")
	refused({ zone = "hand:2", uids = { mine[1], mine[1], mine[3], mine[4], mine[5] } }, "a repeated card")
	refused({ zone = "hand:2", uids = { mine[1], mine[2], mine[3], mine[4], theirs[1] } }, "a card from another hand")
	refused({ zone = "hand:2", uids = "x" }, "not a list")
	refused({ zone = 5, uids = mine }, "not a zone name")
	refused({ zone = "hand:2", uids = { mine[1], mine[2], mine[3], mine[4], "a" } }, "not a number")
end)

T.test("hand order: a zone can forbid it", function()
	local gm = hand_game({ per_seat = true, visible = "owner", reorder = false })
	deal(gm, 4)
	local before = host_order(gm, 2)
	gm:act(2, "__reorder", { zone = "hand:2", uids = reversed(before) })
	T.eq(host_order(gm, 2), before)
end)

T.test("hand order: a new card goes where the cards are not moved by anyone else's view (no index for others)", function()
	local gm = hand_game()
	deal(gm, 3)
	local n1 = #gm.log[1]
	gm:run(function(g) g:move(g:z("table"):top(), g:z("hand", 2), { index = 1 }) end)
	local saw
	for i = n1 + 1, #gm.log[1] do
		local o = gm.log[1][i]
		if o.op == "move" and o.to == "hand:2" then saw = o end
	end
	T.ok(saw and saw.index == nil, "an opponent is not told the index in somebody else's hand")
end)

T.test("hand order: a snapshot gives others a uid order and the owner the real one", function()
	local gm = hand_game()
	deal(gm, 5)
	local mine = host_order(gm, 2)
	gm:act(2, "__reorder", { zone = "hand:2", uids = reversed(mine) })
	local snap = T.rpc("view", { seat = 1 })
	local uids, idx = {}, false
	for _, o in ipairs(snap.batches[1].ops) do
		if o.op == "move" and o.to == "hand:2" then uids[#uids + 1] = o.uid; if o.index then idx = true end end
	end
	local sorted = {}
	for i, u in ipairs(uids) do sorted[i] = u end
	table.sort(sorted)
	T.eq(uids, sorted, "cards of somebody else's hand come sorted by uid")
	T.ok(not idx, "with no index")
	local own = T.rpc("view", { seat = 2 })
	local order = {}
	for _, o in ipairs(own.batches[1].ops) do if o.op == "move" and o.to == "hand:2" then order[#order + 1] = o.uid end end
	T.eq(order, reversed(mine), "the owner gets their own order back after a reconnect")
end)

T.group("core: sort rules for hands")

T.test("sort rule: suit order from a list, rank descending", function()
	local gm = hand_game()
	deal(gm, 8)
	gm:act(1, "__sortrule", { rule = { { key = "suit", order = { "spades", "hearts", "diamonds", "clubs" } }, { key = "rank", dir = "desc" } } })
	local cards = {}
	gm:run(function(g) for i, c in ipairs(g:z("hand", 1):list()) do cards[i] = c.suit .. ":" .. c.rank end end)
	local order = { spades = 1, hearts = 2, diamonds = 3, clubs = 4 }
	for i = 2, #cards do
		local s1, r1 = cards[i - 1]:match("(%a+):(%d+)")
		local s2, r2 = cards[i]:match("(%a+):(%d+)")
		T.ok(order[s1] < order[s2] or (s1 == s2 and tonumber(r1) >= tonumber(r2)), "out of order: " .. table.concat(cards, " "))
	end
end)

T.test("sort rule: cards that arrive later are placed by the rule", function()
	local gm = hand_game()
	gm:act(1, "__sortrule", { rule = { { key = "suit", order = { "hearts", "spades", "diamonds", "clubs" } }, { key = "rank" } } })
	deal(gm, 10)
	local ok = true
	gm:run(function(g)
		local cmp = cg.sort_rule_cmp(g:hand_rule(1))
		local l = g:z("hand", 1):list()
		for i = 2, #l do if cmp(l[i], l[i - 1]) then ok = false end end
	end)
	T.ok(ok, "the hand stays in rule order while dealing")
end)

T.test("sort rule: only one's own hand is sorted, and the rule is validated", function()
	local gm = hand_game()
	deal(gm, 6)
	local other = host_order(gm, 2)
	gm:act(1, "__sortrule", { rule = { { key = "rank", dir = "desc" } } })
	T.eq(host_order(gm, 2), other, "another seat's hand is untouched")
	local function bad(rule)
		gm:act(1, "__sortrule", { rule = rule })
		gm:run(function(g) T.ok(g:hand_rule(1) ~= nil and g:hand_rule(1)[1].key == "rank", "rule kept after a bad request") end)
	end
	bad("x")
	bad({ { key = "os.execute" } })
	bad({ { key = "rank" }, { key = "rank" }, { key = "rank" }, { key = "rank" }, { key = "rank" } })
	bad({ { key = "suit", order = { string.rep("x", 100) } } })
	bad({ { key = "suit", order = "spades" } })
	gm:act(1, "__sortrule", { rule = {} })
	gm:run(function(g) T.ok(g:hand_rule(1) == nil, "an empty rule clears it") end)
end)

T.test("sort rule: equal cards keep their place (stable), colour as a key", function()
	local rule = cg.clean_sort_rule({ { key = "color", order = { "red", "black" } } })
	local cmp = cg.sort_rule_cmp(rule)
	T.ok(cmp({ suit = "hearts", rank = 3 }, { suit = "spades", rank = 3 }), "red before black")
	T.ok(not cmp({ suit = "hearts", rank = 3 }, { suit = "diamonds", rank = 9 }), "same colour: neither first")
end)

T.group("core: what a game lets players arrange by")

local function arrange_game(spec)
	T.reset_hooks()
	CG.setup_hook = function(g)
		g:zone("hand", { per_seat = true, visible = "owner", arrange = spec })
		g:zone("table", { visible = "all" })
	end
	return T.start(H, 2)
end

local function mk(gm, specs)
	gm:run(function(g)
		g:create("table", specs)
		for _ = 1, #specs do g:move(g:z("table"):top(), g:z("hand", 1)) end
	end)
end

local function names(gm)
	local out = {}
	gm:run(function(g) for i, c in ipairs(g:z("hand", 1):list()) do out[i] = c.id end end)
	return out
end

T.test("arrange: the panel's choices go to clients as plain data, functions stay on the host", function()
	local gm = arrange_game({ suits = { "stars", "moons" }, symbols = { stars = "★" }, fields = { "cost" },
		sorts = { value = function(a, b) return false end }, labels = { cost = "Cost" },
		presets = { { label = "Cheap first", rule = { { key = "field", field = "cost" } } } } })
	local z
	for _, o in ipairs(gm:ops(1, "zone")) do if o.name == "hand:1" then z = o end end
	T.ok(z and z.arrange, "the zone op carries the spec")
	T.eq(z.arrange.suits, { "stars", "moons" })
	T.eq(z.arrange.symbols.stars, "★")
	T.eq(#z.arrange.keys, 4, "suit, rank, then the field and the sort")
	T.eq(z.arrange.keys[3], { name = "cost", kind = "field", label = "Cost" })
	T.eq(z.arrange.keys[4].kind, "named")
	T.eq(z.arrange.presets[1].label, "Cheap first")
	local json = T.J.encode(z)
	T.ok(not json:find("function"), "nothing but data")
end)

T.test("arrange: sorting by a listed data field, and by a named comparator", function()
	local gm = arrange_game({ fields = { "cost" }, sorts = { alpha = function(a, b) return a.id < b.id end } })
	mk(gm, {
		{ set = "m", id = "c", data = { cost = 3 } }, { set = "m", id = "a", data = { cost = 5 } },
		{ set = "m", id = "d", data = { cost = 1 } }, { set = "m", id = "b", data = { cost = 5 } } })
	gm:act(1, "__sortrule", { rule = { { key = "field", field = "cost", dir = "desc" }, { key = "named", name = "alpha" } } })
	T.eq(names(gm), { "a", "b", "c", "d" }, "cost high to low, ties alphabetical")
	gm:act(1, "__sortrule", { rule = { { key = "named", name = "alpha", dir = "desc" } } })
	T.eq(names(gm), { "d", "c", "b", "a" }, "a named sort can run backwards")
end)

T.test("arrange: unlisted fields and unknown sorts are refused, so hidden data cannot be probed", function()
	local gm = arrange_game({ fields = { "cost" } })
	mk(gm, { { set = "m", id = "x", data = { cost = 1, secret = 9 } }, { set = "m", id = "y", data = { cost = 2, secret = 1 } } })
	local before = names(gm)
	gm:act(1, "__sortrule", { rule = { { key = "field", field = "secret" } } })
	T.eq(names(gm), before)
	gm:run(function(g) T.ok(g:hand_rule(1) == nil, "no rule was set") end)
	gm:act(1, "__sortrule", { rule = { { key = "named", name = "os" } } })
	gm:run(function(g) T.ok(g:hand_rule(1) == nil, "no named sort was set") end)
	local plain = hand_game()
	plain:act(1, "__sortrule", { rule = { { key = "field", field = "cost" } } })
	plain:run(function(g) T.ok(g:hand_rule(1) == nil, "a zone without an arrange spec offers no fields") end)
end)

T.test("arrange: a failing comparator is ignored, not fatal", function()
	local gm = arrange_game({ sorts = { bad = function(a, b) error("boom") end } })
	mk(gm, { { set = "m", id = "a" }, { set = "m", id = "b" } })
	local before = names(gm)
	gm:act(1, "__sortrule", { rule = { { key = "named", name = "bad" } } })
	T.eq(names(gm), before, "order kept")
end)

T.test("arrange: keys can be limited, bad specs do not break the game", function()
	local gm = arrange_game({ keys = { "rank", "nope", "suit" }, suits = { 5, "ok" } })
	local z
	for _, o in ipairs(gm:ops(1, "zone")) do if o.name == "hand:1" then z = o end end
	T.eq(#z.arrange.keys, 2)
	T.eq(z.arrange.keys[1].name, "rank")
	T.eq(z.arrange.suits, { "ok" })
	local gm2 = arrange_game("nonsense")
	T.ok(gm2 ~= nil, "a non-table spec is ignored")
end)
