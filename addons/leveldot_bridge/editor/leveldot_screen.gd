@tool
extends MarginContainer
## The Leveldot screen (laid out like the level editor by): a main screen of the Godot
## editor, beside 2D / 3D / Script. It shows what the bridge knows and does (the levels exported
## into the project and their state, the game's entity types, the bridge's settings) and is where a
## new entity type or particle effect is made. It writes nothing by itself: every write is one of
## the bridge's existing, tool-owned steps (level_builder.gd, entity_types_export.gd) or a new file
## the user asked for (entity_scaffold.gd, LevelCatalog.create_game_scene), and those never replace
## a file.
##
## Layout (simplified from): one top row holds the pages as a segment track, the
## page's own commands and Reload; then the page (a list card and a details card on the canvas);
## the status bar at the bottom. No menu row: a selected item's commands are on its details card
## and its right-click menu, the rest on the top row, the status bar, the Settings page and
## Project > Tools > Leveldot. Every command is defined once in screen_commands.gd and run here
## (command_state / run).
##
## The project is read through leveldot_model.gd whenever Godot's file system changes or a refresh
## reports, but only while the screen is in view, and the pages are rebuilt only when what they
## show changed. A page is rebuilt one frame after a click, never inside the signal of one of its
## own controls.

const UI := preload("screen_ui.gd")
const ScreenTheme := preload("screen_theme.gd")
const Commands := preload("screen_commands.gd")
const Model := preload("leveldot_model.gd")
const LevelCatalog := preload("level_catalog.gd")
const TypesExport := preload("entity_types_export.gd")
const AutoRefresh := preload("auto_refresh.gd")
const LevelRegistry := preload("level_registry.gd")
const RefreshStatus := preload("refresh_status.gd")
const Scaffold := preload("entity_scaffold.gd")
const Layout := preload("../runtime/leveldot_layout.gd")
const LevelsPage := preload("screen_levels.gd")
const EntitiesPage := preload("screen_entities.gd")
const SettingsPage := preload("screen_settings.gd")
const NewEntityDialog := preload("new_entity_dialog.gd")
const AddMemberDialog := preload("add_member_dialog.gd")
const EditScript := preload("entity_script_edit.gd")
const LevelEditor := preload("level_editor_launcher.gd")
const SCREEN_NAME := "Leveldot"
const LOG_SETTING := "leveldot_bridge/debug/log_events"
const PAGE_NAMES := ["Levels", "Entities", "Settings"]
const PAGE_ICONS := ["", "", "Tools"]
## The page's own commands on the top row, per page.
const PAGE_COMMANDS := [
	["level.refresh_all"],
	["entity.new", "entity.write_types"],
	[],
]

## plugin.gd: refresh_level(dir), pick_level(), refresh_last(), write_types(), version(), alert(text).
var host: Node
var model := {}
var levels: LevelsPage
var entities: EntitiesPage
var settings: SettingsPage
var dialog: NewEntityDialog
## Add Property / Add to Performs / Add to Announces
var member_dialog: AddMemberDialog
## the right-click menu of the lists
var context_menu: PopupMenu
## status bar: the automatic refresh switch
var status_automatic: Button
var _pages: Array[Control] = []
var _page_buttons: Array[Button] = []
var _page_commands: Array[HBoxContainer] = []
var _command_buttons := {}  # command id -> Button on the top row
var _status_levels: Label
var _status_types: Label
var _status_types_icon: TextureRect
var _status_last: Label
var _current := 0
var _palette_hash := 0
var _cache := {}
var _queued := false
var _dirty := true
## hash of the model the Levels and Entities pages show now
var _shown := 0
var _save_scene: EditorFileDialog
var _save_for := {}
## Open in Level Editor asks for the program here when it is not known
var _choose_program: EditorFileDialog
var _program_for := ""
var _program_level_id := ""
var _program_level_name := ""
## the Script editor's text of the script Add … works on, when it is open there
var _member_code: CodeEdit
var _member_problem := ""


