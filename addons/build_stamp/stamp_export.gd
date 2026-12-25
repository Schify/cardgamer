@tool
extends EditorExportPlugin
# On every export: the export gets an extra file res://build_stamp.json (BuildInfo prefers it over the placeholder build_info.json, which a project file would otherwise shadow) with the current short git hash ("+" when the
# working tree has uncommitted changes) and a build number made from the export time in UTC (YYMMDD.HHMM), so it
# is unique and needs no counter file. The file in the project folder is not changed.

func _get_name() -> String:
	return "build_stamp"

static func make_info(commit: String, now: Dictionary) -> Dictionary:
	return {"commit": commit if commit != "" else "nogit",
		"build": "%02d%02d%02d.%02d%02d" % [int(now.year) % 100, now.month, now.day, now.hour, now.minute]}

var _web := false
var _platform := ""
var _out_path := ""

# deploy.env switches: DEPLOY_ON_EXPORT=1 (copy a web export to the Pi), DEPLOY_BRIDGE_ON_EXPORT=1 (also the bridge)
static func deploy_mode(env_text: String) -> String:
	var on := false
	var bridge := false
	for line in env_text.split("\n"):
		var l := line.split("#")[0].strip_edges().replace("\"", "").replace("'", "")
		if l.begins_with("export "):
			l = l.substr(7).strip_edges()
		if l == "DEPLOY_ON_EXPORT=1":
			on = true
		elif l == "DEPLOY_BRIDGE_ON_EXPORT=1":
			bridge = true
	return "" if not on else ("all" if bridge else "web")

# Which native build is being exported ("" for web and anything else)
static func platform_of(features: PackedStringArray) -> String:
	for p in ["android", "linux", "windows"]:
		if features.has(p):
			return p
	return ""

func _export_end() -> void:
	if not _web and _platform == "":
		return
	var root := ProjectSettings.globalize_path("res://")
	if not FileAccess.file_exists(root + "deploy.env"):
		print("[deploy] skipped: no deploy.env in ", root)
		return
	var mode := deploy_mode(FileAccess.get_file_as_string(root + "deploy.env"))
	if mode == "":
		print("[deploy] skipped: deploy.env has no line DEPLOY_ON_EXPORT=1 (it is commented out in deploy.env.example)")
		return
	var args: Array = [root + "tools/deploy.sh", mode, _out_path.get_base_dir()]
	if _platform != "":
		args = [root + "tools/deploy.sh", "app", _platform, _out_path]   # android / linux / windows builds go to the downloads page
	print("[deploy] running ", " ".join(PackedStringArray(args)))
	var out := []
	var code := OS.execute("bash", PackedStringArray(args), out, true)
	print("[deploy] exit ", code, "\n", "\n".join(out))
	if code != 0:
		push_error("deploy failed (see the output above)")

func _export_begin(features: PackedStringArray, _is_debug: bool, path: String, _flags: int) -> void:
	_web = features.has("web")
	_platform = platform_of(features)
	_out_path = path
	var commit := ""
	var dir := ProjectSettings.globalize_path("res://")
	var out := []
	if OS.execute("git", ["-C", dir, "rev-parse", "--short", "HEAD"], out) == 0 and not out.is_empty():
		commit = str(out[0]).strip_edges()
		var st := []
		if OS.execute("git", ["-C", dir, "status", "--porcelain", "--untracked-files=no"], st) == 0 and not st.is_empty() and str(st[0]).strip_edges() != "":
			commit += "+"
	var info := make_info(commit, Time.get_datetime_dict_from_system(true))
	add_file("res://build_stamp.json", JSON.stringify(info).to_utf8_buffer(), false)
	print("[build_stamp] ", info)
