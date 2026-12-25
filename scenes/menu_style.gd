extends RefCounted
# Look of the menu screens: a green felt background drawn by a small shader (no image files) and a theme with
# rounded, padded buttons, fields and panels. Everything is code, so it scales with the screen and costs nothing to ship.
# Apply with:  MenuStyle.apply(self)  from a menu-like scene's _ready (adds the background and sets the theme).
# Change the look in one place: the COLORS below, or the shader.

const COLORS := {
	"felt": Color(0.07, 0.30, 0.20), "felt_dark": Color(0.02, 0.11, 0.08),
	"panel": Color(0.04, 0.10, 0.08, 0.78), "panel_border": Color(1, 1, 1, 0.10),
	"button": Color(0.13, 0.36, 0.27), "button_hover": Color(0.18, 0.46, 0.34), "button_press": Color(0.09, 0.26, 0.19),
	"button_off": Color(0.10, 0.18, 0.15), "accent": Color(0.93, 0.78, 0.35), "field": Color(0.02, 0.07, 0.05, 0.85),
}

const FELT_SHADER := """
shader_type canvas_item;
uniform vec4 felt : source_color = vec4(0.07, 0.30, 0.20, 1.0);
uniform vec4 dark : source_color = vec4(0.02, 0.11, 0.08, 1.0);
float h(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float n(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h(i), h(i + vec2(1, 0)), f.x), mix(h(i + vec2(0, 1)), h(i + vec2(1, 1)), f.x), f.y);
}
void fragment() {
	vec2 px = FRAGCOORD.xy;
	float fibre = n(px * 0.9) * 0.5 + n(px * 0.23) * 0.5;          // felt grain
	float cloud = n(px * 0.004);                                     // slow patches
	vec3 c = felt.rgb * (0.88 + 0.16 * fibre + 0.10 * cloud);
	vec2 uv = UV - 0.5;                                              // vignette
	float v = smoothstep(0.25, 0.85, length(uv * vec2(1.0, 1.15)));
	COLOR = vec4(mix(c, dark.rgb, v * 0.85), 1.0);
}
"""

static func _box(bg: Color, radius := 10, pad := 10, border := Color(0, 0, 0, 0)) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = bg
	b.set_corner_radius_all(radius)
	b.set_content_margin_all(pad)
	if border.a > 0.0:
		b.set_border_width_all(1)
		b.border_color = border
	return b

static func make_theme() -> Theme:
	var t := Theme.new()
	var c := COLORS
	t.set_stylebox("normal", "Button", _box(c.button, 10, 10, Color(1, 1, 1, 0.12)))
	t.set_stylebox("hover", "Button", _box(c.button_hover, 10, 10, Color(1, 1, 1, 0.25)))
	t.set_stylebox("pressed", "Button", _box(c.button_press, 10, 10, Color(1, 1, 1, 0.12)))
	t.set_stylebox("disabled", "Button", _box(c.button_off, 10, 10))
	var focus := _box(Color(0, 0, 0, 0), 10, 10, c.accent)
	focus.set_border_width_all(2)
	t.set_stylebox("focus", "Button", focus)
	t.set_color("font_color", "Button", Color(0.95, 0.97, 0.95))
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_disabled_color", "Button", Color(1, 1, 1, 0.35))
	t.set_stylebox("normal", "OptionButton", t.get_stylebox("normal", "Button"))
	t.set_stylebox("hover", "OptionButton", t.get_stylebox("hover", "Button"))
	t.set_stylebox("pressed", "OptionButton", t.get_stylebox("pressed", "Button"))
	t.set_stylebox("focus", "OptionButton", focus)
	t.set_stylebox("normal", "LineEdit", _box(c.field, 8, 8, Color(1, 1, 1, 0.15)))
	t.set_stylebox("focus", "LineEdit", _box(c.field, 8, 8, c.accent))
	t.set_stylebox("read_only", "LineEdit", _box(c.field, 8, 8))
	t.set_stylebox("normal", "TextEdit", _box(c.field, 8, 8, Color(1, 1, 1, 0.15)))
	t.set_stylebox("focus", "TextEdit", _box(c.field, 8, 8, c.accent))
	t.set_stylebox("panel", "PanelContainer", _box(c.panel, 14, 14, c.panel_border))
	t.set_stylebox("panel", "PopupPanel", _box(Color(0.05, 0.12, 0.10, 0.98), 10, 8, c.panel_border))
	t.set_stylebox("panel", "AcceptDialog", _box(Color(0.05, 0.12, 0.10, 0.98), 12, 14, c.panel_border))
	t.set_color("font_color", "Label", Color(0.93, 0.96, 0.93))
	t.set_color("font_outline_color", "Label", Color(0, 0, 0, 0.35))
	t.set_constant("outline_size", "Label", 2)
	t.set_color("font_color", "CheckButton", Color(0.93, 0.96, 0.93))
	return t

static func make_background() -> Control:
	var bg := ColorRect.new()
	bg.name = "FeltBackground"
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sh := Shader.new()
	sh.code = FELT_SHADER
	var m := ShaderMaterial.new()
	m.shader = sh
	m.set_shader_parameter("felt", COLORS.felt)
	m.set_shader_parameter("dark", COLORS.felt_dark)
	bg.material = m
	return bg

# Background behind everything, theme on the scene, title in gold. Call once from _ready.
static func apply(root: Control) -> void:
	root.theme = make_theme()
	var bg := make_background()
	root.add_child(bg)
	root.move_child(bg, 0)
