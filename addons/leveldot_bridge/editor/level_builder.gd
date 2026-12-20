@tool
extends RefCounted
## Builds the tool-owned `generated_world.tscn` from a Leveldot export bundle
## (world.glb + level.json + export_manifest.json) living in one folder,
## typically `res://leveldot/generated/levels/<level>/`.
##
## Rules:
## - Only `generated_world.tscn` and `generated_collision.scn` are written (the
##   colliders are a binary scene of their own, instanced as Leveldot_Collision, so the
##   text scene stays small). Either is refused if a scene with that name exists and
##   is not tool-owned (no `leveldot_generated` root metadata).
## - The bundle is verified first (schema versions, SHA-256 hashes from the
##   manifest, every object ID present exactly once in the imported GLB).
##   Any problem aborts before writing, so the last good scene is kept.
## - Both scenes keep their resource UID across refreshes, so user scenes that
##   instance the world keep resolving it.
## No EditorInterface dependency: usable from the editor plugin, the CLI and tests.

const BundleValidator := preload("res://addons/leveldot_bridge/editor/bundle_validator.gd")
const LightmapImport := preload("res://addons/leveldot_bridge/editor/lightmap_import.gd")
const EngineCompat := preload("res://addons/leveldot_bridge/editor/engine_compat.gd")
## Node extras of a mesh whose lightmap is Off in the level editor.
const GI_MODE_KEY := "leveldot_gi_mode"
const GI_MODE_DYNAMIC_VALUE := "dynamic"
## A refresh of an export whose world.glb was imported without its lightmap sizes (before the
## bridge had the post-import plugin of) warns with this and names the file in the
## result's `lightmap_reimport`: the editor imports it again and refreshes once more.
const LIGHTMAP_REIMPORT_NOTE := "%s was imported without its lightmap sizes (an import from before Leveldot Bridge read them). Reimport it (FileSystem: right-click > Reimport), then Refresh Level, before baking a LightmapGI."
const GENERATED_SCENE := "generated_world.tscn"
## The colliders of the level: root Leveldot_Collision, one StaticBody3D per object, one
## RigidBody3D per Physics Body and then the Leveldot_Physics node that runs them.
## Binary, because a collider is thousands of numbers that nobody reads: as text in the
## world scene they made it slow to save and load, and Godot warns about such a scene.
const COLLISION_SCENE := "generated_collision.scn"
const LEVEL_FILE := "level.json"
const MANIFEST_FILE := "export_manifest.json"
const ExportBundle := preload("res://addons/leveldot_bridge/editor/export_bundle_transaction.gd")
const ScenePublication := preload("scene_publication.gd")
const REFRESH_LOCK := ".leveldot-refresh-lock"
const REFRESH_WAIT_MS := 1000
## Every node the bridge creates starts with Leveldot_ (addon 0.11.0), so the scene tree
## shows at a glance what came from the level editor and is rewritten on refresh.
const PREFIX := "Leveldot_"
const ROOT_NAME := "Leveldot_World"
const GEOMETRY_NODE := "Leveldot_Geometry"
const ANCHORS_NODE := "Leveldot_Anchors"
const COLLISION_NODE := "Leveldot_Collision"
## present in Leveldot_Collision when the level has a Physics Body (collision_policy
## "rigid_body"): runtime/leveldot_physics.gd moves each body's mesh with it and lets characters
## press and push the bodies.
const PHYSICS_NODE := "Leveldot_Physics"
## A Physics Body's convex hull with more corners than this is reduced to the hull's own corners.
const HULL_POINTS_KEPT := 256
const PhysicsRuntime := preload("res://addons/leveldot_bridge/runtime/leveldot_physics.gd")
const ENTITIES_NODE := "Leveldot_Entities"
## the level editor's built-in decal becomes a real Decal node under
## Leveldot_Entities (visible in the Godot editor too, no prefab). Its picture is a
## surface material of the hidden DECAL_TEXTURES_NODE inside world.glb; level.json
## "decal_textures" names the material of each surface.
const DECAL_TYPE := "leveldot.decal"
const DECAL_SCENE := "res://addons/leveldot_bridge/runtime/entities/decal.tscn"
const DECAL_TEXTURES_NODE := "Leveldot_DecalTextures"
## the level editor's built-in prop: an imported 3D model (GLB, glTF, FBX)
## standing in the level. The export copies the model into the bundle's models/
## folder and level.json "models" names it ({id, name, path relative to the
## bundle}); the bridge puts an instance of it under Leveldot_Entities and its
## collider (mesh, convex, box or none) into Leveldot_Collision.
const PROP_TYPE := "leveldot.prop"
const PROP_SCENE := "res://addons/leveldot_bridge/runtime/entities/prop.tscn"
## Child node holding all per-export data. It must NOT live on the root: a user
## scene that instances the generated scene can store overrides of root
## properties, which would shadow fresh data after a refresh (seen in
## practice). Inner nodes of an instance are not overridable
## unless the user enables "Editable Children".
const INDEX_NODE := "LeveldotIndex"
## Root metadata: a constant ownership marker only.
const META_GENERATED := "leveldot_generated"
const META_SCENE_CONTENT := "leveldot_scene_content"
const META_COLLISION_HASH := "leveldot_collision_sha256"
const META_REGISTRY := "leveldot_registry"
## LeveldotIndex metadata keys (the user-facing contract of the generated scene).
const META_OBJECTS := "leveldot_objects"  # id -> {path (relative to root), name, collision_policy, visible_in_game}
const META_EVENT_LINKS := "leveldot_event_links"
## Level logic, set only when the level has a signal or a flag:
## [{id, name}] and [{id, name, initial}], in the order of the level.
const META_SIGNALS := "leveldot_signals"
const META_FLAGS := "leveldot_flags"
## Export 3.5: id -> {path (relative to root), name, parent_id, motion, kind, object_ids, entity_ids}.
const META_GROUPS := "leveldot_groups"
## Child node game code talks to (runtime/level_signals.gd): one Godot signal
## per level signal, raise(), get_flag() / set_flag(). Added only when the
## level has a signal or a flag, so every other level builds the scene it
## always did.
const SIGNALS_NODE := "Leveldot_Signals"
const EntityHost := preload("res://addons/leveldot_bridge/runtime/entity_host.gd")
## Built-in lights get their light as a native node in the scene so
## LightmapGI bakes it (configured by `_configure_light` below, from the entity's saved settings; the
## light scripts apply the same settings themselves in the game). A type whose runtime_scene a game
## overrides is left alone.
const OMNI_LIGHT_SCENE := "res://addons/leveldot_bridge/runtime/entities/omni_light.tscn"
const SPOT_LIGHT_SCENE := "res://addons/leveldot_bridge/runtime/entities/spot_light.tscn"
const LIGHT_NODE := PREFIX + "Light"
const WorldIndex := preload("res://addons/leveldot_bridge/runtime/world_index.gd")
const LevelSignals := preload("res://addons/leveldot_bridge/runtime/level_signals.gd")
const PropScript := preload("res://addons/leveldot_bridge/runtime/leveldot_prop.gd")
## the colliders' physics layers, the optional Leveldot_Navigation and the check of the
## folder's navigation meshes against the project's navigation map.
const LevelNavigation := preload("res://addons/leveldot_bridge/editor/level_navigation.gd")
const StepSlopes := preload("res://addons/leveldot_bridge/editor/step_slopes.gd")
const VertexColorMaterials := preload("res://addons/leveldot_bridge/editor/vertex_color_materials.gd")
const ShaderGuard := preload("res://addons/leveldot_bridge/editor/shader_guard.gd")
## Structural object groups and collections (export 3.5): one Node3D parent per group for its meshes,
## entities and, when it moves, its colliders.
const LevelGroups := preload("res://addons/leveldot_bridge/editor/level_groups.gd")
## Project setting: a script of the game whose `after_refresh(level_dir, scene_path)`
## runs after every successful refresh, e.g. to bake the level's navigation mesh. It returns ""
## or a problem to show; the generated scene is kept either way. It must start with @tool: the
## Godot editor runs only tool scripts (the command line runs any script).
const AFTER_REFRESH_SETTING := "leveldot_bridge/refresh/after_refresh_script"


## Returns {"ok": bool, "errors": PackedStringArray, "warnings": PackedStringArray,
## "scene_path": String, "object_count": int}. Error strings start with an
## error code; warnings come from the game's after-refresh script.
## "" when the bundle in `dir` is of the schema this bridge builds, else the X402 refusal (the files
## are only read, nothing is imported or written). Called before Godot is asked to reimport anything.
static func version_problem(dir: String) -> String:
	var errors := PackedStringArray()
	var manifest: Variant = _read_json(dir.path_join(MANIFEST_FILE), errors)
	var level: Variant = _read_json(dir.path_join(LEVEL_FILE), errors)
	if not errors.is_empty() or not manifest is Dictionary or not level is Dictionary:
		return ""  # unreadable files are reported by the refresh itself
	var found := BundleValidator.version_errors(manifest, level)
	return "" if found.is_empty() else found[0]


## Recovers any interrupted export and validates the bundle before Godot reimports its files;
## returns the existing pending imports (world.glb, props, audio, height images) when the bundle
## is ready to reimport, or empty when it is ignored, busy, corrupt or of another schema.
static func reimportable_files(dir: String) -> PackedStringArray:
	var empty := PackedStringArray()
	dir = dir if dir.ends_with("://") else dir.trim_suffix("/")
	if ignored_by_godot(dir) != "":
		return empty
	var recovery := ExportBundle.recover(dir)
	if recovery.error != "":
		return empty
	var errors := PackedStringArray()
	var manifest: Variant = _read_json(dir.path_join(MANIFEST_FILE), errors)
	var level: Variant = _read_json(dir.path_join(LEVEL_FILE), errors)
	if not errors.is_empty():
		return empty
	_check_bundle(dir, manifest, level, errors)
	if not errors.is_empty():
		return empty
	var out := PackedStringArray()
	for path: String in pending_imports_of(dir, level):
		if FileAccess.file_exists(path):
			out.append(path)
	return out


