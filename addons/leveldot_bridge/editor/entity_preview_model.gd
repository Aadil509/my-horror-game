@tool
extends RefCounted
## The look of a game entity type's own scene for the Godot editor's preview, read
## without running any of the game's code: the scene's text with every script taken out (script
## resources, built-in scripts, `script =` lines, instanced scenes and other resources that carry
## scripts, resources of a type the engine does not have) is loaded
## as a copy, and only its stored state is read; nothing is instantiated. What it gives: the
## meshes of its MeshInstance3D nodes (with their material overrides, saved blend shape weights,
## and skeleton pose) and the settings of its
## GPUParticles3D nodes, each with its place in the entity. Anything else of the scene (lights,
## sprites, CSG, collision, the nodes of a scene that has scripts of its own) is not shown.

## A scene with more is cut there (the editor's preview, not the game).
const MAX_MESHES := 64
const MAX_PARTICLES := 8
const MAX_DEPTH := 4
## Skinned vertices posed on the CPU per scene; a bigger model is drawn in its bind pose.
const MAX_POSED_VERTICES := 200000
const SCRIPT_TYPES := ["Script", "GDScript", "CSharpScript"]
## Node properties of a GPUParticles3D that are not copied (the copy is never a node of a scene).
const SKIPPED_PROPERTIES := ["script", "transform", "visible", "sub_emitter"]


## {"meshes": [{"mesh": Mesh, "material": Material or null, "transform": Transform3D}],
##  "particles": [{"properties": {name: value}, "transform": Transform3D}],
##  "aabb": AABB (of the meshes, entity space), "reason": "" or why nothing could be read}.
static func read(scene_path: String) -> Dictionary:
	var out := {"meshes": [], "particles": [], "aabb": AABB(), "reason": ""}
	var packed := load_without_scripts(scene_path, out)
	if packed == null:
		return out
	_collect(packed.get_state(), Transform3D.IDENTITY, true, out, 0)
	var first := true
	for item: Dictionary in out.meshes:
		var box: AABB = item.transform * (item.mesh as Mesh).get_aabb()
		out.aabb = box if first else out.aabb.merge(box)
		first = false
	return out


