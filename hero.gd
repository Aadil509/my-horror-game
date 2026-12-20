extends CharacterBody3D

signal health_changed(current_health, max_health)

const SPEED = 1
const SPRINT_SPEED = 3.0
const DECELERATION = 25.0
const BLEND_ACCELERATION = 8.0

# Pistol states in the AnimationTree (names must match exactly)
const PISTOL_IDLE = "PistolIdle"
const PISTOL_MOTION = "PistolMotion"
const PISTOL_SHOOT = "pistol_Shooting"

# Axe states in the AnimationTree
const ATTACK_NODE = "combat_Melee-attack"
const BLEND_NODE = "CombatBlend"
const ONE_SHOT = "parameters/CombatBlend/OneShot/"

var max_health: float = 100.0
var current_health: float = 100.0
var current_blend_speed: float = 0.0
var combat_blend := Vector2.ZERO
var blend_attack_time := 0.0
var combat_mode = false

@onready var anim_player = $Character/AnimationPlayer
@onready var anim_tree = $Character/AnimationTree

@onready var held_axe = $Character/Skeleton3D/RightHandAttachment/Axe
@onready var held_pistol = $Character/Skeleton3D/BoneAttachment3D/Pistol

@onready var playback: AnimationNodeStateMachinePlayback = anim_tree.get("parameters/playback")

@export var lock_range := 8.0
@export var turn_speed := 10.0
@export var axe_swing_speed_multiplier := 0.5  # 1.0 = no slowdown, 0.0 = full stop

@onready var look_target: Node3D = $LookAtTarget
@onready var look_modifier: LookAtModifier3D = $Character/Skeleton3D/LookAtModifier3D
@export var look_blend_speed := 5.0

var should_look_at_object := false

var nearby_interactables: Array[Area3D] = []

var lock_target: Node3D = null


func _ready():
	anim_tree.active = true
	update_weapon_visibility()
	Inventory.print_inventory()


func update_weapon_visibility():
	var weapon_name = ""

	if not Inventory.equipped_weapon.is_empty():
		weapon_name = Inventory.equipped_weapon.get("name", "")

	held_axe.visible = weapon_name == "Axe"
	held_pistol.visible = weapon_name == "Pistol"


func equip_axe():
	update_weapon_visibility()


func on_weapon_unequipped():
	if combat_mode:
		lock_target = null
		combat_mode = false
		playback.travel("BlendSpace1D")

	update_weapon_visibility()


func is_pistol_equipped() -> bool:
	return Inventory.equipped_weapon.get("name", "") == "Pistol"


# The idle state to enter when combat starts, depending on the weapon
func combat_idle_node() -> String:
	if is_pistol_equipped():
		return PISTOL_IDLE
	return "CombatIdle"


func toggle_combat_mode():
	if Inventory.equipped_weapon.is_empty():
		print("No weapon equipped!")
		return

	combat_mode = !combat_mode

	if combat_mode:
		playback.travel(combat_idle_node())
		print("Combat Mode")

	else:
		lock_target = null
		playback.travel("BlendSpace1D")
		print("Exploration Mode")


func _unhandled_input(event):
	if event.is_action_pressed("combat_stance") and not event.is_echo():
		toggle_combat_mode()

	if event.is_action_pressed("lock_in") and not event.is_echo() and combat_mode:
		if lock_target:
			lock_target = null
		else:
			lock_target = _find_nearest_enemy()

	if event.is_action_pressed("Attacking-Axe") and not event.is_echo():
		try_attack()


func try_attack():
	if not combat_mode:
		return

	if Inventory.equipped_weapon.is_empty():
		return

	# PISTOL SHOOTING: works from idle or while moving; the player then stops
	# (movement is blocked while in the pistol_Shooting state)
	if is_pistol_equipped():
		var pistol_state = playback.get_current_node()
		if pistol_state == PISTOL_IDLE or pistol_state == PISTOL_MOTION:
			print("Bang!")
			playback.travel(PISTOL_SHOOT)
		return

	# AXE ATTACKING
	var current = playback.get_current_node()

	if current == ATTACK_NODE or current == BLEND_NODE:
		return

	if current == "CombatMotion":
		blend_attack_time = 0.0
		playback.travel(BLEND_NODE)

		anim_tree.set(
			ONE_SHOT + "request",
			AnimationNodeOneShot.ONE_SHOT_REQUEST_FIRE
		)

	else:
		playback.travel(ATTACK_NODE)


func _find_nearest_enemy() -> Node3D:
	var best: Node3D = null
	var best_dist := lock_range

	for e in get_tree().get_nodes_in_group("enemy"):
		var d := global_position.distance_to(e.global_position)

		if d < best_dist:
			best = e
			best_dist = d

	return best


