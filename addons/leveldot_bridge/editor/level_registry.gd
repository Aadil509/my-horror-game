@tool
extends RefCounted
## Writes the game's level list: the file runtime/levels/leveldot_levels.gd
## reads in the running game to find the scene of a level a Level Exit leads to.
## One entry per built level of the game, plus the scene of the
## game that shows the level: a scene that instances its generated_world.tscn.
## With several such scenes the first one (by path) is used until one is chosen
## on the Leveldot screen; a choice is kept for as long as that scene still shows
## the level.
##
## The file is tool-owned (never a file of the game's own is replaced), is only
## written once a level of the game has a Player Start, a Level Exit or a
## reaction that goes to a level, and
## only when its content changes. No EditorInterface is needed: the command
## line and the checks use it too.

const LevelCatalog := preload("level_catalog.gd")
const LevelBuilder := preload("level_builder.gd")
const Levels := preload("../runtime/levels/leveldot_levels.gd")
const LevelList := preload("../runtime/levels/level_list.gd")
const Layout := preload("../runtime/leveldot_layout.gd")
const LIST_SCRIPT := "res://addons/leveldot_bridge/runtime/levels/level_list.gd"
## Walking the game for scenes stops after this many folders.
const MAX_FOLDERS := 4000
static var _reported_duplicates := PackedStringArray()


static func register_settings() -> void:
	_setting(Levels.LIST_SETTING, Levels.DEFAULT_LIST, {"type": TYPE_STRING, "hint": PROPERTY_HINT_SAVE_FILE, "hint_string": "*.tres"})
	_setting(Levels.MODE_SETTING, Levels.MODE_AUTO, {"type": TYPE_INT, "hint": PROPERTY_HINT_ENUM, "hint_string": "Automatic,Change Scene,Replace In Place"})
	_setting(Levels.FADE_SETTING, Levels.DEFAULT_FADE, {"type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "0,5,0.05,suffix:s"})
	_setting(Levels.PLACE_SETTING, true, {"type": TYPE_BOOL})


static func _setting(name: String, value: Variant, info: Dictionary) -> void:
	if not ProjectSettings.has_setting(name):
		ProjectSettings.set_setting(name, value)
	ProjectSettings.set_initial_value(name, value)
	ProjectSettings.set_as_basic(name, true)
	info["name"] = name
	ProjectSettings.add_property_info(info)


## Where the list is written (a res:// path).
static func list_path() -> String:
	return Layout.level_list()


## The entries the list should hold now. `infos`: LevelCatalog.describe of every
## export; `scenes`: world scene path -> the scenes that instance it
## (`game_scenes`); `previous`: the entries of the file as it is (choices are kept).
static func build(infos: Array, scenes: Dictionary, previous: Array, in_progress := {}, warnings := PackedStringArray()) -> Array:
	var chosen := {}
	var retained := {}
	for entry: Variant in previous:
		if not entry is Dictionary:
			continue
		if in_progress.has(str(entry.get("dir", ""))):
			retained[str(entry.get("id", ""))] = entry
		if entry.get("chosen") == true:
			chosen[str(entry.get("id", ""))] = str(entry.get("scene", ""))
	var out := []
	var seen := {}
	var ordered := infos.duplicate()
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var first := int(a.get("built_at", 0))
		var second := int(b.get("built_at", 0))
		return first > second if first != second else str(a.get("dir", "")) < str(b.get("dir", "")))
	for info: Dictionary in ordered:
		var id := str(info.get("id", ""))
		if not info.get("readable", false) or not info.get("has_scene", false) or id == "" or in_progress.has(str(info.dir)):
			continue
		if seen.has(id) or retained.has(id):
			var used_dir := str(retained[id].dir) if retained.has(id) else str(seen[id])
			warnings.append("Level %s (%s) was built in both %s and %s. The game uses %s." % [info.name, id, used_dir, info.dir, used_dir])
			continue
		seen[id] = info.dir
		var candidates := PackedStringArray(scenes.get(info.scene_path, PackedStringArray()))
		var scene := candidates[0] if not candidates.is_empty() else ""
		var kept: bool = chosen.has(id) and chosen[id] in candidates
		if kept:
			scene = chosen[id]
		var starts := []
		for start: Dictionary in info.get("starts", []):
			starts.append({"id": start.id, "name": start.name, "default": start.default})
		out.append({"id": id, "name": str(info.name), "dir": str(info.dir), "world": str(info.scene_path),
			"scene": scene, "scenes": Array(candidates), "chosen": kept, "starts": starts})
	out.append_array(retained.values())
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.dir < b.dir)
	return out


## True when a level of the game has a Player Start, a Level Exit or a
## reaction that goes to a level.
static func used(infos: Array) -> bool:
	for info: Dictionary in infos:
		if info.get("used", false):
			return true
		for key: String in ["starts", "exits", "level_reactions"]:
			if not (info.get(key, []) as Array).is_empty():
				return true
	return false


static func _unstable(dir: String) -> bool:
	return LevelBuilder.ExportBundle.in_progress(dir) or LevelBuilder.ExportBundle.locked(dir, LevelBuilder.REFRESH_LOCK) \
		or LevelBuilder.ScenePublication.pending(dir)


