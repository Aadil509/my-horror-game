@tool
extends "../leveldot_entity.gd"
## A built-in particle effect: smoke, fire, sparks, rain... Which one is set by the scene
## (fx_*.tscn); its settings come from effect_presets.gd, the table the level editor
## previews with, and arrive in apply_properties. Fire also gets a flickering light.
## Audio slots play on start, while emitting and on stop; a sound set to play on start does not
## play when the level opens with the effect already running, only after a stop and start.
## Its settings come from the preset table, not from @export. They keep Godot's own names where
## Godot has them; `emitting` is GPUParticles3D's (whether the effect runs when the level opens).

const LEVELDOT_CATEGORY := "Effects"
const LEVELDOT_EDITOR_SIZE := Vector3(0.4, 0.4, 0.4)
const Presets := preload("effect_presets.gd")
## Seconds the light takes to go out after Stop (and to come back on Start).
const LIGHT_FADE := 0.4
## Seconds `play_during` takes to fade in alongside `play_on_start` and fade out on Stop.
const AUDIO_FADE_IN := 0.15
const AUDIO_FADE_OUT := 0.4
const SILENT_DB := -80.0

## Which preset this scene shows (set in each fx_*.tscn). @export_storage keeps it in the scene
## without making it a setting of the entity; the price is no Inspector row in a copied scene.
@export_storage var preset := "smoke":
	set(value):
		preset = value
		if Engine.is_editor_hint() and particles != null:
			_build()
var values := {}
var particles: GPUParticles3D
## Fire's light (null when the preset or its settings have none).
var light: OmniLight3D
## Sparks' floor (null when the preset needs none).
var floor_field: GPUParticlesCollisionHeightField3D
## Audio players (created only for assigned slots).
var start_player: AudioStreamPlayer3D
var during_player: AudioStreamPlayer3D
var stop_player: AudioStreamPlayer3D
var _energy := 0.0
var _level := 1.0
var _phase := 0.0
## Game time the light has flickered for (follows pause and time scale).
var _time := 0.0
var _floor_offset := Vector3.ZERO
var _sound_volume := 0.0
var _audio_level := 0.0


