@tool
extends ScrollContainer
## Leveldot screen > Settings: the bridge's project settings in one place, each with what it
## does. They are the same values as Project Settings > Leveldot Bridge (stored in project.godot); a
## value that cannot work is not stored and the row says why. Only what is the user's to decide
## is here: the type id prefix is not (see entity_types_export.gd).

const UI := preload("screen_ui.gd")
const TypesExport := preload("entity_types_export.gd")
const AutoRefresh := preload("auto_refresh.gd")
const LevelBuilder := preload("level_builder.gd")
const PhysicsRuntime := preload("../runtime/leveldot_physics.gd")
const LevelNavigation := preload("level_navigation.gd")
const StepSlopes := preload("step_slopes.gd")
const Layout := preload("../runtime/leveldot_layout.gd")
const Levels := preload("../runtime/levels/leveldot_levels.gd")
const LevelEditor := preload("level_editor_launcher.gd")
const LOG_SETTING := "leveldot_bridge/debug/log_events"
const LABEL_WIDTH := 170

## kind: "dir" / "file" (text with a Browse button), "text", "number" (stored as a float), "bool",
## "choice" (one of "choices", stored as its index).
const ROWS := [
	{"section": "General", "icon": "Tools"},
	{"name": AutoRefresh.AUTOMATIC_SETTING, "label": "Refresh automatically", "kind": "bool", "default": true,
		"help": "Rebuild exported levels when returning to Godot."},
	{"name": TypesExport.FOLDER_SETTING, "label": "Entities folder", "kind": "dir", "default": TypesExport.DEFAULTS[TypesExport.FOLDER_SETTING],
		"help": "Folder containing your LeveldotEntity scenes."},
	{"name": LevelEditor.PROGRAM_SETTING, "label": "Level editor program", "kind": "program", "default": "", "store": "editor",
		"help": "Path to LeveldotEditor.exe (auto-detected)."},
	{"section": "Physics", "icon": "RigidBody3D"},
	{"name": LevelNavigation.LAYER_SETTING, "label": "Collision layers", "kind": "layers", "default": LevelNavigation.DEFAULT_LAYERS,
		"help": "Physics layers for level walls and floors."},
	{"name": StepSlopes.SETTING, "label": "Step slopes (m)", "kind": "number", "default": StepSlopes.DEFAULT_MAX_STEP,
		"help": "Auto-ramp height for stairs (0 = off)."},
	{"name": PhysicsRuntime.PLAYER_MASS_SETTING, "label": "Player mass (kg)", "kind": "number", "default": PhysicsRuntime.DEFAULT_PLAYER_MASS,
		"help": "Weight characters apply to physics bodies."},
	{"name": PhysicsRuntime.PUSH_FORCE_SETTING, "label": "Push force (N)", "kind": "number", "default": PhysicsRuntime.DEFAULT_PUSH_FORCE,
		"help": "Force applied when walking into physics bodies."},
	{"section": "Navigation", "icon": "NavigationRegion3D"},
	{"name": LevelNavigation.BAKE_SETTING, "label": "Bake navigation mesh", "kind": "bool", "default": false,
		"help": "Bake a NavigationRegion3D on each refresh."},
	{"name": LevelNavigation.AGENT_HEIGHT_SETTING, "label": "Agent height (m)", "kind": "number", "default": LevelNavigation.DEFAULT_AGENT_HEIGHT, "nav_agent": true,
		"help": "Minimum clearance height for agents."},
	{"name": LevelNavigation.AGENT_RADIUS_SETTING, "label": "Agent radius (m)", "kind": "number", "default": LevelNavigation.DEFAULT_AGENT_RADIUS, "nav_agent": true,
		"help": "Distance kept from walls and doorways."},
	{"name": LevelNavigation.AGENT_CLIMB_SETTING, "label": "Max climb (m)", "kind": "number", "default": LevelNavigation.DEFAULT_AGENT_CLIMB, "nav_agent": true,
		"help": "Maximum step height agents can climb."},
	{"name": LevelNavigation.AGENT_SLOPE_SETTING, "label": "Max slope (°)", "kind": "number", "default": LevelNavigation.DEFAULT_AGENT_SLOPE, "nav_agent": true,
		"help": "Steepest walkable ramp angle."},
	{"section": "Levels", "icon": "Load"},
	{"name": Levels.MODE_SETTING, "label": "Change mode", "kind": "choice", "default": Levels.MODE_AUTO, "choices": ["Automatic", "Change Scene", "Replace In Place"],
		"help": "How Level Exits load the next level."},
	{"name": Levels.FADE_SETTING, "label": "Fade (s)", "kind": "number", "default": Levels.DEFAULT_FADE,
		"help": "Screen fade duration between levels (0 = none)."},
	{"name": Levels.PLACE_SETTING, "label": "Place the player", "kind": "bool", "default": true,
		"help": "Move the \"player\" node to the arrival Player Start."},
	{"section": "Advanced", "icon": "NodeWarning", "collapsible": true},
	{"name": TypesExport.OUTPUT_SETTING, "label": "Types file", "kind": "text", "default": TypesExport.DEFAULTS[TypesExport.OUTPUT_SETTING], "advanced": true,
		"help": "Generated JSON read by Leveldot Editor."},
	{"name": Levels.LIST_SETTING, "label": "Level list file", "kind": "text", "default": Levels.DEFAULT_LIST, "advanced": true,
		"help": "Generated level registry for Level Exits."},
	{"name": LevelNavigation.MASK_SETTING, "label": "Collision mask", "kind": "layers", "default": LevelNavigation.DEFAULT_MASK, "advanced": true,
		"help": "Layers level colliders scan (usually empty)."},
	{"name": LevelBuilder.AFTER_REFRESH_SETTING, "label": "After-refresh script", "kind": "file", "default": "", "advanced": true,
		"help": "Optional @tool script run after each refresh."},
	{"name": LOG_SETTING, "label": "Log events", "kind": "bool", "default": false, "advanced": true,
		"help": "Print delivered entity connections to Output."},
]

