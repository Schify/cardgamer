-- Records the batches seat 1 receives during a whole Hearts game (seat 1 = a scripted human, seats 2-4
-- bots) so the Godot renderer test can replay them without Lua.  From the project root:
--     lua tests/lua/record_replay.lua [out.json] [seed] [reconnect_at_step] [mod_dir] [players] [my_seat]
--   defaults: tests/fixtures/hearts_replay.json  7  0     (reconnect_at_step 40 records the
--   snapshot-after-reconnect variant)
dofile("lua/json.lua")
dofile("lua/cg_core.lua")
T = dofile("tests/lua/lib.lua")
local J = T.J
local out, seed, reconnect_at = (arg and arg[1]) or "tests/fixtures/hearts_replay.json", tonumber(arg and arg[2]) or 7, tonumber(arg and arg[3]) or 0

local mod, files = T.read_mod((arg and arg[4]) or "games/hearts")
local want = tonumber(arg and arg[5]) or 4
local me = tonumber(arg and arg[6]) or 1         -- the seat the scripted human sits in (the recording is that seat's view)
local players = {}
for i = 1, want do players[i] = i == me and { name = "You", bot = false } or { name = "Bot " .. i, bot = true } end
local gm = T.start_files(files, mod.entry, players, seed)

local batches = {}
local function record(res)   -- the engine's own batches for seat 1, in order
	for _, b in ipairs(res.batches) do
		-- deep copy now: the mirror mutates shared op tables (e.g. players[].points) as the game goes on
		if b.seat == me then batches[#batches + 1] = J.decode(J.encode({ ops = b.ops, digest = b.digest })) end
	end
end
-- record the batches produced by every call we make
local function wrap(name)
	local f = gm[name]
	gm[name] = function(self, ...) local r = f(self, ...); record(r); return r end
end
wrap("act"); wrap("event"); wrap("view")
record(gm.last)   -- the batches start() produced (start_files keeps them in gm.last)

local function hand() local r = {} for _, u in ipairs(gm:zone(me, "hand:" .. me)) do r[#r + 1] = u end return r end
local steps, tried = 0, {}
while not gm.mirrors[me].ended do
	steps = steps + 1
	assert(steps < 5000, "the game never ended")
	if steps == reconnect_at then gm:event("away", me); gm:event("reconnect", me); gm:view(me) end
	local p = gm.mirrors[me].prompt
	local mine = false
	for _, s in ipairs(p and p.seats or {}) do if s == me then mine = true end end
	assert(mine, "stalled: my seat is not expected")
	local pressed = false
	for _, b in ipairs(gm:buttons(me)) do          -- a script-defined primary button (e.g. "Pass 3/3") confirms a choice
		if b.enabled and b.style == "primary" and not pressed then gm:press(me, b.id); pressed = true end
	end
	if pressed then goto continue end
	local key_base = (gm.mirrors[me].stage or "") .. "|" .. #gm:ops(me, "prompt") .. "|" .. table.concat(hand(), ",")
	for _, u in ipairs(hand()) do
		local key = key_base .. "|" .. u
		if not tried[key] then tried[key] = true; gm:act(me, "select", { card = u }); break end
	end
	::continue::
end

local f = assert(io.open(out, "wb"))
f:write(J.encode(batches))
f:close()
local ops = 0
for _, b in ipairs(batches) do ops = ops + #b.ops end
print(("recorded %d batches / %d ops to %s"):format(#batches, ops, out))
