extends CanvasLayer
## One change of level, start to finish. LeveldotLevels.go_to adds this
## node under the scene tree's root, where it outlives the scene it replaces:
## it fades the screen out, loads the other level in the background, changes
## the scene or replaces the generated world, waits until the new level has
## started (its player is placed then), fades in and removes itself.
## It knows nothing of LeveldotLevels: `hooks` are the calls back into it.

## How many frames the new level gets to start before the change is given up.
const START_FRAMES := 240

var _cover := ColorRect.new()


func _init() -> void:
	name = "Leveldot_LevelTransition"
	layer = 128
	process_mode = Node.PROCESS_MODE_ALWAYS
	_cover.color = Color(0, 0, 0, 0)
	_cover.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_cover.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_cover)


## `request`: what LeveldotLevels.go_to built ({"to", "start_id", "world", "same",
## "in_place", "path", "fade"}). `hooks`: {"expect", "arrived", "teleport", "done"}.
func run(request: Dictionary, hooks: Dictionary) -> void:
	var fade := float(request.get("fade", 0.0))
	await _fade(1.0, fade)
	if not is_inside_tree():
		(hooks.done as Callable).call()  # taken out of the tree meanwhile: the change is over, not stuck
		queue_free()
		return
	var problem: String = await _change(request, hooks)
	if problem != "":
		push_error("Leveldot: " + problem)
	(hooks.done as Callable).call()
	await _fade(0.0, fade)
	queue_free()


func _fade(alpha: float, seconds: float) -> void:
	if seconds <= 0.0:
		_cover.color.a = alpha
		return
	# Real time, one frame at a time, off the scene tree's own frame signal: a tween bound to this node
	# never finishes when the node leaves the tree, and one scaled by Engine.time_scale stalls at 0.
	var tree := get_tree()
	var from := _cover.color.a
	var start := Time.get_ticks_msec()
	while tree != null:
		var progress := float(Time.get_ticks_msec() - start) / 1000.0 / seconds
		if progress >= 1.0:
			break
		_cover.color.a = lerpf(from, alpha, progress)
		await tree.process_frame
		if not is_instance_valid(self):
			return
	_cover.color.a = alpha


## "" when the level changed, else what went wrong (the old level is kept
## whenever that is still possible).
func _change(request: Dictionary, hooks: Dictionary) -> String:
	var tree := get_tree()
	var world: Variant = request.get("world")
	var start_id := str(request.get("start_id", ""))
	# An exit asks from inside a physics callback (a body entered its box):
	# nothing of the level may be moved or removed before that is over.
	await tree.process_frame
	if request.get("same") == true:
		if is_instance_valid(world) and (world as Node).is_inside_tree():
			(hooks.teleport as Callable).call(world, start_id)
			return ""
		return "the level \"%s\" was removed from the game while the change was under way, so the player was not moved to its Player Start." % request.get("to", {}).get("name", "")
	var path := str(request.get("path", ""))
	var to: Dictionary = request.get("to", {})
	if path == "" or not ResourceLoader.exists(path):
		return "the level \"%s\" has no scene to load (%s). Refresh it on the Leveldot screen of the Godot editor." % [to.get("name", ""), path]
	var loading := ResourceLoader.load_threaded_request(path)
	if loading != OK:
		return "cannot load %s (%s)." % [path, error_string(loading)]
	# A load that is still making progress is waited for (no time limit); a failed or invalid one ends
	# the loop. load_threaded_get is always called, which releases the request.
	while ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await tree.process_frame
	var packed := ResourceLoader.load_threaded_get(path) as PackedScene
	if packed == null:
		return "%s did not load as a scene." % path
	(hooks.expect as Callable).call(str(to.get("id", "")), start_id)
	if request.get("in_place") == true and is_instance_valid(world) and (world as Node).is_inside_tree() and (world as Node).get_parent() != null:
		var old := world as Node3D
		var instance := packed.instantiate()
		var fresh := instance as Node3D
		if fresh == null:
			if instance != null:
				instance.free()
			return "%s is not a 3D scene." % path
		var parent := old.get_parent()
		var at := old.get_index()
		var was_scene := tree.current_scene == old
		fresh.name = old.name
		fresh.transform = old.transform
		old.name = str(old.name) + "_leaving"
		parent.remove_child(old)
		old.queue_free()
		parent.add_child(fresh)
		parent.move_child(fresh, at)
		if was_scene:
			tree.current_scene = fresh
	else:
		if request.get("in_place") == true:
			# the world to replace is gone (a listener removed it): the level takes the game's scene
			# the level has, else its generated world becomes the scene
			var own := str(request.get("scene", ""))
			if own != "" and own != path and ResourceLoader.exists(own):
				var own_packed := ResourceLoader.load(own) as PackedScene
				if own_packed != null:
					packed = own_packed
		var changed := tree.change_scene_to_packed(packed)
		if changed != OK:
			return "cannot change to %s (%s)." % [path, error_string(changed)]
	for frame in START_FRAMES:
		if (hooks.arrived as Callable).call() == true:
			return ""
		await tree.process_frame
	return "%s was loaded, but the level \"%s\" did not start in it: the scene has no generated world of that level. Refresh the level and check its scene on the Leveldot screen." % [path, to.get("name", "")]
