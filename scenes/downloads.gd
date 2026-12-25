extends RefCounted
# The web page can offer the native builds (Android APK, Linux, Windows) that tools/deploy.sh copied next to it:
# <page folder>/downloads/downloads.json = {"android": {"file","label","size","build"}, ...}. Nothing in it is trusted:
# file names are restricted to a safe character set and the link is always built from the page's own folder.

const KNOWN := ["android", "linux", "windows"]

static func safe_name(n: String) -> bool:
	if n == "" or n.length() > 64 or n.begins_with("."):
		return false
	for c in n:
		var ok := (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9") or c == "." or c == "-" or c == "_"
		if not ok:
			return false
	return true

# folder of the page: "https://x.org/game/index.html" -> "https://x.org/game/"
static func folder(page_url: String) -> String:
	var u := page_url.split("?")[0].split("#")[0]
	if not (u.begins_with("https://") or u.begins_with("http://")):
		return ""
	return u.substr(0, u.rfind("/") + 1) if u.rfind("/") > 8 else u + "/"

# -> [{platform, label, url, text}]
static func parse(text: String, page_url: String) -> Array:
	var out: Array = []
	var base := folder(page_url)
	var v = JSON.parse_string(text) if text.length() < 20000 else null
	if base == "" or not v is Dictionary:
		return out
	for p in KNOWN:
		var e = v.get(p)
		if not e is Dictionary or not e.get("file") is String or not safe_name(e.file):
			continue
		var mb := float(e.get("size", 0)) / 1048576.0 if (e.get("size") is float or e.get("size") is int) else 0.0
		var label: String = str(KNOWN_LABEL[p])
		var b := str(e.get("build", "")).left(16)
		out.append({"platform": p, "label": label, "url": base + "downloads/" + e.file,
			"text": "%s%s%s" % [label, " (%.0f MB)" % mb if mb > 0.0 else "", ", build " + b if b != "" else ""]})
	return out

const KNOWN_LABEL := {"android": "Android (APK)", "linux": "Linux (tar.gz)", "windows": "Windows (tar.gz)"}
