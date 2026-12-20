@tool
extends RefCounted
## The built-in particle effects: what each preset is, which settings
## it has and how a GPUParticles3D is set up from them. The level editor carries
## a byte-identical copy, so its viewport preview and the game run
## the same code. Self-contained: no class_name, no other script, no files;
## textures are generated. Besides the particles a preset may have a light
## (Fire: configure_light, flicker) and a floor its particles land on (Sparks:
## configure_floor),.

## The presets in the order they are listed.
const ORDER := ["smoke", "ground_fog", "drip", "dust", "fire", "sparks", "embers", "steam", "rain"]

const INFO := {
	"smoke": {"name": "Smoke",
		"description": "A column of smoke rising from the entity: chimneys, fires, burning wrecks. Scale the entity to widen the source."},
	"ground_fog": {"name": "Ground Fog",
		"description": "Low fog drifting over the floor inside the Area box (centred on the entity, resting on its base)."},
	"drip": {"name": "Water Drip",
		"description": "Drops falling from the entity: leaking pipes, wet ceilings, caves. Put it under a ceiling; the drops fall Height metres."},
	"dust": {"name": "Dust Motes",
		"description": "Specks of dust floating slowly in the Area box: sunbeams, old rooms, abandoned places."},
	"fire": {"name": "Fire",
		"description": "A flickering flame on the entity that lights its surroundings: torches, braziers, campfires, burning barrels. No smoke: add a Smoke above it for that."},
	"sparks": {"name": "Sparks",
		"description": "Bursts of bright sparks that fall with gravity and bounce on the floor below: broken cables, welding, grinders, forges. Rotate the entity to aim the spray."},
	"embers": {"name": "Embers",
		"description": "Glowing specks rising slowly from the Area box: above fires, lava, burnt-out ruins."},
	"steam": {"name": "Steam",
		"description": "Soft white puffs rising and vanishing quickly: vents, pipes, hot springs, kettles. Rotate the entity to aim a vent."},
	"rain": {"name": "Rain",
		"description": "Rain falling in the Area box from the entity down Height metres: put it at the top of the space the rain fills."},
}

const EMITTING := {"type": "bool", "default": true,
	"description": "On when the level starts. Off: nothing until something makes the effect perform start."}

const AUDIO_SLOTS := ["play_on_start", "play_during", "play_on_stop"]
const AUDIO_SETTINGS := ["sound_volume_db", "sound_range", "sound_bus"]
const AUDIO_PROPERTIES := {
	"play_on_start": {"type": "asset_ref", "default": null,
		"description": "Audio played once when the effect starts emitting (start / toggle; not when a level opens with Emitting already on)."},
	"play_during": {"type": "asset_ref", "default": null,
		"description": "Audio looped while the effect is emitting; fades in alongside Play on Start and fades out on stop."},
	"play_on_stop": {"type": "asset_ref", "default": null,
		"description": "Audio played once when the effect stops emitting (stop / toggle)."},
	"sound_volume_db": {"type": "float", "default": 0.0, "min": -80.0, "max": 24.0,
		"description": "Loudness of the effect's sounds, in dB (0 = as recorded)."},
	"sound_range": {"type": "float", "default": 12.0, "min": 0.5, "max": 200.0,
		"description": "How far the effect's 3D sound reaches, in metres."},
	"sound_bus": {"type": "string", "default": "Master",
		"description": "Godot audio bus for the effect's sounds (falls back to Master if that bus does not exist)."},
}


## The settings of `preset`, in the entity definition format (type, default,
## min / max, description).
static func properties(preset: String) -> Dictionary:
	var out := _preset_properties(preset)
	if not out.is_empty():
		out.merge(AUDIO_PROPERTIES.duplicate(true))
	return out


