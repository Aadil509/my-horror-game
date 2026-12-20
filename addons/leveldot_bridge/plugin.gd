@tool
extends EditorPlugin
## Exports from the level editor are refreshed automatically (editor/auto_refresh.gd):
## after Export, switching to Godot is enough. The Leveldot screen (editor/leveldot_screen.gd),
## beside 2D / 3D / Script at the top of the editor, shows the levels, the game's entity types
## and the bridge's settings, and is where a new entity type or particle effect is made.
## Project > Tools > Leveldot lists the bridge's commands from the screen's command table
## (editor/screen_commands.gd TOOLS): Open Leveldot Screen, Refresh Level… (pick a level.json inside an
## export folder), Refresh Last Level, Refresh All Levels, Export Entity Types, New Entity…, New
## Effect…, Settings.
## The entities of a generated scene are drawn in the 3D view by editor/entity_preview.gd,
## with effect particles and a type's own meshes.
const LevelBuilder := preload("res://addons/leveldot_bridge/editor/level_builder.gd")
const AutoRefresh := preload("res://addons/leveldot_bridge/editor/auto_refresh.gd")
const EngineCompat := preload("res://addons/leveldot_bridge/editor/engine_compat.gd")
const LevelRegistry := preload("res://addons/leveldot_bridge/editor/level_registry.gd")
const Layout := preload("res://addons/leveldot_bridge/runtime/leveldot_layout.gd")
## The submenu of Project > Tools.
const MENU_NAME := "Leveldot"
const LAST_SECTION := "leveldot_bridge"
const LAST_KEY := "last_level"
const LOG_SETTING := "leveldot_bridge/debug/log_events"
## Writes the entity types of this project (scenes whose root script extends
## LeveldotEntity) for the level editor: Entity Catalog > Import from Godot….
const EntityTypesExport := preload("res://addons/leveldot_bridge/editor/entity_types_export.gd")
const Commands := preload("res://addons/leveldot_bridge/editor/screen_commands.gd")
const PhysicsRuntime := preload("res://addons/leveldot_bridge/runtime/leveldot_physics.gd")
const LevelNavigation := preload("res://addons/leveldot_bridge/editor/level_navigation.gd")
const StepSlopes := preload("res://addons/leveldot_bridge/editor/step_slopes.gd")
const Screen := preload("res://addons/leveldot_bridge/editor/leveldot_screen.gd")
const ScreenUI := preload("res://addons/leveldot_bridge/editor/screen_ui.gd")
const ToolbarStatus := preload("res://addons/leveldot_bridge/editor/toolbar_status.gd")
## The entities of a generated scene drawn in the 3D view: a gizmo, never a node.
const EntityPreview := preload("res://addons/leveldot_bridge/editor/entity_preview.gd")
## Gives the meshes of an imported world.glb their lightmap size.
const LightmapImport := preload("res://addons/leveldot_bridge/editor/lightmap_import.gd")

var _dialog: EditorFileDialog
var _lightmap_import: LightmapImport
var _preview: EntityPreview
var _auto: AutoRefresh
var _screen: Screen
var _toolbar_status: ToolbarStatus
## Project > Tools > Leveldot
var _tools: PopupMenu


