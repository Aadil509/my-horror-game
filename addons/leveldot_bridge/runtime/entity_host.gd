extends Node3D
## Inert in editor/refresh. User prefab code runs only in the running game. The Godot editor
## draws the entity through editor/entity_preview.gd, a gizmo, never by running this.
@export var entity_id := ""
@export var type_id := ""
@export_file("*.tscn") var runtime_scene := ""
@export var entity_properties: Dictionary = {}
@export var property_types: Dictionary = {}
@export var input_types: Dictionary = {}
@export var output_types: Dictionary = {}
var instance: Node3D
var last_error := ""
const _BAD := &"leveldot_bad_value"

func _ready() -> void:
	if not Engine.is_editor_hint(): instantiate_entity()

func instantiate_entity() -> Node3D:
	if Engine.is_editor_hint() or instance != null: return instance
	var packed := load(runtime_scene) as PackedScene
	if packed == null:
		_fail("E301 Cannot load the entity scene %s. Check that the file exists and opens in Godot, or change the entity's scene in the Leveldot screen." % runtime_scene)
		return null
	var node := packed.instantiate()
	if not node is Node3D:
		if node != null:
			node.free()
		_fail("E301 The root node of the entity scene %s must be a Node3D (or a type that extends it). Change the root node type in Godot." % runtime_scene)
		return null
	node.set_meta("leveldot_entity_id", entity_id)
	node.set_meta("leveldot_entity_type_id", type_id)
	node.set_meta("leveldot_properties", entity_properties.duplicate(true))
	var values := {}
	for key in entity_properties:
		var native: Variant = _native_value(property_types.get(key, ""), entity_properties[key])
		if native is StringName and native == _BAD:
			# a hand-edited or old value that is not of its type: the setting keeps its default, the entity stays
			push_warning("E303 %s: the value the level stores for \"%s\" is not a %s; it is skipped and the setting keeps its default." % [runtime_scene, key, property_types.get(key, "value")])
			continue
		values[key] = native
	if node.has_method("apply_properties"):
		node.call("apply_properties", values)
	else:
		var exported := {}
		for info in node.get_property_list():
			if int(info.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE and int(info.usage) & PROPERTY_USAGE_EDITOR: exported[str(info.name)] = info
		for key in values:
			if not exported.has(key):
				# a value the level carries for a property the scene's script does not export (the script was
				# changed after the level was exported): that value is skipped, the entity still appears
				push_warning("E303 %s: the scene has no exported property \"%s\"; its value is skipped." % [runtime_scene, key])
				continue
			var value: Variant = values[key]
			if value == null and exported[key].type == TYPE_STRING: value = ""
			if not _compatible(exported[key].type, value):
				# the script's variable changed type after the level was exported, or the value was edited by hand
				push_warning("E303 %s: the value the level stores for \"%s\" does not fit the type of that exported variable; it is skipped and the setting keeps its default." % [runtime_scene, key])
				continue
			node.set(key, value)
	if not input_types.is_empty() and _argument_count(node.get_method_list(), "invoke_input") != 3:
		node.free()
		_fail("E302 This entity receives events, so the root script of its scene must define invoke_input(name, payload, context). Extend LeveldotEntity or add that function.")
		return null
	if not output_types.is_empty() and _argument_count(node.get_signal_list(), "output_emitted") != 2:
		node.free()
		_fail("E302 This entity sends events, so the root script of its scene must declare signal output_emitted(name, payload). Extend LeveldotEntity or add that signal.")
		return null
	instance = node
	if not output_types.is_empty():
		var index := _find_index()
		if index == null or not node.has_signal("output_emitted"):
			instance = null
			node.free()
			_fail("E302 This entity sends events, so its scene needs signal output_emitted(name, payload) (extend LeveldotEntity), and the level scene needs its LeveldotIndex node above the entity. Refresh Level adds that node.")
			return null
		node.connect("output_emitted", index.receive_output.bind(entity_id))
	add_child(instance)  # configuration precedes user _ready
	return instance

func _find_index() -> Node:
	var node := get_parent()
	while node != null:
		var index := node.get_node_or_null("LeveldotIndex")
		if index != null: return index
		node = node.get_parent()
	return null

func _argument_count(methods: Array, name: String) -> int:
	for method in methods:
		if method.name == name: return method.args.size()
	return -1

## The value as Godot holds it, or _BAD when it cannot be one (never an error: a bad value is skipped).
func _native_value(kind: String, value: Variant) -> Variant:
	match kind:
		"vector3": return Vector3(value[0], value[1], value[2]) if _numbers(value, 3) else _BAD
		"color": return Color(value[0], value[1], value[2], value[3]) if _numbers(value, 4) else _BAD
		"int": return int(value) if value is int or value is float and is_finite(value) and floorf(value) == value and absf(value) <= 9007199254740991.0 else _BAD
		"float": return float(value) if value is int or value is float and is_finite(value) else _BAD
	return value

func _numbers(value: Variant, count: int) -> bool:
	if not value is Array or (value as Array).size() != count: return false
	for part: Variant in value:
		if not (part is int or part is float) or not is_finite(float(part)): return false
	return true

func _compatible(kind: int, value: Variant) -> bool:
	return kind == TYPE_NIL or typeof(value) == kind or kind == TYPE_FLOAT and value is int

func _fail(message: String) -> void:
	last_error = message
	push_error(message)
