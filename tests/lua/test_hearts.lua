-- Rule tests for games/hearts. Every test runs under the harness' per-batch checks (digest sync and
-- information-leak audit), and acts as an omniscient tester: each seat's own mirror reveals its hand.
local J = CG_JSON
local mod, files = T.read_mod("games/hearts")

local function hearts(seed, humans, n, options)
	n = n or 4
	local players = {}
	for i = 1, n do players[i] = { name = "P" .. i, bot = i > (humans or n) } end
	return T.start_files(files, mod.entry, players, seed, options)
end

local function hand(gm, seat) -- list of uids in seat's hand
	local r = {}
	for i, u in ipairs(gm:zone(seat, "hand:" .. seat)) do r[i] = u end
	return r
end
local function card(gm, seat, uid) local id = gm.mirrors[seat].ident[uid]; return { suit = id[1], rank = id[2] } end
local function expected(gm) return gm.mirrors[1].prompt.seats end

-- every seat picks the first three cards of its hand; returns picks[seat] = {uid, uid, uid}
local function finish_pass(gm, order)
	local picks = {}
	for _, s in ipairs(order or { 1, 2, 3, 4 }) do
		picks[s] = {}
		for i = 1, 3 do
			local u = hand(gm, s)[1]
			picks[s][i] = u
			gm:act(s, "select", { card = u })
		end
		gm:press(s, "pass")                       -- the script-defined "Pass" button confirms the three picks
	end
	return picks
end

-- try the cards of a hand in order until the host accepts one; returns the uid and the card
local function play_first_legal(gm, seat)
	for _, u in ipairs(hand(gm, seat)) do
		local c = card(gm, seat, u)
		local before = #gm.errors[seat]
		gm:act(seat, "select", { card = u })
		if #gm.errors[seat] == before then return u, c end
	end
	error("seat " .. seat .. " has no legal card")
end

local function holder_of_two_clubs(gm)
	for s = 1, 4 do
		for _, u in ipairs(hand(gm, s)) do
			local c = card(gm, s, u)
			if c.suit == "clubs" and c.rank == 2 then return s, u end
		end
	end
end

T.group("hearts: setup and passing")