func _enter_tree() -> void:
	# first: it runs on every import, the command line's --import included
	_lightmap_import = LightmapImport.new()
	add_scene_post_import_plugin(_lightmap_import)
	# Project Settings > Leveldot Bridge > Debug > Log Events (0.7.1): every delivered
	# connection is printed while the game runs.
	if not ProjectSettings.has_setting(LOG_SETTING):
		ProjectSettings.set_setting(LOG_SETTING, false)
	ProjectSettings.set_initial_value(LOG_SETTING, false)
	ProjectSettings.set_as_basic(LOG_SETTING, true)
	ProjectSettings.add_property_info({"name": LOG_SETTING, "type": TYPE_BOOL})
	# Project Settings > Leveldot Bridge > Physics: how characters press and push Physics Bodies.
	for setting: Array in [[PhysicsRuntime.PLAYER_MASS_SETTING, PhysicsRuntime.DEFAULT_PLAYER_MASS, "0,1000,0.1,or_greater,suffix:kg"],
			[PhysicsRuntime.PUSH_FORCE_SETTING, PhysicsRuntime.DEFAULT_PUSH_FORCE, "0,10000,1,or_greater,suffix:N"]]:
		if not ProjectSettings.has_setting(setting[0]):
			ProjectSettings.set_setting(setting[0], setting[1])
		ProjectSettings.set_initial_value(setting[0], setting[1])
		ProjectSettings.set_as_basic(setting[0], true)
		ProjectSettings.add_property_info({"name": setting[0], "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": setting[2]})
	# Project Settings > Leveldot Bridge > Physics > Step slopes: slopes in front of steps.
	StepSlopes.register_settings()
	# Project Settings > Leveldot Bridge > Physics (level collision layers) and > Navigation.
	LevelNavigation.register_settings()
	# Project Settings > Leveldot Bridge > Entities: Folder, Output (the id prefix is kept, not listed).
	EntityTypesExport.register_settings()
	# Project Settings > Leveldot Bridge > Refresh: Automatic, After Refresh Script.
	AutoRefresh.register_settings()
	# Project Settings > Leveldot Bridge > Levels: List File, Change Mode, Fade Seconds, Place Player.
	LevelRegistry.register_settings()
	_preview = EntityPreview.new()
	add_node_3d_gizmo_plugin(_preview)
	EditorInterface.get_selection().selection_changed.connect(_preview.selection_changed)
	_auto = AutoRefresh.new()
	add_child(_auto)
	_dialog = EditorFileDialog.new()
	_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	_dialog.access = EditorFileDialog.ACCESS_RESOURCES
	_dialog.title = "Select the level.json of a Leveldot export"
	_dialog.filters = PackedStringArray(["level.json ; Leveldot level metadata"])
	_dialog.file_selected.connect(_on_level_selected)
	EditorInterface.get_base_control().add_child(_dialog)
	_screen = Screen.new()
	_screen.host = self
	_screen.hide()
	EditorInterface.get_editor_main_screen().add_child(_screen)
	_auto.reported.connect(func(_dir: String) -> void: _screen.queue_reload())
	_auto.types_reported.connect(_screen.queue_reload)
	if DisplayServer.get_name() != "headless":
		_toolbar_status = ToolbarStatus.new()
		_toolbar_status.open_requested.connect(_on_toolbar_status_clicked)
		_auto.status_changed.connect(_toolbar_status.show_record)
		var latest := _auto.latest_record()
		if not latest.is_empty():
			_toolbar_status.show_record(str(latest.dir), latest.record)
		add_control_to_container(CONTAINER_TOOLBAR, _toolbar_status)
	_tools = PopupMenu.new()
	_tools.about_to_popup.connect(_fill_tools)
	_tools.id_pressed.connect(func(item: int) -> void: run_tool(Commands.id_at(_tools, item)))
	add_tool_submenu_item(MENU_NAME, _tools)
	# the items without their state: the project is read only when the menu opens
	Commands.fill(_tools, Commands.TOOLS, func(_id: String) -> Dictionary: return {})


func _exit_tree() -> void:
	remove_tool_menu_item(MENU_NAME)
	if _lightmap_import:
		remove_scene_post_import_plugin(_lightmap_import)
		_lightmap_import = null
	if _preview:
		EditorInterface.get_selection().selection_changed.disconnect(_preview.selection_changed)
		remove_node_3d_gizmo_plugin(_preview)
		_preview.release()
	if _dialog:
		_dialog.queue_free()
	if _toolbar_status:
		remove_control_from_container(CONTAINER_TOOLBAR, _toolbar_status)
		_toolbar_status.queue_free()
		_toolbar_status = null
	if _auto:
		_auto.queue_free()
	if _screen:
		_screen.queue_free()


## Keeps the effect particles of the entity previews on their nodes.
func _process(_delta: float) -> void:
	if _preview:
		_preview.sync()


func _has_main_screen() -> bool:
	return true


func _get_plugin_name() -> String:
	return Screen.SCREEN_NAME


func _get_plugin_icon() -> Texture2D:
	return ScreenUI.screen_icon()


func _make_visible(visible: bool) -> void:
	if _screen:
		_screen.visible = visible


## The Leveldot screen (the checks drive it through this).
func screen() -> Screen:
	return _screen


