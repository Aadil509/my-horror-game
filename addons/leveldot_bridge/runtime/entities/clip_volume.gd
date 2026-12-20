extends "../leveldot_entity.gd"
## An invisible box that blocks movement (a StaticBody3D), standing on the entity's position, as big
## as the entity's scale times its 2 x 2 x 2 m box. Cover ledges, boundaries or doorways with it.

const LEVELDOT_CATEGORY := "Volumes"
const LEVELDOT_EDITOR_SIZE := Vector3(2.0, 2.0, 2.0)

## Off: collision starts disabled until the level's logic makes it perform enable.
@export var enabled := true:
	set(value):
		enabled = value
		_sync()
## Godot physics collision layer number (1-32).
@export_range(1, 32) var collision_layer := 1

var body: StaticBody3D
var shape: CollisionShape3D


## Enables the invisible collider.
func enable() -> void:
	enabled = true


## Disables the invisible collider.
func disable() -> void:
	enabled = false


func _ready() -> void:
	var placed := global_transform if is_inside_tree() else transform
	var size := (LEVELDOT_EDITOR_SIZE * placed.basis.get_scale().abs()).max(Vector3.ONE * 0.05)
	if _in_moving_group():
		var moving := AnimatableBody3D.new()
		moving.sync_to_physics = false
		body = moving
	else:
		body = StaticBody3D.new()
	body.name = "ClipBody"
	body.top_level = true
	body.collision_mask = 0
	var box := BoxShape3D.new()
	box.size = size
	shape = CollisionShape3D.new()
	shape.name = "Shape"
	shape.shape = box
	shape.position = Vector3(0.0, size.y * 0.5, 0.0)
	body.add_child(shape)
	add_child(body)
	var target := _unscaled_transform(placed)
	if is_inside_tree():
		body.global_transform = target
	else:
		body.transform = target
	set_notify_transform(true)
	_sync()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_sync_transform()


func _sync_transform() -> void:
	if body == null or not is_inside_tree():
		return
	var target := _unscaled_transform(global_transform)
	if not body.global_transform.is_equal_approx(target):
		body.global_transform = target


static func _unscaled_transform(placed: Transform3D) -> Transform3D:
	var basis := placed.basis.orthonormalized()
	if basis.determinant() < 0.0:
		basis.x = -basis.x
	return Transform3D(basis, placed.origin)


func _in_moving_group() -> bool:
	var index := get_world_index()
	if index == null or not index.has_meta("leveldot_groups"):
		return false
	var records: Dictionary = index.get_meta("leveldot_groups", {})
	var nodes := {}
	for id: String in index.call("get_group_ids"):
		var group_node: Node3D = index.call("get_group", id)
		if group_node != null:
			nodes[group_node] = id
	var current := get_parent()
	while current != null:
		if nodes.has(current):
			var gid: String = nodes[current]
			var seen := {}
			while gid != "" and records.has(gid) and not seen.has(gid):
				seen[gid] = true
				if str(records[gid].get("motion", "static")) == "moving":
					return true
				gid = str(records[gid].get("parent_id", ""))
			return false
		current = current.get_parent()
	return false


func _sync() -> void:
	if body != null:
		body.collision_layer = 1 << (clampi(collision_layer, 1, 32) - 1)
	if shape != null:
		shape.disabled = not enabled