static func refresh(level_dir: String) -> Dictionary:
	var result := {"ok": false, "errors": PackedStringArray(), "warnings": PackedStringArray(), "scene_path": "", "object_count": 0, "manifest_sha": ""}
	var dir := level_dir if level_dir.ends_with("://") else level_dir.trim_suffix("/")
	var scene_path := dir.path_join(GENERATED_SCENE)
	result.scene_path = scene_path
	var errors: PackedStringArray = result.errors
	var ignored := ignored_by_godot(dir)
	if ignored != "":
		errors.append("A201 %s is inside %s, which has a .gdignore file: Godot never imports world.glb there. Export the level to a folder of the game that Godot imports (level editor: File > Export to Folder...), then Refresh Level." % [dir, ignored])
		return result
	var recovery := ExportBundle.recover(dir)
	if recovery.error != "":
		errors.append("X402 " + recovery.error)
		result.retryable = recovery.get("retryable", false)
		return result
	result.rolled_back = recovery.get("rolled_back", false)
	if recovery.recovered:
		result.warnings.append("Recovered an interrupted Leveldot export in %s." % dir)

	var manifest_path := dir.path_join(MANIFEST_FILE)
	var manifest: Variant = null
	if FileAccess.file_exists(manifest_path):
		var manifest_bytes := FileAccess.get_file_as_bytes(manifest_path)
		result["manifest_sha"] = _sha256_bytes(manifest_bytes)
		manifest = _parse_json(manifest_path, manifest_bytes.get_string_from_utf8(), errors)
	else:
		manifest = _read_json(manifest_path, errors)
	var level: Variant = _read_json(dir.path_join(LEVEL_FILE), errors)
	if not errors.is_empty():
		return result
	_check_bundle(dir, manifest, level, errors)
	if not errors.is_empty():
		return result
	for owned: String in [scene_path, dir.path_join(COLLISION_SCENE)]:
		var ownership := _check_ownership(owned)
		if ownership != "":
			errors.append(ownership)
			return result

	var models := model_paths(dir, level)
	var audio := audio_paths(dir, level)
	for id: String in audio:
		var audio_path: String = audio[id]
		if not ResourceLoader.exists(audio_path, "AudioStream"):
			errors.append("A201 %s is not imported yet or is missing. Let Godot import it (focus the editor, or run --import), then Refresh Level." % audio_path)
	for entity: Dictionary in level.get("entities", []):
		if is_decal(entity):
			continue  # built here, no prefab
		if is_prop(entity):
			var model: Variant = entity.properties.get("model")
			if not model is String:
				continue  # a prop without a model: nothing to build
			if not models.has(model):
				errors.append("X402 Prop %s shows model %s, which level.json does not list; export the level again, then Refresh Level.%s" % [entity.id, model, BundleValidator.ACTION])
			elif not ResourceLoader.exists(models[model], "PackedScene") or import_is_stale(models[model]):
				errors.append("A201 %s is not imported yet. Let Godot import it (focus the editor, or run --import), then Refresh Level." % models[model])
			continue
		if not ResourceLoader.exists(entity.runtime_scene, "PackedScene"):
			errors.append("E301 The entity scene %s for entity %s does not exist in the game. Create the scene or change the entity's scene in the Leveldot screen, then Refresh Level." % [entity.runtime_scene, entity.id])
	if not errors.is_empty(): return result
	var glb_path := dir.path_join(level.glb)
	if not ResourceLoader.exists(glb_path, "PackedScene"):
		errors.append("A201 %s has no imported scene. Run Godot import on world.glb, then Refresh Level." % glb_path)
		return result
	if import_is_stale(glb_path):
		errors.append("A201 %s changed after Godot imported it. Let Godot import it again (focus the editor, or run --import), then Refresh Level." % glb_path)
		return result
	# REPLACE: an open editor still caches the previous import; read the new one
	var packed := ResourceLoader.load(glb_path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE_DEEP) as PackedScene
	if packed == null:
		# Godot imported it while the next save was writing it ("Can't open file"): its import
		# failed and Godot does not try again by itself. Not ready; the refresh imports it again.
		errors.append("A201 %s could not be imported (it was being written while Godot imported it). Let Godot import it again (right-click it > Reimport), then Refresh Level." % glb_path)
		result.reimport = glb_path
		return result
	# As an instance the editor would make: the nodes then know what world.glb already says, so
	# a scene with an editable world.glb (a hidden mesh, decal pictures) stores only what it
	# changes. Without it every mesh of world.glb was written into the scene a second time.
	var geometry := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	geometry.name = GEOMETRY_NODE
	var decal_textures := _decal_textures(geometry, level, errors)
	var objects := _map_objects(geometry, level, errors)
	var group_nodes := LevelGroups.map_groups(geometry, level, errors)
	if not errors.is_empty():
		geometry.free()
		# world.glb on disk matches level.json (checked above), so a mesh the import lacks means
		# Godot imported the previous save's file while this one was being written: import again
		result.reimport = glb_path
		return result
	if lacks_lightmap_hints(geometry):
		result.warnings.append(LIGHTMAP_REIMPORT_NOTE % glb_path)
		result["lightmap_reimport"] = glb_path

	var root := Node3D.new()
	root.name = ROOT_NAME
	root.add_child(geometry)
	geometry.owner = root
	_apply_surface_heights(dir, root, geometry, objects, level.get("surface_heights", []), errors)
	result.warnings.append_array(_apply_surface_shaders(root, geometry, objects, level.get("surface_shaders", [])))
	VertexColorMaterials.apply(geometry, root)  # painted vertex colours show (COLOR_0)
	if not errors.is_empty():
		root.free()
		return result
	root.set_meta(META_GENERATED, true)
	root.editor_description = "Leveldot: generated by Leveldot Editor (Leveldot Bridge) from %s. Every Leveldot_ node is rewritten on Refresh Level: do not edit it; instance this scene from your own scene." % dir.path_join(LEVEL_FILE)
	var index := Node.new()
	index.name = INDEX_NODE
	index.set_script(WorldIndex)
	index.set_meta("leveldot_export_schema_version", level.export_schema_version)
	index.set_meta("leveldot_source_project_id", level.source_project_id)
	index.set_meta("leveldot_level_name", str(level.get("project_name", "")))
	index.set_meta("leveldot_source_scene_id", level.source_scene_id)
	index.set_meta("leveldot_level_sha256", manifest.artifact_hashes[LEVEL_FILE])
	index.set_meta(META_OBJECTS, objects)
	index.set_meta(META_EVENT_LINKS, level.get("event_links", []))
	index.set_meta(META_REGISTRY, _registry_snapshot(level))
	var level_signals: Array = level.get("signals", [])
	var level_flags: Array = level.get("flags", [])
	var has_logic_names := not level_signals.is_empty() or not level_flags.is_empty()
	if has_logic_names:
		index.set_meta(META_SIGNALS, level_signals)
		index.set_meta(META_FLAGS, level_flags)
	root.add_child(index)
	index.owner = root
	if has_logic_names:
		var hub := Node.new()
		hub.name = SIGNALS_NODE
		hub.set_script(LevelSignals)
		hub.set("level_signals", level_signals.duplicate(true))
		hub.set("level_flags", level_flags.duplicate(true))
		root.add_child(hub)
		hub.owner = root
	var placements := model_placements(level)
	var props := _build_entities(root, level.get("entities", []), objects, errors, decal_textures, models, placements, audio)
	_build_anchors(root, objects)
	var colliders := _build_collisions(root, objects, errors, LevelGroups.moving_object_ids(level))
	_build_prop_collisions(root, colliders, props, objects, errors, placements, result.warnings)
	_add_physics_runner(colliders)
	_hide_collision_only(root, geometry, objects)
	_light_moving_dynamically(root, geometry, objects, props, level)
	_light_unbaked_dynamically(root, geometry)
	_hide_decal_textures(root, geometry)
	if not errors.is_empty():
		root.free()
		colliders.free()
		return result
	LevelNavigation.apply_layers(colliders)
	var groups := LevelGroups.attach(root, geometry, colliders, objects, level, group_nodes, errors)
	if not errors.is_empty():
		root.free()
		colliders.free()
		return result
	if not groups.is_empty():
		index.set_meta(META_GROUPS, groups)
	var navmesh: NavigationMesh
	if LevelNavigation.bake_enabled():
		var nav_problem := LevelNavigation.ownership_problem(dir.path_join(LevelNavigation.NAVMESH_FILE))
		if nav_problem != "":
			result.warnings.append(nav_problem)
		else:
			var baked := LevelNavigation.bake(colliders)
			navmesh = baked.navmesh
			if baked.warning != "":
				result.warnings.append(baked.warning)

	var absolute_dir := ProjectSettings.globalize_path(dir)
	var lock := _acquire_refresh_lock(absolute_dir)
	if lock.is_empty():
		root.free()
		colliders.free()
		errors.append("X402 Another Leveldot refresh is writing this level. Wait a moment and try again.")
		result.retryable = true
		return result
	_sweep_scene_temps(absolute_dir)
	var save_warnings := PackedStringArray()
	var save_error := _save_world(root, colliders, scene_path, navmesh, save_warnings)
	root.free()
	var world_before := ExportBundle._checked_hash(scene_path) if save_error == "" else ""
	var collision_before := ExportBundle._checked_hash(dir.path_join(COLLISION_SCENE)) if save_error == "" else ""
	var note := _after_refresh(dir, scene_path) if save_error == "" else ""
	if save_error == "":
		_reseal_after_hook(dir, scene_path, world_before, collision_before)
	ExportBundle.release(absolute_dir, lock, REFRESH_LOCK)
	if save_error != "":
		errors.append(save_error)
		return result
	result.ok = true
	result.object_count = objects.size()
	for warning: String in save_warnings:
		result.warnings.append(warning)
	if note != "":
		result.warnings.append(note)
	# after the game's own script, which may have baked a navigation mesh of its own
	var cells := LevelNavigation.check_cells(dir)
	if cells != "":
		result.warnings.append(cells)
	# the game's level list: which scene a Level Exit loads. Loaded here, not
	# preloaded: the registry reads this file's constants.
	var registry: Script = load("res://addons/leveldot_bridge/editor/level_registry.gd")
	var listed: Dictionary = registry.call("update")
	if str(listed.get("error", "")) != "":
		result.warnings.append(str(listed.error))
	for warning: String in listed.get("warnings", []):
		result.warnings.append(warning)
	return result


## Startup data from the same level.json that produced this scene. A newer
## export can be on disk even when building it was refused.
static func _registry_snapshot(level: Dictionary) -> Dictionary:
	var starts := []
	var default_index := -1
	var used := false
	for entity: Dictionary in level.get("entities", []):
		match str(entity.type_id):
			"leveldot.player_start":
				if default_index < 0 and entity.properties.get("default_start") == true:
					default_index = starts.size()
				starts.append({"id": str(entity.id), "name": str(entity.get("name", "")), "default": false})
			"leveldot.level_exit":
				used = true
	if not starts.is_empty():
		starts[maxi(0, default_index)].default = true
		used = true
	for link: Dictionary in level.get("event_links", []):
		if link.get("target_kind") == "level":
			used = true
			break
	return {"starts": starts, "used": used, "built_at": int(Time.get_unix_time_from_system())}


## The folder (`dir` itself or one above it, up to res://) that holds a .gdignore file,
## or "" when Godot imports `dir`. Only res:// paths are checked.
static func ignored_by_godot(dir: String) -> String:
	if not dir.begins_with("res://"):
		return ""
	var at := dir.trim_suffix("/")
	while true:
		if FileAccess.file_exists(at.path_join(".gdignore")):
			return at
		if at == "res://" or at.get_base_dir() == at:
			return ""
		at = at.get_base_dir()
	return ""


## Runs the game's after-refresh script (AFTER_REFRESH_SETTING); "" when there is none or it
## reported nothing, otherwise what to tell the user.
static func _after_refresh(dir: String, scene_path: String) -> String:
	var path := str(ProjectSettings.get_setting(AFTER_REFRESH_SETTING, "")).strip_edges()
	if path == "":
		return ""
	var script := load(path) as Script if ResourceLoader.exists(path) else null
	if script == null:
		return "After-refresh script %s could not be loaded (Project Settings > Leveldot Bridge > Refresh)." % path
	if Engine.is_editor_hint() and not script.is_tool():
		# the Godot editor runs only tool scripts: without @tool the step would be skipped silently
		return "After-refresh script %s did not run: start it with @tool (the Godot editor runs only tool scripts)." % path
	if not script.can_instantiate():
		return "After-refresh script %s could not be loaded (Project Settings > Leveldot Bridge > Refresh)." % path
	var runner: Object = script.new()
	if not runner.has_method("after_refresh"):
		return "After-refresh script %s has no after_refresh(level_dir, scene_path)." % path
	var uids := _resource_uids(dir)
	var out: Variant = runner.call("after_refresh", dir, scene_path)
	if runner is Node:
		runner.free()
	_restore_uids(uids)
	return out if out is String else ""


## The resource files of the level folder that carry a UID: {path: uid}. Outside the Godot editor
## (refresh_cli: Play Level, CI) ResourceSaver.save writes a resource without its UID, so one the
## game's after-refresh script saves again (a navigation mesh baked next to the level) would lose
## the UID the game's scenes point at; _restore_uids puts it back.
static func _resource_uids(dir: String) -> Dictionary:
	var out := {}
	for file in DirAccess.get_files_at(dir):
		if file.get_extension() in ["tres", "tscn", "res", "scn"]:
			var uid := file_uid(dir.path_join(file))
			if uid != ResourceUID.INVALID_ID:
				out[dir.path_join(file)] = uid
	return out