## The preset's settings differ per preset and come from the shared effect_presets.gd table, which the
## level editor reads too, so they are kept in `values` instead of being @export variables. A real
## @export (one you add to a copy of this script) is a saved value like any other: it goes to
## apply_exports and stays out of the preset table.
func apply_properties(new_values: Dictionary) -> void:
	var exported := {}
	for info: Dictionary in get_property_list():
		if int(info.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE and int(info.usage) & PROPERTY_USAGE_EDITOR:
			exported[str(info.name)] = true
	var own := {}
	values = {}
	for key: Variant in new_values:
		if exported.has(str(key)):
			own[key] = new_values[key]
		else:
			values[key] = new_values[key].duplicate(true) if new_values[key] is Array or new_values[key] is Dictionary else new_values[key]
	apply_exports(own)
	if particles != null:
		_build()


func _ready() -> void:
	particles = GPUParticles3D.new()
	particles.name = "Particles"
	_phase = float(get_instance_id() % 6283) * 0.001
	_build()
	add_child(particles)


func _build() -> void:
	var issue := Presets.configure(particles, preset, values)
	if issue != "":
		push_error("Leveldot effect: " + issue)
		return
	particles.emitting = bool(values.get("emitting", true))
	_level = 1.0 if particles.emitting else 0.0
	var probe := OmniLight3D.new()
	_energy = Presets.configure_light(probe, preset, values)
	if _energy > 0.0:
		if light == null:
			light = probe
			light.name = "Light"
			add_child(light)
		else:
			probe.free()
			Presets.configure_light(light, preset, values)
	else:
		probe.free()
		if light != null:
			light.queue_free()
			light = null
	if Engine.is_editor_hint():
		# Editor preview only: live particles + static fire light, no collision/audio/process side effects
		if floor_field != null:
			floor_field.queue_free()
			floor_field = null
		set_process(false)
		set_notify_transform(false)
		if light != null:
			light.light_energy = _energy
		return
	var field := GPUParticlesCollisionHeightField3D.new()
	if Presets.configure_floor(field, preset, values):
		if floor_field != null:
			floor_field.queue_free()
		floor_field = field
		floor_field.name = "Floor"
		_floor_offset = field.position
		# straight down whatever way the effect is turned
		floor_field.top_level = true
		add_child(floor_field)
		_place_floor()
	else:
		field.free()
		if floor_field != null:
			floor_field.queue_free()
			floor_field = null
	_build_audio()
	set_process(light != null or during_player != null)
	set_notify_transform(floor_field != null)
	_update_light(0.0)
	_update_audio(0.0)


func _build_audio() -> void:
	var vol: Variant = values.get("sound_volume_db", 0.0)
	_sound_volume = clampf(float(vol), -80.0, 24.0) if (vol is int or vol is float) and is_finite(float(vol)) else 0.0
	var rng: Variant = values.get("sound_range", 12.0)
	var max_dist := clampf(float(rng), 0.5, 200.0) if (rng is int or rng is float) and is_finite(float(rng)) else 12.0
	var bus := _resolve_bus(str(values.get("sound_bus", "Master")))

	start_player = _sync_player(start_player, "SoundStart", values.get("play_on_start"), max_dist, bus)
	during_player = _sync_player(during_player, "SoundDuring", values.get("play_during"), max_dist, bus)
	stop_player = _sync_player(stop_player, "SoundStop", values.get("play_on_stop"), max_dist, bus)

	if during_player != null and not during_player.finished.is_connected(_on_during_finished):
		during_player.finished.connect(_on_during_finished)

	# On initial build: if emitting is already on, start play_during immediately
	# without firing play_on_start (so torches lit at level load don't all burst at once).
	if during_player != null:
		if particles.emitting:
			_audio_level = 1.0
			_apply_during_volume()
			if not during_player.playing:
				during_player.play()
		else:
			_audio_level = 0.0
			during_player.stop()
	else:
		_audio_level = 0.0


func _sync_player(existing: AudioStreamPlayer3D, node_name: String, source: Variant, max_dist: float, bus: StringName) -> AudioStreamPlayer3D:
	var stream := _load_audio_stream(source)
	if stream == null:
		if existing != null:
			existing.stop()
			existing.queue_free()
		return null
	var player := existing
	if player == null:
		player = AudioStreamPlayer3D.new()
		player.name = node_name
		add_child(player)
	player.stream = stream
	player.volume_db = _sound_volume
	player.max_distance = max_dist
	player.bus = bus
	return player


static func _load_audio_stream(source: Variant) -> AudioStream:
	if source is AudioStream:
		return source
	if source is String and source.begins_with("res://") and ResourceLoader.exists(source, "AudioStream"):
		return ResourceLoader.load(source, "AudioStream") as AudioStream
	return null


static func _resolve_bus(bus_name: String) -> StringName:
	var trimmed := bus_name.strip_edges()
	if trimmed != "" and AudioServer.get_bus_index(trimmed) >= 0:
		return StringName(trimmed)
	return &"Master"


func _on_during_finished() -> void:
	if during_player != null and particles != null and particles.emitting:
		during_player.play()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED and floor_field != null:
		_place_floor()


func _place_floor() -> void:
	if floor_field == null or not is_inside_tree():
		return
	floor_field.global_transform = Transform3D(Basis.IDENTITY, global_position + _floor_offset)


func _process(delta: float) -> void:
	_update_light(delta)
	_update_audio(delta)


func _update_light(delta: float) -> void:
	if light == null or particles == null:
		return
	_time += delta
	_level = move_toward(_level, 1.0 if particles.emitting else 0.0, delta / LIGHT_FADE)
	light.visible = _level > 0.0
	light.light_energy = _energy * _level * Presets.flicker(_time, _phase)


func _update_audio(delta: float) -> void:
	if during_player == null or particles == null:
		return
	var target := 1.0 if particles.emitting else 0.0
	var duration := AUDIO_FADE_IN if particles.emitting else AUDIO_FADE_OUT
	if delta > 0.0:
		_audio_level = move_toward(_audio_level, target, delta / maxf(duration, 0.001))
	_apply_during_volume()
	if not particles.emitting and _audio_level <= 0.0 and during_player.playing:
		during_player.stop()


func _apply_during_volume() -> void:
	if during_player == null:
		return
	if _audio_level <= 0.0001:
		during_player.volume_db = SILENT_DB
	else:
		during_player.volume_db = maxf(_sound_volume + linear_to_db(_audio_level), SILENT_DB)


func _set_emitting(on: bool) -> void:
	if particles == null or particles.emitting == on:
		return
	particles.emitting = on
	if on:
		if start_player != null:
			start_player.volume_db = _sound_volume
			start_player.play()
		if during_player != null:
			if start_player != null and not during_player.playing:
				_audio_level = 0.0
			elif not during_player.playing:
				_audio_level = 1.0
			_apply_during_volume()
			if not during_player.playing:
				during_player.play()
	else:
		if stop_player != null:
			stop_player.volume_db = _sound_volume
			stop_player.play()


## Starts emitting. Refused (false) until the particles are built, in _ready.
func start() -> bool:
	return _command_emitting(true)


## Stops emitting; what is in the air fades out. Refused until the particles are built.
func stop() -> bool:
	return _command_emitting(false)


## Starts it when stopped, stops it when running. Refused until the particles are built.
func toggle() -> bool:
	return particles != null and _command_emitting(not particles.emitting)


func _command_emitting(on: bool) -> bool:
	if particles == null:
		return false
	_set_emitting(on)
	return true


func _is_emitting() -> bool:
	return particles != null and particles.emitting
