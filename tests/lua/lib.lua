-- Mini test framework + a harness that drives the engine exactly like GameEngine.gd does:
-- JSON in, JSON out, per-seat op batches, a client-side mirror per seat, and after every batch
--   * the mirror's digest must equal the host's digest   (clients stay in sync)
--   * no seat may know a card identity its zone hides    (no information leaks)
-- Loaded by tests/lua/run.lua, which has already loaded lua/json.lua and lua/cg_core.lua.
local J = assert(CG_JSON)
local T = { passed = 0, failed = 0, failures = {}, filter = nil, J = J }

local function show(v)
	local ok, s = pcall(J.encode, v)
	return ok and s or tostring(v)
end

local function deep_eq(a, b)
	if type(a) ~= type(b) then return false end
	if type(a) ~= "table" then return a == b end
	for k, v in pairs(a) do if not deep_eq(v, b[k]) then return false end end
	for k in pairs(b) do if a[k] == nil then return false end end
	return true
end

local function indent(s) return "        " .. tostring(s):gsub("\n", "\n        ") end

function T.group(name) print("\n" .. name) end

function T.test(name, fn)
	if T.filter and not name:lower():find(T.filter:lower(), 1, true) then return end
	local ok, err = xpcall(fn, function(m)
		if debug and debug.traceback then return debug.traceback(tostring(m), 2) end
		return tostring(m)
	end)
	if ok then
		T.passed = T.passed + 1
		print("  ok    " .. name)
	else
		T.failed = T.failed + 1
		T.failures[#T.failures + 1] = name
		print("  FAIL  " .. name .. "\n" .. indent(err))
	end
end

function T.eq(got, want, msg)
	if not deep_eq(got, want) then
		error((msg or "values differ") .. "\n  expected: " .. show(want) .. "\n  got:      " .. show(got), 2)
	end
end
function T.ok(v, msg) if not v then error(msg or "expected a truthy value", 2) end end
function T.no(v, msg) if v then error(msg or "expected a falsy value, got " .. show(v), 2) end end
function T.contains(s, sub, msg)
	if type(s) ~= "string" or not s:find(sub, 1, true) then
		error((msg or "missing text") .. ": expected " .. show(s) .. " to contain " .. show(sub), 2)
	end
end
function T.raises(fn, pattern)
	local ok, err = pcall(fn)
	if ok then error("expected an error", 2) end
	if pattern and not tostring(err):find(pattern, 1, true) then
		error("error " .. show(tostring(err)) .. " does not contain " .. show(pattern), 2)
	end
end

---------------------------------------------------------------------------
-- Client-side model (same semantics as scenes/table_view.gd)
---------------------------------------------------------------------------
function T.mirror()
	local m = { zones = {}, defs = {}, where = {}, ident = {}, players = {}, vars = {}, ended = false }
	local function drop(uid)
		local zn = m.where[uid]
		if not zn then return end
		for i, u in ipairs(m.zones[zn]) do if u == uid then table.remove(m.zones[zn], i) break end end
		m.where[uid] = nil
	end
	function m:apply(o)
		local k = o.op
		if k == "reset" then m.zones, m.defs, m.where, m.ident, m.ended = {}, {}, {}, {}, false
		elseif k == "players" then m.players = o.players
		elseif k == "pinfo" then
			local p = m.players[o.seat]
			if p then p.bot, p.away = o.bot, o.away end
		elseif k == "points" then m.players[o.seat].points = o.points
		elseif k == "var" then m.vars[o.key] = o.value
		elseif k == "zone" then m.zones[o.name] = m.zones[o.name] or {}; m.defs[o.name] = o
		elseif k == "move" then
			drop(o.uid)
			local z = m.zones[o.to]
			table.insert(z, math.max(1, math.min(o.index or #z + 1, #z + 1)), o.uid)
			m.where[o.uid] = o.to
			m.ident[o.uid] = (o.suit ~= nil or o.set ~= nil) and { o.suit or o.set, o.rank or o.id, set = o.set, id = o.id, pub = o.pub } or nil
				m.back = m.back or {}; m.back[o.uid] = o.back
		elseif k == "reveal" then m.ident[o.uid] = { o.suit or o.set, o.rank or o.id, set = o.set, id = o.id, pub = o.pub }
		elseif k == "conceal" then m.ident[o.uid] = nil
		elseif k == "order" then m.zones[o.zone] = o.uids
		elseif k == "destroy" then for _, u in ipairs(o.uids) do drop(u); m.ident[u] = nil end
		elseif k == "stage" then m.stage = o.name
		elseif k == "prompt" then m.prompt = o
		elseif k == "buttons" then m.buttons = o.list
		elseif k == "layout" then m.layout = o.profiles
		elseif k == "playable" then m.playable = { zones = o.zones, uids = o.uids }
		elseif k == "end" then m.ended, m.winners, m.aborted = true, o.winners, o.error
		end
	end
	function m:digest()
		local names = {}
		for n in pairs(m.zones) do names[#names + 1] = n end
		table.sort(names)
		local p = {}
		for _, n in ipairs(names) do
			local ids, known = {}, true
			for i, u in ipairs(m.zones[n]) do ids[i] = u; if not m.ident[u] then known = false end end
			if not known then table.sort(ids) end      -- somebody else's hand: only who is in it counts, not the order
			for i, u in ipairs(ids) do ids[i] = tostring(u) end
			p[#p + 1] = n .. "=" .. table.concat(ids, ",") .. ";"
		end
		return table.concat(p)
	end
	return m
end

---------------------------------------------------------------------------
-- Driving the engine
---------------------------------------------------------------------------
function T.rpc(name, data, allow_error)
	local r = J.decode(cg_rpc(name, J.encode(data or {})))
	if r.error and not allow_error then error("rpc '" .. name .. "' failed: " .. r.error, 2) end
	return r
end

local Game = {}
Game.__index = Game

-- A test mod that runs whatever the test puts in CG.hook (as an action open to every seat) and
-- calls CG.setup_hook / CG.enter_hook if set. Lets a test poke at `g` directly.
T.HOOK_MOD = [==[
cg.game{ id = "t", name = "T", min_players = 2, max_players = 6, start = "main",
	setup = function(g) if cg.setup_hook then cg.setup_hook(g) end end,
	bot = function(g, seat) if cg.bot_hook then return cg.bot_hook(g, seat) end end,
	on_disconnect = cg.on_disconnect_hook and function(g, p) cg.on_disconnect_hook(g, p) end or nil,
	on_reconnect = cg.on_reconnect_hook and function(g, p) cg.on_reconnect_hook(g, p) end or nil,
	states = { main = {
		enter = function(g) if cg.enter_hook then cg.enter_hook(g) else g:expect("all") end end,
		actions = { run = { run = function(g, p, a) return cg.hook(g, p, a) end, anyone = true },
			plain = function(g, p, a) return cg.hook(g, p, a) end,                                   -- expected seats only
			late = { run = function(g, p, a) return cg.hook(g, p, a) end, after_done = true } },     -- also seats that are done
	} },
}
]==]

function T.reset_hooks()
	for _, k in ipairs({ "hook", "setup_hook", "enter_hook", "bot_hook", "on_disconnect_hook", "on_reconnect_hook" }) do CG[k] = nil end
end

-- players: a number (all humans) or a list of {name=, bot=}
function T.start_files(files, entry, players, seed, options)
	local r = T.rpc("load", { files = files, entry = entry }, true)
	assert(r.ok, "mod failed to load: " .. tostring(r.error))
	local list = players
	if type(players) == "number" then
		list = {}
		for i = 1, players do list[i] = { name = "P" .. i, bot = false } end
	end
	local gm = setmetatable({ n = #list, mirrors = {}, log = {}, errors = {}, logs = {}, batches = 0 }, Game)
	for s = 1, gm.n do gm.mirrors[s], gm.log[s], gm.errors[s] = T.mirror(), {}, {} end
	gm:absorb(T.rpc("start", { players = list, seed = seed or 1, options = options }))
	return gm
end

function T.start(src, players, seed, options)
	return T.start_files({ ["game.lua"] = src }, "game.lua", players, seed, options)
end

-- read a mod folder (mod.json + its files) from disk
function T.read_mod(dir)
	local function read(path)
		local f = assert(io.open(path, "rb"), "cannot open " .. path)
		local s = f:read("*a")
		f:close()
		return s
	end
	local mod = J.decode(read(dir .. "/mod.json"))
	local files = {}
	for _, name in ipairs(mod.files) do files[name] = read(dir .. "/" .. name) end
	return mod, files
end

function Game:audit(seat)
	if self.no_audit then return end
	local meta = T.rpc("meta")
	local m = self.mirrors[seat]
	for uid, id in pairs(m.ident) do
		local z = meta.zones[m.where[uid]]
		if z and (z.visible == "none" or (z.visible == "owner" and z.owner ~= seat)) then
			error(("LEAK: seat %d knows %s%s (uid %d) in zone %s [%s]"):format(seat, id[1], id[2], uid, m.where[uid], z.visible))
		end
	end
end

function Game:absorb(res)
	for _, l in ipairs(res.log or {}) do self.logs[#self.logs + 1] = l end
	for _, b in ipairs(res.batches) do
		self.batches = self.batches + 1
		local m = self.mirrors[b.seat]
		for _, o in ipairs(b.ops) do
			m:apply(o)
			self.log[b.seat][#self.log[b.seat] + 1] = o
			if o.op == "error" then self.errors[b.seat][#self.errors[b.seat] + 1] = o.text end
		end
		T.eq(m:digest(), b.digest, "client/host digest mismatch for seat " .. b.seat)
		self:audit(b.seat)
	end
	self.last = res
	return res
end

function Game:act(seat, name, args) return self:absorb(T.rpc("action", { seat = seat, name = name, args = args or {} })) end
function Game:press(seat, id) return self:act(seat, "__button", { id = id }) end
function Game:buttons(seat) return self.mirrors[seat].buttons or {} end
function Game:event(name, seat) return self:absorb(T.rpc("event", { name = name, seat = seat })) end
function Game:tick(dt) return self:absorb(T.rpc("tick", { dt = dt })) end
function Game:meta() return T.rpc("meta") end

-- a returning client: forget everything, take the snapshot
function Game:view(seat)
	self.mirrors[seat] = T.mirror()
	return self:absorb(T.rpc("view", { seat = seat }))
end

-- run Lua inside the game (HOOK_MOD): fn(g, p, args) -> anything
function Game:run(fn, seat)
	CG.hook = fn
	return self:act(seat or 1, "run", {})
end

function Game:ops(seat, kind)
	local r = {}
	for _, o in ipairs(self.log[seat]) do if not kind or o.op == kind then r[#r + 1] = o end end
	return r
end
function Game:last_error(seat) local e = self.errors[seat]; return e[#e] end
function Game:forget_log() for s = 1, self.n do self.log[s], self.errors[s] = {}, {} end; self.logs = {} end
function Game:zone(seat, name) return self.mirrors[seat].zones[name] or {} end

return T
