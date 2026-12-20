@tool
extends HSplitContainer
## Leveldot screen > Levels: every export of the level editor found in the project,
## what state it is in and what it holds: a list card (search, Name / Refreshed) and a details card
## with the level's actions and foldable bands. The page only shows and asks: the screen does the
## work (its commands are screen_commands.gd's, asked for with command_requested).

const UI := preload("screen_ui.gd")
const LevelEditor := preload("level_editor_launcher.gd")
const Model := preload("leveldot_model.gd")
const LevelCatalog := preload("level_catalog.gd")
const RefreshStatus := preload("refresh_status.gd")

signal refresh_requested(dirs: PackedStringArray)
signal open_scene_requested(path: String)
signal game_scene_requested(info: Dictionary)
## A level uses an entity type whose scene is not in the game: make it (New Entity…, pre-filled).
signal create_type_requested(scene_path: String)
signal show_type_requested(type_id: String)
## The scene of the game a Level Exit loads for this level was chosen (one of the
## scenes that instance its generated world).
signal scene_chosen(level_id: String, scene: String)
## A command of screen_commands.gd for the selected level.
signal command_requested(id: String)
## Right-click on a level (or its "more" button): the level's menu at this screen position.
signal context_requested(at: Vector2)

var _levels: Array = []
var _known_types := {}
var _selected := ""
var _filter: LineEdit
var _tree: Tree
var _count: Label
var _detail: VBoxContainer
var _filling := false
var _refresh_outdated_btn: Button


func _init() -> void:
	name = "Levels"
	add_theme_constant_override("separation", UI.px(4))
	_count = UI.dim("")
	# waiting levels that can be rebuilt as they are: one click refreshes them all (hidden when none)
	_refresh_outdated_btn = UI.action("Refresh Outdated", "Reload", "Rebuild every level that is waiting for a refresh. Levels that need a missing entity scene first are left out.", func() -> void: refresh_requested.emit(outdated_dirs()))
	_refresh_outdated_btn.visible = false
	var list := UI.card("Levels", "Load", [_refresh_outdated_btn, _count])
	list.custom_minimum_size.x = UI.px(300)
	list.size_flags_horizontal = Control.SIZE_FILL
	var body := UI.card_body(list)
	_filter = LineEdit.new()
	_filter.theme_type_variation = "LeveldotField"
	_filter.placeholder_text = "Search levels"
	_filter.clear_button_enabled = true
	_filter.right_icon = UI.icon("Search")
	_filter.set_meta(UI.ICON_META, "Search")
	_filter.text_changed.connect(func(_text: String) -> void: _on_filter_changed())
	body.add_child(_filter)
	_tree = Tree.new()
	_tree.theme_type_variation = "LeveldotTree"
	_tree.columns = 2
	_tree.column_titles_visible = true
	_tree.set_column_title(0, "Name")
	_tree.set_column_title(1, "Refreshed")
	_tree.set_column_title_alignment(0, HORIZONTAL_ALIGNMENT_LEFT)
	_tree.set_column_title_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
	_tree.set_column_expand(1, false)
	_tree.set_column_custom_minimum_width(1, UI.px(108))
	_tree.hide_root = true
	_tree.allow_rmb_select = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.tooltip_text = "Double-click a level to open its generated scene, right-click for its commands."
	_tree.item_selected.connect(_on_selected)
	_tree.item_activated.connect(_on_activated)
	_tree.item_mouse_selected.connect(func(at: Vector2, button: int) -> void:
		if button == MOUSE_BUTTON_RIGHT:
			context_requested.emit(_tree.get_screen_position() + at))
	body.add_child(_tree)
	add_child(list)

	var details := UI.card("Level", "PackedScene")
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_detail = UI.column(8)
	_detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var inset := MarginContainer.new()
	inset.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inset.size_flags_vertical = Control.SIZE_EXPAND_FILL
	inset.add_theme_constant_override("margin_right", UI.px(8))
	inset.add_child(_detail)
	scroll.add_child(inset)
	UI.card_body(details).add_child(scroll)
	add_child(details)


func show_model(model: Dictionary) -> void:
	_levels = model.levels
	_known_types = {}
	for definition: Dictionary in model.types.definitions:
		_known_types[definition.type_id] = true
	for definition: Dictionary in model.get("premade", []):
		_known_types[definition.type_id] = true
	if index_of(_selected) < 0:
		_selected = str(_levels[0].dir) if not _levels.is_empty() else ""
	_count.text = str(_levels.size())
	_update_refresh_outdated()
	_fill_tree()
	_show_detail()


