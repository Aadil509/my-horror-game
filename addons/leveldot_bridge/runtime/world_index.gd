extends Node
const Dispatcher := preload("res://addons/leveldot_bridge/runtime/event_dispatcher.gd")
const Levels := preload("res://addons/leveldot_bridge/runtime/levels/leveldot_levels.gd")
const Layout := preload("res://addons/leveldot_bridge/runtime/leveldot_layout.gd")
var dispatcher: RefCounted
var _logged_codes := {}
## Names find_entity has warned about (several entities share them).
var _shared_names_warned := {}
## False until the level's first physics step (or frame): LeveldotLevels then puts the player on a Player Start.
var _level_started := false
## True while Play Level is redirecting away from this bootstrap world: suspends Level Start and event ticks.
var _redirecting := false
## Bounded late player placement when a level has a Player Start but the player joins "player" after frame 1.
var _pending_start_id := ""
var _pending_start_name := ""
var _pending_place_waiting := false
var _pending_place_deadline_msec := 0
## Debug (0.7.1): print every connection as it is delivered to Godot's Output
## panel: "[Leveldot 3.20 s] Entry Trigger.OnEnter -> Main Door.Close". Set it from
## code (`world.get_node("LeveldotIndex").log_events = true`) or tick
## Project Settings > Leveldot Bridge > Debug > Log Events.
## With level logic (export 3.1) the left side can also read "signal Coin
## collected", "level start", "every 2 s" or "game" (raised or set from code),
## and the right side "signal Coin collected", "flag Alarm armed on" or (export
## 3.3) "level Cellar · Stairs":
##   [Leveldot 3.20 s] Coin 6.OnCollected -> signal Coin collected
##   [Leveldot 3.20 s] signal Coin collected -> flag Alarm armed on
## A flag line is printed when the flag really changes. The message of a
## "log" action is printed always, with or without Log Events:
##   [Leveldot 3.20 s] <message>
const LOG_SETTING := "leveldot_bridge/debug/log_events"
var log_events := false

func _ready() -> void:
	if not Engine.is_editor_hint():
		log_events = log_events or Layout.setting(LOG_SETTING, false) == true
		_ensure_dispatcher()
		# before the first physics step, so the player never moves (or touches a Level Exit) where
		# the scene left it; _process starts the level when no physics frame came first
		get_tree().physics_frame.connect(_start_level, CONNECT_ONE_SHOT)

func _start_level() -> void:
	if _level_started or not is_inside_tree():
		return
	_level_started = true
	var state: Dictionary = Levels._world_started(self)
	_redirecting = state.get("redirecting", false) == true
	_pending_place_waiting = state.get("pending_place", false) == true
	_pending_start_id = str(state.get("start_id", ""))
	_pending_start_name = str(state.get("start_name", ""))
	_pending_place_deadline_msec = Time.get_ticks_msec() + int(Levels.LATE_PLACE_SECONDS * 1000.0) if _pending_place_waiting else 0

func _end_redirect() -> void:
	_redirecting = false

func _tick_late_place() -> void:
	var world := get_parent() as Node3D
	if world == null or not is_inside_tree():
		_pending_place_waiting = false
		return
	if Levels._try_late_place(world, _pending_start_id):
		_pending_place_waiting = false
		return
	if Time.get_ticks_msec() >= _pending_place_deadline_msec:
		_pending_place_waiting = false
		Levels._warn_no_player(_pending_start_name)

## The name an object has in the level editor; a short id when unknown.
func entity_name(object_id: String) -> String:
	var entry: Variant = get_meta("leveldot_objects", {}).get(object_id)
	var known := str(entry.get("name", "")) if entry is Dictionary else ""
	return known if known != "" else object_id.substr(0, 8)
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and dispatcher != null:
		dispatcher.cancel_pending()
func _process(delta: float) -> void:
	if not Engine.is_editor_hint():
		_start_level()
		if _redirecting:
			return
		if _pending_place_waiting:
			_tick_late_place()
		_ensure_dispatcher()
		dispatcher.tick(delta)