static func _restore_uids(uids: Dictionary) -> void:
	for path: String in uids:
		if FileAccess.file_exists(path) and file_uid(path) == ResourceUID.INVALID_ID:
			EngineCompat.set_resource_uid(path, uids[path])


## The UID a resource file carries, read from the file (a text resource's first line), not from
## what Godot remembers of it; ResourceUID.INVALID_ID without one.
static func file_uid(path: String) -> int:
	if not path.get_extension() in ["tres", "tscn"]:
		return ResourceLoader.get_resource_uid(path) if FileAccess.file_exists(path) else ResourceUID.INVALID_ID
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ResourceUID.INVALID_ID
	var header := file.get_line()
	var at := header.find('uid="')
	return ResourceUID.text_to_id(header.substr(at + 5).get_slice('"', 0)) if header.begins_with("[gd_") and at >= 0 else ResourceUID.INVALID_ID


static func _sha256_bytes(bytes: PackedByteArray) -> String:
	if bytes.is_empty():
		return ""
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _parse_json(path: String, text: String, errors: PackedStringArray) -> Variant:
	var json := JSON.new()
	var status := json.parse(text)
	if status != OK:
		errors.append("P001 %s line %d: invalid JSON (%s).%s" % [path, json.get_error_line(), json.get_error_message(), BundleValidator.ACTION])
		return null
	if not json.data is Dictionary:
		errors.append("P001 %s must contain a JSON object.%s" % [path, BundleValidator.ACTION])
		return null
	return json.data


static func _read_json(path: String, errors: PackedStringArray) -> Variant:
	if not FileAccess.file_exists(path):
		errors.append("A201 Missing bundle file %s.%s" % [path, BundleValidator.ACTION])
		return null
	return _parse_json(path, FileAccess.get_file_as_string(path), errors)


static func _check_bundle(dir: String, manifest: Dictionary, level: Dictionary, errors: PackedStringArray) -> void:
	errors.append_array(BundleValidator.validate(manifest, level))
	if not errors.is_empty():
		return
	for file in ["world.glb", LEVEL_FILE]:
		var path := dir.path_join(file)
		if not FileAccess.file_exists(path):
			errors.append("A201 Missing bundle file %s.%s" % [path, BundleValidator.ACTION])
		elif manifest.artifact_hashes[file] != "sha256:" + FileAccess.get_sha256(path):
			errors.append("X402 %s does not match the export manifest (incomplete or mixed export).%s" % [file, BundleValidator.ACTION])


## True when Godot's import of `glb_path` was made from other bytes than the
## file has now (0.6.1): Godot keeps the MD5 of the source next to the imported
## scene. A refresh from the command line without `--import` would otherwise
## build colliders from the old mesh. When a `.import` file exists but its `.md5`
## record is missing or unreadable (e.g. mid-reimport), treated as stale so we
## never build against the previous import.
static func import_is_stale(glb_path: String) -> bool:
	if not FileAccess.file_exists(glb_path + ".import"):
		return false
	var config := ConfigFile.new()
	if config.load(glb_path + ".import") != OK:
		return true
	var imported := str(config.get_value("remap", "path", ""))
	if imported == "":
		return false  # keep/skip importers have no remap/path
	var record := imported.get_basename() + ".md5"
	if not FileAccess.file_exists(record):
		return true
	var marker := "source_md5=\""
	var text := FileAccess.get_file_as_string(record)
	var at := text.find(marker)
	if at < 0:
		return true
	var recorded := text.substr(at + marker.length(), 32)
	var actual := FileAccess.get_md5(glb_path)
	return actual == "" or recorded.length() != 32 or recorded != actual


## "" when the scene may be (re)written; otherwise an X403 error string.
static func _check_ownership(scene_path: String) -> String:
	var dir := scene_path.get_base_dir()
	if ScenePublication.pending(dir):
		var absolute := ProjectSettings.globalize_path(dir)
		var owner := _acquire_refresh_lock(absolute)
		if owner == "":
			return "X402 Another Leveldot refresh is writing this level. Wait a moment and try again."
		var problem := ScenePublication.recover(dir) if ScenePublication.pending(dir) else ""
		if problem != "" and _all_generated_owned(dir):
			problem = ScenePublication.drop_journal(dir)
		ExportBundle.release(absolute, owner, REFRESH_LOCK)
		if problem != "":
			var journal := dir.path_join(ScenePublication.JOURNAL_DIR)
			return "X401 Cannot recover the generated scenes. Rollback failed: %s Check the generated files and remove %s, then Refresh Level." % [problem, journal]
	return _ownership_problem(scene_path)


static func _all_generated_owned(dir: String) -> bool:
	return _ownership_problem(dir.path_join(GENERATED_SCENE)) == "" \
		and _ownership_problem(dir.path_join(COLLISION_SCENE)) == "" \
		and LevelNavigation.ownership_problem(dir.path_join(LevelNavigation.NAVMESH_FILE)) == ""


