@tool
extends HSplitContainer
## Leveldot screen > Entities: the game's entity types as the level editor will see
## them (scenes under the entities folder whose root script extends LeveldotEntity), what was left out
## of each and why, where each is placed. A list card (search, categories, Name / Placed) and a
## details card with the type's actions and foldable bands; New Entity… / New Effect… are on the
## screen's top row.

const UI := preload("screen_ui.gd")
const Commands := preload("screen_commands.gd")

signal new_requested(template: String)
signal open_scene_requested(path: String)
signal show_level_requested(dir: String)
## Add Property / Add to Performs / Add to Announces on a band of the type's sheet:
## `kind` "property", "input" or "output".
signal add_member_requested(kind: String)
## A command of screen_commands.gd for the selected type.
signal command_requested(id: String)
## Right-click on a type (or its "more" button): the type's menu at this screen position.
signal context_requested(at: Vector2)

var _types := {}
var _premade: Array = []
var _usage := {}
var _selected := ""
var _filter: LineEdit
var _tree: Tree
var _count: Label
var _detail: VBoxContainer
var _filling := false


func _init() -> void:
	name = "Entities"
	add_theme_constant_override("separation", UI.px(4))
	_count = UI.dim("")
	var list := UI.card("Entity Types", "PackedScene", [_count])
	list.custom_minimum_size.x = UI.px(300)
	list.size_flags_horizontal = Control.SIZE_FILL
	var body := UI.card_body(list)
	_filter = LineEdit.new()
	_filter.theme_type_variation = "LeveldotField"
	_filter.placeholder_text = "Search types"
	_filter.clear_button_enabled = true
	_filter.right_icon = UI.icon("Search")
	_filter.set_meta(UI.ICON_META, "Search")
	_filter.text_changed.connect(func(_text: String) -> void: _fill_tree())
	body.add_child(_filter)
	_tree = Tree.new()
	_tree.theme_type_variation = "LeveldotTree"
	_tree.columns = 2
	_tree.column_titles_visible = true
	_tree.set_column_title(0, "Name")
	_tree.set_column_title(1, "Placed")
	_tree.set_column_title_alignment(0, HORIZONTAL_ALIGNMENT_LEFT)
	_tree.set_column_title_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
	_tree.set_column_expand(1, false)
	_tree.set_column_custom_minimum_width(1, UI.px(64))
	_tree.hide_root = true
	_tree.allow_rmb_select = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.tooltip_text = "Double-click a type to open its scene, right-click for its commands."
	_tree.item_selected.connect(_on_selected)
	_tree.item_activated.connect(_on_activated)
	_tree.item_mouse_selected.connect(func(at: Vector2, button: int) -> void:
		if button == MOUSE_BUTTON_RIGHT and _tree.get_selected() != null and _tree.get_selected().get_metadata(0) != null:
			context_requested.emit(_tree.get_screen_position() + at))
	body.add_child(_tree)
	add_child(list)

	var details := UI.card("Entity Type", "Script")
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
	_types = model.types
	_premade = model.get("premade", [])
	_usage = model.usage
	if _definition(_selected).is_empty():
		_selected = str(_types.definitions[0].type_id) if not _types.definitions.is_empty() else ""
	_count.text = str(_types.definitions.size())
	_fill_tree()
	_show_detail()


func type_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for definition: Dictionary in _types.get("definitions", []):
		out.append(definition.type_id)
	return out


func premade_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for definition: Dictionary in _premade:
		out.append(definition.type_id)
	return out


func selected() -> String:
	return _selected


func select(type_id: String) -> void:
	if _definition(type_id).is_empty():
		return
	_selected = type_id
	_filter.text = ""
	_fill_tree()
	_show_detail()


func _definition(type_id: String) -> Dictionary:
	for definition: Dictionary in _types.get("definitions", []):
		if definition.type_id == type_id:
			return definition
	for definition: Dictionary in _premade:
		if definition.type_id == type_id:
			return definition
	return {}


func _skipped_of(scene: String) -> Array:
	var out := []
	for entry: Dictionary in _types.get("skipped", []):
		if entry.scene == scene:
			out.append(entry)
	return out


func _placed(type_id: String) -> int:
	var total := 0
	for entry: Dictionary in _usage.get(type_id, []):
		total += int(entry.count)
	return total