func _ensure_dispatcher() -> void:
	if dispatcher != null: return
	dispatcher = Dispatcher.new()
	dispatcher.diagnostic_raised.connect(_log_event_diagnostic)
	dispatcher.signal_raised.connect(_log_signal)
	dispatcher.flag_changed.connect(_log_flag)
	dispatcher.log_requested.connect(_log_message)
	dispatcher.level_delivery = _go_to_level
	dispatcher.configure(get_meta("leveldot_event_links", []), _deliver_event, get_meta("leveldot_signals", []), get_meta("leveldot_flags", []))
func _log_event_diagnostic(message: String) -> void:
	var code := message.get_slice(":", 0)
	if _logged_codes.has(code): return
	_logged_codes[code] = true
	push_warning("Leveldot " + message)

## The name a level signal / flag has in the level editor; a short id when unknown.
func signal_name(signal_id: String) -> String:
	return _logic_name("leveldot_signals", signal_id)
func flag_name(flag_id: String) -> String:
	return _logic_name("leveldot_flags", flag_id)
func _logic_name(meta: String, id: String) -> String:
	for item: Variant in get_meta(meta, []):
		if item is Dictionary and item.get("id") == id and str(item.get("name", "")) != "": return str(item.name)
	return id.substr(0, 8)
## Who caused a delivered event, for a Log Events line.
func _source_text(event: Dictionary) -> String:
	if event.is_empty(): return "game"
	match event.get("source_kind", "output"):
		"signal": return "signal " + signal_name(str(event.get("source_signal_id", "")))
		"start": return "level start"
		"interval":
			var record: Dictionary = dispatcher.links.get(event.get("connection_id", ""), {}) if dispatcher != null else {}
			var seconds: Variant = record.get("interval_seconds")
			return "every %s s" % (String.num(float(seconds)) if seconds is int or seconds is float else "?")
	return "%s.%s" % [entity_name(str(event.get("source_entity_id", ""))), event.get("source_output", "?")]
func _stamp() -> String:
	return "[Leveldot %.2f s]" % (Time.get_ticks_msec() / 1000.0)
func _log_signal(signal_id: String, event: Dictionary) -> void:
	if log_events: print("%s %s -> signal %s" % [_stamp(), _source_text(event), signal_name(signal_id)])
func _log_flag(flag_id: String, value: bool, event: Dictionary) -> void:
	if log_events: print("%s %s -> flag %s %s" % [_stamp(), _source_text(event), flag_name(flag_id), "on" if value else "off"])
func _log_message(message: String, _event: Dictionary) -> void:
	print("%s %s" % [_stamp(), message])
## A "level" record (export 3.3): leave for its destination the way a
## Level Exit does. False when the level is unknown or a change is under way.
func _go_to_level(destination: Dictionary, event: Dictionary) -> bool:
	if log_events:
		var start := str(destination.get("start_name", "")) if destination.get("start_id") != null else "default start"
		print("%s %s -> level %s · %s" % [_stamp(), _source_text(event), destination.get("level_name", "?"), start if start != "" else "a Player Start"])
	return Levels.go_to(self, destination)
func receive_output(output: Variant, payload: Variant, entity_id: String) -> void:
	if _redirecting: return
	_ensure_dispatcher()
	var host := get_entity(entity_id)
	if host == null: return
	var ports: Dictionary = host.get("output_types")
	if not output is String and not output is StringName or not ports.has(str(output)):
		dispatcher.report("EVENT_OUTPUT_UNKNOWN: " + entity_id + "." + str(output))
		return
	if not _payload_valid(ports[str(output)], payload):
		dispatcher.report("EVENT_PAYLOAD_TYPE: output " + entity_id + "." + str(output))
		return
	var instance := get_entity_instance(entity_id)
	var context: Dictionary = instance.get_meta("leveldot_output_context", {}) if instance != null else {}
	dispatcher.emit_output(entity_id, str(output), payload, context)