static func _preset_properties(preset: String) -> Dictionary:
	match preset:
		"smoke": return {
			"emitting": EMITTING,
			"amount": {"type": "int", "default": 48, "min": 1, "max": 512, "description": "How many puffs exist at once."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 20.0, "description": "Puff size (1 = about one metre at the top)."},
			"speed": {"type": "float", "default": 0.8, "min": 0.0, "max": 20.0, "description": "How fast the smoke rises, in metres per second."},
			"lifetime": {"type": "float", "default": 4.0, "min": 0.2, "max": 30.0, "description": "Seconds a puff lives; with Speed it sets how tall the column is."},
			"color": {"type": "color", "default": [0.45, 0.45, 0.47, 0.55], "description": "Colour and opacity of the smoke."},
		}
		"ground_fog": return {
			"emitting": EMITTING,
			"area": {"type": "vector3", "default": [6.0, 0.6, 6.0], "description": "Width, height and depth of the fog in metres."},
			"amount": {"type": "int", "default": 40, "min": 1, "max": 512, "description": "How many fog patches exist at once (more = thicker)."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 20.0, "description": "Patch size (1 = about three metres)."},
			"speed": {"type": "float", "default": 0.15, "min": 0.0, "max": 5.0, "description": "How fast the fog drifts, in metres per second."},
			"color": {"type": "color", "default": [0.82, 0.85, 0.9, 0.3], "description": "Colour and opacity of the fog."},
		}
		"drip": return {
			"emitting": EMITTING,
			"rate": {"type": "float", "default": 1.5, "min": 0.1, "max": 60.0, "description": "Drops per second."},
			"height": {"type": "float", "default": 3.0, "min": 0.1, "max": 50.0, "description": "How far the drops fall, in metres (down to the floor)."},
			"area": {"type": "vector3", "default": [0.1, 0.0, 0.1], "description": "Width and depth of the spot the drops fall from (0 = one point)."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 10.0, "description": "Drop size."},
			"color": {"type": "color", "default": [0.75, 0.88, 1.0, 0.75], "description": "Colour and opacity of the water."},
		}
		"dust": return {
			"emitting": EMITTING,
			"area": {"type": "vector3", "default": [4.0, 2.5, 4.0], "description": "Width, height and depth of the dusty air in metres."},
			"amount": {"type": "int", "default": 80, "min": 1, "max": 1024, "description": "How many specks float at once."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 20.0, "description": "Speck size."},
			"speed": {"type": "float", "default": 0.05, "min": 0.0, "max": 2.0, "description": "How fast the specks drift, in metres per second."},
			"color": {"type": "color", "default": [1.0, 0.95, 0.85, 0.65], "description": "Colour and opacity of the specks."},
		}
		"fire": return {
			"emitting": EMITTING,
			"amount": {"type": "int", "default": 40, "min": 1, "max": 512, "description": "How many flame tongues exist at once (more = denser)."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 20.0, "description": "Flame size (1 = a torch or brazier flame, about half a metre wide)."},
			"speed": {"type": "float", "default": 1.0, "min": 0.0, "max": 10.0, "description": "How fast the flames rise; with Size it sets how tall they are."},
			"color": {"type": "color", "default": [1.0, 0.45, 0.1, 0.8], "description": "Colour and strength of the flame (it glows: overlapping parts turn yellow)."},
			"light_energy": {"type": "float", "default": 1.5, "min": 0.0, "max": 16.0, "description": "How brightly the fire lights the walls and floor around it (it flickers gently); 0 = no light."},
			"light_range": {"type": "float", "default": 6.0, "min": 0.5, "max": 50.0, "description": "How far the fire's light reaches, in metres."},
			"light_shadows": {"type": "bool", "default": true, "description": "Walls and objects block the fire's light. Off costs less (many small torches) but the light passes through walls."},
		}
		"sparks": return {
			"emitting": EMITTING,
			"interval": {"type": "float", "default": 1.2, "min": 0.1, "max": 30.0, "description": "Seconds from one burst to the next."},
			"amount": {"type": "int", "default": 24, "min": 1, "max": 512, "description": "Sparks in each burst."},
			"speed": {"type": "float", "default": 4.0, "min": 0.0, "max": 30.0, "description": "How fast the sparks fly out, in metres per second."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 10.0, "description": "Spark size."},
			"color": {"type": "color", "default": [1.0, 0.7, 0.3, 1.0], "description": "Colour and strength of the sparks (they glow)."},
		}
		"embers": return {
			"emitting": EMITTING,
			"area": {"type": "vector3", "default": [1.0, 0.3, 1.0], "description": "Width, height and depth of the space the embers start from, in metres."},
			"amount": {"type": "int", "default": 40, "min": 1, "max": 1024, "description": "How many embers float at once."},
			"speed": {"type": "float", "default": 0.6, "min": 0.0, "max": 10.0, "description": "How fast the embers rise, in metres per second."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 20.0, "description": "Ember size."},
			"color": {"type": "color", "default": [1.0, 0.45, 0.1, 1.0], "description": "Colour and strength of the embers (they glow)."},
		}
		"steam": return {
			"emitting": EMITTING,
			"amount": {"type": "int", "default": 32, "min": 1, "max": 512, "description": "How many puffs exist at once."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 20.0, "description": "Puff size (1 = about half a metre when it vanishes)."},
			"speed": {"type": "float", "default": 1.6, "min": 0.0, "max": 20.0, "description": "How fast the steam leaves the vent, in metres per second."},
			"color": {"type": "color", "default": [0.95, 0.96, 1.0, 0.45], "description": "Colour and opacity of the steam."},
		}
		"rain": return {
			"emitting": EMITTING,
			"area": {"type": "vector3", "default": [6.0, 0.0, 6.0], "description": "Width and depth of the rain in metres (the height is Height)."},
			"height": {"type": "float", "default": 5.0, "min": 0.1, "max": 100.0, "description": "How far the rain falls, in metres (down to the floor)."},
			"rate": {"type": "float", "default": 400.0, "min": 1.0, "max": 4000.0, "description": "Drops per second over the whole area."},
			"speed": {"type": "float", "default": 9.0, "min": 0.5, "max": 40.0, "description": "How fast the drops fall, in metres per second."},
			"size": {"type": "float", "default": 1.0, "min": 0.1, "max": 10.0, "description": "Drop size (longer and wider streaks)."},
			"color": {"type": "color", "default": [0.75, 0.82, 0.95, 0.45], "description": "Colour and opacity of the rain."},
		}
	return {}