func _init() -> void:
	name = "LeveldotScreen"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_apply_theme()
	var canvas := PanelContainer.new()
	canvas.theme_type_variation = "LeveldotCanvas"
	add_child(canvas)
	var stack := UI.column(4)
	canvas.add_child(stack)

	levels = LevelsPage.new()
	entities = EntitiesPage.new()
	settings = SettingsPage.new()
	stack.add_child(_top_row())
	var pages := MarginContainer.new()
	pages.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for page: Control in [levels, entities, settings]:
		page.size_flags_vertical = Control.SIZE_EXPAND_FILL
		pages.add_child(page)
		_pages.append(page)
	stack.add_child(pages)
	stack.add_child(_status_bar())

	context_menu = PopupMenu.new()
	context_menu.id_pressed.connect(func(item: int) -> void: run(Commands.id_at(context_menu, item)))
	add_child(context_menu)
	dialog = NewEntityDialog.new()
	dialog.theme = theme
	add_child(dialog)
	member_dialog = AddMemberDialog.new()
	member_dialog.theme = theme
	member_dialog.add_requested.connect(add_member)
	add_child(member_dialog)

	levels.refresh_requested.connect(refresh_levels)
	levels.open_scene_requested.connect(open_scene)
	levels.game_scene_requested.connect(_ask_game_scene)
	levels.create_type_requested.connect(new_type_for_scene)
	levels.show_type_requested.connect(show_type)
	levels.scene_chosen.connect(choose_scene)
	levels.command_requested.connect(run)
	levels.context_requested.connect(func(at: Vector2) -> void: popup_context("level", at))
	entities.new_requested.connect(new_type)
	entities.open_scene_requested.connect(open_scene)
	entities.show_level_requested.connect(show_level)
	entities.command_requested.connect(run)
	entities.add_member_requested.connect(ask_member)
	entities.context_requested.connect(func(at: Vector2) -> void: popup_context("type", at))
	settings.changed.connect(_on_setting_changed)
	settings.script_created.connect(func(path: String) -> void:
		var fs := EditorInterface.get_resource_filesystem()
		if not fs.is_scanning():
			fs.scan()
		open_script(path))
	dialog.created.connect(_on_type_created)
	visibility_changed.connect(_on_visibility_changed)
	show_page(0)


func _exit_tree() -> void:
	AutoRefresh.screen_in_view = false


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_save_scene = EditorFileDialog.new()
	_save_scene.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	_save_scene.access = EditorFileDialog.ACCESS_RESOURCES
	_save_scene.filters = PackedStringArray(["*.tscn ; Scene"])
	_save_scene.title = "Create a scene of your own for the level"
	_save_scene.file_selected.connect(create_game_scene)
	add_child(_save_scene)
	_choose_program = EditorFileDialog.new()
	_choose_program.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	_choose_program.access = EditorFileDialog.ACCESS_FILESYSTEM
	_choose_program.filters = PackedStringArray(["*.exe ; Program"])
	_choose_program.title = "Choose the level editor (LeveldotEditor.exe)"
	_choose_program.file_selected.connect(choose_level_editor)
	add_child(_choose_program)
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(queue_reload)
	fs.resources_reimported.connect(func(_files: PackedStringArray) -> void: queue_reload())


func _notification(what: int) -> void:
	# the editor theme or scale was changed: take its colours again (once: setting the theme
	# notifies again, with the same palette)
	if what == NOTIFICATION_THEME_CHANGED and _palette_hash != 0:
		if hash(ScreenTheme.palette()) != _palette_hash:
			_apply_theme.call_deferred()


func _apply_theme() -> void:
	var palette := ScreenTheme.palette()
	_palette_hash = hash(palette)
	theme = ScreenTheme.build(palette)
	if dialog != null:
		dialog.theme = theme
		member_dialog.theme = theme
		# the editor draws its icons again for the new theme: the controls built once take them
		# here, the pages on their next build
		UI.refresh_icons(self)
		_shown = 0
		queue_reload()


# ---- the top row, the status bar ----

func _top_row() -> HBoxContainer:
	var out := UI.row([], 2)
	out.custom_minimum_size.y = UI.px(30)
	var track := PanelContainer.new()
	track.theme_type_variation = "Segment"
	track.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var buttons := UI.row([], 2)
	var group := ButtonGroup.new()
	for i in PAGE_NAMES.size():
		var page_button := Button.new()
		page_button.text = PAGE_NAMES[i]
		page_button.theme_type_variation = "SegmentButton"
		page_button.toggle_mode = true
		page_button.button_group = group
		page_button.focus_mode = Control.FOCUS_NONE
		page_button.icon = UI.icon(PAGE_ICONS[i]) if PAGE_ICONS[i] != "" else null
		if PAGE_ICONS[i] != "":
			page_button.set_meta(UI.ICON_META, PAGE_ICONS[i])
		page_button.tooltip_text = Commands.ALL["page." + str(PAGE_NAMES[i]).to_lower()].tip
		var index := i
		page_button.pressed.connect(func() -> void: show_page(index))
		_page_buttons.append(page_button)
		buttons.add_child(page_button)
	track.add_child(buttons)
	out.add_child(track)
	var gap := Control.new()
	gap.custom_minimum_size.x = UI.px(10)
	out.add_child(gap)
	for ids: Array in PAGE_COMMANDS:
		var commands := UI.row([], 2)
		for id: String in ids:
			var info: Dictionary = Commands.ALL[id]
			var command := id
			var command_button := UI.bar_button(info.label, info.icon, info.tip, func() -> void: run(command))
			_command_buttons[id] = command_button
			commands.add_child(command_button)
		_page_commands.append(commands)
		out.add_child(commands)
	out.add_child(UI.spacer())
	out.add_child(UI.bar_button("", "Reload", Commands.ALL["bridge.reload"].tip, rescan))
	return out