## Brings the list file up to date. Returns {"path", "written": bool, "count",
## "error": "" or why it could not be written, "levels": the entries}.
## Nothing is written while no level uses Player Starts, Level Exits or level
## reactions and the
## file does not exist yet.
static func update(exports := PackedStringArray(), have_exports := false) -> Dictionary:
	var path := list_path()
	var result := {"path": path, "written": false, "count": 0, "error": "", "levels": [], "warnings": PackedStringArray()}
	var dirs := exports if have_exports else LevelCatalog.find()
	var infos := []
	var worlds := PackedStringArray()
	var in_progress := {}
	for dir in dirs:
		if _unstable(dir):
			in_progress[dir] = true
			continue
		var info := LevelCatalog.built_description(dir)
		if _unstable(dir):
			in_progress[dir] = true
			continue
		if info.get("keep_previous", false) or info.get("legacy_stale", false):
			in_progress[dir] = true  # the previous list is the only matching start list
		elif not info.is_empty():
			infos.append(info)
			worlds.append(info.scene_path)
	var exists := FileAccess.file_exists(path)
	if not exists and not used(infos):
		return result
	var current: Resource = null
	if exists:
		current = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
		if current == null or current.get_script() == null or (current.get_script() as Script).resource_path != LIST_SCRIPT:
			result.error = "%s is not the Leveldot level list: it was left as it is. Rename it, or choose another file in Project Settings > Leveldot Bridge > Levels > List File." % path
			return result
	var previous: Array = current.get("levels") if current != null else []
	for entry: Variant in previous:
		if entry is Dictionary:
			var dir := str(entry.get("dir", ""))
			if dir != "" and _unstable(dir):
				in_progress[dir] = true
	var warnings := PackedStringArray()
	var entries := build(infos, game_scenes(worlds), previous, in_progress, warnings)
	var fresh := PackedStringArray()
	for warning in warnings:
		if not warning in _reported_duplicates:
			push_warning("Leveldot Bridge: " + warning)
			fresh.append(warning)
	_reported_duplicates = warnings
	result.warnings = fresh
	result.levels = entries
	result.count = entries.size()
	if current != null and var_to_str(previous) == var_to_str(entries):
		return result
	if current == null:
		current = LevelList.new()
	current.set("levels", entries)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var error := ResourceSaver.save(current, path)
	if error != OK:
		result.error = "Cannot write %s (%s)." % [path, error_string(error)]
		return result
	result.written = true
	return result


## Chooses the scene of the game that shows a level (it must be one of the
## scenes that instance its generated world). "" or why it was refused.
static func choose_scene(level_id: String, scene: String) -> String:
	var path := list_path()
	var current: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE) if FileAccess.file_exists(path) else null
	if current == null or not current.get("levels") is Array:
		return "The game has no level list yet."
	var entries: Array = (current.get("levels") as Array).duplicate(true)
	for entry: Variant in entries:
		if entry is Dictionary and entry.get("id") == level_id:
			if not scene in (entry.get("scenes", []) as Array):
				return "%s does not show this level." % scene
			entry["scene"] = scene
			entry["chosen"] = true
			current.set("levels", entries)
			var error := ResourceSaver.save(current, path)
			return "" if error == OK else "Cannot write %s (%s)." % [path, error_string(error)]
	return "The level is not in the list."


## For each of `worlds` (generated_world.tscn paths): the scenes of the game
## that instance it, sorted. Generated scenes, addons, hidden and ignored
## folders are left out.
static func game_scenes(worlds: PackedStringArray, root := "res://") -> Dictionary:
	var out := {}
	if worlds.is_empty():
		return out
	var wanted := {}
	for world in worlds:
		wanted[world] = true
		out[world] = []
	var queue := [root]
	var walked := 0
	while not queue.is_empty() and walked < MAX_FOLDERS:
		var folder: String = queue.pop_front()
		walked += 1
		var dir := DirAccess.open(folder)
		if dir == null or dir.file_exists(".gdignore"):
			continue
		for file in dir.get_files():
			if not file.get_extension() in ["tscn", "scn"] or file in [LevelBuilder.GENERATED_SCENE, LevelBuilder.COLLISION_SCENE]:
				continue
			var path := folder.path_join(file)
			for dependency in ResourceLoader.get_dependencies(path):
				var target := dependency_path(dependency)
				if wanted.has(target) and not path in (out[target] as Array):
					(out[target] as Array).append(path)
		for sub in dir.get_directories():
			if sub.begins_with(".") or sub.contains(".tmp-") or (folder == root and sub == "addons"):
				continue
			queue.append(folder.path_join(sub))
	for world: String in out:
		var list := PackedStringArray(out[world] as Array)
		list.sort()
		out[world] = list
	return out


## The res:// path one entry of ResourceLoader.get_dependencies names
## ("uid://…::::res://path", "uid://…" or a plain path).
static func dependency_path(dependency: String) -> String:
	var parts := dependency.split("::")
	var last := parts[parts.size() - 1]
	if last.begins_with("res://"):
		return last
	var first := parts[0]
	if first.begins_with("uid://"):
		var id := ResourceUID.text_to_id(first)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return last
