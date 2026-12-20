@tool
extends RefCounted
## What the game needs from a level besides its look, applied on every refresh:
## - the physics layers of the level's colliders (project settings, layer numbers "1, 3"), so a
##   game whose world is not on layer 1 does not have to move the bodies itself;
## - an optional navigation mesh baked from the level's static colliders, saved beside the
##   bundle as NAVMESH_FILE and placed in the generated world as Leveldot_Navigation, always with the
##   cell size / height of the project's navigation map (Godot warns otherwise and paths break
##   at the edges);
## - a check of every navigation mesh in the level's folder (a game's own bake, too) against
##   that map, so a mismatch is reported with the setting to change.
## No EditorInterface dependency: usable from the editor plugin, the CLI and tests.

const LAYER_SETTING := "leveldot_bridge/physics/level_collision_layers"
const MASK_SETTING := "leveldot_bridge/physics/level_collision_mask"
const DEFAULT_LAYERS := "1"
const DEFAULT_MASK := "1"
const BAKE_SETTING := "leveldot_bridge/navigation/bake"
const AGENT_HEIGHT_SETTING := "leveldot_bridge/navigation/agent_height"
const AGENT_RADIUS_SETTING := "leveldot_bridge/navigation/agent_radius"
const AGENT_CLIMB_SETTING := "leveldot_bridge/navigation/agent_max_climb"
const AGENT_SLOPE_SETTING := "leveldot_bridge/navigation/agent_max_slope"
const DEFAULT_AGENT_HEIGHT := 1.8
const DEFAULT_AGENT_RADIUS := 0.4
const DEFAULT_AGENT_CLIMB := 0.3
const DEFAULT_AGENT_SLOPE := 45.0
## Godot's own navigation map settings: the bake uses them, the check compares with them.
const MAP_CELL_SIZE_SETTING := "navigation/3d/default_cell_size"
const MAP_CELL_HEIGHT_SETTING := "navigation/3d/default_cell_height"
const NAVMESH_FILE := "generated_navigation.tres"
const NAVIGATION_NODE := "Leveldot_Navigation"
const META_GENERATED := "leveldot_generated"


## Project Settings > Leveldot Bridge > Physics (layers) and > Navigation, with their defaults.
static func register_settings() -> void:
	for setting: Array in [
			[LAYER_SETTING, DEFAULT_LAYERS, TYPE_STRING, PROPERTY_HINT_NONE, ""],
			[MASK_SETTING, DEFAULT_MASK, TYPE_STRING, PROPERTY_HINT_NONE, ""],
			[BAKE_SETTING, false, TYPE_BOOL, PROPERTY_HINT_NONE, ""],
			[AGENT_HEIGHT_SETTING, DEFAULT_AGENT_HEIGHT, TYPE_FLOAT, PROPERTY_HINT_RANGE, "0.1,10,0.05,or_greater,suffix:m"],
			[AGENT_RADIUS_SETTING, DEFAULT_AGENT_RADIUS, TYPE_FLOAT, PROPERTY_HINT_RANGE, "0.05,5,0.05,or_greater,suffix:m"],
			[AGENT_CLIMB_SETTING, DEFAULT_AGENT_CLIMB, TYPE_FLOAT, PROPERTY_HINT_RANGE, "0,5,0.05,or_greater,suffix:m"],
			[AGENT_SLOPE_SETTING, DEFAULT_AGENT_SLOPE, TYPE_FLOAT, PROPERTY_HINT_RANGE, "0,90,1,suffix:°"]]:
		if not ProjectSettings.has_setting(setting[0]):
			ProjectSettings.set_setting(setting[0], setting[1])
		ProjectSettings.set_initial_value(setting[0], setting[1])
		ProjectSettings.set_as_basic(setting[0], true)
		ProjectSettings.add_property_info({"name": setting[0], "type": setting[2], "hint": setting[3], "hint_string": setting[4]})


## "" or why `text` cannot be the value of the navigation setting `name`.
static func agent_problem(name: String, text: String) -> String:
	if not text.is_valid_float() or not is_finite(float(text)):
		return "A number."
	var value := float(text)
	match name:
		AGENT_HEIGHT_SETTING, AGENT_RADIUS_SETTING:
			if value <= 0.0:
				return "A number above 0."
		AGENT_CLIMB_SETTING:
			if value < 0.0:
				return "A number, 0 or more."
		AGENT_SLOPE_SETTING:
			if value < 0.0 or value > 90.0:
				return "Degrees from 0 to 90."
	return ""


