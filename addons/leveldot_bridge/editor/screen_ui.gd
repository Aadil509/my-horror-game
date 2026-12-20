@tool
extends RefCounted
## Pieces the pages of the Leveldot screen share. Everything is drawn with the Godot
## editor's own theme (fonts, colours, icons, scale), so the screen looks like the rest of the
## editor in every editor theme.

## The main-screen button's picture: the Leveldot logo (the same picture as
## the level editor's window and exe), a 64 px PNG kept as text so the bridge payload stays text.
const ICON_PNG_BASE64 := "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"

const RefreshStatus := preload("refresh_status.gd")

## What each level state looks like: editor icon and editor colour.
const STATE_LOOK := {
	"ok": ["StatusSuccess", "success_color"],
	"warnings": ["StatusWarning", "warning_color"],
	"noticed": ["Reload", "accent_color"],
	"waiting": ["Reload", "accent_color"],
	"refreshing": ["Reload", "accent_color"],
	"new": ["NodeInfo", "accent_color"],
	"changed": ["Reload", "accent_color"],
	"failed": ["StatusError", "error_color"],
	"missing": ["StatusError", "error_color"],
	"unreadable": ["StatusError", "error_color"],
}


static func scale() -> float:
	return EditorInterface.get_editor_scale()


static func px(value: float) -> int:
	return int(round(value * scale()))


