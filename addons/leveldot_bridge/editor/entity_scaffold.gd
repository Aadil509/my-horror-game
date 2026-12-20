@tool
extends RefCounted
## Leveldot screen > Entities > New Entity… / New Effect…: writes a new entity type of the
## game as two ordinary files under the entities folder, a script that extends LeveldotEntity and a
## scene whose root runs it. From then on they are the game's own: edit them like any script or
## scene, the type export reads them again. Existing files are never replaced.
##
## A request is a Dictionary:
##   name         "Pressure Plate" (file pressure_plate.gd / .tscn, root node PressurePlate)
##   category     "" or a sub-folder of the entities folder ("props/lights")
##   template     one of TEMPLATES
##   description  the type's description (optional)
##   properties   [{"name", "type" (PROPERTY_TYPES), "default" (text, optional)}]
##   inputs       [{"name", "type" (PORT_TYPES)}]
##   outputs      [{"name", "type" (PORT_TYPES)}]
##   look         template "effect" only: "blank" or a preset of effect_presets.gd
## No EditorInterface dependency: the Leveldot screen, the command line and the checks use it.

const Entity := preload("../runtime/leveldot_entity.gd")
const TypesExport := preload("entity_types_export.gd")
const Presets := preload("../runtime/effects/effect_presets.gd")

const TEMPLATES := ["empty", "trigger", "switch", "effect"]
const TEMPLATE_INFO := {
	"empty": {"name": "Empty", "description": "Only what you add below. The scene is one node; build the rest in Godot."},
	"trigger": {"name": "Trigger Area", "description": "An area that reports bodies walking in and out. Announces entered / exited, performs enable / disable."},
	"switch": {"name": "Switch (on / off)", "description": "Something with two states: a light, a door, a machine. Performs turn_on / turn_off / toggle, announces switched(on)."},
	"effect": {"name": "Particle Effect", "description": "A GPUParticles3D you shape in Godot's own particle editor. Performs start / stop / toggle."},
}
## Value a port carries: "" = none.
const PORT_TYPES := ["", "bool", "int", "float", "String", "Vector3"]
const PROPERTY_TYPES := ["bool", "int", "float", "String", "Vector3", "Color"]
const TYPE_DEFAULTS := {"bool": "false", "int": "0", "float": "0.0", "String": "\"\"", "Vector3": "Vector3.ZERO", "Color": "Color.WHITE"}
const KEYWORDS := ["if", "elif", "else", "for", "while", "match", "when", "break", "continue", "pass", "return", "class",
	"class_name", "extends", "is", "in", "as", "self", "super", "signal", "func", "static", "const", "enum", "var",
	"breakpoint", "preload", "await", "yield", "assert", "void", "not", "and", "or", "true", "false", "null", "namespace", "trait"]
## What each template's script already declares (a member of yours cannot take these names).
const TEMPLATE_MEMBERS := {
	"empty": [],
	"trigger": ["entered", "exited", "enabled", "once", "enable", "disable"],
	"switch": ["switched", "starts_on", "is_on", "turn_on", "turn_off", "toggle"],
	"effect": ["emitting", "particles", "start", "stop", "toggle", "is_emitting"],
}
## What each template already gives, per list of the request: {"properties": [[name, type, default]],
## "inputs": [[name, type]], "outputs": [[name, type]]} (type "" = no value).
const TEMPLATE_PARTS := {
	"empty": {"properties": [], "inputs": [], "outputs": []},
	"trigger": {"properties": [["enabled", "bool", "true"], ["once", "bool", "false"]], "inputs": [["enable", ""], ["disable", ""]], "outputs": [["entered", ""], ["exited", ""]]},
	"switch": {"properties": [["starts_on", "bool", "false"]], "inputs": [["turn_on", ""], ["turn_off", ""], ["toggle", ""]], "outputs": [["switched", "bool"]]},
	"effect": {"properties": [["emitting", "bool", "true"]], "inputs": [["start", ""], ["stop", ""], ["toggle", ""]], "outputs": []},
}
const SIZES := {"empty": Vector3(0.6, 0.6, 0.6), "trigger": Vector3(2.0, 2.0, 2.0), "switch": Vector3(0.6, 0.6, 0.6), "effect": Vector3(0.5, 0.5, 0.5)}


