extends Node
# Shows "<short git hash>[+] · <build number>" in the bottom left corner of every screen, so that every
# client you try can be checked against the others. Exports get the real values from the build_stamp editor
# plugin (addons/build_stamp), which writes them into the exported copy of build_info.json. A run from the
# editor reads git directly; a clean tree shows the plain hash, a "+" means uncommitted changes.

const PATH := "res://build_info.json"          # placeholder in the project (dev / dev)
const STAMP_PATH := "res://build_stamp.json"   # written into exports by addons/build_stamp; wins when present

var commit := "dev"
var build := "dev"
var _label: Label

static func parse(text: String) -> Dictionary:
	var v = JSON.parse_string(text)
	if not (v is Dictionary):
		return {"commit": "dev", "build": "dev"}
	return {"commit": _clean(str(v.get("commit", "dev"))), "build": _clean(str(v.get("build", "dev")))}

static func _clean(s: String) -> String:
	var out := ""
	for ch in s.left(24):
		if ch.unicode_at(0) > 32 and ch.unicode_at(0) < 127:
			out += ch
	return out if out != "" else "?"

static func label_text(info: Dictionary) -> String:
	return "%s · %s" % [info.get("commit", "?"), info.get("build", "?")]

# stamp for the editor/desktop debug run: asks git, "" when git is not usable
static func git_commit() -> String:
	if OS.has_feature("web") or OS.has_feature("mobile"):
		return ""
	var dir := ProjectSettings.globalize_path("res://")
	var out := []
	if OS.execute("git", ["-C", dir, "rev-parse", "--short", "HEAD"], out) != 0 or out.is_empty():
		return ""
	var h := str(out[0]).strip_edges()
	var st := []
	if OS.execute("git", ["-C", dir, "status", "--porcelain", "--untracked-files=no"], st) == 0 and not st.is_empty() and str(st[0]).strip_edges() != "":
		h += "+"
	return h

func _ready() -> void:
	var src := STAMP_PATH if FileAccess.file_exists(STAMP_PATH) else PATH
	var info := parse(FileAccess.get_file_as_string(src)) if FileAccess.file_exists(src) else {"commit": "dev", "build": "dev"}
	if OS.has_feature("editor") and info.commit == "dev":
		var g := git_commit()
		if g != "":
			info.commit = g
	commit = info.commit
	build = info.build
	print("[build] ", label_text(info))
	var layer := CanvasLayer.new()
	layer.layer = 100
	add_child(layer)
	_label = Label.new()
	_label.text = label_text(info)
	_label.add_theme_font_size_override("font_size", 12)
	_label.modulate = Color(1, 1, 1, 0.55)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_label.offset_left = 6
	_label.offset_bottom = -4
	_label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	layer.add_child(_label)