## The persistent top-toolbar refresh status control (null in headless runs).
func toolbar_status() -> Control:
	return _toolbar_status


func _on_toolbar_status_clicked(dir: String) -> void:
	EditorInterface.set_main_screen_editor(Screen.SCREEN_NAME)
	if _screen != null:
		if dir != "":
			_screen.show_level(dir)
		else:
			_screen.show_page(0)


## The 3D view's entity gizmos (the checks read what they drew).
func entity_preview() -> EntityPreview:
	return _preview


## Project > Tools > Leveldot, with what can run now (read when the menu opens).
func tools_menu() -> PopupMenu:
	return _tools


func _fill_tools() -> void:
	if _screen.model.is_empty():
		_screen.reload()
	Commands.fill(_tools, Commands.TOOLS, _screen.command_state)


## A command of Project > Tools > Leveldot: the Leveldot screen comes into view and runs it.
func run_tool(id: String) -> bool:
	if id == "":
		return false
	EditorInterface.set_main_screen_editor(Screen.SCREEN_NAME)
	if id == "page.settings":
		_screen.show_page(2)
		return true
	if id.begins_with("level.") and id != "level.find" and id != "level.refresh_last":
		_screen.show_page(0)
	elif id.begins_with("entity."):
		_screen.show_page(1)
	return _screen.run(id)


## This bridge's version, from its plugin.cfg.
func version() -> String:
	var config := ConfigFile.new()
	if config.load("res://addons/leveldot_bridge/plugin.cfg") != OK:
		return ""
	return str(config.get_value("plugin", "version", ""))


## Opens the file dialog of Project > Tools > Leveldot > Refresh from a level.json….
func pick_level() -> void:
	_dialog.popup_file_dialog()


## Rebuilds the generated scene of the export in `dir` now (Godot imports any pending bundle files first).
## The result is a toast, and is kept for the Leveldot screen; a dialog when `interactive`.
func refresh_level(dir: String, interactive := false) -> Dictionary:
	EditorInterface.get_editor_settings().set_project_metadata(LAST_SECTION, LAST_KEY, dir.path_join(LevelBuilder.LEVEL_FILE))
	var fs := EditorInterface.get_resource_filesystem()
	if not _auto.godot_busy(fs):
		# the import pumps the editor loop: no automatic refresh may start inside it
		_auto._in_reimport = true
		reimport_pending_for(dir, fs)
		_auto._in_reimport = false
	return _auto.refresh(dir, interactive)


## Recovers and validates the bundle in `dir`, then reimports every pending file it needs
## (world.glb, props, audio, height images) when the file system is idle.
static func reimport_pending_for(dir: String, fs: Object) -> PackedStringArray:
	if fs == null or fs.is_scanning() or EngineCompat.is_importing(fs):
		return PackedStringArray()
	var pending := LevelBuilder.reimportable_files(dir)
	if pending.is_empty():
		return pending
	for path: String in pending:
		fs.update_file(path)
	fs.reimport_files(pending)
	return pending


## Writes the entity types file if the entities folder changed (a toast says what happened).
func write_types() -> Dictionary:
	return _auto.update_entity_types()


func alert(text: String) -> void:
	_alert(text)


## The level.json refreshed last in this project ("" when none); remembered in
## the project's editor metadata, not in a file of yours.
func last_level() -> String:
	return str(EditorInterface.get_editor_settings().get_project_metadata(LAST_SECTION, LAST_KEY, ""))


## Refreshes the level refreshed last, without the file dialog (0.7.2).
func refresh_last() -> void:
	var level_json := last_level()
	if level_json == "" or not FileAccess.file_exists(level_json):
		_alert("No level has been refreshed in this project yet (or its level.json is gone).\nUse Project > Tools > Leveldot > Refresh from a level.json… once and pick the level.json of your export.")
		return
	_on_level_selected(level_json)


func _on_level_selected(level_json: String) -> void:
	refresh_level(level_json.get_base_dir(), true)


func _alert(text: String) -> void:
	var d := AcceptDialog.new()
	d.title = "Leveldot Bridge"
	d.dialog_text = text
	d.confirmed.connect(d.queue_free)
	d.canceled.connect(d.queue_free)
	EditorInterface.get_base_control().add_child(d)
	d.popup_centered()
