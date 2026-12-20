@tool
extends RefCounted
## Leveldot screen > Entity > Write Types File (and Project > Tools > Leveldot): writes what the level editor
## needs to know about this game's entities into one JSON file.
##
## Every .tscn under the entities folder whose root script extends LeveldotEntity
## becomes one type. Only the root's script is loaded (root_of_file), never the
## scene, and nothing is instantiated: no game code runs (a resource of the
## scene with a tool script of its own would run it when loaded). In the level editor: Entity Catalog > Import from Godot… and pick the
## file; after later exports, Update from Godot.
##
## Headless: godot --headless --path <game> -s res://addons/leveldot_bridge/editor/export_entity_types_cli.gd

const Entity := preload("../runtime/leveldot_entity.gd")
const Layout := preload("../runtime/leveldot_layout.gd")
const PreviewExport := preload("entity_preview_export.gd")

## Project Settings > Leveldot Bridge > Entities: the folder and the output.
const FOLDER_SETTING := Layout.ENTITIES_SETTING
## The first part of every type id ("game.door"). Not a setting anyone is shown (0.14.1): a type
## id is stored in every entity placed in a level, so changing the prefix later turns those
## entities into missing types, and nothing is gained by choosing it. A new game gets "game"; a
## value an older game already has in its project.godot keeps working, so its levels stay valid.
const PREFIX_SETTING := "leveldot_bridge/entities/id_prefix"
const OUTPUT_SETTING := Layout.TYPES_SETTING
## The folder and the file are in res://leveldot/ (runtime/leveldot_layout.gd).
const DEFAULTS := {FOLDER_SETTING: Layout.ENTITIES, PREFIX_SETTING: "game", OUTPUT_SETTING: Layout.TYPES_FILE}
const DEFAULT_SIZE := [0.6, 0.6, 0.6]
## The smallest side of a type's box in the file (a smaller LEVELDOT_EDITOR_SIZE is raised to it).
const MIN_SIZE := 0.01
const MAX_DEFINITIONS := 256
const SIZE_CONSTANT := "LEVELDOT_EDITOR_SIZE"
const CATEGORY_CONSTANT := "LEVELDOT_CATEGORY"
const NO_ENTITIES := "No scene under "  # how collect() begins the error of a folder without entities


static func register_settings() -> void:
	for name: String in DEFAULTS:
		if not ProjectSettings.has_setting(name):
			ProjectSettings.set_setting(name, DEFAULTS[name])
		ProjectSettings.set_initial_value(name, DEFAULTS[name])
		if name == PREFIX_SETTING:
			ProjectSettings.set_as_internal(name, true)  # kept and read, never listed
			continue
		ProjectSettings.set_as_basic(name, true)
		var info := {"name": name, "type": TYPE_STRING}
		if name == FOLDER_SETTING:
			info["hint"] = PROPERTY_HINT_DIR
		ProjectSettings.add_property_info(info)


static func setting(name: String) -> String:
	var value := str(ProjectSettings.get_setting(name, DEFAULTS[name])).strip_edges()
	return value if value != "" else str(DEFAULTS[name])


