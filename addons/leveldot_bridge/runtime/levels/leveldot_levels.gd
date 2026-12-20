class_name LeveldotLevels
extends Object
## Going from one level of the game to another.
##
## A Level Exit placed in the level editor calls `go_to` by itself; a game that
## only uses exits needs no code. What happens then:
##   1. `events.leaving(from_level, to_level)` is emitted;
##   2. the screen fades out while the other level loads in the background;
##   3. the level changes:
##        - the other level has a scene of the game of its own (a scene that
##          instances its generated_world.tscn): the game changes to that scene;
##        - it has none: the generated world of the level the player is in is
##          replaced, in the same place of the same scene, by the other one
##          (the player, the camera, the HUD stay);
##   4. the node in the group "player" is put on the Player Start the exit names
##      (its position and the way it faces), and
##      `events.started(level, world, start)` is emitted;
##   5. the screen fades in.
## A level opened on its own starts the same way from step 4, at its default
## Player Start. Levels without a Player Start are left alone.
##
## From game code:
##   LeveldotLevels.go_to_level(self, "Cellar")             # its default start
##   LeveldotLevels.go_to_level(self, "Cellar", "Stairs")   # a Player Start by name
##   LeveldotLevels.events.started.connect(func(level, world, start): ...)
##   LeveldotLevels.handler = func(request): ...; return true   # do the change yourself
##
## Settings (Project Settings > Leveldot Bridge > Levels): Change Mode (Automatic /
## Change Scene / Replace In Place), Fade Seconds, Place Player.
##
## Play Level (the level editor's F5) starts the game with user arguments
##   godot --path <game> [--scene <scene>] -- --leveldot-level=<level id> --leveldot-start=<Player Start id>
## The first level that starts then is that level (another one is left at once, as
## go_to does), at that Player Start ("" or unknown: the level's default start), and
## "Leveldot PLAY: ..." is printed. Without these arguments nothing changes.
## Levels are named by the id they have in the level editor; nothing here
## evaluates text.

const Layout := preload("../leveldot_layout.gd")
const LIST_SETTING := Layout.LIST_SETTING
const DEFAULT_LIST := Layout.LEVEL_LIST
const MODE_SETTING := "leveldot_bridge/levels/change_mode"
const MODE_AUTO := 0
const MODE_SCENE := 1
const MODE_IN_PLACE := 2
const FADE_SETTING := "leveldot_bridge/levels/fade_seconds"
const DEFAULT_FADE := 0.25
const PLACE_SETTING := "leveldot_bridge/levels/place_player"
## The group the player's node is in (the same one the sample entities look for).
const PLAYER_GROUP := "player"
const START_TYPE := "leveldot.player_start"
## A Level Exit ignores a player who is inside it this soon after a level
## started, until they walk out: a Player Start may stand in a doorway.
const ARRIVAL_GRACE_SECONDS := 1.0
## The gap left under the player's feet when it is put on a Player Start, so it
## starts just above the floor and settles on it, never inside it.
const FEET_CLEARANCE := 0.02
## How long (seconds of game time) a newly started level keeps watching for a player
## that joins the "player" group after the first frame (e.g. spawned by game code).
const LATE_PLACE_SECONDS := 1.0
const Transition := preload("level_transition.gd")
## Play Level's user arguments (after "--" on the command line).
const LEVEL_ARG := "--leveldot-level="
const START_ARG := "--leveldot-start="


class Events extends RefCounted:
	## A level is about to be left. Both are entries of the level list
	## ({"id", "name", ...}); `from_level` is {} when no level was running.
	signal leaving(from_level: Dictionary, to_level: Dictionary)
	## A level started: at the start of the game or after a change. `world` is
	## its generated world, `start` the Player Start used (null without any).
	signal started(level: Dictionary, world: Node3D, start: Node3D)


## Signals that outlive every scene: connect once, e.g. in an autoload.
static var events := Events.new()
## When set, it is asked first: `func(request: Dictionary) -> bool`. Return
## true when the game changed the level itself; false lets the bridge do it.
## `request`: {"from", "to" (level list entries), "start_id", "world" (the
## generated world being left, or null)}.
static var handler := Callable()

static var _list := []
static var _list_path := ""
static var _busy := false
static var _arrival := {}  # {"level_id", "start_id"}: the level that is loading
## Physics frame on which a level last started (game time: pause and --fixed-fps follow it).
static var _started_frame := -1000000
## Play Level's request ({"level", "start"}), read from the command line once; "used" once the
## first level started.
static var _launch := {}
static var _launch_read := false
static var _launch_used := false
## The level Play Level asked for while the game is on its way there ("" otherwise).
static var _launch_target := ""
## The bootstrap world's LeveldotIndex suspended while a Play Level redirect is in flight.
static var _redirect_index: Variant = null