## Bit value of a list of layer numbers ("1, 3" -> 5); -1 when the text is not such a list.
## Empty means no layer (0).
static func layer_bits(text: String) -> int:
	var bits := 0
	for part in text.replace(" ", "").split(",", false):
		if not part.is_valid_int() or int(part) < 1 or int(part) > 32:
			return -1
		bits |= 1 << (int(part) - 1)
	return bits


## "" or why `text` cannot be a list of physics layers.
static func layers_problem(text: String) -> String:
	return "Layer numbers 1 to 32, separated by commas (1, 3), or empty for none." if layer_bits(text) < 0 else ""


static func level_layer() -> int:
	return maxi(0, layer_bits(str(ProjectSettings.get_setting(LAYER_SETTING, DEFAULT_LAYERS))))


static func level_mask() -> int:
	return maxi(0, layer_bits(str(ProjectSettings.get_setting(MASK_SETTING, DEFAULT_MASK))))


## Puts the level's static colliders on the project's level layers. A Physics Body (RigidBody3D)
## goes on the same layers and also collides with them; its own mask bits are kept.
static func apply_layers(colliders: Node) -> void:
	var layer := level_layer()
	var mask := level_mask()
	for node in colliders.get_children():
		if node is StaticBody3D:
			(node as StaticBody3D).collision_layer = layer
			(node as StaticBody3D).collision_mask = mask
		elif node is RigidBody3D:
			(node as RigidBody3D).collision_layer = layer
			(node as RigidBody3D).collision_mask = ((node as RigidBody3D).collision_mask | layer | mask) if layer != 0 else mask


static func bake_enabled() -> bool:
	return bool(ProjectSettings.get_setting(BAKE_SETTING, false))


static func map_cell_size() -> float:
	return float(ProjectSettings.get_setting(MAP_CELL_SIZE_SETTING, 0.25))


static func map_cell_height() -> float:
	return float(ProjectSettings.get_setting(MAP_CELL_HEIGHT_SETTING, 0.25))


## The bake's settings: the map's cells, the agent from the project settings rounded to whole
## cells the way Godot's bake rounds them anyway (radius and height up, climb down), so the
## bake prints no precision warning.
static func configure(navmesh: NavigationMesh) -> void:
	var size := map_cell_size()
	var height := map_cell_height()
	navmesh.cell_size = size
	navmesh.cell_height = height
	navmesh.agent_height = ceilf(_setting(AGENT_HEIGHT_SETTING, DEFAULT_AGENT_HEIGHT) / height - 0.001) * height
	navmesh.agent_radius = ceilf(_setting(AGENT_RADIUS_SETTING, DEFAULT_AGENT_RADIUS) / size - 0.001) * size
	navmesh.agent_max_climb = floorf(_setting(AGENT_CLIMB_SETTING, DEFAULT_AGENT_CLIMB) / height + 0.001) * height
	navmesh.agent_max_slope = clampf(_setting(AGENT_SLOPE_SETTING, DEFAULT_AGENT_SLOPE), 0.0, 90.0)
	navmesh.filter_low_hanging_obstacles = true
	navmesh.filter_ledge_spans = true
	navmesh.filter_walkable_low_height_spans = true


static func _setting(name: String, fallback: float) -> float:
	var value := float(ProjectSettings.get_setting(name, fallback))
	return value if is_finite(value) and value >= 0.0 else fallback


## The triangles the agents walk on and around: every static collider of the level (props
## included; a prop's convex or box shape counts as its box). Physics Bodies move, so they are
## left out. `colliders` is Leveldot_Collision, not in a tree.
static func source_geometry(colliders: Node3D) -> NavigationMeshSourceGeometryData3D:
	var source := NavigationMeshSourceGeometryData3D.new()
	for body in colliders.get_children():
		if not body is StaticBody3D:
			continue
		for child in body.get_children():
			var shape_node := child as CollisionShape3D
			if shape_node == null or shape_node.shape == null:
				continue
			var xform := colliders.transform * (body as Node3D).transform * shape_node.transform
			if shape_node.shape is ConcavePolygonShape3D:
				source.add_faces((shape_node.shape as ConcavePolygonShape3D).get_faces(), xform)
			else:
				source.add_faces(_box_faces(shape_node.shape.get_debug_mesh().get_aabb()), xform)
	return source


