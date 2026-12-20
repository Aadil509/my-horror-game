extends "../leveldot_entity.gd"
## A named point with a -Z direction arrow (a Marker3D): a teleport destination, patrol waypoint,
## camera target or custom spawn point your game code finds by its tag.

const LEVELDOT_CATEGORY := "Level"
const LEVELDOT_EDITOR_SIZE := Vector3(0.5, 0.5, 0.5)

## An example setting: plain data your game code reads from the entity (nothing looks markers up by it).
@export var tag := ""

var marker: Marker3D


func _ready() -> void:
	marker = Marker3D.new()
	add_child(marker)
