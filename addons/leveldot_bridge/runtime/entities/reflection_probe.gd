extends "../leveldot_entity.gd"
## A local reflection volume (Godot ReflectionProbe) for glossy surfaces, standing on its base, as
## big as the entity's scale times its 4 x 3 x 4 m box. Scale it to cover a room.

const LEVELDOT_CATEGORY := "Volumes"
const LEVELDOT_EDITOR_SIZE := Vector3(4.0, 3.0, 4.0)

## Off: disabled at level start until enable.
@export var enabled := true:
	set(value):
		enabled = value
		_sync()
## Reflection brightness multiplier.
@export_range(0.0, 4.0, 0.01) var intensity := 1.0
## Projects reflections onto the probe box for accurate indoor parallax.
@export var box_projection := true
## On: ignores outdoor sky lighting inside the probe.
@export var interior := false
## On: captures shadows in the reflection cubemap.
@export var enable_shadows := false

var probe: ReflectionProbe


## Enables the reflection probe.
func enable() -> void:
	enabled = true


## Disables the reflection probe.
func disable() -> void:
	enabled = false


func _ready() -> void:
	var placed := global_transform if is_inside_tree() else transform
	var size := (LEVELDOT_EDITOR_SIZE * placed.basis.get_scale().abs()).max(Vector3.ONE * 0.05)
	probe = ReflectionProbe.new()
	probe.name = "ReflectionProbe"
	probe.top_level = true
	probe.size = size
	add_child(probe)
	var basis := placed.basis.orthonormalized()
	var target := Transform3D(basis, placed.origin + basis * Vector3(0.0, size.y * 0.5, 0.0))
	if is_inside_tree():
		probe.global_transform = target
	else:
		probe.transform = target
	_sync()


func _sync() -> void:
	if probe == null:
		return
	probe.intensity = clampf(intensity, 0.0, 4.0) if is_finite(intensity) else 1.0
	probe.box_projection = box_projection
	probe.interior = interior
	probe.enable_shadows = enable_shadows
	probe.visible = enabled