func dirs() -> PackedStringArray:
	var out := PackedStringArray()
	for info: Dictionary in _levels:
		out.append(info.dir)
	return out


func index_of(dir: String) -> int:
	for i in _levels.size():
		if _levels[i].dir == dir:
			return i
	return -1


func selected() -> String:
	return _selected


func select(dir: String) -> void:
	if index_of(dir) < 0:
		return
	_selected = dir
	_filter.text = ""
	_fill_tree()
	_show_detail()


## Level dirs that wait for a refresh (state is not "ok") and can have one: a level that lacks
## an entity scene of the game is left out (making that scene comes first), as is an unreadable one.
func outdated_dirs() -> PackedStringArray:
	var out := PackedStringArray()
	for info: Dictionary in _levels:
		if str(info.get("state", "ok")) not in ["ok", "unreadable"] and _first_missing_scene(info) == "":
			out.append(str(info.dir))
	return out


func _first_missing_scene(info: Dictionary) -> String:
	if str(info.get("state", "")) != "missing":
		return ""
	for entry: Dictionary in info.get("types", []):
		if entry.get("missing", false):
			return str(entry.get("scene", ""))
	return ""


func _update_refresh_outdated() -> void:
	var count := outdated_dirs().size()
	_refresh_outdated_btn.visible = count > 0
	_refresh_outdated_btn.text = "Refresh Outdated (%d)" % count


## The search matches the level's name, its folder and its state: the state words themselves and
## the plain ones: "ok", "waiting" (changed / new / failed: a refresh is due), "error" (failed /
## unreadable), "missing" (an entity scene of the game is lacking).
func _matches_filter(info: Dictionary, wanted: String) -> bool:
	if str(info.name).to_lower().contains(wanted) or str(info.dir).to_lower().contains(wanted):
		return true
	var state := str(info.get("state", "")).to_lower()
	if state.contains(wanted) or str(info.get("status", "")).to_lower().contains(wanted):
		return true
	return (wanted == "waiting" and state in ["changed", "new", "failed"]) or (wanted == "error" and state in ["failed", "unreadable"])


## The search changed: when the selected level is filtered out, the first one still shown is
## selected (none: nothing), so the details never offer actions for a hidden level.
func _on_filter_changed() -> void:
	_fill_tree()
	var wanted := _filter.text.strip_edges().to_lower()
	var first := ""
	for info: Dictionary in _levels:
		if wanted == "" or _matches_filter(info, wanted):
			if str(info.dir) == _selected:
				return
			if first == "":
				first = str(info.dir)
	_selected = first
	_fill_tree()
	_show_detail()


## The list's rows as they are shown (the checks read it).
func shown_names() -> PackedStringArray:
	var out := PackedStringArray()
	var root := _tree.get_root()
	if root != null:
		for item in root.get_children():
			out.append(item.get_text(0))
	return out


func _fill_tree() -> void:
	_filling = true
	_tree.clear()
	var root := _tree.create_item()
	var wanted := _filter.text.strip_edges().to_lower()
	var names := {}
	for info: Dictionary in _levels:
		names[info.name] = int(names.get(info.name, 0)) + 1
	for info: Dictionary in _levels:
		if wanted != "" and not _matches_filter(info, wanted):
			continue
		# two exports of one level name: the folder tells them apart
		var text: String = info.name if names[info.name] == 1 else "%s  (%s)" % [info.name, str(info.dir).get_file()]
		var item := _tree.create_item(root)
		item.set_text(0, text)
		var broken := int(info.get("broken", 0))
		# a level that is up to date but leads somewhere that is not there says so in the list
		item.set_icon(0, UI.icon("StatusWarning") if info.state == "ok" and broken > 0 else UI.state_icon(info.state))
		item.set_metadata(0, info.dir)
		item.set_tooltip_text(0, "%s\n%s%s" % [info.dir, info.status, "\n" + broken_text(broken) if broken > 0 else ""])
		var when := UI.time_text(int(info.result.get("time", 0)))
		item.set_text(1, when if when != "" else "—")
		item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
		item.set_tooltip_text(1, "The last refresh of this level in this project." if when != "" else "Not refreshed in this project yet.")
		if info.dir == _selected:
			item.select(0)
	_filling = false


func _on_selected() -> void:
	if _filling:
		return
	var item := _tree.get_selected()
	if item == null:
		return
	var dir := str(item.get_metadata(0))
	if dir == _selected:
		return
	_selected = dir
	_show_detail.call_deferred()


func _on_activated() -> void:
	var at := index_of(_selected)
	if at >= 0 and _levels[at].has_scene:
		open_scene_requested.emit(_levels[at].scene_path)


