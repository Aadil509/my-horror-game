@tool
extends EditorNode3DGizmoPlugin
## Entities of a generated scene in the Godot editor's 3D view. An entity's node
## (runtime/entity_host.gd, deliberately inert in the editor) gets a gizmo: the box the level
## editor draws for its type, its name above it and its colour (entity_preview_types.gd), a
## Player Start's arrow, a Level Exit's door frame. Clicking the box selects the node, and the
## box moves, turns and scales with it.
## A gizmo is the editor's own drawing: it is never a node of the scene, so it is not saved
## into any .tscn and does not exist in the running game; no game scene or script is run for
## it. View > Gizmos > Leveldot Entities hides it.
## A built-in effect also runs its particles here, built by the effect presets
## the game runs; a game type whose scene has meshes is drawn as those meshes instead of its box
## (entity_preview_model.gd reads them with every script taken out). Particles cannot be a gizmo's
## mesh: they are their own render instances put in the scene's world (never nodes), kept on
## the node by sync(), which the plugin calls every frame. In a crowded scene labels fade sooner.
## Fire's flickering light and the floor Sparks land on are render instances
## too, of a light and a heightfield the RenderingServer makes directly (no node at all: a light
## shared with a node's own instance lit nothing).

const Types := preload("res://addons/leveldot_bridge/editor/entity_preview_types.gd")
const EngineCompat := preload("res://addons/leveldot_bridge/editor/engine_compat.gd")
const TypesExport := preload("res://addons/leveldot_bridge/editor/entity_types_export.gd")
const Model := preload("res://addons/leveldot_bridge/editor/entity_preview_model.gd")
const Presets := preload("res://addons/leveldot_bridge/runtime/effects/effect_presets.gd")
const HOST_SCRIPT := "res://addons/leveldot_bridge/runtime/entity_host.gd"
const NAME := "Leveldot Entities"
const EFFECT_PREFIX := "leveldot.fx_"
## The generated scene's root marker and its index node (level_builder.gd).
const META_GENERATED := "leveldot_generated"
const INDEX_NODE := "LeveldotIndex"
const META_OBJECTS := "leveldot_objects"
## Labels fade out between these distances (metres), as the level editor's do.
const FADE_FROM := 18.0
const HIDE_BEYOND := 45.0
## More entities than this in the open scene: labels fade out between these nearer distances.
const CROWD := 60
const CROWD_FADE_FROM := 6.0
const CROWD_HIDE_BEYOND := 14.0
## Labels keep their size on screen (about 13 px high in a 700 px high view at 100 % UI; they
## grow with the editor's UI scale, as its text does).
const LABEL_FONT_SIZE := 32
const LABEL_PIXEL := 0.0008
const LABEL_BACK := Color(0.05, 0.06, 0.08, 0.72)
## A model with more triangles is picked by its bounding box.
const MAX_PICK_FACES := 60000
## The 3D view's gizmo layer (Node3DEditorViewport::GIZMO_EDIT_LAYER): the editor's cameras see
## it, View > View Gizmos hides it, a game camera never has it.
const GIZMO_LAYER := 1 << 26

## Node instance id -> what was drawn for it last (describe() plus "type_id", "model",
## "particles", "crowded"). Checks read it.
var drawn := {}
## Node instance id -> {"node", "key", "items": [{"particles", "instance", "local"}], "at", "shown",
## "lights": [{"light" (RID), "instance", "local", "energy", "phase"}], "floors": [{"field" (RID), "instance", "offset"}]}.
var effects := {}
## Time spent drawing (microseconds) and how many draws, for the checks' cost measure.
var redraw_usec := 0
var redraws := 0
var _types := {}
var _types_key := ""
var _types_checked := -100000
var _materials := {}
var _selected: Array = []
## Scene path -> {"key", "checked", "entry"}; entry: {} or {"model" (entity_preview_model.gd
## read()), "key", "pick"}.
var _models := {}
var _crowd := {"root": 0, "checked": -100000, "count": 0}
var _menu: PopupMenu
## Shared shapes, label meshes per text, character meshes, whether a game scene exists (per second).
var _shapes := {}
var _labels := {}
var _glyphs := {}
var _exists := {}
var _menu_index := -1
var _label_pixel := 0.0


