extends Node
# Sound playback and sound settings. Sounds come from asset packs (AssetStore.sound), the Lua API is g:sound(name).
#   Sfx.play("notify")        Sfx.enabled / Sfx.volume (0..1) / Sfx.your_turn   are saved in user://settings.cfg
# Everything is safe to call without an audio device (headless runs use the dummy driver).
const SETTINGS := "user://settings.cfg"
const VOICES := 8
const MIN_GAP_MSEC := 60            # the same sound is not restarted faster than this (a script cannot machine-gun)

var enabled := true
var volume := 0.8
var your_turn := true               # play "your_turn" when the game waits for this player
var played: Array = []              # names of the last sounds played (for tests), newest last

var _players: Array = []
var _next := 0
var _last := {}

func _ready() -> void:
	for i in VOICES:
		var p := AudioStreamPlayer.new()
		add_child(p)
		_players.append(p)
	_load()

# vol: the script's own volume 0..1 (-1 = default)
func play(name: String, vol := -1.0) -> bool:
	if not enabled or volume <= 0.0:
		return false
	var now := Time.get_ticks_msec()
	if _last.has(name) and now - int(_last[name]) < MIN_GAP_MSEC:
		return false
	var st := AssetStore.sound(name)
	if st == null:
		return false
	_last[name] = now
	var p: AudioStreamPlayer = _players[_next]
	_next = (_next + 1) % VOICES
	p.stream = st
	p.volume_db = linear_to_db(clampf(volume * (1.0 if vol < 0.0 else clampf(vol, 0.0, 1.0)), 0.0001, 1.0))
	p.play()
	played.append(name)
	if played.size() > 32:
		played.pop_front()
	return true

func set_enabled(v: bool) -> void:
	enabled = v
	_save()

func set_volume(v: float) -> void:
	volume = clampf(v, 0.0, 1.0)
	_save()

func set_your_turn(v: bool) -> void:
	your_turn = v
	_save()

func _load() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS) != OK:
		return
	enabled = bool(cfg.get_value("sound", "enabled", true))
	volume = clampf(float(cfg.get_value("sound", "volume", 0.8)), 0.0, 1.0)
	your_turn = bool(cfg.get_value("sound", "your_turn", true))

func _save() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	cfg.set_value("sound", "enabled", enabled)
	cfg.set_value("sound", "volume", volume)
	cfg.set_value("sound", "your_turn", your_turn)
	cfg.save(SETTINGS)