func _show_detail() -> void:
	UI.clear(_detail)
	var at := index_of(_selected)
	if at < 0:
		_show_empty()
		return
	var info: Dictionary = _levels[at]
	var result: Dictionary = info.result
	var state: String = info.state
	var status: String = info.status
	var when_str := UI.time_text(int(result.get("time", 0)))
	var dur_str := RefreshStatus.duration_text(int(result.get("duration_ms", 0)))
	var meta_parts := PackedStringArray()
	if dur_str != "":
		meta_parts.append(dur_str)
	if int(result.get("objects", 0)) > 0:
		var n := int(result.get("objects", 0))
		meta_parts.append("%d object%s" % [n, "" if n == 1 else "s"])
	var meta := (" (%s)" % ", ".join(meta_parts)) if not meta_parts.is_empty() else ""
	if state == "ok" and when_str != "":
		status = "Up to date. Refreshed %s%s." % [when_str, meta]
	elif state == "warnings" and when_str != "":
		status = "Refreshed with warnings at %s%s." % [when_str, meta]
	# the state is said once, by the status line (no chip that repeats it)
	_detail.add_child(UI.subject(info.name, info.dir, []))
	_detail.add_child(UI.status(state, status))
	# a LightmapGI bake made before the latest export: a quiet line, nothing blocks
	if str(info.get("bake_note", "")) != "":
		var bake := UI.label(str(info.bake_note), true, true)
		bake.name = "StaleBakeNote"
		_detail.add_child(bake)

	# the level's actions: Refresh is the primary while the level waits or failed
	var waiting: bool = state not in ["ok", "warnings"]
	var open := UI.action("Open Scene", "PackedScene", "Open %s in the 3D editor. It is rebuilt on every refresh: put your own nodes in a scene of your own that instances it." % info.scene_path,
		func() -> void: open_scene_requested.emit(info.scene_path), not waiting)
	var game := UI.action("Create Game Scene…", "Add", "Make a scene of your own that shows this level (the generated scene as its child \"World\"). Your nodes go there and survive every refresh.",
		func() -> void: game_scene_requested.emit(info))
	open.disabled = not info.has_scene
	game.disabled = not info.has_scene
	var more := UI.bar_button("", "GuiTabMenuHl", "More commands for this level.", func() -> void: pass)
	more.pressed.connect(func() -> void: context_requested.emit(more.get_screen_position() + Vector2(0, more.size.y)))
	# a level that asks for an entity scene the game lacks cannot be refreshed: making that scene
	# is the next step, so it is the primary and Refresh is not
	var missing := ""
	if state == "missing":
		for entry: Dictionary in info.types:
			if entry.missing:
				missing = entry.scene
				break
	var row := []
	if missing != "":
		row.append(UI.action("Create %s…" % missing.get_file().get_basename().capitalize(), "Add",
			"Make the missing entity type now: a script and a scene at %s. Then refresh the level." % missing,
			func() -> void: create_type_requested.emit(missing), true))
	row.append(UI.action("Refresh", "Reload", "Rebuild %s from this export now." % info.scene_path,
		func() -> void: refresh_requested.emit(PackedStringArray([info.dir])), waiting and missing == ""))
	# the way back to the level editor: off with the reason when the export does not
	# say where its project is
	var back := UI.action("Open in Level Editor", "ExternalLink", "Open %s in the level editor." % str(info.get("source", "")).get_file(),
		func() -> void: command_requested.emit("level.open_editor"))
	back.name = "OpenInLevelEditor"
	var off := LevelEditor.problem(info)
	back.disabled = off != ""
	if off != "":
		back.tooltip_text = off
	row.append_array([open, game, back, UI.spacer(), more])
	_detail.add_child(UI.row(row, 6))
	if not info.readable:
		_last_refresh(result)
		return

	var overview := UI.band(_detail, "level.overview", "Overview")
	var summary_parts := PackedStringArray([
		"%d object%s" % [info.objects, "" if int(info.objects) == 1 else "s"],
		"%d entit%s" % [info.entities, "y" if int(info.entities) == 1 else "ies"],
	])
	if int(info.connections) > 0:
		summary_parts.append("%d connection%s" % [info.connections, "" if int(info.connections) == 1 else "s"])
	var exported := UI.time_text(int(info.exported))
	var source := str(info.get("source", ""))
	var project_value: Variant = "not recorded"
	if source != "":
		var project_label := UI.label(source.get_file(), false, true)
		project_label.theme_type_variation = "ValueLabel"
		project_label.tooltip_text = source
		project_label.mouse_filter = Control.MOUSE_FILTER_PASS
		project_value = project_label
	overview.add_child(UI.fields([
		["Contents", "  ·  ".join(summary_parts)],
		["Exported", exported if exported != "" else "—"],
		["Level project", project_value],
	], 110))

	_level_flow(info)

	if not info.types.is_empty():
		var types := UI.band(_detail, "level.types", "Entity Types", info.types.size())
		var rows := []
		for entry: Dictionary in info.types:
			rows.append([_type_cell(entry), "× %d" % entry.count, _scene_cell(entry)])
		types.add_child(UI.table(["Type", "Placed", "Scene"], rows))

	if not info.signals.is_empty() or not info.flags.is_empty():
		var snippet := LevelCatalog.code_snippet(info)
		var copy := UI.bar_button("Copy Code", "ActionCopy", "Copy the game code below.", func() -> void: DisplayServer.clipboard_set(snippet))
		var logic := UI.band(_detail, "level.logic", "Signals and Flags", info.signals.size() + info.flags.size(), [copy])
		var names := PackedStringArray()
		for signal_name: String in info.signals:
			names.append(signal_name)
		var flags := PackedStringArray()
		for flag: Dictionary in info.flags:
			flags.append("%s (starts %s)" % [flag.name, "on" if flag.initial else "off"])
		var pairs := []
		if not names.is_empty():
			pairs.append(["Signals", ", ".join(names)])
		if not flags.is_empty():
			pairs.append(["Flags", ", ".join(flags)])
		logic.add_child(UI.fields(pairs, 110))
		logic.add_child(UI.dim("Listen in your game scene:", true))
		var code := CodeEdit.new()
		code.text = snippet
		code.editable = false
		code.scroll_fit_content_height = true
		code.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		logic.add_child(code)

	_last_refresh(result)


