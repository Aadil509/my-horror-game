extends "../leveldot_entity.gd"
## Moves the group it stands in, without game code: a door that opens, an elevator between floors,
## a platform that rides back and forth, an obstacle that spins. Put it inside a Moving group, then
## connect open / close / toggle (or start / stop) and opened / closed from the level's logic.
## It writes the group's transform itself, in `_physics_process` before the characters move.

const LEVELDOT_CATEGORY := "Level"
const LEVELDOT_EDITOR_SIZE := Vector3(0.4, 0.4, 0.4)
## Each command and announcement is offered in the modes where it does something: a spinner's list has no open.
## start and stop work in every mode (in move mode they pause and resume a trip), so they are never hidden.
const LEVELDOT_SHOWN_WHEN := {
	"open": {"mode": ["move"]},
	"close": {"mode": ["move"]},
	"toggle": {"mode": ["move"]},
	"move_to_stop": {"mode": ["move"]},
	"move_next": {"mode": ["move"]},
	"move_previous": {"mode": ["move"]},
	"arrived": {"mode": ["move", "ping_pong"]},
	"opened": {"mode": ["move", "ping_pong"]},
	"closed": {"mode": ["move", "ping_pong"]},
}

const MODES := ["move", "ping_pong", "spin"]
const EPSILON := 0.000001

## It came to rest at a stop; carries the stop's number (0 = where the group was built).
signal arrived(stop_index: int)
## It came to rest at the last stop.
signal opened
## It came to rest at stop 0.
signal closed
## It set off on a trip, or began moving (ping_pong, spin).
signal started

## move: goes between its stops when told (door, elevator). ping_pong: rides to the last stop and back again and again (platform). spin: turns on and on (obstacle).
@export_enum("move", "ping_pong", "spin") var mode := "move"
## How far the group travels from where it was built to its last stop, in metres along X / Y / Z (inside another group: along that group's axes).
@export var offset := Vector3(0.0, 3.0, 0.0)
## How far the group turns from where it was built to its last stop, in degrees about its pivot. A door: 90 about Y.
@export var rotation_offset_degrees := Vector3.ZERO
## Number of resting places, the built pose included; more than 2 spaces them evenly (the floors of an elevator).
@export_range(2, 64) var stops := 2
## Seconds one trip from a stop to the next takes.
@export_range(0.05, 3600.0, 0.01) var duration := 2.0
## smooth: starts and ends gently. linear: the same speed all the way.
@export_enum("linear", "smooth") var easing := "smooth"
## The stop it waits at when the level starts (0 = where it was built).
@export_range(0, 63) var initial_stop := 0
## ping_pong: seconds it rests at each end before turning round.
@export_range(0.0, 3600.0, 0.01) var wait_time := 1.0
## spin: degrees per second about X / Y / Z of the group's pivot.
@export var spin_degrees_per_second := Vector3(0.0, 90.0, 0.0)
## ping_pong and spin: start moving when the level starts. Off: waits for start.
@export var autostart := true
## Off: ignores every command until it performs enable.
@export var enabled := true

var _group: Node3D
var _rest := Transform3D.IDENTITY  # the group's transform when the level started
var _position_in_stops := 0.0  # continuous: 0 = built pose, stops - 1 = last stop
var _target_stop := 0
var _moving := false  # a trip towards _target_stop is on
var _paused := false  # stop in move mode
var _running := false  # ping_pong / spin are going
var _direction := 1
var _wait_left := 0.0
var _spin_angle := Vector3.ZERO
var _dirty := true
var _announce_start := false
var _start_context := {}  # the cause of the command that set the ride off, answered by started
var _trip_context := {}  # the cause of the running trip, handed to arrived / opened / closed


## Goes to the last stop (the door opens, the elevator goes up). Refused outside move mode; a disabled mover accepts and ignores it.
func open() -> bool:
	if _ignored():
		return true
	return _go_to(_last_stop())


## Goes back to stop 0, where the group was built. Refused outside move mode; a disabled mover accepts and ignores it.
func close() -> bool:
	if _ignored():
		return true
	return _go_to(0)


## Opens when it is closed or on the way back, closes otherwise. Refused outside move mode; a disabled mover accepts and ignores it.
func toggle() -> bool:
	if _ignored():
		return true
	return _go_to(_last_stop() if _target_stop == 0 else 0)