## The script New… writes for the after-refresh step: a start the user fills in.
const HOOK_PATH := Layout.AFTER_REFRESH
const HOOK_TEMPLATE := """@tool
extends RefCounted
## Runs in the Godot editor after the Leveldot Bridge has rebuilt a level's generated_world.tscn
## (Leveldot > Settings > After-refresh script). Put here what has to follow every new export of a
## level: baking its navigation mesh, checking it, adding what the game needs around it.
## @tool is needed: the Godot editor runs only tool scripts.


## `level_dir` is the export's folder (res://leveldot/generated/levels/my_level), `scene_path` the generated scene.
## Return "" when all went well, or a sentence: it is shown as a warning after the refresh.
func after_refresh(level_dir: String, scene_path: String) -> String:
	print("Leveldot: %s was refreshed -> %s" % [level_dir, scene_path])
	return ""
"""

## A setting was stored (project.godot is already saved).
signal changed(name: String)
## New… wrote the after-refresh script (or found the one written before): open it.
signal script_created(path: String)

var _fields := {}  # setting -> LineEdit / CheckBox
var _problems := {}  # setting -> Label
var _resets := {}  # setting -> Button
var _nav_agent_rows: Array[Control] = []
var _advanced_toggle: Button
var _advanced_body: Control
var _about: Label
var _new_hook: Button
var _browse: EditorFileDialog
var _browse_for := ""