func update_animation(delta: float):

	# EXPLORATION MOVEMENT
	var target_speed = Vector2(
		velocity.x,
		velocity.z
	).length()

	current_blend_speed = move_toward(
		current_blend_speed,
		target_speed,
		BLEND_ACCELERATION * delta
	)

	anim_tree.set(
		"parameters/BlendSpace1D/blend_position",
		current_blend_speed
	)

	# COMBAT
	if combat_mode:

		# Movement relative to where the character faces (shared by axe and pistol)
		var local_vel = $Character.global_transform.basis.inverse() * velocity

		var target = Vector2(
			-local_vel.x,
			local_vel.z
		) / SPEED

		target = target.limit_length(1.0)

		# While slowed by the axe swing, keep the walk blend at full strength
		# (CombatBlend has no idle point, so a half-strength blend would look odd)
		if playback.get_current_node() == BLEND_NODE and target.length() > 0.01:
			target = target.normalized()

		combat_blend = combat_blend.move_toward(
			target,
			BLEND_ACCELERATION * delta
		)

		var moving = Vector2(velocity.x, velocity.z).length() > 0.1
		var current = playback.get_current_node()

		# PISTOL COMBAT: PistolIdle <-> PistolMotion, same idea as the axe
		if is_pistol_equipped():
			anim_tree.set("parameters/PistolMotion/blend_position", combat_blend)

			if moving and current == PISTOL_IDLE:
				playback.travel(PISTOL_MOTION)

			elif not moving and current == PISTOL_MOTION:
				playback.travel(PISTOL_IDLE)

			return

		# AXE COMBAT MOVEMENT
		anim_tree.set(
			"parameters/CombatMotion/blend_position",
			combat_blend
		)

		if moving and current == "CombatIdle":
			playback.travel("CombatMotion")

		elif not moving and current == "CombatMotion":
			playback.travel("CombatIdle")

		anim_tree.set(
			"parameters/CombatBlend/CombatMotion/blend_position",
			combat_blend
		)

		# FINISH LAYERED AXE ATTACK
		if current == BLEND_NODE:
			blend_attack_time += delta

			if blend_attack_time > 0.2 and not anim_tree.get(ONE_SHOT + "active"):
				playback.travel("CombatMotion")


func take_damage(amount: float):
	current_health -= amount
	current_health = clampf(current_health, 0.0, max_health)

	health_changed.emit(current_health, max_health)

	print("Player HP: ", current_health)


func heal(amount: float):
	current_health += amount
	current_health = clampf(current_health, 0.0, max_health)

	health_changed.emit(current_health, max_health)

	print("Player HP: ", current_health)


func _input(event):
	
	if event.is_action_pressed("ui_accept"):
		look_target.global_position = global_position + Vector3(2, 1.5, 0)
	
	if event.is_action_pressed("ui_accept"):
		take_damage(25)

	if event.is_action_pressed("ui_cancel"):
		heal(25)

func _process(delta):
	var target_influence := 1.0 if should_look_at_object else 0.0

	look_modifier.influence = move_toward(
		look_modifier.influence,
		target_influence,
		look_blend_speed * delta
	)

func _physics_process(delta: float) -> void:

	# GRAVITY
	if not is_on_floor():
		velocity += get_gravity() * delta

	# INPUT
	var input_dir := Input.get_vector(
		"move_right",
		"move_left",
		"move_backward",
		"move_forward"
	)

	var direction := (transform.basis * Vector3(
		input_dir.x, 0, input_dir.y
	)).normalized()

	# NO MOVEMENT DURING STANDING ATTACKS (axe swing or pistol shot)
	var current_state = playback.get_current_node()
	if current_state == ATTACK_NODE or current_state == PISTOL_SHOOT:
		direction = Vector3.ZERO

	# SPEED
	var current_speed = SPEED

	if Input.is_action_pressed("sprint") and not combat_mode:
		current_speed = SPRINT_SPEED

	# AXE SWING WHILE MOVING: slow down a bit (pistol is not affected)
	if current_state == BLEND_NODE:
		current_speed *= axe_swing_speed_multiplier

	# LOCK-ON VALIDATION
	if lock_target and (
		not is_instance_valid(lock_target)
		or not combat_mode
		or global_position.distance_to(lock_target.global_position) > lock_range * 1.5
	):
		lock_target = null

	# MOVEMENT
	if direction:
		velocity.x = direction.x * current_speed
		velocity.z = direction.z * current_speed

		if not lock_target:
			var target_angle = atan2(direction.x, direction.z)

			$Character.rotation.y = lerp_angle(
				$Character.rotation.y,
				target_angle,
				10.0 * delta
			)

	else:
		velocity.x = move_toward(velocity.x, 0, DECELERATION * delta)
		velocity.z = move_toward(velocity.z, 0, DECELERATION * delta)

	# FACE LOCKED ENEMY
	if lock_target:
		var to_target = lock_target.global_position - global_position
		var lock_angle = atan2(to_target.x, to_target.z)

		$Character.rotation.y = lerp_angle(
			$Character.rotation.y,
			lock_angle,
			turn_speed * delta
		)

	# PHYSICS AND ANIMATION
	move_and_slide()
	update_animation(delta)

func update_look_target():
	var closest_object: Area3D = null
	var closest_distance := INF

	for i in range(nearby_interactables.size() - 1, -1, -1):
		var object = nearby_interactables[i]

		if not is_instance_valid(object):
			nearby_interactables.remove_at(i)
			continue

		var distance = global_position.distance_to(object.global_position)

		if distance < closest_distance:
			closest_distance = distance
			closest_object = object

	if closest_object:
		look_target.global_position = closest_object.global_position
		should_look_at_object = true
	else:
		should_look_at_object = false
func reset_look_target():
	var forward = global_basis.z

	look_target.global_position = (
		global_position
		+ forward * 2.0
		+ Vector3.UP * 1.5
	)
	
func _on_interaction_detector_area_entered(area: Area3D):
	if area.is_in_group("interactable"):
		nearby_interactables.append(area)
		update_look_target()


func _on_interaction_detector_area_exited(area: Area3D):
	nearby_interactables.erase(area)
	update_look_target()
