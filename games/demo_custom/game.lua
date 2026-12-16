-- Creature Duel: a tiny game that shows custom cards, tokens and a board from an asset pack (pack.json here).
-- Everyone plays one creature per round; the strongest wins a gem (a tie wins nothing). 5 rounds.
local game = cg.game{ id = "demo_custom", name = "Creature Duel", min_players = 2, max_players = 4, start = "deal" }

local ELEMENTS = { "fire", "water", "earth", "air", "light", "shadow" }
local TITLES = { fire = "Ember", water = "Tide", earth = "Stone", air = "Gale", light = "Dawn", shadow = "Dusk" }
local ROUNDS = 5

local function creatures()
	local list = {}
	for _, e in ipairs(ELEMENTS) do
		for power = 1, 4 do
			list[#list + 1] = { id = e .. "_" .. power, pub = { title = TITLES[e] .. " " .. power, power = power, element = e } }
		end
	end
	return cg.deck.set("creatures", list, { back = "creatures:main" })   -- set "creatures" of the pack demo-creatures
end

game.layout = {
	all = {
		board = { image = "arena", fit = "cover" },                    -- from the pack; a tall variant is used on phones
		zones = {
			deck  = { anchor = "board:deck", scale = 0.13 },           -- named spots of the board image
			arena = { anchor = "board:arena", scale = 0.16 },
			score = { scale = 0.09 },
		},
	},
	mobile = { zones = { hand = { mine = { scale = 0.2 } } } },
}

function game.setup(g)
	g:zone("deck", { layout = "stack", visible = "none" })
	g:zone("hand", { per_seat = true, layout = "fan", visible = "owner", click = "select",
		back = "creatures:main",
		playable = function(g, card, seat) return g.state == "play" end })
	g:zone("arena", { layout = "around", visible = "all" })
	g:zone("score", { per_seat = true, layout = "row", visible = "all", anchor = "side" })
end

game.states.deal = {
	label = "Dealing",
	enter = function(g)
		g.s.round = 0
		g:create("deck", creatures())
		g:deal("deck", "hand", ROUNDS, { delay = 0.05 })
		g:go("play")
	end,
}

local function resolve(g)
	g:pause(1.0)
	local best, winner, tie = -1, nil, false
	for _, c in ipairs(g:z("arena"):list()) do
		local power = c.pub and c.pub.power or 0
		if power > best then best, winner, tie = power, c.slot, false
		elseif power == best then tie = true end
	end
	if winner and not tie then
		g:create(g:z("score", winner), { { set = "tokens", id = "gem" } })
		g:sound("gem")                                  -- a sound from this game's own pack
		g:sound("win", { seat = winner })               -- one of the built-in sounds, only for the winner
		g:add_points(winner, 1)
		g:announce(g.players[winner].name .. " wins the round")
	else
		g:announce("Tie: nobody scores")
	end
	g:destroy(g:z("arena"))
	g.s.round = g.s.round + 1
	if g.s.round >= ROUNDS then
		g:end_game{ winners = g:winners(), text = "Most gems wins" }
	else
		g:go("play")
	end
end

game.states.play = {
	label = "Play a creature",
	enter = function(g) g:expect("all") end,
	on_done = resolve,
	actions = {
		select = function(g, p, a)
			local c = a.card
			if not g:owns(p.seat, c) or c.zone ~= g:z("hand", p.seat) then return false, "not in your hand" end
			g:move(c, "arena", { by = p.seat })
			g:sound("card")
			g:done(p.seat)
		end,
	},
}

function game.bot(g, seat)
	local hand = g:z("hand", seat):list()
	return "select", { card = hand[g:rand(#hand)] }
end