func _status_bar() -> PanelContainer:
	var out := PanelContainer.new()
	out.theme_type_variation = "StatusBar"
	var line := UI.row([], 10)
	line.custom_minimum_size.y = UI.px(24)
	_status_levels = _field()
	_status_types_icon = UI.picture("StatusSuccess", 14)
	_status_types = _field()
	status_automatic = Button.new()
	status_automatic.theme_type_variation = "StatusButton"
	status_automatic.focus_mode = Control.FOCUS_NONE
	status_automatic.pressed.connect(func() -> void: run("bridge.automatic"))
	_status_last = _field()
	_status_last.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_last.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_status_last.clip_text = true
	for control: Control in [_status_levels, _separator(), UI.row([_status_types_icon, _status_types], 4), _separator(), status_automatic, _separator(), _status_last]:
		line.add_child(control)
	out.add_child(line)
	return out


func _field() -> Label:
	var out := Label.new()
	out.theme_type_variation = "StatusField"
	return out


func _separator() -> VSeparator:
	var out := VSeparator.new()
	out.modulate.a = 0.5
	return out


func _show_status() -> void:
	var counts := Model.count_states(model)
	var problems := 0
	for state: String in Model.PROBLEM_STATES:
		problems += int(counts.get(state, 0))
	var waiting := int(counts.get("changed", 0)) + int(counts.get("new", 0))
	var total: int = model.get("levels", []).size()
	var parts := PackedStringArray(["%d level%s" % [total, "" if total == 1 else "s"]])
	if problems > 0:
		parts.append("%d issue%s" % [problems, "" if problems == 1 else "s"])
	if waiting > 0:
		parts.append("%d waiting" % waiting)
	var broken := Model.count_broken(model)
	if broken > 0:
		parts.append("%d broken link%s" % [broken, "" if broken == 1 else "s"])
	_status_levels.text = "  ·  ".join(parts)
	_status_levels.tooltip_text = "Levels exported into this project: %d, %d with a problem, %d waiting for a refresh." % [total, problems, waiting]
	if broken > 0:
		_status_levels.tooltip_text += "\n%d Level Exit%s or reaction%s lead%s to a level or a Player Start that is not in this game (Levels page, Level Flow)." % [
			broken, "" if broken == 1 else "s", "" if broken == 1 else "s", "s" if broken == 1 else ""]
	var types: Dictionary = model.get("types", {})
	var output := str(types.get("output", "")).get_file()
	var state := "ok"
	var count: int = types.get("definitions", []).size()
	# short words in the bar, the file and what it means in the tooltip (the bar must fit 1280 px)
	_status_types.text = "%d type%s" % [count, "" if count == 1 else "s"]
	var said := "%d entity type%s written to %s." % [count, "" if count == 1 else "s", output]
	if not types.get("errors", []).is_empty():
		state = "failed"
		_status_types.text = "Types not written"
		said = "%s is not written: see the Entities page." % output
	elif not types.get("file_current", true):
		state = "changed"
		_status_types.text = "Types file behind"
		said = "%s is older than the entity scenes: it is written again on the next save (or Write Types File)." % output
	_status_types_icon.texture = UI.state_icon(state)
	_status_types.tooltip_text = "%s