## Default value of every setting of `preset`.
static func defaults(preset: String) -> Dictionary:
	var out := {}
	var rules := properties(preset)
	for key: String in rules:
		out[key] = rules[key]["default"]
	return out


## Sets `particles` up as `preset` with `values` (missing keys take their
## defaults; arrays or native Vector3 / Color both work). Returns "" or why not.
## Leaves `emitting` to the caller: `values.emitting` is what the game starts with.
static func configure(particles: GPUParticles3D, preset: String, values: Dictionary) -> String:
	if not preset in ORDER:
		return "Unknown effect preset: " + preset
	var v := _values(preset, values)
	var process := ParticleProcessMaterial.new()
	var draw := QuadMesh.new()
	var material := StandardMaterial3D.new()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.vertex_color_use_as_albedo = true
	material.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	material.billboard_keep_scale = true
	material.albedo_texture = _soft_dot()
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.shadow_to_opacity = false
	# the lit presets (smoke, fog, steam, drips) are camera-facing cards: their
	# normal follows the view, so plain Lambert made them bright from one side
	# and dark looking towards the light. A full white backlight adds what the
	# front lacks (1 - N.L), so a card takes the light's colour and strength
	# from every view; no specular either, it would flash on the cards.
	material.backlight_enabled = true
	material.backlight = Color.WHITE
	material.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	particles.local_coords = false
	particles.explosiveness = 0.0
	particles.transform_align = GPUParticles3D.TRANSFORM_ALIGN_DISABLED
	particles.randomness = 0.3
	particles.fixed_fps = 30
	particles.interpolate = true
	particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	particles.collision_base_size = 0.01
	var size := _number(v.get("size", 1.0), 1.0, 0.01)
	var tint := _color(v.color)
	match preset:
		"smoke":
			var speed := _number(v.speed, 0.8, 0.0)
			var lifetime := _number(v.lifetime, 4.0, 0.05)
			particles.amount = _count(v.amount)
			particles.lifetime = lifetime
			particles.preprocess = lifetime
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
			process.emission_sphere_radius = 0.15 * size
			process.direction = Vector3.UP
			# no turbulence: Godot's turns the velocity towards the noise and
			# the column stops rising; the spread and the growing puffs widen it
			process.spread = 12.0
			process.initial_velocity_min = speed * 0.85
			process.initial_velocity_max = speed * 1.15
			process.gravity = Vector3.ZERO
			process.angle_min = -180.0
			process.angle_max = 180.0
			process.angular_velocity_min = -25.0
			process.angular_velocity_max = 25.0
			process.scale_min = 0.4 * size
			process.scale_max = 0.6 * size
			process.scale_curve = _curve([Vector2(0.0, 0.5), Vector2(1.0, 2.6)])
			process.color = tint
			process.color_ramp = _fade(0.12, 0.45)
			material.proximity_fade_enabled = true
			material.proximity_fade_distance = 0.4
			draw.size = Vector2.ONE
			var top := speed * lifetime + 2.0 * size
			particles.visibility_aabb = AABB(Vector3(-top * 0.5 - size, -0.5, -top * 0.5 - size), Vector3(top + 2.0 * size, top + 1.0, top + 2.0 * size))
		"ground_fog":
			var area := _vector(v.area, Vector3(6.0, 0.6, 6.0))
			var speed := _number(v.speed, 0.15, 0.0)
			var lifetime := 9.0
			particles.amount = _count(v.amount)
			particles.lifetime = lifetime
			particles.preprocess = lifetime
			particles.randomness = 0.5
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			process.emission_box_extents = area * 0.5
			process.emission_shape_offset = Vector3(0.0, area.y * 0.5, 0.0)
			process.direction = Vector3.RIGHT
			process.spread = 180.0
			process.flatness = 1.0
			process.initial_velocity_min = speed * 0.5
			process.initial_velocity_max = speed
			process.gravity = Vector3.ZERO
			process.angle_min = -180.0
			process.angle_max = 180.0
			process.angular_velocity_min = -4.0
			process.angular_velocity_max = 4.0
			process.scale_min = 2.4 * size
			process.scale_max = 3.6 * size
			process.color = tint
			process.color_ramp = _fade(0.3, 0.3)
			material.proximity_fade_enabled = true
			material.proximity_fade_distance = 1.2
			draw.size = Vector2.ONE
			var reach := 4.0 * size + speed * lifetime
			particles.visibility_aabb = AABB(Vector3(-area.x * 0.5 - reach, -reach, -area.z * 0.5 - reach), Vector3(area.x + 2.0 * reach, area.y + 2.0 * reach, area.z + 2.0 * reach))
		"drip":
			var height := _number(v.height, 3.0, 0.01)
			var rate := _number(v.rate, 1.5, 0.01)
			var area := _vector(v.area, Vector3(0.1, 0.0, 0.1))
			var lifetime := sqrt(2.0 * height / 9.8)
			particles.lifetime = lifetime
			particles.amount = clampi(ceili(rate * lifetime) + 1, 1, 4096)
			particles.preprocess = lifetime
			particles.randomness = 0.6
			particles.fixed_fps = 60
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			process.emission_box_extents = Vector3(absf(area.x) * 0.5, 0.0, absf(area.z) * 0.5)
			process.direction = Vector3.DOWN
			process.spread = 0.0
			process.initial_velocity_min = 0.0
			process.initial_velocity_max = 0.0
			process.gravity = Vector3(0.0, -9.8, 0.0)
			process.scale_min = size
			process.scale_max = size
			process.scale_curve = _curve([Vector2(0.0, 0.4), Vector2(0.15, 1.0), Vector2(1.0, 1.0)])
			process.color = tint
			material.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
			material.albedo_texture = _drop()
			draw.size = Vector2(0.04, 0.16)
			draw.center_offset = Vector3(0.0, 0.04, 0.0)
			particles.visibility_aabb = AABB(Vector3(-absf(area.x) * 0.5 - 0.2, -height - 0.2, -absf(area.z) * 0.5 - 0.2), Vector3(absf(area.x) + 0.4, height + 0.4, absf(area.z) + 0.4))
		"dust":
			var area := _vector(v.area, Vector3(4.0, 2.5, 4.0))
			var speed := _number(v.speed, 0.05, 0.0)
			var lifetime := 8.0
			particles.amount = _count(v.amount)
			particles.lifetime = lifetime
			particles.preprocess = lifetime
			particles.randomness = 0.6
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			process.emission_box_extents = area * 0.5
			process.emission_shape_offset = Vector3(0.0, area.y * 0.5, 0.0)
			process.direction = Vector3.UP
			process.spread = 180.0
			process.initial_velocity_min = 0.0
			process.initial_velocity_max = speed
			process.gravity = Vector3(0.0, -0.002, 0.0)
			process.turbulence_enabled = true
			process.turbulence_noise_strength = 0.3
			process.turbulence_noise_scale = 4.0
			process.turbulence_noise_speed_random = 0.2
			process.turbulence_influence_min = 0.01
			process.turbulence_influence_max = 0.03
			process.scale_min = 0.6 * size
			process.scale_max = 1.2 * size
			process.color = tint
			process.color_ramp = _fade(0.25, 0.25)
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			draw.size = Vector2(0.025, 0.025)
			var reach := 1.0 + speed * lifetime
			particles.visibility_aabb = AABB(Vector3(-area.x * 0.5 - reach, -reach, -area.z * 0.5 - reach), Vector3(area.x + 2.0 * reach, area.y + 2.0 * reach, area.z + 2.0 * reach))
		"fire":
			var speed := _number(v.speed, 1.0, 0.0)
			var lifetime := 0.8
			particles.amount = _count(v.amount)
			particles.lifetime = lifetime
			particles.preprocess = lifetime
			particles.randomness = 0.5
			particles.fixed_fps = 60
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
			process.emission_sphere_radius = 0.1 * size
			process.direction = Vector3.UP
			process.spread = 10.0
			process.initial_velocity_min = speed * 0.4 * sqrt(size)
			process.initial_velocity_max = speed * 0.8 * sqrt(size)
			# buoyancy: the tongues speed up as they rise, so the flame tapers
			process.gravity = Vector3(0.0, speed * 1.2 * sqrt(size), 0.0)
			process.angle_min = -180.0
			process.angle_max = 180.0
			process.angular_velocity_min = -90.0
			process.angular_velocity_max = 90.0
			process.scale_min = 0.7 * size
			process.scale_max = 1.1 * size
			process.scale_curve = _curve([Vector2(0.0, 0.7), Vector2(0.2, 1.0), Vector2(1.0, 0.2)])
			process.color = tint
			process.color_ramp = _ramp([0.0, 0.1, 0.5, 1.0], [Color(1.6, 1.5, 1.2, 0), Color(1.6, 1.4, 1.1, 1), Color(1.1, 0.7, 0.55, 0.75), Color(0.7, 0.25, 0.15, 0)])
			# glows like Add but hides some of what is behind it, so it stays
			# orange in daylight too
			material.blend_mode = BaseMaterial3D.BLEND_MODE_PREMULT_ALPHA
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			draw.size = Vector2(0.45, 0.45)
			var top := 2.0 * size * (1.0 + speed)
			particles.visibility_aabb = AABB(Vector3(-top * 0.5, -0.5 * size, -top * 0.5), Vector3(top, top + size, top))
		"sparks":
			var interval := _number(v.interval, 1.2, 0.05)
			var speed := _number(v.speed, 4.0, 0.0)
			# a spark is seen for about a second; the loop is one burst interval
			var seen := minf(1.0, 0.9 / interval)
			particles.amount = _count(v.amount)
			particles.lifetime = interval
			particles.preprocess = 0.0
			particles.explosiveness = 0.92
			particles.randomness = 0.0
			particles.fixed_fps = 60
			particles.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
			process.emission_sphere_radius = 0.03 * size
			process.direction = Vector3.UP
			process.spread = 70.0
			process.initial_velocity_min = speed * 0.4
			process.initial_velocity_max = speed
			process.gravity = Vector3(0.0, -9.8, 0.0)
			process.damping_min = 0.2
			process.damping_max = 0.8
			# they land on the floor configure_floor finds under the entity and
			# bounce a little; a spark at rest just fades
			process.collision_mode = ParticleProcessMaterial.COLLISION_RIGID
			process.collision_bounce = 0.3
			process.collision_friction = 0.5
			particles.collision_base_size = 0.02
			process.scale_min = 0.7 * size
			process.scale_max = 1.0 * size
			process.color = tint
			process.color_ramp = _ramp([0.0, seen * 0.45, seen, 1.0], [Color(2.5, 2.5, 2.5, 1), Color(1.6, 1.4, 1.2, 1), Color(1, 0.5, 0.3, 0), Color(1, 0.5, 0.3, 0)])
			material.billboard_mode = BaseMaterial3D.BILLBOARD_DISABLED
			material.blend_mode = BaseMaterial3D.BLEND_MODE_PREMULT_ALPHA
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			material.albedo_texture = _streak()
			draw.size = Vector2(0.035, 0.3)
			var reach := speed + 5.0
			particles.visibility_aabb = AABB(Vector3(-reach, -reach - 4.0, -reach), Vector3(2.0 * reach, 2.0 * reach + 4.0, 2.0 * reach))
		"embers":
			var area := _vector(v.area, Vector3(1.0, 0.3, 1.0))
			var speed := _number(v.speed, 0.6, 0.0)
			var lifetime := 3.5
			particles.amount = _count(v.amount)
			particles.lifetime = lifetime
			particles.preprocess = lifetime
			particles.randomness = 0.8
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			process.emission_box_extents = area * 0.5
			process.emission_shape_offset = Vector3(0.0, area.y * 0.5, 0.0)
			process.direction = Vector3.UP
			process.spread = 25.0
			process.initial_velocity_min = speed * 0.6
			process.initial_velocity_max = speed * 1.2
			# a light lift keeps them rising while the turbulence makes them wander
			process.gravity = Vector3(0.0, speed * 0.25, 0.0)
			process.turbulence_enabled = true
			process.turbulence_noise_strength = 1.0
			process.turbulence_noise_scale = 2.0
			process.turbulence_noise_speed_random = 0.5
			process.turbulence_influence_min = 0.01
			process.turbulence_influence_max = 0.03
			process.scale_min = 0.6 * size
			process.scale_max = 1.2 * size
			process.scale_curve = _curve([Vector2(0.0, 1.0), Vector2(1.0, 0.4)])
			process.color = tint
			process.color_ramp = _ramp([0.0, 0.1, 0.5, 1.0], [Color(2.5, 2.5, 2.5, 0), Color(2.5, 2.5, 2.5, 1), Color(1.8, 1.6, 1.5, 1), Color(1, 0.4, 0.3, 0)])
			material.blend_mode = BaseMaterial3D.BLEND_MODE_PREMULT_ALPHA
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			draw.size = Vector2(0.07, 0.07)
			var reach := 1.0 + speed * lifetime * 1.5
			particles.visibility_aabb = AABB(Vector3(-area.x * 0.5 - reach, -0.5, -area.z * 0.5 - reach), Vector3(area.x + 2.0 * reach, area.y + reach + 1.0, area.z + 2.0 * reach))
		"steam":
			var speed := _number(v.speed, 1.6, 0.0)
			var lifetime := 1.6
			particles.amount = _count(v.amount)
			particles.lifetime = lifetime
			particles.preprocess = lifetime
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
			process.emission_sphere_radius = 0.06 * size
			process.direction = Vector3.UP
			process.spread = 15.0
			process.initial_velocity_min = speed * 0.85
			process.initial_velocity_max = speed * 1.15
			process.gravity = Vector3(0.0, 0.3, 0.0)
			process.damping_min = speed * 0.25
			process.damping_max = speed * 0.4
			process.angle_min = -180.0
			process.angle_max = 180.0
			process.angular_velocity_min = -40.0
			process.angular_velocity_max = 40.0
			process.scale_min = 0.3 * size
			process.scale_max = 0.45 * size
			process.scale_curve = _curve([Vector2(0.0, 0.5), Vector2(1.0, 3.2)])
			process.color = tint
			process.color_ramp = _fade(0.15, 0.65)
			material.proximity_fade_enabled = true
			material.proximity_fade_distance = 0.3
			draw.size = Vector2.ONE
			var reach := speed * lifetime + 3.0 * size
			particles.visibility_aabb = AABB(Vector3(-reach, -reach, -reach), Vector3(2.0 * reach, 2.0 * reach, 2.0 * reach))
		"rain":
			var area := _vector(v.area, Vector3(6.0, 0.0, 6.0))
			var height := _number(v.height, 5.0, 0.01)
			var rate := _number(v.rate, 400.0, 0.01)
			var speed := _number(v.speed, 9.0, 0.1)
			# no gravity: rain falls at its end speed, so a drop lives exactly its fall
			var lifetime := height / speed
			particles.lifetime = lifetime
			particles.amount = clampi(ceili(rate * lifetime) + 1, 1, 8192)
			particles.preprocess = lifetime
			particles.randomness = 1.0
			particles.fixed_fps = 60
			process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			process.emission_box_extents = Vector3(area.x * 0.5, 0.0, area.z * 0.5)
			process.direction = Vector3.DOWN
			process.spread = 0.0
			process.initial_velocity_min = speed
			process.initial_velocity_max = speed
			process.gravity = Vector3.ZERO
			process.scale_min = size
			process.scale_max = size
			process.color = tint
			process.color_ramp = _fade(minf(0.3, 0.5 / height), 0.0)
			material.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
			material.albedo_texture = _drop()
			# unshaded: thin lit streaks vanish against a busy wall or a dark room
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			var length := clampf(speed * 0.06, 0.15, 1.5)
			draw.size = Vector2(0.03, length)
			draw.center_offset = Vector3(0.0, length * 0.5, 0.0)
			particles.visibility_aabb = AABB(Vector3(-area.x * 0.5 - 0.5, -height - 0.5, -area.z * 0.5 - 0.5), Vector3(area.x + 1.0, height + 1.0 + length * size, area.z + 1.0))
	draw.material = material
	particles.process_material = process
	particles.draw_pass_1 = draw
	return ""


