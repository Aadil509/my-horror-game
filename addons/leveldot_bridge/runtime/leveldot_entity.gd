class_name LeveldotEntity
extends Node3D
## Base for an entity's game script: write a normal Godot script and the level
## editor learns the type from it (the Leveldot screen's Entity > Write Types File, or by itself on save).
## The built-in entities in runtime/entities/, runtime/effects/ and runtime/levels/ are written this
## way: open one and copy it. Put the scene (a Node3D root, this script on it) in the entities folder.
##
##   extends LeveldotEntity
##   const LEVELDOT_CATEGORY := "Props"     # optional: the group the Entities list files it under
##   signal pressed                         # announces "pressed" (no value)
##   signal changed(value: int)             # announces "changed" carrying an int
##   @export var energy := 1.0              # setting "energy"
##   func turn_on() -> void: ...            # performs "turn_on" (no value)
##   func set_locked(locked: bool) -> void  # performs "set_locked" taking a bool
##   func open() -> bool: ...               # return false to refuse (Log Events prints "refused")
##
## The contract, exactly. It applies to a script that extends LeveldotEntity, directly or through
## your own base class; "own" means declared in your script or in your own base scripts, never in
## LeveldotEntity or Godot's classes.
## Announces (outputs) = your signals with no argument or one typed argument.
## Performs (inputs)   = your public methods (name without a leading "_") with no parameter or one
##            typed parameter. A static method, a method with two or more parameters and the bridge's
##            own members (get_entity_id, emit_output, apply_properties...) are never ports.
##            `-> bool` is only an immediate accept (true) or refuse (false) answer to the link
##            that performed it; it is not an output. Any other return value is not read.
## Settings (properties) = your @export variables, in the order you declare them. @export_range
##            gives a number its min / max, @export_enum on a String its choices.
## Value types: bool, int, float, String, Vector3; a setting may also be a Color (a Color is
##            setting-only: no port carries one). Left out and listed with the reason by the type
##            export: an int @export_enum or @export_flags and any other type. @export_storage
##            keeps a value in the scene but is not a setting.
## A `##` comment right above a signal, method or @export (no blank line between) is the text
## the editor shows for it. The `##` block at the top of the file, before the first member, is
## the entity's own text; once a member has been declared, a `##` block belongs to the member
## directly below it and is dropped if a blank line separates them.
## The scene's root node name is the display name ("Level Start"), its file name the type id.
##
## Optional constants of your script (all read without running anything):
##   LEVELDOT_CATEGORY    String   the group in the Entities list. Default: the entities
##                                 sub-folder's name, or "Game" for a scene in the folder itself.
##   LEVELDOT_EDITOR_SIZE Vector3  the box the editor draws, in metres: every side above 0.
##                                 Default 0.6 m on each side.
##   LEVELDOT_SHOWN_WHEN  Dictionary  offer a command or announcement only with some settings.
##       const LEVELDOT_SHOWN_WHEN := {
##           "open": {"mode": ["move"]},                # perform "open" only while mode is move
##           "unlocked": {"locked": false},             # announce "unlocked" only while locked is off
##           "alarm": {"locked": true, "mode": ["a", "b"]},
##       }
##       A rule names a port of this script (a signal or a method) and settings of this script,
##       each a bool or a String @export_enum, with one value or a list. Different settings must
##       ALL match (and); the values listed for one setting are alternatives (or). A rule that
##       names no port, a setting that does not exist or a value it cannot have is dropped and
##       listed with the reason: the port is then always offered. Ports without a rule are
##       always offered. Only the editor's lists change: the game still performs every command.
##
## While a command runs, current_context() is the cause that sent it. A command that answers
## later (after a timer or an await) keeps it and answers through emit_in_context:
##
##   var _cause := {}
##   func start() -> void:
##       _cause = current_context()           # remember who asked, while the command runs
##       get_tree().create_timer(2.0).timeout.connect(_finish)
##   func _finish() -> void:
##       emit_in_context(_cause, func() -> void: finished.emit())   # the chain keeps its depth
##
## get_entity_id() is the id this entity has in the level ("" outside a level); get_world_index()
## is the level's index node (null outside a level), which finds other entities by id.
## apply_exports(values) gives each saved value to the @export of the same name; the level does
## it by itself unless your script defines apply_properties (see apply_exports).
## The older runtime/entity_adapter.gd (hand-written invoke_input) keeps working.

