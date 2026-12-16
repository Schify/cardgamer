extends Node
# Runs every t_*.tscn as its own child scene, in order, and sums the failures.
#   godot --headless --path . res://tests/godot/run_all.tscn
const SUITES := ["t_parse", "t_layout", "t_ui", "t_assets", "t_transfer", "t_meta", "t_room", "t_session", "t_replay"]

func _ready() -> void:
	var total := 0
	for s in SUITES:
		print("\n=== %s ===" % s)
		# each suite ends with get_tree().quit(), so every one runs in its own Godot process
		var out := []
		var code := OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"), "res://tests/godot/%s.tscn" % s], out, true)
		for line in "".join(out).split("\n"):
			if line.begins_with("PASS") or line.begins_with("FAIL") or line.begins_with("RESULT") or line.begins_with("  "):
				print(line)
		if code != 0:
			total += 1
			print("SUITE FAILED: %s (exit %d)" % [s, code])
	print("\nALL SUITES: ", "PASS" if total == 0 else "%d FAILED" % total)
	get_tree().quit(total)