static func _ownership_problem(scene_path: String) -> String:
	var access := DirAccess.open(scene_path.get_base_dir())
	if access != null and access.is_link(scene_path.get_file()):
		return "X403 %s is a link; refusing to overwrite it." % scene_path
	if not FileAccess.file_exists(scene_path):
		return ""
	var existing := ResourceLoader.load(scene_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var state := existing.get_state() if existing != null else null
	if state == null or state.get_node_count() == 0 or _scene_property(state, 0, "metadata/" + META_GENERATED) != true:
		return "X403 %s exists but is not tool-owned; refusing to overwrite it." % scene_path
	var authored: Variant = _scene_property(state, 0, "metadata/" + META_SCENE_CONTENT)
	var problem := _user_scene_content(state, authored)
	if problem != "":
		return "X403 %s contains %s. Move it to your own scene that instances the generated one, then Refresh Level." % [scene_path, problem]
	return ""


static func _scene_property(state: SceneState, node: int, wanted: String) -> Variant:
	for i in state.get_node_property_count(node):
		if state.get_node_property_name(node, i) == wanted:
			return state.get_node_property_value(node, i)
	return null


static func _node_path(state: SceneState, node: int) -> String:
	return str(state.get_node_path(node)).trim_prefix("./")


static func _scene_content(state: SceneState) -> Dictionary:
	var content := {}
	for i in state.get_node_count():
		var properties := PackedStringArray()
		for j in state.get_node_property_count(i):
			properties.append(str(state.get_node_property_name(i, j)))
		content[_node_path(state, i)] = properties
	return content


static func _user_scene_content(state: SceneState, authored: Variant) -> String:
	var legacy_paths := {}
	if not authored is Dictionary:
		for i in state.get_node_count():
			if _node_path(state, i) != INDEX_NODE:
				continue
			for key: String in [META_OBJECTS, META_GROUPS]:
				var records: Variant = _scene_property(state, i, "metadata/" + key)
				if not records is Dictionary:
					continue
				for record: Dictionary in records.values():
					for field: String in ["path", "anchor_path", "collision_path"]:
						var path := str(record.get(field, ""))
						if path != "":
							legacy_paths[path] = true
	if state.get_connection_count() > 0:
		return "a saved signal connection"
	var proven := {}
	for i in state.get_node_count():
		var path := _node_path(state, i)
		var properties: PackedStringArray = authored.get(path, PackedStringArray()) if authored is Dictionary else PackedStringArray()
		var inherited := state.get_node_type(i) == &"" and state.get_node_instance(i) == null
		var editable := inherited and (path.begins_with(GEOMETRY_NODE + "/") or path.contains("/Model/"))
		var known: bool = authored.has(path) if authored is Dictionary else _legacy_generated_node(state, i, path, legacy_paths, proven)
		if not known and not editable:
			return "the node " + path
		if not state.get_node_groups(i).is_empty():
			return "a group on " + path
		for j in state.get_node_property_count(i):
			var property := str(state.get_node_property_name(i, j))
			if property in properties or property == "metadata/" + META_SCENE_CONTENT or property.begins_with("metadata/_"):
				continue
			if editable and (property in ["cast_shadow", "gi_mode", "visible"] or property.begins_with("surface_material_override/")):
				continue
			if not authored is Dictionary and not editable:
				if property == "script":
					var script := state.get_node_property_value(i, j) as Script
					if script != null and script.resource_path.begins_with("res://addons/leveldot_bridge/runtime/"):
						continue
				elif not property.begins_with("metadata/") or property.begins_with("metadata/leveldot_"):
					continue
			return "the property %s on %s" % [property, path]
		proven[path] = true
	return ""


## Older scenes have an index for entities and geometry, and id markers on
## collision bodies. Accept only the known structure around those records.
static func _legacy_generated_node(state: SceneState, i: int, path: String, indexed: Dictionary, proven: Dictionary) -> bool:
	if i == 0 or path in [GEOMETRY_NODE, INDEX_NODE, SIGNALS_NODE, ENTITIES_NODE, ANCHORS_NODE, COLLISION_NODE, PHYSICS_NODE, LevelNavigation.NAVIGATION_NODE] or indexed.has(path):
		return true
	var name := str(state.get_node_name(i))
	var parent := path.get_base_dir()
	if _scene_property(state, i, "metadata/leveldot_object_id") != null and name.begins_with(PREFIX):
		return true
	if not proven.has(parent):
		return false
	if name in [PREFIX + "Shape", PREFIX + "Steps"] and state.get_node_type(i) == &"CollisionShape3D":
		return true
	if name == LIGHT_NODE and state.get_node_type(i) in [&"OmniLight3D", &"SpotLight3D"]:
		return indexed.has(parent)
	return name == "Model" and indexed.has(parent) and state.get_node_instance(i) != null


## Finds each level object in the imported GLB via glTF extras (fallback: node
## name) and returns id -> {path, name, collision_policy}.
static func _map_objects(geometry: Node, level: Dictionary, errors: PackedStringArray) -> Dictionary:
	var key: String = level.object_id_extras_key
	var by_id := {}
	var meshes: Array[MeshInstance3D] = []
	var carrier := _decal_carrier(geometry, level)
	var stack: Array[Node] = [geometry]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D and n != carrier:
			meshes.append(n)
		if n.has_meta("extras") and n.get_meta("extras") is Dictionary and n.get_meta("extras").has(key):
			var id: Variant = n.get_meta("extras")[key]
			if not BundleValidator._uuid(id):
				errors.append("X402 GLB extras.%s must be a UUID string.%s" % [key, BundleValidator.ACTION])
			elif by_id.has(id):
				errors.append("X402 Object %s appears more than once in the GLB.%s" % [id, BundleValidator.ACTION])
			else:
				by_id[id] = n
		stack.append_array(n.get_children())
	var objects := {}
	var mapped := {}
	for o: Dictionary in level.objects:
		var node: Node = by_id.get(o.id)
		if node == null:
			node = geometry.find_child(o.glb_node, true, false)
		if not node is MeshInstance3D or node.mesh == null:
			errors.append("X402 Object %s (%s) needs an imported mesh named %s.%s" % [o.name, o.id, o.glb_node, BundleValidator.ACTION])
			continue
		if mapped.has(node) or (node.has_meta("extras") and node.get_meta("extras") is Dictionary and node.get_meta("extras").has(key) and node.get_meta("extras")[key] != o.id):
			errors.append("X402 Object %s aliases another GLB UUID/mesh.%s" % [o.id, BundleValidator.ACTION])
			continue
		mapped[node] = true
		var t: Dictionary = o.transform
		var q: Array = t.rotation_quaternion
		var scale: Array = t.scale
		var position: Array = t.position
		var expected := Transform3D(Basis(Quaternion(q[0], q[1], q[2], q[3]).normalized()).scaled(Vector3(scale[0], scale[1], scale[2])), Vector3(position[0], position[1], position[2]))
		var actual := _relative_transform(geometry, node)
		if geometry is Node3D:
			actual = geometry.transform * actual
		var tolerance := 0.0001 * maxf(1.0, maxf(expected.basis.x.length(), maxf(expected.basis.y.length(), expected.basis.z.length())))
		if actual.origin.distance_to(expected.origin) > 0.0001 or actual.basis.x.distance_to(expected.basis.x) > tolerance or actual.basis.y.distance_to(expected.basis.y) > tolerance or actual.basis.z.distance_to(expected.basis.z) > tolerance:
			errors.append("X402 Object %s transform differs between level.json and imported world.glb.%s" % [o.id, BundleValidator.ACTION])
		objects[o.id] = {
			"path": NodePath(GEOMETRY_NODE + "/" + str(geometry.get_path_to(node))),
			"name": o.name,
			"collision_policy": o.collision_policy,
			"visible_in_game": o.get("visible_in_game", true) != false,
		}
		if o.collision_policy == "rigid_body":
			objects[o.id]["physics"] = (o.physics as Dictionary).duplicate()
	for mesh in meshes:
		if not mapped.has(mesh):
			errors.append("X402 GLB mesh %s has no matching level.json object.%s" % [mesh.name, BundleValidator.ACTION])
	for id in by_id:
		if not objects.has(id):
			errors.append("X402 GLB UUID %s is absent from level.json.%s" % [id, BundleValidator.ACTION])
	return objects


## UUID paths never depend on the editable GLB node name. The marker keeps
## the complete source object pose; it does not reparent user-owned content.
static func _build_anchors(root: Node3D, objects: Dictionary) -> void:
	var container := Node3D.new()
	container.name = ANCHORS_NODE
	root.add_child(container)
	container.owner = root
	for id in objects:
		var item: Dictionary = objects[id]
		var node := root.get_node(item.path) as Node3D
		var marker := Marker3D.new()
		marker.name = PREFIX + "obj_" + id
		marker.transform = _relative_transform(root, node)
		marker.set_meta("leveldot_object_id", id)
		container.add_child(marker)
		marker.owner = root
		item["anchor_path"] = NodePath(ANCHORS_NODE + "/" + str(marker.name))

static func _relative_transform(root: Node3D, node: Node3D) -> Transform3D:
	var transform := Transform3D.IDENTITY
	var current: Node = node
	while current != root:
		if current is Node3D:
			transform = current.transform * transform
		current = current.get_parent()
	return transform

## Bake imported mesh corners through the entire detached geometry hierarchy.
## Identity static bodies avoid physics shape scaling/mirroring discrepancies.
## Returns the Leveldot_Collision node, not yet in `root`: it is saved as a scene of its own
## (COLLISION_SCENE) and comes into the world as an instance of that (_save_world).
static func _build_collisions(root: Node3D, objects: Dictionary, errors: PackedStringArray, moving_ids := {}) -> Node3D:
	var container := Node3D.new()
	var step_max := StepSlopes.max_step()
	var statics := []  # [StaticBody3D, its triangles in the level, mirrored]
	container.name = COLLISION_NODE
	container.set_meta(META_GENERATED, true)
	container.editor_description = "Leveldot: the level's colliders, generated by Leveldot Editor (Leveldot Bridge) and rewritten on Refresh Level: do not edit it."
	for id in objects:
		var item: Dictionary = objects[id]
		item["collision_path"] = NodePath("")
		if item.collision_policy == "none" or item.get("kind") == "entity":
			continue  # a prop's collider is built from its model (_build_prop_collisions)
		var mesh_node := root.get_node_or_null(item.path) as MeshInstance3D
		if mesh_node == null or mesh_node.mesh == null:
			errors.append("X402 Object %s: cannot build static collision without an imported mesh." % id)
			return container
		var transform := _relative_transform(root, mesh_node)
		var triangles := mesh_node.mesh.get_faces()
		if triangles.is_empty() or triangles.size() % 3 != 0:
			errors.append("X402 Object %s: mesh has no collision triangles." % id)
			return container
		if item.collision_policy == "rigid_body":
			var rigid := _build_rigid_body(id, item, transform, triangles, errors)
			if rigid == null:
				return container
			container.add_child(rigid)
			_own(rigid, container)
			item["collision_path"] = NodePath(COLLISION_NODE + "/" + str(rigid.name))
			continue
		for i in triangles.size():
			triangles[i] = transform * triangles[i]
			if not triangles[i].is_finite():
				errors.append("X402 Object %s: non-finite collision corner." % id)
				return container
		var shape := ConcavePolygonShape3D.new()
		shape.backface_collision = true  # open planes + mirrored solids block both sides
		shape.set_faces(triangles)
		var body := StaticBody3D.new()
		body.name = PREFIX + "obj_" + id
		body.set_meta("leveldot_object_id", id)
		container.add_child(body)
		body.owner = container
		var collider := CollisionShape3D.new()
		collider.name = PREFIX + "Shape"
		collider.shape = shape
		body.add_child(collider)
		collider.owner = container
		if not moving_ids.has(id):
			statics.append([body, triangles, transform.basis.determinant() < 0.0])
		item["collision_path"] = NodePath(COLLISION_NODE + "/" + str(body.name))
	# a slope in front of each step, so a CharacterBody3D walks up stairs; held up by
	# the walkable faces of every static collider (stairs on a floor object)
	if step_max >= StepSlopes.MIN_STEP and not statics.is_empty():
		var support := StepSlopes.supports(statics.map(func(s: Array) -> Array: return [s[1], s[2]]))
		for i in statics.size():
			var slopes := StepSlopes.build(statics[i][1], step_max, statics[i][2], support, i)
			if slopes.is_empty():
				continue
			var steps := ConcavePolygonShape3D.new()
			steps.backface_collision = true
			steps.set_faces(slopes)
			var step_collider := CollisionShape3D.new()
			step_collider.name = PREFIX + "Steps"
			step_collider.shape = steps
			statics[i][0].add_child(step_collider)
			step_collider.owner = container
	return container


## Leveldot_Physics beside the bodies, when the level (its shapes or its props) has a Physics Body.
static func _add_physics_runner(container: Node3D) -> void:
	if not container.get_children().any(func(n: Node) -> bool: return n is RigidBody3D and n.has_meta(PhysicsRuntime.META_BODY)):
		return
	var runner := Node.new()
	runner.name = PHYSICS_NODE
	runner.set_script(PhysicsRuntime)
	runner.editor_description = "Leveldot: moves each Physics Body's mesh with it and lets characters press and push the bodies (runtime/leveldot_physics.gd)."
	container.add_child(runner)
	runner.owner = container


static func _own(node: Node, owner: Node) -> void:
	node.owner = owner
	for child in node.get_children():
		_own(child, owner)


## A Physics Body: a RigidBody3D at the object's place and rotation, without its
## scale (a physics body must not be scaled); the scale, mirroring included, is kept in the
## offset of the mesh on the body (META_MESH_OFFSET) and baked into the shape. The centre of
## mass is the mesh's volume centre, so a crate whose pivot is its bottom still tips over.
## Null (and an error) when the mesh cannot make a body.
static func _build_rigid_body(id: String, item: Dictionary, transform: Transform3D, triangles: PackedVector3Array, errors: PackedStringArray) -> RigidBody3D:
	var settings: Dictionary = item.get("physics", {})
	var place := Transform3D(Basis(transform.basis.get_rotation_quaternion()), transform.origin)
	var offset := place.affine_inverse() * transform
	var points := PackedVector3Array()
	points.resize(triangles.size())
	var bounds := AABB()
	for i in triangles.size():
		points[i] = offset * triangles[i]
		if not points[i].is_finite():
			errors.append("X402 Object %s: non-finite collision corner." % id)
			return null
		bounds = AABB(points[i], Vector3.ZERO) if i == 0 else bounds.expand(points[i])
	if bounds.size.x < 0.0001 or bounds.size.y < 0.0001 or bounds.size.z < 0.0001:
		errors.append("X402 Object %s (%s): a Physics Body needs a solid with thickness, not a flat mesh. Give it depth in the level editor, or choose Generated Static or None in Details -> Collision." % [item.get("name", id), id])
		return null
	var body := RigidBody3D.new()
	body.name = PREFIX + "obj_" + id
	body.set_meta("leveldot_object_id", id)
	body.set_meta(PhysicsRuntime.META_BODY, true)
	body.set_meta(PhysicsRuntime.META_MESH_PATH, item.path)
	body.set_meta(PhysicsRuntime.META_MESH_OFFSET, offset)
	body.set_meta(PhysicsRuntime.META_BOUNDS, bounds)
	body.transform = place
	body.mass = float(settings.get("mass", 20.0))
	var material := PhysicsMaterial.new()
	material.friction = float(settings.get("friction", 0.6))
	material.bounce = float(settings.get("bounce", 0.0))
	body.physics_material_override = material
	body.can_sleep = true
	body.sleeping = settings.get("sleeping", true) == true
	body.center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	body.center_of_mass = _volume_centre(points, bounds)
	var collider := CollisionShape3D.new()
	collider.name = PREFIX + "Shape"
	if settings.get("shape", "convex") == "box":
		var box := BoxShape3D.new()
		box.size = bounds.size
		collider.shape = box
		collider.position = bounds.get_center()
	else:
		collider.shape = _convex_hull(points)
	body.add_child(collider)
	body.editor_description = "Leveldot Physics Body '%s' from the level editor (mass %s kg); rewritten on Refresh Level. Its mesh follows it while the game runs." % [item.name, String.num(body.mass)]
	return body


## Convex hull of `points` with duplicate corners removed and dense meshes reduced to hull corners.
static func _convex_hull(points: PackedVector3Array) -> ConvexPolygonShape3D:
	var hull := ConvexPolygonShape3D.new()
	hull.points = _unique_points(points)
	if hull.points.size() > HULL_POINTS_KEPT:
		# a detailed model (an imported prop): only the corners of its hull are kept
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = points
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var reduced := mesh.create_convex_shape(true, false)
		if reduced != null and reduced.points.size() >= 4:
			hull.points = reduced.points
	return hull


## The centre of the volume a closed mesh's triangles enclose (signed tetrahedra); the box's
## centre for an open or flat one.
static func _volume_centre(points: PackedVector3Array, bounds: AABB) -> Vector3:
	var volume := 0.0
	var weighted := Vector3.ZERO
	for i in range(0, points.size() - 2, 3):
		var a := points[i]
		var b := points[i + 1]
		var c := points[i + 2]
		var v := a.dot(b.cross(c)) / 6.0
		volume += v
		weighted += (a + b + c) / 4.0 * v
	if absf(volume) < 0.000001:
		return bounds.get_center()
	var centre := weighted / volume
	return centre if bounds.grow(0.001).has_point(centre) else bounds.get_center()


## Corners shared by several triangles once (the hull is the same, the shape smaller).
static func _unique_points(points: PackedVector3Array) -> PackedVector3Array:
	var seen := {}
	var out := PackedVector3Array()
	for p in points:
		var key := Vector3i((p * 10000.0).round())
		if not seen.has(key):
			seen[key] = true
			out.append(p)
	return out


## Objects the level marks `visible_in_game: false` (e.g. a ramp laid over stairs as their
## collision) keep their mesh, anchor and collider but are not drawn and cast no shadow. The
## mesh lives inside the world.glb instance, so the instance is made editable: only then does
## the saved scene keep the hidden state.
static func _hide_collision_only(root: Node3D, geometry: Node, objects: Dictionary) -> void:
	for id in objects:
		var item: Dictionary = objects[id]
		if item.get("visible_in_game", true):
			continue
		var mesh_node := root.get_node_or_null(item.path) as Node3D
		if mesh_node != null:
			root.set_editable_instance(geometry, true)
			mesh_node.visible = false
			if mesh_node is GeometryInstance3D:
				(mesh_node as GeometryInstance3D).gi_mode = GeometryInstance3D.GI_MODE_DISABLED  # never baked


## Physics Bodies move: their meshes (a level object's in world.glb, a physics prop's model) are
## lit as dynamic objects by a LightmapGI instead of being baked into it. So are the
## models of props in a Moving group (a level.json group's `motion` already says "moving" when
## a group above it moves; the group's own meshes come marked in world.glb).
static func _light_moving_dynamically(root: Node3D, geometry: Node, objects: Dictionary, props: Array, level := {}) -> void:
	var in_moving_group := {}
	for rec: Variant in level.get("groups", []):
		if rec is Dictionary and str(rec.get("motion", "static")) == "moving":
			for eid: Variant in rec.get("entity_ids", []):
				in_moving_group[str(eid)] = true
	for id in objects:
		var item: Dictionary = objects[id]
		if item.get("kind", "") == "entity" or item.collision_policy != "rigid_body" or not item.get("visible_in_game", true):
			continue
		var mesh_node := root.get_node_or_null(item.path) as GeometryInstance3D
		if mesh_node != null:
			root.set_editable_instance(geometry, true)
			mesh_node.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
	for prop: Dictionary in props:
		var instance: Node = prop.instance
		if (prop.collision != "physics" and not in_moving_group.has(str(prop.get("id", "")))) or instance == null:
			continue
		root.set_editable_instance(instance, true)
		var stack: Array[Node] = [instance]
		while not stack.is_empty():
			var current: Node = stack.pop_back()
			if current is GeometryInstance3D:
				(current as GeometryInstance3D).gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
			stack.append_array(current.get_children())


## Meshes whose lightmap the level editor turned Off (Details → Lightmap Off): their
## node extras say `leveldot_gi_mode: dynamic`, so they get no UV2 and are lit as dynamic objects
## by a LightmapGI instead of being baked into it (the instance is made editable, as above).
static func _light_unbaked_dynamically(root: Node3D, geometry: Node) -> void:
	var stack: Array[Node] = [geometry]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if node is GeometryInstance3D and gi_mode_of(node) == GI_MODE_DYNAMIC_VALUE:
			root.set_editable_instance(geometry, true)
			(node as GeometryInstance3D).gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC


## The `leveldot_gi_mode` a Leveldot mesh's glTF extras ask for ("" when none).
static func gi_mode_of(node: Node) -> String:
	var extras: Variant = node.get_meta("extras") if node.has_meta("extras") else null
	if not extras is Dictionary or not (extras as Dictionary).has(LightmapImport.ID_KEY):
		return ""
	var mode: Variant = (extras as Dictionary).get(GI_MODE_KEY)
	return mode if mode is String else ""


## True when a mesh of the imported world.glb `geometry` carries a lightmap size in its extras
## but its mesh has no lightmap_size_hint: world.glb was imported without the bridge's
## post-import plugin.
static func lacks_lightmap_hints(geometry: Node) -> bool:
	var stack: Array[Node] = [geometry]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if node is MeshInstance3D and (node as MeshInstance3D).mesh is ArrayMesh:
			var wanted := LightmapImport.hint_of(node)
			if wanted != Vector2i.ZERO and ((node as MeshInstance3D).mesh as ArrayMesh).lightmap_size_hint == Vector2i.ZERO:
				return true
	return false


static func _apply_surface_heights(dir: String, root: Node3D, geometry: Node, objects: Dictionary, records: Array, errors: PackedStringArray) -> void:
	var textures := {}
	var variants := {}
	for record: Dictionary in records:
		var object_path: NodePath = objects.get(record.object_id, {}).get("path", NodePath())
		var node := root.get_node_or_null(object_path) as MeshInstance3D if not object_path.is_empty() else null
		if node == null or record.surface >= node.mesh.get_surface_count():
			errors.append("X402 Height binding refers to a missing GLB surface on %s." % record.object_id)
			return
		var surface := int(record.surface)
		var base := node.get_active_material(surface) as StandardMaterial3D
		if base == null:
			errors.append("X402 No imported material for height on %s surface %d." % [record.object_id, surface])
			return
		var name: String = record.texture
		if not textures.has(name):
			var path := dir.path_join(name)
			if FileAccess.get_sha256(path) != name.trim_prefix("leveldot_height_").get_basename() or not ResourceLoader.exists(path, "Texture2D"):
				errors.append("X402 Height image %s is missing, changed or not imported; re-export and refresh." % name)
				return
			textures[name] = ResourceLoader.load(path, "Texture2D") as Texture2D
			if textures[name] == null:
				errors.append("X402 Cannot load height image %s." % name)
				return
		var key := [base, name, record.scale]
		if not variants.has(key):
			var material := base.duplicate(false) as StandardMaterial3D
			material.heightmap_texture = textures[name]
			material.heightmap_scale = record.scale
			material.heightmap_enabled = true
			variants[key] = material
		root.set_editable_instance(geometry, true)
		node.set_surface_override_material(surface, variants[key])


## Binds the game's own shaders (level.json "surface_shaders") to the surfaces of the imported world.glb:
## one ShaderMaterial per shader and set of values, stored in the generated scene as a surface override.
## The surface keeps the albedo material world.glb carries when its shader cannot be used (the file is
## gone, or does not load): that is a warning, never a failed refresh.
static func _apply_surface_shaders(root: Node3D, geometry: Node, objects: Dictionary, records: Array) -> PackedStringArray:
	var warnings := PackedStringArray()
	var made := {}  # shader path + values -> ShaderMaterial, or null when it cannot be made
	for record: Dictionary in records:
		var object_path: NodePath = objects.get(record.object_id, {}).get("path", NodePath())
		var node := root.get_node_or_null(object_path) as MeshInstance3D if not object_path.is_empty() else null
		if node == null or node.mesh == null or int(record.surface) >= node.mesh.get_surface_count():
			warnings.append("Shader binding refers to a missing GLB surface on %s." % record.object_id)
			continue
		var key := JSON.stringify([record.shader, record.uniforms])
		if not made.has(key):
			made[key] = _shader_material(record, warnings)
		if made[key] == null:
			continue
		root.set_editable_instance(geometry, true)
		node.set_surface_override_material(int(record.surface), made[key])
	return warnings


## The ShaderMaterial of one surface_shaders record, or null (with a warning) when the shader does not load.
static func _shader_material(record: Dictionary, warnings: PackedStringArray) -> ShaderMaterial:
	var path: String = record.shader
	var guard := ShaderGuard.shader_problem(path)  # the shader and its includes are re-resolved here, whatever the editor said
	if guard != "":
		warnings.append("The shader %s is not used (%s), so its surfaces keep their texture." % [path, guard])
		return null
	if not ResourceLoader.exists(path, "Shader"):
		warnings.append("The shader %s is not in this project, so its surfaces keep their texture. Add it to the game or change the material's shader in Leveldot." % path)
		return null
	var shader := ResourceLoader.load(path, "Shader") as Shader
	if shader == null:
		warnings.append("The shader %s could not be loaded, so its surfaces keep their texture." % path)
		return null
	var material := ShaderMaterial.new()
	material.shader = shader
	for uniform: Dictionary in record.uniforms:
		var value: Variant = _shader_value(uniform)
		if uniform.type == "sampler2D":
			var guard_texture := ShaderGuard.file_problem(str(uniform.value))
			if guard_texture != "":
				warnings.append("The texture of shader parameter %s is not used (%s); the shader keeps its default." % [uniform.name, guard_texture])
				continue
			var texture: Variant = ResourceLoader.load(str(uniform.value), "Texture2D") if ResourceLoader.exists(str(uniform.value), "Texture2D") else null
			if texture == null:
				warnings.append("The texture %s of shader parameter %s is not in this project; the shader keeps its default." % [uniform.value, uniform.name])
				continue
			value = texture
		if value != null:
			material.set_shader_parameter(uniform.name, value)
	return material


## The engine value of a typed surface_shaders uniform (a sampler2D is loaded by the caller).
static func _shader_value(uniform: Dictionary) -> Variant:
	var v: Variant = uniform.value
	var is_color: bool = uniform.get("color", false) == true
	match str(uniform.type):
		"bool": return bool(v)
		"int", "uint": return int(v)
		"float": return float(v)
		"vec2": return Vector2(v[0], v[1])
		"vec3": return Color(v[0], v[1], v[2]) if is_color else Vector3(v[0], v[1], v[2])
		"vec4": return Color(v[0], v[1], v[2], v[3]) if is_color else Vector4(v[0], v[1], v[2], v[3])
		"ivec2", "uvec2": return Vector2i(int(v[0]), int(v[1]))
		"ivec3", "uvec3": return Vector3i(int(v[0]), int(v[1]), int(v[2]))
		"ivec4", "uvec4": return Vector4i(int(v[0]), int(v[1]), int(v[2]), int(v[3]))
	return null


static func is_prop(record: Dictionary) -> bool:
	return record.get("type_id") == PROP_TYPE and str(record.get("runtime_scene", "")) == PROP_SCENE


## level.json "models" as model id -> res:// path of the copied model file.
static func model_paths(dir: String, level: Dictionary) -> Dictionary:
	var out := {}
	var list: Variant = level.get("models", [])
	if list is Array:
		for item: Variant in list:
			if item is Dictionary and item.get("id") is String and item.get("path") is String:
				out[item.id] = dir.path_join(item.path)
	return out


## level.json "audio" as audio asset id -> res:// path (either copied into the
## bundle under audio/ or a direct res:// path in the game project).
static func audio_paths(dir: String, level: Dictionary) -> Dictionary:
	var out := {}
	var list: Variant = level.get("audio", [])
	if list is Array:
		for item: Variant in list:
			if item is Dictionary and item.get("id") is String and item.get("path") is String:
				var p: String = item.path
				out[item.id] = p if p.begins_with("res://") else dir.path_join(p)
	return out


## Files of the export that Godot has not (re)imported yet and the refresh needs: world.glb, the
## props' models, the bundle's audio and the height images. Empty when level.json cannot be read
## (the refresh says why).
static func pending_imports(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	var level: Variant = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join(LEVEL_FILE)))
	return pending_imports_of(dir, level) if level is Dictionary else out