## What create() would write: {"ok", "errors": [String], "script_path", "scene_path", "type_id",
## "display_name", "category", "script" (the script's text), "origins" (per line of the script:
## "base", "template" or "yours", see script_lines())}. Nothing is written.
static func plan(request: Dictionary, folder := "", prefix := "") -> Dictionary:
	var result := {"ok": false, "errors": [], "script_path": "", "scene_path": "", "type_id": "", "display_name": "", "category": "", "script": "", "origins": PackedStringArray()}
	var errors: Array = result.errors
	var root_folder := (folder if folder != "" else TypesExport.setting(TypesExport.FOLDER_SETTING)).trim_suffix("/")
	var id_prefix := prefix if prefix != "" else TypesExport.setting(TypesExport.PREFIX_SETTING)
	var template := str(request.get("template", "empty"))
	if not template in TEMPLATES:
		errors.append("Unknown template: %s." % template)
		return result
	var name := str(request.get("name", "")).strip_edges()
	var file := file_name(name)
	if name == "":
		errors.append("Give the entity a name.")
	elif file == "":
		errors.append("The name must start with a letter and use letters, digits, spaces or _ (it becomes the file name).")
	var category := str(request.get("category", "")).strip_edges().replace("\\", "/").trim_prefix("/").trim_suffix("/")
	for part in category.split("/", false):
		if file_name(part) != part:
			errors.append("The category folder \"%s\" must be lower case words joined by _ (for example props/lights)." % part)
			break
	if file != "":
		var target := root_folder.path_join(category) if category != "" else root_folder
		result.script_path = target.path_join(file + ".gd")
		result.scene_path = target.path_join(file + ".tscn")
		result.type_id = TypesExport.type_id_for(result.scene_path, id_prefix)
		result.display_name = TypesExport.display_name_for(file.to_pascal_case(), result.scene_path)
		result.category = TypesExport.category_for(result.scene_path, root_folder)
		for path: String in [result.script_path, result.scene_path]:
			if FileAccess.file_exists(path):
				errors.append("%s already exists. Choose another name: your files are never replaced." % path)
		if errors.is_empty() and result.type_id != "":
			# the id comes from the file name alone: another folder's scene of that name is the same type
			var other := _scene_with_type(root_folder, result.scene_path, result.type_id, id_prefix)
			if other != "":
				errors.append("%s already is the type %s. Choose another name: two scenes cannot share a type id." % [other, result.type_id])
	var taken := {}
	for member: String in TEMPLATE_MEMBERS[template]:
		taken[member] = "the %s template" % TEMPLATE_INFO[template].name
	var properties := _members(request, "properties", "property", PROPERTY_TYPES, taken, errors)
	var outputs := _members(request, "outputs", "output", PORT_TYPES, taken, errors)
	var inputs := _members(request, "inputs", "input", PORT_TYPES, taken, errors)
	for entry: Dictionary in properties:
		var literal := default_literal(entry.type, str(entry.get("default", "")))
		if literal == "":
			errors.append("The default of the property \"%s\" is not a %s: %s" % [entry.name, entry.type, default_hint(entry.type)])
		entry["literal"] = literal
	if template == "effect":
		var look := str(request.get("look", "blank"))
		if look != "blank" and not look in Presets.ORDER:
			errors.append("Unknown starting look: %s." % look)
	if errors.is_empty():
		var origins := PackedStringArray()
		var texts := PackedStringArray()
		for line: Array in script_lines(template, str(request.get("description", "")).strip_edges(), result.display_name, properties, inputs, outputs):
			texts.append(line[0])
			origins.append(line[1])
		result.script = "\n".join(texts) + "\n"
		result.origins = origins
		result.ok = true
	return result


## The entity scene under `folder` (other than `scene_path`) whose file name gives `type_id`, or "".
## plan() runs on every keystroke of the New Entity dialog: the file names are compared cheaply
## first (letters and digits only), and only a scene whose name could give the id is read; a
## scene of the folder that is not an entity has no type and never collides.
static func _scene_with_type(folder: String, scene_path: String, type_id: String, prefix: String) -> String:
	var wanted := _name_key(scene_path)
	for other: String in TypesExport.scan(folder):
		if other == scene_path or _name_key(other) != wanted or TypesExport.type_id_for(other, prefix) != type_id:
			continue
		var root := TypesExport.root_of_file(other)
		if not root.is_empty() and not root.has("unreadable") and Entity.is_entity_script(root.script):
			return other
	return ""


static func _name_key(scene_path: String) -> String:
	var key := ""
	for character in TypesExport._ascii_turkish(scene_path.get_file().get_basename()).to_lower():
		if (character >= "a" and character <= "z") or (character >= "0" and character <= "9"):
			key += character
	return key