## What the level's logic listens to (runtime/entity_host.gd connects it).
signal output_emitted(output_name: StringName, payload: Variant)

## Marks the base script for the reflection helpers (also when it is loaded by
## path in a project that does not know the class name).
const LEVELDOT_ENTITY_API := 1
## The largest int default a types file may hold: 15 digits, which every JSON reader keeps exactly (the level
## editor reads numbers as 64-bit floats and loses the last digits of a longer one).
const MAX_SAFE_INT := 999999999999999
## GDScript type -> value type of a port / property.
const VALUE_TYPES := {TYPE_BOOL: "bool", TYPE_INT: "int", TYPE_FLOAT: "float", TYPE_STRING: "string", TYPE_VECTOR3: "vector3"}
## Method names that belong to the bridge even when a game script declares them
## (apply_properties replaces the level's automatic assignment of the settings; see apply_exports).
const RESERVED_METHODS := ["apply_properties"]
## The constant naming the settings a port is offered with (see above).
const SHOWN_WHEN_CONSTANT := "LEVELDOT_SHOWN_WHEN"
const MAX_SHOWN_WHEN := 8
const _CONTEXT_META := &"leveldot_output_context"

var _leveldot_inputs := {}
var _leveldot_may_refuse := {}  # the commands declared `-> bool`
var _leveldot_wired := false
var _leveldot_context := {}


# ------------------------------------------------------------- what a game script uses

## The id this entity has in the level ("" outside a level).
func get_entity_id() -> String:
	return str(get_meta("leveldot_entity_id", ""))


## The level's index node (finds other entities by id); null outside a level.
func get_world_index() -> Node:
	var node := get_parent()
	while node != null:
		var index := node.get_node_or_null("LeveldotIndex")
		if index != null: return index
		node = node.get_parent()
	return null


## The cause of the command that is running right now ({} outside a command).
## Keep it when you answer later (after a timer or an await) and hand it to
## emit_in_context, so the chain keeps its depth and visit accounting.
func current_context() -> Dictionary:
	return _leveldot_context.duplicate(true)


## Runs `emitter` (a Callable that emits your signals) as a consequence of
## `context` (from current_context()).
func emit_in_context(context: Dictionary, emitter: Callable) -> void:
	var previous := _leveldot_context
	_leveldot_context = context
	emitter.call()
	_leveldot_context = previous


