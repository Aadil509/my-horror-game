extends Node
## The level's Physics Bodies while the game runs. The bridge puts this node,
## Leveldot_Physics, beside the RigidBody3D bodies in Leveldot_Collision when a level has any.
##
## 1. Each body carries its mesh: the mesh stays where world.glb put it (paths in LeveldotIndex
##    keep working) and a RemoteTransform3D, made here when the game starts, moves it with
##    the body.
## 2. Characters press and push the bodies. Godot's CharacterBody3D gives a RigidBody3D no
##    force at all: a plank would not tip under the player and a crate would stop them like a
##    wall. So every physics frame this node reads each character's last move_and_slide()
##    contacts with a Leveldot body:
##    - standing on it (the contact faces up): the character's weight pushes down there, so a
##      plank on a block tips like a seesaw and a pile sags;
##    - walking into it: a push along the ground at the contact point, so a light crate slides
##      and a tall one tips over.
##    Any CharacterBody3D in the running scene counts; the game's player needs no extra code.
## 3. The bodies collide with what the level's static colliders collide with. A game that moves
##    the generated StaticBody3D colliders to its own "world" layer when the level starts would
##    otherwise leave the bodies on layer 1, falling through the floor and the walls: each body
##    takes the static colliders' layers and adds them to its mask (follow_level_layers).
## Project Settings > Leveldot Bridge > Physics: Player Mass (kg), Push Force (N).

const Layout := preload("res://addons/leveldot_bridge/runtime/leveldot_layout.gd")
const PLAYER_MASS_SETTING := "leveldot_bridge/physics/player_mass"
const PUSH_FORCE_SETTING := "leveldot_bridge/physics/push_force"
const DEFAULT_PLAYER_MASS := 80.0
const DEFAULT_PUSH_FORCE := 400.0
## A contact whose normal has at least this much up is standing on the body.
const STAND_NORMAL_Y := 0.6
## A pushed body is not driven past this speed (m/s) by the push.
const MAX_PUSH_SPEED := 6.0
## Body metadata (written by the bridge): the object's id, its mesh's path from the level's
## root and where the mesh sits on the body.
const META_BODY := "leveldot_physics"
const META_MESH_PATH := "leveldot_mesh_path"
const META_MESH_OFFSET := "leveldot_mesh_offset"
const META_BOUNDS := "leveldot_bounds"  # the shape's box, body-local

## Physics frames during which "Wait until touched" bodies are put back to sleep: Godot
## updates a new body's mass and shapes on its first frames and wakes it doing so.
const SETTLE_FRAMES := 4

var player_mass := DEFAULT_PLAYER_MASS
var push_force := DEFAULT_PUSH_FORCE
var _characters: Array[CharacterBody3D] = []
## body -> its starting place in the level (local, so a game that moves the world keeps it), for the bodies that wait until touched
var _waiting := {}
var _frames := 0
## body -> [layer, mask] as the bridge built it
var _built_layers := {}


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	player_mass = maxf(0.0, float(Layout.setting(PLAYER_MASS_SETTING, DEFAULT_PLAYER_MASS)))
	push_force = maxf(0.0, float(Layout.setting(PUSH_FORCE_SETTING, DEFAULT_PUSH_FORCE)))
	_attach_meshes()
	for body in bodies():
		_built_layers[body] = [body.collision_layer, body.collision_mask]
		if body.sleeping and not body.freeze:
			_waiting[body] = body.transform
			body.freeze = true
	for node in get_tree().root.find_children("*", "CharacterBody3D", true, false):
		_track(node)
	get_tree().node_added.connect(_track)


## The level's bodies (RigidBody3D siblings made by the bridge).
func bodies() -> Array[RigidBody3D]:
	var out: Array[RigidBody3D] = []
	for node in get_parent().get_children():
		if node is RigidBody3D and node.has_meta(META_BODY):
			out.append(node)
	return out


## Put the bodies on the layers of the level's static and moving-group colliders and let them
## collide with those layers too. Runs on the first physics frames, after the game's own _ready
## has had its chance to move the colliders; call it again if the game moves them later. Bodies
## keep the bridge's layers while every level collider is on no layer.
func follow_level_layers() -> void:
	var layers := 0
	for node in get_parent().get_children():
		if node is StaticBody3D:
			layers |= (node as StaticBody3D).collision_layer
	var level := get_parent().get_parent()
	var index := level.get_node_or_null("LeveldotIndex") if level != null else null
	if index != null and index.has_meta("leveldot_groups"):
		var groups: Dictionary = index.get_meta("leveldot_groups")
		for gid: String in groups:
			var group_node: Node3D = index.call("get_group", gid)
			if group_node == null:
				continue
			for child in group_node.get_children():
				if child is AnimatableBody3D and child.has_meta("leveldot_object_id"):
					layers |= (child as AnimatableBody3D).collision_layer
	for body: RigidBody3D in _built_layers:
		if not is_instance_valid(body):
			continue
		var built: Array = _built_layers[body]
		body.collision_layer = layers if layers != 0 else int(built[0])
		body.collision_mask = int(built[1]) | layers


