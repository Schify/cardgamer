extends Control
# "Arrange my hand": small panel opened from the game menu. Drag the suit chips into the order you want, choose
# rank direction and whether rank or suit counts first, then sort once or keep the hand sorted as cards arrive.
# The host applies the rule to the player's own hand only; nobody else is told about it.

const HandRule := preload("res://scenes/hand_rule.gd")
signal closed

var view                         # the TableView
var _state: Dictionary
var _spec: Dictionary
var _keys_box: VBoxContainer
var _row: HBoxContainer
var _panel: PanelContainer
var _keep: CheckButton

# a suit chip that can be picked up and dropped between the others
class Chip extends Button:
	var index := 0
	func _get_drag_data(_at: Vector2):
		var p := Button.new()
		p.text = text
		p.custom_minimum_size = size
		set_drag_preview(p)
		return {"chip": index}

class ChipRow extends HBoxContainer:
	signal moved(from: int, to: int)
	func _can_drop_data(_at: Vector2, data) -> bool:
		return data is Dictionary and data.has("chip")
	func _drop_data(at: Vector2, data) -> void:
		var to := 0
		for c in get_children():
			if at.x > c.position.x + c.size.x * 0.5:
				to = c.get_index() + 1
		var from := int(data.chip)
		moved.emit(from, to - 1 if to > from else to)

func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.gui_input.connect(func(e): if e is InputEventMouseButton and e.pressed: close())
	add_child(dim)
	_spec = view.arrange_spec()
	_state = HandRule.with_suits(HandRule.load_state(GameEngine.game_id, _spec), view.seen_suits(), _spec)
	_panel = PanelContainer.new()
	add_child(_panel)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	_panel.add_child(col)
	var title := Label.new()
	title.text = "Arrange my hand"
	title.add_theme_font_size_override("font_size", 20)
	col.add_child(title)
	var hint := Label.new()
	hint.text = "Drag the suits into your order. Only you see this; the host keeps your order for you."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.modulate = Color(1, 1, 1, 0.7)
	hint.custom_minimum_size = Vector2(260, 0)
	col.add_child(hint)
	_row = ChipRow.new()
	_row.add_theme_constant_override("separation", 6)
	_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_row.moved.connect(func(f: int, t: int): _state = HandRule.move_suit(_state, f, t, _spec); _rebuild())
	var has_suit := false
	for k in HandRule.offered_keys(_spec):
		has_suit = has_suit or k.kind == "suit"
	_row.visible = has_suit
	col.add_child(_row)
	_keys_box = VBoxContainer.new()
	col.add_child(_keys_box)
	var opts := HFlowContainer.new()
	col.add_child(opts)
	if has_suit:
		var alt := Button.new()
		alt.text = "Alternate colours"
		alt.pressed.connect(func(): _state = HandRule.alternate(_state, _spec); _rebuild())
		opts.add_child(alt)
	for p in (_spec.get("presets", []) as Array):    # ready-made orders the game offers
		if p is Dictionary and p.get("label") is String and p.get("rule") is Array:
			var pb := Button.new()
			pb.text = str(p.label)
			pb.pressed.connect(func():
				view.send_sort_rule(p.rule, not _keep.button_pressed)
				close())
			opts.add_child(pb)
	_keep = CheckButton.new()
	_keep.text = "Keep sorted as cards arrive"
	_keep.button_pressed = _state.keep
	_keep.toggled.connect(func(v): _state.keep = v)
	col.add_child(_keep)
	var buttons := HFlowContainer.new()
	col.add_child(buttons)
	var go := Button.new()
	go.text = "Sort my hand"
	go.pressed.connect(_apply)
	buttons.add_child(go)
	var off := Button.new()
	off.text = "Stop sorting automatically"
	off.pressed.connect(func():
		HandRule.save_state(GameEngine.game_id, _state, false, _spec)
		view.send_sort_rule([])
		close())
	buttons.add_child(off)
	var x := Button.new()
	x.text = "Close"
	x.pressed.connect(close)
	buttons.add_child(x)
	_rebuild()
	get_viewport().size_changed.connect(_fit)
	_fit.call_deferred()

func _rebuild() -> void:
	for c in _row.get_children():
		c.queue_free()
	for i in _state.suits.size():
		var b := Chip.new()
		b.index = i
		b.text = HandRule.symbol(str(_state.suits[i]), _spec)
		b.add_theme_font_size_override("font_size", 28)
		b.custom_minimum_size = Vector2(52, 52)
		b.tooltip_text = str(_state.suits[i])
		_row.add_child(b)
	for c in _keys_box.get_children():
		c.queue_free()
	var first := true
	for i in _state.keys.size():
		var k: Dictionary = _state.keys[i]
		var line := HBoxContainer.new()
		var on := CheckBox.new()
		on.text = HandRule.label_of(k.name, _spec)
		on.button_pressed = k.on
		on.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		on.toggled.connect(func(v): _state.keys[i].on = v)
		line.add_child(on)
		var dir := Button.new()
		dir.text = "high → low" if k.dir == "desc" else "low → high"
		dir.pressed.connect(func(): _state.keys[i].dir = "asc" if _state.keys[i].dir == "desc" else "desc"; _rebuild())
		line.add_child(dir)
		var up := Button.new()
		up.text = "▲"
		up.disabled = i == 0
		up.pressed.connect(func(): _state = HandRule.move_key(_state, i, i - 1, _spec); _rebuild())
		line.add_child(up)
		_keys_box.add_child(line)

func _apply() -> void:
	HandRule.save_state(GameEngine.game_id, _state, _keep.button_pressed, _spec)
	view.send_sort_rule(HandRule.build(_state, _spec), not _keep.button_pressed)
	close()

func _fit() -> void:
	var vp := get_viewport_rect().size
	_panel.reset_size()
	_panel.position = ((vp - _panel.size) / 2.0).max(Vector2.ZERO)

func close() -> void:
	closed.emit()
	queue_free()

func _input(e: InputEvent) -> void:
	if e.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		close()