func _deliver_event(event: Dictionary) -> bool:
	var host := get_entity(event.target_entity_id)
	var instance := get_entity_instance(event.target_entity_id)
	if host == null or instance == null:
		dispatcher.report("EVENT_TARGET_MISSING: " + event.target_entity_id)
		return false
	var inputs: Dictionary = host.get("input_types")
	if not inputs.has(event.target_input) or not instance.has_method("invoke_input"):
		dispatcher.report("EVENT_INPUT_UNKNOWN: " + event.target_entity_id + "." + event.target_input)
		return false
	var kind: String = inputs[event.target_input]
	if not _payload_valid(kind, event.payload):
		dispatcher.report("EVENT_PAYLOAD_TYPE: input " + event.target_entity_id + "." + event.target_input)
		return false
	var payload: Variant = event.payload
	if kind == "vector3" and payload is Array: payload = Vector3(payload[0], payload[1], payload[2])
	elif kind == "int": payload = int(payload)
	elif kind == "float": payload = float(payload)
	if log_events:  # before the entity acts, so its own prints follow this line
		print("%s %s -> %s.%s%s" % [_stamp(), _source_text(event),
			entity_name(event.target_entity_id), event.target_input, "" if payload == null else " (%s)" % str(payload)])
	var accepted := bool(instance.call("invoke_input", StringName(event.target_input), payload, event.context.duplicate(true)))
	if log_events and not accepted:
		print("[Leveldot] %s refused %s" % [entity_name(event.target_entity_id), event.target_input])
	return accepted
func _payload_valid(kind: String, value: Variant) -> bool:
	match kind:
		"void": return value == null
		"bool": return value is bool
		"int": return (value is int or value is float) and is_finite(float(value)) and floorf(float(value)) == float(value) and absf(float(value)) <= 9007199254740991.0
		"float": return (value is int or value is float) and is_finite(float(value))
		"string": return value is String
		"entity_ref": return value == null or value is String and get_entity(value) != null
		"vector3":
			if value is Vector3: return value.is_finite()
			if not value is Array or value.size() != 3: return false
			for n in value:
				if not (n is int or n is float) or not is_finite(float(n)) or absf(float(n)) > 3.402823e38: return false
			return true
	return false
## Runtime UUID lookup on LeveldotIndex. No names, array indices or source scripts.
## Returns null for deleted/excluded/unknown IDs and missing generated nodes.
func get_object(object_id: String) -> Node3D:
	return _resolve(object_id, "path")

func get_anchor(object_id: String) -> Marker3D:
	return _resolve(object_id, "anchor_path") as Marker3D

func get_collision(object_id: String) -> PhysicsBody3D:
	return _resolve(object_id, "collision_path") as PhysicsBody3D

func _resolve(object_id: String, field: String) -> Node3D:
	if not has_meta("leveldot_objects") or get_parent() == null:
		return null
	var objects: Dictionary = get_meta("leveldot_objects")
	var entry: Dictionary = objects.get(object_id, {})
	var path := NodePath(entry.get(field, NodePath("")))
	return null if path.is_empty() else get_parent().get_node_or_null(path) as Node3D

## The Node3D of a structural object group or of a collection (export 3.5): the one parent of the group's
## meshes, entities and, for a moving group, colliders. Move or turn it and they all follow; it
## keeps resolving after the group is renamed in the level editor. Null for an unknown id.
func get_group(group_id: String) -> Node3D:
	if not has_meta("leveldot_groups") or get_parent() == null:
		return null
	var entry: Dictionary = get_meta("leveldot_groups").get(group_id, {})
	var path := NodePath(entry.get("path", NodePath("")))
	return null if path.is_empty() else get_parent().get_node_or_null(path) as Node3D


## Every exported group's id, parents before their sub-groups.
func get_group_ids() -> PackedStringArray:
	return PackedStringArray(get_meta("leveldot_groups", {}).keys())