## Writes the types file. Returns {"ok", "path" (res://), "file" (on disk),
## "count", "type_ids", "skipped": [{"scene", "name", "kind", "reason"}],
## "errors": [String]}. On any error nothing is written.
static func export_types(folder := "", output := "", prefix := "", allow_empty := false) -> Dictionary:
	var source := (folder if folder != "" else setting(FOLDER_SETTING)).trim_suffix("/")
	var target := output if output != "" else setting(OUTPUT_SETTING)
	var found := collect(source, prefix if prefix != "" else setting(PREFIX_SETTING))
	if allow_empty and _no_entities(found) and DirAccess.dir_exists_absolute(source):
		found.errors = []  # the last type is gone: the file is written with no types
	var result := {"ok": false, "path": target, "file": ProjectSettings.globalize_path(target), "count": 0, "type_ids": [],
		"skipped": found.skipped, "errors": found.errors}
	if not target.begins_with("res://") or target.get_extension() != "json":
		result.errors.append("The output must be a .json file inside the project (res://...): %s" % target)
	if not result.errors.is_empty():
		return result
	var folder_problem := Layout.make_folder_for(target)
	if folder_problem != "":
		result.errors.append(folder_problem)
		return result
	var preview_problems := []
	PreviewExport.attach_previews(found.definitions, target.get_base_dir(), true, preview_problems)
	result.skipped.append_array(preview_problems)  # a preview that could not be made is listed, the type keeps its box
	# Whole or not at all: the level editor reads this file whenever it gets the focus back, and a
	# half-written file would be read as broken. Written beside it, checked, then renamed over it.
	var temp := target + ".tmp"
	var written := write_checked(ProjectSettings.globalize_path(temp), to_json(found.definitions))
	if written != "":
		result.errors.append("Cannot write %s (%s); the file is as it was." % [target, written])
		return result
	var replaced := replace_file(ProjectSettings.globalize_path(temp), ProjectSettings.globalize_path(target))
	if replaced == "temp":
		# the old file could not be put back either: keep the new one beside it rather than lose both
		result.errors.append("Cannot write %s; the new types are kept in %s." % [target, temp])
		return result
	if replaced != "":
		result.errors.append("Cannot write %s (the file is held open by another program); it is as it was." % target)
		return result
	PreviewExport.prune_unused(found.definitions, target.get_base_dir())
	result.ok = true
	result.count = found.definitions.size()
	for entry: Dictionary in found.definitions:
		result.type_ids.append(entry.type_id)
	return result


## Writes `text` to the file at `path` (a disk path) and reads it back: "" when every byte is there,
## else why not. A failed or cut write (a full disk) leaves no file behind, so a types file that was
## not written whole is never renamed over the good one.
static func write_checked(path: String, text: String) -> String:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return error_string(FileAccess.get_open_error())
	var stored := file.store_string(text)
	file.flush()
	var err := file.get_error()
	file.close()
	if not stored or err != OK:
		DirAccess.remove_absolute(path)
		return "the disk refused the write" if err == OK else error_string(err)
	if not intact(path, text):
		DirAccess.remove_absolute(path)
		return "the file written is not the whole text (a full disk?)"
	return ""


## Puts the file `temp` in place of `target` without ever leaving `target` missing: the old file is renamed
## to `<target>.old` first and goes only after the new one is in place, and comes back if that fails.
## "" when done; "intact" when `target` is as it was (the temp file is removed); "temp" when only the
## temp file holds the new content and `target` could not be restored. Disk paths, Godot 4.4 and later.
static func replace_file(temp: String, target: String) -> String:
	# never a plain rename onto `target`: Godot on Windows deletes an existing target first, and a rename
	# that then fails leaves no file at all
	var old := target + ".old"
	var had_old := FileAccess.file_exists(target)
	if had_old:
		if FileAccess.file_exists(old):
			DirAccess.remove_absolute(old)
		if not _move(target, old):
			DirAccess.remove_absolute(temp)  # the old file was not touched
			return "intact"
	if _move(temp, target):
		if had_old:
			DirAccess.remove_absolute(old)
		return ""
	if had_old and _move(old, target):
		DirAccess.remove_absolute(temp)
		return "intact"
	return "temp"  # the old file is in .old, the new one in the temp file: nothing is deleted


## Renames `from` to `to`; a failure is tried again for about a second (Windows holds a file that was
## just written or renamed for a moment: a virus scanner, the indexer).
static func _move(from: String, to: String) -> bool:
	var wait := 10
	for attempt in 8:
		if DirAccess.rename_absolute(from, to) == OK:
			return true
		if not FileAccess.file_exists(from):
			return false
		OS.delay_msec(wait)
		wait = mini(wait * 2, 250)
	return false


