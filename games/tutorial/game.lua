-- High Card: the smallest complete game. Everybody draws one card AT THE SAME TIME; the highest card scores a point.
-- First to g.options.target points wins. Read games/GETTING_STARTED.md next to this file.

-- 1. Identity and rules of the table. `players` must match mod.json (the menu reads mod.json, Lua has the last word).
local game = cg.game{ id = "tutorial", name = "High Card", players = { 2, 3, 4, 5, 6 }, start = "deal",
	options = { { id = "target", values = { 3, 5 }, default = 3 } } }   -- chosen in the lobby, read as g.options.target

-- 2. setup runs once: declare the places cards can be (zones).
function game.setup(g)
	g:zone("deck", { layout = "stack", visible = "none" })               -- nobody sees the cards in the deck
	g:zone("table", { per_seat = true, layout = "row", visible = "all" })   -- one zone per player, everybody sees it
end

-- 3. A game is a set of states. Each has an `enter` function and `actions` players may call.
game.states.deal = {
	enter = function(g)
		g:create("deck", cg.deck.standard())    -- 52 cards
		g:shuffle("deck")
		g:go("draw")                              -- move on to the next state
	end,
}

local function round_result(g)
	local best, winner, tie = 0, nil, false
	for seat = 1, g.n do
		local card = g:z("table", seat):top()
		if card.rank > best then best, winner, tie = card.rank, seat, false
		elseif card.rank == best then tie = true end
	end
	g:pause(1.5)                                   -- let everybody look at the cards
	if winner and not tie then
		g:add_points(winner, 1)
		g:sound("win", { seat = winner })          -- a built-in sound, only for the winner
		g:announce(g.players[winner].name .. " wins the round")
	else
		g:announce("A tie: nobody scores")
	end
	for seat = 1, g.n do g:destroy(g:z("table", seat)) end    -- clear the table
	for seat = 1, g.n do
		if g.players[seat].points >= g.options.target then
			g:end_game{ winners = g:winners(), text = "First to " .. g.options.target }
			return
		end
	end
	g:go("draw")
end

game.states.draw = {
	label = "Draw a card",
	enter = function(g)
		if g:z("deck"):count() < g.n then          -- not enough cards for everyone: use a fresh shuffled deck
			g:destroy(g:z("deck"))
			g:create("deck", cg.deck.standard())
			g:shuffle("deck")
		end
		g:expect("all", { label = "Draw your card", wait_label = "Everybody is drawing" })   -- a PARALLEL phase
		g:button("all", "draw", { label = "Draw a card", style = "primary" })                                 -- a button shown to each seat
	end,
	actions = {
		draw = function(g, p)                       -- p.seat is the player who pressed the button
			g:move(g:z("deck"):top(), g:z("table", p.seat), { by = p.seat })
			g:done(p.seat)                           -- this player is finished; the phase ends after the last one
		end,
	},
	on_done = round_result,
}

-- 4. A bot is just a function that returns an action name and its arguments.
function game.bot(g, seat)
	return "draw", {}
end