## The model ids the props of level.json show: the only models a refresh loads (a model no prop
## shows is not waited for).
static func used_model_ids(level: Dictionary) -> Array:
	var ids := {}
	for entity: Variant in level.get("entities", []):
		if entity is Dictionary and not is_decal(entity) and is_prop(entity):
			var model: Variant = entity.get("properties", {}).get("model") if entity.get("properties") is Dictionary else null
			if model is String:
				ids[model] = true
	return ids.keys()


## pending_imports for a level.json already read.
static func pending_imports_of(dir: String, level: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var glb := dir.path_join(str(level.get("glb", "world.glb")))
	if not ResourceLoader.exists(glb, "PackedScene") or import_is_stale(glb):
		out.append(glb)
	var models := model_paths(dir, level)
	for id: String in used_model_ids(level):
		if models.has(id) and (not ResourceLoader.exists(models[id], "PackedScene") or import_is_stale(models[id])):
			out.append(models[id])
	for path: String in audio_paths(dir, level).values():
		if not ResourceLoader.exists(path, "AudioStream"):
			out.append(path)
	var heights: Variant = level.get("surface_heights", [])
	if heights is Array:
		for record: Variant in heights:
			var image: Variant = record.get("texture") if record is Dictionary else null
			if image is String and not ResourceLoader.exists(dir.path_join(image), "Texture2D"):
				out.append(dir.path_join(image))
	return out


## How each model stands inside its props: model id -> {"local":
## Transform3D (the model scaled, its chosen pivot point on the prop's origin),
## "box"?: AABB (a rigged model's box in its own space)}.
static func model_placements(level: Dictionary) -> Dictionary:
	var out := {}
	var list: Variant = level.get("models", [])
	if not list is Array:
		return out
	for item: Variant in list:
		if not (item is Dictionary and item.get("id") is String):
			continue
		var scale := 1.0
		if (item.get("scale") is float or item.get("scale") is int) and item.scale > 0.0:
			scale = float(item.scale)
		var origin := Vector3.ZERO
		var point: Variant = item.get("origin")
		if point is Array and point.size() == 3:
			origin = Vector3(float(point[0]), float(point[1]), float(point[2]))
		var placement := {"local": Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * scale), -origin * scale)}
		var box: Variant = item.get("box")
		if box is Array and box.size() == 6:
			placement["box"] = AABB(Vector3(float(box[0]), float(box[1]), float(box[2])), Vector3(float(box[3]), float(box[4]), float(box[5])))
		out[item.id] = placement
	return out