func _init() -> void:
	name = "Settings"
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var page := UI.column(6)
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var body: VBoxContainer = null
	for row: Dictionary in ROWS:
		if row.has("section"):
			if row.get("collapsible", false):
				var card := PanelContainer.new()
				card.theme_type_variation = "LeveldotCard"
				card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				card.size_flags_vertical = Control.SIZE_FILL
				var stack := UI.column(0)
				card.add_child(stack)
				_advanced_toggle = Button.new()
				_advanced_toggle.theme_type_variation = "Band"
				_advanced_toggle.toggle_mode = true
				_advanced_toggle.focus_mode = Control.FOCUS_NONE
				_advanced_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
				_advanced_toggle.text = str(row.section)
				_advanced_toggle.icon = UI.icon("GuiTreeArrowRight")
				_advanced_toggle.set_meta(UI.ICON_META, "GuiTreeArrowRight")
				_advanced_toggle.tooltip_text = "Internal file paths, collision mask, refresh hook and event logging."
				body = UI.column(8)
				var wrap := UI.margin(body, 8)
				wrap.visible = false
				_advanced_body = wrap
				_advanced_toggle.toggled.connect(func(on: bool) -> void:
					_set_advanced_open(on))
				stack.add_child(UI.margin(_advanced_toggle, 4))
				stack.add_child(wrap)
				page.add_child(card)
			else:
				var section := UI.card(row.section, row.icon)
				section.size_flags_vertical = Control.SIZE_FILL
				page.add_child(section)
				body = UI.card_body(section)
				body.add_theme_constant_override("separation", UI.px(8))
			continue
		var row_control := _row(row)
		body.add_child(row_control)
		if row.get("nav_agent", false):
			_nav_agent_rows.append(row_control)
	_about = UI.dim("", true)
	page.add_child(UI.margin(_about, 6))
	# a readable column instead of lines that run across the whole screen
	page.custom_minimum_size.x = UI.px(520)
	var limit := HBoxContainer.new()
	limit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	limit.add_child(page)
	var rest := Control.new()
	rest.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rest.size_flags_stretch_ratio = 0.15
	limit.add_child(rest)
	add_child(limit)


func _set_advanced_open(open: bool) -> void:
	if _advanced_body == null or _advanced_toggle == null:
		return
	_advanced_body.visible = open
	_advanced_toggle.set_pressed_no_signal(open)
	var icon_name := "GuiTreeArrowDown" if open else "GuiTreeArrowRight"
	_advanced_toggle.icon = UI.icon(icon_name)
	_advanced_toggle.set_meta(UI.ICON_META, icon_name)


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_browse = EditorFileDialog.new()
	_browse.access = EditorFileDialog.ACCESS_RESOURCES
	_browse.dir_selected.connect(_on_browsed)
	_browse.file_selected.connect(_on_browsed)
	add_child(_browse)


func _row(row: Dictionary) -> Control:
	var setting: String = row.name
	var out := UI.column(3)
	var reset := UI.tool_button("Reload", "Back to the default: %s" % ("empty" if str(row.default) == "" else str(row.default)), func() -> void: store(setting, row.default))
	_resets[setting] = reset
	var title := UI.label(row.label)
	title.custom_minimum_size.x = UI.px(LABEL_WIDTH)
	var line: HBoxContainer
	if row.kind == "bool":
		var box := CheckBox.new()
		box.text = "On"
		box.tooltip_text = row.help
		box.toggled.connect(func(on: bool) -> void:
			box.text = "On" if on else "Off"
			store(setting, on))
		_fields[setting] = box
		line = UI.row([title, box, UI.spacer(), reset], 6)
	elif row.kind == "choice":
		var choose := OptionButton.new()
		choose.tooltip_text = row.help
		choose.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		for text: String in row.choices:
			choose.add_item(text)
		choose.item_selected.connect(func(index: int) -> void: store(setting, index))
		_fields[setting] = choose
		line = UI.row([title, choose, reset], 6)
	else:
		var field := LineEdit.new()
		field.theme_type_variation = "LeveldotField"
		field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		field.placeholder_text = "none" if str(row.default) == "" else str(row.default)
		field.text_submitted.connect(func(text: String) -> void: store(setting, text))
		field.focus_exited.connect(func() -> void: store(setting, field.text))
		_fields[setting] = field
		line = UI.row([title, field], 6)
		if row.kind == "dir" or row.kind == "file" or row.kind == "program":
			line.add_child(UI.tool_button("Folder" if row.kind == "dir" else "Load", "Browse…", func() -> void: _open_browse(setting, row.kind)))
		if setting == LevelBuilder.AFTER_REFRESH_SETTING:
			_new_hook = UI.action("New…", "ScriptCreate", "Write %s with an empty after_refresh() to fill in, and use it." % HOOK_PATH, create_hook)
			line.add_child(_new_hook)
		line.add_child(reset)
	out.add_child(line)
	var problem := UI.label("", false, true)
	problem.add_theme_color_override("font_color", UI.color("error_color"))
	problem.hide()
	_problems[setting] = problem
	out.add_child(_indented(problem))
	out.add_child(_indented(UI.dim(row.help, true)))
	return out


