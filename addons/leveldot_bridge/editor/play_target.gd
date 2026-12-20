@tool
extends RefCounted
## Play Level (the level editor's F5): which scene of the game to run so that the game
## starts at a level. The level's own scene of the game (one that instances its
## generated_world.tscn) when it has one; else the main scene, when that shows a level the
## running game can leave for this one (LeveldotLevels.launch_request does it on its first frame).
## Pure: refresh_cli.gd gathers the facts and writes the answer for the level editor.

const LevelCatalog := preload("level_catalog.gd")
const LevelRegistry := preload("level_registry.gd")
const Builder := preload("level_builder.gd")

const CREATE_SCENE := "On the Godot side, the Leveldot screen's Create Game Scene… makes a scene that shows the level; add your player to it."
## Cap on bytes read from a scene or script when heuristically checking if a main scene loads levels.
const MAX_INSPECT_BYTES := 262144


## `level`: the level's entry ({"id", "name", "world", "scene"}, as the level list has it; {} when
## the game does not know the level); `listed`: the level is in the game's level list file;
## `main_scene`: the game's main scene ("" without one); `main_shows`: the main scene instances a
## generated world. Returns {"scene": the scene to run ("" = the main scene), "problem": "" or why
## the game cannot be started at the level}.
static func choose(level: Dictionary, listed: bool, main_scene: String, main_shows: bool) -> Dictionary:
	var name := str(level.get("name", level.get("id", "")))
	if level.is_empty():
		return {"scene": "", "problem": "The level is not in the game after the refresh. Export it again."}
	var own := str(level.get("scene", ""))
	if own != "":
		return {"scene": own, "problem": ""}
	if main_scene == "":
		return {"scene": "", "problem": "No scene of the game shows %s, and the game has no main scene. %s" % [name, CREATE_SCENE]}
	if not main_shows:
		return {"scene": "", "problem": "No scene of the game shows %s, and the main scene (%s) shows no level, so the game cannot be taken there. %s (Or load a generated level / use LeveldotLevels in the main scene.)" % [name, main_scene, CREATE_SCENE]}
	if not listed:
		return {"scene": "", "problem": "No scene of the game shows %s, and the game has no level list yet (none of its levels has a Player Start or a Level Exit), so the main scene cannot change to it. Put a Player Start in the level. %s" % [name, CREATE_SCENE]}
	return {"scene": "", "problem": ""}


## Reads at most MAX_INSPECT_BYTES of UTF-8 text from `path`.
static func _read_capped(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var length := mini(file.get_length(), MAX_INSPECT_BYTES)
	if length <= 0:
		return ""
	return file.get_buffer(length).get_string_from_utf8()


## Heuristic check: true when a GDScript source loads a generated world at run time
## (e.g. Coin Rooms' main.gd calling `load(LEVEL)`), uses `LeveldotLevels`, or declares
## `LEVELDOT_PLAY_SCENE`. Pure text inspection: nothing is executed. Ignores comments,
## triple-quoted blocks (""" / '''), and identifier mentions inside string literals.
static func script_uses_levels(source: String, worlds := PackedStringArray()) -> bool:
	var in_triple := ""
	for raw in source.replace("\r\n", "\n").split("\n"):
		var code := ""
		var strings := ""
		var quote := ""
		var escaped := false
		var i := 0
		var n := raw.length()
		while i < n:
			if in_triple != "":
				if raw.substr(i, 3) == in_triple:
					in_triple = ""
					i += 3
				else:
					i += 1
				continue
			var ch := raw[i]
			if quote != "":
				if escaped:
					escaped = false
					strings += ch
				elif ch == "\\":
					escaped = true
				elif ch == quote:
					quote = ""
					strings += "\n"
				else:
					strings += ch
				i += 1
				continue
			if ch == "#":
				break
			var tri := raw.substr(i, 3)
			if tri == "\"\"\"" or tri == "'''":
				in_triple = tri
				i += 3
				continue
			if ch == "\"" or ch == "'":
				quote = ch
				i += 1
				continue
			code += ch
			i += 1
		if code.contains("LeveldotLevels") or code.contains("LEVELDOT_PLAY_SCENE"):
			return true
		if strings.contains(Builder.GENERATED_SCENE):
			return true
		for world in worlds:
			if world != "" and strings.contains(world):
				return true
	return false


## Heuristic check: true when `main` loads a generated level through its script (or declares
## `metadata/leveldot_play_scene = true`), so Play Level can start it even when no
## static ext_resource points at a `generated_world.tscn`. Reads at most MAX_INSPECT_BYTES per file.
static func main_uses_levels(main: String, worlds: PackedStringArray) -> bool:
	if main == "" or not FileAccess.file_exists(main):
		return false
	if main.get_extension() == "tscn":
		if _read_capped(main).contains("metadata/leveldot_play_scene = true"):
			return true
	for dependency in ResourceLoader.get_dependencies(main):
		var path := LevelRegistry.dependency_path(dependency)
		if path.get_extension() == "gd" and FileAccess.file_exists(path):
			if script_uses_levels(_read_capped(path), worlds):
				return true
	return false


## The game's main scene as a res:// path ("" without one).
static func main_scene() -> String:
	var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main.begins_with("uid://"):
		var id := ResourceUID.text_to_id(main)
		main = ResourceUID.get_id_path(id) if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id) else ""
	return main


## Everything refresh_cli writes for Play Level about `level_id`, read from the game as it is
## now: {"level_id", "name", "scene", "problem", "main_scene"}.
static func describe(level_id: String) -> Dictionary:
	var dirs := LevelCatalog.find()
	var infos := []
	var worlds := PackedStringArray()
	for dir in dirs:
		var info := LevelCatalog.describe(dir)
		infos.append(info)
		worlds.append(info.scene_path)
	var scenes := LevelRegistry.game_scenes(worlds)
	var main := main_scene()
	var main_shows := false
	for world: String in scenes:
		if main != "" and main in (scenes[world] as PackedStringArray):
			main_shows = true
	if not main_shows and main != "":
		main_shows = main_uses_levels(main, worlds)
	var listed := false
	var path := LevelRegistry.list_path()
	if FileAccess.file_exists(path):
		var list: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
		var entries: Variant = list.get("levels") if list != null else null
		if entries is Array:
			for entry: Variant in entries:
				if entry is Dictionary and entry.get("id") == level_id:
					listed = true
					if str(entry.get("scene", "")) != "":
						var chosen: Dictionary = entry
						var answer := choose(chosen, true, main, main_shows)
						answer.merge({"level_id": level_id, "name": str(chosen.get("name", "")), "main_scene": main})
						return answer
	var level := {}
	for entry: Dictionary in LevelRegistry.build(infos, scenes, []):
		if entry.id == level_id:
			level = entry
	var result := choose(level, listed, main, main_shows)
	result.merge({"level_id": level_id, "name": str(level.get("name", "")), "main_scene": main})
	return result
