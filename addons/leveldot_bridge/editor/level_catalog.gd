@tool
extends RefCounted
## What the Leveldot screen shows about one export folder: read from level.json and
## export_manifest.json only. Nothing is imported, built or written, and no EditorInterface is
## needed, so the command line and the checks can use it too.

const LevelBuilder := preload("level_builder.gd")
const LevelSignals := preload("../runtime/level_signals.gd")
const Layout := preload("../runtime/leveldot_layout.gd")
const LevelEditor := preload("level_editor_launcher.gd")
const BUNDLE_FILES := ["export_manifest.json", "level.json", "world.glb"]
const START_TYPE := "leveldot.player_start"
const EXIT_TYPE := "leveldot.level_exit"


## Every folder under `root` that holds a complete or recoverable export, sorted. Folders Godot ignores
## (.gdignore), hidden folders, addons and exports still being written (.tmp-) are left out.
static func find(root := "res://") -> PackedStringArray:
	var out := PackedStringArray()
	_find(root, out)
	out.sort()
	return out


static func _find(folder: String, out: PackedStringArray) -> void:
	var dir := DirAccess.open(folder)
	if dir == null or dir.file_exists(".gdignore"):
		return
	var complete := true
	for file: String in BUNDLE_FILES:
		if not dir.file_exists(file):
			complete = false
	if complete or LevelBuilder.ExportBundle.pending(folder):
		out.append(folder if folder.ends_with("://") else folder.trim_suffix("/"))
	for sub in dir.get_directories():
		if sub.begins_with(".") or sub.contains(".tmp-") or (folder == "res://" and sub == "addons"):
			continue
		_find(folder.path_join(sub), out)


## {"dir", "name", "id" (the level's project id), "readable", "problem", "objects", "entities",
##  "connections", "materials", "starts": [{"id", "name", "default"}] (its Player Starts, one of
##  them the default), "exits": [{"id", "name", "destination"}] (its Level Exits),
##  "level_reactions": [{"id", "destination"}] (its reactions that go to a level, export 3.3),
##  "signals": [name], "flags": [{"name", "initial"}], "schema", "generator", "exported" (unix
##  time of the manifest), "source" (the level project's folder the manifest names, absolute, or
##  "": level_editor_launcher.gd), "scene_path", "has_scene",
##  "types": [{"type_id", "scene", "count", "missing"}] sorted by type id}.
## `readable` is false when level.json cannot be read; `problem` then says why.
static func describe(dir: String) -> Dictionary:
	var info := {"dir": dir, "name": dir.get_file() if dir.get_file() != "" else "res://", "id": "", "readable": false, "problem": "",
		"starts": [], "exits": [], "level_reactions": [],
		"objects": 0, "entities": 0, "connections": 0, "materials": 0, "signals": [], "flags": [], "schema": "",
		"generator": "", "exported": 0, "types": [], "source": "",
		"scene_path": dir.path_join(LevelBuilder.GENERATED_SCENE), "has_scene": false}
	info.has_scene = FileAccess.file_exists(info.scene_path)
	var manifest_path := dir.path_join(LevelBuilder.MANIFEST_FILE)
	info.exported = FileAccess.get_modified_time(manifest_path) if FileAccess.file_exists(manifest_path) else 0
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
	if manifest is Dictionary:
		info.generator = str(manifest.get("generator_version", ""))
		info.source = LevelEditor.resolve(manifest, dir)
	var level: Variant = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join(LevelBuilder.LEVEL_FILE)))
	if not level is Dictionary:
		info.problem = "An export was interrupted. Refresh this level to recover it." if LevelBuilder.ExportBundle.pending(dir) else "level.json cannot be read. Export the level again from the level editor."
		return info
	info.schema = str(level.get("export_schema_version", ""))
	if info.schema != LevelBuilder.BundleValidator.SCHEMA_VERSION or (manifest is Dictionary and str(manifest.get("export_schema_version", "")) != info.schema):
		# refused by the bridge: it never reaches the level list
		info.problem = "This export was written by another Leveldot version. Export the level again from the level editor."
		return info
	info.readable = true
	info.id = str(level.get("source_project_id", ""))
	info.schema = str(level.get("export_schema_version", ""))
	var project_name := str(level.get("project_name", "")).strip_edges()
	if project_name != "":
		info.name = project_name
	info.objects = _list(level, "objects").size()
	info.connections = _list(level, "event_links").size()
	for record: Variant in _list(level, "event_links"):
		if record is Dictionary and record.get("target_kind") == "level":
			info.level_reactions.append({"id": str(record.get("id", "")), "destination": record.get("target_level")})
	info.materials = _list(level, "materials").size()
	for entry: Variant in _list(level, "signals"):
		if entry is Dictionary:
			info.signals.append(str(entry.get("name", "")))
	for entry: Variant in _list(level, "flags"):
		if entry is Dictionary:
			info.flags.append({"name": str(entry.get("name", "")), "initial": entry.get("initial", false) == true})
	var by_type := {}
	var marked := -1
	for entity: Variant in _list(level, "entities"):
		if not entity is Dictionary:
			continue
		info.entities += 1
		var values: Variant = entity.get("properties", {})
		if entity.get("type_id") == START_TYPE:
			if marked < 0 and values is Dictionary and values.get("default_start") == true:
				marked = info.starts.size()
			info.starts.append({"id": str(entity.get("id", "")), "name": str(entity.get("name", "")), "default": false})
		elif entity.get("type_id") == EXIT_TYPE:
			info.exits.append({"id": str(entity.get("id", "")), "name": str(entity.get("name", "")),
				"destination": values.get("destination") if values is Dictionary else null})
		var scene := str(entity.get("runtime_scene", ""))
		var type_id := str(entity.get("type_id", scene.get_file().get_basename()))
		if not by_type.has(type_id):
			# the built-in decal and prop are built by the bridge itself: they have no scene of the game
			var built_in := LevelBuilder.is_decal(entity) or LevelBuilder.is_prop(entity)
			by_type[type_id] = {"type_id": type_id, "scene": "" if built_in else scene, "count": 0, "missing": false}
		by_type[type_id].count += 1
	if not info.starts.is_empty():
		info.starts[maxi(marked, 0)].default = true  # the first marked one, else the first
	var ids := by_type.keys()
	ids.sort()
	for id: String in ids:
		info.types.append(by_type[id])
	return with_files(info)


