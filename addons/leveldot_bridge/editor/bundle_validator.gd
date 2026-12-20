@tool
extends RefCounted
const ShaderGuard := preload("shader_guard.gd")  # the one path rule of shader bindings
## Plain JSON contract validation before path access, node mapping or physics.
## Unknown fields are preserved; only fields consumed by the bridge are checked.
## The only export schema this bridge builds. A bundle with another version was written
## by another Leveldot version and is refused, whatever its content.
const SCHEMA_VERSION := "3.5.0"
const ACTION := " Re-export the complete bundle from Leveldot Editor, reimport world.glb, then Refresh Level."
const UUID_PATTERN := "^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$"
## Event record fields: the fields each trigger kind (`source_kind`, default
## "output") and each action kind (`target_kind`, default "input") owns.
const SOURCE_FIELDS := {"output": ["source_entity_id", "source_output"], "signal": ["source_signal_id"], "start": [], "interval": ["interval_seconds"]}
const TARGET_FIELDS := {"input": ["target_entity_id", "target_input"], "signal": ["target_signal_id"], "log": ["message"], "flag": ["target_flag_id", "flag_op"], "level": ["target_level"]}
## The built-in decal and the kind of each of its values the bridge reads.
const DECAL_TYPE := "leveldot.decal"
const DECAL_KINDS := {"texture": "asset_ref", "modulate": "color", "albedo_mix": "float", "normal_fade": "float", "upper_fade": "float", "lower_fade": "float"}

static func _uuid(value: Variant) -> bool:
	return value is String and RegEx.create_from_string(UUID_PATTERN).search(value) != null

static func _text(value: Variant) -> bool:
	return value is String and not value.strip_edges().is_empty()

static func _vector(value: Variant, count: int) -> bool:
	if not value is Array or value.size() != count:
		return false
	for number in value:
		if not (number is int or number is float) or not is_finite(float(number)) or absf(float(number)) > 3.402823e38:
			return false
	return true

static func _error(errors: PackedStringArray, code: String, field: String, detail: String) -> void:
	errors.append("%s %s: %s.%s" % [code, field, detail, ACTION])

