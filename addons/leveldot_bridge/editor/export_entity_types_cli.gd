extends SceneTree
## Headless entity type export for CI / scripts (run `--import` once first so
## the project knows the LeveldotEntity class):
##   godot --headless --path <game> -s res://addons/leveldot_bridge/editor/export_entity_types_cli.gd
## Optional: -- <entities folder (res://leveldot/entities)> <output (res://leveldot/generated/entity_types.json)>
## Exit code 0 = the types file was written.

const TypesExport := preload("res://addons/leveldot_bridge/editor/entity_types_export.gd")
const Layout := preload("res://addons/leveldot_bridge/runtime/leveldot_layout.gd")

var _done := false


func _process(_d: float) -> bool:
	if _done:
		return true
	_done = true
	var args := OS.get_cmdline_user_args()
	var r := TypesExport.export_types(args[0] if args.size() > 0 else "", args[1] if args.size() > 1 else "")
	for entry: Dictionary in r.skipped:
		print("Leveldot ENTITY TYPES SKIPPED %s %s %s: %s" % [entry.scene, entry.kind, entry.name, entry.reason])
	for message: String in r.errors:
		printerr("Leveldot ENTITY TYPES ERROR " + message)
	if r.ok:
		print("Leveldot ENTITY TYPES OK: %d types -> %s" % [r.count, r.file])
	else:
		print("Leveldot ENTITY TYPES FAILED")
	quit(0 if r.ok else 1)
	return true