## The scene at `scene_path` (a .tscn) loaded from a copy without any script; null (and
## out.reason) when it cannot be.
static func load_without_scripts(scene_path: String, out: Dictionary) -> PackedScene:
	if scene_path.get_extension() != "tscn" or not FileAccess.file_exists(scene_path):
		out.reason = "not a text scene: " + scene_path
		return null
	var text := stripped(FileAccess.get_file_as_string(scene_path))
	# the project's data folder (.godot, the editor's own cache; never scanned, never exported)
	var data := ".godot" if ProjectSettings.get_setting("application/config/use_hidden_project_data_directory", true) else "godot"
	var folder := "res://".path_join(data).path_join("leveldot_bridge/preview")
	DirAccess.make_dir_recursive_absolute(folder)
	var copy := folder.path_join(scene_path.md5_text() + ".tscn")
	var file := FileAccess.open(copy, FileAccess.WRITE)
	if file == null:
		out.reason = "cannot write " + copy
		return null
	file.store_string(text)
	file.close()
	var packed := ResourceLoader.load(copy, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	DirAccess.remove_absolute(copy)
	if packed == null:
		out.reason = "the scene could not be read: " + scene_path
	return packed


## A scene's text without its scripts: script resources and built-in scripts are dropped with
## every line that names them, instanced scenes that carry a script become plain Node3D nodes,
## any other resource that is not of an engine type or carries a script (a game's custom .tres:
## loading it would compile its script, and a tool script's _init would run) is dropped with every
## line that names it, and the scene's own uid is dropped (the copy is not the scene).
static func stripped(text: String) -> String:
	var lines := text.split("\n")
	var dropped := {}  # resource id -> true
	for line: String in lines:
		var head := _section(line)
		if head.is_empty():
			continue
		if head.kind == "ext_resource" and (head.type in SCRIPT_TYPES or not ClassDB.class_exists(head.type) or has_script(head.path)):
			dropped[head.id] = true
		elif head.kind == "sub_resource" and (head.type in SCRIPT_TYPES or not ClassDB.class_exists(head.type)):
			dropped[head.id] = true
	var out := PackedStringArray()
	var skipping := false
	for line: String in lines:
		var head := _section(line)
		if not head.is_empty():
			skipping = head.kind in ["ext_resource", "sub_resource"] and dropped.has(head.id)
			if skipping:
				continue
			if head.kind == "gd_scene":
				line = _without_attribute(line, "uid")
			elif head.kind == "node":
				var instance := _reference(_attribute(line, "instance"))
				if instance != "" and dropped.has(instance):
					line = _without_attribute(line, "instance").trim_suffix("]") + " type=\"Node3D\"]"
			out.append(line)
			continue
		if skipping:
			continue
		var stripped_line := line.strip_edges()
		if stripped_line.begins_with("script = ") or _names_dropped(stripped_line, dropped):
			continue
		out.append(line)
	return "\n".join(out)


## True when the resource at `path` (a scene, a .tres…) or one it uses is a script or carries one
## (read from the dependency lists, nothing is loaded). Imported models (.glb…) and textures have
## none; a chain deeper than MAX_DEPTH counts as having one.
static func has_script(path: String, depth := 0, seen := {}) -> bool:
	if path.get_extension() in ["gd", "cs"]:
		return true
	if depth > MAX_DEPTH:
		return true
	if seen.has(path):
		return false
	seen[path] = true
	for entry: String in ResourceLoader.get_dependencies(path):
		var parts := entry.split("::")
		var dependency := parts[parts.size() - 1]
		var type := parts[parts.size() - 2] if parts.size() >= 2 else ""
		if type in SCRIPT_TYPES or (type != "" and not ClassDB.class_exists(type)):
			return true
		if has_script(dependency, depth + 1, seen):
			return true
	return false


## Walks a scene's stored nodes (and the scenes it instances), collecting meshes and particles.
## `overrides`: node path in this scene ("./Pivot/Stone") -> properties a scene that instances it
## sets on that node (an editable child's material, an inherited scene's transform); they win over
## the node's own. Returns {"placed": path -> Transform3D (entity space), "hidden": path -> true}.
static func _collect(state: SceneState, base: Transform3D, use_root_transform: bool, out: Dictionary, depth: int, overrides := {}) -> Dictionary:
	var walked := {"placed": {}, "hidden": {}}
	if state == null or depth > MAX_DEPTH:
		return walked
	var placed: Dictionary = walked.placed
	var hidden: Dictionary = walked.hidden
	# what this scene sets on nodes of the scenes it instances (stored with no type and no instance)
	var own := {}
	for i in state.get_node_count():
		if i > 0 and str(state.get_node_type(i)) == "" and state.get_node_instance(i) == null:
			own[str(state.get_node_path(i))] = _props(state, i)
	var skeletons := {}  # path -> {"at", "props"}
	for i in state.get_node_count():
		var path := str(state.get_node_path(i))
		var parent := str(state.get_node_path(i, true)) if i > 0 else ""
		if hidden.has(parent):
			hidden[path] = true
			continue
		var props := _props(state, i)
		props.merge(overrides.get(path, {}), true)
		if props.get("visible", true) == false:
			hidden[path] = true
			continue
		var local: Transform3D = props.get("transform", Transform3D.IDENTITY) if props.get("transform") is Transform3D else Transform3D.IDENTITY
		if i == 0 and not use_root_transform:
			local = Transform3D.IDENTITY
		var at: Transform3D = (placed.get(parent, base) as Transform3D) * local
		placed[path] = at
		var instance := state.get_node_instance(i)
		if instance != null:
			# an instanced scene (already free of scripts): its root takes this node's transform and
			# properties, its nodes what this scene (and the scenes around it) set on them
			var inner := {}
			var root_props := props.duplicate()
			root_props.erase("transform")
			inner["."] = root_props
			for source: Dictionary in [own, overrides]:
				for key: String in source:
					if path == "." or key.begins_with(path + "/"):
						var inner_key := key if path == "." else "." + key.substr(path.length())
						var merged: Dictionary = inner.get(inner_key, {})
						merged.merge(source[key], true)
						inner[inner_key] = merged
			var sub_root := Transform3D.IDENTITY if props.has("transform") else _root_transform(instance.get_state())
			var sub := _collect(instance.get_state(), at * sub_root, false, out, depth + 1, inner)
			for key: String in sub.placed:
				placed[_outer_path(path, key)] = sub.placed[key]
			for key: String in sub.hidden:
				hidden[_outer_path(path, key)] = true
			continue
		var type := str(state.get_node_type(i))
		if type == "" or not ClassDB.class_exists(type):
			continue
		if ClassDB.is_parent_class(type, "Skeleton3D"):
			skeletons[path] = {"at": at, "props": props}
		if ClassDB.is_parent_class(type, "MeshInstance3D") and props.get("mesh") is Mesh and out.meshes.size() < MAX_MESHES:
			var mesh: Mesh = props.mesh
			var skeleton: Dictionary = skeletons.get(_resolve(path, props.get("skeleton", NodePath(".."))), {}) if _is_skinned(mesh) else {}
			var blend_weights := _blend_weights(mesh, props)
			if not skeleton.is_empty():
				# drawn in the pose its skeleton stores (the Godot editor's view before any animation
				# plays), in the skeleton's space: the mesh node's own transform does not move it
				mesh = _posed(mesh, props.get("skin") as Skin, skeleton.props, blend_weights, out)
				at = skeleton.at
			elif not blend_weights.is_empty():
				mesh = _blended(mesh as ArrayMesh, blend_weights, out)
			out.meshes.append({"mesh": _with_overrides(mesh, props), "material": props.get("material_override") as Material, "transform": at})
		elif ClassDB.is_parent_class(type, "GPUParticles3D") and out.particles.size() < MAX_PARTICLES:
			var settings := {}
			for key: String in props:
				if not key in SKIPPED_PROPERTIES and not key.begins_with("metadata/"):
					settings[key] = props[key]
			out.particles.append({"properties": settings, "transform": at})
	return walked


static func _props(state: SceneState, i: int) -> Dictionary:
	var props := {}
	for p in state.get_node_property_count(i):
		props[str(state.get_node_property_name(i, p))] = state.get_node_property_value(i, p)
	return props


## A path of an instanced scene ("./Pivot") as the path in the scene instancing it at `at` ("./Model/Pivot").
static func _outer_path(at: String, inner: String) -> String:
	if at == ".":
		return inner
	return at if inner == "." else at + inner.substr(1)


## `relative` (a NodePath such as "..") from the node at `path`, as a scene path ("./Skeleton3D").
static func _resolve(path: String, relative: Variant) -> String:
	var parts := Array(path.split("/"))
	for part: String in str(relative).split("/", false):
		if part == "..":
			if parts.size() > 1:
				parts.pop_back()
		elif part != ".":
			parts.append(part)
	return "/".join(parts)


static func _is_skinned(mesh: Mesh) -> bool:
	if not mesh is ArrayMesh:
		return false  # a primitive mesh has no bones
	for s in mesh.get_surface_count():
		if (mesh as ArrayMesh).surface_get_format(s) & Mesh.ARRAY_FORMAT_BONES:
			return true
	return false


## Non-zero saved blend shape weights on a MeshInstance3D ("blend_shapes/<name>"), as
## [{"index": int, "weight": float}]. Empty when the mesh has no blend shapes or all weights are 0.
static func _blend_weights(mesh: Mesh, props: Dictionary) -> Array[Dictionary]:
	var active: Array[Dictionary] = []
	if not mesh is ArrayMesh:
		return active
	var array_mesh := mesh as ArrayMesh
	for b in array_mesh.get_blend_shape_count():
		var value: Variant = props.get("blend_shapes/" + str(array_mesh.get_blend_shape_name(b)))
		if value is float or value is int:
			var weight := float(value)
			if not is_zero_approx(weight):
				active.append({"index": b, "weight": weight})
	return active


## Applies saved blend shape weights to one surface's arrays in place (positions, and normals /
## tangents when present). Supports both BLEND_SHAPE_MODE_RELATIVE (arrays store deltas) and
## BLEND_SHAPE_MODE_NORMALIZED (arrays store target values).
static func _apply_blend_shapes_to_arrays(arrays: Array, blend_arrays: Array, blend_weights: Array[Dictionary], normalized: bool, include_tangents: bool) -> void:
	if blend_arrays.is_empty() or blend_weights.is_empty():
		return
	if arrays.size() <= Mesh.ARRAY_VERTEX or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
		return
	var base_vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var vertex_count := base_vertices.size()
	if vertex_count == 0:
		return
	var base_normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL] if arrays.size() > Mesh.ARRAY_NORMAL and arrays[Mesh.ARRAY_NORMAL] is PackedVector3Array else PackedVector3Array()
	var has_normals := base_normals.size() == vertex_count
	var base_tangents: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT] if include_tangents and arrays.size() > Mesh.ARRAY_TANGENT and arrays[Mesh.ARRAY_TANGENT] is PackedFloat32Array else PackedFloat32Array()
	var has_tangents := base_tangents.size() == vertex_count * 4
	var vertex_shapes: Array[Dictionary] = []
	var normal_shapes: Array[Dictionary] = []
	var tangent_shapes: Array[Dictionary] = []
	for entry: Dictionary in blend_weights:
		var idx: int = entry.index
		if idx < 0 or idx >= blend_arrays.size() or not (blend_arrays[idx] is Array):
			continue
		var shape: Array = blend_arrays[idx]
		var w: float = entry.weight
		if shape.size() > Mesh.ARRAY_VERTEX and shape[Mesh.ARRAY_VERTEX] is PackedVector3Array and (shape[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == vertex_count:
			vertex_shapes.append({"data": shape[Mesh.ARRAY_VERTEX], "weight": w})
		if has_normals and shape.size() > Mesh.ARRAY_NORMAL and shape[Mesh.ARRAY_NORMAL] is PackedVector3Array and (shape[Mesh.ARRAY_NORMAL] as PackedVector3Array).size() == vertex_count:
			normal_shapes.append({"data": shape[Mesh.ARRAY_NORMAL], "weight": w})
		if has_tangents and shape.size() > Mesh.ARRAY_TANGENT and shape[Mesh.ARRAY_TANGENT] is PackedFloat32Array and (shape[Mesh.ARRAY_TANGENT] as PackedFloat32Array).size() == vertex_count * 4:
			tangent_shapes.append({"data": shape[Mesh.ARRAY_TANGENT], "weight": w})
	if not vertex_shapes.is_empty():
		var vertices := base_vertices.duplicate()
		for entry: Dictionary in vertex_shapes:
			var shape_vertices: PackedVector3Array = entry.data
			var w: float = entry.weight
			if normalized:
				for v in vertex_count:
					vertices[v] += (shape_vertices[v] - base_vertices[v]) * w
			else:
				for v in vertex_count:
					vertices[v] += shape_vertices[v] * w
		arrays[Mesh.ARRAY_VERTEX] = vertices
	if not normal_shapes.is_empty():
		var normals := base_normals.duplicate()
		for entry: Dictionary in normal_shapes:
			var shape_normals: PackedVector3Array = entry.data
			var w: float = entry.weight
			if normalized:
				for v in vertex_count:
					normals[v] += (shape_normals[v] - base_normals[v]) * w
			else:
				for v in vertex_count:
					normals[v] += shape_normals[v] * w
		for v in vertex_count:
			var n := normals[v]
			normals[v] = n.normalized() if n.length_squared() > 1e-12 else base_normals[v]
		arrays[Mesh.ARRAY_NORMAL] = normals
	if not tangent_shapes.is_empty():
		var tangents := base_tangents.duplicate()
		for entry: Dictionary in tangent_shapes:
			var shape_tangents: PackedFloat32Array = entry.data
			var w: float = entry.weight
			if normalized:
				for v in vertex_count:
					var i := v * 4
					tangents[i] += (shape_tangents[i] - base_tangents[i]) * w
					tangents[i + 1] += (shape_tangents[i + 1] - base_tangents[i + 1]) * w
					tangents[i + 2] += (shape_tangents[i + 2] - base_tangents[i + 2]) * w
			else:
				for v in vertex_count:
					var i := v * 4
					tangents[i] += shape_tangents[i] * w
					tangents[i + 1] += shape_tangents[i + 1] * w
					tangents[i + 2] += shape_tangents[i + 2] * w
		for v in vertex_count:
			var i := v * 4
			var t := Vector3(tangents[i], tangents[i + 1], tangents[i + 2])
			if t.length_squared() > 1e-12:
				t = t.normalized()
				tangents[i] = t.x
				tangents[i + 1] = t.y
				tangents[i + 2] = t.z
			else:
				tangents[i] = base_tangents[i]
				tangents[i + 1] = base_tangents[i + 1]
				tangents[i + 2] = base_tangents[i + 2]
			tangents[i + 3] = base_tangents[i + 3]
		arrays[Mesh.ARRAY_TANGENT] = tangents


## An ArrayMesh with a MeshInstance3D's saved blend shape weights baked on the CPU: a plain mesh
## without blend shapes, its materials kept. Past MAX_POSED_VERTICES in a scene the vertices stay
## as stored.
static func _blended(mesh: ArrayMesh, blend_weights: Array[Dictionary], out: Dictionary) -> Mesh:
	var normalized := mesh.blend_shape_mode == Mesh.BLEND_SHAPE_MODE_NORMALIZED
	var bake_through := 0
	for s in mesh.get_surface_count():
		if mesh.surface_get_format(s) & Mesh.ARRAY_FLAG_USE_2D_VERTICES:
			continue
		var vertex_count := mesh.surface_get_array_len(s)
		out["posed_vertices"] = int(out.get("posed_vertices", 0)) + vertex_count
		if vertex_count > 0 and int(out.posed_vertices) <= MAX_POSED_VERTICES:
			bake_through = s + 1
	if bake_through == 0:
		return mesh
	var copy := ArrayMesh.new()
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		if s < bake_through:
			_apply_blend_shapes_to_arrays(arrays, mesh.surface_get_blend_shape_arrays(s), blend_weights, normalized, true)
		arrays[Mesh.ARRAY_BONES] = null
		arrays[Mesh.ARRAY_WEIGHTS] = null
		copy.add_surface_from_arrays(mesh.surface_get_primitive_type(s), arrays, [], {}, _custom_formats(mesh, s))
		copy.surface_set_material(s, mesh.surface_get_material(s))
	return copy


## A skinned mesh moved on the CPU into the pose its skeleton stores (`skeleton`: the Skeleton3D
## node's stored properties, "bones/<i>/…"), with any saved blend shape weights applied before
## skinning: a plain mesh in the skeleton's space, without bones, its materials kept. Its bind
## poses come from `skin`, or, without one, from the bones' rests (as Godot does). Past
## MAX_POSED_VERTICES in a scene the vertices stay as stored (the bind pose).
static func _posed(mesh: Mesh, skin: Skin, skeleton: Dictionary, blend_weights: Array[Dictionary], out: Dictionary) -> Mesh:
	var bones := _bones(skeleton)
	var matrices: Array[Transform3D] = []
	if skin == null:
		for b in (bones.pose as Array).size():
			matrices.append((bones.pose[b] as Transform3D) * (bones.rest[b] as Transform3D).affine_inverse())
	else:
		for b in skin.get_bind_count():
			var bone := skin.get_bind_bone(b)
			if bone < 0:
				bone = bones.names.get(str(skin.get_bind_name(b)), -1)
			matrices.append((bones.pose[bone] as Transform3D) * skin.get_bind_pose(b) if bone >= 0 and bone < (bones.pose as Array).size() else Transform3D.IDENTITY)
	var normalized := mesh is ArrayMesh and (mesh as ArrayMesh).blend_shape_mode == Mesh.BLEND_SHAPE_MODE_NORMALIZED
	var copy := ArrayMesh.new()
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var base_vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
		var vertex_count := (base_vertices as PackedVector3Array).size() if base_vertices is PackedVector3Array else 0
		out["posed_vertices"] = int(out.get("posed_vertices", 0)) + vertex_count
		var within_budget := int(out.posed_vertices) <= MAX_POSED_VERTICES
		if within_budget and not blend_weights.is_empty() and mesh is ArrayMesh:
			_apply_blend_shapes_to_arrays(arrays, (mesh as ArrayMesh).surface_get_blend_shape_arrays(s), blend_weights, normalized, false)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX] if arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array else PackedVector3Array()
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL] if arrays[Mesh.ARRAY_NORMAL] is PackedVector3Array else PackedVector3Array()
		var indices: Variant = arrays[Mesh.ARRAY_BONES]
		var weights: Variant = arrays[Mesh.ARRAY_WEIGHTS]
		if within_budget and indices is PackedInt32Array and weights is PackedFloat32Array and not vertices.is_empty() \
				and (indices as PackedInt32Array).size() == (weights as PackedFloat32Array).size() \
				and (indices as PackedInt32Array).size() % vertices.size() == 0:
			var per: int = (indices as PackedInt32Array).size() / vertices.size()
			var lit := normals.size() == vertices.size()
			for v in vertices.size():
				var point := Vector3.ZERO
				var normal := Vector3.ZERO
				var total := 0.0
				for k in per:
					var w: float = weights[v * per + k]
					var index: int = indices[v * per + k]
					if w <= 0.0 or index < 0 or index >= matrices.size():
						continue
					point += (matrices[index] * vertices[v]) * w
					if lit:
						normal += (matrices[index].basis * normals[v]) * w
					total += w
				if total > 0.0:
					vertices[v] = point / total
					if lit:
						normals[v] = normal.normalized()
			arrays[Mesh.ARRAY_VERTEX] = vertices
			if lit:
				arrays[Mesh.ARRAY_NORMAL] = normals
		for drop: int in [Mesh.ARRAY_BONES, Mesh.ARRAY_WEIGHTS, Mesh.ARRAY_TANGENT]:
			arrays[drop] = null
		copy.add_surface_from_arrays(mesh.surface_get_primitive_type(s), arrays, [], {}, _custom_formats(mesh, s))
		copy.surface_set_material(s, mesh.surface_get_material(s))
	return copy


