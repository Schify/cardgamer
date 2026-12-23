@tool
extends EditorExportPlugin
# On every export: the exported copy of res://build_info.json gets the current short git hash ("+" when the
# working tree has uncommitted changes) and a build number made from the export time in UTC (YYMMDD.HHMM), so it
# is unique and needs no counter file. The file in the project folder is not changed.

func _get_name() -> String:
	return "build_stamp"

static func make_info(commit: String, now: Dictionary) -> Dictionary:
	return {"commit": commit if commit != "" else "nogit",
		"build": "%02d%02d%02d.%02d%02d" % [int(now.year) % 100, now.month, now.day, now.hour, now.minute]}

func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	var commit := ""
	var dir := ProjectSettings.globalize_path("res://")
	var out := []
	if OS.execute("git", ["-C", dir, "rev-parse", "--short", "HEAD"], out) == 0 and not out.is_empty():
		commit = str(out[0]).strip_edges()
		var st := []
		if OS.execute("git", ["-C", dir, "status", "--porcelain", "--untracked-files=no"], st) == 0 and not st.is_empty() and str(st[0]).strip_edges() != "":
			commit += "+"
	var info := make_info(commit, Time.get_datetime_dict_from_system(true))
	add_file("res://build_info.json", JSON.stringify(info).to_utf8_buffer(), false)
	print("[build_stamp] ", info)
