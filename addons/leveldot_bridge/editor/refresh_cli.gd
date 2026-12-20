extends SceneTree
## Headless refresh for CI / scripts (run `--import` first so world.glb is imported):
##   godot --headless --path <game> -s res://addons/leveldot_bridge/editor/refresh_cli.gd -- res://leveldot/generated/levels/x [res://… more levels]
## Exit code 0 = every generated_world.tscn written. The game's after-refresh script (Project Settings >
## Leveldot Bridge > Refresh) runs here too; what it reports is printed as a warning.
## Play Level (the level editor's F5) adds `--play=<level id>` and `--result=<file>`: the
## file (outside the game) gets {"ok", "levels": [{"dir", "ok", "objects", "errors", "warnings"}],
## "play": PlayTarget.describe} as JSON; exit code 3 when the levels refreshed but the game cannot
## be started at that level (play.problem says why).

const LevelBuilder := preload("res://addons/leveldot_bridge/editor/level_builder.gd")
const Layout := preload("res://addons/leveldot_bridge/runtime/leveldot_layout.gd")
const PlayTarget := preload("res://addons/leveldot_bridge/editor/play_target.gd")


func _process(_d: float) -> bool:
	var dirs := PackedStringArray()
	var play := ""
	var result_file := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--play="):
			play = arg.substr(7)
		elif arg.begins_with("--result="):
			result_file = arg.substr(9)
		else:
			dirs.append(arg)
	if dirs.is_empty():
		printerr("usage: -- <res://level/generated folder> [more folders] [--play=<level id> --result=<file>]")
		quit(2)
		return true
	var ok := true
	var levels := []
	for dir in dirs:
		var r := LevelBuilder.refresh(dir)
		for e in r.errors:
			printerr("Leveldot REFRESH ERROR " + e)
		for w in r.warnings:
			printerr("Leveldot REFRESH WARNING " + w)
		print("Leveldot REFRESH %s: %d objects -> %s" % ["OK" if r.ok else "FAILED", r.object_count, r.scene_path])
		ok = ok and r.ok
		levels.append({"dir": dir, "ok": r.ok, "objects": r.object_count, "errors": Array(r.errors), "warnings": Array(r.warnings)})
	var code := 0 if ok else 1
	var answer := {"ok": ok, "levels": levels}
	if play != "" and ok:
		answer["play"] = PlayTarget.describe(play)
		if str(answer.play.problem) != "":
			printerr("Leveldot PLAY PROBLEM " + str(answer.play.problem))
			code = 3
		else:
			print("Leveldot PLAY SCENE %s" % (answer.play.scene if answer.play.scene != "" else "(main scene)"))
	if result_file != "":
		var file := FileAccess.open(result_file, FileAccess.WRITE)
		if file == null:
			printerr("Leveldot REFRESH ERROR cannot write %s" % result_file)
			code = maxi(code, 1)
		else:
			file.store_string(JSON.stringify(answer, "\t"))
			file.close()
	quit(code)
	return true