## A Skeleton3D's bones from its stored properties: {"pose": [Transform3D] (skeleton space, the
## stored pose; the rests when it shows only rests), "rest": [Transform3D] (skeleton space),
## "names": {name: index}}.
static func _bones(props: Dictionary) -> Dictionary:
	var count := 0
	while props.has("bones/%d/name" % count):
		count += 1
	var rest_only: bool = props.get("show_rest_only", false) == true
	var local_rest: Array[Transform3D] = []
	var local_pose: Array[Transform3D] = []
	var parents: Array[int] = []
	var names := {}
	for b in count:
		var key := "bones/%d/" % b
		var rest: Transform3D = props.get(key + "rest") if props.get(key + "rest") is Transform3D else Transform3D.IDENTITY
		var pose := rest
		if not rest_only and props.get(key + "enabled", true) != false:
			var position: Vector3 = props.get(key + "position") if props.get(key + "position") is Vector3 else rest.origin
			var rotation: Quaternion = props.get(key + "rotation") if props.get(key + "rotation") is Quaternion else rest.basis.get_rotation_quaternion()
			var scale: Vector3 = props.get(key + "scale") if props.get(key + "scale") is Vector3 else rest.basis.get_scale()
			pose = Transform3D(Basis(rotation) * Basis.from_scale(scale), position)
		local_rest.append(rest)
		local_pose.append(pose)
		var parent: int = props.get(key + "parent") if props.get(key + "parent") is int else -1
		parents.append(parent if parent < count and parent != b else -1)
		names[str(props.get(key + "name"))] = b
	var bones := {"pose": [], "rest": [], "names": names}
	(bones.pose as Array).resize(count)
	(bones.rest as Array).resize(count)
	for b in count:
		_bone_global(b, parents, local_pose, local_rest, bones, 0)
	return bones