%s is the file the level editor reads the entity types from (Entity Catalog > Import from Godot…)." % [said, str(types.get("output", ""))]
	_show_automatic()
	var latest := {}
	var latest_dir := ""
	var latest_name := ""
	for info: Dictionary in model.get("levels", []):
		var result: Dictionary = info.result
		if int(result.get("time", 0)) > int(latest.get("time", 0)):
			latest = result
			latest_dir = str(info.dir)
			latest_name = str(info.name)
	if latest.is_empty():
		_status_last.text = "No refresh yet"
		_status_last.tooltip_text = "No level was refreshed in this project yet."
	else:
		var rec := latest.duplicate()
		if str(rec.get("level_name", "")) == "":
			rec["level_name"] = latest_name
		_status_last.text = RefreshStatus.toolbar_text(rec)
		_status_last.tooltip_text = RefreshStatus.toolbar_tooltip(rec, latest_dir)


func _show_automatic() -> void:
	var on: bool = ProjectSettings.get_setting(AutoRefresh.AUTOMATIC_SETTING, true) == true
	status_automatic.text = "Auto refresh: %s" % ("On" if on else "Off")
	status_automatic.icon = UI.icon("StatusSuccess" if on else "Pause")
	status_automatic.tooltip_text = "Click to turn it %s. %s" % ["off" if on else "on", Commands.ALL["bridge.automatic"].tip]


# ---- commands ----

## {"off": "" or why the command cannot run now, "checked": bool for a check item}.
func command_state(id: String) -> Dictionary:
	var off := ""
	var checked := false
	var level := _selected_level()
	var definition := _selected_type()
	match id:
		"level.refresh", "level.show_file", "level.copy_path":
			off = "" if not level.is_empty() else "Select a level on the Levels page first."
		"level.open_scene", "level.game_scene":
			if level.is_empty():
				off = "Select a level on the Levels page first."
			elif not level.get("has_scene", false):
				off = "The level has no generated scene yet: refresh it first."
		"level.refresh_all":
			off = "" if not model.get("levels", []).is_empty() else "No level has been exported into this project yet."
		"level.open_editor":
			off = LevelEditor.problem(level)
		"level.refresh_last":
			var last: String = host.last_level() if host != null and host.has_method("last_level") else ""
			off = "" if last != "" and FileAccess.file_exists(last) else "No level has been refreshed in this project yet."
		"entity.open_scene", "entity.show_file", "entity.copy_id":
			off = "" if not definition.is_empty() else "Select an entity type on the Entities page first."
		"entity.open_script":
			if definition.is_empty():
				off = "Select an entity type on the Entities page first."
			elif _script_of(definition) == "":
				off = "The type's scene has no script of its own."
		"entity.add_property", "entity.add_input", "entity.add_output":
			if definition.is_empty():
				off = "Select an entity type on the Entities page first."
			elif definition.get("premade", false):
				off = "Built-in premade entity (read-only)."
			elif _script_of(definition) == "":
				off = "The type's scene has no script of its own."
		"bridge.automatic":
			checked = ProjectSettings.get_setting(AutoRefresh.AUTOMATIC_SETTING, true) == true
		"bridge.log_events":
			checked = ProjectSettings.get_setting(LOG_SETTING, false) == true
	return {"off": off, "checked": checked}


## Runs a command of screen_commands.gd. Returns false when it is off now (nothing happens).
func run(id: String) -> bool:
	if id == "" or not Commands.ALL.has(id) or command_state(id).off != "":
		return false
	var level := _selected_level()
	var definition := _selected_type()
	match id:
		"level.refresh":
			refresh_levels(PackedStringArray([level.dir]))
		"level.refresh_all":
			refresh_levels(levels.dirs())
		"level.open_scene":
			open_scene(level.scene_path)
		"level.game_scene":
			_ask_game_scene(level)
		"level.show_file":
			show_file(str(level.dir).path_join("level.json"))
		"level.copy_path":
			DisplayServer.clipboard_set(str(level.dir))
		"level.open_editor":
			open_in_level_editor()
		"level.find":
			host.pick_level()
		"level.refresh_last":
			host.refresh_last()
			queue_reload()
		"entity.new":
			new_type("empty")
		"entity.new_effect":
			new_type("effect")
		"entity.open_scene":
			open_scene(definition.runtime_scene)
		"entity.open_script":
			open_script(_script_of(definition))
		"entity.add_property":
			ask_member("property")
		"entity.add_input":
			ask_member("input")
		"entity.add_output":
			ask_member("output")
		"entity.show_file":
			show_file(definition.runtime_scene)
		"entity.copy_id":
			DisplayServer.clipboard_set(str(definition.type_id))
		"entity.write_types":
			host.write_types()
			queue_reload()
		"bridge.reload":
			rescan()
		"bridge.automatic":
			settings.store(AutoRefresh.AUTOMATIC_SETTING, not command_state(id).checked)
			_show_automatic()
		"bridge.log_events":
			settings.store(LOG_SETTING, not command_state(id).checked)
		"bridge.open":
			EditorInterface.set_main_screen_editor(SCREEN_NAME)
		"page.levels":
			show_page(0)
		"page.entities":
			show_page(1)
		"page.settings":
			EditorInterface.set_main_screen_editor(SCREEN_NAME)
			show_page(2)
	return true