func _attach_meshes() -> void:
	var level := get_parent().get_parent()  # Leveldot_World
	if level == null:
		return
	for body in bodies():
		var mesh := level.get_node_or_null(body.get_meta(META_MESH_PATH, NodePath(""))) as Node3D
		if mesh == null:
			push_warning("Leveldot: the mesh of physics body %s was not found; it moves without it." % body.name)
			continue
		var carrier := RemoteTransform3D.new()
		carrier.name = "Leveldot_Mesh"
		carrier.transform = body.get_meta(META_MESH_OFFSET, Transform3D.IDENTITY)
		body.add_child(carrier)
		carrier.remote_path = carrier.get_path_to(mesh)
		carrier.force_update_cache()


func _track(node: Node) -> void:
	if node is CharacterBody3D and not node in _characters:
		_characters.append(node)
		node.tree_exiting.connect(func() -> void: _characters.erase(node), CONNECT_ONE_SHOT)


## Where a character pushes `body`: at the contact, raised to the middle of the character's
## collision shapes (a person pushes with the hands, not the feet) but not above the body,
## so a tall body tips and a low one slides. Returned relative to the body's origin.
func _push_point(character: CharacterBody3D, contact: KinematicCollision3D, body: RigidBody3D) -> Vector3:
	var at := contact.get_position()
	var bounds: AABB = body.get_meta(META_BOUNDS, AABB())
	var top := at.y
	for i in 8:
		top = maxf(top, (body.global_transform * bounds.get_endpoint(i)).y)
	at.y = clampf(character.global_position.y + _middle(character), at.y, maxf(at.y, top - 0.05))
	return at - body.global_position


## Height of the middle of a character's collision shapes above its origin (cached).
func _middle(character: CharacterBody3D) -> float:
	if character.has_meta(&"_leveldot_middle"):
		return character.get_meta(&"_leveldot_middle")
	var heights: Array[float] = []
	for child in character.get_children():
		if child is CollisionShape3D:
			heights.append((child as CollisionShape3D).position.y)
	var middle := 0.0
	for h in heights:
		middle += h / heights.size()
	character.set_meta(&"_leveldot_middle", middle)
	return middle


func _physics_process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	if _frames <= SETTLE_FRAMES:
		follow_level_layers()
		# Godot wakes a new body while it sets its mass up: keep "Wait until touched" bodies
		# frozen at their spawn pose until settled, then unfreeze them asleep.
		for body: RigidBody3D in _waiting:
			if not is_instance_valid(body):
				continue
			if _frames == SETTLE_FRAMES - 1:
				body.transform = _waiting[body]
				body.linear_velocity = Vector3.ZERO
				body.angular_velocity = Vector3.ZERO
				body.freeze = false
				body.sleeping = true
			elif _frames == SETTLE_FRAMES:
				# no placement here: placing a body wakes it (on Jolt after this frame's sleep)
				body.linear_velocity = Vector3.ZERO
				body.angular_velocity = Vector3.ZERO
				body.sleeping = true
		_frames += 1
	var gravity := float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8))
	for character in _characters:
		if not is_instance_valid(character) or not character.is_inside_tree():
			continue
		var pressed := {}  # body -> true: one weight and one push per character and body
		var pushed := {}
		for i in character.get_slide_collision_count():
			var contact := character.get_slide_collision(i)
			var body := contact.get_collider() as RigidBody3D
			if body == null or not body.has_meta(META_BODY) or body.freeze:
				continue
			var normal := contact.get_normal()  # from the body towards the character
			if normal.y >= STAND_NORMAL_Y:
				if pressed.has(body) or player_mass <= 0.0:
					continue
				pressed[body] = true
				body.sleeping = false
				body.apply_force(Vector3.DOWN * player_mass * gravity, contact.get_position() - body.global_position)
				continue
			var along := Vector3(-normal.x, 0.0, -normal.z)
			if along.length_squared() < 0.0001 or pushed.has(body) or push_force <= 0.0:
				continue
			along = along.normalized()
			pushed[body] = true
			# as fast as the character wanted to go into it, never more than Push Force gives
			var wanted := (contact.get_travel() + contact.get_remainder()).dot(along) / maxf(delta, 0.0001)
			var short := minf(wanted, MAX_PUSH_SPEED) - body.linear_velocity.dot(along)
			if short <= 0.0:
				continue
			body.sleeping = false
			body.apply_impulse(along * minf(push_force * delta, body.mass * short), _push_point(character, contact, body))