## Bone `b`'s pose and rest in the skeleton's space (its parents first; a loop counts as no parent).
static func _bone_global(b: int, parents: Array[int], local_pose: Array[Transform3D], local_rest: Array[Transform3D], bones: Dictionary, depth: int) -> void:
	if bones.pose[b] != null:
		return
	var parent := parents[b]
	if parent < 0 or depth > parents.size():
		bones.pose[b] = local_pose[b]
		bones.rest[b] = local_rest[b]
		return
	_bone_global(parent, parents, local_pose, local_rest, bones, depth + 1)
	bones.pose[b] = (bones.pose[parent] as Transform3D) * local_pose[b]
	bones.rest[b] = (bones.rest[parent] as Transform3D) * local_rest[b]


static func _root_transform(state: SceneState) -> Transform3D:
	if state == null or state.get_node_count() == 0:
		return Transform3D.IDENTITY
	for p in state.get_node_property_count(0):
		if state.get_node_property_name(0, p) == &"transform" and state.get_node_property_value(0, p) is Transform3D:
			return state.get_node_property_value(0, p)
	return Transform3D.IDENTITY


## The mesh with a MeshInstance3D's surface material overrides applied (a copy only when it has some).
static func _with_overrides(mesh: Mesh, props: Dictionary) -> Mesh:
	var overrides := {}
	for key: String in props:
		if key.begins_with("surface_material_override/") and props[key] is Material:
			overrides[int(key.get_slice("/", 1))] = props[key]
	if overrides.is_empty():
		return mesh
	var copy := ArrayMesh.new()
	for s in mesh.get_surface_count():
		var flags := _custom_formats(mesh, s)
		if mesh is ArrayMesh:
			flags |= mesh.surface_get_format(s) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS
		copy.add_surface_from_arrays(mesh.surface_get_primitive_type(s), mesh.surface_get_arrays(s), [], {}, flags)
		copy.surface_set_material(s, overrides.get(s, mesh.surface_get_material(s)))
	return copy