## A prop record as a Node3D with an instance of its model. Its shadow
## setting is written into the instance (made editable for it). The instance
## stands in the prop as the model's settings say (`placements`). A
## model that brings a camera gets the prop script, which takes the camera out
## when the game starts (it would take over the view). Returns the instance, or
## null when the prop shows no model.
static func _build_prop(root: Node3D, node: Node3D, record: Dictionary, models: Dictionary, errors: PackedStringArray, placements := {}, loaded_models := {}) -> Node3D:
	var model: Variant = record.properties.get("model")
	if not model is String or not models.has(model):
		return null
	var model_path: String = models[model]
	var packed := loaded_models.get(model_path) as PackedScene
	if packed == null:
		packed = ResourceLoader.load(model_path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE_DEEP) as PackedScene
		if packed != null:
			loaded_models[model_path] = packed
	if packed == null:
		errors.append("X402 %s is not imported as a scene; check its import in Godot, then Refresh Level." % model_path)
		return null
	var instance := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE) as Node3D
	if instance == null:
		errors.append("X402 %s does not make a 3D scene." % models[model])
		return null
	instance.name = "Model"
	if placements.has(model):
		instance.transform = placements[model].local
	node.add_child(instance)
	instance.owner = root
	VertexColorMaterials.apply(instance, root, true)  # painted vertex colours (COLOR_0) & emission tints on Leveldot-written props
	if not instance.find_children("*", "Camera3D", true, false).is_empty():
		node.set_script(PropScript)
	if record.properties.get("cast_shadow", true) == false:
		root.set_editable_instance(instance, true)
		var stack: Array[Node] = [instance]
		while not stack.is_empty():
			var current: Node = stack.pop_back()
			if current is GeometryInstance3D:
				(current as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			stack.append_array(current.get_children())
	return instance


## The colliders of the props, one StaticBody3D each in Leveldot_Collision, placed
## like the level's own: identity bodies with the corners baked in (a box keeps
## its turn and takes the scale into its size).
## A rigged model (a mesh carried by a skeleton) collides as its box whatever
## the prop asks for: its corners are where its bones put them, which no
## collider can be read from. The level editor measured that box (`box`).
static func _build_prop_collisions(root: Node3D, container: Node3D, props: Array, objects: Dictionary, errors: PackedStringArray, placements := {}, warnings := PackedStringArray()) -> void:
	for prop: Dictionary in props:
		var kind := str(prop.collision)
		if kind == "none" or prop.instance == null:
			continue
		var node: Node3D = prop.node
		var meshes := []
		var rigged := false
		var stack: Array[Node] = [prop.instance]
		while not stack.is_empty():
			var current: Node = stack.pop_back()
			if current is MeshInstance3D and (current as MeshInstance3D).mesh != null:
				meshes.append(current)
				if (current as MeshInstance3D).skin != null:
					rigged = true
			stack.append_array(current.get_children())
		if meshes.is_empty():
			continue
		var measured: Variant = placements.get(prop.get("model"), {}).get("box")
		if rigged and not measured is AABB:
			var prop_name := str(objects.get(prop.id, {}).get("name", prop.id))
			measured = _fallback_rigged_box(prop.instance)
			if measured is AABB:
				warnings.append("Prop \"%s\" (%s) uses a rigged model without a measured box in level.json; built a fallback box collider. Export the level again from Leveldot Editor for an exact box." % [prop_name, prop.id])
			else:
				warnings.append("Prop \"%s\" (%s) uses a rigged model without a measured box in level.json and has no collider. Export the level again from Leveldot Editor." % [prop_name, prop.id])
				continue
		if kind == "physics":
			# a Physics Body: the model's corners in the prop's own space, then the
			# same RigidBody3D as a shape's, carrying the prop node (model and all) with it
			var at := _relative_transform(root, node)
			var to_node := at.affine_inverse()
			var corners := PackedVector3Array()
			if rigged:  # the box the level editor measured stands in for a rigged model
				corners = _box_faces((prop.instance as Node3D).transform * (measured as AABB))
			for mesh_node: MeshInstance3D in meshes:
				if rigged:
					break
				var xf := to_node * _relative_transform(root, mesh_node)
				var faces := mesh_node.mesh.get_faces()
				for i in faces.size():
					corners.append(xf * faces[i])
			if corners.is_empty() or corners.size() % 3 != 0:
				continue
			var item: Dictionary = objects.get(prop.id, {})
			item["physics"] = prop.physics
			var rigid := _build_rigid_body(str(prop.id), item, at, corners, errors)
			if rigid == null:
				return
			rigid.name = PREFIX + "prop_" + str(prop.id)
			container.add_child(rigid)
			_own(rigid, container)
			item["collision_path"] = NodePath(COLLISION_NODE + "/" + str(rigid.name))
			continue
		if rigged:
			kind = "box"
		var shape: Shape3D
		var body_transform := Transform3D.IDENTITY
		if kind == "box":
			var local := AABB()
			var first := true
			var to_node := _relative_transform(root, node).affine_inverse()
			if rigged:
				local = (prop.instance as Node3D).transform * (measured as AABB)
				first = false
			for mesh_node: MeshInstance3D in meshes:
				if rigged:
					break
				var part := (to_node * _relative_transform(root, mesh_node)) * mesh_node.mesh.get_aabb()
				local = part if first else local.merge(part)
				first = false
			var at := _relative_transform(root, node)
			var scale := at.basis.get_scale()
			var box := BoxShape3D.new()
			box.size = (local.size * scale.abs()).max(Vector3(0.001, 0.001, 0.001))
			shape = box
			var basis := at.basis.orthonormalized()
			if basis.determinant() < 0.0:
				basis.x = -basis.x
			body_transform = Transform3D(basis, at * local.get_center())
		else:
			var points := PackedVector3Array()
			for mesh_node: MeshInstance3D in meshes:
				var xf := _relative_transform(root, mesh_node)
				var faces := mesh_node.mesh.get_faces()
				for i in faces.size():
					points.append(xf * faces[i])
			if points.is_empty() or points.size() % 3 != 0:
				continue
			for p in points:
				if not p.is_finite():
					errors.append("X402 Prop %s: non-finite collision corner." % prop.id)
					return
			if kind == "convex":
				shape = _convex_hull(points)
			else:
				var concave := ConcavePolygonShape3D.new()
				concave.backface_collision = true
				concave.set_faces(points)
				shape = concave
		var body := StaticBody3D.new()
		body.name = PREFIX + "prop_" + str(prop.id)
		body.transform = body_transform
		body.set_meta("leveldot_object_id", prop.id)
		container.add_child(body)
		body.owner = container
		var collider := CollisionShape3D.new()
		collider.name = PREFIX + "Shape"
		collider.shape = shape
		body.add_child(collider)
		collider.owner = container
		if objects.has(prop.id):
			objects[prop.id]["collision_path"] = NodePath(COLLISION_NODE + "/" + str(body.name))


## Fallback box in `model_root`'s own space for a rigged model exported without `box` in level.json.
static func _fallback_rigged_box(model_root: Node3D) -> Variant:
	var box := AABB()
	var first := true
	var stack: Array[Node] = [model_root]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		stack.append_array(current.get_children())
		if not (current is MeshInstance3D and (current as MeshInstance3D).mesh != null):
			continue
		var mesh_node := current as MeshInstance3D
		var part: Variant = _fallback_posed_box(model_root, mesh_node)
		if not part is AABB:
			part = _relative_transform(model_root, mesh_node) * mesh_node.mesh.get_aabb()
		box = part as AABB if first else box.merge(part as AABB)
		first = false
	return null if first else box


static func _fallback_posed_box(model_root: Node3D, node: MeshInstance3D) -> Variant:
	if node.skin == null:
		return null
	var skeleton := node.get_node_or_null(node.skeleton) as Skeleton3D
	if skeleton == null:
		return null
	var carries: Array[Transform3D] = []
	for b in node.skin.get_bind_count():
		var bone := node.skin.get_bind_bone(b)
		if bone < 0:
			bone = skeleton.find_bone(node.skin.get_bind_name(b))
		carries.append(skeleton.get_bone_global_pose(bone) * node.skin.get_bind_pose(b) if bone >= 0 and bone < skeleton.get_bone_count() else Transform3D.IDENTITY)
	if carries.is_empty():
		return null
	var to_root := _relative_transform(model_root, skeleton)
	var box := AABB()
	var first := true
	for s in node.mesh.get_surface_count():
		var arrays := node.mesh.surface_get_arrays(s)
		var points: Variant = arrays[Mesh.ARRAY_VERTEX]
		var bones: Variant = arrays[Mesh.ARRAY_BONES]
		var weights: Variant = arrays[Mesh.ARRAY_WEIGHTS]
		if not points is PackedVector3Array or points.is_empty() or bones == null or weights == null or bones.size() != weights.size():
			continue
		var per: int = bones.size() / points.size()
		if per <= 0:
			continue
		var step := maxi(1, points.size() / 6000)
		for i in range(0, points.size(), step):
			var at := Vector3.ZERO
			var total := 0.0
			for k in per:
				var weight: float = weights[i * per + k]
				var bind: int = bones[i * per + k]
				if weight > 0.0 and bind >= 0 and bind < carries.size():
					at += (carries[bind] * (points[i] as Vector3)) * weight
					total += weight
			var corner: Vector3 = to_root * (at / total if total > 0.0 else points[i] as Vector3)
			if not corner.is_finite():
				continue
			box = AABB(corner, Vector3.ZERO) if first else box.expand(corner)
			first = false
	return null if first else box


## The twelve triangles of a box, corner by corner (what a mesh's `get_faces` gives).
static func _box_faces(box: AABB) -> PackedVector3Array:
	var c: Array[Vector3] = []
	for i in 8:
		c.append(box.position + box.size * Vector3(i & 1, (i >> 1) & 1, (i >> 2) & 1))
	var out := PackedVector3Array()
	for quad: Array in [[0, 1, 3, 2], [4, 6, 7, 5], [0, 4, 5, 1], [2, 3, 7, 6], [0, 2, 6, 4], [1, 5, 7, 3]]:
		for index: int in [0, 1, 2, 0, 2, 3]:
			out.append(c[quad[index]])
	return out


## A physics prop's settings in the form _build_rigid_body reads, each value kept
## inside the range the level editor allows (an edited level.json cannot break the body).
static func prop_physics(properties: Dictionary) -> Dictionary:
	var number := func(key: String, fallback: float, low: float, high: float) -> float:
		var value: Variant = properties.get(key)
		return clampf(float(value), low, high) if (value is float or value is int) and is_finite(float(value)) else fallback
	return {"mass": number.call("mass", 20.0, 0.01, 100000.0), "friction": number.call("friction", 0.6, 0.0, 1.0),
		"bounce": number.call("bounce", 0.0, 0.0, 1.0), "shape": "convex", "sleeping": properties.get("wait_until_touched", true) != false}


static func is_decal(record: Dictionary) -> bool:
	return record.get("type_id") == DECAL_TYPE and str(record.get("runtime_scene", "")) == DECAL_SCENE


## The hidden node of world.glb that carries the decal pictures (null when the
## level lists none).
static func _decal_carrier(geometry: Node, level: Dictionary) -> MeshInstance3D:
	if not level.get("decal_textures") is Array or level.decal_textures.is_empty():
		return null
	return _find_decal_textures(geometry) as MeshInstance3D


static func _find_decal_textures(geometry: Node) -> Node:
	return geometry.find_child(DECAL_TEXTURES_NODE, true, false)


## Material id -> the picture Godot imported for it. A listed picture that is
## not in world.glb is an error: the export and the import do not match.
static func _decal_textures(geometry: Node, level: Dictionary, errors: PackedStringArray) -> Dictionary:
	var result := {}
	var ids: Variant = level.get("decal_textures", [])
	if not ids is Array or ids.is_empty():
		return result
	var carrier := _decal_carrier(geometry, level)
	if carrier == null or carrier.mesh == null or carrier.mesh.get_surface_count() != ids.size():
		errors.append("X402 world.glb has no %s node with %d decal pictures; export the level again, then Refresh Level.%s" % [DECAL_TEXTURES_NODE, ids.size(), BundleValidator.ACTION])
		return result
	for i in ids.size():
		var material := carrier.mesh.surface_get_material(i) as BaseMaterial3D
		if carrier.get_surface_override_material(i) is BaseMaterial3D:
			material = carrier.get_surface_override_material(i)
		var picture: Texture2D = material.albedo_texture if material != null else null
		if picture == null:
			errors.append("X402 Decal picture %s is missing from the imported world.glb; export the level again, then Refresh Level.%s" % [str(ids[i]), BundleValidator.ACTION])
		else:
			result[ids[i]] = picture
	return result


## The carrier is never drawn: like a collision-only mesh, it is hidden through
## the editable instance of world.glb.
static func _hide_decal_textures(root: Node3D, geometry: Node) -> void:
	var carrier := _find_decal_textures(geometry) as Node3D
	if carrier != null:
		root.set_editable_instance(geometry, true)
		carrier.visible = false
		if carrier is GeometryInstance3D:
			(carrier as GeometryInstance3D).gi_mode = GeometryInstance3D.GI_MODE_DISABLED


## A decal record as a Decal node: the entity's scale is its size (Decal.size
## stays 1 x 1 x 1), its -Y the direction it projects.
static func _build_decal(record: Dictionary, textures: Dictionary) -> Decal:
	var values: Dictionary = record.properties
	var decal := Decal.new()
	decal.name = PREFIX + "decal_" + record.id
	decal.size = Vector3.ONE
	var picture: Variant = values.get("texture")
	if picture is String and textures.has(picture):
		decal.texture_albedo = textures[picture]
	var tint: Variant = values.get("modulate", [1, 1, 1, 1])
	if tint is Array and tint.size() == 4:
		decal.modulate = Color(tint[0], tint[1], tint[2], tint[3])
	decal.albedo_mix = float(values.get("albedo_mix", 1.0))
	decal.normal_fade = float(values.get("normal_fade", 0.3))
	decal.upper_fade = float(values.get("upper_fade", 0.3))
	decal.lower_fade = float(values.get("lower_fade", 0.3))
	decal.editor_description = "Leveldot decal \"%s\" from the level editor; rewritten on Refresh Level." % record.name
	return decal


## Writes both generated scenes: the colliders first (the world scene instances them, so they
## must be on disk when it is packed), then the world. "" on success. When the world cannot be
## written, the colliders it was built with are taken back, so the last good pair stays.
## Frees `colliders`. The caller holds the per-level refresh lock.
static func _save_world(root: Node3D, colliders: Node3D, scene_path: String, navmesh: NavigationMesh = null, warnings := PackedStringArray()) -> String:
	var dir := scene_path.get_base_dir()
	var collision_path := dir.path_join(COLLISION_SCENE)
	for path: String in [scene_path, collision_path]:
		var problem := _ownership_problem(path)
		if problem != "":
			colliders.free()
			return problem
	var stage := dir.path_join(".leveldot-refresh-stage-" + Crypto.new().generate_random_bytes(8).hex_encode())
	if DirAccess.make_dir_absolute(ProjectSettings.globalize_path(stage)) != OK:
		colliders.free()
		return "X401 Cannot stage the generated scenes in %s." % dir
	var paths: Array[String] = [COLLISION_SCENE, GENERATED_SCENE]
	var error := _stage_world(root, colliders, dir, stage, navmesh, paths)
	colliders.free()
	if error == "":
		error = ScenePublication.publish(dir, stage, paths, warnings)
	# Before the journal is published, only this private stage needs cleaning.
	if DirAccess.dir_exists_absolute(stage):
		for name: String in paths + [ScenePublication.JOURNAL_FILE]:
			if FileAccess.file_exists(stage.path_join(name)):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(stage.path_join(name)))
		DirAccess.remove_absolute(ProjectSettings.globalize_path(stage))
	if error != "":
		return error
	# Replace cached resources in dependency order, before a hook or an editor reload.
	var refreshed: Array[Resource] = []
	for name in paths:
		var target := dir.path_join(name)
		var uid := scene_uid(target)
		if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid):
			ResourceUID.set_id(uid, target)
		var resource := ResourceLoader.load(target, "", ResourceLoader.CACHE_MODE_REPLACE)
		if resource == null:
			return "X401 Cannot read back the published %s." % target
		refreshed.append(resource)
	return ""