## Writes the script and the scene. Returns plan()'s Dictionary; `ok` is true when both files
## exist. On a failure nothing new is left behind.
static func create(request: Dictionary, folder := "", prefix := "") -> Dictionary:
	var result := plan(request, folder, prefix)
	if not result.ok:
		return result
	result.ok = false
	var errors: Array = result.errors
	var script_path: String = result.script_path
	var scene_path: String = result.scene_path
	var made := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(script_path.get_base_dir()))
	if made != OK:
		errors.append("Cannot create the folder %s (%s)." % [script_path.get_base_dir(), error_string(made)])
		return result
	var file := FileAccess.open(script_path, FileAccess.WRITE)
	if file == null:
		errors.append("Cannot write %s (%s)." % [script_path, error_string(FileAccess.get_open_error())])
		return result
	file.store_string(result.script)
	file.close()
	var script := ResourceLoader.load(script_path, "Script", ResourceLoader.CACHE_MODE_IGNORE) as Script
	if script == null or not Entity.is_entity_script(script):
		errors.append("The new script %s could not be loaded as a LeveldotEntity script (is the Leveldot Bridge imported? see the Output panel)." % script_path)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(script_path))
		return result
	script.take_over_path(script_path)
	var template := str(request.get("template", "empty"))
	var root := Node3D.new()
	root.name = script_path.get_file().get_basename().to_pascal_case()
	root.set_script(script)
	_build_nodes(root, template, str(request.get("look", "blank")))
	var scene := PackedScene.new()
	var error := scene.pack(root)
	if error == OK:
		error = ResourceSaver.save(scene, scene_path)
	root.free()
	if error != OK:
		errors.append("Cannot write %s (%s)." % [scene_path, error_string(error)])
		DirAccess.remove_absolute(ProjectSettings.globalize_path(script_path))
		return result
	result.ok = true
	return result


## "Pressure Plate" -> "pressure_plate"; "" when it cannot be a file name / type id.
static func file_name(text: String) -> String:
	var name := text.strip_edges().replace(" ", "_").replace("-", "_").to_snake_case()
	while name.contains("__"):
		name = name.replace("__", "_")
	return name if _matches(name, "^[a-z][a-z0-9_]*$") else ""


## The GDScript literal of a typed default ("" = the type's own default); "" when the text is
## not a value of that type.
static func default_literal(type: String, text: String) -> String:
	var value := text.strip_edges()
	if value == "":
		return str(TYPE_DEFAULTS.get(type, ""))
	match type:
		"bool":
			var lower := value.to_lower()
			if lower in ["true", "yes", "on", "1"]: return "true"
			if lower in ["false", "no", "off", "0"]: return "false"
		"int":
			if value.is_valid_int(): return str(value.to_int())
		"float":
			if value.is_valid_float() and is_finite(value.to_float()):
				var number := String.num(value.to_float(), 6)
				return number if number.contains(".") else number + ".0"
		"String":
			return "\"%s\"" % value.trim_prefix("\"").trim_suffix("\"").c_escape()
		"Vector3":
			var parts := value.replace("(", "").replace(")", "").split(",")
			if parts.size() == 3:
				var numbers := PackedStringArray()
				for part in parts:
					if not part.strip_edges().is_valid_float():
						return ""
					numbers.append(String.num(part.strip_edges().to_float(), 6))
				return "Vector3(%s)" % ", ".join(numbers)
		"Color":
			if Color.html_is_valid(value):
				var color := Color.html(value)
				return "Color(%s, %s, %s, %s)" % [String.num(color.r, 3), String.num(color.g, 3), String.num(color.b, 3), String.num(color.a, 3)]
	return ""


static func default_hint(type: String) -> String:
	match type:
		"bool": return "write true or false."
		"int": return "write a whole number, for example 3."
		"float": return "write a number, for example 1.5."
		"Vector3": return "write three numbers, for example 1, 0, 2."
		"Color": return "write a colour code, for example #ffcc00."
	return "leave it empty for the type's own default."


## Checks one list of the request and returns it cleaned: [{"name", "type", ...}].
static func _members(request: Dictionary, key: String, kind: String, types: Array, taken: Dictionary, errors: Array) -> Array:
	var out := []
	var list: Variant = request.get(key, [])
	if not list is Array:
		return out
	for raw: Variant in list:
		if not raw is Dictionary:
			continue
		var name := str(raw.get("name", "")).strip_edges()
		if name == "":
			continue  # an empty row of the dialog
		var type := str(raw.get("type", types[0]))
		var problem := name_problem(name)
		if problem != "":
			errors.append("The %s \"%s\" %s" % [kind, name, problem])
		elif taken.has(name):
			errors.append("The %s \"%s\" has the name of %s. Names must differ." % [kind, name, taken[name]])
		elif not type in types:
			errors.append("The %s \"%s\" has the type %s, which is not supported." % [kind, name, type])
		else:
			taken[name] = "another %s" % kind if not str(taken.get(name, "")).begins_with("the ") else taken[name]
			var entry: Dictionary = raw.duplicate()
			entry["name"] = name
			entry["type"] = type
			out.append(entry)
	return out