## Sets `light` up as the light `preset` casts and returns its energy before
## the flicker; 0 when the preset has no light or its Light energy is 0 (then
## leave the light out). Only Fire has one. `light.position` is where it sits
## on the entity (inside the flame), turning with it.
static func configure_light(light: OmniLight3D, preset: String, values: Dictionary) -> float:
	if preset != "fire":
		return 0.0
	var v := _values(preset, values)
	var energy := _number(v.light_energy, 1.5, 0.0)
	var size := _number(v.size, 1.0, 0.01)
	var tint := _color(v.color)
	# the light of a flame is paler than its glowing tongues
	light.light_color = Color(clampf(tint.r, 0.0, 1.0), clampf(tint.g, 0.0, 1.0), clampf(tint.b, 0.0, 1.0)).lerp(Color(1.0, 0.85, 0.6), 0.4)
	light.light_energy = energy
	light.omni_range = _number(v.light_range, 6.0, 0.1)
	light.omni_attenuation = 1.0
	light.shadow_enabled = v.light_shadows if v.light_shadows is bool else true
	light.light_bake_mode = Light3D.BAKE_DISABLED
	light.position = Vector3(0.0, 0.3 * size, 0.0)
	return energy


## How bright a flickering light is at `time` seconds, as a factor of its
## energy (about 0.8 … 1.2); `phase` keeps neighbouring fires out of step.
static func flicker(time: float, phase: float) -> float:
	return 1.0 + 0.09 * sin(time * 9.1 + phase) + 0.06 * sin(time * 15.7 + phase * 1.7) + 0.04 * sin(time * 27.3 + phase * 2.3)