func _fill_tree() -> void:
	_filling = true
	_tree.clear()
	var root := _tree.create_item()
	var wanted := _filter.text.strip_edges().to_lower()
	var folders := {}
	for definition: Dictionary in _types.get("definitions", []):
		var id: String = definition.type_id
		if wanted != "" and not (id.contains(wanted) or str(definition.display_name).to_lower().contains(wanted) or str(definition.category).to_lower().contains(wanted)):
			continue
		var category: String = definition.category
		if not folders.has(category):
			var folder := _tree.create_item(root)
			folder.set_text(0, category)
			folder.set_icon(0, UI.icon("Folder"))
			folder.set_selectable(0, false)
			folder.set_selectable(1, false)
			folders[category] = folder
		var item := _tree.create_item(folders[category])
		item.set_text(0, definition.display_name)
		item.set_metadata(0, id)
		item.set_tooltip_text(0, "%s\n%s" % [id, definition.runtime_scene])
		var left_out := _skipped_of(definition.runtime_scene).size()
		item.set_icon(0, UI.icon("StatusWarning" if left_out > 0 else "PackedScene"))
		var placed := _placed(id)
		item.set_text(1, str(placed) if placed > 0 else "—")
		item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
		item.set_tooltip_text(1, "Placed %d time%s in the exported levels." % [placed, "" if placed == 1 else "s"])
		if id == _selected:
			item.select(0)
	# Premade Entities: built-in Leveldot entities grouped by category, read-only for code inspection
	var premade_matches := []
	for definition: Dictionary in _premade:
		var id: String = definition.type_id
		if wanted != "" and not (id.contains(wanted) or str(definition.display_name).to_lower().contains(wanted) or str(definition.category).to_lower().contains(wanted) or "premade entities".contains(wanted)):
			continue
		premade_matches.append(definition)
	if not premade_matches.is_empty():
		var premade_root := _tree.create_item(root)
		premade_root.set_text(0, "Premade Entities")
		premade_root.set_icon(0, UI.icon("Folder"))
		premade_root.set_selectable(0, false)
		premade_root.set_selectable(1, false)
		var has_custom: bool = not (_types.get("definitions", []) as Array).is_empty()
		var groups := {}
		var selected_item: TreeItem = null
		for definition: Dictionary in premade_matches:
			var group_name: String = definition.category
			if not groups.has(group_name):
				var group_item := _tree.create_item(premade_root)
				group_item.set_text(0, group_name)
				group_item.set_icon(0, UI.icon("Folder"))
				group_item.set_selectable(0, false)
				group_item.set_selectable(1, false)
				group_item.collapsed = has_custom and wanted == ""
				groups[group_name] = group_item
			var id: String = definition.type_id
			var item := _tree.create_item(groups[group_name])
			item.set_text(0, definition.display_name)
			item.set_metadata(0, id)
			item.set_tooltip_text(0, "%s\n%s" % [id, definition.runtime_scene])
			item.set_icon(0, UI.icon("PackedScene"))
			var placed := _placed(id)
			item.set_text(1, str(placed) if placed > 0 else "—")
			item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
			item.set_tooltip_text(1, "Placed %d time%s in the exported levels." % [placed, "" if placed == 1 else "s"])
			if id == _selected:
				(groups[group_name] as TreeItem).collapsed = false
				item.select(0)
				selected_item = item
		if selected_item != null:
			_tree.scroll_to_item(selected_item)
	_filling = false


func _on_selected() -> void:
	if _filling:
		return
	var item := _tree.get_selected()
	if item == null or item.get_metadata(0) == null:
		return
	if str(item.get_metadata(0)) == _selected:
		return
	_selected = str(item.get_metadata(0))
	_show_detail.call_deferred()


func _on_activated() -> void:
	var definition := _definition(_selected)
	if not definition.is_empty():
		open_scene_requested.emit(definition.runtime_scene)