## True when the file at `path` holds exactly `text`.
static func intact(path: String, text: String) -> bool:
	return FileAccess.file_exists(path) and FileAccess.get_file_as_bytes(path) == text.to_utf8_buffer()


## Automatic export: writes the types file when the entities folder exists and what it
## holds now differs from the file. {} when there is nothing to do (no folder, no change);
## otherwise the result of export_types() (which may be a failure to report).
static func update_if_changed() -> Dictionary:
	var folder := setting(FOLDER_SETTING).trim_suffix("/")
	if not DirAccess.dir_exists_absolute(folder):
		return {}
	var found := collect(folder, setting(PREFIX_SETTING))
	if _no_entities(found):
		# a folder without entities (only "no scene extends LeveldotEntity"): not a Leveldot game,
		# unless a types file still lists types that were deleted since: then it is written empty
		return export_types("", "", "", true) if _stored_type_count(setting(OUTPUT_SETTING)) > 0 else {}
	var target := setting(OUTPUT_SETTING)
	if found.errors.is_empty():
		PreviewExport.attach_previews(found.definitions, target.get_base_dir(), false)
		if FileAccess.file_exists(target) and FileAccess.get_file_as_string(target) == to_json(found.definitions):
			return {}
	return export_types()


## True when collect() found no entity scene and nothing else went wrong: not an invalid id prefix,
## not an entity scene that cannot be a type, not a scene that could not be read (Godot importing).
static func _no_entities(found: Dictionary) -> bool:
	return found.definitions.is_empty() and found.skipped.is_empty() and found.errors.size() == 1 		and str(found.errors[0]).begins_with(NO_ENTITIES)


## How many definitions the types file at `target` lists (0 when it is missing or unreadable).
static func _stored_type_count(target: String) -> int:
	if not FileAccess.file_exists(target):
		return 0
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(target))
	return (parsed.definitions as Array).size() if parsed is Dictionary and parsed.get("definitions") is Array else 0


## True when `target` holds the same entity definitions (ignoring preview attachment overhead
## for fast UI status checks).
static func matches_stored(definitions: Array, target: String) -> bool:
	if not FileAccess.file_exists(target):
		return false
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(target))
	if not parsed is Dictionary or not parsed.get("definitions") is Array:
		return false
	var stored: Array = parsed.definitions
	if stored.size() != definitions.size():
		return false
	var normalized: Variant = JSON.parse_string(to_json(definitions))
	if not normalized is Dictionary or not normalized.get("definitions") is Array:
		return false
	var expected: Array = normalized.definitions
	for i in expected.size():
		if not stored[i] is Dictionary:
			return false
		var a := (expected[i] as Dictionary).duplicate(true)
		var b := (stored[i] as Dictionary).duplicate(true)
		for d: Dictionary in [a, b]:
			if d.get("editor_visual") is Dictionary:
				(d.editor_visual as Dictionary).erase("preview_model")
				(d.editor_visual as Dictionary).erase("preview_sha256")
				(d.editor_visual as Dictionary).erase("particles")
		if a != b:
			return false
	return true