## Goes to the stop with this number (0 = built pose). Refused outside move mode and for a number out of range; a disabled mover accepts and ignores it.
func move_to_stop(stop_index: int) -> bool:
	if stop_index < 0 or stop_index > _last_stop():
		return false
	if _ignored():
		return true
	return _go_to(stop_index)


## Goes one stop further (stays at the last). Refused outside move mode; a disabled mover accepts and ignores it.
func move_next() -> bool:
	if _ignored():
		return true
	return _go_to(mini(_target_stop + 1, _last_stop()))


## Goes one stop back (stays at stop 0). Refused outside move mode; a disabled mover accepts and ignores it.
func move_previous() -> bool:
	if _ignored():
		return true
	return _go_to(maxi(_target_stop - 1, 0))


## ping_pong and spin: starts (or resumes) the ride or the spin. move: resumes a trip that stop paused. A disabled mover ignores it.
func start() -> void:
	if _ignored():
		return
	if mode == "move":
		var resumed := _paused and _moving
		_paused = false  # before announcing: a listener that calls stop() must find it paused again, not overwritten
		if resumed:
			emit_in_context(_trip_context, _emit_started)
	elif not _running:
		_running = true
		_announce_start = true
		_start_context = current_context()  # started continues the chain of what set the ride off


## ping_pong and spin: stops the ride or the spin where it is. move: pauses the trip under way (start resumes it). A disabled mover ignores it.
func stop() -> void:
	if _ignored():
		return
	if mode == "move":
		_paused = true
	else:
		_running = false


## Lets the mover obey commands again; a ride or spin with autostart sets off again.
func enable() -> void:
	enabled = true
	if mode != "move" and autostart and not _running and _group != null:
		_running = true
		_announce_start = true
		_start_context = current_context()  # started continues the chain of what set the ride off


## Freezes the mover where it is. Its commands are accepted (not refused) and ignored until enable.
func disable() -> void:
	enabled = false


func _ready() -> void:
	process_physics_priority = -10  # before CharacterBody3D.move_and_slide reads the platform's velocity
	_clamp_settings()
	_group = _find_group()
	if _group == null:
		set_physics_process(false)
		return
	_rest = _group.transform
	_position_in_stops = float(initial_stop)
	_target_stop = initial_stop
	_direction = -1 if initial_stop == _last_stop() else 1
	_running = autostart and enabled and mode != "move"
	_announce_start = _running
	set_physics_process(true)


func _physics_process(delta: float) -> void:
	if _group == null or not is_finite(delta) or delta < 0.0:
		return
	if _announce_start:
		_announce_start = false
		var cause := _start_context
		_start_context = {}
		emit_in_context(cause, func() -> void: started.emit())
	if enabled:
		match mode:
			"move": _step_move(delta)
			"ping_pong": _step_ping_pong(delta)
			"spin": _step_spin(delta)
	if _dirty:
		_dirty = false
		_group.transform = _pose()


# ------------------------------------------------------------- helpers

## Limits are enforced here, not by @export_range, which only guides the editor's fields; the math below
## reads stops and duration through _last_stop() and a guard, so game code changing them later cannot break it.
func _clamp_settings() -> void:
	if not mode in MODES:
		mode = "move"
	if easing != "linear":
		easing = "smooth"
	stops = clampi(stops, 2, 64)
	initial_stop = clampi(initial_stop, 0, stops - 1)
	duration = clampf(duration, 0.05, 3600.0) if is_finite(duration) else 2.0
	wait_time = clampf(wait_time, 0.0, 3600.0) if is_finite(wait_time) else 1.0
	if not offset.is_finite():
		offset = Vector3(0.0, 3.0, 0.0)
	if not rotation_offset_degrees.is_finite():
		rotation_offset_degrees = Vector3.ZERO
	if not spin_degrees_per_second.is_finite():
		spin_degrees_per_second = Vector3(0.0, 90.0, 0.0)


## The last stop's number, with `stops` held to its 2 .. 64 limits.
func _last_stop() -> int:
	return clampi(stops, 2, 64) - 1


## True while a command has nothing to do: disabled, or no Moving group to move. Such a command is accepted and ignored, not refused.
func _ignored() -> bool:
	return not enabled or _group == null