## Every level of the game: the entries of the level list file ([] when the
## game has none yet).
static func levels() -> Array:
	var path := Layout.level_list()
	if path != _list_path:
		_list_path = path
		_list = []
		var resource: Resource = ResourceLoader.load(path) if ResourceLoader.exists(path) else null
		var found: Variant = resource.get("levels") if resource != null else null
		if found is Array:
			for entry: Variant in found:
				if entry is Dictionary:
					_list.append(entry)
	return _list


## Reads the level list file again on the next call (it is read once per run).
static func forget_list() -> void:
	_list_path = ""


## One level by its id or its name (exactly, else ignoring capital letters); {} when unknown.
static func level(id_or_name: String) -> Dictionary:
	var folded := {}
	for entry: Dictionary in levels():
		if entry.get("id") == id_or_name or entry.get("name") == id_or_name:
			return entry
		if folded.is_empty() and str(entry.get("name", "")).to_lower() == id_or_name.to_lower():
			folded = entry
	return folded


## The generated world `node` is in (the node that holds LeveldotIndex); when
## `node` is in none, the first one of the running scene; null without any.
static func world_of(node: Node) -> Node3D:
	var at := node
	while at != null:
		if at.has_node(^"LeveldotIndex"):
			return at as Node3D
		at = at.get_parent()
	var tree := _tree(node)
	if tree == null:
		return null
	var index := tree.root.find_child("LeveldotIndex", true, false)
	return index.get_parent() as Node3D if index != null else null


## The level a generated world shows: its entry of the level list, or
## {"id", "name"} when the list does not have it; {} for null.
static func level_of(world: Node) -> Dictionary:
	var index := world.get_node_or_null(^"LeveldotIndex") if world != null else null
	if index == null:
		return {}
	var id := str(index.get_meta("leveldot_source_project_id", ""))
	var entry := level(id) if id != "" else {}
	return entry if not entry.is_empty() else {"id": id, "name": str(index.get_meta("leveldot_level_name", ""))}


## True from the moment a change was asked for until the new level started.
static func is_changing() -> bool:
	return _busy


## Seconds of game time since a level last started (large before any did): physics
## frames, so a paused game or a game run with --fixed-fps counts the same.
static func seconds_since_start() -> float:
	return float(Engine.get_physics_frames() - _started_frame) / float(maxi(1, Engine.physics_ticks_per_second))


## Leaves for a level by its name or id, arriving at the Player Start called
## `start_name` ("" = the level's default start). `from`: any node of the
## running scene. False when the level is unknown or a change is under way.
static func go_to_level(from: Node, level_name_or_id: String, start_name := "") -> bool:
	var target := level(level_name_or_id)
	if target.is_empty():
		push_error("Leveldot: the game has no level \"%s\". %s" % [level_name_or_id, _list_hint()])
		return false
	var start_id: Variant = null
	if start_name != "":
		for start: Variant in target.get("starts", []):
			if start is Dictionary and (start.get("name") == start_name or start.get("id") == start_name):
				start_id = start.get("id")
		if start_id == null:
			push_warning("Leveldot: \"%s\" has no Player Start \"%s\"; its default start is used." % [target.get("name", ""), start_name])
	return go_to(from, {"level_id": target.get("id", ""), "level_name": target.get("name", ""), "start_id": start_id, "start_name": start_name})