## The right-click menu of a list at `at` (screen position): `kind` "level" or "type".
func popup_context(kind: String, at: Vector2) -> void:
	Commands.fill(context_menu, Commands.CONTEXT[kind], command_state)
	context_menu.reset_size()
	context_menu.position = Vector2i(at)
	context_menu.popup()


func _selected_level() -> Dictionary:
	var at := levels.index_of(levels.selected())
	return model.levels[at] if at >= 0 and at < model.get("levels", []).size() else {}


func _selected_type() -> Dictionary:
	var wanted := entities.selected()
	for definition: Dictionary in model.get("types", {}).get("definitions", []):
		if definition.type_id == wanted:
			return definition
	for definition: Dictionary in model.get("premade", []):
		if definition.type_id == wanted:
			return definition
	return {}


func _script_of(definition: Dictionary) -> String:
	if definition.get("premade", false):
		return str(definition.get("script", ""))
	return str(model.get("types", {}).get("scripts", {}).get(definition.get("type_id", ""), ""))


# ---- reading the project ----

## Reads the project again on the next frame (once, however often it is asked).
func queue_reload() -> void:
	_dirty = true
	if _queued or not is_visible_in_tree():
		return
	_queued = true
	reload.call_deferred()


func reload() -> void:
	_queued = false
	_dirty = false
	var store := EditorInterface.get_editor_settings()
	var fs := EditorInterface.get_resource_filesystem()
	var dirs: Variant = null
	if not fs.is_scanning() and fs.get_filesystem() != null:
		# what Godot's file system already knows: no walk over the disk on every change
		dirs = PackedStringArray()
		AutoRefresh.find_exports(fs.get_filesystem(), dirs)
	model = Model.read(store.get_project_metadata(AutoRefresh.SECTION, AutoRefresh.DONE_KEY, {}),
		store.get_project_metadata(AutoRefresh.SECTION, AutoRefresh.RESULTS_KEY, {}), _cache, dirs)
	model["version"] = host.version() if host != null else ""
	settings.show_model(model)
	_show_status()
	# Godot's file system changes on every save of anything: the pages are rebuilt only when what
	# they show changed, so a page being read or scrolled is not reset under the user
	var stamp := hash(model)
	if stamp == _shown:
		return
	_shown = stamp
	levels.show_model(model)
	entities.show_model(model)
	var counts := Model.count_states(model)
	var problems := 0
	for state: String in Model.PROBLEM_STATES:
		problems += int(counts.get(state, 0))
	var waiting := int(counts.get("changed", 0)) + int(counts.get("new", 0))
	_page_buttons[0].text = "Levels  %d" % model.levels.size()
	_page_buttons[0].icon = UI.icon("StatusError") if problems > 0 else (UI.icon("Reload") if waiting > 0 else null)
	_page_buttons[0].tooltip_text = "%s%s" % [Commands.ALL["page.levels"].tip, "\n%d with a problem." % problems if problems > 0 else ""]
	_page_buttons[1].text = "Entities  %d" % model.types.definitions.size()
	_page_buttons[1].icon = UI.icon("StatusError") if not model.types.errors.is_empty() else (UI.icon("StatusWarning") if not model.types.skipped.is_empty() else null)
	(_command_buttons["level.refresh_all"] as Button).disabled = model.levels.is_empty()
	(_command_buttons["entity.write_types"] as Button).visible = not model.types.file_current or not model.types.errors.is_empty()


func rescan() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	if not fs.is_scanning():
		fs.scan()
	_cache.clear()
	queue_reload()


func _on_visibility_changed() -> void:
	AutoRefresh.screen_in_view = is_visible_in_tree()
	if is_visible_in_tree() and _dirty:
		queue_reload()


## 0 Levels, 1 Entities, 2 Settings.
func show_page(index: int) -> void:
	_current = clampi(index, 0, _pages.size() - 1)
	for i in _pages.size():
		_pages[i].visible = i == _current
		_page_commands[i].visible = i == _current
	for i in _page_buttons.size():
		_page_buttons[i].set_pressed_no_signal(i == _current)