func _get_gizmo_name() -> String:
	return NAME


func _can_be_hidden() -> bool:
	return true


func _has_gizmo(node: Node3D) -> bool:
	return is_entity(node)


## True for an entity's node of a generated scene.
static func is_entity(node: Object) -> bool:
	if not node is Node3D:
		return false
	var script := (node as Node3D).get_script() as Script
	return script != null and script.resource_path == HOST_SCRIPT


func _redraw(gizmo: EditorNode3DGizmo) -> void:
	var started := Time.get_ticks_usec()
	gizmo.clear()
	var node := gizmo.get_node_3d()
	var look := look_of(node)
	if drawn.size() > 4096:
		for id: int in drawn.keys():
			if not is_instance_id_valid(id):
				drawn.erase(id)
	var selected := EditorInterface.get_selection().get_selected_nodes().has(node)
	var color: Color = Types.SELECTED_COLOR if selected else look.color
	var model: Dictionary = _model_of(look.scene) if look.game_type and not look.missing else {}
	var top: float = (look.size as Vector3).y
	look["model"] = model.has("pick")
	look["bounds"] = model.model.aabb if look.model else AABB()
	look["label_pixel"] = label_pixel()
	if look.model:
		# the type's own meshes instead of its box, with their materials, as in the game
		for item: Dictionary in model.model.meshes:
			gizmo.add_mesh(item.mesh, item.material, item.transform)
			if selected:
				gizmo.add_mesh(item.mesh, _tint(), item.transform)  # selected: tinted, a fill
		gizmo.add_collision_triangles(model.pick)
		top = maxf((model.model.aabb as AABB).end.y, 0.1)
	else:
		_draw_box(gizmo, look, color, selected)
	look["particles"] = _sync_particles(node, look, model)
	look["crowded"] = crowded()
	drawn[node.get_instance_id()] = look
	var label := _label_meshes(look.label)
	var above := Transform3D(Basis.IDENTITY, Vector3(0, top + 0.2, 0))
	gizmo.add_mesh(label.back, _label_back(selected, look.crowded), above)
	if label.text != null:
		gizmo.add_mesh(label.text, _label(selected, look.crowded), above)
	redraw_usec += Time.get_ticks_usec() - started
	redraws += 1


## The level editor's box (or sphere) of the type, its edges and arrows, and what a click hits.
## Shapes are shared by every entity of the same size and kind.
func _draw_box(gizmo: EditorNode3DGizmo, look: Dictionary, color: Color, selected: bool) -> void:
	var size: Vector3 = look.size
	var key := "%s|%s|%s" % [look.kind, size, look.flow]
	if not _shapes.has(key):
		var centre := Transform3D(Basis.IDENTITY, Vector3(0, size.y * 0.5, 0))
		var mesh: PrimitiveMesh
		if look.kind == "sphere":
			var sphere := SphereMesh.new()
			sphere.radius = 0.5
			sphere.height = 1.0
			mesh = sphere
			centre = Transform3D(Basis.IDENTITY.scaled(size), centre.origin)
		else:
			var box := BoxMesh.new()
			box.size = size
			mesh = box
		var pick := EngineCompat.triangle_mesh(_moved(mesh.get_faces(), centre))
		if _shapes.size() > 1024:
			_shapes.clear()
		_shapes[key] = {"mesh": mesh, "at": centre, "lines": lines_of(size, look.flow), "pick": pick}
	var shape: Dictionary = _shapes[key]
	gizmo.add_mesh(shape.mesh, _fill(color, selected), shape.at)
	gizmo.add_lines(shape.lines, _line(color, selected))
	gizmo.add_collision_triangles(shape.pick)


