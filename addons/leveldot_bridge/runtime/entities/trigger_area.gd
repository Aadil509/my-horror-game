extends "../leveldot_entity.gd"
## An invisible box (an Area3D) that announces when a matching physics body walks in and when the last
## one leaves. The box is the entity's scale times SIZE, standing on the entity's position, as the
## level editor draws it.

const LEVELDOT_CATEGORY := "Level"
const LEVELDOT_EDITOR_SIZE := Vector3(2.0, 2.0, 2.0)
## The box of an unscaled Trigger Area; the level editor draws the same size.
const SIZE := Vector3(2.0, 2.0, 2.0)

## The first matching body walked in (also when enable finds one already inside); more bodies arriving while one is inside do not announce again.
signal entered
## The last matching body left, but only after entered was announced for that visit and only while enabled. Bodies that arrived while it could not announce (disabled, one_shot spent, cooldown) end no visit.
signal exited

## Off: the area ignores bodies until it performs enable.
@export var enabled := true
## On: announces entered only once, then stays quiet until it performs reset.
@export var one_shot := false
## Real seconds (not scaled by Engine.time_scale, running on through a pause) to wait after announcing entered before it can announce again.
@export_range(0.0, 3600.0, 0.01) var cooldown := 0.0
## Only bodies in this Godot group count. Leave empty to react to any physics body.
@export var filter_group := "player"

var _area: Area3D
var _inside := {}  # matching body instance id -> true
var _fired := false
var _active := false
var _last_fire_usec := -1


## Turns the trigger on (announces entered at once if a matching body is already inside).
func enable() -> void:
	enabled = true
	if not _active and _can_fire():
		if _area != null:
			for body in _area.get_overlapping_bodies():
				if body is Node3D and _matches(body):
					_inside[body.get_instance_id()] = true
		if not _inside.is_empty():
			_fire_enter()


## Turns the trigger off: bodies entering do nothing.
func disable() -> void:
	enabled = false


## Clears the one_shot state and the cooldown so it can announce entered again.
func reset() -> void:
	_fired = false
	_last_fire_usec = -1


func _ready() -> void:
	cooldown = clampf(cooldown, 0.0, 3600.0) if is_finite(cooldown) else 0.0  # @export_range only guides the editor
	# The entity's scale sizes the box; the area itself stays unscaled, as physics wants it.
	var placed := global_transform if is_inside_tree() else transform
	var size := SIZE * placed.basis.get_scale().abs()
	size = Vector3(maxf(size.x, 0.05), maxf(size.y, 0.05), maxf(size.z, 0.05))
	_area = Area3D.new()
	_area.name = "Area"
	_area.top_level = true
	_area.collision_layer = 0
	_area.collision_mask = 0xFFFFFFFF
	_area.monitorable = false
	var box := BoxShape3D.new()
	box.size = size
	var shape := CollisionShape3D.new()
	shape.name = "Shape"
	shape.shape = box
	shape.position = Vector3(0.0, size.y * 0.5, 0.0)
	_area.add_child(shape)
	add_child(_area)
	var target := _unscaled_transform(placed)
	if is_inside_tree():
		_area.global_transform = target
	else:
		_area.transform = target
	set_notify_transform(true)
	_area.body_entered.connect(_on_body_entered)
	_area.body_exited.connect(_on_body_exited)


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		_sync_transform()


func _sync_transform() -> void:
	if _area == null or not is_inside_tree():
		return
	var target := _unscaled_transform(global_transform)
	if not _area.global_transform.is_equal_approx(target):
		_area.global_transform = target


static func _unscaled_transform(placed: Transform3D) -> Transform3D:
	var basis := placed.basis.orthonormalized()
	if basis.determinant() < 0.0:
		basis.x = -basis.x
	return Transform3D(basis, placed.origin)


func _matches(body: Node3D) -> bool:
	if body == null:
		return false
	return filter_group == "" or body.is_in_group(filter_group)


func _cooldown_ready() -> bool:
	if not is_finite(cooldown) or cooldown <= 0.0 or _last_fire_usec < 0:  # a cooldown set to NAN later counts as none
		return true
	return float(Time.get_ticks_usec() - _last_fire_usec) / 1000000.0 >= cooldown


func _can_fire() -> bool:
	return enabled and not (one_shot and _fired) and _cooldown_ready()


func _fire_enter() -> void:
	_fired = true
	_active = true
	_last_fire_usec = Time.get_ticks_usec()
	entered.emit()


func _on_body_entered(body: Node3D) -> void:
	if not _matches(body):
		return
	var id := body.get_instance_id()
	var was_empty := _inside.is_empty()
	_inside[id] = true
	if was_empty and _can_fire():
		_fire_enter()


func _on_body_exited(body: Node3D) -> void:
	if body == null:
		return
	var id := body.get_instance_id()
	if not _inside.has(id):
		return
	_inside.erase(id)
	if _inside.is_empty() and _active:
		_active = false
		if enabled:
			exited.emit()