## "2 destinations of this level are not there: see Level Flow."
static func broken_text(count: int) -> String:
	return "%d destination%s of this level %s not there: see Level Flow." % [count, "" if count == 1 else "s", "is" if count == 1 else "are"]


## Where the level leads and where it is entered from: its Player Starts, the
## scene of the game a Level Exit loads for it, its Level Exits and reactions that go to a level,
## and the ways in from the game's levels. Shown only for a level that takes part.
func _level_flow(info: Dictionary) -> void:
	var leads: Array = info.get("leads_to", [])
	var entered: Array = info.get("entered_from", [])
	if info.starts.is_empty() and info.exits.is_empty() and info.level_reactions.is_empty() and entered.is_empty():
		return
	var band := UI.band(_detail, "level.flow", "Level Flow", leads.size() + entered.size())
	if int(info.get("broken", 0)) > 0:
		band.add_child(UI.banner("warning", broken_text(int(info.broken))))
	var starts := PackedStringArray()
	for start: Dictionary in info.starts:
		starts.append("%s (default)" % start.name if start.default else str(start.name))
	band.add_child(UI.fields([
		["Player Starts", ", ".join(starts) if not starts.is_empty() else "none: a way into this level has nowhere to arrive"],
		["Scene of the game", _scene_of_game(info)]], 120))
	if not leads.is_empty():
		band.add_child(UI.heading("Leads to"))
		var rows := []
		for link: Dictionary in leads:
			rows.append([way_text(link), _level_link(link.level_name, link.dir), _arrival(link)])
		band.add_child(UI.table(["Way", "Level", "Arrive at"], rows))
	if not entered.is_empty():
		band.add_child(UI.heading("Entered from"))
		var rows := []
		for link: Dictionary in entered:
			rows.append([_level_link(link.level_name, link.dir), way_text(link), link.start_name if link.start_name != "" else "—"])
		band.add_child(UI.table(["Level", "Way", "Arrives at"], rows))
	elif not info.starts.is_empty():
		band.add_child(UI.dim("No level of this game leads here yet.", true))


## "Exit To Cellar" or "Reaction".
static func way_text(link: Dictionary) -> String:
	return "Exit %s" % link.from if link.via == "exit" else "Reaction"


## A level of the game: a link that selects it; one that is not in the game: its name, dimmed.
func _level_link(level_name: String, dir: String) -> Control:
	if dir == "":
		return UI.dim(level_name)
	if dir == _selected:
		var own := UI.label("%s (this level)" % level_name)
		own.theme_type_variation = "ValueLabel"
		return own
	return UI.link(level_name, "Show %s (%s)." % [level_name, dir], func() -> void: select.call_deferred(dir))


