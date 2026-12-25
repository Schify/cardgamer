-- Runs the pure-Lua tests.  From the project root:
--     lua tests/lua/run.lua            all tests
--     lua tests/lua/run.lua visib      only tests whose name contains "visib" (case-insensitive)
-- Exit code is 0 when everything passes, 1 otherwise.
dofile("lua/json.lua")
dofile("lua/cg_core.lua")
T = dofile("tests/lua/lib.lua")
T.filter = arg and arg[1]

local files = { "test_json", "test_core", "test_hand", "test_hearts", "test_save" }
for _, f in ipairs(files) do dofile("tests/lua/" .. f .. ".lua") end

print(("\n%d passed, %d failed"):format(T.passed, T.failed))
for _, name in ipairs(T.failures) do print("  failed: " .. name) end
if T.failed > 0 then os.exit(1) end