## Leaves for a destination as a Level Exit stores it: {"level_id",
## "level_name", "start_id" (null = the default start), "start_name"}.
## [param before_leaving] runs once the change is accepted, before a custom handler
## or [signal LevelEvents.leaving] (a Level Exit announces Used there).
static func go_to(from: Node, destination: Dictionary, before_leaving := Callable()) -> bool:
	if _busy:
		return false
	var tree := _tree(from)
	if tree == null:
		return false
	var level_id := str(destination.get("level_id", ""))
	var world := world_of(from)
	var current := level_of(world)
	var target := level(level_id) if level_id != "" else {}
	var same: bool = world != null and level_id != "" and current.get("id") == level_id
	if target.is_empty():
		if not same:
			push_error("Leveldot: the level \"%s\" is not in this game. Export it from the level editor into the game. %s" % [destination.get("level_name", level_id), _list_hint()])
			return false
		target = current
	var start_id: Variant = destination.get("start_id")
	var request := {"from": current, "to": target, "start_id": start_id if start_id is String else "", "world": world}
	if before_leaving.is_valid():
		_busy = true  # a listener of "used" that asks for another change is refused: one change is under way
		before_leaving.call()
		_busy = false
	if world != null and (not is_instance_valid(world) or not world.is_inside_tree()):
		# freed or taken out of the tree (a listener of "used" did it): nothing is left to replace
		world = null
		request["world"] = null
		same = false
	if handler.is_valid() and handler.call(request) == true:
		return true
	if _busy:
		return true  # the handler started a change itself
	var mode := int(Layout.setting(MODE_SETTING, MODE_AUTO))
	var scene := str(target.get("scene", ""))
	var world_path := str(target.get("world", ""))
	if mode == MODE_AUTO:
		mode = MODE_SCENE if scene != "" else MODE_IN_PLACE
	if world == null:
		mode = MODE_SCENE  # nothing to replace: the level becomes the scene
	request["same"] = same
	request["in_place"] = mode == MODE_IN_PLACE
	request["path"] = world_path if mode == MODE_IN_PLACE or scene == "" else scene
	request["scene"] = scene
	request["fade"] = maxf(0.0, float(Layout.setting(FADE_SETTING, DEFAULT_FADE)))
	_busy = true
	events.leaving.emit(current, target)
	var transition := Transition.new()
	tree.root.add_child(transition)
	transition.run(request, {"expect": _expect, "arrived": _has_arrived, "teleport": _teleport, "done": _done})
	return true


## The Player Starts of a generated world, in the order of the level:
## [{"id", "name", "default", "node"}], exactly one of them the default.
static func starts(world: Node) -> Array:
	var out := []
	var index := world.get_node_or_null(^"LeveldotIndex") if world != null else null
	if index == null or not index.has_meta("leveldot_objects"):
		return out
	var objects: Dictionary = index.get_meta("leveldot_objects")
	var marked := -1
	for id: Variant in objects:
		var entry: Variant = objects[id]
		if not entry is Dictionary or entry.get("type_id") != START_TYPE:
			continue
		var node := world.get_node_or_null(entry.get("path", NodePath(""))) as Node3D
		if node == null:
			continue
		var values: Variant = node.get("entity_properties")
		if marked < 0 and values is Dictionary and values.get("default_start") == true:
			marked = out.size()
		out.append({"id": str(id), "name": str(entry.get("name", "")), "default": false, "node": node})
	if not out.is_empty():
		out[maxi(marked, 0)].default = true
	return out


## The Player Start `start_id` of a generated world ("" or an unknown id = its
## default start); null when the level has none. Pass `warn = true` (level-start
## paths) to warn when an explicit `start_id` is not found.
static func start_node(world: Node, start_id := "", warn := false) -> Node3D:
	var fallback: Node3D = null
	for start: Dictionary in starts(world):
		if start.id == start_id:
			return start.node
		if start.default:
			fallback = start.node
	if warn and start_id != "" and fallback != null:
		var lname := str(level_of(world).get("name", ""))
		var label := "\"%s\"" % lname if lname != "" else "the level"
		push_warning("Leveldot: %s has no Player Start \"%s\"; its default start is used." % [label, start_id])
	return fallback


## The node to place on a Player Start: prefers a CharacterBody3D in the "player"
## group, then any other PhysicsBody3D (e.g. RigidBody3D), then the first Node3D,
## so a camera or wrapper in the same group is not moved instead of the body.
static func _find_player(tree: SceneTree) -> Node3D:
	if tree == null:
		return null
	var body: Node3D = null
	var fallback: Node3D = null
	for candidate in tree.get_nodes_in_group(PLAYER_GROUP):
		if candidate is CharacterBody3D:
			return candidate as Node3D
		if body == null and candidate is PhysicsBody3D:
			body = candidate as Node3D
		elif fallback == null and candidate is Node3D:
			fallback = candidate as Node3D
	return body if body != null else fallback


## Puts the player on a Player Start: position, the way it faces (around the
## up axis only) and no leftover speed. The start's position is where the
## player's feet go (the base of its box in the level editor): the player is
## raised so that the bottom of its collision shapes stands there, whether its
## origin is at its feet or in the middle of a capsule. `player`: the node to
## move; by default prefers a physics body in the group "player". Returns the
## start used, or null when the level has none or there is no player.
static func place_player(world: Node, start_id := "", player: Node3D = null) -> Node3D:
	return _place_on_start(world, start_node(world, start_id, false), player)