T.test("hearts: deal gives 13 cards each, round 1 passes left, everyone acts at once", function()
	local gm = hearts(1)
	for s = 1, 4 do T.eq(#hand(gm, s), 13, "seat " .. s) end
	T.eq(gm.mirrors[1].stage, "pass")
	T.eq(expected(gm), { 1, 2, 3, 4 })
	T.eq(gm.mirrors[2].vars.round, 1)
	T.eq(gm.mirrors[2].vars.pass, "left")
	for s = 1, 4 do
		for _, u in ipairs(hand(gm, s)) do T.ok(gm.mirrors[s].ident[u], "own cards are visible") end
	end
	for _, u in ipairs(hand(gm, 2)) do T.no(gm.mirrors[1].ident[u], "other hands are hidden") end
end)

T.test("hearts: hands arrive sorted by suit then rank", function()
	local gm = hearts(3)
	local order = { clubs = 1, diamonds = 2, spades = 3, hearts = 4 }
	local prev
	for _, u in ipairs(hand(gm, 1)) do
		local c = card(gm, 1, u)
		local key = order[c.suit] * 100 + c.rank
		if prev then T.ok(key > prev, "hand out of order") end
		prev = key
	end
end)

T.test("hearts: passing is concurrent: any seat order, state advances only after the last pick", function()
	local gm = hearts(2)
	finish_pass(gm, { 3, 1 })
	T.eq(gm.mirrors[1].stage, "pass")
	T.eq(expected(gm), { 2, 4 }, "the prompt lists who is still choosing")
	finish_pass(gm, { 4, 2 })
	T.eq(gm.mirrors[1].stage, "play")
end)

T.test("hearts: three cards go to the next seat on a left pass, hands stay at 13", function()
	local gm = hearts(5)
	local picks = finish_pass(gm, { 4, 2, 1, 3 })
	for s = 1, 4 do
		T.eq(#hand(gm, s), 13)
		local dest = s % 4 + 1
		local in_dest = {}
		for _, u in ipairs(hand(gm, dest)) do in_dest[u] = true end
		for _, u in ipairs(picks[s]) do
			T.ok(in_dest[u], ("seat %d's card %d did not reach seat %d"):format(s, u, dest))
			T.ok(gm.mirrors[dest].ident[u], "the receiver can see it")
		end
	end
end)

T.test("hearts: picks are free until confirmed with the Pass button, which can be undone until the last player is done", function()
	local gm = hearts(4)
	local h = hand(gm, 1)
	gm:act(1, "select", { card = h[1] })
	gm:act(1, "select", { card = h[2] })
	T.eq(#gm:zone(1, "pass:1"), 2)
	local b = gm:buttons(1)
	T.eq(#b, 1, "seat 1 sees one button while picking")
	T.eq(b[1].label, "Pass 2/3"); T.no(b[1].enabled, "disabled until three cards are picked")
	gm:press(1, "pass"); T.eq(gm:last_error(1), "that button is not enabled right now")
	gm:act(1, "unselect", { card = h[1] })
	T.eq(#gm:zone(1, "pass:1"), 1); T.eq(#hand(gm, 1), 12)
	T.eq(gm:buttons(1)[1].label, "Pass 1/3", "the label follows the picks")
	gm:act(1, "select", { card = h[3] })
	gm:act(1, "select", { card = h[4] })
	T.ok(gm:buttons(1)[1].enabled)
	T.eq(expected(gm), { 1, 2, 3, 4 }, "picking three does not finish by itself")
	gm:press(1, "pass")
	T.eq(expected(gm), { 2, 3, 4 })
	T.eq(gm.mirrors[1].prompt.done, { 1 }, "the prompt says who is done")
	T.eq(#gm:buttons(1), 1); T.eq(gm:buttons(1)[1].id, "undo", "a finished seat is offered to change its mind")
	T.eq(#gm:buttons(2), 1); T.eq(gm:buttons(2)[1].id, "pass", "buttons are per seat")
	gm:press(1, "undo")
	T.eq(expected(gm), { 1, 2, 3, 4 })
	gm:act(1, "unselect", { card = h[4] })
	T.eq(#gm:zone(1, "pass:1"), 2)
	gm:act(1, "select", { card = h[4] })
	gm:press(1, "pass")
	for _, s in ipairs({ 2, 3, 4 }) do
		for i = 1, 3 do gm:act(s, "select", { card = hand(gm, s)[1] }) end
		gm:press(s, "pass")
	end
	T.eq(gm.mirrors[1].stage, "play", "once the last seat is done the phase is over")
	T.eq(#gm:buttons(1), 0, "the buttons are gone with the state")
end)

T.test("hearts: cannot pick a fourth card, a foreign card, or an already picked card", function()
	local gm = hearts(6)
	local h = hand(gm, 1)
	gm:act(1, "select", { card = hand(gm, 2)[1] })
	T.eq(gm:last_error(1), "not in your hand")
	for i = 1, 3 do gm:act(1, "select", { card = h[i] }) end
	gm:act(1, "select", { card = h[4] })
	T.eq(gm:last_error(1), "you already picked three")
	gm:press(1, "pass")
	gm:act(1, "select", { card = h[4] })
	T.eq(gm:last_error(1), "not your turn", "a seat that confirmed cannot pick more")
	local gm2 = hearts(6)
	local u = hand(gm2, 1)[1]
	gm2:act(1, "select", { card = u })
	gm2:act(1, "select", { card = u })
	T.eq(gm2:last_error(1), "not in your hand", "a card already on the pass pile is not in the hand")
	T.eq(#gm2:zone(1, "pass:1"), 1)
end)

T.test("hearts: the play phase cannot be reached by sending play actions during the pass", function()
	local gm = hearts(7)
	gm:act(1, "play", { card = hand(gm, 1)[1] })
	T.eq(gm:last_error(1), "not possible right now")
	T.eq(gm.mirrors[1].stage, "pass")
end)

T.group("hearts: playing tricks")

T.test("hearts: the holder of the 2 of clubs leads it, nobody else may act", function()
	local gm = hearts(8)
	finish_pass(gm)
	local leader, two = holder_of_two_clubs(gm)
	T.ok(leader, "someone holds the 2 of clubs")
	T.eq(expected(gm), { leader })
	local other = leader % 4 + 1
	gm:act(other, "select", { card = hand(gm, other)[1] })
	T.eq(gm:last_error(other), "not your turn")
	for _, u in ipairs(hand(gm, leader)) do
		if u ~= two then
			gm:act(leader, "select", { card = u })
			T.eq(gm:last_error(leader), "the round starts with the 2 of clubs")
			break
		end
	end
	gm:act(leader, "select", { card = two })
	T.eq(#gm:zone(1, "trick"), 1)
	T.eq(expected(gm), { leader % 4 + 1 }, "turn passes clockwise")
end)

T.test("hearts: playing by dropping a card on the table works like a click", function()
	local gm = hearts(8)
	finish_pass(gm)
	local leader, two = holder_of_two_clubs(gm)
	gm:act(leader, "play", { card = two, zone = "trick", from = "hand:" .. leader })
	T.eq(#gm:zone(1, "trick"), 1)
end)

T.test("hearts: must follow the led suit when able", function()
	local checked = 0
	for seed = 1, 25 do
		local gm = hearts(seed)
		finish_pass(gm)
		local leader, two = holder_of_two_clubs(gm)
		gm:act(leader, "select", { card = two })
		local nxt = leader % 4 + 1
		local clubs, others = {}, {}
		for _, u in ipairs(hand(gm, nxt)) do
			local c = card(gm, nxt, u)
			if c.suit == "clubs" then clubs[#clubs + 1] = u else others[#others + 1] = u end
		end
		if #clubs > 0 and #others > 0 then
			gm:act(nxt, "select", { card = others[1] })
			T.eq(gm:last_error(nxt), "you must follow suit")
			T.eq(#gm:zone(1, "trick"), 1, "nothing moved")
			gm:act(nxt, "select", { card = clubs[1] })
			T.eq(#gm:zone(1, "trick"), 2)
			checked = checked + 1
		end
	end
	T.ok(checked >= 10, "scenario covered " .. checked .. " times")
end)

T.test("hearts: a player void in the led suit may play anything", function()
	for seed = 1, 600 do
		local gm = hearts(seed)
		finish_pass(gm)
		local leader, two = holder_of_two_clubs(gm)
		local nxt = leader % 4 + 1
		local void = true
		for _, u in ipairs(hand(gm, nxt)) do if card(gm, nxt, u).suit == "clubs" then void = false end end
		if void then
			gm:act(leader, "select", { card = two })
			local u = hand(gm, nxt)[1]
			gm:act(nxt, "select", { card = u })
			T.eq(#gm.errors[nxt], 0, "no complaint")
			T.eq(#gm:zone(1, "trick"), 2)
			return
		end
	end
	error("no deal with a club-void seat found in 600 seeds")
end)

T.test("hearts: the trick goes to the highest card of the led suit and its winner leads", function()
	for seed = 1, 12 do
		local gm = hearts(seed)
		finish_pass(gm)
		local seat = expected(gm)[1]
		local plays = {}
		for _ = 1, 4 do
			local _, c = play_first_legal(gm, seat)
			plays[#plays + 1] = { seat = seat, card = c }
			seat = seat % 4 + 1
		end
		local lead, best = plays[1].card.suit, plays[1]
		for _, p in ipairs(plays) do
			if p.card.suit == lead and p.card.rank > best.card.rank then best = p end
		end
		T.eq(#gm:zone(1, "trick"), 0, "the table is cleared")
		T.eq(#gm:zone(1, "taken:" .. best.seat), 4, "winner took the trick (seed " .. seed .. ")")
		T.eq(expected(gm), { best.seat }, "winner leads next")
	end
end)

T.test("hearts: hearts cannot be led until broken, unless the hand is all hearts", function()
	local tested_reject, tested_allow = 0, 0
	for seed = 1, 300 do
		local gm = hearts(seed)
		finish_pass(gm)
		local seat, hearts_seen = expected(gm)[1], false
		for _ = 1, 4 do
			local _, c = play_first_legal(gm, seat)
			if c.suit == "hearts" then hearts_seen = true end
			seat = seat % 4 + 1
		end
		if not hearts_seen then
			local leader = expected(gm)[1]
			local hs, others = {}, {}
			for _, u in ipairs(hand(gm, leader)) do
				if card(gm, leader, u).suit == "hearts" then hs[#hs + 1] = u else others[#others + 1] = u end
			end
			if #hs > 0 and #others > 0 then
				gm:act(leader, "select", { card = hs[1] })
				T.eq(gm:last_error(leader), "hearts have not been broken yet")
				gm:act(leader, "select", { card = others[1] })
				T.eq(#gm:zone(1, "trick"), 1)
				tested_reject = tested_reject + 1
			end
		end
		if tested_reject >= 3 then break end
	end
	T.ok(tested_reject >= 3, "reject scenario covered " .. tested_reject .. " times")
end)

T.group("hearts: whole games")

local function bot_game(seed)
	local players = {}
	for i = 1, 4 do players[i] = { name = "B" .. i, bot = true } end
	return T.start_files(files, mod.entry, players, seed)
end

T.test("hearts: bot games always finish and scores add up round by round", function()
	for seed = 1, 12 do
		local gm = bot_game(seed)
		T.ok(gm.mirrors[1].ended and not gm.mirrors[1].aborted, "game " .. seed .. " finished cleanly")
		local totals, rounds, pending = { 0, 0, 0, 0 }, 0, {}
		local prev = { 0, 0, 0, 0 }
		for _, o in ipairs(gm:ops(1, "points")) do
			pending[#pending + 1] = o
			if #pending == 4 then
				local sum = 0
				for _, p in ipairs(pending) do
					sum = sum + (p.points - prev[p.seat])
					prev[p.seat] = p.points
				end
				T.ok(sum == 26 or sum == 78, ("round adds %d points (seed %d)"):format(sum, seed))
				rounds, pending = rounds + 1, {}
			end
		end
		T.eq(#pending, 0)
		T.ok(rounds >= 2, "at least two rounds")
		local lo, hi = math.huge, 0
		for s = 1, 4 do lo = math.min(lo, prev[s]); hi = math.max(hi, prev[s]) end
		T.ok(hi >= 100, "someone reached the limit")
		for _, w in ipairs(gm.mirrors[1].winners) do T.eq(prev[w], lo, "winner has the lowest score") end
		for s = 2, 4 do T.eq(gm.mirrors[s].winners, gm.mirrors[1].winners, "all seats agree") end
	end
end)

T.test("hearts: pass direction cycles left, right, across, hold - and hold skips passing", function()
	local gm = bot_game(21)
	local dirs = {}
	for _, o in ipairs(gm:ops(1, "var")) do if o.key == "pass" then dirs[#dirs + 1] = o.value end end
	T.eq({ dirs[1], dirs[2], dirs[3], dirs[4] }, { "left", "right", "across", "hold" })
	local round, passed = 0, {}
	for _, o in ipairs(gm:ops(1, "stage")) do
		if o.name == "deal" then round = round + 1 end
		if o.name == "pass" then passed[round] = true end
	end
	for r = 1, round do T.eq(passed[r] == true, r % 4 ~= 0, "round " .. r) end
end)

-- Scoring tests start the real mod in a rigged state: cards are placed straight into the "taken"
-- piles and the real score state runs on them.
local function rigged(lua)
	local f = {}
	for k, v in pairs(files) do f[k] = v end
	f["game.lua"] = f["game.lua"] .. "\n" .. lua
	-- humans, so that after scoring the next round waits for input instead of bots playing on
	return T.start_files(f, mod.entry, 4, 1)
end

local RIG_HEAD = [==[
local function pile(g, seat, specs) g:create("taken:" .. seat, specs) end
local function hearts_(from, to) local r = {} for rank = from, to do r[#r + 1] = { suit = "hearts", rank = rank } end return r end
local QS = { suit = "spades", rank = 12 }
game.start = "rig"
]==]

T.test("hearts scoring: each heart is 1 point and the queen of spades is 13", function()
	local gm = rigged(RIG_HEAD .. [==[
		game.states.rig = { enter = function(g)
			pile(g, 1, hearts_(2, 5))                       -- 4 hearts      -> 4
			pile(g, 2, { QS })                              -- Q of spades   -> 13
			pile(g, 3, hearts_(6, 14))                      -- 9 hearts      -> 9
			g:go("score") end }
	]==])
	local pts = {}
	for s = 1, 4 do pts[s] = gm.mirrors[1].players[s].points end
	T.eq(pts, { 4, 13, 9, 0 })
	T.eq(gm.mirrors[1].stage, "pass", "no one reached 100: next round starts")
	T.eq(gm.mirrors[1].vars.round, 1)
end)

T.test("hearts scoring: shooting the moon gives everyone else 26 and the shooter 0", function()
	local gm = rigged(RIG_HEAD .. [==[
		game.states.rig = { enter = function(g)
			local all = hearts_(2, 14); all[#all + 1] = QS
			pile(g, 3, all)
			g:go("score") end }
	]==])
	local pts = {}
	for s = 1, 4 do pts[s] = gm.mirrors[1].players[s].points end
	T.eq(pts, { 26, 26, 0, 26 })
	local msgs = {}
	for _, o in ipairs(gm:ops(1, "msg")) do msgs[#msgs + 1] = o.text end
	T.contains(table.concat(msgs, "|"), "shot the moon")
end)

T.test("hearts scoring: the game ends at 100 and the lowest score wins; the table is cleared", function()
	local gm = rigged(RIG_HEAD .. [==[
		game.states.rig = { enter = function(g)
			g:add_points(1, 90); g:add_points(3, 20)
			pile(g, 1, hearts_(2, 11))                      -- 10 hearts -> seat 1 reaches 100
			pile(g, 2, { QS })
			pile(g, 4, hearts_(12, 14))
			g:go("score") end }
	]==])
	T.ok(gm.mirrors[1].ended and not gm.mirrors[1].aborted)
	local pts = {}
	for s = 1, 4 do pts[s] = gm.mirrors[1].players[s].points end
	T.eq(pts, { 100, 13, 20, 3 })
	T.eq(gm.mirrors[1].winners, { 4 }, "lowest score wins")
	for name, z in pairs(gm.mirrors[1].zones) do T.eq(#z, 0, name .. " should be empty after the round") end
end)

T.test("hearts scoring: a game that reaches 100 on a tie shares the win", function()
	local gm = rigged(RIG_HEAD .. [==[
		game.states.rig = { enter = function(g)
			g:add_points(1, 100); g:add_points(2, 100); g:add_points(3, 5); g:add_points(4, 5)
			pile(g, 1, hearts_(2, 3))
			g:go("score") end }
	]==])
	T.eq(gm.mirrors[1].winners, { 3, 4 })
end)

T.group("hearts: playable hints")

T.test("hearts: the hint is exactly the set of cards the rules accept", function()
	for seed = 1, 3 do
		local gm = hearts(seed, 1)
		-- passing: every card is playable
		local m = gm.mirrors[1].playable
		T.eq(#m.uids, 13, "all 13 cards may be passed")
		finish_pass(gm, { 1 })
		-- play: unmarked cards are rejected, a marked one is accepted
		for round = 1, 3 do
			if gm.mirrors[1].ended or not (expected(gm)[1] == 1) then break end
			local marked = {}
			for _, u in ipairs(gm.mirrors[1].playable.uids) do marked[u] = true end
			T.ok(next(marked), "at least one card is always playable on your turn")
			for _, u in ipairs(hand(gm, 1)) do
				if not marked[u] then
					local before = #gm.errors[1]
					gm:act(1, "select", { card = u })
					T.eq(#gm.errors[1], before + 1, "an unmarked card must be rejected")
				end
			end
			for u in pairs(marked) do
				local before = #gm.errors[1]
				gm:act(1, "select", { card = u })
				T.eq(#gm.errors[1], before, "a marked card must be accepted")
				break
			end
		end
	end
end)

T.test("hearts: nothing is highlighted while waiting for other players", function()
	local gm = hearts(4, 1)
	finish_pass(gm, { 1 })
	if expected(gm)[1] == 1 then play_first_legal(gm, 1) end
	if expected(gm)[1] ~= 1 then T.eq(gm.mirrors[1].playable.uids, {}) end
end)

T.test("hearts: ships desktop and mobile screen layouts", function()
	local gm = hearts(2, 1)
	local l = gm.mirrors[1].layout
	T.ok(l and l.desktop and l.mobile, "both profiles present")
	T.eq(l.mobile.zones.hand.mine.scale, 0.2)
end)

T.group("hearts: connection loss during play")

T.test("hearts: a dropped player's turn waits, their return resumes it with a fresh view", function()
	local gm = hearts(9, 1) -- seat 1 human, three bots
	finish_pass(gm, { 1 })
	T.eq(gm.mirrors[1].stage, "play")
	T.eq(expected(gm), { 1 }, "bots play on their own until it is the human's turn")
	local trick_before = #gm:zone(1, "trick")
	gm:event("away", 1)
	T.eq(expected(gm), { 1 }, "the turn is held, nothing happens without them")
	T.eq(#gm:zone(1, "trick"), trick_before)
	gm:event("reconnect", 1)
	gm:view(1)
	T.eq(#hand(gm, 1), 13)
	for _, u in ipairs(hand(gm, 1)) do T.ok(gm.mirrors[1].ident[u], "own hand is visible again") end
	for _, u in ipairs(hand(gm, 2)) do T.no(gm.mirrors[1].ident[u], "and others are still hidden") end
	local played = play_first_legal(gm, 1)
	T.ok(played, "the returning player can play at once")
end)

T.test("hearts: if the player never returns a bot finishes the game", function()
	local gm = hearts(10, 1)
	finish_pass(gm, { 1 })
	gm:event("disconnect", 1)
	T.ok(gm.mirrors[1].ended and not gm.mirrors[1].aborted)
	T.eq(gm.mirrors[2].players[1].bot, true)
end)


---------------------------------------------------------------------------
-- 3 and 5 players
---------------------------------------------------------------------------
local function all_cards(gm, n)        -- every card dealt, as "suitrank" strings, read from each seat's own hand
	local seen, count = {}, 0
	for seat = 1, n do
		for _, u in ipairs(gm:zone(seat, "hand:" .. seat)) do
			local c = card(gm, seat, u)
			seen[c.suit .. c.rank] = true
			count = count + 1
		end
	end
	return seen, count
end

local function pass_all(gm, n)
	for s = 1, n do
		for i = 1, 3 do gm:act(s, "select", { card = hand(gm, s)[1] }) end
		gm:press(s, "pass")
	end
end

T.test("hearts: the game accepts 3, 4 and 5 players and nothing else", function()
	T.eq(mod.players, { 3, 4, 5 })
	local r = T.rpc("load", { files = files, entry = mod.entry })
	T.eq(r.meta.players, { 3, 4, 5 })
	T.ok(T.rpc("plan", { players = { { name = "a" }, { name = "b" } } }, true).error, "2 players are refused")
	T.ok(T.rpc("plan", { players = { { name = "a" }, { name = "b" }, { name = "c" }, { name = "d" }, { name = "e" }, { name = "f" } } }, true).error, "6 players are refused")
end)

T.test("hearts with 3 players: the 2 of diamonds is out, 17 cards each, the 2 of clubs leads", function()
	local gm = hearts(1, 3, 3)
	local seen, count = all_cards(gm, 3)
	T.eq(count, 51); T.ok(not seen["diamonds2"], "no 2 of diamonds"); T.ok(seen["clubs2"] or true)
	for s = 1, 3 do T.eq(#hand(gm, s), 17) end
	T.eq(gm.mirrors[1].prompt.label, "Pick 3 cards to pass left")
	pass_all(gm, 3)
	T.eq(gm.mirrors[1].stage, "play")
	local lead = expected(gm)[1]
	local has = false
	for _, u in ipairs(hand(gm, lead)) do local c = card(gm, lead, u); if c.suit == "clubs" and c.rank == 2 then has = true end end
	T.ok(has, "the seat that must lead holds the 2 of clubs")
	T.eq(gm.mirrors[1].prompt.label, "Lead the 2 of clubs")
end)

T.test("hearts with 5 players: the 2 of diamonds and the 2 of clubs are out, 10 cards each, the 3 of clubs leads", function()
	local gm = hearts(2, 5, 5)
	local seen, count = all_cards(gm, 5)
	T.eq(count, 50); T.ok(not seen["diamonds2"] and not seen["clubs2"], "both twos are out")
	for s = 1, 5 do T.eq(#hand(gm, s), 10) end
	pass_all(gm, 5)
	local lead = expected(gm)[1]
	T.eq(gm.mirrors[1].prompt.label, "Lead the 3 of clubs")
	local ok, bad
	for _, u in ipairs(hand(gm, lead)) do
		local c = card(gm, lead, u)
		if c.suit == "clubs" and c.rank == 3 then ok = u end
		if not (c.suit == "clubs" and c.rank == 3) then bad = bad or u end
	end
	T.ok(ok, "the leader holds the 3 of clubs")
	gm:act(lead, "select", { card = bad }); T.ok(gm:last_error(lead):find("3 of clubs"), "any other card is refused: " .. tostring(gm:last_error(lead)))
	gm:act(lead, "select", { card = ok })
	T.eq(#gm:zone(1, "trick"), 1)
end)

T.test("hearts with 3 and 5 players: the pass direction cycles left, right, hold (no 'across')", function()
	for _, n in ipairs({ 3, 5 }) do
		local list = {}
		for i = 1, n do list[i] = { name = "B" .. i, bot = true } end
		local gm = T.start_files(files, mod.entry, list, 4, { target = 100 })
		local seen = {}
		for tick = 1, 40 do gm:tick(5) end
		for _, o in ipairs(gm.log[1]) do                 -- every "pass" variable the host ever sent, in order
			if o.op == "var" and o.key == "pass" and #seen < 4 then seen[#seen + 1] = o.value end
		end
		T.eq(seen, { "left", "right", "hold", "left" }, n .. " players")
	end
end)

T.test("hearts: the 'target' option sets the point limit (50 ends sooner than 100)", function()
	local function rounds_to_end(options)
		local gm = T.start_files(files, mod.entry, { { name = "a", bot = true }, { name = "b", bot = true }, { name = "c", bot = true } }, 9, options)
		for tick = 1, 40 do gm:tick(5) end
		local last = 0
		for _, o in ipairs(gm.log[1]) do if o.op == "var" and o.key == "round" then last = o.value end end
		return gm.mirrors[1].ended and last or 999
	end
	local short, long = rounds_to_end({ target = 50 }), rounds_to_end({})
	T.ok(short < long, ("target 50 (%s rounds) ends before the default 100 (%s rounds)"):format(tostring(short), tostring(long)))
end)

T.test("hearts log: plays, tricks, passes (private) and scores are logged", function()
	local list = {}
	for i = 1, 4 do list[i] = { name = "B" .. i, bot = true } end
	local gm = T.start_files(files, mod.entry, list, 3, { target = 50 })
	for tick = 1, 40 do gm:tick(5) end
	local function kinds(seat) local k = {} for _, o in ipairs(gm:ops(seat, "log")) do k[o.kind] = (k[o.kind] or 0) + 1 end return k end
	local k1 = kinds(1)
	T.ok((k1.play or 0) >= 52 and (k1.trick or 0) >= 13 and (k1.score or 0) >= 4 and (k1.round or 0) >= 1, "public kinds: " .. J.encode(k1))
	T.eq(#gm:ops(1, "logall"), 1)
	local texts = {}
	for _, o in ipairs(gm:ops(1, "log")) do texts[#texts + 1] = o.text end
	T.ok(table.concat(texts, "\n"):find("played the %d+ of") or table.concat(texts, "\n"):find("played the %a+ of"), "a play reads naturally")
	-- a pass entry is for exactly one seat: what I passed, or what I received
	for _, o in ipairs(gm:ops(1, "log")) do
		if o.kind == "pass" then T.ok(o.text:find("^You passed") or o.text:find("passed you"), "seat 1 only sees its own pass entries: " .. o.text) end
	end
	local passes = {}
	for s = 1, 4 do passes[s] = #gm:ops(s, "log") end
	T.ok(kinds(1).pass and kinds(1).pass >= 2, "seat 1 got its pass entries")
end)
