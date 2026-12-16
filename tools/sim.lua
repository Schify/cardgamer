-- Headless simulator for mod authors:  lua tools/sim.lua games/hearts [games=5] [humans=0] [seed=1] [mode]
-- mode (needs humans>=1): away    = seat 1 drops, comes back and rebuilds its view from a snapshot
--                         replace = seat 1 never returns, a bot takes over and the game finishes
-- Runs full games with bots (and, with humans>=1, drives seat 1 like a client would, including
-- illegal clicks), mirrors the ops exactly like the Godot client does, and checks:
--   * the mirror's digest equals the host's digest after every batch
--   * no seat ever learns the identity of a card its zone's visibility rule hides from it
--   * every game ends without script errors
dofile("lua/json.lua")
dofile("lua/cg_core.lua")
local J = CG_JSON
local dir, games, humans, seed0, mode = arg[1], tonumber(arg[2]) or 5, tonumber(arg[3]) or 0, tonumber(arg[4]) or 1, (arg[5] ~= "" and arg[5]) or nil
local want_players = tonumber(arg[6])      -- number of seats; default: the smallest count the game allows
local function read(p) local f = assert(io.open(p, "rb")); local s = f:read("*a"); f:close(); return s end
local mod = J.decode(read(dir .. "/mod.json"))
local files = {}
for _, f in ipairs(mod.files) do files[f] = read(dir .. "/" .. f) end

local function rpc(name, data)
	local r = J.decode(cg_rpc(name, J.encode(data or {})))
	for _, l in ipairs(r.log or {}) do print("  [lua]", l) end
	assert(not r.error, r.error)
	return r
end

