-- Save games are a record of the host's calls. Playing the record back on a fresh game must end in exactly the
-- same state for every seat (same per-seat digest), for a game with bots, timers, a connection event and a config change.
local J = T.J

local function play_and_record(seed, upto)
	local mod, files = T.read_mod("games/hearts")
	local players = { { name = "You", bot = false }, { name = "B2", bot = true }, { name = "B3", bot = true }, { name = "B4", bot = true } }
	local calls = {}
	local real = T.rpc
	T.rpc = function(name, data, allow)
		if name == "action" or name == "event" or name == "tick" or name == "config" then
			local last = calls[#calls]
			if name == "tick" and last and last.f == "tick" and J.encode(last.d) == J.encode(data) then last.n = (last.n or 1) + 1
			else calls[#calls + 1] = { f = name, d = J.decode(J.encode(data)) } end
		end
		local r = real(name, data, allow)
		if T.trace and #calls > 0 and (name == "action" or name == "event" or name == "tick" or name == "config") then
			T.trace[#calls] = real("view", { seat = 1 }).batches[1].digest
		end
		return r
	end
	local gm = T.start_files(files, mod.entry, players, seed)
	gm:run(function() end, 1)
	real("config", { bot_delay = 0.1 })
	calls[#calls + 1] = { f = "config", d = { bot_delay = 0.1 } }
	local tried, steps = {}, 0
	while not gm.mirrors[1].ended and steps < (upto or 4000) do
		steps = steps + 1
		if steps == 30 then gm:event("away", 1); gm:event("reconnect", 1) end
		local p = gm.mirrors[1].prompt
		local mine = false
		for _, s in ipairs(p and p.seats or {}) do if s == 1 then mine = true end end
		local acted = false
		if mine then
			local hand = gm:zone(1, "hand:1")
			for _, u in ipairs(hand) do
				local key = steps .. "|" .. u
				if not tried[key] then tried[key] = true; gm:act(1, "select", { card = u }); acted = true; break end
			end
		end
		if not acted then gm:tick(0.25) end
	end
	T.rpc = real
	local digests = {}
	for s = 1, 4 do digests[s] = real("view", { seat = s }).batches[1].digest end
	return files, mod, players, calls, digests, gm
end

T.group("save games")

T.test("replaying the recorded calls reproduces every seat's state", function()
	local files, mod, players, calls, digests = play_and_record(11, 600)
	T.ok(#calls > 10, "recorded something")
	-- a fresh game, same seed, the recorded calls
	T.rpc("load", { files = files, entry = mod.entry })
	T.rpc("start", { players = players, seed = 11, options = {} })
	for _, c in ipairs(calls) do
		for _ = 1, c.n or 1 do T.rpc(c.f, c.d, true) end
	end
	for s = 1, 4 do
		T.eq(T.rpc("view", { seat = s }).batches[1].digest, digests[s], "seat " .. s .. " digest")
	end
end)

T.test("a different seed does not match (the check can fail)", function()
	local files, mod, players, calls, digests = play_and_record(11, 200)
	T.rpc("load", { files = files, entry = mod.entry })
	T.rpc("start", { players = players, seed = 12, options = {} })
	for _, c in ipairs(calls) do for _ = 1, c.n or 1 do T.rpc(c.f, c.d, true) end end
	local same = true
	for s = 1, 4 do if T.rpc("view", { seat = s }).batches[1].digest ~= digests[s] then same = false end end
	T.no(same)
end)

T.test("a long game still replays", function()
	local files, mod, players, calls, digests, gm = play_and_record(5, 6000)
	T.ok(#calls > 100, "a long record")
	T.rpc("load", { files = files, entry = mod.entry })
	T.rpc("start", { players = players, seed = 5, options = {} })
	for _, c in ipairs(calls) do for _ = 1, c.n or 1 do T.rpc(c.f, c.d, true) end end
	for s = 1, 4 do T.eq(T.rpc("view", { seat = s }).batches[1].digest, digests[s]) end
end)

T.test("taking a move back = replaying the log up to it: the state is exactly the one before the move", function()
	T.trace = {}
	local files, mod, players, calls = play_and_record(3, 400)
	local trace = T.trace
	T.trace = nil
	local checked = 0
	for i, c in ipairs(calls) do
		if c.f == "action" and i > 3 and trace[i - 1] and checked < 6 and i % 4 == 0 then
			T.rpc("load", { files = files, entry = mod.entry })
			T.rpc("start", { players = players, seed = 3, options = {} })
			for j = 1, i - 1 do for _ = 1, calls[j].n or 1 do T.rpc(calls[j].f, calls[j].d, true) end end
			T.eq(T.rpc("view", { seat = 1 }).batches[1].digest, trace[i - 1], "before move #" .. i)
			checked = checked + 1
		end
	end
	T.ok(checked > 0, "checked some moves")
end)