func get_entity(entity_id: String) -> Node3D:
	if not has_meta("leveldot_objects"): return null
	var entry: Dictionary = get_meta("leveldot_objects").get(entity_id, {})
	return get_object(entity_id) if entry.get("kind") == "entity" else null

## The running entity (its prefab, as get_entity_instance) that has `entity_name` in the
## level editor: `index.find_entity("Lift").invoke_input(&"Start", null, {})`. Like Godot's
## find_child, the first one in the export's order when several share the name (one warning
## per name says so; find_entities gives them all); null when none has it. A name changes
## when the level is edited; code that must survive a rename uses the id (Entity Details →
## Events → Copy game code writes it).
func find_entity(entity_name: String) -> Node3D:
	var id := find_entity_id(entity_name)
	return get_entity_instance(id) if id != "" else null

## Every running entity that has `entity_name` in the level editor, in the export's order
## (several coins, torches or doors may share one name): `for coin in index.find_entities("Coin"): …`.
## Empty when none has it; an entity the game freed is left out.
func find_entities(entity_name: String) -> Array[Node3D]:
	var result: Array[Node3D] = []
	for id in find_entity_ids(entity_name):
		var instance := get_entity_instance(id)
		if instance != null:
			result.append(instance)
	return result

## The id of the first entity named `entity_name` (as find_entity); "" when none is.
func find_entity_id(entity_name: String) -> String:
	var found := find_entity_ids(entity_name)
	if found.size() > 1 and not _shared_names_warned.has(entity_name):
		_shared_names_warned[entity_name] = true  # once: a game may call it every frame
		push_warning("Leveldot find_entity: %d entities are named \"%s\"; it gives the first. Use find_entities(\"%s\") for all of them, or rename them in the level editor." % [found.size(), entity_name, entity_name])
	return found[0] if not found.is_empty() else ""

## The ids of every entity named `entity_name`, in the export's order.
func find_entity_ids(entity_name: String) -> PackedStringArray:
	var found := PackedStringArray()
	var objects: Dictionary = get_meta("leveldot_objects", {})
	for id: String in objects:
		var entry: Variant = objects[id]
		if entry is Dictionary and entry.get("kind") == "entity" and str(entry.get("name", "")) == entity_name:
			found.append(id)
	return found

## The entity's running prefab; null when there is none or the game freed it
## (0.6.1: a pickup that called queue_free() no longer raises an error when a
## link targets it; the dispatcher reports EVENT_TARGET_MISSING).
func get_entity_instance(entity_id: String) -> Node3D:
	var host := get_entity(entity_id)
	if host == null:
		return null
	var instance: Variant = host.get("instance")
	if not is_instance_valid(instance) or (instance as Node).is_queued_for_deletion():
		return null
	return instance as Node3D


## Local opt-in debug snapshots; no payload or arbitrary context serialization.
func begin_debug_trace() -> void:
	_ensure_dispatcher()
	dispatcher.debug_trace.set_enabled(true)

func get_debug_trace() -> Dictionary:
	_ensure_dispatcher()
	# 1.1.0 only when an entry has the level-logic fields (see event_trace.gd).
	return {"trace_schema_version": "1.1.0" if dispatcher.debug_trace.is_extended() else "1.0.0", "source_project_id": get_meta("leveldot_source_project_id", ""),
		"source_scene_id": get_meta("leveldot_source_scene_id", ""), "export_schema_version": get_meta("leveldot_export_schema_version", ""),
		"level_sha256": get_meta("leveldot_level_sha256", ""), "clock": dispatcher.clock,
		"truncated_events": dispatcher.debug_trace.truncated_events, "events": dispatcher.debug_trace.snapshot()}

func save_debug_trace(path: String) -> Error:
	var json := JSON.stringify(get_debug_trace(), "  ") + "\n"
	if json.to_utf8_buffer().size() > 2097152: return ERR_INVALID_DATA
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null: return FileAccess.get_open_error()
	file.store_string(json)
	return file.get_error()