## The start a way arrives at, or what is wrong with it (in the warning colour).
func _arrival(link: Dictionary) -> Control:
	if link.problem != "":
		var text := UI.label(link.problem, false, true)
		text.add_theme_color_override("font_color", UI.color("warning_color"))
		return text
	return UI.label("%s%s" % [link.start_name, " (default start)" if link.default else ""], false, true)


## The scene of the game the level list names for this level (a Level Exit changes to it), with a
## chooser when several scenes show the level.
func _scene_of_game(info: Dictionary) -> Control:
	var entry: Dictionary = info.get("list", {})
	if entry.is_empty():
		return UI.label("not in the game's level list yet: refresh the level", true, true)
	var scenes: Array = entry.get("scenes", [])
	if scenes.is_empty():
		return UI.label("none: a Level Exit replaces the generated world in place. Create Game Scene… makes one.", false, true)
	if scenes.size() == 1:
		return UI.label(str(scenes[0]), false, true)
	var choose := OptionButton.new()
	choose.name = "SceneOfGame"
	choose.fit_to_longest_item = false
	choose.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	choose.tooltip_text = "Several scenes of the game show this level: a Level Exit loads the one chosen here. Until one is chosen, the first by path."
	for scene: Variant in scenes:
		choose.add_item(str(scene))
		if str(scene) == str(entry.get("scene", "")):
			choose.select(choose.item_count - 1)
	var level_id := str(info.id)
	choose.item_selected.connect(func(index: int) -> void: scene_chosen.emit(level_id, choose.get_item_text(index)))
	var note := UI.dim("chosen" if entry.get("chosen") == true else "first by path")
	return UI.row([choose, note], 6)


## A failure, a success that came with warnings, or a skipped refresh as its own band.
func _last_refresh(result: Dictionary) -> void:
	var text := str(result.get("text", ""))
	var state := str(result.get("state", ""))
	var has_warnings := state == RefreshStatus.STATE_WARNINGS or (result.get("warnings") is Array and not (result.get("warnings") as Array).is_empty()) or text.contains("\n\n")
	var is_failed: bool = state == RefreshStatus.STATE_FAILED or result.get("ok", true) != true
	var is_auto_off := state == RefreshStatus.STATE_SKIPPED and str(result.get("skip_reason", "")) == RefreshStatus.SKIP_AUTO_OFF
	if text == "" or (not is_failed and not has_warnings and not is_auto_off):
		return
	var when := UI.time_text(int(result.get("time", 0)))
	var dur := RefreshStatus.duration_text(int(result.get("duration_ms", 0)))
	var title := "Last Refresh"
	if when != "":
		title += "  ·  " + when
	if dur != "":
		title += "  ·  " + dur
	var band := UI.band(_detail, "level.last_refresh", title)
	band.add_child(UI.banner("error" if is_failed else "warning", text))


## Label / value pairs two to a row.
func _two_columns(pairs: Array) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", UI.px(12))
	grid.add_theme_constant_override("v_separation", UI.px(5))
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for pair: Array in pairs:
		var name := UI.dim(str(pair[0]))
		name.custom_minimum_size.x = UI.px(120)
		grid.add_child(name)
		var value := UI.label(str(pair[1]))
		value.theme_type_variation = "ValueLabel"
		value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(value)
	return grid


func _type_cell(entry: Dictionary) -> Control:
	var id: String = entry.type_id
	if not _known_types.has(id):
		return UI.label(id)
	return UI.link(id, "Show this type on the Entities page.", func() -> void: show_type_requested.emit(id))


func _scene_cell(entry: Dictionary) -> Control:
	if entry.scene == "" or str(entry.scene).begins_with("res://addons/leveldot_bridge/"):
		return UI.dim("Built-in")
	if not entry.missing:
		var path: String = entry.scene
		var label := UI.label(path.get_file(), false, true)
		label.tooltip_text = path
		label.mouse_filter = Control.MOUSE_FILTER_PASS
		return label
	var scene: String = entry.scene
	var text := UI.label("%s is missing" % scene, false, true)
	text.add_theme_color_override("font_color", UI.color("error_color"))
	return UI.row([text, UI.action("Create…", "Add", "Make this entity type now: a script and a scene at that path.", func() -> void: create_type_requested.emit(scene))])


func _show_empty() -> void:
	var find := UI.button("Refresh from a level.json…", "Load", "Refresh an export by picking its level.json.", func() -> void: command_requested.emit("level.find"))
	_detail.add_child(UI.empty_state("Load", "No levels yet",
		"Link this Godot project in Leveldot Editor and press Ctrl+E to export a level here.",
		[find]))
