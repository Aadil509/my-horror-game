@tool
extends RefCounted
## Everything the Leveldot screen shows, read in one pass: the exports found in the project
## with their state, the game's entity types and where they are placed. Reads files only; nothing
## is written and no EditorInterface is needed (the screen passes the editor's metadata in), so
## the command line and the checks can use it too.

const LevelCatalog := preload("level_catalog.gd")
const TypesExport := preload("entity_types_export.gd")
const LevelRegistry := preload("level_registry.gd")
const PreviewTypes := preload("entity_preview_types.gd")
const RefreshStatus := preload("refresh_status.gd")

## Level states, worst first (the list and the summary sort and count by them).
const STATES := ["unreadable", "missing", "failed", "warnings", "refreshing", "waiting", "noticed", "changed", "new", "ok"]
const PROBLEM_STATES := ["unreadable", "missing", "failed"]

## Built-in premade entities shipped with Leveldot Bridge, grouped for the Entities page:
## [type_id, group, scene_path, script_path, description].
const PREMADE := [
	["leveldot.player_start", "Level", "res://addons/leveldot_bridge/runtime/levels/player_start.tscn", "res://addons/leveldot_bridge/runtime/levels/player_start.gd",
		"Where the player spawns when entering a level."],
	["leveldot.level_exit", "Level", "res://addons/leveldot_bridge/runtime/levels/level_exit.tscn", "res://addons/leveldot_bridge/runtime/levels/level_exit.gd",
		"Doorway trigger that transitions to another level or Player Start."],
	["leveldot.marker", "Level", "res://addons/leveldot_bridge/runtime/entities/marker.tscn", "res://addons/leveldot_bridge/runtime/entities/marker.gd",
		"Named point and direction (-Z) for scripts, teleports or waypoints."],
	["leveldot.trigger_area", "Level", "res://addons/leveldot_bridge/runtime/entities/trigger_area.tscn", "res://addons/leveldot_bridge/runtime/entities/trigger_area.gd",
		"Invisible Area3D box that announces entered and exited."],
	["leveldot.omni_light", "Lights", "res://addons/leveldot_bridge/runtime/entities/omni_light.tscn", "res://addons/leveldot_bridge/runtime/entities/omni_light.gd",
		"Point light (OmniLight3D) controllable from Level Logic."],
	["leveldot.spot_light", "Lights", "res://addons/leveldot_bridge/runtime/entities/spot_light.tscn", "res://addons/leveldot_bridge/runtime/entities/spot_light.gd",
		"Cone spotlight (SpotLight3D) pointing along -Z, controllable from Level Logic."],
	["leveldot.clip_volume", "Volumes", "res://addons/leveldot_bridge/runtime/entities/clip_volume.tscn", "res://addons/leveldot_bridge/runtime/entities/clip_volume.gd",
		"Invisible StaticBody3D collider that blocks movement."],
	["leveldot.fog_volume", "Volumes", "res://addons/leveldot_bridge/runtime/entities/fog_volume.tscn", "res://addons/leveldot_bridge/runtime/entities/fog_volume.gd",
		"Local volumetric fog box (FogVolume)."],
	["leveldot.reflection_probe", "Volumes", "res://addons/leveldot_bridge/runtime/entities/reflection_probe.tscn", "res://addons/leveldot_bridge/runtime/entities/reflection_probe.gd",
		"Local reflection volume (ReflectionProbe) for glossy surfaces."],
	["leveldot.fx_smoke", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_smoke.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Rising smoke particle effect."],
	["leveldot.fx_ground_fog", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_ground_fog.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Low-lying ground fog particle effect."],
	["leveldot.fx_drip", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_drip.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Falling water drip particle effect."],
	["leveldot.fx_dust", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_dust.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Floating ambient dust motes particle effect."],
	["leveldot.fx_fire", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_fire.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Flickering fire particle effect with optional OmniLight3D."],
	["leveldot.fx_sparks", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_sparks.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Bouncing sparks particle effect with floor collision."],
	["leveldot.fx_embers", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_embers.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Glowing rising embers particle effect."],
	["leveldot.fx_steam", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_steam.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Pressurized steam jet particle effect."],
	["leveldot.fx_rain", "Effects", "res://addons/leveldot_bridge/runtime/effects/fx_rain.tscn", "res://addons/leveldot_bridge/runtime/effects/leveldot_effect.gd",
		"Falling rain volume particle effect."],
]


## {"levels": [level info + "state", "status", "result"], "types": read_types(),
##  "premade": read_premade(), "usage": {type id: [{"dir", "level", "count"}]}}.
## `done`: export folder -> SHA-256 of the manifest refreshed last; `results`: export folder ->
## {"time", "ok", "objects", "text"} of its last refresh (both kept by auto_refresh.gd).
## `cache` (optional, owned by the caller) keeps a level's parsed level.json until its files change.
## `known` (optional): the export folders, when the caller already has them (the editor's own
## file system lists them without walking the disk); otherwise the project is searched.
static func read(done := {}, results := {}, cache := {}, known: Variant = null) -> Dictionary:
	var model := {"levels": [], "types": read_types(), "premade": read_premade(), "usage": {}}
	var dirs: PackedStringArray = known if known is PackedStringArray else LevelCatalog.find()
	dirs.sort()
	for dir in dirs:
		var stamp := "%d %d" % [FileAccess.get_modified_time(dir.path_join("level.json")), FileAccess.get_modified_time(dir.path_join("export_manifest.json"))]
		var info: Dictionary
		if cache.has(dir) and cache[dir].stamp == stamp:
			info = LevelCatalog.with_files((cache[dir].info as Dictionary).duplicate(true))
		else:
			info = LevelCatalog.describe(dir)
			cache[dir] = {"stamp": stamp, "info": info.duplicate(true)}
		var result: Dictionary = results.get(dir, {}) if results.get(dir, {}) is Dictionary else {}
		var state := level_state(info, str(done.get(dir, "")), done.has(dir), result)
		info["state"] = state.state
		info["status"] = state.status
		info["result"] = result
		model.levels.append(info)
		for entry: Dictionary in info.types:
			if not model.usage.has(entry.type_id):
				model.usage[entry.type_id] = []
			model.usage[entry.type_id].append({"dir": dir, "level": info.name, "count": entry.count})
	for dir: String in cache.keys():
		if not dir in dirs and not dir.begins_with("#"):
			cache.erase(dir)
	link_levels(model.levels)
	var listed := read_list(cache)
	for info: Dictionary in model.levels:
		info["list"] = listed.get(info.id, {}) if info.readable else {}
		info["bake_note"] = bake_note(stale_bakes(info)) if info.readable else ""
	return model


## The LightmapGI bakes (.lmbake) of a level that are older than its world.glb: read
## only, cheap (file times and short scene texts, nothing is loaded): the .lmbake files in the
## export folder and in the folders of the game's scenes that show the level (`info.list`), and
## the .lmbake files those scenes name. [] when the level has no world.glb or no stale bake.
## `exported`: the export's time (unix seconds); 0 = the modified time of its world.glb.
static func stale_bakes(info: Dictionary, exported := 0) -> PackedStringArray:
	var out := PackedStringArray()
	var glb := str(info.dir).path_join("world.glb")
	if exported <= 0:
		exported = FileAccess.get_modified_time(glb) if FileAccess.file_exists(glb) else 0
	if exported <= 0:
		return out
	var folders := PackedStringArray([str(info.dir)])
	var scenes: Array = (info.get("list", {}) as Dictionary).get("scenes", []) if info.get("list") is Dictionary else []
	var bakes := PackedStringArray()
	for scene: Variant in scenes:
		var path := str(scene)
		if not path.get_base_dir() in folders:
			folders.append(path.get_base_dir())
		for named in baked_files_named(path):
			if not named in bakes:
				bakes.append(named)
	for folder in folders:
		for file in DirAccess.get_files_at(folder):
			if file.get_extension().to_lower() == "lmbake":
				var path := folder.path_join(file)
				if not path in bakes:
					bakes.append(path)
	bakes.sort()
	for path in bakes:
		var baked := FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0
		if baked > 0 and baked < exported:
			out.append(path)
	return out


## The .lmbake files a scene file names (its LightmapGI's data), read as text; [] for a scene
## that is missing, binary or larger than a few megabytes.
static func baked_files_named(scene_path: String) -> PackedStringArray:
	var out := PackedStringArray()
	if scene_path.get_extension().to_lower() != "tscn" or not FileAccess.file_exists(scene_path):
		return out
	var file := FileAccess.open(scene_path, FileAccess.READ)
	if file == null or file.get_length() > 4 * 1024 * 1024:
		return out
	var text := file.get_as_text()
	var at := text.find(".lmbake\"")
	while at >= 0:
		var start := text.rfind("\"", at - 1)
		if start >= 0:
			var path := text.substr(start + 1, at + 7 - start - 1)
			if path.begins_with("res://") and not path in out:
				out.append(path)
		at = text.find(".lmbake\"", at + 7)
	return out


## The Leveldot screen's note for stale bakes ("" when none).
static func bake_note(stale: PackedStringArray) -> String:
	if stale.is_empty():
		return ""
	var names := ", ".join(Array(stale).map(func(p: String) -> String: return p.get_file()))
	return "Lightmap bake older than the latest export (%s): bake the LightmapGI again in Godot to light the new geometry." % names


## The ways between the levels of the game, written into each level info:
## "leads_to": [{"via": "exit" / "reaction", "from": the exit's name ("" for a reaction),
##   "level_id", "level_name" (its name now when it is in the game), "start_name" (the Player
##   Start arrived at, "" for a level without one), "default": no start named, "dir": the export
##   folder of the destination ("" when it is not in the game), "problem": "" or what is wrong}],
## "entered_from": [{"dir", "level_name", "via", "from", "start_name"}] (the ways in from every
## level of the game, this one included) and "broken": how many destinations have a problem.
## An exit without a destination is no way (the level editor warns about it at export).
static func link_levels(levels: Array) -> void:
	var by_id := {}
	for info: Dictionary in levels:
		info["leads_to"] = []
		info["entered_from"] = []
		info["broken"] = 0
		if info.readable and str(info.id) != "" and not by_id.has(info.id):
			by_id[info.id] = info  # two folders with one level: the first one (sorted) is the level
	for info: Dictionary in levels:
		if not info.readable:
			continue
		var ways := []
		for exit: Dictionary in info.exits:
			if is_destination(exit.destination):
				ways.append(["exit", str(exit.name), exit.destination])
		for reaction: Dictionary in info.level_reactions:
			if is_destination(reaction.destination):
				ways.append(["reaction", "", reaction.destination])
		for way: Array in ways:
			var destination: Dictionary = way[2]
			var target: Dictionary = by_id.get(str(destination.level_id), {})
			var link := {"via": way[0], "from": way[1], "level_id": str(destination.level_id),
				"level_name": str(target.name) if not target.is_empty() else str(destination.get("level_name", "")),
				"start_name": start_name(destination, target), "default": destination.get("start_id") == null,
				"dir": str(target.get("dir", "")), "problem": destination_problem(destination, target)}
			info.leads_to.append(link)
			if link.problem != "":
				info.broken += 1
			if not target.is_empty():
				target.entered_from.append({"dir": info.dir, "level_name": info.name, "via": link.via, "from": link.from, "start_name": link.start_name})


## True for a destination of an exit or a reaction that names a level (LevelDestination of the
## level editor: {level_id, level_name, start_id, start_name}).
static func is_destination(value: Variant) -> bool:
	return value is Dictionary and value.get("level_id") is String and str(value.level_id) != ""


## The Player Start a destination arrives at, by its name in the level now (the remembered name
## when the level or the start is not there; "" when the level has no start at all).
static func start_name(destination: Dictionary, target: Dictionary) -> String:
	var starts: Array = target.get("starts", [])
	for start: Dictionary in starts:
		if (destination.get("start_id") == null and start.default) or start.id == str(destination.get("start_id", "")):
			return str(start.name)
	return str(destination.get("start_name", "")) if destination.get("start_name") is String else ""


## "" or what is wrong with a destination; `target` is the level info it names ({} when no
## export of the game is that level). The words are the level editor's (LevelDirectory.problem).
static func destination_problem(destination: Dictionary, target: Dictionary) -> String:
	if target.is_empty():
		return "The level \"%s\" is not exported into this game." % str(destination.get("level_name", destination.level_id))
	var start_id: Variant = destination.get("start_id")
	if start_id != null:
		for start: Dictionary in target.starts:
			if start.id == str(start_id):
				return ""
		return "\"%s\" has no Player Start \"%s\" any more." % [target.name, str(destination.get("start_name", start_id))]
	if (target.starts as Array).is_empty():
		return "\"%s\" has no Player Start to arrive at." % target.name
	return ""


## The game's level list (LevelRegistry, res://leveldot/generated/levels.tres) as level id -> its entry
## ({"scene", "scenes", "chosen", ...}); {} while the game has none. Read again only when the
## file changed (`cache` keeps it under "#level_list").
static func read_list(cache := {}) -> Dictionary:
	var path := LevelRegistry.list_path()
	if not FileAccess.file_exists(path):
		cache.erase("#level_list")
		return {}
	# its content, not its time: a choice is written within the second of the refresh before it
	var stamp := "%s %s" % [path, FileAccess.get_sha256(path)]
	if cache.has("#level_list") and cache["#level_list"].stamp == stamp:
		return cache["#level_list"].entries
	var out := {}
	var list: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if list != null and list.get("levels") is Array:
		for entry: Variant in list.get("levels"):
			if entry is Dictionary and str(entry.get("id", "")) != "":
				out[str(entry.id)] = entry
	cache["#level_list"] = {"stamp": stamp, "entries": out}
	return out


## How many destinations of the game's levels are broken (link_levels).
static func count_broken(model: Dictionary) -> int:
	var out := 0
	for info: Dictionary in model.get("levels", []):
		out += int(info.get("broken", 0))
	return out


## {"state": one of STATES, "status": one line for the user}.
static func level_state(info: Dictionary, done_sha: String, seen: bool, result: Dictionary) -> Dictionary:
	if not info.readable:
		return {"state": "unreadable", "status": info.problem}
	var eff_state := RefreshStatus.effective_state(result) if not result.is_empty() else ""
	if eff_state in RefreshStatus.ACTIVE_STATES:
		var active_msg := str(result.get("active_message", result.get("message", "Refreshing…")))
		return {"state": eff_state, "status": active_msg}
	var result_state := str(result.get("state", ""))
	var missing := LevelCatalog.missing_scenes(info)
	if not missing.is_empty():
		return {"state": "missing", "status": "%d entity scene%s of this level %s not in the game. Create or restore %s, then refresh. [E301]" % [
			missing.size(), "" if missing.size() == 1 else "s", "is" if missing.size() == 1 else "are", "it" if missing.size() == 1 else "them"]}
	var changed := done_sha != FileAccess.get_sha256(str(info.dir).path_join("export_manifest.json"))
	if changed:
		if result_state == RefreshStatus.STATE_SKIPPED and str(result.get("skip_reason", "")) == RefreshStatus.SKIP_AUTO_OFF:
			return {"state": "changed", "status": str(result.get("message", "Automatic refresh is off. Press Refresh to rebuild."))}
		if not seen and not info.has_scene:
			return {"state": "new", "status": "Not refreshed yet."}
		return {"state": "changed", "status": "Exported again since the last refresh."}
	if not result.is_empty() and (result_state == RefreshStatus.STATE_FAILED or result.get("ok", true) != true):
		var cause := str(result.get("message", "")).strip_edges()
		if cause == "":
			cause = first_line(str(result.get("text", "")))
		return {"state": "failed", "status": "The last refresh failed: %s" % cause}
	if not info.has_scene:
		return {"state": "failed", "status": "The last refresh made no scene. Refresh to see why."}
	if result_state == RefreshStatus.STATE_WARNINGS or (result.get("warnings") is Array and not (result.get("warnings") as Array).is_empty()):
		return {"state": "warnings", "status": "Refreshed with warnings."}
	return {"state": "ok", "status": "Up to date."}


## The first error of a refresh report (its headline "Refresh of … failed:" is skipped).
static func first_line(text: String) -> String:
	var lines := text.split("\n", false)
	if lines.size() > 1 and lines[0].ends_with("failed:"):
		return lines[1]
	return lines[0] if not lines.is_empty() else ""


## The game's entity types: {"folder", "folder_exists", "prefix", "output", "definitions": [...],
##  "scripts": {type id: script path}, "skipped": [...], "errors": [String], "empty" (no entity
##  type yet: not a problem), "file_exists", "file_current" (the types file says what the folder
##  holds now)}.
static func read_types() -> Dictionary:
	var folder := TypesExport.setting(TypesExport.FOLDER_SETTING).trim_suffix("/")
	var output := TypesExport.setting(TypesExport.OUTPUT_SETTING)
	var out := {"folder": folder, "folder_exists": DirAccess.dir_exists_absolute(folder), "prefix": TypesExport.setting(TypesExport.PREFIX_SETTING),
		"output": output, "definitions": [], "scripts": {}, "skipped": [], "errors": [], "empty": false,
		"file_exists": FileAccess.file_exists(output), "file_current": false}
	if not out.folder_exists:
		out.empty = true
		return out
	var found := TypesExport.collect(folder, out.prefix)
	out.definitions = found.definitions
	out.skipped = found.skipped
	out.errors = found.errors
	if found.definitions.is_empty() and found.skipped.is_empty() and found.errors.size() == 1 and str(found.errors[0]).begins_with("No scene under"):
		out.empty = true
		out.errors = []
	for definition: Dictionary in found.definitions:
		out.scripts[definition.type_id] = TypesExport.script_path_of(definition.runtime_scene)
	out.file_current = out.errors.is_empty() and out.file_exists and TypesExport.matches_stored(found.definitions, output)
	return out


## Built-in premade entities shipped with Leveldot Bridge, for read-only inspection on the Entities page.
static func read_premade() -> Array:
	var out := []
	for entry: Array in PREMADE:
		var id: String = entry[0]
		var scene: String = entry[2]
		if not FileAccess.file_exists(scene):
			continue
		var info: Array = PreviewTypes.BUILTIN.get(id, [id, PreviewTypes.DEFAULT_SIZE])
		var size: Vector3 = info[1]
		out.append({
			"type_id": id,
			"display_name": str(info[0]),
			"category": str(entry[1]),
			"runtime_scene": scene,
			"script": str(entry[3]),
			"description": str(entry[4]),
			"editor_visual": {"size": [size.x, size.y, size.z]},
			"properties": {},
			"inputs": {},
			"outputs": {},
			"premade": true,
		})
	return out


## How many levels are in each state: {"ok": 2, "changed": 1, ...} (only states that occur).
static func count_states(model: Dictionary) -> Dictionary:
	var counts := {}
	for info: Dictionary in model.levels:
		counts[info.state] = int(counts.get(info.state, 0)) + 1
	return counts
