@tool
extends RefCounted
## Where the Leveldot Bridge and the level editor put things in a game. Everything of
## Leveldot lives in one folder, res://leveldot/, split by who owns it:
##
##   res://leveldot/
##     generated/              written by Leveldot, rewritten on every export and refresh:
##       levels/<level>/         one export per level (world.glb, level.json,
##                               export_manifest.json, generated_world.tscn, …)
##       entity_types.json       the game's entity types, for the level editor
##       levels.tres             the game's level list (Player Starts, Level Exits)
##     entities/               your entity types (New Entity… / New Effect… write here)
##     levels/                 your scenes that show the levels (Create Game Scene… writes here)
##     after_refresh.gd        your after-refresh step (Settings > New…)
##
## Never edit what is under generated/; it can be deleted and exported again.
## The editor app has the same paths in export/godot_link.gd (a test compares them).

const ROOT := "res://leveldot"
const GENERATED := "res://leveldot/generated"
const EXPORTS := "res://leveldot/generated/levels"
const TYPES_FILE := "res://leveldot/generated/entity_types.json"
const LEVEL_LIST := "res://leveldot/generated/levels.tres"
const ENTITIES := "res://leveldot/entities"
const LEVEL_SCENES := "res://leveldot/levels"
const AFTER_REFRESH := "res://leveldot/after_refresh.gd"

## Project Settings > Leveldot Bridge that name a place.
const ENTITIES_SETTING := "leveldot_bridge/entities/folder"
const TYPES_SETTING := "leveldot_bridge/entities/output"
const LIST_SETTING := "leveldot_bridge/levels/list_file"

const SETTINGS_PREFIX := "leveldot_bridge/"


## The value of a Leveldot Bridge setting for code that runs in a game, where nothing registers the
## settings: the game's value, else `fallback`. `name` is the full `leveldot_bridge/...` name.
static func setting(name: String, fallback: Variant) -> Variant:
	return ProjectSettings.get_setting(name, fallback)


## The level list file (a res:// .tres path): the setting, else LEVEL_LIST.
static func level_list() -> String:
	var path := str(setting(LIST_SETTING, LEVEL_LIST)).strip_edges()
	if not (path.begins_with("res://") and path.get_extension() == "tres"):
		path = LEVEL_LIST
	return path


## True for res://leveldot/generated and everything in it: Leveldot's folder, where a file of the
## game's own would be lost.
static func is_generated(res_path: String) -> bool:
	var path := res_path.replace("\\", "/").simplify_path().trim_suffix("/")
	return path == GENERATED or path.begins_with(GENERATED + "/")


## Creates the folder `res_file` goes into; "" or a sentence for the user.
static func make_folder_for(res_file: String) -> String:
	var folder := res_file.get_base_dir()
	if DirAccess.dir_exists_absolute(folder):
		return ""
	var err := DirAccess.make_dir_recursive_absolute(folder)
	return "" if err == OK else "Cannot create %s (%s)." % [folder, error_string(err)]