## The page in view: 0 Levels, 1 Entities, 2 Settings.
func current_page() -> int:
	return _current


func refresh_levels(dirs: PackedStringArray) -> void:
	for dir in dirs:
		host.refresh_level(dir)
	queue_reload()


func show_level(dir: String) -> void:
	show_page(0)
	levels.select(dir)


func show_type(type_id: String) -> void:
	show_page(1)
	entities.select(type_id)


func open_scene(path: String) -> void:
	if not FileAccess.file_exists(path):
		host.alert("%s does not exist." % path)
		return
	EditorInterface.open_scene_from_path(path)
	EditorInterface.set_main_screen_editor("3D")


func open_script(path: String) -> void:
	var script := ResourceLoader.load(path, "Script") as Script
	if script == null:
		host.alert("%s cannot be loaded." % path)
		return
	EditorInterface.edit_script(script)
	EditorInterface.set_main_screen_editor("Script")


func show_file(path: String) -> void:
	EditorInterface.get_file_system_dock().navigate_to_path(path)


## The sub-folders of the entities folder that already hold a type ("props/lights").
func categories() -> PackedStringArray:
	var out := PackedStringArray()
	var types: Dictionary = model.get("types", {})
	for definition: Dictionary in types.get("definitions", []):
		var folder := str(definition.runtime_scene).get_base_dir().trim_prefix(str(types.folder)).trim_prefix("/")
		if folder != "" and not folder in out:
			out.append(folder)
	out.sort()
	return out


func new_type(template: String, prefill := {}) -> void:
	dialog.open_for(template, categories(), prefill)


## New Entity… for a scene a level asks for and the game does not have.
func new_type_for_scene(scene_path: String) -> void:
	var folder := TypesExport.setting(TypesExport.FOLDER_SETTING).trim_suffix("/")
	if not scene_path.begins_with(folder + "/"):
		host.alert("%s is outside the entities folder (%s), where new entity types are made. Make the scene by hand, or choose its folder in Leveldot > Settings > Entities folder." % [scene_path, folder])
		return
	new_type("empty", {"name": scene_path.get_file().get_basename().capitalize(),
		"category": scene_path.get_base_dir().trim_prefix(folder).trim_prefix("/")})


func _on_type_created(result: Dictionary, open_after: bool) -> void:
	var fs := EditorInterface.get_resource_filesystem()
	if not fs.is_scanning():
		fs.scan()  # the files (and maybe their folder) are new to Godot
	host.write_types()
	reload()
	show_type(result.type_id)
	EditorInterface.get_editor_toaster().push_toast("Leveldot: %s created (%s)" % [result.display_name, result.scene_path], EditorToaster.SEVERITY_INFO,
		"%s\n%s\nIn the level editor: Entity Catalog > Update from Godot." % [result.scene_path, result.script_path])
	if open_after:
		open_scene(result.scene_path)


func _on_setting_changed(_setting: String) -> void:
	host.write_types()
	_cache.clear()
	queue_reload()


func _ask_game_scene(info: Dictionary) -> void:
	if _save_scene == null:
		return
	_save_for = info
	var file := Scaffold.file_name(info.name)
	# the user's own level scenes go in res://leveldot/levels, never beside the generated files
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(Layout.LEVEL_SCENES))
	_save_scene.current_path = Layout.LEVEL_SCENES.path_join((file if file != "" else "level") + ".tscn")
	_save_scene.popup_file_dialog()


## The scene of the game a Level Exit loads for a level: stored in the level list.
## Returns "" or why it was refused (also said in an alert).
func choose_scene(level_id: String, scene: String) -> String:
	var problem := LevelRegistry.choose_scene(level_id, scene)
	if problem != "":
		host.alert(problem)
		return problem
	EditorInterface.get_resource_filesystem().update_file(LevelRegistry.list_path())
	_shown = 0
	queue_reload()
	return ""


## Writes the user's own scene for the level asked about last and opens it.
func create_game_scene(target: String) -> String:
	var problem := LevelCatalog.create_game_scene(_save_for, target)
	if problem != "":
		host.alert(problem)
		return problem
	var fs := EditorInterface.get_resource_filesystem()
	if not fs.is_scanning():
		fs.scan()
	open_scene(target)
	return ""


# ---- the way back to the level editor ----