-- client-side model, same semantics as scenes/table_view.gd
local function new_mirror() return { zones = {}, zone_def = {}, where = {}, ident = {}, ended = false, errors = {} } end
local function apply(m, o)
	local k = o.op
	if k == "reset" then m.zones, m.zone_def, m.where, m.ident = {}, {}, {}, {}
	elseif k == "zone" then m.zones[o.name] = m.zones[o.name] or {}; m.zone_def[o.name] = o
	elseif k == "move" then
		local old = m.where[o.uid]
		if old then for i, u in ipairs(m.zones[old]) do if u == o.uid then table.remove(m.zones[old], i) break end end end
		local z = m.zones[o.to]
		table.insert(z, math.max(1, math.min(o.index or #z + 1, #z + 1)), o.uid)
		m.where[o.uid] = o.to
		m.ident[o.uid] = o.suit and { o.suit, o.rank } or nil
	elseif k == "reveal" then m.ident[o.uid] = { o.suit, o.rank }
	elseif k == "conceal" then m.ident[o.uid] = nil
	elseif k == "order" then m.zones[o.zone] = o.uids
	elseif k == "destroy" then
		for _, u in ipairs(o.uids) do
			local zn = m.where[u]
			if zn then for i, x in ipairs(m.zones[zn]) do if x == u then table.remove(m.zones[zn], i) break end end end
			m.where[u], m.ident[u] = nil, nil
		end
	elseif k == "pinfo" then m.pinfo = m.pinfo or {}; m.pinfo[o.seat] = o
	elseif k == "prompt" then m.prompt = o
	elseif k == "buttons" then m.buttons = o.list
	elseif k == "end" then m.ended = true; m.winners = o.winners; m.error = o.error
	elseif k == "error" then m.errors[#m.errors + 1] = o.text
	end
end
local function digest(m)
	local names = {}
	for n in pairs(m.zones) do names[#names + 1] = n end
	table.sort(names)
	local p = {}
	for _, n in ipairs(names) do
		local ids = {}
		for i, u in ipairs(m.zones[n]) do ids[i] = tostring(u) end
		p[#p + 1] = n .. "=" .. table.concat(ids, ",") .. ";"
	end
	return table.concat(p)
end

local mirrors, stats
local function absorb(res)
	local meta = rpc("meta")
	for _, b in ipairs(res.batches) do
		local m = mirrors[b.seat]
		for _, o in ipairs(b.ops) do apply(m, o); stats.ops = stats.ops + 1 end
		assert(digest(m) == b.digest, "DIGEST MISMATCH seat " .. b.seat .. "\n client: " .. digest(m) .. "\n host:   " .. b.digest)
		-- leak audit
		for uid, id in pairs(m.ident) do
			local z = meta.zones[m.where[uid]]
			assert(z, "identity known for a card outside any zone")
			if z.visible == "none" or (z.visible == "owner" and z.owner ~= b.seat) then
				error(("LEAK: seat %d knows %s of uid %d in zone %s (%s)"):format(b.seat, id[1] .. id[2], uid, m.where[uid], z.visible))
			end
		end
	end
end

local total_ok = 0
for g = 1, games do
	mirrors, stats = {}, { ops = 0, rejected = 0, accepted = 0 }
	local load = rpc("load", { files = files, entry = mod.entry })
	assert(load.ok, load.error)
	local nseats = want_players or (load.meta and load.meta.players and load.meta.players[1]) or mod.max_players
	for s = 1, nseats do mirrors[s] = new_mirror() end
	local players = {}
	for s = 1, nseats do players[s] = { name = "P" .. s, bot = s > humans } end
	absorb(rpc("start", { players = players, seed = seed0 + g }))

	-- drive human seats like a client: click random cards of my own hand/pass zones
	local steps = 0
	while not mirrors[1].ended and humans >= 1 do
		steps = steps + 1
		assert(steps < 20000, "game did not finish")
		if mode == "away" and steps == 25 then
			-- link drops: the seat is held (nothing else may happen), then the player returns on a
			-- brand-new connection that knows nothing, and gets a snapshot of its own view
			absorb(rpc("event", { name = "away", seat = 1 }))
			assert(mirrors[2].pinfo and mirrors[2].pinfo[1].away == true, "other seats were not told seat 1 is away")
			absorb(rpc("event", { name = "reconnect", seat = 1 }))
			assert(mirrors[2].pinfo[1].away == false, "other seats were not told seat 1 is back")
			mirrors[1] = new_mirror()
			absorb(rpc("view", { seat = 1 }))
			stats.reconnects = (stats.reconnects or 0) + 1
		elseif mode == "replace" and steps == 25 then
			absorb(rpc("event", { name = "disconnect", seat = 1 }))
			assert(mirrors[1].ended, "bot did not take over and finish the game")
			assert(mirrors[2].pinfo[1].bot == true, "seat 1 not marked as bot")
			local late = rpc("event", { name = "reconnect", seat = 1 })  -- after the end: must be harmless
			absorb(late)
			break
		end
		local m = mirrors[1]
		local mine = m.prompt and m.prompt.seats and (function() for _, s in ipairs(m.prompt.seats) do if s == 1 then return true end end end)()
		if not mine then error("stalled: seat 1 not expected and game not over (prompt seats: " .. J.encode(m.prompt and m.prompt.seats or {}) .. ")") end
		local pressed = false      -- a script-defined primary button (e.g. "Pass 3/3") confirms a choice
		for _, b in ipairs(m.buttons or {}) do
			if not pressed and b.enabled and b.style == "primary" then
				absorb(rpc("action", { seat = 1, name = "__button", args = { id = b.id } }))
				pressed = true
			end
		end
		if not pressed then
		local pool = {}
		for name, def in pairs(m.zone_def) do
			if def.owner == 1 and def.click then for _, u in ipairs(m.zones[name]) do pool[#pool + 1] = { u, def.click, name } end end
		end
		table.sort(pool, function(a, b) return a[1] < b[1] end)
		local pick = pool[(steps * 7919) % #pool + 1]
		-- poke the server with garbage first: wrong seat, other seat's card, unknown action, unknown card
		local foreign
		for u, zn in pairs(m.where) do local d = m.zone_def[zn]; if d.owner and d.owner ~= 1 and d.owner ~= 0 then foreign = u break end end
		for _, bad in ipairs({
			{ seat = 2, name = pick[2], args = { card = pick[1] } },
			{ seat = 1, name = "no_such_action", args = {} },
			{ seat = 1, name = pick[2], args = { card = 999999 } },
			{ seat = 1, name = pick[2], args = { card = foreign } },
		}) do
			if bad.args.card ~= nil or bad.name == "no_such_action" then
				-- hostile input must be answered with an error op only, and change nothing
				local r = rpc("action", bad)
				local errs = 0
				for _, b in ipairs(r.batches) do
					for _, o in ipairs(b.ops) do
						assert(o.op == "error", "hostile action changed state: " .. J.encode(bad) .. " -> " .. o.op)
						errs = errs + 1
					end
				end
				assert(errs == 1, "hostile action not rejected exactly once: " .. J.encode(bad))
				absorb(r)
				stats.rejected = stats.rejected + 1
			end
		end
		absorb(rpc("action", { seat = 1, name = pick[2], args = { card = pick[1] } }))
		end
	end
	assert(mirrors[1].ended, "game never ended")
	assert(not mirrors[1].error, "game ended with a script error")
	-- all seats agree on the ending
	for s = 2, nseats do assert(mirrors[s].ended, "seat " .. s .. " did not see the end") end
	local pts = {}
	for s, p in ipairs(rpc("view", { seat = 1 }).batches[1].ops) do if p.op == "players" then for i, pl in ipairs(p.players) do pts[i] = pl.points end end end
	print(("game %d: winners=%s points=%s ops=%d rejected-poke-actions=%d reconnects=%d"):format(g, J.encode(mirrors[1].winners), J.encode(pts), stats.ops, stats.rejected, stats.reconnects or 0))
	if mode == "away" then assert((stats.reconnects or 0) == 1, "reconnect scenario did not run") end
	-- a late joiner / resync gets an identical state
	local snap = rpc("view", { seat = math.min(3, nseats) }).batches[1]
	local m = new_mirror()
	for _, o in ipairs(snap.ops) do apply(m, o) end
	assert(digest(m) == snap.digest, "snapshot digest mismatch")
	total_ok = total_ok + 1
end
print(("OK: %d/%d games finished, digests matched, no leaks"):format(total_ok, games))
