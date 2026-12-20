@tool
extends RefCounted
## Structural object groups and collections in the generated scene (export 3.5; a collection is a
## static Node3D at the level's origin named after the user's folder, "kind": "collection"). world.glb already nests
## each group's meshes under a Node3D at the group's pivot (Leveldot_<name>__<id8>, glTF extras
## `leveldot_group_id`). Here the bridge makes that node the ONE parent of everything in the group:
## - the group's entities (hosts, props, decals) move from Leveldot_Entities under it;
## - for a "moving" group (or one inside a moving group) the colliders of its members move from
##   Leveldot_Collision under it as AnimatableBody3D (kinematic), so a CharacterBody3D standing
##   on it is carried; a "static" group's colliders stay baked in Leveldot_Collision (navigation mesh,
##   one binary scene), which is what a group that never moves wants.
## Game code finds a group by its id: LeveldotIndex.get_group(id) (never by the node name).
## Physics Bodies are not grouped (the export leaves them outside, they are simulated on their own).

const EXTRAS_KEY := "leveldot_group_id"


## Object IDs whose group (or an ancestor) has motion "moving".
static func moving_object_ids(level: Dictionary) -> Dictionary:
	var out := {}
	for rec: Variant in level.get("groups", []):
		if rec is Dictionary and str(rec.get("motion", "static")) == "moving":
			for oid: Variant in rec.get("object_ids", []):
				out[str(oid)] = true
	return out


## id -> group Node3D inside `geometry` (the world.glb instance). Errors (X402) when a group of
## level.json is missing, appears twice or sits elsewhere than its pivot.
static func map_groups(geometry: Node, level: Dictionary, errors: PackedStringArray) -> Dictionary:
	var records: Array = level.get("groups", [])
	if records.is_empty():
		return {}
	var by_id := {}
	var stack: Array[Node] = [geometry]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n.has_meta("extras") and n.get_meta("extras") is Dictionary and n.get_meta("extras").has(EXTRAS_KEY):
			var id := str(n.get_meta("extras")[EXTRAS_KEY])
			if by_id.has(id):
				errors.append("X402 Group %s appears more than once in the GLB. Export the level again from Leveldot Editor, then Refresh Level." % id)
			by_id[id] = n
		stack.append_array(n.get_children())
	var out := {}
	for rec: Dictionary in records:
		var node: Node = by_id.get(rec.id)
		if node == null:
			node = geometry.find_child(str(rec.glb_node), true, false)
		if not node is Node3D:
			errors.append("X402 Group %s (%s) needs a node named %s in the imported world.glb. Export the level again from Leveldot Editor, then Refresh Level." % [rec.name, rec.id, rec.glb_node])
			continue
		var expected := record_transform(rec)
		var actual := relative_transform(geometry, node as Node3D)
		if geometry is Node3D:
			actual = (geometry as Node3D).transform * actual
		if actual.origin.distance_to(expected.origin) > 0.001 or actual.basis.x.distance_to(expected.basis.x) > 0.001 \
				or actual.basis.y.distance_to(expected.basis.y) > 0.001 or actual.basis.z.distance_to(expected.basis.z) > 0.001:
			errors.append("X402 Group %s transform differs between level.json and imported world.glb. Export the level again, then Refresh Level." % rec.id)
		out[rec.id] = node
	return out