## The level editor program to start: Leveldot > Settings > Level editor program, else the one that
## recorded itself; "".
func level_editor_program() -> String:
	var store := EditorInterface.get_editor_settings()
	return LevelEditor.program(str(store.get_setting(LevelEditor.PROGRAM_SETTING)) if store.has_setting(LevelEditor.PROGRAM_SETTING) else "")


## Opens the selected level's project in the level editor. Returns "launched", "ask" (the program
## is asked for first), or why nothing happened (also said in an alert).
func open_in_level_editor() -> String:
	var level := _selected_level()
	var problem := LevelEditor.problem(level)
	if problem != "":
		host.alert(problem)
		return problem
	var program := level_editor_program()
	if program == "":
		_program_for = str(level.source)
		_program_level_id = str(level.get("id", ""))
		_program_level_name = str(level.name)
		if _choose_program != null:
			_choose_program.popup_file_dialog()
		return "ask"
	return _launch_level_editor(program, str(level.source), str(level.name), str(level.get("id", "")))


## The program chosen in the file dialog Open in Level Editor shows: remembered (Settings page),
## then the level it was asked for opens in it.
func choose_level_editor(path: String) -> void:
	if not FileAccess.file_exists(path):
		host.alert("%s does not exist." % path)
		return
	settings.store(LevelEditor.PROGRAM_SETTING, path.replace("\\", "/"))
	settings.show_model(model)
	if _program_for != "":
		_launch_level_editor(path, _program_for, _program_level_name, _program_level_id)
		_program_for = ""
		_program_level_id = ""
		_program_level_name = ""


func _launch_level_editor(program: String, project: String, level_name: String, level_id := "") -> String:
	if LevelEditor.launch(program, project, level_id) < 0:
		var why := "%s could not be started. Choose the level editor in Leveldot > Settings > Level editor program." % program
		host.alert(why)
		return why
	EditorInterface.get_editor_toaster().push_toast("Leveldot: opening %s in the level editor" % level_name, EditorToaster.SEVERITY_INFO, "%s\n%s" % [project, program])
	return "launched"


# ---- Add Property / Add to Performs / Add to Announces ----

## Opens the Add window for the selected type's script; `kind` "property", "input" or "output".
func ask_member(kind: String) -> void:
	var definition := _selected_type()
	var path := str(model.get("types", {}).get("scripts", {}).get(definition.get("type_id", ""), ""))
	if path == "":
		host.alert("The type's scene has no script of its own: there is nowhere to add it.")
		return
	_member_code = _open_code_edit(path)
	member_dialog.source_reader = member_source.bind(path)
	member_dialog.open_for(kind, str(definition.display_name), path)


## The script as Add … would change it now: {"text", "open" (it is open in the Script editor:
## its text there, unsaved changes included), "unsaved", "code" (that CodeEdit), "unsafe" (why its
## file may not be written, "" when it may: EditScript.read_exact)}.
func member_source(path: String) -> Dictionary:
	var disk := EditScript.read_exact(path)
	var unsafe := "" if disk.ok else str(disk.why)
	if _member_code != null and is_instance_valid(_member_code) and _member_code.is_inside_tree():
		return {"text": _member_code.text, "open": true, "unsaved": _member_code.text != str(disk.text).replace("\r\n", "\n"), "code": _member_code, "unsafe": unsafe}
	return {"text": disk.text, "open": false, "unsaved": false, "unsafe": unsafe}