## A label's text mesh (null when it has no visible character) and its dark back, made once per
## text from cached character triangles (a TextMesh per label outlines every glyph again, about
## 2 ms; reading a mesh back from the renderer stalls on the GPU).
func _label_meshes(text: String) -> Dictionary:
	if _labels.has(text):
		return _labels[text]
	var font := ThemeDB.fallback_font
	var pixel := label_pixel()
	var width := 0.0
	for character in text:
		width += font.get_char_size(character.unicode_at(0), LABEL_FONT_SIZE).x * pixel
	var points := PackedVector3Array()
	var x := -width * 0.5
	for character in text:
		var glyph := _glyph(character)
		if not glyph.is_empty():
			points.append_array(Transform3D(Basis.IDENTITY, Vector3(x, 0, 0)) * glyph)
		x += font.get_char_size(character.unicode_at(0), LABEL_FONT_SIZE).x * pixel
	var mesh: ArrayMesh = null
	if not points.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = points
		mesh = ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var back := QuadMesh.new()
	var line := LABEL_FONT_SIZE * pixel
	back.size = Vector2(width + line * 0.6, line * 1.35)
	if _labels.size() > 4096:
		_labels.clear()
	_labels[text] = {"text": mesh, "back": back}
	return _labels[text]


## One character's triangles, left-aligned (empty for a character without any, such as a space);
## made on the CPU by TextMesh once per character.
func _glyph(character: String) -> PackedVector3Array:
	if not _glyphs.has(character):
		var mesh := TextMesh.new()
		mesh.text = character
		mesh.font = ThemeDB.fallback_font
		mesh.font_size = LABEL_FONT_SIZE
		mesh.pixel_size = label_pixel()
		mesh.curve_step = 2.0  # enough for a label about 13 px high
		mesh.depth = 0.0
		mesh.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		var arrays := mesh.get_mesh_arrays()
		var triangles := PackedVector3Array()
		if arrays.size() > Mesh.ARRAY_VERTEX and arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array:
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var indices: Variant = arrays[Mesh.ARRAY_INDEX] if arrays.size() > Mesh.ARRAY_INDEX else null
			if indices is PackedInt32Array and not (indices as PackedInt32Array).is_empty():
				for index: int in indices:
					triangles.append(vertices[index])
			else:
				triangles = vertices
		_glyphs[character] = triangles
	return _glyphs[character]


## A label's world size per font pixel: LABEL_PIXEL at the editor's UI scale (which changes only
## with a restart of the editor).
func label_pixel() -> float:
	if _label_pixel <= 0.0:
		_label_pixel = LABEL_PIXEL * maxf(EditorInterface.get_editor_scale(), 0.5)
	return _label_pixel


## What `node` is drawn as: describe() for its type, its name in the level and its game scene,
## plus "type_id", "scene" and "game_type" (a type of the game, not a built-in one).
func look_of(node: Node3D) -> Dictionary:
	var type_id := str(node.get_meta("leveldot_entity_type_id", ""))
	var id := str(node.get_meta("leveldot_entity_id", ""))
	var scene := str(node.get("runtime_scene")) if node.get("runtime_scene") != null else ""
	var look := Types.describe(type_id, name_in_level(node, id), scene != "" and _scene_exists(scene), game_types())
	look["type_id"] = type_id
	look["scene"] = scene
	look["game_type"] = not Types.BUILTIN.has(type_id)
	return look


## ResourceLoader.exists, asked at most once a second per scene.
func _scene_exists(scene: String) -> bool:
	var now := Time.get_ticks_msec()
	var known: Array = _exists.get(scene, [])
	if known.is_empty() or now - int(known[1]) >= 1000:
		known = [ResourceLoader.exists(scene), now]
		_exists[scene] = known
	return known[0]


