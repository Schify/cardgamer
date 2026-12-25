extends VBoxContainer
# The settings controls (cards, sound, display) as one reusable block: used by the Settings screen and by the in-game menu.
# Everything is saved immediately. `touch` lists the controls that should get a comfortable minimum height.

var touch: Array = []
var _skin_pick: OptionButton
var _skin_ids: Array = []
var _pack_status: Label
var _web_cb = null              # keeps the JavaScript callback alive (web build only)
var snd_enabled: CheckButton
var snd_volume: HSlider
var snd_turn: CheckButton
var zoom_slider: HSlider

func _ready() -> void:
	add_theme_constant_override("separation", 8)
	_build_cards()
	_build_sound()
	_build_display()
	_build_connection()
	fit()

func fit() -> void:
	for c in touch:
		c.custom_minimum_size.y = 44.0 * UI.k

func _wide(c: Control) -> void:
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	touch.append(c)

func _header(text: String) -> void:
	add_child(HSeparator.new())
	var l := Label.new()
	l.text = text
	l.modulate = Color(1, 1, 1, 0.6)
	add_child(l)

func _note(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.modulate = Color(1, 1, 1, 0.7)
	add_child(l)
	return l

# ---------------------------------------------------------------- card artwork
func _build_cards() -> void:
	_header("Cards")
	_skin_pick = OptionButton.new()
	_skin_pick.item_selected.connect(func(i): AssetStore.set_skin("std", str(_skin_ids[i])))
	add_child(_skin_pick)
	_wide(_skin_pick)
	var imp := Button.new()
	imp.text = "Import card or sound pack…"
	imp.pressed.connect(_import_pressed)
	add_child(imp)
	_wide(imp)
	var clr := Button.new()
	clr.text = "Clear packs downloaded from hosts"
	clr.pressed.connect(func():
		AssetStore.clear_cache()
		refresh_skins()
		_pack_status.text = "Downloaded packs removed.")
	add_child(clr)
	_wide(clr)
	_pack_status = _note("Standard cards are shown with the artwork you pick here; other players are not affected.")
	get_window().files_dropped.connect(_on_files_dropped)
	refresh_skins()

func refresh_skins() -> void:
	_skin_pick.clear()
	_skin_ids.clear()
	var cur := str(AssetStore.skin.get("std", "std"))
	for s in AssetStore.skins_for("std"):
		_skin_pick.add_item("Standard cards: %s" % s.name)
		_skin_ids.append(s.id)
		if s.id == cur:
			_skin_pick.select(_skin_ids.size() - 1)

func _import_pressed() -> void:
	if OS.has_feature("web"):
		_web_pick()
	elif DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Import pack", "", "", false, DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
			PackedStringArray(["*.cgpack,*.zip;Packs"]), func(ok, paths, _f): if ok: _on_files_dropped(paths))
	else:
		_pack_status.text = "Drop a .cgpack or .zip file onto the window."

func _on_files_dropped(paths: PackedStringArray) -> void:
	for p in paths:
		_report(AssetStore.import_file(p))

func _report(r: Dictionary) -> void:
	_pack_status.text = ("Imported %s." % r.get("id", "pack")) if r.get("ok", false) else "Import failed: %s" % r.get("error", "invalid pack")
	refresh_skins()

# Web: a temporary <input type=file> through JavaScriptBridge. UNTESTED in a browser.
func _web_pick() -> void:
	_web_cb = JavaScriptBridge.create_callback(func(args): _report(AssetStore.install_bytes(Marshalls.base64_to_raw(str(args[0])), "", AssetStore.USER_DIR)))
	JavaScriptBridge.get_interface("window").cgPackCb = _web_cb
	JavaScriptBridge.eval("""
		(function(){ var i=document.createElement('input'); i.type='file'; i.accept='.cgpack,.zip';
		i.onchange=function(){ var f=i.files[0]; if(!f) return; f.arrayBuffer().then(function(b){
			var u=new Uint8Array(b), s=''; for(var k=0;k<u.length;k+=8192) s+=String.fromCharCode.apply(null,u.subarray(k,k+8192));
			window.cgPackCb(btoa(s)); }); }; i.click(); })();""")

# ---------------------------------------------------------------- sound
func _build_sound() -> void:
	_header("Sound")
	snd_enabled = CheckButton.new()
	snd_enabled.text = "Sound effects"
	snd_enabled.button_pressed = Sfx.enabled
	snd_enabled.toggled.connect(func(v): Sfx.set_enabled(v))
	add_child(snd_enabled)
	_wide(snd_enabled)
	snd_volume = HSlider.new()
	snd_volume.min_value = 0.0
	snd_volume.max_value = 1.0
	snd_volume.step = 0.05
	snd_volume.value = Sfx.volume
	snd_volume.value_changed.connect(func(v): Sfx.set_volume(v))
	snd_volume.drag_ended.connect(func(_c): Sfx.play("tick"))      # a sample at the new level
	add_child(snd_volume)
	_wide(snd_volume)
	snd_turn = CheckButton.new()
	snd_turn.text = "Sound when it is my turn"
	snd_turn.button_pressed = Sfx.your_turn
	snd_turn.toggled.connect(func(v): Sfx.set_your_turn(v))
	add_child(snd_turn)
	_wide(snd_turn)
	var test := Button.new()
	test.text = "Play test sound"
	test.pressed.connect(func(): Sfx.play("notify"))
	add_child(test)
	_wide(test)

# ---------------------------------------------------------------- connection
var policy_pick: OptionButton
var relay_drags_check: CheckButton
func _build_connection() -> void:
	_header("Connection")
	policy_pick = OptionButton.new()
	policy_pick.add_item("Automatic (direct if possible, relay if needed)")
	policy_pick.add_item("Always through the relay (TURN)")
	policy_pick.add_item("Direct only (never the relay)")
	policy_pick.selected = ["auto", "relay", "direct"].find(RTCManager.ice_policy)
	policy_pick.item_selected.connect(func(i): Session.set_policy(["auto", "relay", "direct"][i]))
	add_child(policy_pick)
	_wide(policy_pick)
	_note("Applies to links made from now on. 'Always through the relay' is the way to test your TURN server: the player list then shows 'relay' with certainty. In automatic mode the list can only guess from the ping.")
	relay_drags_check = CheckButton.new()
	relay_drags_check.text = "Share live card dragging over relay links"
	relay_drags_check.button_pressed = Session.relay_drags
	relay_drags_check.toggled.connect(func(v): Session.set_relay_drags(v))
	add_child(relay_drags_check)
	_wide(relay_drags_check)
	_note("Dragging is the chattiest traffic. Off: it is not sent over relayed links (moves still are).")

# ---------------------------------------------------------------- display
func _build_display() -> void:
	_header("Display")
	zoom_slider = HSlider.new()
	zoom_slider.min_value = UI.ZOOM_MIN
	zoom_slider.max_value = UI.ZOOM_MAX
	zoom_slider.step = 0.05
	zoom_slider.value = UI.zoom
	zoom_slider.drag_ended.connect(func(changed): if changed: UI.set_zoom(zoom_slider.value))
	add_child(zoom_slider)
	_wide(zoom_slider)
	_note("Interface size (also Ctrl + / Ctrl - / Ctrl 0).")