## Sets `field` up as the floor `preset`'s particles land on and returns true;
## false when its particles never need one (only Sparks falls freely: Drip and
## Rain end at their Height, the others rise or hang). It is a heightfield of
## whatever stands under the entity, from 0.1 m above it down to 8 m below:
## the caller puts it at the entity's position plus `field.position`, NOT
## turned with the entity, and refreshes it (update_mode) as the level changes.
static func configure_floor(field: GPUParticlesCollisionHeightField3D, preset: String, values: Dictionary) -> bool:
	if preset != "sparks":
		return false
	var v := _values(preset, values)
	var reach := clampf(_number(v.speed, 4.0, 0.0) + 1.0, 1.5, 16.0)
	var depth := 8.0
	field.size = Vector3(2.0 * reach, depth + 0.1, 2.0 * reach)
	field.position = Vector3(0.0, 0.1 - (depth + 0.1) * 0.5, 0.0)
	field.resolution = GPUParticlesCollisionHeightField3D.RESOLUTION_256
	field.update_mode = GPUParticlesCollisionHeightField3D.UPDATE_MODE_WHEN_MOVED
	field.follow_camera_enabled = false
	return true


## `values` over the defaults of `preset` (null and unknown keys ignored).
static func _values(preset: String, values: Dictionary) -> Dictionary:
	var v := defaults(preset)
	for key: String in values:
		if v.has(key) and values[key] != null:
			v[key] = values[key]
	return v