## Fills in what depends on the game's other files and can change while level.json stays the
## same: whether the generated scene and each entity type's scene exist. Returns `info`.
static func with_files(info: Dictionary) -> Dictionary:
	info.has_scene = FileAccess.file_exists(info.scene_path)
	for entry: Dictionary in info.types:
		entry.missing = entry.scene != "" and not FileAccess.file_exists(entry.scene)
	return info


## Runtime list information comes from the built scene's text header, without
## loading its external dependencies (so an unimported world.glb or prop never
## drops a built level from levels.tres). Older scenes have the level.json hash
## and use the export's metadata when it is the same build.
static func built_description(dir: String) -> Dictionary:
	var path := dir.path_join(LevelBuilder.GENERATED_SCENE)
	if not FileAccess.file_exists(path):
		return {}
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty() or not text.begins_with("[gd_scene "):
		return {"keep_previous": true}
	var parsed := _parse_world_scene_metadata(text)
	if not parsed.get("parsed", false):
		return {"keep_previous": true}
	if not parsed.get("generated", false):
		return {}
	var id := str(parsed.get("id", ""))
	if id.is_empty():
		return {"keep_previous": true}
	var data: Variant = parsed.get("registry")
	if data is Dictionary:
		var name: Variant = parsed.get("name")
		return {"dir": dir, "scene_path": path, "has_scene": true, "readable": true, "id": id,
			"name": dir.get_file() if name == null or str(name).strip_edges().is_empty() else str(name),
			"starts": data.get("starts", []), "used": data.get("used", false), "built_at": data.get("built_at", 0)}
	var built_hash := str(parsed.get("level_sha256", ""))
	var export_hash := "sha256:" + FileAccess.get_sha256(dir.path_join(LevelBuilder.LEVEL_FILE))
	if built_hash != export_hash:
		return {"id": id, "legacy_stale": true}
	var info := describe(dir)
	info.built_at = FileAccess.get_modified_time(path)
	return info


