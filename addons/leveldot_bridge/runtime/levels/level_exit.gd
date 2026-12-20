extends "../leveldot_entity.gd"
## A box that takes the player to another level. Put it in a doorway, scale it (R) to fill the
## opening and choose where it leads. The other level needs a Player Start to arrive at.
# Leaves through LeveldotLevels.go_to. The box is the entity's scale times SIZE, standing on the
# entity's position, as the level editor draws it.

const LEVELDOT_CATEGORY := "Level"
const Levels := preload("leveldot_levels.gd")
## The box of an unscaled exit (the level editor's BuiltinLevelFlow.EXIT_SIZE).
const SIZE := Vector3(1.6, 2.2, 0.6)
const LEVELDOT_EDITOR_SIZE := SIZE

## The player is leaving through this exit (just before the level changes).
signal used

## Where it leads: {"level_id", "level_name", "start_id", "start_name"}, or null. Chosen in the
## level editor; not an @export because a level reference is not a type @export can have.
var destination: Variant = null
## The player walking into the box uses the exit. Off: only the level's logic uses it (it performs go).
@export var on_touch := true
## Off: the exit is closed when the level starts, until the level's logic makes it perform enable. A closed exit ignores a player walking in; go still works.
@export var enabled := true
var area: Area3D
var _waiting := {}  # players who were inside when the level started: instance id -> true
var _warned := false


## The level hands the saved settings here instead of assigning them itself, because `destination`
## is not an @export. Only that one value is handled here; apply_exports gives every other saved
## value to the @export of the same name, so a setting you add to a copy of this script works.
func apply_properties(values: Dictionary) -> void:
	var settings := values.duplicate()
	settings.erase("destination")
	apply_exports(settings)
	destination = values.get("destination")


func _ready() -> void:
	# The entity's scale sizes the box; the area itself stays unscaled, as physics wants it.
	var placed := global_transform
	var size := SIZE * placed.basis.get_scale().abs()
	area = Area3D.new()
	area.name = "Area"
	area.top_level = true
	area.collision_layer = 0
	area.collision_mask = 0xFFFFFFFF  # whatever layer the game keeps its player on
	area.monitorable = false
	var box := BoxShape3D.new()
	box.size = size
	var shape := CollisionShape3D.new()
	shape.name = "Shape"
	shape.shape = box
	shape.position = Vector3(0.0, size.y * 0.5, 0.0)
	area.add_child(shape)
	add_child(area)
	area.global_transform = _unscaled_transform(placed)
	set_notify_transform(true)  # the box follows the entity (a moving group, game code)
	area.body_entered.connect(_on_body_entered)
	area.body_exited.connect(func(body: Node3D) -> void: _waiting.erase(body.get_instance_id()))


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED and area != null and is_inside_tree():
		var target := _unscaled_transform(global_transform)
		if not area.global_transform.is_equal_approx(target):
			area.global_transform = target


## The entity's placement without its scale; a mirrored one gets its x axis flipped back, as physics needs a proper basis.
static func _unscaled_transform(placed: Transform3D) -> Transform3D:
	var basis := placed.basis.orthonormalized()
	if basis.determinant() < 0.0:
		basis.x = -basis.x
	return Transform3D(basis, placed.origin)


func _on_body_entered(body: Node3D) -> void:
	if not body.is_in_group(Levels.PLAYER_GROUP):
		return
	if Levels.seconds_since_start() < Levels.ARRIVAL_GRACE_SECONDS:
		_waiting[body.get_instance_id()] = true  # arrived inside the box: they must walk out first
		return
	if on_touch and enabled:
		go()


## Leaves for the destination now, wherever the player is, also while the exit is closed or on_touch
## is off. Refused (false) without a destination or while a level change is already under way.
func go() -> bool:
	if not destination is Dictionary:
		if not _warned:
			_warned = true
			push_warning("Leveldot: the Level Exit \"%s\" leads nowhere. Choose its destination in the level editor." % _name())
		return false
	if Levels.is_changing():
		return false
	# used is announced only when the change is accepted (an exit to a level the game does
	# not have must not trigger the "leaving" reactions), and still before a game's own
	# handler or the leaving signal can tear the world down.
	return Levels.go_to(self, destination, used.emit)


## Opens the exit; a player standing in it is taken at once.
func enable() -> void:
	enabled = true
	if on_touch and area != null:
		for body in area.get_overlapping_bodies():
			if body.is_in_group(Levels.PLAYER_GROUP) and not _waiting.has(body.get_instance_id()):
				go()
				break


## Closes the exit: walking into it does nothing.
func disable() -> void:
	enabled = false


func _name() -> String:
	var index := get_world_index()
	return str(index.call("entity_name", get_entity_id())) if index != null and index.has_method("entity_name") else str(name)