static func _box_faces(box: AABB) -> PackedVector3Array:
	var c: Array[Vector3] = []
	for i in 8:
		c.append(box.get_endpoint(i))
	var faces := PackedVector3Array()
	# AABB endpoints: bit 0 = z, bit 1 = y, bit 2 = x
	for quad: Array in [[0, 1, 3, 2], [4, 6, 7, 5], [0, 4, 5, 1], [2, 3, 7, 6], [0, 2, 6, 4], [1, 5, 7, 3]]:
		faces.append_array(PackedVector3Array([c[quad[0]], c[quad[1]], c[quad[2]], c[quad[0]], c[quad[2]], c[quad[3]]]))
	return faces


static func ownership_problem(target: String) -> String:
	var access := DirAccess.open(target.get_base_dir())
	if access == null or access.is_link(target.get_file()) or DirAccess.dir_exists_absolute(target):
		return "%s is not the bridge's navigation mesh. Move it to let the bridge bake one." % target
	if not FileAccess.file_exists(target):
		return ""
	var mesh := ResourceLoader.load(target, "NavigationMesh", ResourceLoader.CACHE_MODE_IGNORE) as NavigationMesh
	if mesh == null or mesh.get_meta(META_GENERATED, false) != true:
		return "%s is not the bridge's navigation mesh. Rename it to let the bridge bake one." % target
	return ""


## Bake into a new resource, so even a cached mesh cannot change before publication.
static func bake(colliders: Node3D) -> Dictionary:
	var navmesh := NavigationMesh.new()
	navmesh.set_meta(META_GENERATED, true)
	configure(navmesh)
	var source := source_geometry(colliders)
	if not source.has_data():
		return {"navmesh": null, "warning": "The level has no static collision to walk on, so no navigation mesh was baked."}
	NavigationServer3D.bake_from_source_geometry_data(navmesh, source)
	if navmesh.get_polygon_count() == 0:
		return {"navmesh": navmesh, "warning": "The navigation mesh has no polygons: no floor is wide enough for an agent of radius %s m and height %s m (Leveldot > Settings > Navigation)." % [navmesh.agent_radius, navmesh.agent_height]}
	return {"navmesh": navmesh, "warning": ""}


## A NavigationRegion3D with the baked mesh, for the generated world.
static func region(navmesh: NavigationMesh) -> NavigationRegion3D:
	var node := NavigationRegion3D.new()
	node.name = NAVIGATION_NODE
	node.navigation_mesh = navmesh
	node.editor_description = "Leveldot: the level's navigation mesh (%s), baked by the Leveldot Bridge from the level's static colliders on every refresh (Leveldot > Settings > Navigation): do not edit it." % NAVMESH_FILE
	return node


## One sentence per navigation mesh in `dir` whose cells differ from the project's navigation
## map (Godot then warns at run time and paths can break at the edges); "" when all fit.
static func check_cells(dir: String) -> String:
	var size := map_cell_size()
	var height := map_cell_height()
	var notes := PackedStringArray()
	for file in DirAccess.get_files_at(dir):
		if file.get_extension() != "tres" or not _is_navmesh_file(dir.path_join(file)):
			continue
		var navmesh := ResourceLoader.load(dir.path_join(file), "NavigationMesh", ResourceLoader.CACHE_MODE_REUSE) as NavigationMesh
		if navmesh == null:
			continue
		var parts := PackedStringArray()
		if not is_equal_approx(navmesh.cell_size, size):
			parts.append("cell size %s (Project Settings > Navigation > 3D > Default Cell Size: %s)" % [navmesh.cell_size, size])
		if not is_equal_approx(navmesh.cell_height, height):
			parts.append("cell height %s (Default Cell Height: %s)" % [navmesh.cell_height, height])
		if not parts.is_empty():
			notes.append("%s is baked with %s. Godot warns about the mismatch and paths can break at the edges: set the project's value to the mesh's (Advanced Settings on), or bake with the project's." % [file, " and ".join(parts)])
	return " ".join(notes)


static func _is_navmesh_file(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_line().contains('type="NavigationMesh"')


## The UID in a text resource's first line (Godot knows the UID of a file only after its editor
## has scanned it), or ResourceUID.INVALID_ID.
static func file_uid(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ResourceUID.INVALID_ID
	var header := file.get_line()
	var at := header.find('uid="')
	return ResourceUID.text_to_id(header.substr(at + 5).get_slice('"', 0)) if header.begins_with("[gd_resource") and at >= 0 else ResourceUID.INVALID_ID