## Under the field, not under the label (the level editor's Details rows).
func _indented(control: Control) -> HBoxContainer:
	var gap := Control.new()
	gap.custom_minimum_size.x = UI.px(LABEL_WIDTH)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return UI.row([gap, control], 6)


func show_model(model: Dictionary) -> void:
	for row: Dictionary in ROWS:
		if row.has("section"):
			continue
		var setting: String = row.name
		var value: Variant = stored(setting)
		var field: Control = _fields[setting]
		if row.kind == "program":
			var found := LevelEditor.recorded()
			(field as LineEdit).placeholder_text = found if found != "" else "not known yet: asked for once"
		if field is CheckBox:
			(field as CheckBox).set_pressed_no_signal(value == true)
			(field as CheckBox).text = "On" if value == true else "Off"
		elif field is OptionButton:
			(field as OptionButton).select(clampi(int(value), 0, (field as OptionButton).item_count - 1))
		elif not field.has_focus() and not (_problems[setting] as Label).visible:
			# a value that was refused stays in its field, with the reason, until it is corrected
			(field as LineEdit).text = String.num(float(value)) if row.kind == "number" else str(value)
		(_resets[setting] as Button).visible = value != row.default
	var nav_on: bool = stored(LevelNavigation.BAKE_SETTING) == true
	for agent_row: Control in _nav_agent_rows:
		agent_row.visible = nav_on
	_new_hook.visible = str(ProjectSettings.get_setting(LevelBuilder.AFTER_REFRESH_SETTING, "")).strip_edges() == ""
	_about.text = "Leveldot Bridge %s" % str(model.get("version", ""))


## The stored value of a setting, as this page shows it.
func shown_value(setting: String) -> Variant:
	var field: Control = _fields[setting]
	if field is OptionButton:
		return (field as OptionButton).selected
	return (field as CheckBox).button_pressed if field is CheckBox else (field as LineEdit).text


## The value of a setting now (a row with "store": "editor" lives in the editor settings, for this
## computer; the others in project.godot).
func stored(setting: String) -> Variant:
	var row := _row_of(setting)
	if row.get("store", "") == "editor":
		var editor := EditorInterface.get_editor_settings()
		return editor.get_setting(setting) if editor.has_setting(setting) else row.default
	return ProjectSettings.get_setting(setting, row.default)


## Stores a setting when it can work; returns "" or why it was not stored (shown under its row).
func store(setting: String, raw: Variant) -> String:
	var row := _row_of(setting)
	var value: Variant = raw == true if row.kind == "bool" else str(raw).strip_edges()
	if row.kind == "choice":
		value = int(raw)
	var problem := "" if row.kind in ["bool", "choice"] else problem_of(setting, str(value))
	if row.kind == "choice" and (int(raw) < 0 or int(raw) >= (row.choices as Array).size()):
		problem = "One of %s." % ", ".join(PackedStringArray(row.choices))
	if row.kind == "number" and problem == "":
		value = float(value)
	var label: Label = _problems[setting]
	label.text = problem
	label.visible = problem != ""
	if problem != "":
		if row.get("advanced", false):
			_set_advanced_open(true)
		return problem
	if stored(setting) == value:
		return ""
	if setting == LevelNavigation.BAKE_SETTING:
		for agent_row: Control in _nav_agent_rows:
			agent_row.visible = value == true
	if row.get("store", "") == "editor":
		EditorInterface.get_editor_settings().set_setting(setting, value)
		(_resets[setting] as Button).visible = value != row.default
		changed.emit(setting)
		return ""
	ProjectSettings.set_setting(setting, value)
	var error := ProjectSettings.save()
	if error != OK:
		label.text = "project.godot could not be saved (%s)." % error_string(error)
		label.show()
		return label.text
	changed.emit(setting)
	return ""


