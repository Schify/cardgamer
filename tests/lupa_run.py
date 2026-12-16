#!/usr/bin/env python3
"""Stand-in for the `lua` binary when none is installed:   pip install lupa
    python3 tests/lupa_run.py tests/lua/run.lua [args]        (run from the project root)
Optional first argument --backend=lua51|lua52|lua53|lua54|lua55|luajit21 picks the Lua version."""
import importlib, sys

args = sys.argv[1:]
backend = "lua55"
if args and args[0].startswith("--backend="):
    backend = args.pop(0).split("=", 1)[1]
if not args:
    sys.exit(__doc__)
try:
    import lupa  # noqa: F401
    mod = importlib.import_module("lupa." + backend)
except ImportError as e:
    sys.exit("lupa (or the '%s' backend) is missing: pip install lupa  (%s)" % (backend, e))

lua = mod.LuaRuntime(unpack_returned_tuples=True)
lua.execute("arg = {}")
for i, a in enumerate(args[1:], 1):
    lua.globals().arg[i] = a
# os.exit() inside the scripts must set the process exit code: throw a marker string we catch below
lua.execute("""
os.exit = function(c)
	if c == nil or c == true then c = 0 elseif c == false then c = 1 end
	error("__CG_EXIT__" .. tostring(c), 0)
end
""")
src = open(args[0], encoding="utf-8").read()
if backend in ("lua51", "luajit20", "luajit21"):
    src = src.replace('f:read("a")', 'f:read("*a")')
try:
    lua.execute(src)
except lupa.LuaError as e:
    m = str(e)
    if "__CG_EXIT__" in m:
        sys.exit(int(m.split("__CG_EXIT__")[1].split()[0]))
    print("LUA ERROR:", e)
    sys.exit(1)