static func _count(value: Variant) -> int:
	return clampi(int(_number(value, 1.0, 1.0)), 1, 4096)


static func _number(value: Variant, fallback: float, lowest: float) -> float:
	if not (value is int or value is float) or not is_finite(float(value)):
		return fallback
	return maxf(float(value), lowest)


static func _vector(value: Variant, fallback: Vector3) -> Vector3:
	if value is Vector3:
		return (value as Vector3).abs()
	if value is Array and value.size() == 3:
		return Vector3(_number(value[0], fallback.x, 0.0), _number(value[1], fallback.y, 0.0), _number(value[2], fallback.z, 0.0))
	return fallback


static func _color(value: Variant) -> Color:
	if value is Color:
		return value
	if value is Array and value.size() == 4:
		return Color(_number(value[0], 1.0, 0.0), _number(value[1], 1.0, 0.0), _number(value[2], 1.0, 0.0), _number(value[3], 1.0, 0.0))
	return Color.WHITE


static func _curve(points: Array) -> CurveTexture:
	var curve := Curve.new()
	curve.max_value = 4.0
	for point: Vector2 in points:
		curve.add_point(point)
	var texture := CurveTexture.new()
	texture.curve = curve
	return texture


## Transparent → full → transparent over the particle's life (fade in for
## `rise` of it, out for the last `fall`).
static func _fade(rise: float, fall: float) -> GradientTexture1D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, rise, 1.0 - fall, 1.0])
	gradient.colors = PackedColorArray([Color(1, 1, 1, 0), Color(1, 1, 1, 1), Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	var texture := GradientTexture1D.new()
	texture.gradient = gradient
	return texture


## A colour ramp over the particle's life (multiplies the colour; values
## above 1 brighten a glowing effect).
static func _ramp(offsets: Array, colors: Array) -> GradientTexture1D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array(offsets)
	gradient.colors = PackedColorArray(colors)
	var texture := GradientTexture1D.new()
	texture.gradient = gradient
	texture.use_hdr = true
	return texture


## A soft round dot: white, opaque in the middle, fading to nothing at the rim.
static func _soft_dot() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.35, 0.7, 1.0])
	gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.7), Color(1, 1, 1, 0.2), Color(1, 1, 1, 0)])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	texture.width = 64
	texture.height = 64
	return texture


## A drop: a narrow streak, bright at the bottom (the leading end).
static func _drop() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.6, 1.0])
	gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.5), Color(1, 1, 1, 0)])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.8)
	texture.fill_to = Vector2(1.0, 0.8)
	texture.width = 16
	texture.height = 64
	return texture


## A spark: a thin streak, brightest in the middle, soft at both ends.
static func _streak() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
	gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.6), Color(1, 1, 1, 0)])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	texture.width = 16
	texture.height = 64
	return texture