## Moves the grouped entities (and a moving group's colliders) under their group's node.
## `colliders` is Leveldot_Collision, not yet in `root` (it sits at the root's origin when it is).
## Fills `objects` paths anew and returns the index records {id -> {path, name, parent_id,
## motion, object_ids, entity_ids}}.
static func attach(root: Node3D, geometry: Node, colliders: Node3D, objects: Dictionary, level: Dictionary, nodes: Dictionary, errors: PackedStringArray) -> Dictionary:
	var index := {}
	var records: Array = level.get("groups", [])
	if records.is_empty():
		return index
	var bodies := {}  # object id -> StaticBody3D in Leveldot_Collision
	for child in colliders.get_children():
		if child is StaticBody3D and child.has_meta("leveldot_object_id"):
			bodies[str(child.get_meta("leveldot_object_id"))] = child
	root.set_editable_instance(geometry, true)  # children added inside the world.glb instance are saved
	for rec: Dictionary in records:
		var node: Node3D = nodes.get(rec.id)
		if node == null:
			continue
		var group_world := relative_transform(root, node)
		for eid: Variant in rec.get("entity_ids", []):
			var item: Dictionary = objects.get(str(eid), {})
			var entity := root.get_node_or_null(item.get("path", NodePath(""))) as Node3D if not item.is_empty() else null
			if entity == null:
				errors.append("X402 Group %s lists entity %s, which the level does not build. Export the level again, then Refresh Level." % [rec.id, eid])
				return index
			var world := relative_transform(root, entity)
			_reparent(entity, node, root)
			entity.transform = group_world.affine_inverse() * world
			item["path"] = root.get_path_to(entity)
		if rec.get("motion") == "moving":
			var members: Array = []
			members.append_array(rec.get("object_ids", []))
			members.append_array(rec.get("entity_ids", []))
			for oid: Variant in members:
				var body: StaticBody3D = bodies.get(str(oid))
				if body == null:
					continue  # no collider (None) or a Physics Body
				var moving := _animatable(body, root)
				node.add_child(moving)
				_own(moving, root)
				moving.transform = group_world.affine_inverse() * body.transform  # Leveldot_Collision is at the origin
				body.free()
				var item: Dictionary = objects.get(str(oid), {})
				if not item.is_empty():
					item["collision_path"] = root.get_path_to(moving)
		index[rec.id] = {
			"path": root.get_path_to(node),
			"name": str(rec.name),
			"parent_id": str(rec.get("parent_id", "")),
			"motion": str(rec.get("motion", "static")),
			"kind": str(rec.get("kind", "group")),
			"object_ids": (rec.get("object_ids", []) as Array).duplicate(),
			"entity_ids": (rec.get("entity_ids", []) as Array).duplicate(),
		}
	return index


## An AnimatableBody3D in place of the static `body` (same name, metadata, layers and shapes;
## the static body is taken out of Leveldot_Collision and left empty for the caller to free).
static func _animatable(body: StaticBody3D, root: Node) -> AnimatableBody3D:
	var moving := AnimatableBody3D.new()
	moving.name = body.name
	# Off: "sync to physics" listens to the body's OWN local transform only, so a move of its
	# group (the parent) would never reach the physics server. Off, every global move is sent to
	# the server as a kinematic move, which gives the body the velocity riders take.
	moving.sync_to_physics = false
	moving.collision_layer = body.collision_layer
	moving.collision_mask = body.collision_mask
	moving.physics_material_override = body.physics_material_override
	for key in body.get_meta_list():
		moving.set_meta(key, body.get_meta(key))
	moving.editor_description = "Leveldot: collider of a moving group; it follows the group node (AnimatableBody3D). Rewritten on Refresh Level."
	for child in body.get_children():
		_unown(child)
		body.remove_child(child)
		moving.add_child(child)
	body.get_parent().remove_child(body)
	return moving


## Moves `node` under `parent`, keeping what `root` owns owned by it (an instanced model inside
## a prop keeps its own inner owners).
static func _reparent(node: Node, parent: Node, root: Node) -> void:
	var owners := {}
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		owners[n] = n.owner
		stack.append_array(n.get_children())
	node.get_parent().remove_child(node)
	parent.add_child(node)
	for n: Node in owners:
		var was: Node = owners[n]
		if was != null and n.owner != was:
			n.owner = was  # still an ancestor: `root` or an owner that moved along


static func _unown(node: Node) -> void:
	node.owner = null
	for child in node.get_children():
		_unown(child)


static func _own(node: Node, owner: Node) -> void:
	node.owner = owner
	for child in node.get_children():
		_own(child, owner)


static func relative_transform(root: Node, node: Node3D) -> Transform3D:
	var transform := Transform3D.IDENTITY
	var current: Node = node
	while current != null and current != root:
		if current is Node3D:
			transform = (current as Node3D).transform * transform
		current = current.get_parent()
	return transform


static func record_transform(rec: Dictionary) -> Transform3D:
	var t: Dictionary = rec.get("transform", {})
	var q: Array = t.get("rotation_quaternion", [0, 0, 0, 1])
	var p: Array = t.get("position", [0, 0, 0])
	return Transform3D(Basis(Quaternion(q[0], q[1], q[2], q[3]).normalized()), Vector3(p[0], p[1], p[2]))
