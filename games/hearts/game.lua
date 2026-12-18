-- Hearts for 3, 4 or 5 players: a complete trick-taking game in ~150 lines of the cg API.
--   * 3 players: the 2 of diamonds is removed (17 cards each); 5 players: the 2 of diamonds and 2 of clubs are removed (10 each)
--   * the round starts with the lowest club; with 3 and 5 players "across" does not exist, so the fourth round is "hold"
--   * option "target" (mod.json): play to 50 or 100 points, read as g.options.target
--   * pass phase: every seat acts at the same time (g:expect("all") + g:done)
--   * play phase: strictly turn-based (g:expect(next_seat))
--   * cards are private to their owner until played (zone visible = "owner")
local game = cg.game{
	id = "hearts", name = "Hearts",
	players = { 3, 4, 5 },
	options = { { id = "target", values = { 50, 100 }, default = 100 } },
	log = true,                                    -- players can open a log of the game (Log button, game menu)
	start = "deal",
}

local DIRECTIONS = { [4] = { "left", "right", "across", "hold" }, other = { "left", "right", "hold" } }
-- cards taken out so the deck divides evenly: { suit, rank }
local REMOVED = { [3] = { { "diamonds", 2 } }, [5] = { { "diamonds", 2 }, { "clubs", 2 } } }
local PASS_STEP = { left = 1, right = -1, across = 2 }

local function card_points(c)
	if c.suit == "hearts" then return 1 end
	if c.suit == "spades" and c.rank == 12 then return 13 end
	return 0
end

local legal   -- defined below

-- How the table is drawn. Pure data, evaluated by each client for its own screen (see games/README.md).
game.layout = {
	desktop = { opponents = { show = { "name", "points", "count" } } },
	mobile = {            -- phones: opponents become chips along the top, my hand is bigger, the trick sits higher
		zones = {
			hand  = { mine = { scale = 0.2 } },
			pass  = { mine = { anchor = { r = 0.72 } } },
			trick = { anchor = { x = 0.5, y = 0.42 }, scale = 0.14 },
		},
	},
}

function game.setup(g)
	g.s.limit = g.options.target or 100
	g.s.round = 0                               -- g.s is private scratch space (never synced)
	g:zone("stock", { layout = "stack", visible = "none", anchor = "center" })
	g:zone("hand",  { per_seat = true, layout = "fan", visible = "owner", click = "select",
	                  sort = cg.sort.by_suit_rank(),
	                  -- glow the cards this player may play right now, dim the rest
	                  playable = function(g, card, seat)
	                  	if g.state == "pass" then return g:z("pass", seat):count() < 3 end
	                  	if g.state == "play" then return (legal(g, seat, card)) end
	                  	return false
	                  end })
	g:zone("pass",  { per_seat = true, layout = "row", visible = "owner", click = "unselect", anchor = "inner" })
	g:zone("trick", { layout = "around", visible = "all", anchor = "center", drop = "select" })
	g:zone("taken", { per_seat = true, layout = "stack", visible = "none", anchor = "side" })
end

-- may `seat` play `card` right now?
legal = function(g, seat, card)
	local hand = g:z("hand", seat):list()
	local lead = g.s.plays[1] and g.s.plays[1].card.suit
	if g.s.tricks_played == 0 and not lead then
		return card.suit == "clubs" and card.rank == g.s.lowest_club, "the round starts with the " .. g.s.lowest_club .. " of clubs"
	end
	if lead then
		for _, c in ipairs(cg.trick.legal(hand, lead)) do
			if c == card then return true end
		end
		return false, "you must follow suit"
	end
	if card.suit == "hearts" and not g.s.hearts_broken then
		for _, c in ipairs(hand) do
			if c.suit ~= "hearts" then return false, "hearts have not been broken yet" end
		end
	end
	return true
end