## The entity's name in the level editor, from the generated scene's index ("" when not found).
static func name_in_level(node: Node, id: String) -> String:
	var root := node.get_parent()
	while root != null and not root.has_meta(META_GENERATED):
		root = root.get_parent()
	var index := root.get_node_or_null(INDEX_NODE) if root != null else null
	if index == null:
		return ""
	var objects: Variant = index.get_meta(META_OBJECTS, {})
	var item: Variant = objects.get(id) if objects is Dictionary else null
	return str(item.get("name", "")) if item is Dictionary else ""


## The game's own types (its entity types file), read again when the file changed; checked at
## most once a second.
func game_types() -> Dictionary:
	var now := Time.get_ticks_msec()
	if now - _types_checked < 1000:
		return _types
	_types_checked = now
	var path := TypesExport.setting(TypesExport.OUTPUT_SETTING)
	var key := "%s|%d" % [path, FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0]
	if key != _types_key:
		_types_key = key
		_types = Types.parse_types(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else {}
	return _types


## The meshes (and particles) of a game type's scene, read again when the scene file changed
## (checked at most once a second); {} when it has neither. With meshes, also "pick" (the
## triangles a click hits).
func _model_of(scene: String) -> Dictionary:
	if scene == "":
		return {}
	var now := Time.get_ticks_msec()
	var cached: Dictionary = _models.get(scene, {})
	if not cached.is_empty() and now - int(cached.checked) < 1000:
		return cached.entry
	var key := str(FileAccess.get_modified_time(scene)) if FileAccess.file_exists(scene) else ""
	if cached.is_empty() or cached.key != key:
		var model := Model.read(scene)
		var entry := {}
		if not model.meshes.is_empty() or not model.particles.is_empty():
			entry = {"model": model, "key": scene + "|" + key}
		if not model.meshes.is_empty():
			var faces := PackedVector3Array()
			for item: Dictionary in model.meshes:
				if faces.size() <= MAX_PICK_FACES * 3:
					faces.append_array(_moved((item.mesh as Mesh).get_faces(), item.transform))
			var bounds: AABB = model.aabb
			if faces.size() > MAX_PICK_FACES * 3:
				var box := BoxMesh.new()
				box.size = bounds.size
				faces = _moved(box.get_faces(), Transform3D(Basis.IDENTITY, bounds.get_center()))
			var pick := EngineCompat.triangle_mesh(faces)
			entry["pick"] = pick
		cached = {"key": key, "entry": entry}
	cached["checked"] = now
	_models[scene] = cached
	return cached.entry


## True when the open scene has more than CROWD entities (counted at most once a second).
func crowded() -> bool:
	var root := EditorInterface.get_edited_scene_root()
	var now := Time.get_ticks_msec()
	var id := root.get_instance_id() if root != null else 0
	if id != int(_crowd.root) or now - int(_crowd.checked) >= 1000:
		var count := 0
		if root != null:
			for child: Node in root.find_children("*", "Node3D", true, false):
				if is_entity(child):
					count += 1
		_crowd = {"root": id, "checked": now, "count": count}
	return int(_crowd.count) > CROWD


## The particles a node shows: a built-in effect's (effect_presets.gd, from the entity's own
## settings; always playing, as in the level editor) or those of its type's scene. Rebuilt only
## when what they come from changed. Returns how many systems it has.
func _sync_particles(node: Node3D, look: Dictionary, model: Dictionary) -> int:
	var specs := []
	var key := ""
	var type_id: String = look.type_id
	if type_id.begins_with(EFFECT_PREFIX) and Types.BUILTIN.has(type_id):
		var values: Variant = node.get("entity_properties")
		values = values if values is Dictionary else {}
		specs.append({"preset": type_id.trim_prefix(EFFECT_PREFIX), "values": values, "transform": Transform3D.IDENTITY})
		key = JSON.stringify([type_id, values])
	elif not model.is_empty():
		for item: Dictionary in model.model.particles:
			specs.append({"properties": item.properties, "transform": item.transform})
		key = model.key
	var id := node.get_instance_id()
	var record: Dictionary = effects.get(id, {})
	if not record.is_empty() and record.key != key:
		_drop(id)
		record = {}
	if specs.is_empty() or not node.is_inside_tree() or node.get_world_3d() == null:
		return 0
	if record.is_empty():
		record = {"node": node, "key": key, "items": [], "at": Transform3D(), "shown": true, "lights": [], "floors": []}
		var scenario := node.get_world_3d().scenario
		for spec: Dictionary in specs:
			var particles := GPUParticles3D.new()  # never in a tree: it only holds the particles' settings
			if spec.has("preset"):
				Presets.configure(particles, spec.preset, spec.values)
			else:
				for property: String in spec.properties:
					particles.set(property, spec.properties[property])
			particles.emitting = true
			# the particles' own render instance put in the scene's world: a second instance of the
			# same particles would not do, the first one (in no world) sets their emission
			# transform back to the origin, so world-space particles rose from the world's origin
			var instance := particles.get_instance()
			RenderingServer.instance_set_scenario(instance, scenario)
			RenderingServer.instance_set_layer_mask(instance, GIZMO_LAYER)
			RenderingServer.instance_geometry_set_cast_shadows_setting(instance, RenderingServer.SHADOW_CASTING_SETTING_OFF)
			particles.restart()
			record.items.append({"particles": particles, "instance": instance, "local": spec.transform})
			if not spec.has("preset"):
				continue
			var light := OmniLight3D.new()  # only holds the preset's settings
			var energy := Presets.configure_light(light, spec.preset, spec.values)
			if energy > 0.0:
				var made := RenderingServer.omni_light_create()
				RenderingServer.light_set_color(made, light.light_color)
				RenderingServer.light_set_param(made, RenderingServer.LIGHT_PARAM_ENERGY, energy)
				RenderingServer.light_set_param(made, RenderingServer.LIGHT_PARAM_RANGE, light.omni_range)
				RenderingServer.light_set_param(made, RenderingServer.LIGHT_PARAM_ATTENUATION, light.omni_attenuation)
				RenderingServer.light_set_shadow(made, light.shadow_enabled)
				RenderingServer.light_omni_set_shadow_mode(made, RenderingServer.LIGHT_OMNI_SHADOW_CUBE)
				RenderingServer.light_set_bake_mode(made, RenderingServer.LIGHT_BAKE_DISABLED)
				# a light's layers are the layers it lights (not the gizmo layer, where it would light
				# nothing); hiding Leveldot Entities hides it with the particles
				var lit := RenderingServer.instance_create2(made, scenario)
				record.lights.append({"light": made, "instance": lit, "local": Transform3D(Basis.IDENTITY, light.position),
					"energy": energy, "phase": float(id % 6283) * 0.001})
			light.free()
			var field := GPUParticlesCollisionHeightField3D.new()  # only holds the preset's settings
			if Presets.configure_floor(field, spec.preset, spec.values):
				var made := RenderingServer.particles_collision_create()
				RenderingServer.particles_collision_set_collision_type(made, RenderingServer.PARTICLES_COLLISION_TYPE_HEIGHTFIELD_COLLIDE)
				RenderingServer.particles_collision_set_box_extents(made, field.size * 0.5)
				RenderingServer.particles_collision_set_height_field_resolution(made, RenderingServer.PARTICLES_COLLISION_HEIGHTFIELD_RESOLUTION_256)
				# layers 1-20 only: boxes and labels on the gizmo layer are no floor
				RenderingServer.particles_collision_set_height_field_mask(made, field.heightfield_mask)
				var ground := RenderingServer.instance_create2(made, scenario)
				record.floors.append({"field": made, "instance": ground, "offset": field.position})
			field.free()
		effects[id] = record
		_place(record, true)
	return record.items.size()


## Keeps every node's particles on it: where it is, shown while it and the Leveldot Entities gizmo
## are, gone when it left the open scene. The plugin calls this every frame.
func sync() -> void:
	if effects.is_empty():
		return
	var hidden := gizmo_hidden()
	for id: int in effects.keys():
		var record: Dictionary = effects[id]
		var node: Variant = record.node
		if not is_instance_valid(node) or not (node as Node3D).is_inside_tree():
			_drop(id)
			continue
		var shown := (node as Node3D).is_visible_in_tree() and not hidden
		if shown != record.shown:
			record.shown = shown
			for item: Dictionary in record.items + record.lights + record.floors:
				RenderingServer.instance_set_visible(item.instance, shown)
		_place(record, false)
		var now := Time.get_ticks_msec() * 0.001
		for item: Dictionary in record.lights:
			RenderingServer.light_set_param(item.light, RenderingServer.LIGHT_PARAM_ENERGY, item.energy * Presets.flicker(now, item.phase))
		# drawn again every frame (the node's own update mode needs a tree): the level under the
		# sparks may be edited
		for item: Dictionary in record.floors:
			RenderingServer.particles_collision_height_field_update(item.field)


func _place(record: Dictionary, always: bool) -> void:
	var at: Transform3D = (record.node as Node3D).global_transform
	if not always and at.is_equal_approx(record.at):
		return
	record.at = at
	for item: Dictionary in record.items + record.lights:
		RenderingServer.instance_set_transform(item.instance, at * (item.local as Transform3D))
	for item: Dictionary in record.floors:
		# straight down whatever way the entity is turned
		RenderingServer.instance_set_transform(item.instance, Transform3D(Basis.IDENTITY, at.origin + (item.offset as Vector3)))


func _drop(id: int) -> void:
	var record: Dictionary = effects[id]
	# the light and the floor first: the particles may still collide with the floor
	for item: Dictionary in record.lights + record.floors:
		RenderingServer.free_rid(item.instance)
	for item: Dictionary in record.lights:
		RenderingServer.free_rid(item.light)
	for item: Dictionary in record.floors:
		RenderingServer.free_rid(item.field)
	for item: Dictionary in record.items:
		RenderingServer.instance_set_scenario(item.instance, RID())
		(item.particles as GPUParticles3D).free()  # frees its render instance
	effects.erase(id)


## Frees every node's particles (the plugin is leaving).
func release() -> void:
	for id: int in effects.keys():
		_drop(id)


## True when View > Gizmos > Leveldot Entities is set to hidden. Godot does not tell a gizmo plugin its
## state, so it is read from that menu item's icon; false when the menu is not found.
func gizmo_hidden() -> bool:
	if _menu == null or not is_instance_valid(_menu) or _menu_index >= _menu.item_count or _menu.get_item_text(_menu_index) != NAME:
		_menu = null
		var base := EditorInterface.get_base_control()
		if base == null:
			return false
		for menu: Node in base.find_children("*", "PopupMenu", true, false):
			for i in (menu as PopupMenu).item_count:
				if (menu as PopupMenu).get_item_text(i) == NAME:
					_menu = menu
					_menu_index = i
		if _menu == null:
			return false
	var icon := _menu.get_item_icon(_menu_index)
	return icon != null and icon == EditorInterface.get_editor_theme().get_icon(&"GuiVisibilityHidden", &"EditorIcons")


## The selection changed: the entities that were or are selected are drawn again.
func selection_changed() -> void:
	var now: Array = []
	for node: Node in EditorInterface.get_selection().get_selected_nodes():
		if is_entity(node):
			now.append(node)
	for node: Variant in _selected + now:
		if is_instance_valid(node):
			(node as Node3D).update_gizmos()
	_selected = now


## The box's twelve edges, standing on its origin, and a Player Start's arrow (the way the
## player looks, -Z) or a Level Exit's arrows through its opening; as the level editor draws them.
static func lines_of(size: Vector3, flow: String) -> PackedVector3Array:
	var points := PackedVector3Array()
	var rings := []
	for y: float in [0.0, size.y]:
		rings.append([Vector3(-size.x * 0.5, y, -size.z * 0.5), Vector3(size.x * 0.5, y, -size.z * 0.5),
			Vector3(size.x * 0.5, y, size.z * 0.5), Vector3(-size.x * 0.5, y, size.z * 0.5)])
	for ring: Array in rings:
		for i in 4:
			points.append_array([ring[i], ring[(i + 1) % 4]])
	for i in 4:
		points.append_array([rings[0][i], rings[1][i]])
	if flow == "start":
		for y: float in [0.02, size.y * 0.89]:
			var from := Vector3(0, y, -size.z * 0.5)
			var tip := Vector3(0, y, -size.z * 0.5 - 0.6)
			points.append_array([Vector3(0, y, 0), tip, tip, tip + Vector3(0.14, 0, 0.2), tip, tip + Vector3(-0.14, 0, 0.2)])
			points.append_array([from + Vector3(-0.1, 0, 0), from + Vector3(0.1, 0, 0)])
	elif flow == "exit":
		for z: float in [-size.z * 0.5, size.z * 0.5]:
			var mid := Vector3(0, size.y * 0.5, z)
			points.append_array([mid + Vector3(-size.x * 0.28, 0, 0), mid + Vector3(size.x * 0.28, 0, 0),
				mid + Vector3(size.x * 0.28, 0, 0), mid + Vector3(size.x * 0.12, size.y * 0.1, 0),
				mid + Vector3(size.x * 0.28, 0, 0), mid + Vector3(size.x * 0.12, -size.y * 0.1, 0)])
	return points


static func _moved(faces: PackedVector3Array, at: Transform3D) -> PackedVector3Array:
	for i in faces.size():
		faces[i] = at * faces[i]
	return faces


func _fill(color: Color, selected: bool) -> StandardMaterial3D:
	return _material("fill|%s|%s" % [color.to_html(), selected], func(m: StandardMaterial3D) -> void:
		m.albedo_color = Color(color, 0.55 if selected else 0.32)
		m.cull_mode = BaseMaterial3D.CULL_DISABLED)


func _line(color: Color, selected: bool) -> StandardMaterial3D:
	return _material("line|%s|%s" % [color.to_html(), selected], func(m: StandardMaterial3D) -> void:
		m.albedo_color = Color(color, 1.0 if selected else 0.85)
		m.no_depth_test = selected
		m.render_priority = 2 if selected else 0)


## A selected model is drawn again over itself in the selection colour, half transparent.
func _tint() -> StandardMaterial3D:
	return _material("tint", func(m: StandardMaterial3D) -> void:
		m.albedo_color = Color(Types.SELECTED_COLOR, 0.45)
		m.grow = true
		m.grow_amount = 0.004
		m.render_priority = 1)


func _label(selected: bool, crowded: bool) -> StandardMaterial3D:
	return _material("label|%s|%s" % [selected, crowded], func(m: StandardMaterial3D) -> void:
		m.albedo_color = Types.SELECTED_COLOR if selected else Color(0.9, 0.95, 1.0)
		_as_label(m, 4, selected, crowded))


func _label_back(selected: bool, crowded: bool) -> StandardMaterial3D:
	return _material("label_back|%s|%s" % [selected, crowded], func(m: StandardMaterial3D) -> void:
		m.albedo_color = LABEL_BACK
		_as_label(m, 3, selected, crowded))


## Labels face the camera, keep their size on screen, are read through walls, and fade out with
## distance (sooner in a crowded scene); a selected entity's label does not fade.
static func _as_label(m: StandardMaterial3D, priority: int, selected: bool, crowded: bool) -> void:
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.fixed_size = true
	m.no_depth_test = true
	m.render_priority = priority
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	if selected:
		return
	m.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA
	m.distance_fade_min_distance = CROWD_HIDE_BEYOND if crowded else HIDE_BEYOND  # min above max: fades out with distance
	m.distance_fade_max_distance = CROWD_FADE_FROM if crowded else FADE_FROM


func _material(key: String, setup: Callable) -> StandardMaterial3D:
	if not _materials.has(key):
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		setup.call(m)
		_materials[key] = m
	return _materials[key]
