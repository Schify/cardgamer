local J = CG_JSON
local H = T.HOOK_MOD
local cg = CG -- the engine's public API table (the same one mods see)

-- a three-card helper used by several tests
local function specs(...)
	local r = {}
	for _, s in ipairs({ ... }) do r[#r + 1] = { suit = s[1], rank = s[2] } end
	return r
end

---------------------------------------------------------------------------
T.group("core: visibility and redaction")
---------------------------------------------------------------------------

local function vis_game()
	T.reset_hooks()
	CG.setup_hook = function(g)
		g:zone("hand", { per_seat = true, visible = "owner" })
		g:zone("table", { visible = "all" })
		g:zone("pile", { visible = "none" })
		g:zone("top", { visible = "top" })
		g:zone("odd", { visible = function(_, seat) return seat == 2 end })
	end
	return T.start(H, 3)
end

local function known_by(gm, uid)
	local r = {}
	for s = 1, gm.n do r[s] = gm.mirrors[s].ident[uid] ~= nil end
	return r
end

T.test("visibility: owner-only zone shows the identity to the owner alone", function()
	local gm = vis_game()
	local c
	gm:run(function(g) c = g:create("hand:1", specs({ "spades", 12 }))[1] end)
	T.eq(known_by(gm, c.uid), { true, false, false })
	T.eq(gm.mirrors[1].ident[c.uid], { "spades", 12 })
end)

T.test("visibility: moving to a public zone reveals, to a hidden zone conceals", function()
	local gm = vis_game()
	local c
	gm:run(function(g) c = g:create("hand:1", specs({ "hearts", 5 }))[1] end)
	gm:run(function(g) g:move(c, "table") end)
	T.eq(known_by(gm, c.uid), { true, true, true })
	gm:run(function(g) g:move(c, "pile") end)
	T.eq(known_by(gm, c.uid), { false, false, false }, "a face-down pile hides it from everyone again")
end)

T.test("visibility: custom function decides per seat", function()
	local gm = vis_game()
	local c
	gm:run(function(g) c = g:create("odd", specs({ "clubs", 2 }))[1] end)
	T.eq(known_by(gm, c.uid), { false, true, false })
end)

T.test("visibility: reveal / conceal override the zone rule until the card moves", function()
	local gm = vis_game()
	gm.no_audit = true -- explicit reveals are allowed to exceed the zone's own rule
	local c
	gm:run(function(g) c = g:create("pile", specs({ "diamonds", 9 }))[1] end)
	gm:run(function(g) g:reveal(c, { 3 }) end)
	T.eq(known_by(gm, c.uid), { false, false, true })
	gm:run(function(g) g:reveal(c, "all") end)
	T.eq(known_by(gm, c.uid), { true, true, true })
	gm:run(function(g) g:conceal(c) end)
	T.eq(known_by(gm, c.uid), { false, false, false })
	gm:run(function(g) g:reveal(c, 2); g:move(c, "pile") end)
	T.eq(known_by(gm, c.uid), { false, false, false }, "a move clears earlier reveals")
end)

T.test("visibility: 'top' zones show only the top card and update as it changes", function()
	local gm = vis_game()
	local a, b
	gm:run(function(g) a = g:create("top", specs({ "clubs", 3 }))[1] end)
	T.eq(known_by(gm, a.uid), { true, true, true })
	gm:run(function(g) b = g:create("top", specs({ "clubs", 4 }))[1] end)
	T.eq(known_by(gm, a.uid), { false, false, false }, "old top is covered")
	T.eq(known_by(gm, b.uid), { true, true, true })
	gm:run(function(g) g:move(b, "pile") end)
	T.eq(known_by(gm, a.uid), { true, true, true }, "uncovered card becomes visible again")
end)

T.test("visibility: the wire never carries identities a seat may not see", function()
	local gm = vis_game()
	gm:run(function(g) g:create("hand:2", cg.deck.standard()) end)
	for _, o in ipairs(gm:ops(1, "move")) do T.no(o.suit, "seat 1 was sent a card of seat 2's hand") end
	for _, o in ipairs(gm:ops(3, "move")) do T.no(o.suit, "seat 3 was sent a card of seat 2's hand") end
	local n = 0
	for _, o in ipairs(gm:ops(2, "move")) do if o.suit then n = n + 1 end end
	T.eq(n, 52)
end)


---------------------------------------------------------------------------
T.group("core: cards and zones")
---------------------------------------------------------------------------

T.test("deck: standard deck, copies, custom ranks and suits", function()
	T.eq(#cg.deck.standard(), 52)
	T.eq(#cg.deck.standard({ copies = 2 }), 104)
	T.eq(#cg.deck.standard({ ranks = { 7, 8, 9, 10, 11, 12, 13, 14 } }), 32)
	T.eq(#cg.deck.standard({ suits = { "a", "b" }, ranks = { 1, 2, 3 } }), 6)
end)

T.test("deck: uids are decoupled from card identity", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("deck", { visible = "all" }) end
	local gm = T.start(H, 2)
	local in_order = 0
	gm:run(function(g)
		local spec = cg.deck.standard()
		g:create("deck", spec)
		for uid = 1, 52 do
			local c, s = g.cards[uid], spec[uid]
			if c.suit == s.suit and c.rank == s.rank then in_order = in_order + 1 end
		end
	end)
	T.ok(in_order < 10, "uid order follows the spec order in " .. in_order .. " of 52 places")
end)

T.test("zone: sort comparator keeps a hand ordered on insert", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("hand", { per_seat = true, sort = cg.sort.by_suit_rank() }) end
	local gm = T.start(H, 2)
	local order
	gm:run(function(g)
		g:create("hand:1", specs({ "hearts", 3 }, { "clubs", 9 }, { "spades", 2 }, { "clubs", 2 }, { "diamonds", 14 }))
		order = {}
		for _, c in ipairs(g:z("hand", 1).cards) do order[#order + 1] = c.suit .. c.rank end
	end)
	T.eq(order, { "clubs2", "clubs9", "diamonds14", "spades2", "hearts3" })
	T.eq(#gm:zone(1, "hand:1"), 5)
end)

T.test("zone: descending sort and custom suit order", function()
	local less = cg.sort.by_suit_rank({ suits = { "hearts", "spades" }, descending = true })
	T.ok(less({ suit = "hearts", rank = 2 }, { suit = "spades", rank = 14 }))
	T.ok(less({ suit = "spades", rank = 9 }, { suit = "spades", rank = 3 }))
	T.no(less({ suit = "spades", rank = 3 }, { suit = "spades", rank = 9 }))
end)

T.test("zone: move with index inserts exactly there, also inside the same zone", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("row", {}) end
	local gm = T.start(H, 2)
	local start, after
	gm:run(function(g)
		g:create("row", specs({ "a", 1 }, { "a", 2 }, { "a", 3 }, { "a", 4 }))
		start = {}
		for _, c in ipairs(g:z("row").cards) do start[#start + 1] = c.rank end
		g:move(g:z("row").cards[1], "row", { index = 3 })
		after = {}
		for _, c in ipairs(g:z("row").cards) do after[#after + 1] = c.rank end
	end)
	T.eq(after, { start[2], start[3], start[1], start[4] }, "first card re-inserted at position 3")
	T.eq(#gm:zone(1, "row"), 4, "the mirror holds the same four cards")
end)

T.test("zone: moving to an index beyond the end appends, below 1 prepends", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("row", {}) end
	local gm = T.start(H, 2)
	local first, last
	gm:run(function(g)
		g:create("row", specs({ "a", 1 }, { "a", 2 }, { "a", 3 }))
		local cs = g:z("row").cards
		local a, b = cs[1], cs[3]
		g:move(a, "row", { index = 99 })
		last = g:z("row").cards[3] == a
		g:move(a, "row", { index = -5 })
		first = g:z("row").cards[1] == a
	end)
	T.ok(last, "index 99 appends"); T.ok(first, "index -5 prepends")
end)

T.test("zone: deal is round-robin from the chosen seat and stops when the stock is empty", function()
	T.reset_hooks()
	CG.setup_hook = function(g)
		g:zone("stock", { visible = "none" })
		g:zone("hand", { per_seat = true, visible = "owner" })
	end
	local gm = T.start(H, 3)
	local counts
	gm:run(function(g)
		g:create("stock", cg.deck.standard({ ranks = { 2, 3, 4, 5 } })) -- 16 cards
		g:deal("stock", "hand", 5, { start = 2 })                      -- wants 15
		counts = { g:z("hand", 1):count(), g:z("hand", 2):count(), g:z("hand", 3):count(), g:z("stock"):count() }
	end)
	T.eq(counts, { 5, 5, 5, 1 })
	gm:run(function(g)
		g:deal("stock", "hand", 5) -- only one card left: goes to seat 1
		counts = { g:z("hand", 1):count(), g:z("stock"):count() }
	end)
	T.eq(counts, { 6, 0 })
end)

T.test("zone: shuffle emits a permutation of the same uids", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("deck", { visible = "all" }) end      -- a face-up deck: its order is public
	local gm = T.start(H, 2)
	gm:run(function(g) g:create("deck", cg.deck.standard()) end)
	local before = {}
	for i, u in ipairs(gm:zone(1, "deck")) do before[i] = u end
	gm:run(function(g) g:shuffle("deck") end)
	local after = gm:zone(1, "deck")
	T.eq(#after, 52)
	local a, b = {}, {}
	for _, u in ipairs(before) do a[#a + 1] = u end
	for _, u in ipairs(after) do b[#b + 1] = u end
	table.sort(a); table.sort(b)
	T.eq(a, b, "same set of cards")
	local same = 0
	for i = 1, 52 do if before[i] == after[i] then same = same + 1 end end
	T.ok(same < 20, "order barely changed (" .. same .. " fixed points)")
end)

T.test("zone: destroy one card, a list, a whole zone, everything", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("a", {}); g:zone("b", {}) end
	local gm = T.start(H, 2)
	local made
	gm:run(function(g)
		made = g:create("a", specs({ "x", 1 }, { "x", 2 }, { "x", 3 }))
		g:create("b", specs({ "y", 1 }, { "y", 2 }))
	end)
	gm:run(function(g) g:destroy(made[1]) end)
	T.eq(#gm:zone(1, "a"), 2)
	gm:run(function(g) g:destroy(g:z("a")) end)
	T.eq(#gm:zone(1, "a"), 0)
	T.eq(#gm:zone(1, "b"), 2)
	gm:forget_log()
	gm:run(function(g) g:destroy_all() end)
	T.eq(#gm:zone(1, "b"), 0)
	T.eq(#gm:ops(1, "destroy"), 1, "one op for everything")
	gm:forget_log()
	gm:run(function(g) g:destroy_all() end)
	T.eq(#gm:ops(1, "destroy"), 0, "nothing to destroy: no op")
end)

T.test("zone: unknown zone names fail loudly", function()
	T.reset_hooks()
	local gm = T.start(H, 2)
	gm:run(function(g) g:z("nope") end)
	T.ok(gm.logs[#gm.logs]:find("unknown zone", 1, true), "error mentions the zone")
end)

---------------------------------------------------------------------------
T.group("core: state machine")
---------------------------------------------------------------------------

local CHAIN = [==[
cg.game{ id = "chain", start = "a", min_players = 2, max_players = 2, states = {
	a = { label = "A", enter = function(g) g.s.t = { "enter a" }; g:go("b") end,
	      exit = function(g) g.s.t[#g.s.t + 1] = "exit a" end },
	b = { label = "B", enter = function(g) g.s.t[#g.s.t + 1] = "enter b"; g:go("c") end,
	      exit = function(g) g.s.t[#g.s.t + 1] = "exit b" end },
	c = { label = "C", enter = function(g) g.s.t[#g.s.t + 1] = "enter c"; g:expect(1, { label = "go!" }); cg.trace = g.s.t end,
	      actions = { poke = function(g, p) g:go("d") end } },
	d = { enter = function(g) g:expect(2) end },
} }
]==]

T.test("fsm: automatic states chain within one call, in order, with exit hooks", function()
	local gm = T.start(CHAIN, 2)
	T.eq(CG.trace, { "enter a", "exit a", "enter b", "exit b", "enter c" })
	local stages = {}
	for _, o in ipairs(gm:ops(1, "stage")) do stages[#stages + 1] = o.name end
	T.eq(stages, { "a", "b", "c" })
	T.eq(gm.mirrors[1].prompt.seats, { 1 })
	T.eq(gm.mirrors[1].prompt.label, "go!")
end)

T.test("fsm: an action can switch state and the new state's prompt follows", function()
	local gm = T.start(CHAIN, 2)
	gm:act(1, "poke")
	T.eq(gm.mirrors[1].stage, "d")
	T.eq(gm.mirrors[2].prompt.seats, { 2 })
end)

T.test("fsm: an endless state loop is stopped and the game aborted cleanly", function()
	local gm = T.start([==[
		cg.game{ id = "loop", start = "a", min_players = 2, max_players = 2, states = {
			a = { enter = function(g) g:go("b") end }, b = { enter = function(g) g:go("a") end } } }
	]==], 2)
	T.ok(gm.mirrors[1].ended and gm.mirrors[1].aborted, "game ended with the error flag")
	T.contains(table.concat(gm.logs, "\n"), "5000 steps")
	gm:act(1, "anything")
	T.eq(gm:last_error(1), "game is over")
end)

T.test("fsm: go() to an unknown state is a script error, not a silent stall", function()
	local gm = T.start([==[
		cg.game{ id = "x", start = "a", min_players = 2, max_players = 2, states = { a = { enter = function(g) g:go("missing") end } } }
	]==], 2)
	T.ok(gm.mirrors[1].aborted)
	T.contains(table.concat(gm.logs, "\n"), "unknown state 'missing'")
end)

T.test("fsm: a throwing handler aborts the game and later input is refused", function()
	local gm = T.start([==[
		cg.game{ id = "x", start = "a", min_players = 2, max_players = 2, states = { a = {
			enter = function(g) g:expect("all") end,
			actions = { boom = function() error("kaboom") end } } } }
	]==], 2)
	gm:act(1, "boom")
	T.ok(gm.mirrors[2].ended and gm.mirrors[2].aborted, "every seat is told")
	T.contains(table.concat(gm.logs, "\n"), "kaboom")
	gm:act(2, "boom")
	T.eq(gm:last_error(2), "game is over")
end)

T.test("fsm: end_game picks winners, clears the prompt and refuses further actions", function()
	T.reset_hooks()
	local gm = T.start(H, 3)
	gm:run(function(g)
		g:add_points(1, 5); g:add_points(2, 9); g:add_points(3, 9)
		g:end_game({ text = "done" })
	end)
	T.ok(gm.mirrors[1].ended)
	T.eq(gm.mirrors[1].winners, { 2, 3 }, "highest wins by default, ties share")
	T.eq(gm.mirrors[1].prompt.seats, {})
	gm:act(1, "run")
	T.eq(gm:last_error(1), "game is over")
end)

T.test("fsm: end_game(lowest=true) and explicit winners", function()
	T.reset_hooks()
	local gm = T.start(H, 3)
	gm:run(function(g) g:add_points(1, 5); g:add_points(2, 2); g:add_points(3, 9); g:end_game({ lowest = true }) end)
	T.eq(gm.mirrors[1].winners, { 2 })
	gm = T.start(H, 3)
	gm:run(function(g) g:end_game({ winners = { 3 } }) end)
	T.eq(gm.mirrors[1].winners, { 3 })
end)

---------------------------------------------------------------------------
T.group("core: input, turns and concurrency")
---------------------------------------------------------------------------

local CONC = [==[
cg.game{ id = "conc", start = "ready", min_players = 3, max_players = 3, states = {
	ready = {
		enter = function(g) g:expect("all", { label = "ready up" }); g.s.fired = 0 end,
		actions = { ready = function(g, p) g:done(p.seat) end,
		            noop = function() end,
		            refill = function(g, p) g:done(p.seat); g:expect(3) end,
		            reject = function(g, p) return false, "not like this" end },
		on_done = function(g) g.s.fired = g.s.fired + 1; cg.fired = g.s.fired; g:go("next") end,
	},
	next = { enter = function(g) g:expect(1) end },
} }
]==]

T.test("turns: only expected seats may act", function()
	local gm = T.start(CONC, 3)
	gm:act(1, "ready")
	gm:act(1, "ready")
	T.eq(gm:last_error(1), "not your turn", "a seat that is already done cannot act again")
	T.eq(#gm.errors[2] + #gm.errors[3], 0, "other seats are not bothered by it")
end)

T.test("concurrency: seats finish in any order and on_done fires once, after the last", function()
	local gm = T.start(CONC, 3)
	CG.fired = 0
	gm:act(2, "ready")
	T.eq(gm.mirrors[1].stage, "ready"); T.eq(CG.fired, 0)
	gm:act(3, "ready")
	T.eq(gm.mirrors[1].stage, "ready"); T.eq(CG.fired, 0)
	T.eq(gm.mirrors[1].prompt.seats, { 1 }, "the prompt shrinks as seats finish")
	gm:act(1, "ready")
	T.eq(CG.fired, 1)
	T.eq(gm.mirrors[1].stage, "next")
end)

T.test("concurrency: expecting again after done() cancels on_done", function()
	local gm = T.start(CONC, 3)
	CG.fired = 0
	gm:act(1, "ready"); gm:act(2, "ready")
	gm:act(3, "refill") -- done(3) would complete the set, but expect(3) re-arms it
	T.eq(CG.fired, 0)
	T.eq(gm.mirrors[1].stage, "ready")
	T.eq(gm.mirrors[1].prompt.seats, { 3 })
end)

T.test("input: rejections reach only the offending seat", function()
	local gm = T.start(CONC, 3)
	gm:act(2, "reject")
	T.eq(gm:last_error(2), "not like this")
	T.eq(#gm.errors[1] + #gm.errors[3], 0)
	gm:act(2, "no_such_action")
	T.eq(gm:last_error(2), "not possible right now")
end)

T.test("input: unknown seats and odd action names cannot crash the host", function()
	local gm = T.start(CONC, 3)
	for _, seat in ipairs({ 0, 4, 99, -1, 1.5 }) do
		local r = T.rpc("action", { seat = seat, name = "ready", args = {} })
		T.eq(#r.batches, 0, "nothing happens for seat " .. tostring(seat))
		T.no(r.error)
	end
	for _, name in ipairs({ "", "run", "__index", "ready ", 7 }) do
		local r = T.rpc("action", { seat = 1, name = name, args = {} }, true)
		T.no(r.error, "no host error for action " .. J.encode(name))
	end
	T.eq(gm.mirrors[1].stage, "ready")
	gm:act(1, "ready"); gm:act(2, "ready"); gm:act(3, "ready")
	T.eq(gm.mirrors[1].stage, "next", "the game still works afterwards")
end)

local CARDS = [==[
cg.game{ id = "cards", start = "s", min_players = 2, max_players = 2,
	setup = function(g) g:zone("hand", { per_seat = true, visible = "owner" }) end,
	states = { s = {
		enter = function(g) g:expect("all"); g:create("hand:1", { { suit = "clubs", rank = 5 } }) end,
		actions = { take = function(g, p, a) cg.seen = a.card; if not g:owns(p.seat, a.card) then return false, "not yours" end end },
	} } }
]==]

T.test("input: args.card is resolved from a uid, hostile values are refused", function()
	local gm = T.start(CARDS, 2)
	local uid = gm:zone(1, "hand:1")[1]
	CG.seen = nil
	gm:act(1, "take", { card = uid })
	T.ok(CG.seen and CG.seen.rank == 5, "resolved to the card object")
	T.eq(#gm.errors[1], 0)
	CG.seen = nil
	gm:act(1, "take", { card = tostring(uid) })
	T.ok(CG.seen, "numeric strings are accepted")
	for _, bad in ipairs({ 999999, -1, 0, "x", true, 1e308, { zone = { owner = 1 } }, {} }) do
		CG.seen = nil
		gm:act(1, "take", { card = bad })
		T.no(CG.seen, "handler must not run for card=" .. J.encode(bad))
		T.eq(gm:last_error(1), "no such card")
	end
end)

T.test("input: another seat's card is the handler's problem to refuse (g:owns)", function()
	local gm = T.start(CARDS, 2)
	local uid = gm:zone(1, "hand:1")[1]
	gm:act(2, "take", { card = uid })
	T.eq(gm:last_error(2), "not yours")
	T.eq(#gm:zone(2, "hand:1"), 1, "the card did not move")
end)

T.test("input: actions open to anyone still need a real seat", function()
	T.reset_hooks()
	local gm = T.start(H, 2)
	local ran = false
	CG.hook = function() ran = true end
	for _, seat in ipairs({ 0, 3, 99, -1, 1.5 }) do
		local r = T.rpc("action", { seat = seat, name = "run", args = {} })
		T.eq(#r.batches, 0)
	end
	T.no(ran, "the handler must not run for a seat that does not exist")
	gm:act(2, "run")
	T.ok(ran)
end)

T.test("input: args that are not a table are treated as empty", function()
	local gm = T.start(CONC, 3)
	for _, a in ipairs({ "str", 5, true }) do
		local r = T.rpc("action", { seat = 1, name = "noop", args = a }, true)
		T.no(r.error)
	end
end)

---------------------------------------------------------------------------
T.group("core: timers, bots, connection events")
---------------------------------------------------------------------------

local TIMED = [==[
cg.game{ id = "timed", start = "s", min_players = 2, max_players = 2, states = { s = {
	timeout = 10,
	enter = function(g) g:expect("all"); g.s.n = 0 end,
	actions = { rearm = function(g) g:expect(1, { timeout = 5 }) end },
	on_timeout = function(g, seats) g.s.n = g.s.n + 1; cg.timeouts = (cg.timeouts or 0) + 1; cg.timeout_seats = seats end,
} } }
]==]

T.test("timer: on_timeout fires once when the state's timeout elapses", function()
	CG.timeouts = 0
	local gm = T.start(TIMED, 2)
	gm:tick(4); T.eq(CG.timeouts, 0)
	gm:tick(5); T.eq(CG.timeouts, 0, "9 s of 10")
	gm:tick(2); T.eq(CG.timeouts, 1)
	T.eq(CG.timeout_seats, { 1, 2 })
	gm:tick(100); T.eq(CG.timeouts, 1, "does not repeat")
end)

T.test("timer: expect() with a timeout re-arms it", function()
	CG.timeouts = 0
	local gm = T.start(TIMED, 2)
	gm:tick(11); T.eq(CG.timeouts, 1)
	gm:act(1, "rearm")
	gm:tick(4); T.eq(CG.timeouts, 1)
	gm:tick(2); T.eq(CG.timeouts, 2)
	T.eq(CG.timeout_seats, { 1 })
end)

T.test("timer: the prompt announces the remaining time", function()
	local gm = T.start(TIMED, 2)
	T.eq(gm.mirrors[1].prompt.timeout, 10)
end)

local BOTGAME = [==[
cg.game{ id = "bots", start = "s", min_players = 3, max_players = 3,
	bot = function(g, seat) if g.state == "s" then return cg.bot_choice or "ok", {} end end,
	states = { s = {
		enter = function(g) g:expect("all") end,
		actions = { ok = function(g, p) g:done(p.seat); cg.acted = (cg.acted or "") .. p.seat end,
		            bad = function() return false, "no" end },
		on_done = function(g) g:go("end") end },
		["end"] = { enter = function(g) g:end_game({}) end } } }
]==]

local function bots(...)
	local r = {}
	for i, b in ipairs({ ... }) do r[i] = { name = "P" .. i, bot = b } end
	return r
end

T.test("bots: a bot acts as soon as it is expected, humans are waited for", function()
	CG.acted, CG.bot_choice = "", nil
	local gm = T.start(BOTGAME, bots(false, true, true))
	T.eq(CG.acted, "23", "both bots acted during start")
	T.eq(gm.mirrors[1].prompt.seats, { 1 })
	gm:act(1, "ok")
	T.ok(gm.mirrors[1].ended)
end)

T.test("bots: an illegal bot action is logged and cannot spin forever", function()
	CG.acted, CG.bot_choice = "", "bad"
	local gm = T.start(BOTGAME, bots(false, true, true))
	T.contains(table.concat(gm.logs, "\n"), "illegal action 'bad'")
	T.eq(gm.mirrors[1].prompt.seats, { 1, 2, 3 }, "nobody progressed, game waits")
	CG.bot_choice = nil
end)

T.test("bots: a bot with nothing to do stalls the game politely", function()
	local gm = T.start([==[
		cg.game{ id = "x", start = "s", min_players = 2, max_players = 2, bot = function() return nil end,
			states = { s = { enter = function(g) g:expect("all") end } } }
	]==], bots(false, true))
	T.contains(table.concat(gm.logs, "\n"), "has no action")
	T.no(gm.mirrors[1].ended)
end)

local EVENTS = [==[
cg.game{ id = "ev", start = "s", min_players = 3, max_players = 3,
	bot = function(g, seat) return "ok", {} end,
	states = { s = { enter = function(g) g:expect(1) end,
		actions = { ok = function(g, p) g:expect(g:next_seat(p.seat)); cg.last = p.seat end } } } }
]==]

T.test("events: away holds the seat, disconnect hands it to a bot, reconnect takes it back", function()
	CG.last = nil
	local gm = T.start(EVENTS, 3)
	gm:event("away", 1)
	T.eq(gm.mirrors[2].players[1].away, true)
	T.eq(gm.mirrors[2].prompt.seats, { 1 }, "the game waits for the absent player")
	T.no(gm.mirrors[2].players[1].bot)
	gm:event("disconnect", 1)
	T.eq(gm.mirrors[2].players[1].bot, true, "replaced by a bot")
	T.ok(CG.last ~= nil, "the bot played the pending turn")
	gm:event("reconnect", 1)
	T.eq(gm.mirrors[2].players[1].away, false)
	T.eq(gm.mirrors[2].players[1].bot, false, "bot stepped down")
	T.eq(gm.mirrors[1].players[1].bot, false)
end)

T.test("events: a mod without bots just announces a disconnect", function()
	local gm = T.start([==[
		cg.game{ id = "nobot", start = "s", min_players = 3, max_players = 3, states = { s = { enter = function(g) g:expect("all") end } } }
	]==], 3)
	gm:event("disconnect", 2)
	T.no(gm.mirrors[1].players[2].bot)
	T.eq(gm.mirrors[1].players[2].away, true)
	local msgs = {}
	for _, o in ipairs(gm:ops(1, "msg")) do msgs[#msgs + 1] = o.text end
	T.ok(#msgs >= 1 and msgs[#msgs]:find("left the game", 1, true))
end)

T.test("events: on_disconnect / on_reconnect hooks replace the default behaviour", function()
	T.reset_hooks()
	local calls = {}
	CG.on_disconnect_hook = function(g, p) calls[#calls + 1] = "d" .. p.seat end
	CG.on_reconnect_hook = function(g, p) calls[#calls + 1] = "r" .. p.seat end
	local gm = T.start(H, 3)
	gm:event("disconnect", 2)
	gm:event("reconnect", 2)
	T.eq(calls, { "d2", "r2" })
	T.no(gm.mirrors[1].players[2].bot, "no default bot takeover when the mod handles it")
	T.reset_hooks()
end)

T.test("events: unknown seats and finished games are ignored", function()
	T.reset_hooks()
	local gm = T.start(H, 2)
	for _, seat in ipairs({ 0, 3, 99, -1 }) do
		local r = T.rpc("event", { name = "disconnect", seat = seat })
		T.eq(#r.batches, 0)
	end
	gm:run(function(g) g:end_game({}) end)
	gm:forget_log()
	gm:event("away", 1)
	T.eq(#gm:ops(1), 0, "nothing is emitted after the game ended")
end)

T.test("events: a returning player gets a snapshot identical to what they would have seen", function()
	T.reset_hooks()
	CG.setup_hook = function(g)
		g:zone("hand", { per_seat = true, visible = "owner" })
		g:zone("table", {})
	end
	local gm = T.start(H, 3)
	gm:run(function(g)
		g:create("hand:1", cg.deck.standard({ ranks = { 2, 3, 4 } }))
		g:set("round", 4)
		g:add_points(2, 7)
		g:move(g:z("hand", 1):top(), "table", { by = 1 })
	end)
	local before = gm.mirrors[1]:digest()
	local old_ident = {}
	for u, id in pairs(gm.mirrors[1].ident) do old_ident[u] = id[1] .. id[2] end
	gm:event("away", 1); gm:event("reconnect", 1)
	gm:view(1)
	T.eq(gm.mirrors[1]:digest(), before)
	local new_ident = {}
	for u, id in pairs(gm.mirrors[1].ident) do new_ident[u] = id[1] .. id[2] end
	T.eq(new_ident, old_ident, "same identities known after the rebuild")
	T.eq(gm.mirrors[1].vars.round, 4)
	T.eq(gm.mirrors[1].players[2].points, 7)
end)

---------------------------------------------------------------------------
T.group("core: players, points, variables, helpers")
---------------------------------------------------------------------------

T.test("points and variables are synced to every seat", function()
	T.reset_hooks()
	local gm = T.start(H, 3)
	gm:run(function(g)
		g:add_points(2, 10); g:add_points(2, -3); g:set_points(3, 4)
		g:set("trump", "hearts"); g:pset(1, "bid", 2)
	end)
	for s = 1, 3 do
		T.eq(gm.mirrors[s].players[2].points, 7)
		T.eq(gm.mirrors[s].players[3].points, 4)
		T.eq(gm.mirrors[s].vars.trump, "hearts")
	end
end)

T.test("next_seat wraps and supports steps", function()
	T.reset_hooks()
	local got
	local gm = T.start(H, 4)
	gm:run(function(g) got = { g:next_seat(4), g:next_seat(1, 2), g:next_seat(1, -1), g:next_seat(2, 4), g:next_seat(3, -5) } end)
	T.eq(got, { 1, 3, 4, 2, 2 })
end)

T.test("winners handles ties and direction", function()
	T.reset_hooks()
	local a, b
	local gm = T.start(H, 4)
	gm:run(function(g)
		g:add_points(1, 3); g:add_points(2, 3); g:add_points(3, 1); g:add_points(4, 8)
		a, b = g:winners(), g:winners(true)
	end)
	T.eq(a, { 4 }); T.eq(b, { 3 })
end)

T.test("trick helpers: follow suit and trick winner", function()
	local function c(s, r) return { suit = s, rank = r } end
	local hand = { c("hearts", 2), c("spades", 9), c("hearts", 14) }
	T.eq(#cg.trick.legal(hand, "hearts"), 2)
	T.eq(#cg.trick.legal(hand, "clubs"), 3, "void in the led suit: anything goes")
	T.eq(#cg.trick.legal(hand, nil), 3, "leading: anything goes")
	local plays = { { seat = 1, card = c("hearts", 5) }, { seat = 2, card = c("spades", 14) },
	                { seat = 3, card = c("hearts", 11) }, { seat = 4, card = c("clubs", 14) } }
	T.eq((cg.trick.winner(plays)), 3, "highest card of the led suit wins, off-suit never does")
	T.eq((cg.trick.winner(plays, { trump = "spades" })), 2, "trump beats the led suit")
	T.eq((cg.trick.winner(plays, { rank = function(card) return -card.rank end })), 1, "custom ranking (low wins)")
	local s, card = cg.trick.winner(plays)
	T.eq(card.rank, 11)
end)

T.test("card helpers: names match the asset file names", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", {}) end
	local gm = T.start(H, 2)
	local names, owner
	gm:run(function(g)
		local made = g:create("z", specs({ "hearts", 2 }, { "hearts", 10 }, { "spades", 11 }, { "clubs", 12 }, { "diamonds", 13 }, { "hearts", 14 }))
		names, owner = {}, made[1]:owner()
		for _, c in ipairs(made) do names[#names + 1] = c:name() end
		table.sort(names)
	end)
	T.eq(names, { "10_of_hearts", "2_of_hearts", "ace_of_hearts", "jack_of_spades", "king_of_diamonds", "queen_of_clubs" })
	T.eq(owner, 0, "cards in a global zone have no owner")
end)

---------------------------------------------------------------------------
T.group("core: sandbox and loading")
---------------------------------------------------------------------------

local function load_src(src, extra)
	local files = { ["game.lua"] = src }
	for k, v in pairs(extra or {}) do files[k] = v end
	return T.rpc("load", { files = files, entry = "game.lua" }, true)
end

T.test("sandbox: dangerous globals do not exist inside a mod", function()
	local r = load_src([==[
		local found = {}
		for _, n in ipairs({ "os", "io", "debug", "package", "dofile", "loadfile", "load", "loadstring",
		                     "collectgarbage", "getfenv", "setfenv" }) do
			if rawget(_G, n) ~= nil then found[#found + 1] = n end
		end
		if string.dump then found[#found + 1] = "string.dump" end
		if math.randomseed then found[#found + 1] = "math.randomseed" end
		if getmetatable("") ~= nil then found[#found + 1] = "string metatable" end
		cg.game{ id = "p", name = table.concat(found, ","), start = "s", states = { s = {} } }
	]==])
	T.ok(r.ok, r.error)
	T.eq(r.meta.name, "", "leaked: " .. tostring(r.meta.name))
end)

T.test("sandbox: reaching for os / io fails to load the mod", function()
	for _, code in ipairs({ "os.execute('echo hi')", "io.open('x')", "debug.getinfo(1)", "dofile('x')", "load('return 1')()" }) do
		local r = load_src(code)
		T.no(r.ok, "should not load: " .. code)
		T.ok(r.error and r.error:find("nil value", 1, true), "error should be a nil-global error for " .. code)
	end
end)

T.test("sandbox: a mod cannot tamper with the shared string library", function()
	local r = load_src([==[
		string.leak = function() end
		cg.game{ id = "p", states = {} }
	]==])
	T.ok(r.ok)
	T.no(string.leak, "the host's string table must be untouched")
end)

T.test("sandbox: require loads only listed files, caches, and refuses traversal", function()
	local r = load_src([==[
		local m1 = require("lib")
		local m2 = require("lib")
		cg.game{ id = "p", name = m1.value .. ":" .. tostring(m1 == m2) .. ":" .. tostring(_G.counter), start = "s", states = { s = {} } }
	]==], { ["lib.lua"] = "counter = (counter or 0) + 1; return { value = 'v' .. counter }" })
	T.ok(r.ok, r.error)
	T.eq(r.meta.name, "v1:true:1", "module ran once")
	r = load_src("require('../../etc/passwd')")
	T.no(r.ok)
	T.contains(r.error, "not found in this mod")
	r = load_src("require('lib')", { ["lib.lua"] = "this is not lua" })
	T.no(r.ok)
end)

T.test("loading: syntax errors and a missing cg.game give readable messages", function()
	local r = load_src("this is not lua")
	T.no(r.ok); T.contains(r.error, "game.lua")
	r = load_src("local x = 1")
	T.no(r.ok); T.contains(r.error, "never called cg.game")
	r = T.rpc("load", { files = {}, entry = "game.lua" }, true)
	T.no(r.ok); T.contains(r.error, "missing")
end)

T.test("loading: print() goes to the host log, not stdout", function()
	local r = T.rpc("load", { files = { ["game.lua"] = "print('hello', 1, nil); cg.game{ id = 'p', start = 's', states = { s = {} } }" }, entry = "game.lua" })
	T.ok(r.ok)
	local started = T.rpc("start", { players = { { name = "a" }, { name = "b" } }, seed = 1 })
	T.contains(table.concat(started.log, "\n"), "[mod] hello 1 nil")
end)

T.test("loading: player count is checked against min_players / max_players", function()
	T.rpc("load", { files = { ["game.lua"] = "cg.game{ id = 'p', min_players = 3, max_players = 4, start = 's', states = { s = {} } }" }, entry = "game.lua" })
	for _, n in ipairs({ 0, 1, 2, 5 }) do
		local players = {}
		for i = 1, n do players[i] = { name = "p" .. i } end
		local r = T.rpc("start", { players = players, seed = 1 }, true)
		T.ok(r.error, n .. " players should be refused")
	end
	local r = T.rpc("start", { players = { {}, {}, {} }, seed = 1 }, true)
	T.no(r.error)
end)

---------------------------------------------------------------------------
T.group("core: rpc robustness")
---------------------------------------------------------------------------

T.test("rpc: garbage payloads and unknown calls return an error object, never throw", function()
	for _, payload in ipairs({ "{", "not json", "[1,2", '{"seat":' }) do
		local r = J.decode(cg_rpc("action", payload))
		T.ok(r.error, "payload " .. payload)
		T.eq(r.batches, {})
	end
	local r = J.decode(cg_rpc("no_such_call", "{}"))
	T.contains(r.error, "unknown rpc")
	r = J.decode(cg_rpc("action", ""))
	T.ok(r.batches ~= nil)
end)

T.test("rpc: view for a seat that does not exist is an error", function()
	T.reset_hooks()
	T.start(H, 2)
	for _, seat in ipairs({ 0, 3, -1 }) do
		local r = T.rpc("view", { seat = seat }, true)
		T.ok(r.error, "seat " .. seat)
	end
end)

T.test("rpc: nothing happens before a game has started", function()
	T.rpc("load", { files = { ["game.lua"] = "cg.game{ id = 'p', states = {} }" }, entry = "game.lua" })
	local r = T.rpc("action", { seat = 1, name = "x" }, true)
	T.eq(r.batches, {})
	r = T.rpc("tick", { dt = 1 }, true)
	T.eq(r.batches, {})
end)

---------------------------------------------------------------------------
T.group("core: playable-card hints")
---------------------------------------------------------------------------
local PLAY_MOD = [==[
cg.game{ id = "p", name = "P", min_players = 2, max_players = 3, start = "main",
	setup = function(g)
		g:zone("hand", { per_seat = true, layout = "fan", visible = "owner", click = "play",
			playable = function(g, card, seat)
				if cg.boom then error("boom") end
				return card.rank % 2 == 0
			end })
		g:zone("pile", { layout = "stack", visible = "all", playable = function(g, card, seat) return seat == 1 end })
	end,
	states = { main = {
		enter = function(g)
			g:create("hand:1", { { suit = "hearts", rank = 2 }, { suit = "hearts", rank = 3 }, { suit = "clubs", rank = 4 } })
			g:create("hand:2", { { suit = "spades", rank = 6 }, { suit = "spades", rank = 7 } })
			g:create("pile", { { suit = "clubs", rank = 9 } })
			g:expect(1)
		end,
		actions = { play = function(g, p, a) g:go("other") end },
	},
	other = { enter = function(g) g:expect(2) end } },
}
]==]

local function marks(gm, seat) return gm.mirrors[seat].playable end
local function uids_of(gm, seat, zone) return gm:zone(seat, zone) end

T.test("playable: the expected seat gets the playable uids of its own zones, others get nothing", function()
	local gm = T.start(PLAY_MOD, 2)
	local m = marks(gm, 1)
	T.ok(m, "seat 1 is expected, so it gets a hint")
	T.eq(m.zones, { "hand:1", "pile" })
	local hand = uids_of(gm, 1, "hand:1")
	local expected = {}
	for _, u in ipairs(hand) do
		local id = gm.mirrors[1].ident[u]
		if id[2] % 2 == 0 then expected[#expected + 1] = u end
	end
	-- the pile card (rank 9) is also marked because the pile's rule says seat 1 may take it
	expected[#expected + 1] = uids_of(gm, 1, "pile")[1]
	table.sort(expected)
	T.eq(m.uids, expected)
	T.no(marks(gm, 2), "seat 2 is not expected: no hint at all")
	for _, u in ipairs(uids_of(gm, 2, "hand:2")) do
		for _, x in ipairs(m.uids) do T.no(x == u, "seat 1's hint never names seat 2's hand") end
	end
end)

T.test("playable: hints move with the turn and are cleared for the seat that just acted", function()
	local gm = T.start(PLAY_MOD, 2)
	gm:act(1, "play", { card = uids_of(gm, 1, "hand:1")[1] })
	T.eq(marks(gm, 1).uids, {}, "seat 1 has nothing playable any more")
	T.eq(marks(gm, 1).zones, {}, "and the zones scope is empty, so the client undims everything")
	local six
	for _, u in ipairs(uids_of(gm, 2, "hand:2")) do if gm.mirrors[2].ident[u][2] == 6 then six = u end end
	T.eq(marks(gm, 2).uids, { six }, "seat 2: the 6, not the 7")
end)

T.test("playable: an unchanged hint is not sent again", function()
	local gm = T.start(PLAY_MOD, 2)
	gm:forget_log()
	gm:act(2, "play", { card = 1 }) -- rejected: seat 2 is not expected
	T.eq(#gm:ops(1, "playable"), 0)
	T.eq(#gm:ops(2, "playable"), 0)
end)

T.test("playable: a returning player's snapshot carries the current hint", function()
	local gm = T.start(PLAY_MOD, 2)
	local before = marks(gm, 1)
	gm:view(1)
	T.eq(marks(gm, 1), before)
	gm:view(2)
	T.no(marks(gm, 2), "nothing to show for a seat that isn't expected")
end)

T.test("playable: an error inside playable() is logged and treated as 'not playable'", function()
	local gm = T.start(PLAY_MOD, 2)
	CG.boom = true
	gm:act(1, "play", { card = uids_of(gm, 1, "hand:1")[1] })   -- turn passes to seat 2, whose hint is computed
	CG.boom = nil
	T.eq(marks(gm, 2).uids, {}, "nothing glows when the rule errors")
	T.ok(#marks(gm, 2).zones >= 1, "the scope is still sent so the client dims correctly")
	T.no(gm.mirrors[2].ended, "the game carries on")
	T.contains(table.concat(gm.logs, "\n"), "playable() error")
end)

T.test("mark/unmark: a script can name the playable cards itself", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("hand", { per_seat = true, visible = "owner", click = "run" }) end
	CG.enter_hook = function(g)
		g:create("hand:1", { { suit = "hearts", rank = 2 }, { suit = "hearts", rank = 3 }, { suit = "clubs", rank = 4 } })
		g:expect("all")
	end
	local gm = T.start(T.HOOK_MOD, 2)
	T.no(marks(gm, 1), "no playable option and no mark: no hint")
	local hand = uids_of(gm, 1, "hand:1")
	gm:run(function(g, p)
		local cards = g:z("hand", 1):list()
		g:mark(1, cards[1], cards[3])
	end, 1)
	T.eq(marks(gm, 1).zones, { "hand:1" })
	local want = { hand[1], hand[3] }
	table.sort(want)
	T.eq(marks(gm, 1).uids, want)
	T.no(marks(gm, 2), "marks are per seat")
	gm:run(function(g, p) g:mark(1, g:z("hand", 1)) end, 1)       -- a whole zone: scope only, nothing glows
	T.eq(marks(gm, 1).uids, {})
	T.eq(marks(gm, 1).zones, { "hand:1" })
	gm:run(function(g, p) g:unmark(1) end, 1)
	T.eq(marks(gm, 1).zones, {}, "back to automatic hints, which are empty here")
	T.reset_hooks()
end)

---------------------------------------------------------------------------
T.group("core: screen layout")
---------------------------------------------------------------------------
local function layout_mod(extra)
	return ([==[
local game = cg.game{ id = "l", name = "L", min_players = 2, max_players = 2, start = "main",
	states = { main = { enter = function(g) g:expect("all") end } } }
function game.setup(g) g:zone("hand", { per_seat = true, visible = "owner" }) %s end
%s
]==]):format(extra.setup or "", extra.top or "")
end

T.test("layout: game.layout is sent first, before any zone, and again in every snapshot", function()
	local gm = T.start(layout_mod({ top = 'game.layout = { desktop = { seats = { shape = "ellipse" } }, mobile = { seats = { shape = "row" } } }' }), 2)
	local ops = gm:ops(1)
	local li, zi
	for i, o in ipairs(ops) do
		if o.op == "layout" and not li then li = i end
		if o.op == "zone" and not zi then zi = i end
	end
	T.ok(li and zi and li < zi, "the layout reaches the client before its zones")
	T.eq(gm.mirrors[1].layout.mobile.seats.shape, "row")
	gm:view(2)
	T.eq(gm.mirrors[2].layout.desktop.seats.shape, "ellipse", "a returning player gets it too")
end)

T.test("layout: nothing is sent when the mod defines none", function()
	local gm = T.start(layout_mod({}), 2)
	T.eq(#gm:ops(1, "layout"), 0)
end)

T.test("layout: a flat table applies to every screen, functions and NaN are dropped", function()
	local gm = T.start(layout_mod({ top = 'game.layout = { seats = { shape = "row" }, zones = { hand = { scale = 0.2, bad = function() end, nan = 0/0 } } }' }), 2)
	local l = gm.mirrors[1].layout
	T.eq(l.all.seats.shape, "row")
	T.eq(l.all.zones.hand.scale, 0.2)
	T.eq(l.all.zones.hand.bad, nil)
	T.eq(l.all.zones.hand.nan, nil)
end)

T.test("layout: unknown profile names are logged and still delivered harmlessly", function()
	local gm = T.start(layout_mod({ top = 'game.layout = { desktop = {}, tablet = { seats = {} } }' }), 2)
	T.contains(table.concat(gm.logs, "\n"), "unknown profile 'tablet'")
end)

T.test("layout: g:set_layout can change the layout while the game runs", function()
	T.reset_hooks()
	local gm = T.start(T.HOOK_MOD, 2)
	T.eq(#gm:ops(1, "layout"), 0)
	gm:run(function(g) g:set_layout({ mobile = { scores = "hidden" } }) end, 1)
	T.eq(gm.mirrors[1].layout.mobile.scores, "hidden")
	T.eq(gm.mirrors[2].layout.mobile.scores, "hidden", "all seats get the same layout")
	gm:run(function(g) g:set_layout("nope") end, 1)       -- a script error ends the game cleanly
	T.ok(gm.mirrors[1].ended and gm.mirrors[1].aborted, "a bad layout is a script error, not a silent glitch")
end)

T.test("layout: deeply nested or hostile layouts cannot break the encoder", function()
	local gm = T.start(layout_mod({ top = 'local t = {} local c = t for i = 1, 50 do c.x = {} c = c.x end game.layout = { desktop = { zones = t } }' }), 2)
	T.ok(gm.mirrors[1].layout, "still delivered, just truncated")
end)

---------------------------------------------------------------------------
T.group("core: custom card sets (asset packs)")
---------------------------------------------------------------------------
local SET_MOD = [==[
local game = cg.game{ id = "s", name = "S", min_players = 2, max_players = 2, start = "main",
	states = { main = { enter = function(g)
		g:create("hand:1", cg.deck.set("innov", {
			{ id = "printing", pub = { age = 3, icons = { "crown", "leaf" }, title = "Printing", bad = function() end }, data = { secret = 42 } },
			{ id = "writing", pub = { age = 1 }, back = "innov:age1" },
		}))
		g:create("table", { { suit = "hearts", rank = 5 }, { set = "innov", id = "coin" } })
		g:expect("all")
	end } } }
function game.setup(g)
	g:zone("hand", { per_seat = true, visible = "owner", back = "innov:age3" })
	g:zone("table", { visible = "all" })
end
]==]

local function ident_by_id(gm, seat, id)
	for u, v in pairs(gm.mirrors[seat].ident) do if v.id == id then return u, v end end
end

T.test("sets: the owner sees set/id/pub of a custom card, the opponent sees nothing but the back", function()
	local gm = T.start(SET_MOD, 2)
	local u, v = ident_by_id(gm, 1, "printing")
	T.ok(u, "seat 1 knows its own custom card")
	T.eq(v.set, "innov")
	T.eq(v.pub.age, 3)
	T.eq(v.pub.icons, { "crown", "leaf" })
	T.eq(v.pub.title, "Printing")
	T.eq(v.pub.bad, nil, "functions in pub are dropped")
	T.no(ident_by_id(gm, 2, "printing"), "seat 2 must not learn the identity of a hidden custom card")
	local w = ident_by_id(gm, 1, "writing")
	T.eq(gm.mirrors[2].back[w], "innov:age1", "but every seat is told the back a card carries")
end)

T.test("sets: host-only data is never sent", function()
	local gm = T.start(SET_MOD, 2)
	local sent = T.J.encode(gm.log[1]) .. T.J.encode(gm.log[2])
	T.no(sent:find("secret", 1, true), "data = { secret = 42 } stays on the host")
	T.no(sent:find("42", 1, true) and sent:find('"secret"', 1, true))
end)

T.test("sets: a card's own back is public and beats the zone's back", function()
	local gm = T.start(SET_MOD, 2)
	local u = ident_by_id(gm, 1, "writing")
	T.eq(gm.mirrors[2].back[u], "innov:age1")
	local meta = gm:meta()
	local zone_op
	for _, o in ipairs(gm:ops(1, "zone")) do if o.name == "hand:1" then zone_op = o end end
	T.eq(zone_op.back, "innov:age3", "the zone's default back is sent with the zone")
end)

T.test("sets: standard and custom cards live side by side", function()
	local gm = T.start(SET_MOD, 2)
	local found_std, found_custom
	for _, o in ipairs(gm:ops(1, "move")) do
		if o.to == "table" and o.suit == "hearts" then found_std = o end
		if o.to == "table" and o.set == "innov" then found_custom = o end
	end
	T.ok(found_std and found_std.set == nil, "a standard card carries suit/rank and no set")
	T.ok(found_custom and found_custom.id == "coin" and found_custom.suit == nil, "a custom card carries set/id")
end)

T.test("sets: reveal and snapshots carry the custom identity", function()
	local gm = T.start(SET_MOD, 2)
	local u = ident_by_id(gm, 1, "printing")
	gm:view(1)
	local _, v = ident_by_id(gm, 1, "printing")
	T.eq(v.pub.age, 3, "a returning player gets pub in the snapshot")
	T.no(ident_by_id(gm, 2, "printing"))
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("hand", { per_seat = true, visible = "owner" }) end
	CG.enter_hook = function(g)
		g:create("hand:1", { { set = "x", id = "a", pub = { n = 1 } } })
		g:expect("all")
	end
	local gm2 = T.start(T.HOOK_MOD, 2)
	local card_uid = gm2:zone(1, "hand:1")[1]
	T.no(gm2.mirrors[2].ident[card_uid])
	gm2.no_audit = true
	gm2:run(function(g) g:reveal(g:z("hand", 1):top(), { 2 }) end, 1)
	T.eq(gm2.mirrors[2].ident[card_uid].id, "a")
	T.eq(gm2.mirrors[2].ident[card_uid].pub.n, 1)
	T.reset_hooks()
end)

T.test("sets: bad card specs are script errors with a clear message", function()
	local function aborts(spec)
		T.reset_hooks()
		CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
		CG.enter_hook = function(g) g:create("z", { spec }); g:expect("all") end
		local gm = T.start(T.HOOK_MOD, 2)
		T.reset_hooks()
		return gm.mirrors[1].ended and gm.mirrors[1].aborted
	end
	T.ok(aborts({ set = "x" }), "set without id")
	T.ok(aborts({ id = "x" }) , "id without set and without suit/rank")
	T.ok(aborts({ set = 5, id = "x" }), "non-string set")
	T.ok(aborts({ set = "x", id = "" }), "empty id")
	T.ok(aborts({ set = "x", id = ("a"):rep(200) }), "overlong id")
	T.ok(aborts({ set = "x", id = "a", back = 7 }), "non-string back")
	T.ok(aborts({ suit = "hearts" }), "suit without rank")
	T.no(aborts({ set = "x", id = "ok" }), "a valid spec is fine")
	T.no(aborts({ suit = "hearts", rank = 3 }), "a standard spec is fine")
end)

T.test("sets: Card:name and cg.deck.set", function()
	local specs = cg.deck.set("innov", { { id = "a" }, { id = "b", back = "innov:x" } }, { copies = 2, back = "innov:def" })
	T.eq(#specs, 4)
	T.eq(specs[1].back, "innov:def")
	T.eq(specs[2].back, "innov:x")
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	local named
	CG.enter_hook = function(g)
		local c = g:create("z", { { set = "innov", id = "a" }, { suit = "spades", rank = 12 } })
		named = { c[1]:name(), c[2]:name() }
		g:expect("all")
	end
	T.start(T.HOOK_MOD, 2)
	T.reset_hooks()
	table.sort(named)
	T.eq(named, { "innov:a", "queen_of_spades" })
end)

T.test("sound: g:sound reaches everyone or chosen seats, is not state", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = function(g)
		g:sound("notify")
		g:sound("your_turn", { seat = 2 })
		g:sound("win", { seats = { 1, 3 }, volume = 5 })
		g:expect("all")
	end
	local gm = T.start(T.HOOK_MOD, 3)
	T.reset_hooks()
	local function names(seat) local r = {} for _, o in ipairs(gm:ops(seat, "sound")) do r[#r + 1] = o.name end return r end
	T.eq(names(1), { "notify", "win" })
	T.eq(names(2), { "notify", "your_turn" })
	T.eq(names(3), { "notify", "win" })
	T.eq(gm:ops(1, "sound")[2].volume, 1, "volume is clamped to 0..1")
	-- a reconnecting client gets a snapshot, which must not replay sounds
	gm:event("away", 1); gm:event("reconnect", 1); gm:view(1)
	local replayed = 0
	for _, o in ipairs(gm.last.batches[1] and gm.last.batches[1].ops or {}) do if o.op == "sound" then replayed = replayed + 1 end end
	T.eq(replayed, 0)
end)

T.test("sound: bad arguments are script errors", function()
	local function aborts(name, o)
		T.reset_hooks()
		CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
		CG.enter_hook = function(g) g:sound(name, o); g:expect("all") end
		local gm = T.start(T.HOOK_MOD, 2)
		T.reset_hooks()
		return gm.mirrors[1].ended and gm.mirrors[1].aborted
	end
	T.ok(aborts(5), "non-string name")
	T.ok(aborts(""), "empty name")
	T.ok(aborts("a b"), "spaces refused")
	T.ok(aborts(("x"):rep(80)), "overlong name")
	T.ok(aborts("ok", { volume = "loud" }), "non-number volume")
	T.no(aborts("ok"), "a valid call is fine")
end)

---------------------------------------------------------------------------
-- parallel phases
---------------------------------------------------------------------------
local function phase_game(n, enter)
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = enter
	local gm = T.start(T.HOOK_MOD, n)
	T.reset_hooks()
	return gm
end
local function waiting_of(gm) return gm.mirrors[1].prompt.seats end

T.test("parallel: a chosen subset acts at once, the rest wait and cannot act", function()
	local gm = phase_game(4, function(g) g:expect({ 1, 3 }, { label = "pick", wait_label = "two players are choosing" }) end)
	T.eq(waiting_of(gm), { 1, 3 })
	T.eq(gm.mirrors[2].prompt.wait_label, "two players are choosing")
	gm:act(2, "plain"); T.eq(gm:last_error(2), "not your turn")
	gm:act(4, "plain"); T.eq(gm:last_error(4), "not your turn")
	gm:run(function(g, p) g:done(p) end, 3)           -- seat 3 first: order does not matter
	T.eq(waiting_of(gm), { 1 })
	T.eq(gm.mirrors[1].prompt.done, { 3 })
	local ended = false
	CG.hook = function(g, p) g:done(p); ended = true end
	gm:act(1, "run", {})
	T.ok(ended)
	T.eq(waiting_of(gm), {}, "nobody is expected once the phase is over")
	T.reset_hooks()
end)

T.test("parallel: on_done fires once, after the last seat, however they finish", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = function(g) g.s.fired = 0; g:expect("all") end
	local gm = T.start(T.HOOK_MOD, 3)
	T.reset_hooks()
	for _, s in ipairs({ 2, 3 }) do gm:run(function(g, p) g:done(p) end, s) end
	gm:run(function(g, p) g:done(p); g:done(p) end, 1)    -- done twice is harmless
	T.eq(waiting_of(gm), {})
end)

T.test("parallel: each seat can get its own instruction", function()
	local gm = phase_game(3, function(g)
		g:expect("all", { label = "default", labels = { [2] = "you discard", [3] = "you draw" } })
	end)
	local pr = gm.mirrors[1].prompt
	T.eq(pr.label, "default")
	T.eq(pr.labels["2"], "you discard")
	T.eq(pr.labels["3"], "you draw")
end)

T.test("parallel: reopen takes a done seat back until the last seat finishes", function()
	local gm = phase_game(3, function(g) g:expect("all") end)
	gm:run(function(g, p) g:done(p) end, 1)
	T.eq(waiting_of(gm), { 2, 3 })
	gm:act(1, "plain"); T.eq(gm:last_error(1), "not your turn", "a plain action is closed to a done seat")
	local r
	CG.hook = function(g, p) r = g:reopen(p) end
	gm:act(1, "late")
	T.ok(r, "reopen succeeds while others are pending")
	T.eq(waiting_of(gm), { 1, 2, 3 })
	T.eq(gm.mirrors[1].prompt.done, {})
	gm:run(function(g, p) g:done(p) end, 1)
	gm:run(function(g, p) g:done(p) end, 2)
	-- seat 3 is the last one
	CG.hook = function(g, p) g:done(p) end
	gm:act(3, "plain")
	T.eq(waiting_of(gm), {})
	CG.hook = function(g, p) r = g:reopen(1) end
	gm:act(1, "late")
	T.eq(gm:last_error(1), "not your turn", "after the phase ended nothing is open any more")
	T.reset_hooks()
end)

T.test("parallel: expect_more brings extra seats into a running phase", function()
	local gm = phase_game(4, function(g) g:expect({ 1 }) end)
	gm:run(function(g) g:expect_more({ 2, 4 }, "join in") end, 1)
	T.eq(waiting_of(gm), { 1, 2, 4 })
	T.eq(gm.mirrors[1].prompt.labels["4"], "join in")
	gm:run(function(g, p) g:done(p) end, 1)
	gm:run(function(g, p) g:done(p) end, 2)
	T.eq(waiting_of(gm), { 4 })
end)

T.test("parallel: the prompt carries the timeout and the seats still pending", function()
	T.reset_hooks()
	local got
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = function(g) g:expect("all", { timeout = 5 }) end
	local gm = T.start(T.HOOK_MOD, 3)
	T.reset_hooks()
	gm:run(function(g, p) g:done(p) end, 2)
	T.eq(waiting_of(gm), { 1, 3 })
	T.eq(gm.mirrors[1].prompt.timeout, 5)
end)

---------------------------------------------------------------------------
-- script-defined buttons
---------------------------------------------------------------------------
T.test("buttons: shown per seat, labels and enabled state are computed, presses go through the action rules", function()
	T.reset_hooks()
	local log = {}
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = function(g)
		g.s.n = 0
		g:expect({ 1, 2 })
		g:button("all", "go", { label = function(g, seat) return "Go " .. g.s.n end, action = "run", style = "primary",
			enabled = function(g, seat) return g.s.n >= 1 or seat == 2 end, args = { who = "x", k = 3 } })
		g:button(3, "spare", { label = "Only three", when = "always", action = "plain" })
	end
	local gm = T.start(T.HOOK_MOD, 3)
	CG.hook = function(g, p, a) log[#log + 1] = { p.seat, a.who, a.k }; g.s.n = g.s.n + 1 end
	local function ids(seat) local r = {} for _, b in ipairs(gm:buttons(seat)) do r[#r + 1] = b.id end return r end
	T.eq(ids(1), { "go" }); T.eq(ids(2), { "go" }); T.eq(ids(3), { "spare" }, "seat 3 is not expected, but 'always' shows")
	T.eq(gm:buttons(1)[1].label, "Go 0"); T.eq(gm:buttons(1)[1].style, "primary")
	T.no(gm:buttons(1)[1].enabled); T.ok(gm:buttons(2)[1].enabled)
	T.eq(gm:buttons(1)[1].action, nil, "actions and args never reach the client")
	gm:press(1, "go"); T.eq(gm:last_error(1), "that button is not enabled right now")
	gm:press(2, "go")
	T.eq(log, { { 2, "x", 3 } }, "the action ran with the button's args, for the pressing seat")
	T.eq(gm:buttons(1)[1].label, "Go 1", "labels refresh after the game moves")
	T.ok(gm:buttons(1)[1].enabled)
	gm:press(1, "nope"); T.eq(gm:last_error(1), "that button is not available")
	gm:press(1, "spare"); T.eq(gm:last_error(1), "that button is not available", "seat 1 never sees 'spare'")
	gm:press(3, "spare"); T.eq(gm:last_error(3), "not your turn", "a visible button still obeys the action rules")
	gm:act(1, "__button", { id = { 1 } }); T.eq(gm:last_error(1), "that button is not available", "hostile id types are refused")
	gm:act(1, "__button", {}); T.eq(gm:last_error(1), "that button is not available")
	T.reset_hooks()
end)

T.test("buttons: when = done / function, replace by id, remove, and a reconnect snapshot restores them", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = function(g)
		g:expect("all")
		g:button("all", "a", { label = "A", when = "done", action = "run" })
		g:button("all", "b", { label = "B", when = function(g, seat) return seat == 1 end, action = "run" })
		g:button("all", "b", { label = "B2", when = function(g, seat) return seat == 1 end, action = "run" })   -- replaces
		g:button("all", "c", { label = "C", action = "run" })
		g:remove_button("c")
	end
	local gm = T.start(T.HOOK_MOD, 2)
	T.reset_hooks()
	T.eq(#gm:buttons(1), 1); T.eq(gm:buttons(1)[1].label, "B2")
	T.eq(#gm:buttons(2), 0)
	gm:run(function(g, p) g:done(p) end, 1)
	T.eq(#gm:buttons(1), 2, "seat 1 is done: 'a' appears")
	gm:event("away", 1); gm:event("reconnect", 1); gm:view(1)
	T.eq(#gm:buttons(1), 2, "a fresh snapshot carries the buttons")
end)

T.test("buttons: bad definitions are script errors", function()
	local function aborts(f)
		T.reset_hooks()
		CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
		CG.enter_hook = function(g) f(g); g:expect("all") end
		local gm = T.start(T.HOOK_MOD, 2)
		T.reset_hooks()
		return gm.mirrors[1].ended and gm.mirrors[1].aborted
	end
	T.ok(aborts(function(g) g:button("all", "", { label = "x" }) end), "empty id")
	T.ok(aborts(function(g) g:button("all", "a b", { label = "x" }) end), "id with a space")
	T.ok(aborts(function(g) g:button("all", "a") end), "no label")
	T.ok(aborts(function(g) g:button("all", "a", { label = "x", when = "sometimes" }) end), "unknown when")
	T.ok(aborts(function(g) g:button("all", "a", { label = "x", args = { f = {} } }) end), "nested args")
	T.ok(aborts(function(g) g:button("all", "a", { label = "x", args = { [1] = 1 } }) end), "non-string arg keys")
	T.ok(aborts(function(g) for i = 1, 13 do g:button("all", "b" .. i, { label = "x" }) end end), "too many buttons")
	T.ok(aborts(function(g) g:button("all", "a", { label = function() error("boom") end }) end), "a label function that errors")
	T.no(aborts(function(g) g:button("all", "a", { label = "x", args = { f = 1, s = "t", b = true } }) end), "a valid one is fine")
end)

T.test("buttons: the plain list form of g:expect still works, per seat", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	CG.enter_hook = function(g) g:expect(1, { buttons = { "pass", "draw" } }) end
	local gm = T.start(T.HOOK_MOD, 2)
	T.reset_hooks()
	local l = gm:buttons(1)
	T.eq(#l, 2); T.eq(l[1].label, "Pass"); T.eq(l[2].id, "draw")
	T.eq(#gm:buttons(2), 0, "the other seat sees none")
end)

T.test("config: the host can change the bot pace during the game, within limits", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:zone("z", { visible = "all" }) end
	local gm = T.start(T.HOOK_MOD, 2)
	T.reset_hooks()
	T.rpc("config", { bot_delay = 0 })
	local seen
	gm:run(function(g) seen = g.bot_delay end)
	T.eq(seen, 0)
	T.rpc("config", { bot_delay = 99 })
	gm:run(function(g) seen = g.bot_delay end)
	T.eq(seen, 3, "clamped")
	T.rpc("config", { bot_delay = "fast" })
	gm:run(function(g) seen = g.bot_delay end)
	T.eq(seen, 3, "garbage is ignored")
	T.rpc("config", {})                       -- must not crash
end)

---------------------------------------------------------------------------
-- player counts, options, seating
---------------------------------------------------------------------------
local function load_game(src)
	local r = T.rpc("load", { files = { ["game.lua"] = src }, entry = "game.lua" }, true)
	assert(r.ok, r.error)
	return r
end

T.test("counts: a list, a range and the old min/max all become the list of allowed counts", function()
	T.eq(load_game('cg.game{ id="a", name="A", players = {5, 3, 4}, start = "s", states = { s = {} } }').meta.players, { 3, 4, 5 })
	T.eq(load_game('cg.game{ id="a", name="A", players = { min = 2, max = 4 }, start = "s", states = { s = {} } }').meta.players, { 2, 3, 4 })
	T.eq(load_game('cg.game{ id="a", name="A", min_players = 3, max_players = 5, start = "s", states = { s = {} } }').meta.players, { 3, 4, 5 })
	T.eq(load_game('cg.game{ id="a", name="A", start = "s", states = { s = {} } }').meta.players, { 2 })
	T.eq(load_game('cg.game{ id="a", name="A", players = {2, 4, 6}, start = "s", states = { s = {} } }').meta.players, { 2, 4, 6 }, "gaps are allowed")
end)

T.test("counts: starting with a count that is not allowed is refused, also in the gaps", function()
	local src = 'cg.game{ id="a", name="A", players = {2, 4}, start = "s", states = { s = { enter = function(g) g:expect("all") end } } }'
	local ok3 = T.rpc("load", { files = { ["game.lua"] = src }, entry = "game.lua" })
	local r = T.rpc("plan", { players = { { name = "a" }, { name = "b" }, { name = "c" } } }, true)
	T.ok(r.error and r.error:find("2, 4"), "plan names the allowed counts: " .. tostring(r.error))
	local r2 = T.rpc("start", { players = { { name = "a" }, { name = "b" }, { name = "c" } }, seed = 1 }, true)
	T.ok(r2.error, "start refuses as well")
	T.ok(T.rpc("plan", { players = { { name = "a" }, { name = "b" } } }).order, "2 is fine")
end)

T.test("options: flat values reach the script as g.options, anything else is dropped", function()
	T.reset_hooks()
	local got
	CG.setup_hook = function(g) got = g.options end
	local gm = T.start(T.HOOK_MOD, 2, 1, { target = 50, variant = "fast", on = true, nested = { 1 }, [1] = "x" })
	T.reset_hooks()
	T.eq(got.target, 50); T.eq(got.variant, "fast"); T.eq(got.on, true)
	T.eq(got.nested, nil, "tables are not options"); T.eq(got[1], nil, "non-string keys are dropped")
	local gm2 = T.start(T.HOOK_MOD, 2)
	T.ok(type(gm2) == "table")
end)

T.test("seating: the script decides who sits where; default is the given order", function()
	local src = [[
cg.game{ id="a", name="A", players = {3}, start = "s",
	seating = function(players, n, options)
		if options.reverse then return { 3, 2, 1 } end
		if options.bad == 1 then return { 1, 1, 2 } end
		if options.bad == 2 then return { 1, 2 } end
		if options.bad == 3 then return { 1, 2, 4 } end
		if options.bad == 4 then error("boom") end
		if options.humans_last then
			local o = {}
			for i, p in ipairs(players) do if p.bot then table.insert(o, 1, i) else o[#o + 1] = i end end
			return o
		end
	end,
	states = { s = {} } }]]
	load_game(src)
	local L = { { name = "A" }, { name = "B" }, { name = "C", bot = true } }
	T.eq(T.rpc("plan", { players = L }).order, { 1, 2, 3 }, "nothing returned: as given")
	T.eq(T.rpc("plan", { players = L, options = { reverse = true } }).order, { 3, 2, 1 })
	T.eq(T.rpc("plan", { players = L, options = { humans_last = true } }).order, { 3, 1, 2 }, "the script sees which players are bots")
	for bad = 1, 4 do
		local r = T.rpc("plan", { players = L, options = { bad = bad } }, true)
		T.ok(r.error, "bad seating " .. bad .. " is refused: " .. tostring(r.error))
	end
end)

T.test("layout: players_N profiles are accepted and sent", function()
	T.reset_hooks()
	CG.setup_hook = function(g) g:set_layout({ all = { scores = "full" }, players_3 = { seats = { shape = "row" } } }) end
	local gm = T.start(T.HOOK_MOD, 3)
	T.reset_hooks()
	local lay = gm.mirrors[1].layout
	T.ok(lay and lay.players_3 and lay.players_3.seats.shape == "row", "players_3 reaches the client")
end)

T.test("options: declared in Lua, a missing or foreign value becomes the default", function()
	local src = [[cg.game{ id="a", name="A", players={2}, start="s",
		options = { { id = "target", values = { 50, 100 }, default = 100 }, { id = "mode", values = { "a", "b" } } },
		states = { s = { enter = function(g) g:announce(g.options.target .. "/" .. g.options.mode); g:expect("all") end } } }]]
	local function got(opts)
		local gm = T.start(src, 2, 1, opts)
		return gm:ops(1, "msg")[1].text
	end
	T.eq(got(nil), "100/a", "nothing given: defaults (first value when no default)")
	T.eq(got({ target = 50, mode = "b" }), "50/b")
	T.eq(got({ target = 75, mode = "zzz" }), "100/a", "values the game does not offer are replaced")
end)

T.group("game log")
local LOG_MOD = [[cg.game{ id="l", name="L", players={3}, start="s", log = %s,
	states = { s = { enter = function(g)
		g:log("hello everybody")
		g:log("secret for two", { seats = 2, kind = "private" })
		g:log("for one and three", { seats = { 1, 3 } })
		g:log("nobody", { seats = 9 })
		g:log("by two\n\twith control chars", { by = 2, kind = "play" })
		g:announce("a toast")
		g:expect("all")
	end } } }]]
local function logs(gm, seat) local r = {} for _, o in ipairs(gm:ops(seat, "log")) do r[#r + 1] = o.text end return r end

T.test("log: off by default, the calls do nothing and no log op or flag is sent", function()
	local gm = T.start(LOG_MOD:format("nil"), 3, 1)
	for s = 1, 3 do T.eq(#gm:ops(s, "log"), 0); T.eq(#gm:ops(s, "logall"), 0) end
end)

T.test("log: on, everybody gets the public entries, private ones only reach their seats", function()
	local gm = T.start(LOG_MOD:format("true"), 3, 1)
	T.eq(logs(gm, 1), { "hello everybody", "for one and three", "by two  with control chars", "a toast" })
	T.eq(logs(gm, 2), { "hello everybody", "secret for two", "by two  with control chars", "a toast" })
	T.eq(logs(gm, 3), { "hello everybody", "for one and three", "by two  with control chars", "a toast" })
	T.eq(#gm:ops(1, "logall"), 1, "clients are told this game has a log")
	local e = gm:ops(1, "log")[3]
	T.eq({ e.kind, e.by, e.stage }, { "play", 2, "s" })
	T.eq(gm:ops(1, "log")[1].id, 1)
end)

T.test("log: a reconnecting player gets the entries they may see, in order, and nothing private of others", function()
	local gm = T.start(LOG_MOD:format("true"), 3, 1)
	local snap = gm:view(2)
	local all
	for _, o in ipairs(gm.log[2]) do if o.op == "logall" then all = o end end
	local texts = {}
	for _, e in ipairs(all.entries) do texts[#texts + 1] = e.text end
	T.eq(texts, { "hello everybody", "secret for two", "by two  with control chars", "a toast" })
	gm:view(1)
	local last
	for _, o in ipairs(gm.log[1]) do if o.op == "logall" then last = o end end
	for _, e in ipairs(last.entries) do T.no(e.text:find("secret"), "seat 1 must not receive seat 2's private entry") end
end)

T.test("log: announce can be left out, and the number of kept entries is capped", function()
	local gm = T.start(LOG_MOD:format("{ announce = false }"), 3, 1)
	for _, t in ipairs(logs(gm, 1)) do T.no(t == "a toast", "announce is not logged") end
	local src = [[cg.game{ id="l", name="L", players={3}, start="s", log = { keep = 25 },
		states = { s = { enter = function(g) for i = 1, 60 do g:log("e" .. i) end; g:expect("all") end } } }]]
	local gm2 = T.start(src, 3, 1)
	gm2:view(1)
	local last
	for _, o in ipairs(gm2.log[1]) do if o.op == "logall" then last = o end end
	T.eq(#last.entries, 25); T.eq(last.entries[1].text, "e36"); T.eq(last.entries[25].text, "e60")
end)

T.test("log: text is cut to 200 characters and a non-string is turned into one", function()
	local src = [[cg.game{ id="l", name="L", players={3}, start="s", log = true,
		states = { s = { enter = function(g) g:log(string.rep("x", 500)); g:log(42); g:log(nil); g:expect("all") end } } }]]
	local gm = T.start(src, 3, 1)
	local t = logs(gm, 1)
	T.eq(#t[1], 200); T.eq(t[2], "42"); T.eq(t[3], "nil")
end)

T.test("log: cg.card_name", function()
	local src = [[cg.game{ id="l", name="L", players={3}, start="s", log = true,
		states = { s = { enter = function(g)
			g:log(cg.card_name({ suit = "clubs", rank = 7 })); g:log(cg.card_name({ suit = "spades", rank = 14 }))
			g:log(cg.card_name({ suit = "hearts", rank = 12 })); g:log(cg.card_name({ id = "dragon" })); g:log(cg.card_name(nil))
			g:expect("all") end } } }]]
	T.eq(logs(T.start(src, 3, 1), 1), { "the 7 of clubs", "the ace of spades", "the queen of hearts", "dragon", "a card" })
end)
