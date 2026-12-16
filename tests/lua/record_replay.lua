-- Records the batches seat 1 receives during a whole Hearts game (seat 1 = a scripted human, seats 2-4
-- bots) so the Godot renderer test can replay them without Lua.  From the project root:
--     lua tests/lua/record_replay.lua [out.json] [seed] [reconnect_at_step] [mod_dir] [players]
--   defaults: tests/fixtures/hearts_replay.json  7  0     (reconnect_at_step 40 records the
--   snapshot-after-reconnect variant)
dofile("lua/json.lua")
dofile("lua/cg_core.lua")
T = dofile("tests/lua/lib.lua")
local J = T.J
local out, seed, reconnect_at = (arg and arg[1]) or "tests/fixtures/hearts_replay.json", tonumber(arg and arg[2]) or 7, tonumber(arg and arg[3]) or 0

local mod, files = T.read_mod((arg and arg[4]) or "games/hearts")
local players = { { name = "You", bot = false } }
local want = tonumber(arg and arg[5]) or 4
for i = 2, want do players[i] = { name = "Bot " .. i, bot = true } end
local gm = T.start_files(files, mod.entry, players, seed)

local batches = {}
local function record(res)   -- the engine's own batches for seat 1, in order
	for _, b in ipairs(res.batches) do
		-- deep copy now: the mirror mutates shared op tables (e.g. players[].points) as the game goes on
		if b.seat == 1 then batches[#batches + 1] = J.decode(J.encode({ ops = b.ops, digest = b.digest })) end
	end
end
-- record the batches produced by every call we make
local function wrap(name)
	local f = gm[name]
	gm[name] = function(self, ...) local r = f(self, ...); record(r); return r end
end
wrap("act"); wrap("event"); wrap("view")
record(gm.last)   -- the batches start() produced (start_files keeps them in gm.last)

local function hand() local r = {} for _, u in ipairs(gm:zone(1, "hand:1")) do r[#r + 1] = u end return r end
local steps, tried = 0, {}
while not gm.mirrors[1].ended do
	steps = steps + 1
	assert(steps < 5000, "the game never ended")
	if steps == reconnect_at then gm:event("away", 1); gm:event("reconnect", 1); gm:view(1) end
	local p = gm.mirrors[1].prompt
	local mine = false
	for _, s in ipairs(p and p.seats or {}) do if s == 1 then mine = true end end
	assert(mine, "stalled: seat 1 is not expected")
	local pressed = false
	for _, b in ipairs(gm:buttons(1)) do          -- a script-defined primary button (e.g. "Pass 3/3") confirms a choice
		if b.enabled and b.style == "primary" and not pressed then gm:press(1, b.id); pressed = true end
	end
	if pressed then goto continue end
	local key_base = (gm.mirrors[1].stage or "") .. "|" .. #gm:ops(1, "prompt") .. "|" .. table.concat(hand(), ",")
	for _, u in ipairs(hand()) do
		local key = key_base .. "|" .. u
		if not tried[key] then tried[key] = true; gm:act(1, "select", { card = u }); break end
	end
	::continue::
end

local f = assert(io.open(out, "wb"))
f:write(J.encode(batches))
f:close()
local ops = 0
for _, b in ipairs(batches) do ops = ops + #b.ops end
print(("recorded %d batches / %d ops to %s"):format(#batches, ops, out))
