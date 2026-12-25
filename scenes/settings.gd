extends Control
# Settings screen: the settings panel in the usual Scroll > Center > column shape. Back returns to the menu.

var _col: VBoxContainer
var panel: VBoxContainer
var _touch: Array = []

func _ready() -> void:
	load("res://scenes/menu_style.gd").apply(self)
	var scroll := ScrollContainer.new()
	scroll.set_anchors_preset(Control.PRESET_FULL_RECT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(center)
	_col = VBoxContainer.new()
	_col.add_theme_constant_override("separation", 8)
	center.add_child(_col)
	var title := Label.new()
	title.text = "Settings"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 28)
	_col.add_child(title)
	panel = load("res://scenes/settings_panel.gd").new()
	_col.add_child(panel)
	_touch = panel.touch               # same list: the tests and _fit look at it
	var back := Button.new()
	back.text = "Back"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/menu.tscn"))
	_col.add_child(back)
	back.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_touch.append(back)
	_fit()
	get_viewport().size_changed.connect(_fit)
	UI.changed.connect(_fit)

func _fit() -> void:
	var vp := get_viewport_rect().size
	_col.custom_minimum_size.x = clampf(vp.x - 32.0, 240.0, 560.0 * UI.k)
	panel.fit()
	for c in _touch:
		c.custom_minimum_size.y = 44.0 * UI.k

# forwarded for the tests
var snd_enabled: CheckButton:
	get: return panel.snd_enabled
var snd_volume: HSlider:
	get: return panel.snd_volume
var snd_turn: CheckButton:
	get: return panel.snd_turn
var skin_pick: OptionButton:
	get: return panel._skin_pick