## Adds the member the Add window asks for. A script open in the Script editor gets the lines
## there, as one edit (its own Ctrl+Z takes it out), and is saved when it had no unsaved changes
## of yours; any other script is written with Godot's undo (Ctrl+Z puts the old text back, unless
## the file was changed since). A plan that is not placed writes nothing. Returns {"ok", "message"}.
func add_member(request: Dictionary) -> Dictionary:
	var path := str(request.get("script", ""))
	var source := member_source(path)
	var planned := EditScript.plan_source(source, request)
	if not planned.ok or not planned.placed:
		return {"ok": false, "message": "Nothing was written: %s" % ("; ".join(PackedStringArray(planned.errors)) if not (planned.errors as Array).is_empty() else planned.unsafe)}
	var name := str(request.name).strip_edges()
	var message := ""
	if source.open:
		var code: CodeEdit = source.code
		var problem := _insert_into(code, planned)
		if problem == "" and not source.unsaved:
			# the Script editor holds the text with \n only: every line of the file keeps its own
			# line end, the new lines get Windows ones when the file has any
			var disk := EditScript.read_exact(path)
			var text := code.text
			if disk.ok and str(disk.text).contains("\r\n"):
				text = EditScript.keeping_line_ends(disk.text, int(planned.insert_at), planned.block)
			if not disk.ok:
				problem = "%s: %s." % [path, disk.why]
			elif text.replace("\r\n", "\n") != code.text:
				problem = "%s and the Script editor's text differ." % path
			else:
				problem = EditScript.write(path, disk.text, text)
			if problem == "":
				code.tag_saved_version()
				_after_script_change(path)
			else:
				code.undo()  # not saved: the Script editor's text goes back to what it was
				problem = "Nothing was added: " + problem
		if problem != "":
			host.alert(problem)
			return {"ok": false, "message": problem}
		message = "%s added to %s in the Script editor%s." % [name, path.get_file(), ": save it to make it part of the type" if source.unsaved else ""]
	else:
		# written first: Godot's undo gets the action only when there is something to undo
		_write_member(path, source.text, planned.text)
		if _member_problem != "":
			host.alert(_member_problem)
			return {"ok": false, "message": _member_problem}
		var script := ResourceLoader.load(path, "Script") as Script
		var undo := EditorInterface.get_editor_undo_redo()
		undo.create_action("Leveldot: Add %s to %s" % [name, path.get_file()], UndoRedo.MERGE_DISABLE, script)
		undo.add_do_method(self, "_write_member", path, source.text, planned.text)
		undo.add_undo_method(self, "_write_member", path, planned.text, source.text)
		undo.commit_action(false)
		message = "%s added to %s." % [name, path.get_file()]
	member_dialog.hide()
	var shown := entities.selected()
	reload()
	show_type(shown)
	EditorInterface.get_editor_toaster().push_toast("Leveldot: " + message, EditorToaster.SEVERITY_INFO, "\n".join(PackedStringArray(planned.lines)))
	return {"ok": true, "message": message}


## Godot's undo and redo of an Add on a script that is not open: writes `text` when the file
## still holds `expected`.
func _write_member(path: String, expected: String, text: String) -> void:
	_member_problem = ""
	# opened in the Script editor since: its text there may hold changes of yours that writing the
	# file would drop (or that a later save would write over this)
	if ResourceLoader.exists(path) and EditorInterface.get_script_editor().get_open_scripts().any(func(s: Script) -> bool: return s.resource_path == path):
		_member_problem = "%s is open in the Script editor: nothing was written. Close it there (save your changes first); then Redo and Undo once more do it." % path
		push_warning("Leveldot: " + _member_problem)
		return
	_member_problem = EditScript.write(path, expected, text)
	if _member_problem != "":
		push_warning("Leveldot: " + _member_problem)
		return
	_after_script_change(path)


func _after_script_change(path: String) -> void:
	EditorInterface.get_resource_filesystem().update_file(path)
	host.write_types()
	_cache.clear()
	queue_reload()


## The planned lines into the Script editor's text, as one edit; "" or why not (then nothing changed).
func _insert_into(code: CodeEdit, planned: Dictionary) -> String:
	var block: PackedStringArray = planned.block
	var at: int = planned.insert_at
	code.begin_complex_operation()
	if at < code.get_line_count():
		code.insert_text("\n".join(block) + "\n", at, 0)
	else:
		var last := code.get_line_count() - 1
		code.insert_text("\n" + "\n".join(block), last, code.get_line(last).length())
	code.end_complex_operation()
	if code.text != str(planned.text).replace("\r\n", "\n"):
		code.undo()
		return "The Script editor's text did not take the lines as planned; it was left as it was."
	code.set_caret_line(int(planned.at))
	return ""


## The Script editor's CodeEdit of `path` when the script is open there, else null.
func _open_code_edit(path: String) -> CodeEdit:
	var editor := EditorInterface.get_script_editor()
	var scripts := editor.get_open_scripts()
	var index := -1
	for i in scripts.size():
		if scripts[i].resource_path == path:
			index = i
	if index < 0:
		return null
	var editors := editor.get_open_script_editors()
	if editors.size() == scripts.size():
		return editors[index].get_base_editor() as CodeEdit
	# a text file is open as well, so the lists do not line up: make the script the current one,
	# then the one that was current before
	var before := editor.get_current_script()
	EditorInterface.edit_script(scripts[index])
	var current := editor.get_current_editor()
	var code := current.get_base_editor() as CodeEdit if current != null else null
	if before != null and before != scripts[index]:
		EditorInterface.edit_script(before)
	EditorInterface.set_main_screen_editor(SCREEN_NAME)
	return code
