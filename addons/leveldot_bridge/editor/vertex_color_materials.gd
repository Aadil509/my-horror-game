@tool
extends RefCounted
## Painted vertex colours (Leveldot Editor's Vertex Color) and textured emission tints:
## - world.glb carries painted colours as glTF COLOR_0, and Godot's glTF import reads them
##   into the mesh but leaves "Vertex Color → Use as Albedo" off (4.7.1), so they would not
##   show. Each coloured surface gets its imported material with that turned on (linear colours).
## - Older Godot glTF importers (4.4 / 4.5) discard `emissiveFactor` when `emissiveTexture` is
##   present (leaving `emission = Color.BLACK` and `EMISSION_OP_ADD`). Node extras carry
##   `leveldot_emission_tints` ({surface_index: [r, g, b]}) so the bridge restores multiply + tint.
## One copy per (material, repair) is applied as a surface override. Untouched surfaces stay shared.

const EMISSION_TINTS_KEY := "leveldot_emission_tints"
const MESH_PROP_KEY := "leveldot_mesh_prop"


## Applies vertex-colour and textured-emission repairs to every MeshInstance3D under `geometry`
## (the world.glb instance or a prop's model instance). Returns how many surfaces it changed.
## `owner_root`: the scene root that saves the overrides (the instance is made editable there so
## they are kept); null to only change the nodes.
## `marked_only`: when true (props), only touches meshes written by Leveldot's Mark as Prop
## (`extras.leveldot_mesh_prop`), leaving user-imported models untouched.
static func apply(geometry: Node, owner_root: Node = null, marked_only := false) -> int:
	var made := {}  # [imported material, need_vc, tint_or_null] -> duplicated material
	var changed := 0
	var nodes: Array = [geometry]
	nodes.append_array(geometry.find_children("*", "MeshInstance3D", true, false))
	for node: Variant in nodes:
		if not node is MeshInstance3D or (node as MeshInstance3D).mesh == null:
			continue
		var mi := node as MeshInstance3D
		if marked_only and not _is_marked_prop(mi):
			continue
		var tints := _emission_tints(mi)
		for s in mi.mesh.get_surface_count():
			var base := mi.get_active_material(s) as BaseMaterial3D
			if base == null:
				continue
			var need_vc: bool = bool(mi.mesh.surface_get_format(s) & Mesh.ARRAY_FORMAT_COLOR) and not base.vertex_color_use_as_albedo
			var tint: Variant = tints.get(str(s))
			var need_emission: bool = tint is Color and base.emission_enabled and base.emission_texture != null and (
				base.emission_operator != BaseMaterial3D.EMISSION_OP_MULTIPLY or not _colors_close(base.emission, tint as Color))
			if not need_vc and not need_emission:
				continue
			var key := [base, need_vc, tint if need_emission else null]
			if not made.has(key):
				var copy := base.duplicate(false) as BaseMaterial3D
				if need_vc:
					copy.vertex_color_use_as_albedo = true
					copy.vertex_color_is_srgb = false
				if need_emission:
					copy.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
					copy.emission = tint as Color
				made[key] = copy
			if owner_root != null and changed == 0:
				owner_root.set_editable_instance(geometry, true)
			mi.set_surface_override_material(s, made[key])
			changed += 1
	return changed


static func _is_marked_prop(node: Node) -> bool:
	if not node.has_meta("extras"):
		return false
	var extras: Variant = node.get_meta("extras")
	return extras is Dictionary and (extras as Dictionary).get(MESH_PROP_KEY) == true


static func _emission_tints(node: Node) -> Dictionary:
	if not node.has_meta("extras"):
		return {}
	var extras: Variant = node.get_meta("extras")
	if not extras is Dictionary:
		return {}
	var raw: Variant = (extras as Dictionary).get(EMISSION_TINTS_KEY)
	if not raw is Dictionary:
		return {}
	var out := {}
	for key: Variant in raw:
		var value: Variant = (raw as Dictionary)[key]
		if value is Array and (value as Array).size() >= 3:
			var arr := value as Array
			if (arr[0] is float or arr[0] is int) and (arr[1] is float or arr[1] is int) and (arr[2] is float or arr[2] is int):
				out[str(key)] = Color(float(arr[0]), float(arr[1]), float(arr[2]), 1.0)
	return out


static func _colors_close(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) <= 0.002 and absf(a.g - b.g) <= 0.002 and absf(a.b - b.b) <= 0.002