## The definitions of every entity scene under `folder` (sorted by type id):
## {"definitions": [...], "skipped": [...], "errors": [String]}.
static func collect(folder: String, prefix: String) -> Dictionary:
	var result := {"definitions": [], "skipped": [], "errors": []}
	if not _matches(prefix, "^[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)*$"):
		result.errors.append("The id prefix \"%s\" must be lowercase words joined by dots, e.g. game or studio.game. It is the line entities/id_prefix under [leveldot_bridge] in project.godot: correct it there, or remove the line to use \"game\"." % prefix)
	if DirAccess.open(folder) == null:
		result.errors.append("The entities folder %s does not exist. Create it, or set Project Settings > Leveldot Bridge > Entities > Folder." % folder)
	if not result.errors.is_empty():
		return result
	var by_id := {}
	for scene_path in scan(folder):
		var root := root_of_file(scene_path)
		if root.has("unreadable"):
			result.skipped.append({"scene": scene_path, "name": scene_path.get_file(), "kind": "scene", "reason": "the scene could not be loaded"})
			continue
		if root.is_empty() or not Entity.is_entity_script(root.script):
			continue  # not an entity: other scenes may live in the folder
		var built := definition(scene_path, folder, prefix, root.name, root.script)
		for entry: Dictionary in built.skipped:
			result.skipped.append(entry)
		if built.error != "":
			result.errors.append(built.error)
			continue
		var type_id: String = built.definition.type_id
		if by_id.has(type_id):
			result.errors.append("%s and %s would both be the type %s: rename one of the scene files." % [by_id[type_id].runtime_scene, scene_path, type_id])
			continue
		by_id[type_id] = built.definition
	var ids := by_id.keys()
	ids.sort()
	for id: String in ids:
		result.definitions.append(by_id[id])
	if result.errors.is_empty() and ids.is_empty():
		result.errors.append(NO_ENTITIES + "%s has a root script that extends LeveldotEntity." % folder)
	if ids.size() > MAX_DEFINITIONS:
		result.errors.append("%d entity types were found; one file holds at most %d." % [ids.size(), MAX_DEFINITIONS])
	return result


## Every .tscn under `folder`, sorted (folders starting with "." are skipped).
static func scan(folder: String) -> PackedStringArray:
	var result := PackedStringArray()
	var dir := DirAccess.open(folder)
	if dir == null:
		return result
	var files := dir.get_files()
	files.sort()
	for file in files:
		if file.get_extension() == "tscn":
			result.append(folder.path_join(file))
	var folders := dir.get_directories()
	folders.sort()
	for sub in folders:
		if not sub.begins_with("."):
			result.append_array(scan(folder.path_join(sub)))
	return result


## {"name", "script"} of a scene's root node, read from the scene's stored
## state (an inherited scene takes the script of the scene it is based on);
## {} when the root has no script.
static func root_of(state: SceneState) -> Dictionary:
	var name := ""
	while state != null and state.get_node_count() > 0:
		if name == "":
			name = str(state.get_node_name(0))
		for i in state.get_node_property_count(0):
			if state.get_node_property_name(0, i) == &"script":
				var script := state.get_node_property_value(0, i) as Script
				return {"name": name, "script": script} if script != null else {}
		state = state.get_base_scene_state()
	return {}


