extends "../leveldot_entity.gd"
## A local volumetric fog box (Godot FogVolume with a FogMaterial) standing on its base, as big as
## the entity's scale times its 4 x 3 x 4 m box. Needs volumetric fog on the game's WorldEnvironment.

const LEVELDOT_CATEGORY := "Volumes"
const LEVELDOT_EDITOR_SIZE := Vector3(4.0, 3.0, 4.0)

## Off: hidden at level start until enable or toggle.
@export var enabled := true:
	set(value):
		enabled = value
		_sync()
## Fog scattering colour.
@export_color_no_alpha var albedo := Color(0.78, 0.84, 0.9)
## Self-lit fog glow colour.
@export_color_no_alpha var emission := Color(0.0, 0.0, 0.0)
## Fog thickness inside the box.
@export_range(0.0, 8.0, 0.01) var density := 0.4
## Softness of the fog boundary (0 = hard box, 1 = full fade).
@export_range(0.0, 1.0, 0.01) var edge_fade := 0.25

var volume: FogVolume
var fog_material: FogMaterial


## Shows the fog volume.
func enable() -> void:
	enabled = true


## Hides the fog volume.
func disable() -> void:
	enabled = false


## Switches between shown and hidden.
func toggle() -> void:
	enabled = not enabled


func _ready() -> void:
	var placed := global_transform if is_inside_tree() else transform
	var size := (LEVELDOT_EDITOR_SIZE * placed.basis.get_scale().abs()).max(Vector3.ONE * 0.05)
	volume = FogVolume.new()
	volume.name = "FogVolume"
	volume.top_level = true
	volume.shape = RenderingServer.FOG_VOLUME_SHAPE_BOX
	volume.size = size
	fog_material = FogMaterial.new()
	volume.material = fog_material
	add_child(volume)
	var basis := placed.basis.orthonormalized()
	var target := Transform3D(basis, placed.origin + basis * Vector3(0.0, size.y * 0.5, 0.0))
	if is_inside_tree():
		volume.global_transform = target
	else:
		volume.transform = target
	_sync()


func _sync() -> void:
	if fog_material != null:
		fog_material.albedo = Color(albedo, 1.0)
		fog_material.emission = Color(emission, 1.0)
		fog_material.density = _finite_clamp(density, 0.0, 8.0, 0.4)
		fog_material.edge_fade = _finite_clamp(edge_fade, 0.0, 1.0, 0.25)
	if volume != null:
		volume.visible = enabled


static func _finite_clamp(value: float, low: float, high: float, fallback: float) -> float:
	return clampf(value, low, high) if is_finite(value) else fallback
