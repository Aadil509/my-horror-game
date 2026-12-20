extends "../leveldot_entity.gd"
## A cone spotlight (SpotLight3D) pointing along -Z, centred in a 0.4 m bulb box.
## Previews live in the 3D view and can be switched on and off from Level Logic.

# Refresh Level writes the light as a native `Leveldot_Light` child of the entity's host so Godot's
# LightmapGI can bake it; _ready adopts that node (a host from before it gets a light made here).
# Not @tool: the host does nothing in the Godot editor, which draws the entity itself.
const LEVELDOT_CATEGORY := "Lights"
const LEVELDOT_EDITOR_SIZE := Vector3(0.4, 0.4, 0.4)
## The light node Refresh Level adds under the entity host (LevelBuilder.PREFIX + "Light").
const LIGHT_NODE := "Leveldot_Light"
const DEFAULT_COLOR := Color(1.0, 0.96, 0.88, 1.0)

## The light switched from off to on.
signal turned_on
## The light switched from on to off.
signal turned_off

## Off: the light starts turned off until the level's logic makes it perform turn_on or toggle.
@export var starts_on := true
## Light colour (RGB).
@export_color_no_alpha var light_color := DEFAULT_COLOR
## Brightness multiplier.
@export_range(0.0, 64.0, 0.01) var light_energy := 1.5
## How far the light reaches, in metres.
@export_range(0.1, 200.0, 0.1) var light_range := 8.0
## How quickly the light fades with distance (higher = sharper falloff).
@export_range(0.01, 10.0, 0.01) var spot_attenuation := 1.0
## Half-angle of the cone, in degrees.
@export_range(1.0, 89.0, 0.1) var spot_angle := 45.0
## Softness of the cone's edge.
@export_range(0.01, 10.0, 0.01) var spot_angle_attenuation := 1.0
## Casts real-time shadows. Off by default to keep many lights fast; a light baked as static always casts its baked shadows.
@export var shadow_enabled := false
## How the light is baked. dynamic: lives and adds bounced light to the bake (can be switched on/off). static: fully baked with shadows, very cheap in the game, but cannot be switched on/off. off: live only, ignored by the bake.
@export_enum("dynamic", "static", "off") var bake_mode := "dynamic"

var light: SpotLight3D
var _on := true


## Turns the light on; announces turned_on only when it was off. Refused (false) until the light is built in _ready. Baked light stays as it is: a static light cannot be switched.
func turn_on() -> bool:
	if light == null:
		return false
	if not _on:
		_on = true
		light.visible = true
		turned_on.emit()
	return true


## Turns the light off; announces turned_off only when it was on. Refused (false) until the light is built in _ready. Baked light stays as it is: a static light cannot be switched.
func turn_off() -> bool:
	if light == null:
		return false
	if _on:
		_on = false
		light.visible = false
		turned_off.emit()
	return true


## Switches between on and off and announces which one it became. Refused (false) until the light is built in _ready.
func toggle() -> bool:
	return turn_off() if _on else turn_on()


func _ready() -> void:
	var host := get_parent()
	var native: Node = host.get_node_or_null(LIGHT_NODE) if host != null else null
	if native is SpotLight3D:
		light = native
	else:
		light = SpotLight3D.new()
		light.name = "SpotLight3D"
		light.position = Vector3(0.0, 0.2, 0.0)
		add_child(light)
	_on = starts_on
	_apply()


## Gives the light node every setting of this entity. The editor's Refresh Level does the same for
## the light it bakes, in level_builder.gd. Limits are enforced here, not by @export_range, which only
## guides the editor's fields. A static light always casts shadows: they are baked, so they cost
## nothing at runtime.
func _apply() -> void:
	light.light_color = Color(light_color.r, light_color.g, light_color.b, 1.0)
	light.light_energy = _finite_clamp(light_energy, 0.0, 64.0, 1.5)
	light.spot_range = _finite_clamp(light_range, 0.1, 200.0, 8.0)
	light.spot_attenuation = _finite_clamp(spot_attenuation, 0.01, 10.0, 1.0)
	light.spot_angle = _finite_clamp(spot_angle, 1.0, 89.0, 45.0)
	light.spot_angle_attenuation = _finite_clamp(spot_angle_attenuation, 0.01, 10.0, 1.0)
	light.light_bake_mode = _bake_mode()
	light.shadow_enabled = shadow_enabled or light.light_bake_mode == Light3D.BAKE_STATIC
	light.visible = starts_on


## Light3D.bake_mode for the bake_mode setting; an unknown value is dynamic, Godot's default.
func _bake_mode() -> Light3D.BakeMode:
	match bake_mode:
		"static": return Light3D.BAKE_STATIC
		"off": return Light3D.BAKE_DISABLED
	return Light3D.BAKE_DYNAMIC


static func _finite_clamp(raw: float, lo: float, hi: float, fallback: float) -> float:
	return clampf(raw, lo, hi) if is_finite(raw) else fallback
