@tool
extends EditorScenePostImportPlugin
## Lightmap hints of a Leveldot world.glb: the level editor writes each static mesh's
## lightmap UV2 (TEXCOORD_1, kept by Godot's default "Light Baking: Static" import) and its atlas
## size as the node extras `leveldot_lightmap_size` [width, height]. glTF has no field for the size,
## so this plugin gives it to the imported mesh as lightmap_size_hint, which LightmapGI bakes at.
## Only meshes that carry a Leveldot object id are touched; any other scene imports unchanged.

## The object id key of the exports; no export from before it carries a lightmap size.
const ID_KEY := "leveldot_object_id"
const SIZE_KEY := "leveldot_lightmap_size"
const MIN_SIZE := 4
const MAX_SIZE := 4096


func _pre_process(scene: Node) -> void:
	apply(scene)


## Sets the lightmap_size_hint of every Leveldot mesh under `scene` that carries a size;
## returns how many it set.
static func apply(scene: Node) -> int:
	var count := 0
	var stack: Array[Node] = [scene]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if not node is ImporterMeshInstance3D:
			continue
		var mesh := (node as ImporterMeshInstance3D).mesh
		var size := hint_of(node)
		if mesh != null and size != Vector2i.ZERO:
			mesh.set_lightmap_size_hint(size)
			count += 1
	return count


## The lightmap size the extras of `node` ask for, clamped to [MIN_SIZE, MAX_SIZE]; ZERO when the
## node is not a Leveldot mesh or carries no valid size.
static func hint_of(node: Node) -> Vector2i:
	if not node.has_meta("extras"):
		return Vector2i.ZERO
	var extras: Variant = node.get_meta("extras")
	if not extras is Dictionary or not (extras as Dictionary).has(ID_KEY):
		return Vector2i.ZERO
	var size: Variant = (extras as Dictionary).get(SIZE_KEY)
	if not size is Array or (size as Array).size() != 2:
		return Vector2i.ZERO
	var out := Vector2i.ZERO
	for k in 2:
		var value: Variant = size[k]
		if not (value is int or value is float) or not is_finite(float(value)) or float(value) <= 0.0:
			return Vector2i.ZERO
		out[k] = clampi(int(round(float(value))), MIN_SIZE, MAX_SIZE)
	return out