## Places `player` (or the preferred node in PLAYER_GROUP) on an already-resolved `start`.
static func _place_on_start(world: Node, start: Node3D, player: Node3D = null) -> Node3D:
	if start == null:
		return null
	if player == null and world != null and world.is_inside_tree():
		player = _find_player(world.get_tree())
	if player == null:
		return null
	var facing := start.global_transform.basis.orthonormalized()
	var forward := -facing.z
	player.global_position = start.global_position + Vector3.UP * (feet_height(player) + FEET_CLEARANCE)
	if absf(forward.y) < 0.999:
		player.global_rotation = Vector3(0.0, atan2(-forward.x, -forward.z), 0.0)
	if player is CharacterBody3D:
		(player as CharacterBody3D).velocity = Vector3.ZERO
	elif player is RigidBody3D:
		(player as RigidBody3D).linear_velocity = Vector3.ZERO
		(player as RigidBody3D).angular_velocity = Vector3.ZERO
	player.reset_physics_interpolation()
	return start


## Attempts late placement on an already-resolved Player Start id without re-warning.
static func _try_late_place(world: Node, start_id: String) -> bool:
	var start := start_node(world, start_id, false)
	if _place_on_start(world, start) == null:
		return false
	_started_frame = Engine.get_physics_frames()  # a player arriving late gets the exits' arrival grace too
	return true


## One clear warning when a level has a Player Start but no 3D node joined PLAYER_GROUP.
static func _warn_no_player(start_name: String) -> void:
	var label := " \"%s\"" % start_name if start_name != "" else ""
	push_warning("Leveldot: Player Start%s found, but no 3D node (Node3D) in group \"%s\" — add your player to the \"%s\" group (or turn Place Player off to place it yourself with LeveldotLevels.start_node)." % [label, PLAYER_GROUP, PLAYER_GROUP])


## How far the player's origin is above the bottom of its collision shapes (0 when
## it has none, or when its shapes reach no lower than its origin): the lift that
## stands it on a floor instead of sinking it into one.
static func feet_height(player: Node3D) -> float:
	var lowest := INF
	for shape_node in _player_shapes(player):
		var shape: Shape3D = shape_node.shape
		var mesh: Mesh = shape.get_debug_mesh() if shape != null else null
		var box := mesh.get_aabb() if mesh != null else AABB()
		if box.size == Vector3.ZERO:
			continue
		var to_world := shape_node.global_transform
		for i in 8:
			lowest = minf(lowest, (to_world * box.get_endpoint(i)).y)
	if lowest == INF:
		return 0.0
	return maxf(0.0, player.global_position.y - lowest)


## The enabled collision shapes that move with the player: its own when it is a
## body, else those of the bodies under it (not those of areas, e.g. a hitbox
## sensor, nor of other bodies' children).
static func _player_shapes(player: Node3D) -> Array[CollisionShape3D]:
	var out: Array[CollisionShape3D] = []
	var bodies: Array[Node] = [player]
	if not player is PhysicsBody3D:
		bodies = player.find_children("*", "PhysicsBody3D", true, false)
	for body in bodies:
		for child in body.get_children():
			if child is CollisionShape3D and not (child as CollisionShape3D).disabled:
				out.append(child)
	return out


## Play Level's request from `args` (the user arguments): {"level", "start"} with the ids
## given, {} when neither is there.
static func parse_launch_args(args: PackedStringArray) -> Dictionary:
	var out := {}
	for arg in args:
		if arg.begins_with(LEVEL_ARG):
			out["level"] = arg.substr(LEVEL_ARG.length()).strip_edges()
		elif arg.begins_with(START_ARG):
			out["start"] = arg.substr(START_ARG.length()).strip_edges()
	if not out.is_empty():
		out["level"] = str(out.get("level", ""))
		out["start"] = str(out.get("start", ""))
	return out


## The level and Player Start the game was started at by Play Level: {"level", "start"}, or {}
## for a game started any other way. Only a game run by Godot itself (an editor build, as Play
## Level runs it) reads them: an exported game ignores the arguments.
static func launch_request() -> Dictionary:
	if not _launch_read:
		_launch_read = true
		_launch = parse_launch_args(OS.get_cmdline_user_args()) if OS.has_feature("editor") else {}
	return _launch