## The array slots carry the bytes/floats, while the format carries how to interpret them.
static func _custom_formats(mesh: Mesh, surface: int) -> int:
	if not mesh is ArrayMesh:
		return 0
	var mask := 0
	for shift: int in [Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT, Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT, Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT, Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT]:
		mask |= Mesh.ARRAY_FORMAT_CUSTOM_MASK << shift
	return mesh.surface_get_format(surface) & mask


## A section header line ("[ext_resource type=… path=… id=…]") as {"kind", "type", "path", "id"}; {} otherwise.
static func _section(line: String) -> Dictionary:
	if not line.begins_with("[") or not line.strip_edges().ends_with("]"):
		return {}
	var kind := line.substr(1).get_slice(" ", 0).trim_suffix("]")
	return {"kind": kind, "type": _attribute(line, "type"), "path": _attribute(line, "path"), "id": _attribute(line, "id")}


## The value of `name="…"` or `name=Thing("…")` in a header line ("" when absent).
static func _attribute(line: String, name: String) -> String:
	var regex := RegEx.create_from_string("\\s%s=(\"[^\"]*\"|[A-Za-z]+\\(\"[^\"]*\"\\))" % name)
	var found := regex.search(line)
	if found == null:
		return ""
	var value := found.get_string(1)
	return value.substr(1, value.length() - 2) if value.begins_with("\"") else value


static func _without_attribute(line: String, name: String) -> String:
	var regex := RegEx.create_from_string("\\s%s=(\"[^\"]*\"|[A-Za-z]+\\(\"[^\"]*\"\\))" % name)
	return regex.sub(line, "")


## "ExtResource(\"3\")" -> "3".
static func _reference(value: String) -> String:
	return value.get_slice("\"", 1) if value.contains("(\"") else ""


static func _names_dropped(line: String, dropped: Dictionary) -> bool:
	if dropped.is_empty() or not line.contains("Resource(\""):
		return false
	for id: String in dropped:
		if line.contains("Resource(\"%s\")" % id):
			return true
	return false
