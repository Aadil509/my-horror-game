extends RefCounted
## What the Godot editor draws for an entity of a generated scene (editor/entity_preview.gd):
## the box the level editor draws for it (the type's editor_visual), its name and its colour.
## Nothing of the game is loaded or run: the built-in types are the table below, the game's own
## types come from its entity types file (read as JSON text), anything else is a 0.6 m box.
## No preload here, so the level editor's tests can load this file on its own and compare the
## table with BuiltinLevelFlow and BuiltinEffects (test_entity_preview_table.gd).

const DEFAULT_SIZE := Vector3(0.6, 0.6, 0.6)
## The level editor's 3D view colours (EntityProjection): entities cyan, a Player Start green, a
## Level Exit violet, a Trigger Area amber, a type whose game scene is missing red; selected, the selection colour.
const ENTITY_COLOR := Color(0.15, 0.7, 0.95)
const START_COLOR := Color(0.3, 0.85, 0.42)
const EXIT_COLOR := Color(0.66, 0.46, 0.96)
const TRIGGER_COLOR := Color(0.95, 0.58, 0.15)
const LIGHT_COLOR := Color(1.0, 0.9, 0.45)
const MARKER_COLOR := Color(0.25, 0.85, 0.78)
const CLIP_COLOR := Color(0.85, 0.35, 0.35)
const FOG_COLOR := Color(0.62, 0.78, 0.9)
const PROBE_COLOR := Color(0.45, 0.82, 0.88)
const MISSING_COLOR := Color(0.95, 0.1, 0.15)
const SELECTED_COLOR := Color(0.95, 0.7, 0.15)
const START_TYPE := "leveldot.player_start"
const EXIT_TYPE := "leveldot.level_exit"
const TRIGGER_TYPE := "leveldot.trigger_area"
const OMNI_LIGHT_TYPE := "leveldot.omni_light"
const SPOT_LIGHT_TYPE := "leveldot.spot_light"
const MARKER_TYPE := "leveldot.marker"
const CLIP_TYPE := "leveldot.clip_volume"
const FOG_TYPE := "leveldot.fog_volume"
const PROBE_TYPE := "leveldot.reflection_probe"
## The types every project has without a pack file: type id -> [display name, box size].
const BUILTIN := {
	"leveldot.player_start": ["Player Start", Vector3(0.6, 1.8, 0.6)],
	"leveldot.level_exit": ["Level Exit", Vector3(1.6, 2.2, 0.6)],
	"leveldot.trigger_area": ["Trigger Area", Vector3(2.0, 2.0, 2.0)],
	"leveldot.mover": ["Mover", Vector3(0.4, 0.4, 0.4)],
	"leveldot.omni_light": ["Omni Light", Vector3(0.4, 0.4, 0.4)],
	"leveldot.spot_light": ["Spot Light", Vector3(0.4, 0.4, 0.4)],
	"leveldot.marker": ["Marker", Vector3(0.5, 0.5, 0.5)],
	"leveldot.clip_volume": ["Clip Volume", Vector3(2.0, 2.0, 2.0)],
	"leveldot.fog_volume": ["Fog Volume", Vector3(4.0, 3.0, 4.0)],
	"leveldot.reflection_probe": ["Reflection Probe", Vector3(4.0, 3.0, 4.0)],
	"leveldot.fx_smoke": ["Smoke", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_ground_fog": ["Ground Fog", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_drip": ["Water Drip", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_dust": ["Dust Motes", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_fire": ["Fire", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_sparks": ["Sparks", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_embers": ["Embers", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_steam": ["Steam", Vector3(0.4, 0.4, 0.4)],
	"leveldot.fx_rain": ["Rain", Vector3(0.4, 0.4, 0.4)],
}


## The game's types file (entity_types.json) as type id -> {"name", "size", "kind"}; {} when the
## text is not such a file. Sizes are clamped the way the level editor clamps them.
static func parse_types(text: String) -> Dictionary:
	var out := {}
	var json := JSON.new()  # quiet: a broken file is only "no game types"
	if json.parse(text) != OK:
		return out
	var data: Variant = json.data
	if not data is Dictionary or not data.get("definitions") is Array:
		return out
	for entry: Variant in data.definitions:
		if not entry is Dictionary or not entry.get("type_id") is String:
			continue
		var visual: Variant = entry.get("editor_visual", {})
		var kind := str(visual.get("kind", "box")) if visual is Dictionary else "box"
		var raw: Variant = visual.get("size") if visual is Dictionary else null
		out[entry.type_id] = {"name": str(entry.get("display_name", entry.type_id)), "kind": kind, "size": size_of(raw)}
	return out


## A size array of a definition as a box: three numbers, each at least 5 cm (DEFAULT_SIZE otherwise).
static func size_of(raw: Variant) -> Vector3:
	if not raw is Array or raw.size() != 3:
		return DEFAULT_SIZE
	for n: Variant in raw:
		if not (n is int or n is float) or not is_finite(float(n)):
			return DEFAULT_SIZE
	return Vector3(clampf(float(raw[0]), 0.05, 10000.0), clampf(float(raw[1]), 0.05, 10000.0), clampf(float(raw[2]), 0.05, 10000.0))


## How an entity is drawn: {"size": Vector3, "kind": "box" | "sphere", "label": String,
## "color": Color, "flow": "" | "start" | "exit", "missing": bool}.
## `name` is the entity's name in the level ("" when unknown), `scene_exists` whether its game
## scene is in the project, `game_types` what parse_types read.
static func describe(type_id: String, name: String, scene_exists: bool, game_types: Dictionary) -> Dictionary:
	var type_name := type_id
	var size := DEFAULT_SIZE
	var kind := "box"
	if BUILTIN.has(type_id):
		type_name = BUILTIN[type_id][0]
		size = BUILTIN[type_id][1]
	elif game_types.has(type_id):
		type_name = game_types[type_id].name
		size = game_types[type_id].size
		kind = "sphere" if game_types[type_id].kind == "sphere" else "box"
	var flow := "start" if type_id == START_TYPE else ("exit" if type_id == EXIT_TYPE else "")
	var color := START_COLOR if flow == "start" else (EXIT_COLOR if flow == "exit" else (TRIGGER_COLOR if type_id == TRIGGER_TYPE else (LIGHT_COLOR if type_id == OMNI_LIGHT_TYPE or type_id == SPOT_LIGHT_TYPE else (MARKER_COLOR if type_id == MARKER_TYPE else (CLIP_COLOR if type_id == CLIP_TYPE else (FOG_COLOR if type_id == FOG_TYPE else (PROBE_COLOR if type_id == PROBE_TYPE else ENTITY_COLOR)))))))
	var label := type_name
	if name != "" and name != type_name:
		label = name if name.begins_with(type_name) else "%s · %s" % [name, type_name]
	if not scene_exists:
		color = MISSING_COLOR
		label += " (game scene missing)"
	return {"size": size, "kind": kind, "label": label, "color": color, "flow": flow, "missing": not scene_exists}