## If the configured after-refresh hook modified generated_world.tscn or
## generated_collision.scn, re-record its content seal so the next refresh does
## not mistake the hook's own output for hand-saved user edits.
static func _reseal_after_hook(dir: String, scene_path: String, world_before: String, collision_before: String) -> void:
	var collision_path := dir.path_join(COLLISION_SCENE)
	for pair: Array in [[collision_path, collision_before], [scene_path, world_before]]:
		var path: String = pair[0]
		var before: String = pair[1]
		if not FileAccess.file_exists(path) or ExportBundle._checked_hash(path) == before:
			continue
		var packed := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		if packed == null:
			continue
		var state := packed.get_state()
		if state.get_node_count() == 0 or _scene_property(state, 0, "metadata/" + META_GENERATED) != true:
			continue
		var inst := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
		if inst == null:
			continue
		inst.set_meta(META_SCENE_CONTENT, _scene_content(state))
		if path == scene_path and FileAccess.file_exists(collision_path):
			var col_hash := ExportBundle._checked_hash(collision_path)
			if col_hash != "":
				inst.set_meta(META_COLLISION_HASH, col_hash)
		var saved := _save_keeping_uid(inst, path)
		inst.free()
		if saved == "":
			ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)


static func _stage_world(root: Node3D, colliders: Node3D, dir: String, stage: String, navmesh: NavigationMesh, paths: Array[String]) -> String:
	var collision_path := stage.path_join(COLLISION_SCENE)
	var packed := PackedScene.new()
	if packed.pack(colliders) != OK:
		return "X401 Cannot pack the generated collision scene."
	# Record the authored node/property names after packing, including overrides
	# Godot saves on editable instances. Repack once to store the record on the root.
	colliders.set_meta(META_SCENE_CONTENT, _scene_content(packed.get_state()))
	if packed.pack(colliders) != OK:
		return "X401 Cannot pack the generated collision scene."
	var error := _stage_resource(packed, collision_path, scene_uid(dir.path_join(COLLISION_SCENE)))
	if error != "":
		return error
	packed = ResourceLoader.load(collision_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return "X401 Cannot read back %s." % collision_path
	packed.take_over_path(collision_path)
	var instance := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	root.add_child(instance)
	instance.owner = root
	root.set_meta(META_COLLISION_HASH, ExportBundle._checked_hash(collision_path))
	if navmesh != null:
		var nav_target := dir.path_join(LevelNavigation.NAVMESH_FILE)
		var problem := LevelNavigation.ownership_problem(nav_target)
		if problem != "":
			return "X403 " + problem
		paths.insert(1, LevelNavigation.NAVMESH_FILE)
		var nav_stage := stage.path_join(LevelNavigation.NAVMESH_FILE)
		error = _stage_resource(navmesh, nav_stage, LevelNavigation.file_uid(nav_target))
		if error != "":
			return error
		navmesh.take_over_path(nav_stage)
		var region := LevelNavigation.region(navmesh)
		root.add_child(region)
		region.owner = root
	var world := PackedScene.new()
	if world.pack(root) != OK:
		return "X401 Cannot pack the generated world scene."
	root.set_meta(META_SCENE_CONTENT, _scene_content(world.get_state()))
	if world.pack(root) != OK:
		return "X401 Cannot pack the generated world scene."
	var world_path := stage.path_join(GENERATED_SCENE)
	error = _stage_resource(world, world_path, scene_uid(dir.path_join(GENERATED_SCENE)))
	if error != "":
		return error
	return _point_world_at_destinations(world_path, dir, stage, paths)


## The text saver sees the isolated resources by their staged paths. Redirect
## only the external resource headers to the published siblings before swapping.
static func _point_world_at_destinations(world: String, dir: String, stage: String, paths: Array[String]) -> String:
	var lines := FileAccess.get_file_as_string(world).split("\n")
	var redirected := {}
	for i in lines.size():
		if lines[i].begins_with("[node "):
			break
		if not lines[i].begins_with("[ext_resource "):
			continue
		for name: String in paths:
			var old := 'path="%s"' % stage.path_join(name).c_escape()
			if lines[i].contains(old):
				lines[i] = lines[i].replace(old, 'path="%s"' % dir.path_join(name).c_escape())
				redirected[name] = true
	if lines.is_empty() or redirected.size() != paths.size() - 1:
		return "X401 Cannot link the staged dependencies in %s." % world
	var file := FileAccess.open(world, FileAccess.WRITE)
	if file == null:
		return "X401 Cannot update the staged world %s." % world
	var content := "\n".join(lines)
	file.store_string(content)
	file.flush()
	var error := file.get_error()
	file.close()
	return "" if error == OK and FileAccess.get_file_as_string(world) == content else "X401 Cannot verify the staged world %s." % world


static func _acquire_refresh_lock(dir: String) -> String:
	var until := Time.get_ticks_msec() + REFRESH_WAIT_MS
	while true:
		var owner := ExportBundle.acquire(dir, REFRESH_LOCK)
		if not owner.is_empty() or Time.get_ticks_msec() >= until:
			return owner
		OS.delay_msec(25)
	return ""


## The per-level lock guarantees these exact tool-owned names have no live writer.
static func _sweep_scene_temps(dir: String) -> void:
	for file in DirAccess.get_files_at(dir):
		for scene: String in [GENERATED_SCENE, COLLISION_SCENE]:
			var prefix := "." + scene.get_basename() + "."
			var suffix := ".tmp." + scene.get_extension()
			if not file.begins_with(prefix) or not file.ends_with(suffix):
				continue
			var tag := file.trim_prefix(prefix).trim_suffix(suffix).split("-")
			if tag.size() == 2 and tag[0].is_valid_int() and int(tag[0]) > 0 and tag[1].length() == 16 and tag[1].is_valid_hex_number():
				DirAccess.remove_absolute(dir.path_join(file))
	var access := DirAccess.open(dir)
	for sub in DirAccess.get_directories_at(dir):
		if not sub.begins_with(".leveldot-refresh-stage-"):
			continue
		var tag := sub.trim_prefix(".leveldot-refresh-stage-")
		if tag.length() != 16 or not tag.is_valid_hex_number():
			continue
		if access != null and access.is_link(sub):
			continue
		var stage_dir := dir.path_join(sub)
		# only a folder that holds nothing but what a refresh stages is a refresh's: any other file or
		# folder in it is not ours, so the whole folder stays (and the next refresh says so)
		var staged_names := [COLLISION_SCENE, GENERATED_SCENE, LevelNavigation.NAVMESH_FILE, ScenePublication.JOURNAL_FILE]
		if not ExportBundle.remove_work_folder(stage_dir, staged_names):
			push_warning("Leveldot: %s is left as it is: it holds something a refresh did not stage (or is a link). Remove it by hand when you no longer need it." % stage_dir)


## The UID a scene file carries, or ResourceUID.INVALID_ID. Godot only knows the UID of a file
## its editor has scanned: a scene written a moment ago (two refreshes from the command line
## with no import in between) has it in its first line only, so a text scene is read as well.
static func scene_uid(path: String) -> int:
	if not FileAccess.file_exists(path):
		return ResourceUID.INVALID_ID
	var uid := ResourceLoader.get_resource_uid(path)
	if uid != ResourceUID.INVALID_ID or path.get_extension() != "tscn":
		return uid
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ResourceUID.INVALID_ID
	var header := file.get_line()
	var marker := 'uid="'
	var at := header.find(marker)
	if not header.begins_with("[gd_scene") or at < 0:
		return ResourceUID.INVALID_ID
	return ResourceUID.text_to_id(header.substr(at + marker.length()).get_slice('"', 0))


## Each save owns its own temp file, including the collision scene's binary save.
static func _scene_temp_path(scene_path: String) -> String:
	var tag := "%d-%s" % [OS.get_process_id(), Crypto.new().generate_random_bytes(8).hex_encode()]
	return scene_path.get_base_dir().path_join("." + scene_path.get_file().get_basename() + "." + tag + ".tmp." + scene_path.get_extension())


## Saves to a temp file, gives it the existing scene's UID, then renames it
## over the old file. "" on success.
static func _save_keeping_uid(root: Node, scene_path: String) -> String:
	var packed := PackedScene.new()
	var err := packed.pack(root)
	if err != OK:
		return "X401 Cannot pack generated scene (%s)." % error_string(err)
	# Keep the existing UID (user scenes reference it); create one on first build
	# so the scene always has a UID, in the editor and from the CLI alike.
	var temp := _scene_temp_path(scene_path)
	if FileAccess.file_exists(temp) or DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(temp)):
		return "X403 %s exists but is not tool-owned; refusing to overwrite it." % temp
	var error := _stage_resource(packed, temp, scene_uid(scene_path))
	if error != "":
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp))
		return error
	err = DirAccess.rename_absolute(ProjectSettings.globalize_path(temp), ProjectSettings.globalize_path(scene_path))
	if err != OK and not FileAccess.file_exists(scene_path):
		# On Windows a failed replace can have removed the old path. Retry
		# once with the same completed file before cleaning up this attempt.
		err = DirAccess.rename_absolute(ProjectSettings.globalize_path(temp), ProjectSettings.globalize_path(scene_path))
	if err != OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp))
		return "X401 Cannot replace %s (%s)." % [scene_path, error_string(err)]
	return ""