## Parses root ownership and LeveldotIndex metadata from a .tscn file as text,
## skipping quoted strings so multiline string values cannot spoof headers.
static func _parse_world_scene_metadata(text: String) -> Dictionary:
	var token := RegEx.create_from_string('(?m)^\\[[^\\n\\]]*\\]|"(?:\\\\[\\s\\S]|[^"\\\\])*"')
	var headers := []
	var from := 0
	while from < text.length():
		var found := token.search(text, from)
		if found == null:
			break
		from = found.get_end()
		var matched := found.get_string()
		if matched.begins_with("["):
			headers.append({"header": matched, "start": found.get_start(), "end": from})
	if headers.is_empty():
		return {}
	var result := {"parsed": true, "generated": false}
	var saw_root := false
	for idx in headers.size():
		var header: String = headers[idx].header
		if not header.begins_with("[node "):
			continue
		var body_end: int = headers[idx + 1].start if idx + 1 < headers.size() else text.length()
		var body := text.substr(headers[idx].end, body_end - headers[idx].end)
		if not saw_root:
			saw_root = true
			if _tscn_property(body, "metadata/" + LevelBuilder.META_GENERATED) == true:
				result.generated = true
			else:
				return result
		elif header.contains('name="%s"' % LevelBuilder.INDEX_NODE) and header.contains('parent="."'):
			var id: Variant = _tscn_property(body, "metadata/leveldot_source_project_id")
			if id is String:
				result.id = id
			var name: Variant = _tscn_property(body, "metadata/leveldot_level_name")
			if name is String:
				result.name = name
			var sha: Variant = _tscn_property(body, "metadata/leveldot_level_sha256")
			if sha is String:
				result.level_sha256 = sha
			var registry: Variant = _tscn_property(body, "metadata/" + LevelBuilder.META_REGISTRY)
			if registry is Dictionary:
				result.registry = registry
			break
	return result


## The value of `key` in a node section of a .tscn. Godot writes a Dictionary or Array over several
## lines: the value runs until the next `name = ` line of the section.
static func _tscn_property(section_body: String, key: String) -> Variant:
	var prefix := key + " = "
	var next_property := RegEx.create_from_string("^[A-Za-z_][A-Za-z0-9_/:.]* = ")
	var lines := section_body.split("\n")
	for i in lines.size():
		var line := lines[i].trim_suffix("\r")
		if line.begins_with(prefix):
			var raw := line.substr(prefix.length())
			for j in range(i + 1, lines.size()):
				var more := lines[j].trim_suffix("\r")
				if next_property.search(more) != null:
					break
				raw += "\n" + more
			return str_to_var(raw.strip_edges())
	return null


static func _list(level: Dictionary, key: String) -> Array:
	var value: Variant = level.get(key, [])
	return value if value is Array else []


## The entity types of the level whose scene is not in the game (a refresh would stop with E301).
static func missing_scenes(info: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for entry: Dictionary in info.types:
		if entry.missing:
			out.append(entry.scene)
	return out


## Game code that uses the level's signals and flags, ready to paste ("" when it has none).
static func code_snippet(info: Dictionary, world_node := "World") -> String:
	if info.signals.is_empty() and info.flags.is_empty():
		return ""
	var lines := PackedStringArray(["var signals := $%s.get_node(\"Leveldot_Signals\")" % world_node])
	# the Godot signal Leveldot_Signals gives each level signal (the runtime's own rule)
	var members := LevelSignals.identifiers(info.signals)
	for i in info.signals.size():
		lines.append("signals.%s.connect(_on_%s)  # \"%s\"" % [members[i], members[i], info.signals[i]])
	for flag: Dictionary in info.flags:
		lines.append("if signals.get_flag(\"%s\"): pass" % flag.name)
	return "\n".join(lines) + "\n"


## A scene of the game's own that shows the level: a Node3D with the generated scene as its child
## "World". Returns "" or why it was not written; an existing file is never replaced.
static func create_game_scene(info: Dictionary, target: String) -> String:
	if not target.begins_with("res://") or target.get_extension() != "tscn":
		return "The scene must be a .tscn file inside the project (res://...)."
	if FileAccess.file_exists(target):
		return "%s already exists. Choose another name: your own scenes are never replaced." % target
	if target.get_file() == LevelBuilder.GENERATED_SCENE:
		return "generated_world.tscn is the bridge's own file. Choose another name."
	if Layout.is_generated(target) or FileAccess.file_exists(target.get_base_dir().path_join(LevelBuilder.MANIFEST_FILE)):
		return "%s is a folder Leveldot rewrites. Save your scene outside it, for example in %s." % [target.get_base_dir(), Layout.LEVEL_SCENES]
	if not FileAccess.file_exists(info.scene_path):
		return "%s does not exist yet. Refresh the level first." % info.scene_path
	var packed := ResourceLoader.load(info.scene_path, "PackedScene") as PackedScene
	if packed == null:
		return "%s cannot be loaded. Refresh the level first." % info.scene_path
	var root := Node3D.new()
	root.name = target.get_file().get_basename().to_pascal_case()
	var world := packed.instantiate()
	world.name = "World"
	root.add_child(world)
	world.owner = root
	var scene := PackedScene.new()
	var error := scene.pack(root)
	if error == OK:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(target.get_base_dir()))
		error = ResourceSaver.save(scene, target)
	root.free()
	return "" if error == OK else "Cannot write %s (%s)." % [target, error_string(error)]