## One X402 when the manifest or level.json is not of SCHEMA_VERSION, else nothing.
static func version_errors(manifest: Dictionary, level: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	for document in [manifest, level]:
		var version: Variant = document.get("export_schema_version")
		if not version is String or version != SCHEMA_VERSION:
			_error(errors, "X402", "export_schema_version", "this bundle (%s) was written by another Leveldot version; this bridge reads %s" % [str(version), SCHEMA_VERSION])
			break
	return errors


static func validate(manifest: Dictionary, level: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	errors = version_errors(manifest, level)
	if not errors.is_empty():
		return errors
	for field in ["source_project_id", "source_scene_id"]:
		if not _uuid(level.get(field)) or not _uuid(manifest.get(field)):
			_error(errors, "P002", field, "expected UUID strings in manifest and level")
		elif level[field] != manifest[field]:
			_error(errors, "X402", field, "manifest and level come from different exports")
	if not _text(manifest.get("generator")) or not _text(manifest.get("source_format_version")):
		_error(errors, "P001", "manifest", "generator and source_format_version must be non-empty strings")
	if level.get("glb") != "world.glb":
		_error(errors, "P001", "glb", "must be the local bundle filename world.glb; external paths are refused")
	for field in ["project_name", "glb_root_node", "object_id_extras_key"]:
		if not _text(level.get(field)):
			_error(errors, "P001", field, "expected a non-empty string")
	if level.get("units") != "meters" or level.get("coordinate_system") != "right_handed_y_up":
		_error(errors, "P001", "coordinates", "only meters / right_handed_y_up is supported")
	if not level.get("event_links") is Array:
		_error(errors, "P001", "event_links", "expected an array")
	var hashes: Variant = manifest.get("artifact_hashes")
	if not hashes is Dictionary:
		_error(errors, "P001", "artifact_hashes", "expected a dictionary with world.glb and level.json hashes")
	else:
		for file in ["world.glb", "level.json"]:
			var digest: Variant = hashes.get(file)
			if not digest is String or RegEx.create_from_string("^sha256:[0-9a-f]{64}$").search(digest) == null:
				_error(errors, "P001", "artifact_hashes." + file, "expected sha256: followed by 64 lowercase hexadecimal digits")
	if not level.get("objects") is Array:
		_error(errors, "P001", "objects", "expected an array of geometry objects")
		return errors
	var ids := {}
	for item in level.objects:
		if not item is Dictionary:
			_error(errors, "P001", "objects", "every entry must be a dictionary")
			continue
		var label := "objects[%s]" % str(item.get("id", "?"))
		if not _uuid(item.get("id")) or ids.has(item.get("id")):
			_error(errors, "P002", label, "invalid or duplicate UUID")
		else:
			ids[item.id] = true
		if item.get("kind") != "geometry" or not _text(item.get("name")):
			_error(errors, "P001", label, "expected geometry kind and non-empty name")
		var node_name: Variant = item.get("glb_node")
		if not node_name is String or RegEx.create_from_string("^[A-Za-z0-9_-]+$").search(node_name) == null:
			_error(errors, "P001", label + ".glb_node", "expected an exact exported node name without paths or wildcards")
		var policy: Variant = item.get("collision_policy")
		if policy is String and policy == "rigid_body":
			_validate_physics(item.get("physics"), label, errors)
		elif not item.get("collision_policy") in ["none", "generated_static"]:
			_error(errors, "X402", label + ".collision_policy", "unsupported value %s; choose None, Generated Static or Physics Body in Leveldot Editor" % str(item.get("collision_policy")))
		if item.has("visible_in_game") and not item.visible_in_game is bool:
			_error(errors, "P001", label + ".visible_in_game", "expected true or false")
		var transform: Variant = item.get("transform")
		if not transform is Dictionary:
			_error(errors, "P001", label + ".transform", "expected position, rotation_quaternion and scale")
			continue
		if not _vector(transform.get("position"), 3):
			_error(errors, "P001", label + ".position", "expected three finite float32 coordinates")
		if not _vector(transform.get("scale"), 3):
			_error(errors, "P001", label + ".scale", "expected three finite non-zero scale components")
		else:
			for number in transform.scale:
				if float(number) == 0.0:
					_error(errors, "P001", label + ".scale", "scale components must be non-zero")
					break
		if not _vector(transform.get("rotation_quaternion"), 4):
			_error(errors, "P001", label + ".rotation_quaternion", "expected four finite components")
		else:
			var norm := 0.0
			for number in transform.rotation_quaternion:
				norm += float(number) * float(number)
			if absf(norm - 1.0) > 0.002:
				_error(errors, "P001", label + ".rotation_quaternion", "quaternion must be normalized")
	var entities: Variant = level.get("entities", [])
	if not level.has("entities"):
		_error(errors, "P001", "entities", "expected an explicit entities array")
	if not entities is Array:
		_error(errors, "P001", "entities", "expected an array")
	else:
		var entity_ids := {}
		for item in entities:
			if item is Dictionary and _uuid(item.get("id")): entity_ids[item.id] = true
		for item in entities:
			_validate_entity(item, ids, entity_ids, errors)
	var materials: Variant = level.get("materials", [])
	if not materials is Array:
		_error(errors, "P001", "materials", "expected an array")
	else:
		for item in materials:
			# the name may be empty (the exporter writes "" for an unnamed asset; the schema allows it)
			if not item is Dictionary or not _uuid(item.get("id")) or not item.get("name") is String or not item.get("path") is String:
				_error(errors, "P001", "materials", "entries need UUID, name and path strings")
				continue
			if ids.has(item.id):
				_error(errors, "P002", "materials", "duplicate UUID " + item.id)
			ids[item.id] = true
			if not item.path.begins_with("assets/") or item.path.contains("..") or item.path.contains("\\") or item.path.contains(":"):
				_error(errors, "P001", "materials.path", "expected a project-relative path under assets/")
	if level.has("surface_heights"):
		var records: Variant = level.surface_heights
		var filename := RegEx.create_from_string("^leveldot_height_[0-9a-f]{64}\\.(png|jpe?g|webp)\\z")
		var seen := {}
		if not records is Array or records.is_empty():
			_error(errors, "P001", "surface_heights", "expected a non-empty array")
		else:
			for item in records:
				if not item is Dictionary or not _uuid(item.get("object_id")) or not _number(item.get("surface")) or item.surface < 0 or floor(item.surface) != item.surface or not _number(item.get("scale")) or item.scale <= 0 or not item.get("texture") is String or filename.search(item.texture) == null:
					_error(errors, "P001", "surface_heights", "invalid surface, scale or content-addressed texture")
					break
				var key := "%s:%s" % [item.object_id, item.surface]
				if seen.has(key):
					_error(errors, "P002", "surface_heights", "duplicate surface binding")
				seen[key] = true
	if level.has("surface_shaders"):  # game shaders bound to GLB surfaces (ADR-346)
		var shaders: Variant = level.surface_shaders
		var seen_shaders := {}
		if not shaders is Array or shaders.is_empty():
			_error(errors, "P001", "surface_shaders", "expected a non-empty array")
		else:
			for item in shaders:
				if not item is Dictionary or not _uuid(item.get("object_id")) or not _number(item.get("surface")) or item.surface < 0 or floor(item.surface) != item.surface \
						or not ShaderGuard.is_shader_path(item.get("shader")) \
						or not item.get("uniforms") is Array:
					_error(errors, "P001", "surface_shaders", "invalid object, surface, shader path or uniforms")
					break
				var shader_key := "%s:%s" % [item.object_id, item.surface]
				if seen_shaders.has(shader_key):
					_error(errors, "P002", "surface_shaders", "duplicate surface binding")
				seen_shaders[shader_key] = true
				var uniform_names := {}
				for uniform in item.uniforms:
					if not shader_uniform_valid(uniform) or uniform_names.has(uniform.name):
						_error(errors, "P001", "surface_shaders.uniforms", "invalid or duplicate uniform")
						break
					uniform_names[uniform.name] = true
	if level.has("decal_textures"):  # material ids of the decal pictures in world.glb
		var pictures: Variant = level.decal_textures
		var seen := {}
		if not pictures is Array or pictures.is_empty():
			_error(errors, "P001", "decal_textures", "expected a non-empty array of material UUIDs")
		else:
			for id in pictures:
				if not _uuid(id) or seen.has(id):
					_error(errors, "P001", "decal_textures", "expected unique material UUIDs")
					break
				seen[id] = true
	if level.has("models"):  # the props' model files, copied beside level.json
		var models: Variant = level.models
		if not models is Array or models.is_empty():
			_error(errors, "P001", "models", "expected a non-empty array of models")
		else:
			var seen_models := {}
			for item in models:
				if not item is Dictionary or not _uuid(item.get("id")) or not item.get("name") is String or not item.get("path") is String or seen_models.has(item.get("id")):
					_error(errors, "P001", "models", "entries need a unique UUID, a name and a path")
					break
				seen_models[item.id] = true
				var path: String = item.path
				if not path.begins_with("models/") or path.contains("..") or path.contains("\\") or path.contains(":") or path.get_extension().to_lower() not in ["glb", "gltf", "fbx"]:
					_error(errors, "P001", "models.path", "expected a .glb, .gltf or .fbx path under models/")
				# how the model stands in its props
				if item.has("scale") and (not _number(item.scale) or item.scale < 0.0001 or item.scale > 10000.0):
					_error(errors, "P001", "models.scale", "expected a number from 0.0001 to 10000")
				if item.has("origin") and not _numbers(item.origin, 3):
					_error(errors, "P001", "models.origin", "expected three numbers")
				if item.has("box") and not _numbers(item.box, 6):
					_error(errors, "P001", "models.box", "expected six numbers")
	if level.has("audio"):  # audio files referenced by exported entities (bundle audio/ or game res://)
		var audio: Variant = level.audio
		if not audio is Array or audio.is_empty():
			_error(errors, "P001", "audio", "expected a non-empty array of audio assets")
		else:
			var seen_audio := {}
			for item in audio:
				if not item is Dictionary or not _uuid(item.get("id")) or not item.get("name") is String or not item.get("path") is String or seen_audio.has(item.get("id")):
					_error(errors, "P001", "audio", "entries need a unique UUID, a name and a path")
					break
				seen_audio[item.id] = true
				var path: String = item.path
				var ext := path.get_extension().to_lower()
				var ok_bundle := path.begins_with("audio/") and not path.contains("..") and not path.contains("\\") and not path.contains(":")
				var ok_game := path.begins_with("res://") and not path.contains("..") and not path.contains("\\") and not path.substr(6).contains("//") and not path.substr(6).contains(":")
				if not (ok_bundle or ok_game) or ext not in ["ogg", "wav", "mp3"]:
					_error(errors, "P001", "audio.path", "expected an .ogg, .wav or .mp3 path under audio/ or res://")
	if level.has("groups"):
		_validate_groups(level, errors)
	_validate_events(level, ids, errors)
	return errors


## Structural object groups and collections (export 3.5: "kind"), parents first, each object in at most one.
static func _validate_groups(level: Dictionary, errors: PackedStringArray) -> void:
	var groups: Variant = level.groups
	if not groups is Array or groups.is_empty():
		_error(errors, "P001", "groups", "expected a non-empty array")
		return
	var object_ids := {}
	for item in level.get("objects", []):
		if item is Dictionary:
			object_ids[item.get("id")] = true
	var entity_ids := {}
	for item in level.get("entities", []):
		if item is Dictionary:
			entity_ids[item.get("id")] = true
	var seen := {}
	var owned := {}
	for rec in groups:
		var label := "groups[%s]" % str(rec.get("id", "?")) if rec is Dictionary else "groups"
		if not rec is Dictionary or not _uuid(rec.get("id")) or seen.has(rec.get("id")) or not _text(rec.get("name")):
			_error(errors, "P001", label, "expected a unique UUID and a non-empty name")
			return
		var parent: Variant = rec.get("parent_id", "")
		if not parent is String or (parent != "" and not seen.has(parent)):
			_error(errors, "P001", label + ".parent_id", "expected \"\" or the id of a group listed before it")
		var node_name: Variant = rec.get("glb_node")
		if not node_name is String or RegEx.create_from_string("^[A-Za-z0-9_-]+$").search(node_name) == null:
			_error(errors, "P001", label + ".glb_node", "expected an exact exported node name")
		if not rec.get("motion") in ["static", "moving"]:
			_error(errors, "P001", label + ".motion", "expected static or moving")
		if not rec.get("kind") in ["group", "collection"] or (rec.get("kind") == "collection" and rec.get("motion") != "static"):
			_error(errors, "P001", label + ".kind", "expected group, or collection (static)")
		var t: Variant = rec.get("transform")
		if not t is Dictionary or not _vector(t.get("position"), 3) or not _vector(t.get("rotation_quaternion"), 4):
			_error(errors, "P001", label + ".transform", "expected position and rotation_quaternion")
		for field in ["object_ids", "entity_ids"]:
			var members: Variant = rec.get(field)
			var known: Dictionary = object_ids if field == "object_ids" else entity_ids
			if not members is Array:
				_error(errors, "P001", label + "." + field, "expected an array")
				continue
			for id in members:
				if not known.has(id) or owned.has(id):
					_error(errors, "X402", label + "." + field, "%s is not an exported member or is in two groups" % str(id))
				owned[id] = true
		seen[rec.id] = true


static func _number(value: Variant) -> bool:
	return (value is float or value is int) and is_finite(value)


## One uniform of a `surface_shaders` record: {name, type, value, color?}. The same rule as the editor's
## `ShaderUniforms.uniform_valid` and the schema (tests/fixtures/shader-uniform-cases.json holds the cases):
## a bool is a bool, vectors have exactly their size, `int` / `ivec*` fit 32 bits signed, `uint` / `uvec*`
## 0 .. 2^32 - 1, a texture is a plain res:// image path.
static func shader_uniform_valid(uniform: Variant) -> bool:
	if not uniform is Dictionary:
		return false
	for key: Variant in uniform:
		if not key in ["name", "type", "value", "color"]:
			return false
	if not uniform.get("name") is String or RegEx.create_from_string("^[A-Za-z_][A-Za-z0-9_]*\\z").search(uniform.name) == null:
		return false
	if not uniform.get("type") is String or not uniform.has("value"):
		return false
	var type: String = uniform.type
	if uniform.has("color") and (typeof(uniform.color) != TYPE_BOOL or uniform.color != true or not type in ["vec3", "vec4"]):
		return false
	var value: Variant = uniform.value
	match type:
		"bool":
			return typeof(value) == TYPE_BOOL
		"int":
			return _whole(value, -2147483648.0, 2147483647.0)
		"uint":
			return _whole(value, 0.0, 4294967295.0)
		"float":
			return _number(value)
		"vec2", "vec3", "vec4":
			return _numbers(value, int(type.right(1)))
		"ivec2", "ivec3", "ivec4", "uvec2", "uvec3", "uvec4":
			if not _numbers(value, int(type.right(1))):
				return false
			for part: Variant in value:
				if not (_whole(part, -2147483648.0, 2147483647.0) if type.begins_with("i") else _whole(part, 0.0, 4294967295.0)):
					return false
			return true
		"sampler2D":
			return ShaderGuard.is_image_path(value)
	return false


static func _whole(value: Variant, low: float, high: float) -> bool:
	return _number(value) and floorf(float(value)) == float(value) and float(value) >= low and float(value) <= high


static func _numbers(value: Variant, count: int) -> bool:
	if not value is Array or value.size() != count:
		return false
	for part: Variant in value:
		if not _number(part):
			return false
	return true


static func _validate_events(level: Dictionary, ids: Dictionary, errors: PackedStringArray) -> void:
	var records: Variant = level.get("event_links")
	if not records is Array: return
	if not level.get("entities") is Array: return
	var entities := {}
	for record in level.get("entities", []):
		if not record is Dictionary: continue
		entities[record.get("id", "")] = record
		for field in ["input_types", "output_types"]:
			if not record.get(field) is Dictionary:
				_error(errors, "E302", field, "expected a typed port map")
	# Level logic: signals, flags and records of every kind.
	var signals := {}
	var flags := {}
	_validate_named(level, "signals", ids, signals, errors)
	_validate_named(level, "flags", ids, flags, errors)
	for link in records:
		if not link is Dictionary:
			_error(errors, "E302", "event_links", "expected link record")
			continue
		var source_kind: Variant = link.get("source_kind", "output")
		var target_kind: Variant = link.get("target_kind", "input")
		if not source_kind is String or not SOURCE_FIELDS.has(source_kind) or not target_kind is String or not TARGET_FIELDS.has(target_kind):
			_error(errors, "E302", "event_links", "unknown source_kind or target_kind")
			continue
		var required: Array = ["id", "delay_seconds", "enabled", "max_fires", "payload"] + SOURCE_FIELDS[source_kind] + TARGET_FIELDS[target_kind]
		var optional: Array = ["source_kind", "target_kind", "every_count", "only_if"]
		var valid := true
		for field in required:
			if not link.has(field): valid = false
		for field in link:
			if not field in required and not field in optional: valid = false
		if not valid:
			_error(errors, "E302", "event_links", "missing or unknown link field")
			continue
		if not _uuid(link.id) or ids.has(link.id): _error(errors, "P002", "event_links.id", "invalid/duplicate UUID")
		else: ids[link.id] = true
		if (source_kind == "output" and (not _uuid(link.source_entity_id) or not entities.has(link.source_entity_id))) or (target_kind == "input" and (not _uuid(link.target_entity_id) or not entities.has(link.target_entity_id))):
			_error(errors, "E302", "event_links", "endpoints must be exported entities")
			continue
		var source: Variant = entities[link.source_entity_id].get("output_types", {}) if source_kind == "output" else {}
		var target: Variant = entities[link.target_entity_id].get("input_types", {}) if target_kind == "input" else {}
		if not source is Dictionary or not target is Dictionary: continue
		if (source_kind == "output" and (not _text(link.source_output) or not source.has(link.source_output))) or (target_kind == "input" and (not _text(link.target_input) or not target.has(link.target_input))):
			_error(errors, "E302", "event_links", "unknown endpoint port")
			continue
		if (source_kind == "signal" and not signals.has(link.source_signal_id)) or (target_kind == "signal" and not signals.has(link.target_signal_id)):
			_error(errors, "E302", "event_links", "a record names a signal that is not in signals")
			continue
		if source_kind == "interval" and (not _property_value("float", link.interval_seconds) or link.interval_seconds < 0.05 or link.interval_seconds > 3600):
			_error(errors, "E302", "event_links.interval_seconds", "expected a number from 0.05 to 3600")
		if target_kind == "level" and (link.target_level == null or not _property_value("level_ref", link.target_level)):
			_error(errors, "E302", "event_links.target_level", "expected a level destination {level_id, level_name, start_id, start_name}")
			continue
		if target_kind == "log" and (not _text(link.message) or link.message.length() > 200 or link.message.contains("\n") or link.message.contains("\r")):
			_error(errors, "E302", "event_links.message", "expected one line of 1 to 200 characters")
		if target_kind == "flag" and (not flags.has(link.target_flag_id) or not link.flag_op in ["on", "off", "toggle"]):
			_error(errors, "E302", "event_links", "a record names a flag that is not in flags, or flag_op is not on/off/toggle")
			continue
		if link.has("every_count") and (not _property_value("int", link.every_count) or link.every_count < 1):
			_error(errors, "E302", "event_links.every_count", "expected a whole number of 1 or more")
		if link.has("only_if"):
			var condition: Variant = link.only_if
			if not condition is Dictionary or condition.size() != 2 or not flags.has(condition.get("flag_id")) or not condition.get("value") is bool:
				_error(errors, "E302", "event_links.only_if", "expected flag_id of a flag in flags and a true/false value")
		if not _property_value("float", link.delay_seconds) or link.delay_seconds < 0 or not link.enabled is bool or link.max_fires != null and (not _property_value("int", link.max_fires) or link.max_fires < 1): _error(errors, "E302", "event_links", "invalid delay/enabled/max_fires")
		var payload: Variant = link.payload
		if not payload is Dictionary:
			_error(errors, "E302", "event_links.payload", "expected payload map")
			continue
		var actual := "void"
		match payload.get("mode"):
			"none", "forward":
				if payload.size() != 1: _error(errors, "E302", "event_links.payload", "unexpected payload fields")
				if payload.mode == "forward":
					if source_kind != "output":
						_error(errors, "E302", "event_links.payload", "only an entity output has a value to forward")
						continue
					actual = source[link.source_output]
			"constant":
				var kind: Variant = payload.get("type")
				if payload.size() != 3 or not payload.has("value") or not kind in ["bool", "int", "float", "string", "vector3", "entity_ref"] or not _property_value(kind, payload.get("value")):
					_error(errors, "E302", "event_links.payload", "invalid typed constant")
					continue
				actual = kind
				if kind == "entity_ref" and payload.value != null and not entities.has(payload.value): _error(errors, "E302", "event_links.payload", "constant reference must be exported")
			_:
				_error(errors, "E302", "event_links.payload", "unknown payload mode")
				continue
		if target_kind != "input":
			if payload.mode != "none": _error(errors, "E302", "event_links.payload", "only an entity input takes a payload")
		elif actual != target[link.target_input]: _error(errors, "E302", "event_links.payload", "payload and target port types differ")

## The "physics" record of a Physics Body: every field the bridge reads.
static func _validate_physics(physics: Variant, label: String, errors: PackedStringArray) -> void:
	if not physics is Dictionary:
		_error(errors, "P001", label + ".physics", "a Physics Body needs its physics record")
		return
	var mass: Variant = physics.get("mass")
	if not (mass is int or mass is float) or not is_finite(float(mass)) or float(mass) < 0.01 or float(mass) > 100000.0:
		_error(errors, "P001", label + ".physics.mass", "expected kilograms from 0.01 to 100000")
	for key in ["friction", "bounce"]:
		var value: Variant = physics.get(key)
		if not (value is int or value is float) or not is_finite(float(value)) or float(value) < 0.0 or float(value) > 1.0:
			_error(errors, "P001", label + ".physics." + key, "expected a number from 0 to 1")
	if not physics.get("shape") in ["convex", "box"]:
		_error(errors, "P001", label + ".physics.shape", "expected convex or box")
	if not physics.get("sleeping") is bool:
		_error(errors, "P001", label + ".physics.sleeping", "expected true or false")

## A "signals" / "flags" array: [{id, name}] / [{id, name, initial}].
## Valid entries are added to `found` (id -> entry) and their ids to `ids`.
static func _validate_named(level: Dictionary, key: String, ids: Dictionary, found: Dictionary, errors: PackedStringArray) -> void:
	var list: Variant = level.get(key)
	if not list is Array:
		_error(errors, "P001", key, "expected an array")
		return
	var names := {}
	for item in list:
		if not item is Dictionary:
			_error(errors, "P001", key, "every entry must be a dictionary")
			continue
		if not _uuid(item.get("id")) or ids.has(item.get("id")):
			_error(errors, "P002", key, "invalid or duplicate UUID")
			continue
		ids[item.id] = true
		found[item.id] = item
		var name: Variant = item.get("name")
		if not _text(name) or name != name.strip_edges() or name.length() > 80 or name.contains("\n") or name.contains("\r"):
			_error(errors, "P001", key, "a name must be one line of 1 to 80 characters without spaces around it")
		elif names.has(name.to_lower()):
			_error(errors, "P001", key, "the name %s is used twice" % name)
		else:
			names[name.to_lower()] = true
		if key == "flags" and not item.get("initial") is bool:
			_error(errors, "P001", key, "initial must be true or false")

static func _validate_entity(item: Variant, ids: Dictionary, entity_ids: Dictionary, errors: PackedStringArray) -> void:
	if not item is Dictionary:
		_error(errors, "P001", "entities", "expected dictionary records")
		return
	var field := "entities[%s]" % str(item.get("id", "?"))
	if not _uuid(item.get("id")) or ids.has(item.get("id")): _error(errors, "P002", field, "invalid or duplicate UUID")
	else: ids[item.id] = true
	if item.get("kind") != "entity" or not _text(item.get("name")) or not item.get("type_id") is String or RegEx.create_from_string("^[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+$").search(item.type_id) == null: _error(errors, "E301", field, "expected entity kind, name and namespaced type_id")
	if not item.get("runtime_scene") is String or RegEx.create_from_string("^res://(?!.*\\.\\.)[^\\\\\"<>|?*:\\x00-\\x1f]+\\.tscn$").search(item.runtime_scene) == null: _error(errors, "E301", field, "expected safe res://...tscn runtime path")
	var transform: Variant = item.get("transform")
	if not transform is Dictionary or not _vector(transform.get("position"), 3) or not _vector(transform.get("scale"), 3) or not _vector(transform.get("rotation_quaternion"), 4):
		_error(errors, "P001", field, "expected finite position/scale/quaternion")
	else:
		var norm := 0.0
		for n in transform.rotation_quaternion: norm += float(n) * float(n)
		var zero_scale := false
		for n in transform.scale:
			if float(n) == 0.0: zero_scale = true
		if absf(norm - 1.0) > 0.002 or zero_scale: _error(errors, "P001", field, "normalized rotation and non-zero scale required")
	# Port maps, in any export version (3.x also requires them, _validate_events): the builder copies them.
	for ports_field in ["input_types", "output_types"]:
		if not item.has(ports_field): continue
		var ports: Variant = item.get(ports_field)
		if not ports is Dictionary:
			_error(errors, "E302", field + "." + ports_field, "expected a typed port map")
			continue
		for name in ports:
			if not _text(name) or not ports[name] in ["void", "bool", "int", "float", "string", "vector3", "entity_ref"]: _error(errors, "E302", field + "." + ports_field, "invalid port name/type")
	if not item.get("properties") is Dictionary or not item.get("property_types") is Dictionary:
		_error(errors, "E303", field, "expected properties/property_types maps")
		return
	# The bridge builds the built-in decal itself (LevelBuilder._build_decal): its values must have
	# the decal's own kinds, whatever property_types the bundle declares.
	if item.get("type_id") == DECAL_TYPE:
		for key in DECAL_KINDS:
			if item.properties.has(key) and (item.property_types.get(key) != DECAL_KINDS[key] or not _property_value(DECAL_KINDS[key], item.properties[key])):
				_error(errors, "E303", field + "." + key, "a decal's %s must be a %s" % [key, DECAL_KINDS[key]])
	if item.properties.size() != item.property_types.size(): _error(errors, "E303", field, "property/type keys differ")
	for key in item.properties:
		var kind: Variant = item.property_types.get(key)
		var value: Variant = item.properties[key]
		if not _property_value(kind, value): _error(errors, "E303", field + "." + key, "invalid typed property")
		elif kind == "entity_ref" and value != null and not entity_ids.has(value): _error(errors, "E303", field + "." + key, "missing exported entity reference")

static func _property_value(kind: Variant, value: Variant) -> bool:
	match kind:
		"bool": return value is bool
		"int": return (value is int or value is float) and is_finite(float(value)) and floorf(float(value)) == float(value) and absf(float(value)) <= 9007199254740991.0
		"float": return (value is int or value is float) and is_finite(float(value))
		"string", "enum": return value is String
		"vector3": return _vector(value, 3)
		"color":
			if not _vector(value, 4): return false
			for n in value:
				if n < 0.0 or n > 1.0: return false
			return true
		"entity_ref", "asset_ref": return value == null or _uuid(value)
		"level_ref":  # where a Level Exit leads
			if value == null: return true
			if not value is Dictionary or value.size() != 4 or not _uuid(value.get("level_id")): return false
			if not value.get("level_name") is String or not value.get("start_name") is String: return false
			return value.get("start_id") == null or _uuid(value.get("start_id"))
	return false
