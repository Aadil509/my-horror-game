@tool
extends RefCounted
## Extracts script-free 3D mesh previews (.glb) and declarative particle previews (JSON)
## from game entity scenes for Leveldot Editor's 3D viewport.
## Uses entity_preview_model.gd (strips all scripts; never executes game code).

const PreviewModel := preload("entity_preview_model.gd")

const PREVIEW_SUBDIR := "entity_previews"
const PARTICLES_VERSION := 1
const MAX_EMITTERS := 4
const MAX_AMOUNT := 256
const MAX_GLB_BYTES := 16 * 1024 * 1024  # 16 MiB per entity preview


## Enriches `definitions` in place with optional `editor_visual.preview_model` (+ `preview_sha256`)
## and `editor_visual.particles` read from each entity's `runtime_scene`.
## When `write_files` is true and `output_dir` is non-empty, writes content-addressed immutable
## `<output_dir>/entity_previews/<sha16>.glb` files. Unreferenced ones are removed by prune_unused(),
## which the caller runs AFTER the types file is written (the level editor, reading the file at any
## moment, must not find it naming a preview that is already gone).
## `problems` (when given) gets one {"scene", "name", "kind", "reason"} per preview that could not be
## made or written; the type is then shown as its box.
static func attach_previews(definitions: Array, output_dir := "", write_files := false, problems: Array = []) -> void:
	var kept_files := {}
	for entry: Variant in definitions:
		if not entry is Dictionary:
			continue
		var scene_path := str(entry.get("runtime_scene", ""))
		if scene_path == "" or not FileAccess.file_exists(scene_path):
			continue
		var preview := PreviewModel.read(scene_path)
		var visual: Dictionary = entry.get("editor_visual", {"kind": "box", "size": [0.6, 0.6, 0.6]})
		if not preview.particles.is_empty():
			var pdata := extract_particles(preview.particles)
			if not (pdata.get("emitters", []) as Array).is_empty():
				visual["particles"] = pdata
		if not preview.meshes.is_empty():
			var glb_bytes := export_meshes_glb(preview.meshes)
			if glb_bytes.is_empty() or glb_bytes.size() > MAX_GLB_BYTES:
				problems.append({"scene": scene_path, "name": "preview", "kind": "preview", "reason": "the 3D preview could not be made" if glb_bytes.is_empty() else "the 3D preview is over 16 MiB"})
			else:
				var sha := _sha256_bytes(glb_bytes)
				var rel := "%s/%s.glb" % [PREVIEW_SUBDIR, sha.left(16)]
				var ok := true
				if write_files and output_dir != "":
					ok = _write_immutable(output_dir.path_join(rel), glb_bytes)
				if not ok:
					problems.append({"scene": scene_path, "name": "preview", "kind": "preview", "reason": "the 3D preview file could not be written"})
				if ok:
					visual["preview_model"] = rel
					visual["preview_sha256"] = sha
					kept_files[sha.left(16) + ".glb"] = true
		entry["editor_visual"] = visual


## Removes the preview files under `output_dir` that no definition names (after attach_previews).
static func prune_unused(definitions: Array, output_dir: String) -> void:
	var kept := {}
	for entry: Variant in definitions:
		if entry is Dictionary and entry.get("editor_visual") is Dictionary:
			var rel := str(entry.editor_visual.get("preview_model", ""))
			if rel != "":
				kept[rel.get_file()] = true
	_prune_unused(output_dir.path_join(PREVIEW_SUBDIR), kept)


## Builds a script-free GLB from PreviewModel.read().meshes in memory.
## Returns empty PackedByteArray on failure (caller falls back to box preview).
static func export_meshes_glb(meshes: Array) -> PackedByteArray:
	if meshes.is_empty():
		return PackedByteArray()
	var root := Node3D.new()
	root.name = "EntityPreview"
	var index := 0
	for item: Dictionary in meshes:
		var mesh: Mesh = item.get("mesh")
		if mesh == null:
			continue
		var mi := MeshInstance3D.new()
		mi.name = "Mesh_%d" % index
		mi.mesh = mesh
		if item.get("material") is Material:
			mi.material_override = item.material
		mi.transform = item.get("transform", Transform3D.IDENTITY)
		root.add_child(mi)
		index += 1
	if index == 0:
		root.free()
		return PackedByteArray()
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_scene(root, state)
	root.free()
	if err != OK:
		return PackedByteArray()
	var bytes := doc.generate_buffer(state)
	return bytes if bytes is PackedByteArray else PackedByteArray()