## "" or why `name` cannot be a member of an entity script.
static func name_problem(name: String) -> String:
	if not _matches(name, "^[a-z][a-z0-9_]*$"):
		return "must be lower case words joined by _ and start with a letter (for example turn_on)."
	if name in KEYWORDS:
		return "is a word of GDScript. Choose another name."
	if ClassDB.class_has_method(&"Node3D", name) or ClassDB.class_has_signal(&"Node3D", name) or name in Entity.RESERVED_METHODS:
		return "is already used by Godot's Node3D. Choose another name."
	for info in ClassDB.class_get_property_list(&"Node3D"):
		if info.name == name:
			return "is already a property of Godot's Node3D. Choose another name."
	var base := Entity as Script
	for info in base.get_script_method_list() + base.get_script_signal_list() + base.get_script_property_list():
		if info.name == name:
			return "is already used by LeveldotEntity. Choose another name."
	return ""


## The new script. Members of the template first, then the request's own.
static func script_text(template: String, description: String, display_name: String, properties: Array, inputs: Array, outputs: Array) -> String:
	var text := PackedStringArray()
	for line: Array in script_lines(template, description, display_name, properties, inputs, outputs):
		text.append(line[0])
	return "\n".join(text) + "\n"


## script_text() line by line, each with where it comes from: [[text, origin]], origin "base"
## (every entity script has it), "template" (the Starts as template) or "yours" (a row of the request).
static func script_lines(template: String, description: String, display_name: String, properties: Array, inputs: Array, outputs: Array) -> Array:
	var size: Vector3 = SIZES[template]
	var lines := []
	var add := func(origin: String, texts: Array) -> void:
		for text: String in texts:
			lines.append([text, origin])
	add.call("base", ["extends LeveldotEntity", "## " + (description.replace("\n", " ") if description != "" else display_name + "."), "#",
		"# A normal Godot script. The level editor learns the type from it:",
		"#   a signal            -> something the entity announces",
		"#   a public func       -> something it performs (a name starting with _ stays private)",
		"#   an @export var      -> a property set per entity in the level",
		"#   a ## comment above  -> the text the level editor shows for it",
		"# Change it freely: the Leveldot screen reads it again on every save.", "",
		"## Size of the box the level editor draws for this entity, in metres (every entity script has it).",
		"const LEVELDOT_EDITOR_SIZE := Vector3(%s, %s, %s)" % [String.num(size.x, 3), String.num(size.y, 3), String.num(size.z, 3)]])
	var signals := PackedStringArray()
	var exports := PackedStringArray()
	var state := PackedStringArray()
	var ready := PackedStringArray()
	var functions := PackedStringArray()
	match template:
		"trigger":
			signals.append_array(["## A body walked into the area.", "signal entered", "## A body left the area.", "signal exited"])
			exports.append_array(["## Off: bodies are ignored until something makes it perform enable.", "@export var enabled: bool = true",
				"## Reports entered only the first time.", "@export var once: bool = false"])
			state.append_array(["# Whether entered was reported (for once); only the script uses it.", "var _fired := false"])
			ready.append_array(["\t$Area.body_entered.connect(_on_body_entered)", "\t$Area.body_exited.connect(_on_body_exited)"])
			functions.append_array(["## Starts reacting to bodies.", "func enable() -> void:", "\tenabled = true", "", "",
				"## Stops reacting to bodies.", "func disable() -> void:", "\tenabled = false", "", "",
				"func _on_body_entered(_body: Node3D) -> void:", "\tif not enabled or (once and _fired):", "\t\treturn", "\t_fired = true", "\tentered.emit()", "", "",
				"func _on_body_exited(_body: Node3D) -> void:", "\tif enabled:", "\t\texited.emit()"])
		"switch":
			signals.append_array(["## It switched; the value is the new state.", "signal switched(on: bool)"])
			exports.append_array(["## On when the level starts.", "@export var starts_on: bool = false"])
			state.append_array(["# The state now; only the script uses it (not a property in the level).", "var is_on := false"])
			ready.append_array(["\tis_on = starts_on", "\t_show_state()"])
			functions.append_array(["## Switches it on.", "func turn_on() -> void:", "\t_switch(true)", "", "",
				"## Switches it off.", "func turn_off() -> void:", "\t_switch(false)", "", "",
				"## Switches to the other state.", "func toggle() -> void:", "\t_switch(not is_on)", "", "",
				"func _switch(value: bool) -> void:", "\tif is_on == value:", "\t\treturn", "\tis_on = value", "\t_show_state()", "\tswitched.emit(is_on)", "", "",
				"func _show_state() -> void:", "\t# Show is_on here: a light's visibility, a door's position, a sound...", "\tpass"])
		"effect":
			exports.append_array(["## On when the level starts. Off: nothing until something makes it perform start.", "@export var emitting: bool = true"])
			state.append_array(["# The particle node of the scene.", "@onready var particles: GPUParticles3D = $Particles"])
			ready.append("\tparticles.emitting = emitting")
			functions.append_array(["## Starts the effect.", "func start() -> void:", "\tparticles.emitting = true", "", "",
				"## Stops the effect (particles already in the air finish).", "func stop() -> void:", "\tparticles.emitting = false", "", "",
				"## Starts it when it is off, stops it when it is on.", "func toggle() -> void:", "\tparticles.emitting = not particles.emitting"])
	var own_signals := PackedStringArray()
	for entry: Dictionary in outputs:
		own_signals.append("signal %s" % entry.name if entry.type == "" else "signal %s(value: %s)" % [entry.name, entry.type])
	var own_exports := PackedStringArray()
	for entry: Dictionary in properties:
		own_exports.append("@export var %s: %s = %s" % [entry.name, entry.type, entry.literal])
	var own_functions := PackedStringArray()
	for entry: Dictionary in inputs:
		if not own_functions.is_empty():
			own_functions.append_array(["", ""])
		if entry.type == "":
			own_functions.append_array(["func %s() -> void:" % entry.name, "\tpass  # what performing it does"])
		else:
			own_functions.append_array(["func %s(_value: %s) -> void:" % [entry.name, entry.type], "\tpass  # what performing it does (rename _value to value when you use it)"])
	for block: Array in [[signals, own_signals], [exports, own_exports], [state, PackedStringArray()]]:
		if not (block[0] as PackedStringArray).is_empty() or not (block[1] as PackedStringArray).is_empty():
			add.call("base", [""])
			add.call("template", block[0])
			add.call("yours", block[1])
	if not ready.is_empty():
		add.call("base", ["", "", "func _ready() -> void:"])
		add.call("template", ready)
	if not functions.is_empty() or not own_functions.is_empty():
		add.call("base", ["", ""])
		add.call("template", functions)
		if not functions.is_empty() and not own_functions.is_empty():
			add.call("base", ["", ""])
		add.call("yours", own_functions)
	return lines


