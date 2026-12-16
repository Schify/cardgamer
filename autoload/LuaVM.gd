class_name LuaVM
extends RefCounted
# The ONLY file that touches a Lua binding. The engine needs just this from it:
#   run(source)           -> "" or an error text
#   rpc(name, json_text)  -> json_text      (calls the global cg_rpc defined by lua/cg_core.lua)
#
# Written for gilzoide's "Lua GDExtension" (LuaState, lua.globals, do_string -> value | LuaError),
# which supports desktop AND web exports (Lua 5.4). Nothing else is used from it, so porting to
# another binding means editing the three marked spots. NOT run against the real addon yet.

var error := ""
var _lua   # untyped on purpose: this file must still parse when the addon is missing

static func available() -> bool:
	return ClassDB.class_exists("LuaState")

func _init() -> void:
	if not available():
		error = "Lua GDExtension (LuaState) is not installed"
		return
	_lua = ClassDB.instantiate("LuaState")        # <-- binding spot 1: create a state
	_lua.open_libraries()                          #     (mods only see a whitelist, see cg_core.lua)

func run(source: String) -> String:
	if _lua == null:
		return error
	var r = _lua.do_string(source)                 # <-- binding spot 2: run a chunk
	return _error_text(r)

func rpc(fn: String, payload: String) -> String:
	if _lua == null:
		return JSON.stringify({"error": error, "batches": [], "log": []})
	# pass data through globals instead of calling Lua function objects: needs no call API
	_lua.globals["__cg_fn"] = fn                   # <-- binding spot 3: set a global
	_lua.globals["__cg_in"] = payload
	var r = _lua.do_string("return cg_rpc(__cg_fn, __cg_in)")
	var err := _error_text(r)
	if err != "":
		return JSON.stringify({"error": err, "batches": [], "log": []})
	return str(r)

func _error_text(r) -> String:
	if r is Object and r.get_class() == "LuaError":
		return str(r)
	return ""