## Converts PreviewModel.read().particles into a versioned, allow-listed declarative JSON dict.
static func extract_particles(raw_particles: Array) -> Dictionary:
	var emitters := []
	for i in mini(raw_particles.size(), MAX_EMITTERS):
		var item: Dictionary = raw_particles[i]
		var props: Dictionary = item.get("properties", {})
		var xf: Transform3D = item.get("transform", Transform3D.IDENTITY)
		var emitter := {
			"amount": clampi(int(props.get("amount", 8)), 1, MAX_AMOUNT),
			"lifetime": _round(clampf(float(props.get("lifetime", 1.0)), 0.05, 30.0)),
			"explosiveness": _round(clampf(float(props.get("explosiveness", 0.0)), 0.0, 1.0)),
			"randomness": _round(clampf(float(props.get("randomness", 0.0)), 0.0, 1.0)),
			"preprocess": _round(clampf(float(props.get("preprocess", 0.0)), 0.0, 10.0)),
			"local_coords": bool(props.get("local_coords", false)),
			"position": _vec3(xf.origin),
		}
		var pm: Variant = props.get("process_material")
		if pm is ParticleProcessMaterial:
			emitter["process"] = _extract_process_material(pm as ParticleProcessMaterial)
		var mesh: Variant = props.get("draw_pass_1")
		if mesh is Mesh:
			var draw := _extract_draw_pass(mesh as Mesh, props.get("material_override"))
			if not draw.is_empty():
				emitter["draw"] = draw
		emitters.append(emitter)
	return {"v": PARTICLES_VERSION, "emitters": emitters}


static func _extract_process_material(pm: ParticleProcessMaterial) -> Dictionary:
	var out := {
		"direction": _vec3(pm.direction),
		"spread": _round(pm.spread),
		"gravity": _vec3(pm.gravity),
		"initial_velocity_min": _round(pm.initial_velocity_min),
		"initial_velocity_max": _round(pm.initial_velocity_max),
		"scale_min": _round(pm.scale_min),
		"scale_max": _round(pm.scale_max),
		"damping_min": _round(pm.damping_min),
		"damping_max": _round(pm.damping_max),
		"emission_shape": int(pm.emission_shape),
		"emission_sphere_radius": _round(pm.emission_sphere_radius),
		"emission_box_extents": _vec3(pm.emission_box_extents),
		"color": _color(pm.color),
	}
	if pm.color_ramp is GradientTexture1D and (pm.color_ramp as GradientTexture1D).gradient != null:
		var grad: Gradient = (pm.color_ramp as GradientTexture1D).gradient
		var stops := []
		for i in mini(grad.get_point_count(), 8):
			stops.append([_round(grad.get_offset(i)), _color(grad.get_color(i))])
		if not stops.is_empty():
			out["color_ramp"] = stops
	return out


static func _extract_draw_pass(mesh: Mesh, override_mat: Variant) -> Dictionary:
	var out := {}
	var mat: Variant = override_mat
	if mesh is QuadMesh:
		var q := mesh as QuadMesh
		out["mesh"] = "quad"
		out["size"] = [_round(q.size.x), _round(q.size.y)]
		if mat == null:
			mat = q.material
	elif mesh is SphereMesh:
		var s := mesh as SphereMesh
		out["mesh"] = "sphere"
		out["size"] = [_round(s.radius), _round(s.height)]
		if mat == null:
			mat = s.material
	elif mesh is BoxMesh:
		var b := mesh as BoxMesh
		out["mesh"] = "box"
		out["size"] = _vec3(b.size)
		if mat == null:
			mat = b.material
	else:
		out["mesh"] = "quad"
		out["size"] = [0.15, 0.15]
	if mat == null and mesh.get_surface_count() > 0:
		mat = mesh.surface_get_material(0)
	if mat is BaseMaterial3D:
		var m := mat as BaseMaterial3D
		out["albedo_color"] = _color(m.albedo_color)
		out["unshaded"] = m.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED
		out["billboard"] = m.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED
		out["vertex_color"] = m.vertex_color_use_as_albedo
		out["blend_mode"] = "add" if m.blend_mode == BaseMaterial3D.BLEND_MODE_ADD else "mix"
		if m.emission_enabled:
			out["emission"] = [_round(m.emission.r), _round(m.emission.g), _round(m.emission.b)]
			out["emission_energy"] = _round(m.emission_energy_multiplier)
	return out


static func _vec3(v: Vector3) -> Array:
	return [_round(v.x), _round(v.y), _round(v.z)]


static func _color(c: Color) -> Array:
	return [_round(clampf(c.r, 0.0, 1.0)), _round(clampf(c.g, 0.0, 1.0)), _round(clampf(c.b, 0.0, 1.0)), _round(clampf(c.a, 0.0, 1.0))]


static func _round(n: float) -> float:
	if not is_finite(n):
		return 0.0
	var r := snappedf(n, 0.0001)
	return 0.0 if is_zero_approx(r) else r


static func _sha256_bytes(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _write_immutable(res_path: String, bytes: PackedByteArray) -> bool:
	var abs_path := ProjectSettings.globalize_path(res_path) if res_path.begins_with("res://") else res_path
	if FileAccess.file_exists(abs_path):
		return true
	if DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir()) != OK:
		return false
	var tmp := abs_path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return false
	file.store_buffer(bytes)
	file.close()
	if DirAccess.rename_absolute(tmp, abs_path) != OK:
		DirAccess.remove_absolute(tmp)
		return false
	return true


static func _prune_unused(res_dir: String, kept: Dictionary) -> void:
	var abs_dir := ProjectSettings.globalize_path(res_dir) if res_dir.begins_with("res://") else res_dir
	var dir := DirAccess.open(abs_dir)
	if dir == null:
		return
	for file: String in dir.get_files():
		if file.get_extension() == "glb" and not kept.has(file):
			DirAccess.remove_absolute(abs_dir.path_join(file))