static func _build_nodes(root: Node3D, template: String, look: String) -> void:
	match template:
		"trigger":
			var size: Vector3 = SIZES.trigger
			var area := Area3D.new()
			area.name = "Area"
			root.add_child(area)
			area.owner = root
			var shape := BoxShape3D.new()
			shape.size = size
			var collider := CollisionShape3D.new()
			collider.name = "Shape"
			collider.shape = shape
			collider.position.y = size.y * 0.5  # the entity's origin is the middle of its base
			area.add_child(collider)
			collider.owner = root
		"effect":
			var particles := GPUParticles3D.new()
			particles.name = "Particles"
			if look in Presets.ORDER:
				Presets.configure(particles, look, Presets.defaults(look))
			else:
				_blank_particles(particles)
			root.add_child(particles)
			particles.owner = root


## A plain fountain of soft dots: something visible to start shaping from.
static func _blank_particles(particles: GPUParticles3D) -> void:
	var process := ParticleProcessMaterial.new()
	process.direction = Vector3.UP
	process.spread = 20.0
	process.initial_velocity_min = 1.5
	process.initial_velocity_max = 2.5
	process.scale_min = 0.6
	process.scale_max = 1.0
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.vertex_color_use_as_albedo = true
	material.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	material.billboard_keep_scale = true
	var quad := QuadMesh.new()
	quad.size = Vector2(0.15, 0.15)
	quad.material = material
	particles.amount = 32
	particles.lifetime = 1.5
	particles.process_material = process
	particles.draw_pass_1 = quad


static func _matches(text: String, pattern: String) -> bool:
	return RegEx.create_from_string(pattern).search(text) != null