## "" or why `text` cannot be the value of `setting`.
static func problem_of(setting: String, text: String) -> String:
	match setting:
		LevelEditor.PROGRAM_SETTING:
			if text != "" and not FileAccess.file_exists(text):
				return "%s does not exist." % text
		LevelNavigation.LAYER_SETTING, LevelNavigation.MASK_SETTING:
			return LevelNavigation.layers_problem(text)
		LevelNavigation.AGENT_HEIGHT_SETTING, LevelNavigation.AGENT_RADIUS_SETTING, LevelNavigation.AGENT_CLIMB_SETTING, LevelNavigation.AGENT_SLOPE_SETTING:
			return LevelNavigation.agent_problem(setting, text)
		StepSlopes.SETTING:
			return StepSlopes.problem(text)
		PhysicsRuntime.PLAYER_MASS_SETTING, PhysicsRuntime.PUSH_FORCE_SETTING:
			if not text.is_valid_float() or float(text) < 0.0 or not is_finite(float(text)):
				return "A number, 0 or more."
		Levels.FADE_SETTING:
			if not text.is_valid_float() or float(text) < 0.0 or float(text) > 5.0:
				return "Seconds, from 0 to 5."
		Levels.LIST_SETTING:
			if not text.begins_with("res://") or text.get_extension() != "tres" or text.contains(".."):
				return "A .tres file inside the project (res://…)."
		TypesExport.FOLDER_SETTING:
			if not text.begins_with("res://") or text.contains(".."):
				return "Choose a folder inside the project (res://…)."
			if Layout.is_generated(text):
				return "Not inside %s: Leveldot rewrites that folder. Your entity types go in %s." % [Layout.GENERATED, Layout.ENTITIES]
		TypesExport.OUTPUT_SETTING:
			if not text.begins_with("res://") or text.get_extension() != "json" or text.contains(".."):
				return "A .json file inside the project (res://…)."
		LevelBuilder.AFTER_REFRESH_SETTING:
			if text == "":
				return ""
			if not text.begins_with("res://") or text.get_extension() != "gd":
				return "A .gd script inside the project (res://…), or empty."
			if Layout.is_generated(text):
				return "Not inside %s: Leveldot rewrites that folder." % Layout.GENERATED
			if not FileAccess.file_exists(text):
				return "%s does not exist." % text
			var source := FileAccess.get_file_as_string(text)
			if not source.strip_edges().begins_with("@tool"):
				return "%s must start with @tool: the Godot editor runs only tool scripts." % text
			if not source.contains("func after_refresh("):
				return "%s has no func after_refresh(level_dir: String, scene_path: String) -> String." % text
	return ""


## Writes the after-refresh script's start (never over an existing file), stores it as the
## setting and asks for it to be opened. Returns "" or what went wrong.
func create_hook() -> String:
	if not FileAccess.file_exists(HOOK_PATH):
		var folder_problem := Layout.make_folder_for(HOOK_PATH)
		if folder_problem != "":
			return _hook_problem(folder_problem)
		var file := FileAccess.open(HOOK_PATH, FileAccess.WRITE)
		if file == null:
			return _hook_problem("Cannot write %s (%s)." % [HOOK_PATH, error_string(FileAccess.get_open_error())])
		file.store_string(HOOK_TEMPLATE)
		file.close()
	var problem := store(LevelBuilder.AFTER_REFRESH_SETTING, HOOK_PATH)
	if problem != "":
		return problem
	(_fields[LevelBuilder.AFTER_REFRESH_SETTING] as LineEdit).text = HOOK_PATH
	script_created.emit(HOOK_PATH)
	return ""


func _hook_problem(text: String) -> String:
	var note: Label = _problems[LevelBuilder.AFTER_REFRESH_SETTING]
	note.text = text
	note.show()
	return text


func _row_of(setting: String) -> Dictionary:
	for row: Dictionary in ROWS:
		if row.get("name", "") == setting:
			return row
	return {}


func _open_browse(setting: String, kind: String) -> void:
	if _browse == null:
		return
	_browse_for = setting
	_browse.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR if kind == "dir" else EditorFileDialog.FILE_MODE_OPEN_FILE
	_browse.access = EditorFileDialog.ACCESS_FILESYSTEM if kind == "program" else EditorFileDialog.ACCESS_RESOURCES
	_browse.filters = PackedStringArray() if kind == "dir" else PackedStringArray(["*.exe ; Program"] if kind == "program" else ["*.gd ; GDScript"])
	_browse.title = "Choose the %s" % str(_row_of(setting).label).to_lower()
	_browse.popup_file_dialog()


func _on_browsed(path: String) -> void:
	var text := path.trim_suffix("/") if path != "res://" else path
	(_fields[_browse_for] as LineEdit).text = text
	store(_browse_for, text)