static func _stage_resource(resource: Resource, path: String, previous_uid: int) -> String:
	var error := ResourceSaver.save(resource, path)
	if error == OK:
		var uid := previous_uid if previous_uid != ResourceUID.INVALID_ID else ResourceUID.create_id()
		error = EngineCompat.set_resource_uid(path, uid)
	return "" if error == OK else "X401 Cannot write %s (%s)." % [path, error_string(error)]

## Returns the props built: [{"id", "node", "instance", "collision"}].
static func _build_entities(root: Node3D, records: Array, objects: Dictionary, errors: PackedStringArray, decal_textures := {}, models := {}, placements := {}, audio := {}) -> Array:
	var container := Node3D.new()
	container.name = ENTITIES_NODE
	root.add_child(container)
	container.owner = root
	var props := []
	var loaded_models := {}
	for record: Dictionary in records:
		if is_prop(record):
			var node := Node3D.new()
			node.name = PREFIX + "prop_" + record.id
			node.transform = _record_transform(record)
			node.set_meta("leveldot_entity_id", record.id)
			node.set_meta("leveldot_entity_type_id", record.type_id)
			node.editor_description = "Leveldot prop \"%s\" from the level editor; rewritten on Refresh Level." % record.name
			container.add_child(node)
			node.owner = root
			var instance := _build_prop(root, node, record, models, errors, placements, loaded_models)
			var collision := str(record.properties.get("collision", "mesh"))
			props.append({"id": record.id, "node": node, "instance": instance, "collision": collision, "model": record.properties.get("model"), "physics": prop_physics(record.properties)})
			var policy := "none" if collision == "none" else ("rigid_body" if collision == "physics" else "generated_static")
			objects[record.id] = {"path": NodePath(ENTITIES_NODE + "/" + str(node.name)), "name": record.name, "kind": "entity", "type_id": record.type_id, "collision_policy": policy}
			continue
		if is_decal(record):
			var decal := _build_decal(record, decal_textures)
			decal.transform = _record_transform(record)
			decal.set_meta("leveldot_entity_id", record.id)
			decal.set_meta("leveldot_entity_type_id", record.type_id)
			container.add_child(decal)
			decal.owner = root
			objects[record.id] = {"path": NodePath(ENTITIES_NODE + "/" + str(decal.name)), "name": record.name, "kind": "entity", "type_id": record.type_id, "collision_policy": "none"}
			continue
		var host := Node3D.new()
		host.name = PREFIX + "entity_" + record.id
		host.set_script(EntityHost)
		host.set("entity_id", record.id)
		host.set("type_id", record.type_id)
		host.set("runtime_scene", record.runtime_scene)
		var host_props: Dictionary = record.properties.duplicate(true)
		for key: String in host_props:
			if record.property_types.get(key) == "asset_ref" and host_props[key] is String and audio.has(host_props[key]):
				host_props[key] = audio[host_props[key]]
		host.set("entity_properties", host_props)
		host.set("property_types", record.property_types.duplicate(true))
		host.set("input_types", record.get("input_types", {}).duplicate(true))
		host.set("output_types", record.get("output_types", {}).duplicate(true))
		host.transform = _record_transform(record)
		host.set_meta("leveldot_entity_id", record.id)
		host.set_meta("leveldot_entity_type_id", record.type_id)
		container.add_child(host)
		host.owner = root
		_add_native_light(root, host, str(record.runtime_scene), host_props, record.property_types)
		objects[record.id] = {"path": NodePath(ENTITIES_NODE + "/" + str(host.name)), "name": record.name, "kind": "entity", "type_id": record.type_id, "collision_policy": "none"}
	return props


## The baked light of a built-in Omni / Spot Light: a native light under the
## host, which the adapter adopts in the game (and switches with turn_on / turn_off / toggle).
static func _add_native_light(root: Node3D, host: Node3D, runtime_scene: String, values: Dictionary, types: Dictionary = {}) -> void:
	var light: Light3D
	if runtime_scene == OMNI_LIGHT_SCENE:
		light = OmniLight3D.new()
	elif runtime_scene == SPOT_LIGHT_SCENE:
		light = SpotLight3D.new()
	else:
		return
	_configure_light(light, values, types)
	light.name = LIGHT_NODE
	light.position = Vector3(0.0, 0.2, 0.0)
	host.add_child(light)
	light.owner = root


## Sets a baked light from the entity's saved settings (raw from the level file: colour as an
## [r, g, b, a] array). Same names, limits and defaults as the settings of omni_light.gd and
## spot_light.gd; a missing or bad value takes the default, so a level from before a rename gets
## default lights (the stale-value warning in Details tells the author). A static light always casts
## shadows: they are baked.
## `types` is the record's property_types: like the running game (entity_host.gd), a value counts
## only when its declared type fits the setting (a colour must be declared "color", a number "float"
## or "int", a yes / no "bool"); otherwise the setting keeps its default, so bake and game agree.
static func _configure_light(light: Light3D, values: Dictionary, types: Dictionary = {}) -> void:
	values = _typed_values(values, types)
	light.light_color = _light_colour(values.get("light_color"))
	light.light_energy = _setting(values, "light_energy", 0.0, 64.0, 1.5)
	var range_metres := _setting(values, "light_range", 0.1, 200.0, 8.0)
	if light is OmniLight3D:
		(light as OmniLight3D).omni_range = range_metres
		(light as OmniLight3D).omni_attenuation = _setting(values, "omni_attenuation", 0.01, 10.0, 1.0)
	elif light is SpotLight3D:
		var spot := light as SpotLight3D
		spot.spot_range = range_metres
		spot.spot_attenuation = _setting(values, "spot_attenuation", 0.01, 10.0, 1.0)
		spot.spot_angle = _setting(values, "spot_angle", 1.0, 89.0, 45.0)
		spot.spot_angle_attenuation = _setting(values, "spot_angle_attenuation", 0.01, 10.0, 1.0)
	match values.get("bake_mode"):
		"static": light.light_bake_mode = Light3D.BAKE_STATIC
		"off": light.light_bake_mode = Light3D.BAKE_DISABLED
		_: light.light_bake_mode = Light3D.BAKE_DYNAMIC
	light.shadow_enabled = values.get("shadow_enabled", false) == true or light.light_bake_mode == Light3D.BAKE_STATIC
	light.visible = values.get("starts_on", true) == true


## The values whose declared type fits the setting they are for (all of them when no types are given).
static func _typed_values(values: Dictionary, types: Dictionary) -> Dictionary:
	if types.is_empty():
		return values
	var wanted := {"light_color": ["color"], "starts_on": ["bool"], "shadow_enabled": ["bool"]}
	var result := {}
	for key: Variant in values:
		var kinds: Array = wanted.get(key, ["float", "int"] if (values[key] is float or values[key] is int) else [])
		if kinds.is_empty() or str(types.get(key, "")) in kinds:
			result[key] = values[key]
	return result


static func _light_colour(raw: Variant) -> Color:
	if raw is Array and raw.size() >= 3:
		for part: Variant in raw.slice(0, 3):
			if not (part is float or part is int) or not is_finite(float(part)):
				return Color(1.0, 0.96, 0.88, 1.0)
		return Color(clampf(float(raw[0]), 0.0, 1.0), clampf(float(raw[1]), 0.0, 1.0), clampf(float(raw[2]), 0.0, 1.0), 1.0)
	return Color(1.0, 0.96, 0.88, 1.0)


static func _setting(values: Dictionary, key: String, low: float, high: float, fallback: float) -> float:
	var raw: Variant = values.get(key)
	return clampf(float(raw), low, high) if (raw is float or raw is int) and is_finite(float(raw)) else fallback


static func _record_transform(record: Dictionary) -> Transform3D:
	var t: Dictionary = record.transform
	var q: Array = t.rotation_quaternion
	var scale: Array = t.scale
	var position: Array = t.position
	return Transform3D(Basis(Quaternion(q[0], q[1], q[2], q[3]).normalized()).scaled(Vector3(scale[0], scale[1], scale[2])), Vector3(position[0], position[1], position[2]))
