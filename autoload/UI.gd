extends Node
# Screen adaptation shared by every scene (autoload "UI").
#   * the window is scaled by  OS/browser display scale x user zoom, so "logical pixels" are what a phone or a
#     desktop user would call pixels: a 1080x2340 phone with scale 3 is a 360x780 screen, a 4K monitor with scale 2
#     is a 1920x1080 one. Layout code (table_view.gd, menu.gd, layout_profile.gd) only ever sees logical pixels.
#   * text size follows the screen via a theme on the root window (LayoutProfile.ui_scale)
#   * Ctrl + / Ctrl - / Ctrl 0 zoom the interface (saved in user://ui.cfg)
signal changed

const PATH := "user://ui.cfg"
const MIN_WINDOW := Vector2i(320, 320)
const ZOOM_MIN := 0.6
const ZOOM_MAX := 2.5
const LP := preload("res://scenes/layout_profile.gd")

var zoom := 1.0
var scale_override := 0.0   # tests: replaces the OS display scale when > 0
var k := 1.0                # text/touch-target scale for the current logical screen size

func _ready() -> void:
	var cfg := ConfigFile.new()
	cfg.load(PATH)
	zoom = clampf(float(cfg.get_value("ui", "zoom", 1.0)), ZOOM_MIN, ZOOM_MAX)
	var win := get_window()
	win.min_size = MIN_WINDOW
	win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	win.content_scale_size = Vector2i.ZERO      # no fixed design size: only the factor applies
	win.theme = Theme.new()
	win.size_changed.connect(_apply)
	_apply()

func display_scale() -> float:
	if scale_override > 0.0:
		return scale_override
	return maxf(1.0, DisplayServer.screen_get_scale())

# the screen size in logical pixels
func logical_size() -> Vector2:
	return get_window().get_visible_rect().size

func _apply() -> void:
	var win := get_window()
	var f := display_scale() * zoom
	if not is_equal_approx(win.content_scale_factor, f):
		win.content_scale_factor = f
	k = LP.ui_scale(logical_size())
	var t: Theme = win.theme
	if t != null:
		t.default_font_size = int(round(16.0 * k))
	changed.emit()

func set_zoom(z: float) -> void:
	zoom = clampf(z, ZOOM_MIN, ZOOM_MAX)
	var cfg := ConfigFile.new()
	cfg.set_value("ui", "zoom", zoom)
	cfg.save(PATH)
	_apply()

func _unhandled_key_input(e: InputEvent) -> void:
	if not (e is InputEventKey and e.pressed and (e.ctrl_pressed or e.meta_pressed)):
		return
	match e.keycode:
		KEY_EQUAL, KEY_PLUS, KEY_KP_ADD: set_zoom(zoom * 1.1)
		KEY_MINUS, KEY_KP_SUBTRACT: set_zoom(zoom / 1.1)
		KEY_0, KEY_KP_0: set_zoom(1.0)
		_: return
	get_viewport().set_input_as_handled()

# usable area on devices with notches / rounded corners, in logical pixels (the whole screen elsewhere)
func safe_margins() -> Dictionary:
	var m := {"l": 0.0, "t": 0.0, "r": 0.0, "b": 0.0}
	if OS.has_feature("web") or DisplayServer.get_name() == "headless":
		return m       # browsers already keep the page out of the notch
	var screen := DisplayServer.screen_get_size()
	var safe := DisplayServer.get_display_safe_area()
	if screen.x <= 0 or safe.size.x <= 0:
		return m
	var f := maxf(get_window().content_scale_factor, 0.01)
	m.l = maxf(0.0, safe.position.x - 0.0) / f
	m.t = maxf(0.0, safe.position.y) / f
	m.r = maxf(0.0, screen.x - safe.end.x) / f
	m.b = maxf(0.0, screen.y - safe.end.y) / f
	return m
