extends Control
# The game log (Game menu > Game log, or the L key): what happened, oldest at the top, newest at the bottom.
# It shows what the host sent (ops "logall" / "log"); the host only sends entries this player may see.
# Live: new entries appear while it is open; if you have scrolled up to read older ones it stays where you are.

signal closed

var view                              # the TableView: view._log (Array of {id, text, kind, by, stage}), signal log_added
var _panel: PanelContainer
var _scroll: ScrollContainer
var _rows: VBoxContainer
var _filter: OptionButton
var _latest: Button
var _copy_btn: Button
var _kinds: Array = []                # kinds in the order the filter lists them (index 0 = all)
var _follow := true
var shown := 0                        # rows currently built (for tests)

const KIND_COLORS := {"play": Color(0.6, 0.8, 1.0), "trick": Color(0.7, 0.9, 0.6), "score": Color(1.0, 0.85, 0.5),
	"pass": Color(0.8, 0.7, 1.0), "msg": Color(1, 1, 1, 0.9), "private": Color(0.8, 0.7, 1.0)}

func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.gui_input.connect(func(e): if e is InputEventMouseButton and e.pressed: close())
	add_child(dim)
	_panel = PanelContainer.new()
	add_child(_panel)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	_panel.add_child(col)
	var top := HBoxContainer.new()
	col.add_child(top)
	var title := Label.new()
	title.text = "Game log"
	title.add_theme_font_size_override("font_size", 20)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(title)
	_filter = OptionButton.new()
	_filter.item_selected.connect(func(_i): _rebuild())
	top.add_child(_filter)
	var cp := Button.new()
	cp.text = "Copy log"
	cp.pressed.connect(func():
		var lines := PackedStringArray()
		for e in _entries():
			if _wanted(e):
				lines.append(str(e.text))
		load("res://scenes/clip.gd").copy("\n".join(lines)))
	_copy_btn = cp
	var x := Button.new()
	x.text = "Close"
	x.pressed.connect(close)
	top.add_child(x)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(_scroll)
	_rows = VBoxContainer.new()
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 3)
	_scroll.add_child(_rows)
	_latest = Button.new()
	_latest.text = "Jump to latest"
	_latest.visible = false
	_latest.pressed.connect(func(): _follow = true; _to_bottom())
	col.add_child(_latest)
	col.add_child(_copy_btn)
	_scroll.get_v_scroll_bar().value_changed.connect(_scrolled)
	_rebuild()
	_fit()
	get_viewport().size_changed.connect(_fit)
	UI.changed.connect(_fit)
	if view != null:
		view.log_added.connect(_on_added)

func close() -> void:
	closed.emit()
	queue_free()

func _input(e: InputEvent) -> void:
	if e.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		close()

func _fit() -> void:
	var vp := get_viewport_rect().size
	_panel.size = Vector2(clampf(vp.x - 24.0, 260.0, 640.0 * UI.k), vp.y - 24.0)
	_panel.position = ((vp - _panel.size) * 0.5).floor()

func _entries() -> Array:
	return view._log if view != null else []

func _wanted(e: Dictionary) -> bool:
	var i := _filter.selected
	return i <= 0 or i >= _kinds.size() or str(e.kind) == _kinds[i]

# the filter lists "Everything" and the kinds that occur; rebuilt only when a new kind shows up
func _sync_filter() -> bool:
	var seen: Array = ["all"]
	for e in _entries():
		if not seen.has(str(e.kind)):
			seen.append(str(e.kind))
	if seen.size() == _kinds.size():
		return false
	var keep: String = _kinds[_filter.selected] if _filter.selected > 0 and _filter.selected < _kinds.size() else "all"
	_kinds = seen
	_filter.clear()
	for k in _kinds:
		_filter.add_item("Everything" if k == "all" else str(k).capitalize())
	_filter.select(maxi(_kinds.find(keep), 0))
	return true

func _row(e: Dictionary) -> Control:
	if str(e.kind) == "round":
		var h := Label.new()
		h.text = str(e.text)
		h.add_theme_font_size_override("font_size", 16)
		h.modulate = Color(1, 0.9, 0.6)
		return h
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var tag := Label.new()
	tag.text = str(e.kind)
	tag.custom_minimum_size.x = 56.0 * UI.k
	tag.modulate = Color(KIND_COLORS.get(str(e.kind), Color(1, 1, 1, 0.55)))
	tag.modulate.a = 0.8
	row.add_child(tag)
	var l := Label.new()
	l.text = str(e.text)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	return row

func _rebuild() -> void:
	_sync_filter()
	for c in _rows.get_children():
		c.queue_free()
	shown = 0
	for e in _entries():
		if _wanted(e):
			_rows.add_child(_row(e))
			shown += 1
	if _entries().is_empty():
		var l := Label.new()
		l.text = "Nothing has happened yet."
		l.modulate = Color(1, 1, 1, 0.6)
		_rows.add_child(l)
	_follow = true
	_to_bottom.call_deferred()

func _on_added(e: Dictionary) -> void:
	if _sync_filter():
		_rebuild()
		return
	if _wanted(e):
		if shown == 0:
			for c in _rows.get_children():
				c.queue_free()
		_rows.add_child(_row(e))
		shown += 1
		if _follow:
			_to_bottom.call_deferred()
		else:
			_latest.visible = true

func _to_bottom() -> void:
	await get_tree().process_frame
	if _scroll != null and is_instance_valid(_scroll):
		_scroll.scroll_vertical = int(_scroll.get_v_scroll_bar().max_value)
		_latest.visible = false

func _scrolled(_v: float) -> void:
	var bar := _scroll.get_v_scroll_bar()
	_follow = bar.value >= bar.max_value - bar.page - 8.0
	if _follow:
		_latest.visible = false