static func screen_icon() -> Texture2D:
	var image := Image.new()
	if image.load_png_from_buffer(Marshalls.base64_to_raw(ICON_PNG_BASE64)) != OK:
		return null
	image.resize(px(16), px(16), Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(image)


## An icon of the editor's own set (null when this editor version has none of that name).
static func icon(name: String) -> Texture2D:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_icon(name, "EditorIcons") if theme.has_icon(name, "EditorIcons") else null


## A colour of the editor theme: "accent_color", "success_color", "warning_color", "error_color"…
static func color(name: String) -> Color:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_color(name, "Editor") if theme.has_color(name, "Editor") else Color.WHITE


static func state_icon(state: String) -> Texture2D:
	return icon(STATE_LOOK.get(state, STATE_LOOK.ok)[0])


static func state_color(state: String) -> Color:
	return color(STATE_LOOK.get(state, STATE_LOOK.ok)[1])


## `size`: "small" (a section's heading), "medium" or "large" (the page's subject).
static func heading(text: String, size := "small") -> Label:
	var out := Label.new()
	out.text = text
	out.theme_type_variation = {"small": "HeaderSmall", "medium": "HeaderMedium", "large": "HeaderLarge"}[size]
	return out


static func label(text: String, dim := false, wrap := false) -> Label:
	var out := Label.new()
	out.text = text
	if dim:
		out.modulate.a = 0.65
	if wrap:
		out.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		out.custom_minimum_size.x = px(120)
	return out


static func button(text: String, icon_name: String, tooltip: String, pressed: Callable) -> Button:
	var out := Button.new()
	out.text = text
	out.icon = icon(icon_name)
	out.set_meta(ICON_META, icon_name)
	out.tooltip_text = tooltip
	out.pressed.connect(pressed)
	return out


## The editor draws its icons again for a light or dark theme: a control made by button() or
## picture() keeps its icon's name, and this puts the new picture on every one under `root`
## (the cards, the top row and the status bar are built once, not with the pages).
const ICON_META := &"leveldot_icon"


static func refresh_icons(root: Node) -> void:
	if root.has_meta(ICON_META):
		var texture := icon(str(root.get_meta(ICON_META)))
		if root is Button:
			(root as Button).icon = texture
		elif root is TextureRect:
			(root as TextureRect).texture = texture
		elif root is LineEdit:
			(root as LineEdit).right_icon = texture
	for child: Node in root.get_children():
		refresh_icons(child)


## A small icon-only button inside a row.
static func tool_button(icon_name: String, tooltip: String, pressed: Callable) -> Button:
	var out := button("", icon_name, tooltip, pressed)
	out.flat = true
	return out


static func row(children: Array, separation := 8) -> HBoxContainer:
	var out := HBoxContainer.new()
	out.add_theme_constant_override("separation", px(separation))
	for child: Control in children:
		out.add_child(child)
	return out


static func column(separation := 8) -> VBoxContainer:
	var out := VBoxContainer.new()
	out.add_theme_constant_override("separation", px(separation))
	return out


static func spacer() -> Control:
	var out := Control.new()
	out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return out


static func margin(child: Control, amount := 12) -> MarginContainer:
	var out := MarginContainer.new()
	out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		out.add_theme_constant_override(side, px(amount))
	out.add_child(child)
	return out


## An icon and a line of text in the state's colour.
static func status(state: String, text: String) -> HBoxContainer:
	var picture := TextureRect.new()
	picture.texture = state_icon(state)
	picture.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	var line := label(text, false, true)
	line.add_theme_color_override("font_color", state_color(state))
	return row([picture, line], 6)


## A boxed note: `kind` "warning", "error" or "info".
static func banner(kind: String, text: String) -> PanelContainer:
	var look: Array = {"warning": ["StatusWarning", "warning_color"], "error": ["StatusError", "error_color"], "info": ["NodeInfo", "accent_color"]}[kind]
	var tint := color(look[1])
	var box := StyleBoxFlat.new()
	box.bg_color = Color(tint, 0.16)
	box.set_corner_radius_all(px(4))
	box.set_content_margin_all(px(8))
	var picture := TextureRect.new()
	picture.texture = icon(look[0])
	picture.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	picture.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", box)
	panel.add_child(row([picture, label(text, false, true)], 8))
	return panel


## Name / value pairs side by side: [["Objects", "124"], ...].
static func facts(pairs: Array) -> HFlowContainer:
	var out := HFlowContainer.new()
	out.add_theme_constant_override("h_separation", px(24))
	out.add_theme_constant_override("v_separation", px(6))
	for pair: Array in pairs:
		var value := label(str(pair[1]))
		value.theme_type_variation = "HeaderSmall"
		var cell := column(0)
		cell.add_child(label(str(pair[0]), true))
		cell.add_child(value)
		out.add_child(cell)
	return out


## A table of read-only text: `headers` are the column names, each of `rows` holds one String or
## Control per column. The last column takes the room that is left and wraps.
static func table(headers: Array, rows: Array) -> PanelContainer:
	var grid := GridContainer.new()
	grid.columns = headers.size()
	grid.add_theme_constant_override("h_separation", px(18))
	grid.add_theme_constant_override("v_separation", px(5))
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for header: String in headers:
		var head := label(header.to_upper())
		head.theme_type_variation = "TableHead"
		grid.add_child(head)
	for cells: Array in rows:
		for i in headers.size():
			var cell: Variant = cells[i] if i < cells.size() else ""
			if cell is Control:
				(cell as Control).size_flags_vertical = Control.SIZE_SHRINK_CENTER
				grid.add_child(cell)
			else:
				var text := label(str(cell), false, i == headers.size() - 1)
				text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				text.size_flags_vertical = Control.SIZE_FILL
				if i == 0:
					text.theme_type_variation = "ValueLabel"
				grid.add_child(text)
	var well := PanelContainer.new()
	well.theme_type_variation = "LeveldotWell"
	well.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	well.add_child(grid)
	return well


## Members of an entity type (properties, Performs, Announces), one block each in a well: the
## name with its short facts (`detail`: type, default, value) on one line, the description as a
## wrapped line under it. A description column in a table was squeezed to a few words a line.
## rows: [[name, detail, description], …].
static func members(rows: Array) -> PanelContainer:
	var list := column(8)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for cells: Array in rows:
		var block := column(1)
		var name := label(str(cells[0]))
		name.theme_type_variation = "ValueLabel"
		var head := row([name], 10)
		if str(cells[1]) != "":
			var facts := dim(str(cells[1]))
			facts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			facts.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			facts.tooltip_text = str(cells[1])
			facts.mouse_filter = Control.MOUSE_FILTER_PASS
			head.add_child(facts)
		block.add_child(head)
		if cells.size() > 2 and str(cells[2]) != "":
			block.add_child(dim(str(cells[2]), true))
		list.add_child(block)
	var well := PanelContainer.new()
	well.theme_type_variation = "LeveldotWell"
	well.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	well.add_child(list)
	return well


## ---- the level editor's pieces (their look is screen_theme.gd's) ----

## Open / closed bands, remembered per project in the editor's metadata: key -> true when folded.
const FOLD_SECTION := "leveldot_bridge_screen"
const FOLD_KEY := "folded"
static var _folded: Variant = null


## A link in a table cell or a field: its text starts where a Label's text does (a LinkButton
## has no inner margin, a Label has the editor's), so it lines up with the column's heading.
static func link(text: String, tooltip: String, pressed: Callable) -> MarginContainer:
	var button := LinkButton.new()
	button.text = text
	button.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
	button.tooltip_text = tooltip
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	button.pressed.connect(pressed)
	var out := MarginContainer.new()
	var label_box: StyleBox = EditorInterface.get_editor_theme().get_stylebox("normal", "Label")
	for side: Array in [["margin_left", SIDE_LEFT], ["margin_right", SIDE_RIGHT]]:
		out.add_theme_constant_override(side[0], int(label_box.get_margin(side[1])) if label_box != null else 0)
	out.add_child(button)
	return out


static func dim(text: String, wrap := false) -> Label:
	var out := label(text, false, wrap)
	out.theme_type_variation = "DimLabel"
	return out


static func styled(control: Control, variation: String) -> Control:
	control.theme_type_variation = variation
	return control


## A command on a bar or strip: no fill until hovered (the level editor's BarButton).
static func bar_button(text: String, icon_name: String, tooltip: String, pressed: Callable) -> Button:
	var out := button(text, icon_name, tooltip, pressed)
	out.theme_type_variation = "BarButton"
	out.focus_mode = Control.FOCUS_NONE
	return out


## A button of a form or of a subject's action row; `primary` makes it the one dominant action.
static func action(text: String, icon_name: String, tooltip: String, pressed: Callable, primary := false) -> Button:
	var out := button(text, icon_name, tooltip, pressed)
	out.theme_type_variation = "PrimaryButton" if primary else "FormButton"
	return out


## A small filled block: `kind` Accent, Ok, Warning, Error, Info or Quiet.
static func chip(text: String, kind := "Accent") -> PanelContainer:
	var out := PanelContainer.new()
	out.theme_type_variation = "Chip" + kind
	out.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var words := Label.new()
	words.text = text
	words.theme_type_variation = "QuietChipLabel" if kind == "Quiet" else "ChipLabel"
	out.add_child(words)
	return out


static func picture(icon_name: String, size := 16) -> TextureRect:
	var out := TextureRect.new()
	out.texture = icon(icon_name)
	out.set_meta(ICON_META, icon_name)
	out.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	out.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	out.custom_minimum_size = Vector2(px(size), px(size))
	out.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return out


## A card on the canvas with its header row (icon, dim title, then `right` at the right end).
## The content goes into card_body(card).
static func card(title: String, icon_name: String, right: Array = []) -> PanelContainer:
	var out := PanelContainer.new()
	out.theme_type_variation = "LeveldotCard"
	out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	out.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var stack := column(0)
	out.add_child(stack)
	var header := PanelContainer.new()
	header.theme_type_variation = "LeveldotCardHeader"
	var title_label := label(title)
	title_label.theme_type_variation = "PanelTitle"
	var line := row([picture(icon_name), title_label, spacer()], 6)
	for control: Control in right:
		line.add_child(control)
	line.custom_minimum_size.y = px(24)
	header.add_child(line)
	stack.add_child(header)
	var body := column(6)
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stack.add_child(margin(body, 8))
	stack.get_child(1).size_flags_vertical = Control.SIZE_EXPAND_FILL
	out.set_meta("body", body)
	out.set_meta("title", title_label)
	return out


static func card_body(card_panel: PanelContainer) -> VBoxContainer:
	return card_panel.get_meta("body")


static func is_folded(key: String) -> bool:
	_load_folds()
	return bool((_folded as Dictionary).get(key, false))


static func set_folded(key: String, folded: bool) -> void:
	_load_folds()
	var folds: Dictionary = _folded
	if folded:
		folds[key] = true
	else:
		folds.erase(key)
	EditorInterface.get_editor_settings().set_project_metadata(FOLD_SECTION, FOLD_KEY, folds.duplicate())


static func _load_folds() -> void:
	if _folded == null:
		var stored: Variant = EditorInterface.get_editor_settings().get_project_metadata(FOLD_SECTION, FOLD_KEY, {})
		_folded = (stored as Dictionary).duplicate() if stored is Dictionary else {}


## A foldable section of the details (the level editor's band): adds the band and its content to
## `parent` and returns the content to fill. `key` names it for the remembered open / closed state.
static func band(parent: Control, key: String, title: String, count := -1, right: Array = []) -> VBoxContainer:
	var head := Button.new()
	head.theme_type_variation = "Band"
	head.toggle_mode = true
	head.focus_mode = Control.FOCUS_NONE
	head.alignment = HORIZONTAL_ALIGNMENT_LEFT
	head.text = title if count < 0 else "%s  (%d)" % [title, count]
	head.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.name = "Band_" + key.validate_node_name()
	var content := column(6)
	var inset := MarginContainer.new()
	inset.add_theme_constant_override("margin_left", px(6))
	inset.add_theme_constant_override("margin_top", px(2))
	inset.add_theme_constant_override("margin_bottom", px(6))
	inset.add_child(content)
	var open := not is_folded(key)
	head.button_pressed = open
	inset.visible = open
	head.icon = icon("GuiTreeArrowDown" if open else "GuiTreeArrowRight")
	head.toggled.connect(func(on: bool) -> void:
		inset.visible = on
		head.icon = icon("GuiTreeArrowDown" if on else "GuiTreeArrowRight")
		set_folded(key, not on))
	var line := row([head], 4)
	for control: Control in right:
		line.add_child(control)
	parent.add_child(line)
	parent.add_child(inset)
	return content


## Label / value rows like the level editor's Details: [["Objects", "124"], ["Scene", control], …].
static func fields(pairs: Array, label_width := 130) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", px(12))
	grid.add_theme_constant_override("v_separation", px(5))
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for pair: Array in pairs:
		var name := dim(str(pair[0]))
		name.custom_minimum_size.x = px(label_width)
		grid.add_child(name)
		if pair[1] is Control:
			(pair[1] as Control).size_flags_horizontal = Control.SIZE_EXPAND_FILL
			grid.add_child(pair[1])
		else:
			var value := label(str(pair[1]), false, true)
			value.theme_type_variation = "ValueLabel"
			grid.add_child(value)
	return grid


## A list or details that has nothing to show: icon, what this is, what to do, at most three
## actions (the first is the primary).
static func empty_state(icon_name: String, title: String, line: String, actions: Array = []) -> VBoxContainer:
	var out := column(8)
	out.alignment = BoxContainer.ALIGNMENT_CENTER
	out.size_flags_vertical = Control.SIZE_EXPAND_FILL
	out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var big := picture(icon_name, 32)
	big.modulate.a = 0.55
	big.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	out.add_child(big)
	var head := label(title)
	head.theme_type_variation = "SubjectLabel"
	head.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	out.add_child(head)
	var words := dim(line, true)
	words.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	words.custom_minimum_size.x = px(260)
	out.add_child(words)
	if not actions.is_empty():
		var buttons := row([], 6)
		buttons.alignment = BoxContainer.ALIGNMENT_CENTER
		for i in mini(actions.size(), 3):
			var b: Button = actions[i]
			b.theme_type_variation = "PrimaryButton" if i == 0 else "FormButton"
			buttons.add_child(b)
		out.add_child(buttons)
	return out


## The header of a subject in the details card: its name, a dim line under it, chips at the right.
static func subject(title: String, line: String, chips: Array = []) -> HBoxContainer:
	var words := column(1)
	words.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var head := label(title)
	head.theme_type_variation = "SubjectLabel"
	head.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.clip_text = true
	words.add_child(head)
	if line != "":
		var under := dim(line)
		under.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		under.clip_text = true
		words.add_child(under)
	var out := row([words], 6)
	for c: Control in chips:
		out.add_child(c)
	return out


## Removes and frees every child (the caller is never one of them: see the rule in,
## "a page is rebuilt one frame after the click, never inside the signal").
static func clear(node: Node) -> void:
	for child in node.get_children():
		node.remove_child(child)
		child.queue_free()


## "14:03:12" today, "12 Nov 14:03:12" on another day, "" for 0.
static func time_text(unix: int) -> String:
	return RefreshStatus.time_text(unix, true)


## A property's default as the user would write it.
static func value_text(type: String, value: Variant) -> String:
	match type:
		"bool":
			return "true" if value == true else "false"
		"vector3":
			if value is Array and value.size() == 3:
				return "%s, %s, %s" % [String.num(value[0], 3), String.num(value[1], 3), String.num(value[2], 3)]
		"color":
			if value is Array and value.size() == 4:
				return "#" + Color(value[0], value[1], value[2], value[3]).to_html(value[3] < 1.0)
		"string", "enum":
			return "\"%s\"" % str(value)
		"int":
			return str(int(value))
		"float":
			return String.num(float(value), 4)
	return str(value)