## {"name", "script"} of the root node of the scene at `scene_path`, read from its text: only the
## root's script is loaded (the scenes it is based on are read the same way), never the scene, so
## nothing of it is made (a resource with a tool script of its own would run it when loaded). A
## binary .scn, or a root with a built-in script, is loaded whole. {} when the root has no
## script; {"unreadable": true} when the scene or its root's script cannot be read.
static func root_of_file(scene_path: String, depth := 0) -> Dictionary:
	if depth > 8 or not ResourceLoader.exists(scene_path):
		return {"unreadable": true}
	if scene_path.get_extension() != "tscn":
		return _root_of_loaded(scene_path)
	var ext := {}  # id -> path
	var name := ""
	var base := ""
	var in_root := false
	for raw: String in FileAccess.get_file_as_string(scene_path).split("
"):
		var line := raw.strip_edges()
		if line.begins_with("["):
			if in_root:
				break
			if line.begins_with("[ext_resource "):
				ext[_header_value(line, "id")] = _ext_path(line)
			elif line.begins_with("[node "):
				in_root = true
				name = _header_value(line, "name")
				base = str(ext.get(_reference(_header_value(line, "instance")), ""))
			continue
		if in_root and line.begins_with("script = "):
			var value := line.trim_prefix("script = ")
			if value == "null":
				return {}
			if not value.begins_with("ExtResource("):
				return _root_of_loaded(scene_path)  # a built-in script
			var script := ResourceLoader.load(str(ext.get(_reference(value), "")), "Script") as Script if ext.has(_reference(value)) else null
			return {"name": name, "script": script} if script != null else {"unreadable": true}
	if not in_root:
		return {"unreadable": true}
	if base == "":
		return {}
	var below := root_of_file(base, depth + 1)
	if below.is_empty() or below.has("unreadable"):
		return below
	return {"name": name if name != "" else str(below.name), "script": below.script}


static func _root_of_loaded(scene_path: String) -> Dictionary:
	var packed := ResourceLoader.load(scene_path, "PackedScene") as PackedScene
	return root_of(packed.get_state()) if packed != null else {"unreadable": true}


## The value of `key="…"` or `key=Thing("…")` in a .tscn section header ("" when absent).
static func _header_value(line: String, key: String) -> String:
	var found := RegEx.create_from_string("\\s%s=(\"[^\"]*\"|[A-Za-z]+\\(\"[^\"]*\"\\))" % key).search(line)
	if found == null:
		return ""
	var value := found.get_string(1)
	return value.substr(1, value.length() - 2) if value.begins_with("\"") else value


## "ExtResource(\"3\")" -> "3".
static func _reference(value: String) -> String:
	return value.get_slice("\"", 1) if value.contains("(\"") else ""


## An ext_resource header's file: its uid's path when the project knows the uid, else its path.
static func _ext_path(line: String) -> String:
	var uid := _header_value(line, "uid")
	if uid != "":
		var id := ResourceUID.text_to_id(uid)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return _header_value(line, "path")


## The script on the root of an entity scene ("" when it has none or the scene cannot be loaded).
static func script_path_of(scene_path: String) -> String:
	var root := root_of_file(scene_path)
	return str((root.script as Script).resource_path) if root.has("script") else ""


## One type: {"definition", "skipped": [...], "error": "" or why this scene
## cannot be a type}.
static func definition(scene_path: String, folder: String, prefix: String, root_name: String, script: Script) -> Dictionary:
	var result := {"definition": {}, "skipped": [], "error": ""}
	var type_id := type_id_for(scene_path, prefix)
	if type_id == "":
		result.error = "%s: the file name cannot become a type id. Start it with a letter and use letters, digits and _." % scene_path
		return result
	if not _matches(scene_path, "^res://(?!.*\\.\\.)[^\\\\\"<>|?*:\\x00-\\x1f]+\\.tscn$"):
		result.error = "%s: the path may not contain backslash, quote, < > | ? * : or two dots in a row. Rename the file or its folder." % scene_path
		return result
	var described := Entity.describe_script(script)
	for entry: Dictionary in described.skipped:
		result.skipped.append({"scene": scene_path, "name": entry.name, "kind": entry.kind, "reason": entry.reason})
	var size := DEFAULT_SIZE
	var current := script
	while current != null:
		var constants := current.get_script_constant_map()
		var size_key := SIZE_CONSTANT if constants.has(SIZE_CONSTANT) else ""
		if size_key != "":
			var value: Variant = constants[size_key]
			if value is Vector3 and value.is_finite() and value.x > 0.0 and value.y > 0.0 and value.z > 0.0:
				size = [Entity.plain_number(value.x), Entity.plain_number(value.y), Entity.plain_number(value.z)]
				if size.any(func(part: float) -> bool: return part < MIN_SIZE):
					# plain_number keeps six decimals: a tiny size would be written as 0, which the level editor refuses
					size = size.map(func(part: float) -> float: return maxf(part, MIN_SIZE))
					result.skipped.append({"scene": scene_path, "name": size_key, "kind": "constant", "reason": "a size below %s is raised to %s" % [MIN_SIZE, MIN_SIZE]})
			else:
				result.skipped.append({"scene": scene_path, "name": size_key, "kind": "constant", "reason": "must be a Vector3 with three sizes above zero; the default box is used"})
			break
		current = current.get_base_script()
	var category := category_for(scene_path, folder)
	current = script
	while current != null:
		var constants := current.get_script_constant_map()
		if constants.has(CATEGORY_CONSTANT):
			var value: Variant = constants[CATEGORY_CONSTANT]
			if value is String and value.strip_edges() != "" and value.length() <= 64:
				category = value.strip_edges()
			else:
				result.skipped.append({"scene": scene_path, "name": CATEGORY_CONSTANT, "kind": "constant", "reason": "must be a String of 1 to 64 characters; the folder name is used"})
			break
		current = current.get_base_script()
	var entry := {"schema_version": "1.0.0", "type_id": type_id, "display_name": display_name_for(root_name, scene_path), "category": category}
	if described.description != "":
		entry["description"] = described.description
	entry["runtime_scene"] = scene_path
	entry["editor_visual"] = {"kind": "box", "size": size}
	entry["properties"] = described.properties
	entry["inputs"] = described.inputs
	entry["outputs"] = described.outputs
	result.definition = entry
	return result


## "res://entities/PlayerStart.tscn" + "game" -> "game.player_start"; "" when
## the file name cannot become an id.
static func type_id_for(scene_path: String, prefix: String) -> String:
	# spaces and brackets (ordinary in a file name, never legal in an id before) become one space
	var plain := RegEx.create_from_string("[ (){}\\[\\]]+").sub(_ascii_turkish(scene_path.get_file().get_basename()), " ", true).strip_edges()
	var name := plain.to_snake_case()
	var cleaned := ""
	for character in name:
		cleaned += character if _matches(character, "^[a-z0-9_]$") else "_"
	return prefix + "." + cleaned if _matches(cleaned, "^[a-z][a-z0-9_]*$") else ""


## Turkish letters as the ASCII ones a type id is made of ("Kapı Işık" -> "Kapi Isik").
static func _ascii_turkish(text: String) -> String:
	for pair: Array in [["ç", "c"], ["Ç", "C"], ["ğ", "g"], ["Ğ", "G"], ["ı", "i"], ["İ", "I"], ["ö", "o"], ["Ö", "O"], ["ş", "s"], ["Ş", "S"], ["ü", "u"], ["Ü", "U"]]:
		text = text.replace(pair[0], pair[1])
	return text


## "PlayerStart" -> "Player Start"; the scene's file name when the root has none.
static func display_name_for(root_name: String, scene_path: String) -> String:
	var text := root_name.capitalize().strip_edges()
	return text if text != "" else scene_path.get_file().get_basename().capitalize()


## The sub-folder under the entities folder ("props/lights" -> "Props / Lights"), or "Game".
static func category_for(scene_path: String, folder: String) -> String:
	var relative := scene_path.get_base_dir().trim_prefix(folder.trim_suffix("/")).trim_prefix("/")
	var parts := PackedStringArray()
	for part in relative.split("/", false):
		parts.append(part.capitalize())
	return " / ".join(parts) if not parts.is_empty() else "Game"


## The file's text: same project, same bytes.
static func to_json(definitions: Array) -> String:
	return JSON.stringify({"schema_version": "1.0.0", "definitions": definitions}, "  ", false) + "\n"


## What the user reads after an export (dialog and command line).
static func summary(result: Dictionary) -> String:
	var lines := PackedStringArray()
	if result.ok:
		lines.append("%d entity type%s written to %s" % [result.count, "" if result.count == 1 else "s", result.path])
		lines.append(str(result.file))
		lines.append("")
		lines.append("In the level editor: Entity Catalog > Import from Godot… and pick this file. After later exports: Update from Godot.")
	else:
		lines.append("No entity types were written:")
		for message: String in result.errors:
			lines.append("• " + message)
	var skipped: Array = result.skipped
	if not skipped.is_empty():
		lines.append("")
		lines.append("Left out (%d):" % skipped.size())
		for entry: Dictionary in skipped:
			lines.append("• %s  %s %s: %s" % [str(entry.scene).get_file(), entry.kind, entry.name, entry.reason])
	return "\n".join(lines)


static func _matches(text: String, pattern: String) -> bool:
	return RegEx.create_from_string(pattern).search(text) != null