## Gives each saved value to the @export of the same name, as the level does when your script has
## no apply_properties. A script that defines apply_properties replaces that automatic assignment:
## call apply_exports first, then handle the one special value yourself. A value with no matching
## @export, or of the wrong type, is skipped with a warning.
func apply_exports(values: Dictionary) -> void:
	var exported := {}
	for info: Dictionary in get_property_list():
		if int(info.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE and int(info.usage) & PROPERTY_USAGE_EDITOR:
			exported[str(info.name)] = info
	var label := str((get_script() as Script).resource_path) if get_script() != null else str(name)
	for key: Variant in values:
		var setting := str(key)
		if not exported.has(setting):
			push_warning("E303 %s: the script has no exported setting \"%s\"; its value is skipped." % [label, setting])
			continue
		var value: Variant = values[key]
		var kind: int = exported[setting].type
		if value == null and kind == TYPE_STRING:
			value = ""
		if not (kind == TYPE_NIL or typeof(value) == kind or (kind == TYPE_FLOAT and value is int)):
			push_warning("E303 %s: the value saved for \"%s\" does not fit that variable's type; it is skipped and the setting keeps its default." % [label, setting])
			continue
		set(setting, value)


## Sends an output by name; emitting the signal does the same.
func emit_output(output_name: StringName, payload: Variant = null, context: Dictionary = {}) -> void:
	# An output sent while another one of this entity is being delivered (a
	# game script reacting to its own signal) must not lose the outer cause.
	var outer: Variant = get_meta(_CONTEXT_META) if has_meta(_CONTEXT_META) else null
	set_meta(_CONTEXT_META, context.duplicate(true))
	output_emitted.emit(output_name, payload)
	if outer is Dictionary:
		set_meta(_CONTEXT_META, outer)
	else:
		remove_meta(_CONTEXT_META)


# ------------------------------------------------------------- the bridge's side
# Nothing below is for a game script to call or change: it connects the signals, runs the
# level's commands and tells the editor what the script offers.

func _init() -> void:
	_leveldot_wire()


func _notification(what: int) -> void:
	# Every script level receives this, also when a game script has its own
	# _init / _ready and never calls super: the outputs are connected before
	# the game's _ready runs.
	if what == NOTIFICATION_ENTER_TREE:
		_leveldot_wire()


## Called by the level's logic. Accepts the script's own public methods; the
## value must have the parameter's type. Anything else returns false.
func invoke_input(input_name: StringName, payload: Variant = null, context: Dictionary = {}) -> bool:
	_leveldot_wire()
	var key := String(input_name)
	if not _leveldot_inputs.has(key):
		return false
	var kind: String = _leveldot_inputs[key]
	if not accepts_value(kind, payload):
		return false
	var previous := _leveldot_context
	_leveldot_context = context
	var arguments := [] if kind == "void" else [float(payload) if kind == "float" else payload]
	var refused := false
	if _leveldot_may_refuse.has(key):
		refused = callv(key, arguments) == false  # `-> bool`: false refuses
	else:
		callv(key, arguments)  # any other command: its result (or an await's state) is not read
	_leveldot_context = previous
	return not refused


static func accepts_value(kind: String, value: Variant) -> bool:
	match kind:
		"void": return value == null
		"bool": return value is bool
		"int": return value is int
		"float": return value is float or value is int
		"string": return value is String
		"vector3": return value is Vector3
	return false


func _leveldot_wire() -> void:
	if _leveldot_wired:
		return
	var script := get_script() as Script
	if script == null:
		return
	_leveldot_wired = true
	var described := describe_script(script, false)
	for key: String in described.inputs:
		_leveldot_inputs[key] = described.inputs[key].payload_type
	for info: Dictionary in get_method_list():
		if described.inputs.has(str(info.name)) and int(info.get("return", {}).get("type", TYPE_NIL)) == TYPE_BOOL:
			_leveldot_may_refuse[str(info.name)] = true
	for key: String in described.outputs:
		if described.outputs[key].payload_type == "void":
			connect(key, _leveldot_forward.bind(StringName(key)))
		else:
			connect(key, _leveldot_forward_value.bind(StringName(key)))


func _leveldot_forward(output_name: StringName) -> void:
	emit_output(output_name, null, _leveldot_context)


func _leveldot_forward_value(value: Variant, output_name: StringName) -> void:
	emit_output(output_name, value, _leveldot_context)


# ------------------------------------------------------------- reflection
# Static: nothing is instantiated, no game code runs.

## The LeveldotEntity script `script` is built on; null when it is not an entity.
static func entity_base(script: Script) -> Script:
	var current := script
	while current != null and current.get_base_script() != null:
		current = current.get_base_script()
	if current != null and current.get_script_constant_map().has("LEVELDOT_ENTITY_API"):
		return current
	return null


## True for a game script that extends LeveldotEntity (not for LeveldotEntity itself).
static func is_entity_script(script: Script) -> bool:
	var base := entity_base(script)
	return base != null and base != script


## What the level editor may know about a game script:
## {"inputs": {name: {"payload_type"}}, "outputs": {name: {"payload_type"}},
##  "properties": {name: {"type", "default", ...}},
##  "skipped": [{"name", "kind": "input" | "output" | "property", "reason"}],
##  "description": the script's doc comment ("" when there is none)}.
## Ports and properties also carry "description" when the member has a doc
## comment (`with_docs`; the source text must be available).
static func describe_script(script: Script, with_docs := true) -> Dictionary:
	var result := {"inputs": {}, "outputs": {}, "properties": {}, "skipped": [], "description": ""}
	var base := entity_base(script)
	if base == null or base == script:
		return result
	var chain: Array[Script] = []  # the game's own scripts, most derived first
	var current := script
	while current != null and current != base:
		chain.append(current)
		current = current.get_base_script()
	var docs := {}
	if with_docs:
		for i in range(chain.size() - 1, -1, -1):
			var found := doc_comments(chain[i].source_code)
			for key: String in found:
				if key != "" or i == 0: docs[key] = found[key]
		result.description = str(docs.get("", ""))
	var skipped := []
	# outputs: own signals
	var base_signals := _names(base.get_script_signal_list())
	for info: Dictionary in _own(chain, "get_script_signal_list", base_signals):
		var kind := _port_type(info.args, "a signal it announces carries at most one value")
		if kind.begins_with("!"):
			skipped.append({"name": info.name, "kind": "output", "reason": kind.substr(1)})
		else:
			result.outputs[info.name] = _port(kind, docs.get(info.name, ""))
	# inputs: own public methods
	var base_methods := _names(base.get_script_method_list())
	for name: String in RESERVED_METHODS:
		base_methods[name] = true
	for info: Dictionary in _own(chain, "get_script_method_list", base_methods):
		var name := str(info.name)
		if name.begins_with("_") or not name.is_valid_ascii_identifier():
			continue  # private, a Godot virtual, a lambda or an accessor
		if int(info.flags) & METHOD_FLAG_STATIC:
			skipped.append({"name": name, "kind": "input", "reason": "a static method cannot be performed"})
			continue
		var kind := _port_type(info.args, "a function it performs takes at most one value")
		if kind.begins_with("!"):
			skipped.append({"name": name, "kind": "input", "reason": kind.substr(1)})
		else:
			result.inputs[name] = _port(kind, docs.get(name, ""))
	# properties: own exported variables
	var base_properties := _names(base.get_script_property_list())
	for info: Dictionary in _own(chain, "get_script_property_list", base_properties):
		if not (int(info.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE and int(info.usage) & PROPERTY_USAGE_EDITOR):
			continue  # a plain variable, a group or a category
		var name := str(info.name)
		var value: Variant = null
		for level: Script in chain:
			value = level.get_property_default_value(name)
			if value != null: break
		var rule := _property(info, value)
		if rule.has("reason"):
			skipped.append({"name": name, "kind": "property", "reason": rule.reason})
			continue
		if str(docs.get(name, "")) != "":
			rule.description = docs[name]
		result.properties[name] = rule
	_apply_shown_when(chain, result, skipped)
	# ports and properties stay in the order the script declares them (Godot keeps that order), so a list follows the script
	skipped.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return [a.kind, a.name] < [b.kind, b.name])
	result.skipped = skipped
	return result


## Copies LEVELDOT_SHOWN_WHEN (the most derived script's) into the ports as "shown_when":
## {property: [values]}. Entries that name no port, no bool / enum property or a value it
## cannot have are left out and listed in `skipped`.
static func _apply_shown_when(chain: Array[Script], result: Dictionary, skipped: Array) -> void:
	var rules: Variant = null
	for level: Script in chain:
		var constants := level.get_script_constant_map()
		if constants.has(SHOWN_WHEN_CONSTANT):
			rules = constants[SHOWN_WHEN_CONSTANT]
			break
	if rules == null:
		return
	if not rules is Dictionary:
		skipped.append({"name": SHOWN_WHEN_CONSTANT, "kind": "constant", "reason": "must be a Dictionary: {\"port\": {\"property\": [values]}}"})
		return
	for key: Variant in rules:
		var port := str(key)
		var direction := "inputs" if result.inputs.has(port) else ("outputs" if result.outputs.has(port) else "")
		var label := "%s.%s" % [SHOWN_WHEN_CONSTANT, port]
		if direction == "":
			skipped.append({"name": label, "kind": "constant", "reason": "\"%s\" is not a function it performs or a signal it announces" % port})
			continue
		var made := _shown_when(rules[key], result.properties)
		if made.has("reason"):
			skipped.append({"name": label, "kind": "constant", "reason": made.reason})
			continue
		result[direction][port]["shown_when"] = made.rule


## {"rule": {property: [values]}} or {"reason"} for one port's entry.
static func _shown_when(entry: Variant, properties: Dictionary) -> Dictionary:
	if not entry is Dictionary or entry.is_empty() or entry.size() > MAX_SHOWN_WHEN:
		return {"reason": "expected {\"property\": [values]} naming 1 to %d properties" % MAX_SHOWN_WHEN}
	var rule := {}
	for key: Variant in entry:
		var name := str(key)
		var property: Variant = properties.get(name)
		if not property is Dictionary or not property.type in ["bool", "enum"]:
			return {"reason": "\"%s\" is not an exported bool or String @export_enum of this script" % name}
		var values: Array = entry[key] if entry[key] is Array else [entry[key]]
		var kept := []
		for value: Variant in values:
			var ok: bool = value is bool if property.type == "bool" else (value is String and value in property["values"])
			if not ok:
				return {"reason": "%s cannot be %s" % [name, var_to_str(value)]}
			if not value in kept:
				kept.append(value)
		if kept.is_empty():
			return {"reason": "no value given for \"%s\"" % name}
		rule[name] = kept
	return {"rule": rule}


## Doc comments of a script's source: {"": the script's own, member name: text}
## for signals, functions and variables declared at the top level.
static func doc_comments(source: String) -> Dictionary:
	var result := {}
	var pending := PackedStringArray()
	var script_doc_open := true  # until the script's own comment or its first member
	var member := RegEx.create_from_string("^(?:@[A-Za-z_]+(?:\\([^)]*\\))?\\s+)*(?:static\\s+)?(signal|func|var|const|enum|class)\\s+([A-Za-z_][A-Za-z0-9_]*)")
	for raw in source.split("\n"):
		var line := raw.strip_edges(false, true)
		if line.begins_with("##"):
			pending.append(line.substr(2).strip_edges())
			continue
		if line == "" or line.begins_with("extends") or line.begins_with("class_name") or line.begins_with("@tool") or line.begins_with("@icon"):
			if script_doc_open and not pending.is_empty():
				result[""] = _joined(pending)
				script_doc_open = false
			pending = PackedStringArray()
			continue
		if line.begins_with("\t") or line.begins_with(" ") or line.begins_with("#"):
			continue  # a body line or a plain comment
		var found := member.search(line)
		if found == null:
			if not line.begins_with("@"):  # an annotation on its own line keeps the comment for the member below
				pending = PackedStringArray()
				script_doc_open = false
			continue
		if not pending.is_empty():
			# a comment right above the first member, with no blank line between, is the script's
			result["" if script_doc_open else found.get_string(2)] = _joined(pending)
		script_doc_open = false
		pending = PackedStringArray()
	return result


static func _joined(lines: PackedStringArray) -> String:
	return " ".join(lines).strip_edges()


static func _names(list: Array) -> Dictionary:
	var result := {}
	for info: Dictionary in list:
		result[str(info.name)] = true
	return result


## Members of the game's own scripts (most derived wins), without the base's.
static func _own(chain: Array[Script], getter: String, excluded: Dictionary) -> Array:
	var seen := excluded.duplicate()
	var result := []
	for level: Script in chain:
		for info: Dictionary in level.call(getter):
			var name := str(info.name)
			if seen.has(name):
				continue
			seen[name] = true
			result.append(info)
	return result


## "void" or a value type; "!reason" when the member cannot be a port.
static func _port_type(arguments: Array, too_many: String) -> String:
	if arguments.is_empty():
		return "void"
	if arguments.size() > 1:
		return "!%s (it has %d)" % [too_many, arguments.size()]
	var kind := int(arguments[0].type)
	if VALUE_TYPES.has(kind):
		return VALUE_TYPES[kind]
	if kind == TYPE_NIL:
		return "!give \"%s\" a type: bool, int, float, String or Vector3" % arguments[0].name
	var type_name := str(arguments[0].get("class_name", ""))
	return "!the type %s of \"%s\" is not supported (use bool, int, float, String or Vector3)" % [type_name if type_name != "" else type_string(kind), arguments[0].name]


static func _port(kind: String, description: Variant) -> Dictionary:
	var port := {"payload_type": kind}
	if str(description) != "":
		port.description = str(description)
	return port


## {"type", "default", ...} or {"reason"} for an exported variable.
static func _property(info: Dictionary, value: Variant) -> Dictionary:
	var kind := int(info.type)
	var hint := int(info.get("hint", PROPERTY_HINT_NONE))
	match kind:
		TYPE_BOOL:
			return {"type": "bool", "default": value == true}
		TYPE_INT, TYPE_FLOAT:
			if hint == PROPERTY_HINT_ENUM or hint == PROPERTY_HINT_FLAGS:
				return {"reason": "a numbered choice is not supported: use @export_enum on a String variable"}
			var number := float(value) if value is int or value is float else 0.0
			if not is_finite(number):
				return {"reason": "the default value is not a finite number"}
			if kind == TYPE_INT and value is int and (value > MAX_SAFE_INT or value < -MAX_SAFE_INT):
				return {"reason": "the default value is beyond 999999999999999, the largest whole number the types file keeps exactly: use a smaller default or a float"}
			var rule := {"type": "int", "default": int(number)} if kind == TYPE_INT else {"type": "float", "default": number}
			if hint == PROPERTY_HINT_RANGE:
				var parts := str(info.get("hint_string", "")).split(",")
				if parts.size() >= 2 and parts[0].strip_edges().is_valid_float() and parts[1].strip_edges().is_valid_float():
					var low := parts[0].strip_edges().to_float()
					var high := parts[1].strip_edges().to_float()
					if low <= high and number >= low and number <= high:
						if not "or_less" in parts: rule["min"] = int(low) if kind == TYPE_INT and low == floorf(low) else low
						if not "or_greater" in parts: rule["max"] = int(high) if kind == TYPE_INT and high == floorf(high) else high
			return rule
		TYPE_STRING:
			var text := str(value) if value is String else ""
			if hint == PROPERTY_HINT_ENUM:
				var values := []
				for part in str(info.get("hint_string", "")).split(","):
					var label := part.get_slice(":", 0).strip_edges()
					if label != "" and not label in values: values.append(label)
				if values.is_empty():
					return {"reason": "the @export_enum has no choices"}
				if not text in values:
					return {"reason": "the default value \"%s\" is not one of its choices" % text}
				return {"type": "enum", "default": text, "values": values}
			return {"type": "string", "default": text}
		TYPE_VECTOR3:
			var vector: Vector3 = value if value is Vector3 else Vector3.ZERO
			if not vector.is_finite():
				return {"reason": "the default value is not finite"}
			return {"type": "vector3", "default": [plain_number(vector.x), plain_number(vector.y), plain_number(vector.z)]}
		TYPE_COLOR:
			var color: Color = value if value is Color else Color.WHITE
			for channel in [color.r, color.g, color.b, color.a]:
				if not is_finite(channel) or channel < 0.0 or channel > 1.0:
					return {"reason": "a colour default must stay between 0 and 1 per channel"}
			return {"type": "color", "default": [plain_number(color.r), plain_number(color.g), plain_number(color.b), plain_number(color.a)]}
	var type_name := str(info.get("class_name", ""))
	return {"reason": "the type %s is not supported (use bool, int, float, String, Vector3 or Color)" % (type_name if type_name != "" else type_string(kind))}


## A 32-bit component as the number that was typed (0.1, not 0.100000001490116); the type export uses it too.
static func plain_number(component: float) -> float:
	return String.num(component, 6).to_float()