## Called by a generated world before its first physics step (runtime/world_index.gd).
## Returns {"redirecting": bool, "pending_place": bool, "start_id": String, "start_name": String}.
static func _world_started(index: Node) -> Dictionary:
	var result := {"redirecting": false, "pending_place": false, "start_id": "", "start_name": ""}
	var world := index.get_parent() as Node3D
	if world == null:
		return result
	var id := str(index.get_meta("leveldot_source_project_id", ""))
	var start_id := ""
	var launched := false
	if not _arrival.is_empty() and _arrival.get("level_id") == id:
		start_id = str(_arrival.get("start_id", ""))
		_arrival = {}
		launched = _launch_target == id
	elif not _launch_used and not launch_request().is_empty():
		# the first level of a game started by Play Level
		_launch_used = true
		var wanted := str(_launch.level)
		if wanted != "" and wanted != id:
			if not level(wanted).is_empty():
				_launch_target = wanted
				var asked: Variant = _launch.start if _launch.start != "" else null
				_launch_redirect.call_deferred(index, {"level_id": wanted, "level_name": "", "start_id": asked, "start_name": ""})
				result["redirecting"] = true
				return result  # the level asked for starts instead of this one; caller suspends bootstrap reactions
			push_warning("Leveldot: Play Level asked for the level %s, which is not in this game's level list; the game starts as it is. %s" % [wanted, _list_hint()])
		else:
			start_id = str(_launch.start)
			launched = true
	_started_frame = Engine.get_physics_frames()
	var start := start_node(world, start_id, true)
	var resolved_id := ""
	var resolved_name := ""
	for one: Dictionary in starts(world):
		if one.node == start:
			resolved_id = str(one.id)
			resolved_name = str(one.name)
			break
	if start != null and Layout.setting(PLACE_SETTING, true) == true:
		if _place_on_start(world, start) == null:
			result["pending_place"] = true
			result["start_id"] = resolved_id
			result["start_name"] = resolved_name
	if launched:
		_launch_target = ""
		_say_launched(world, id, start_id, start, resolved_id, resolved_name)
	events.started.emit(level_of(world), world, start)
	return result


## Play Level's way from the level the game started in to the one asked for. When the game cannot
## leave (a level change is under way, the tree is gone, a custom handler stays on the same world,
## or the transition fails) it resumes the bootstrap world's dispatcher and forgets the target.
static func _launch_redirect(from: Variant, destination: Dictionary) -> bool:
	var node: Node = from as Node if is_instance_valid(from) else null
	_redirect_index = node
	if go_to(node, destination):
		if not _busy:
			# A custom handler returned true without starting a Transition: if it kept the bootstrap
			# world alive, resume it on the next deferred tick so its logic is not stuck suspended.
			_resume_redirect.call_deferred(node)
		return true
	_redirect_index = null
	_resume_redirect(node)
	push_warning("Leveldot: Play Level could not take the game to the level %s (a level change was under way or the game was closing); the game stays where it started." % destination.get("level_id", ""))
	_launch_target = ""
	return false


static func _resume_redirect(from: Variant) -> void:
	if is_instance_valid(from) and from is Node:
		var node := from as Node
		if not node.is_queued_for_deletion() and node.is_inside_tree() and node.has_method("_end_redirect"):
			node.call("_end_redirect")


## The line Play Level's checks (and the game's output) read: the level and start the game began at.
static func _say_launched(world: Node, id: String, _start_id: String, start: Node3D, used := "", used_name := "") -> void:
	if start != null and used == "":
		for one: Dictionary in starts(world):
			if one.node == start:
				used = str(one.id)
				used_name = str(one.name)
	var name := str(level_of(world).get("name", ""))
	print("Leveldot PLAY: level \"%s\" (%s) at %s" % [name, id, ("Player Start \"%s\" (%s)" % [used_name, used]) if start != null else "no Player Start"])


static func _expect(level_id: String, start_id: String) -> void:
	_arrival = {"level_id": level_id, "start_id": start_id}


static func _has_arrived() -> bool:
	return _arrival.is_empty()


## A destination in the level the player is already in.
static func _teleport(world: Node3D, start_id: String) -> void:
	_started_frame = Engine.get_physics_frames()
	var start := start_node(world, start_id, true)
	if Layout.setting(PLACE_SETTING, true) == true:
		_place_on_start(world, start)
	events.started.emit(level_of(world), world, start)


static func _done() -> void:
	_arrival = {}
	_busy = false
	var bootstrap: Variant = _redirect_index
	_redirect_index = null
	if bootstrap != null:
		_resume_redirect(bootstrap)


static func _tree(node: Node) -> SceneTree:
	if node != null and node.is_inside_tree():
		return node.get_tree()
	return Engine.get_main_loop() as SceneTree


static func _list_hint() -> String:
	if levels().is_empty():
		return "(The game has no level list yet: open it in the Godot editor once, so the Leveldot Bridge writes %s.)" % Layout.level_list()
	return ""