func _show_detail() -> void:
	UI.clear(_detail)
	if not _types.errors.is_empty():
		_detail.add_child(UI.banner("error", "The types file is not written until this is solved:\n• " + "\n• ".join(PackedStringArray(_types.errors))))
	var definition := _definition(_selected)
	if definition.is_empty():
		if _types.definitions.is_empty():
			_show_empty()
		return
	var is_premade: bool = definition.get("premade", false) == true
	var scene: String = definition.runtime_scene
	var script: String = str(definition.get("script", "")) if is_premade else str(_types.scripts.get(definition.type_id, ""))
	var id: String = definition.type_id
	var left_out := [] if is_premade else _skipped_of(scene)
	var chips := []
	if is_premade:
		chips.append(UI.chip("PREMADE", "Quiet"))
	if not left_out.is_empty():
		chips.append(UI.chip("%d LEFT OUT" % left_out.size(), "Warning"))
	chips.append(UI.tool_button("ActionCopy", "Copy type id (%s)." % id, func() -> void: command_requested.emit("entity.copy_id")))
	_detail.add_child(UI.subject(definition.display_name, id, chips))
	if str(definition.get("description", "")) != "":
		_detail.add_child(UI.label(definition.description, false, true))

	var open_script := UI.action("Open Script", "Script", "Open %s." % script, func() -> void: command_requested.emit("entity.open_script"))
	open_script.disabled = script == ""
	var more := UI.bar_button("", "GuiTabMenuHl", "More commands for this type.", func() -> void: pass)
	more.pressed.connect(func() -> void: context_requested.emit(more.get_screen_position() + Vector2(0, more.size.y)))
	_detail.add_child(UI.row([
		UI.action("Open Scene", "PackedScene", "Open %s in the 3D editor." % scene, func() -> void: open_scene_requested.emit(scene), true),
		open_script, UI.spacer(), more], 6))

	var overview := UI.band(_detail, "type.overview", "Overview")
	var size: Array = definition.editor_visual["size"]
	var scene_label := UI.label(scene.get_file(), false, true)
	scene_label.theme_type_variation = "ValueLabel"
	scene_label.tooltip_text = scene
	scene_label.mouse_filter = Control.MOUSE_FILTER_PASS
	var script_value: Variant = "none"
	if script != "":
		var script_label := UI.label(script.get_file(), false, true)
		script_label.theme_type_variation = "ValueLabel"
		script_label.tooltip_text = script
		script_label.mouse_filter = Control.MOUSE_FILTER_PASS
		script_value = script_label
	overview.add_child(UI.fields([
		["Scene", scene_label],
		["Script", script_value],
		["Editor size", "%s × %s × %s m" % [String.num(size[0], 3), String.num(size[1], 3), String.num(size[2], 3)]]], 110))
	if is_premade:
		overview.add_child(UI.dim("Built-in Leveldot entity (read-only). Open its script or scene to inspect how it works.", true))

	if not is_premade:
		if not left_out.is_empty():
			var lines := PackedStringArray()
			for entry: Dictionary in left_out:
				lines.append("• %s %s: %s" % [{"output": "signal", "input": "func", "property": "@export var"}.get(entry.kind, entry.kind), entry.name, entry.reason])
			var band := UI.band(_detail, "type.left_out", "Left Out", left_out.size())
			band.add_child(UI.banner("warning", "The level editor does not see %s:\n%s" % ["it" if left_out.size() == 1 else "them", "\n".join(lines)]))

		var properties: Dictionary = definition.properties
		var props := UI.band(_detail, "type.properties", "Properties", properties.size(), [_add_button("property", script)])
		_hint(props, "Set per entity in the level: an @export var in the script.")
		if not properties.is_empty():
			var rows := []
			for key: String in properties:
				var rule: Dictionary = properties[key]
				rows.append([key, "%s  ·  default %s" % [_type_text(rule), UI.value_text(rule.type, rule.default)], str(rule.get("description", ""))])
			props.add_child(UI.members(rows))
		else:
			props.get_parent().hide()
		_ports("type.inputs", "Performs", definition.inputs, "What a connection can make it do: a public func in the script.", _add_button("input", script))
		_ports("type.outputs", "Announces", definition.outputs, "What it tells the level: a signal in the script.", _add_button("output", script))

	var used: Array = _usage.get(id, [])
	if not used.is_empty():
		var placed := UI.band(_detail, "type.placed", "Placed In", used.size())
		var links := HFlowContainer.new()
		links.add_theme_constant_override("h_separation", UI.px(16))
		for entry: Dictionary in used:
			var dir: String = entry.dir
			var link := LinkButton.new()
			link.text = "%s × %d" % [entry.level, entry.count]
			link.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
			link.tooltip_text = "Show the level %s." % dir
			link.pressed.connect(func() -> void: show_level_requested.emit(dir))
			links.add_child(link)
		placed.add_child(links)


func _ports(key: String, title: String, ports: Dictionary, hint: String, add: Button) -> void:
	var band := UI.band(_detail, key, title, ports.size(), [add])
	_hint(band, hint)
	if ports.is_empty():
		band.get_parent().hide()
		return
	var rows := []
	for port_name: String in ports:
		var port: Dictionary = ports[port_name]
		rows.append([port_name, "" if port.payload_type == "void" else "with a %s value" % port.payload_type, str(port.get("description", ""))])
	band.add_child(UI.members(rows))


## The Add button at the right of a band's title: one member of `kind` into the type's script.
func _add_button(kind: String, script: String) -> Button:
	var id: String = {"property": "entity.add_property", "input": "entity.add_input", "output": "entity.add_output"}[kind]
	var out := UI.bar_button(str(Commands.ALL[id].label).trim_suffix("…"), "Add", str(Commands.ALL[id].tip), func() -> void: add_member_requested.emit(kind))
	out.name = "Add_" + kind
	out.disabled = script == ""
	if script == "":
		out.tooltip_text = "The type's scene has no script of its own."
	return out


## What a band holds, as the tooltip of its title (not a line of text under it).
func _hint(content: Control, text: String) -> void:
	# UI.band: [line: head, …] then the inset that holds `content`
	var inset := content.get_parent()
	var line := inset.get_parent().get_child(inset.get_index() - 1)
	(line.get_child(0) as Control).tooltip_text = text


func _type_text(rule: Dictionary) -> String:
	var text: String = rule.type
	if rule.has("values"):
		text = "one of " + ", ".join(PackedStringArray(rule["values"]))
	if rule.has("min") or rule.has("max"):
		text += "  %s … %s" % [str(rule.get("min", "")), str(rule.get("max", ""))]
	return text


func _show_empty() -> void:
	_detail.add_child(UI.empty_state("PackedScene", "No entity types yet",
		"Create scenes under %s extending LeveldotEntity so you can place and wire them in Leveldot Editor." % _types.folder,
		[UI.button("New Entity…", "Add", "Create a new entity type or particle effect.", func() -> void: new_requested.emit("empty"))]))