local function play_card(g, p, a)
	local c = a.card
	if not g:owns(p.seat, c) or c.zone ~= g:z("hand", p.seat) then return false, "not in your hand" end
	local ok, why = legal(g, p.seat, c)
	if not ok then return false, why end

	g:move(c, "trick", { by = p.seat })
	g:log(("%s played %s"):format(g.players[p.seat].name, cg.card_name(c)), { kind = "play", by = p.seat })
	g.s.plays[#g.s.plays + 1] = { seat = p.seat, card = c }
	if c.suit == "hearts" then g.s.hearts_broken = true end

	if #g.s.plays < g.n then
		g:expect(g:next_seat(p.seat))
		return
	end

	-- trick complete: nobody acts while it is cleared
	g:expect({})
	g:pause(1.0)
	local winner = cg.trick.winner(g.s.plays)
	local pts = 0
	for _, pl in ipairs(g.s.plays) do pts = pts + card_points(pl.card) end
	g:log(("%s took the trick%s"):format(g.players[winner].name, pts > 0 and (" (%d point%s)"):format(pts, pts == 1 and "" or "s") or ""), { kind = "trick", by = winner })
	for _, pl in ipairs(g.s.plays) do g:move(pl.card, g:z("taken", winner), { delay = 0.1 }) end
	g.s.plays, g.s.tricks_played = {}, g.s.tricks_played + 1
	if g:z("hand", winner):count() == 0 then
		g:go("score")
	else
		g:expect(winner)
	end
end

game.states.deal = {
	label = "Dealing",
	enter = function(g)
		g.s.round = g.s.round + 1
		local dirs = DIRECTIONS[g.n] or DIRECTIONS.other
		g.s.dir = dirs[(g.s.round - 1) % #dirs + 1]
		g:set("round", g.s.round)
		g:set("pass", g.s.dir)
		g:log(("Round %d: %s"):format(g.s.round, g.s.dir == "hold" and "no passing" or ("pass " .. g.s.dir)), { kind = "round" })
		local deck, gone = {}, {}
		for _, r in ipairs(REMOVED[g.n] or {}) do gone[r[1] .. r[2]] = true end
		for _, c in ipairs(cg.deck.standard()) do
			if not gone[c.suit .. c.rank] then deck[#deck + 1] = c end
		end
		g.s.lowest_club = gone["clubs2"] and 3 or 2
		g:create("stock", deck)
		g:shuffle("stock")
		g:deal("stock", "hand", math.floor(#deck / g.n), { delay = 0.04 })
		g:go(g.s.dir == "hold" and "play" or "pass")
	end,
}

game.states.pass = {
	label = "Pass three cards",
	enter = function(g)
		g:expect("all", { label = "Pick 3 cards to pass " .. g.s.dir, wait_label = "Everyone is choosing cards to pass" })
		-- script-defined buttons, one set per seat: "Pass (n/3)" is enabled with three picks, finished seats get "Change cards"
		g:button("all", "pass", { action = "confirm", style = "primary",
			label = function(g, seat) return ("Pass %d/3"):format(g:z("pass", seat):count()) end,
			enabled = function(g, seat) return g:z("pass", seat):count() == 3 end })
		g:button("all", "undo", { action = "undo", when = "done", label = "Change my cards" })
	end,
	actions = {
		select = function(g, p, a)
			local c, pz = a.card, g:z("pass", p.seat)
			if c.zone ~= g:z("hand", p.seat) then return false, "not in your hand" end
			if pz:count() >= 3 then return false, "you already picked three" end
			g:move(c, pz, { by = p.seat })
		end,
		unselect = function(g, p, a)
			if a.card.zone ~= g:z("pass", p.seat) then return false, "not a picked card" end
			g:move(a.card, g:z("hand", p.seat), { by = p.seat })
		end,
		confirm = function(g, p)
			if g:z("pass", p.seat):count() ~= 3 then return false, "pick three cards first" end
			g:done(p.seat)                                 -- this seat is finished; others carry on
		end,
		-- a finished seat may still change its mind until the last player is done
		undo = { after_done = true, run = function(g, p) g:reopen(p.seat) end },
	},
	on_done = function(g)                                  -- everyone has picked
		for seat = 1, g.n do
			local dest = g:next_seat(seat, PASS_STEP[g.s.dir])
			local names = {}
			for _, c in ipairs(g:z("pass", seat):list()) do
				names[#names + 1] = cg.card_name(c)
				g:move(c, g:z("hand", dest), { delay = 0.1 })
			end
			-- what you passed and what you got is for you alone
			g:log(("You passed %s to %s"):format(table.concat(names, ", "), g.players[dest].name), { kind = "pass", seats = seat })
			g:log(("%s passed you %s"):format(g.players[seat].name, table.concat(names, ", ")), { kind = "pass", seats = dest })
		end
		g:go("play")
	end,
}

game.states.play = {
	label = "Play",
	enter = function(g)
		g.s.plays, g.s.tricks_played, g.s.hearts_broken = {}, 0, false
		for seat = 1, g.n do
			for _, c in ipairs(g:z("hand", seat).cards) do
				if c.suit == "clubs" and c.rank == g.s.lowest_club then
					g:expect(seat, { label = "Lead the " .. g.s.lowest_club .. " of clubs" })
				end
			end
		end
	end,
	actions = { select = play_card, play = play_card },
}

game.states.score = {
	label = "Scoring",
	enter = function(g)
		local round, moon = {}, nil
		for seat = 1, g.n do
			round[seat] = 0
			for _, c in ipairs(g:z("taken", seat).cards) do round[seat] = round[seat] + card_points(c) end
			if round[seat] == 26 then moon = seat end
		end
		for seat = 1, g.n do
			g:add_points(seat, moon and (seat == moon and 0 or 26) or round[seat])
			g:log(("%s: %+d (total %d)"):format(g.players[seat].name, moon and (seat == moon and 0 or 26) or round[seat], g.players[seat].points), { kind = "score", by = seat })
		end
		g:announce(moon and (g.players[moon].name .. " shot the moon!") or "Round over")
		g:pause(2)
		g:destroy_all()
		for seat = 1, g.n do
			if g.players[seat].points >= g.s.limit then
				return g:end_game({ lowest = true, text = "Lowest score wins" })
			end
		end
		g:go("deal")
	end,
}

-- optional: lets the host fill empty seats / replace leavers with bots
function game.bot(g, seat)
	local hand = g:z("hand", seat):list()
	if g.state == "pass" then
		if g:z("pass", seat):count() == 3 then return "confirm", {} end
		return "select", { card = hand[g:rand(#hand)] }
	elseif g.state == "play" then
		local options = {}
		for _, c in ipairs(hand) do if legal(g, seat, c) then options[#options + 1] = c end end
		return "select", { card = options[g:rand(#options)] }
	end
end