## Sends the group to `stop_index` (a trip held by stop starts again); false outside move mode.
func _go_to(stop_index: int) -> bool:
	if mode != "move":
		return false
	if _ignored():
		return true
	var from_rest := not _moving or _paused
	_paused = false
	if stop_index == _target_stop and not _moving:
		return true  # already there
	_target_stop = stop_index
	_trip_context = current_context()
	_moving = absf(_position_in_stops - float(stop_index)) > EPSILON
	if _moving and from_rest:
		started.emit()
	return true


## The nearest ancestor that is a group node of the level's index; null (with one warning)
## when there is none or no group on the way up moves.
func _find_group() -> Node3D:
	var index := get_world_index()
	var records: Dictionary = index.get_meta("leveldot_groups", {}) if index != null else {}
	var nodes := {}
	if index != null:
		for id: String in index.get_group_ids():
			var node: Node3D = index.get_group(id)
			if node != null:
				nodes[node] = id
	var current := get_parent()
	while current != null:
		if nodes.has(current):
			if _group_moves(records, nodes[current]):
				return current as Node3D
			break
		current = current.get_parent()
	push_warning("Leveldot Mover %s: it is not inside a Moving group, so it moves nothing. In the level editor set the group's Motion to Moving and put the Mover in it." % get_entity_id())
	return null


func _group_moves(records: Dictionary, id: String) -> bool:
	var seen := {}
	while id != "" and records.has(id) and not seen.has(id):
		seen[id] = true
		if str(records[id].get("motion", "static")) == "moving":
			return true
		id = str(records[id].get("parent_id", ""))
	return false


## The group's transform for the current position (move, ping_pong) or spin angle.
func _pose() -> Transform3D:
	var result := _rest
	if mode == "spin":
		result.basis = _rest.basis * Basis.from_euler(_radians(_spin_angle))
		return result
	var f := _fraction()
	result.origin = _rest.origin + offset * f
	result.basis = _rest.basis * Basis.from_euler(_radians(rotation_offset_degrees) * f)
	return result


## How far along the whole way (0 .. 1) the group is: each leg eases on its own.
func _fraction() -> float:
	var leg := clampi(int(floorf(_position_in_stops)), 0, _last_stop() - 1)
	var t := clampf(_position_in_stops - float(leg), 0.0, 1.0)
	if easing == "smooth":
		t = t * t * (3.0 - 2.0 * t)
	return (float(leg) + t) / float(_last_stop())


func _step_move(delta: float) -> void:
	if not _moving or _paused:
		return
	if _advance(float(_target_stop), delta):
		_moving = false
		var context := _trip_context
		_trip_context = {}
		_announce_arrival(_target_stop, context)


## Moves _position_in_stops towards `goal` at one leg per `duration`; true on arrival.
func _advance(goal: float, delta: float) -> bool:
	var step := delta / (maxf(duration, 0.05) if is_finite(duration) else 2.0)
	var gap := goal - _position_in_stops
	_dirty = true
	if absf(gap) <= step + EPSILON:
		_position_in_stops = goal
		return true
	_position_in_stops += step * signf(gap)
	return false


func _step_ping_pong(delta: float) -> void:
	if not _running:
		return
	if _wait_left > 0.0:
		_wait_left -= delta
		return
	var goal := float(_last_stop()) if _direction > 0 else 0.0
	if _advance(goal, delta):
		_wait_left = maxf(wait_time, 0.0) if is_finite(wait_time) else 0.0
		_direction = -_direction
		_announce_arrival(int(goal), {})


func _step_spin(delta: float) -> void:
	if not _running:
		return
	var turn := spin_degrees_per_second * delta
	_spin_angle = Vector3(fmod(_spin_angle.x + turn.x, 360.0), fmod(_spin_angle.y + turn.y, 360.0), fmod(_spin_angle.z + turn.z, 360.0))
	_dirty = true


## Announces a rest at a stop as a consequence of `context` (the command that sent it there, {} for a ride).
func _announce_arrival(stop_index: int, context: Dictionary) -> void:
	if _dirty:  # the group is at the stop before anyone is told it is
		_dirty = false
		_group.transform = _pose()
	emit_in_context(context, _emit_arrival.bind(stop_index))


func _emit_started() -> void:
	started.emit()


func _emit_arrival(stop_index: int) -> void:
	arrived.emit(stop_index)
	if stop_index == _last_stop():
		opened.emit()
	if stop_index == 0:
		closed.emit()


static func _radians(degrees: Vector3) -> Vector3:
	return Vector3(deg_to_rad(degrees.x), deg_to_rad(degrees.y), deg_to_rad(degrees.z))
