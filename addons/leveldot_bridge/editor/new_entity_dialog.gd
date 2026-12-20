@tool
extends ConfirmationDialog
## Leveldot screen > Entities > New Entity… / New Effect…: asks what the new entity type is
## and shows, while you type, the files it will write and the script itself. The writing is
## entity_scaffold.gd's; this window only collects the request.

const UI := preload("screen_ui.gd")
const Scaffold := preload("entity_scaffold.gd")
const Presets := preload("../runtime/effects/effect_presets.gd")

## The files exist now: scaffold result, and whether the user wants the scene opened.
signal created(result: Dictionary, open_scene: bool)

## How wide the form at the left is (unscaled pixels): it stays this wide, the script takes the rest.
const FORM_WIDTH := 480
const PORT_LABELS := {"": "no value", "bool": "bool", "int": "int", "float": "float", "String": "String", "Vector3": "Vector3"}
const LISTS := {
	"properties": {"title": "Properties", "add": "Add Property", "hint": "A setting per entity in the level: speed, colour, starts open…", "placeholder": "speed"},
	"inputs": {"title": "Performs", "add": "Add to Performs", "hint": "What a connection can make it do: open, turn_on…", "placeholder": "open"},
	"outputs": {"title": "Announces", "add": "Add to Announces", "hint": "What it tells the level: opened, picked_up…", "placeholder": "opened"},
}

var _name: LineEdit
var _category: LineEdit
var _categories: MenuButton
var _template: OptionButton
var _template_note: Label
var _look_row: Control
var _look: OptionButton
var _description: LineEdit
var _rows := {}  # list key -> VBoxContainer of rows
var _given := {}  # list key -> [PanelContainer, Label]: what the Starts as template already has there
var _legend_template: Label
var _outcome: Label
var _open_after: CheckBox
var _code: CodeEdit
var _preview: SubViewportContainer
var _stage: Node3D
var _filling := false


func _init() -> void:
	title = "New Entity Type"
	ok_button_text = "Create"
	dialog_hide_on_ok = false
	min_size = Vector2i(UI.px(800), UI.px(440))
	confirmed.connect(_on_confirmed)

	var form := UI.column(8)
	form.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name = LineEdit.new()
	_name.theme_type_variation = "LeveldotField"
	_name.placeholder_text = "Pressure Plate"
	_name.text_changed.connect(_edited)
	form.add_child(_field("Name", _name))
	_category = LineEdit.new()
	_category.theme_type_variation = "LeveldotField"
	_category.placeholder_text = "optional sub-folder: props/lights"
	_category.text_changed.connect(_edited)
	_categories = MenuButton.new()
	_categories.flat = true
	_categories.icon = UI.icon("Folder")
	_categories.set_meta(UI.ICON_META, "Folder")
	_categories.tooltip_text = "The sub-folders the game's entity types already use."
	_categories.get_popup().id_pressed.connect(func(id: int) -> void:
		_category.text = _categories.get_popup().get_item_text(id)
		_changed())
	var category_row := _field("Category", _category)
	category_row.add_child(_categories)
	form.add_child(category_row)
	_template = OptionButton.new()
	for key: String in Scaffold.TEMPLATES:
		_template.add_item(Scaffold.TEMPLATE_INFO[key].name)
	_template.item_selected.connect(_edited)
	form.add_child(_field("Starts as", _template))
	_template_note = UI.label("", true, true)
	form.add_child(_indented(_template_note))
	_look = OptionButton.new()
	_look.add_item("Blank (a plain fountain of dots)")
	for preset: String in Presets.ORDER:
		_look.add_item("%s (a copy to change)" % Presets.INFO[preset].name)
	_look.item_selected.connect(_edited)
	_look_row = _field("Looks like", _look)
	form.add_child(_look_row)
	_description = LineEdit.new()
	_description.theme_type_variation = "LeveldotField"
	_description.placeholder_text = "what the level designer reads about it (optional)"
	_description.text_changed.connect(_edited)
	form.add_child(_field("Description", _description))
	for key: String in LISTS:
		var head := PanelContainer.new()
		head.theme_type_variation = "LeveldotWell"
		var list_key := key
		head.add_child(UI.row([UI.styled(UI.label(LISTS[key].title), "PanelTitle"), UI.spacer(),
			UI.bar_button(LISTS[key].add, "Add", LISTS[key].hint, func() -> void: _add_row(list_key, {}))], 6))
		var gap := Control.new()
		gap.custom_minimum_size.y = UI.px(4)
		form.add_child(gap)
		form.add_child(head)
		form.add_child(UI.dim(LISTS[key].hint, true))
		var given_text := UI.label("", false, true)
		var given := _tinted(given_text, "template")
		given.tooltip_text = "The Starts as template writes these; they are in the script already, so you do not add them."
		_given[key] = [given, given_text]
		form.add_child(given)
		var rows := UI.column(4)
		_rows[key] = rows
		form.add_child(rows)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	# the form keeps one width; the script beside it takes the rest of the window (the main thing)
	scroll.size_flags_horizontal = Control.SIZE_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size.x = UI.px(FORM_WIDTH)
	scroll.add_child(UI.margin(form, 4))

	var side := UI.column(6)
	side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side.custom_minimum_size.x = UI.px(300)
	_preview = SubViewportContainer.new()
	_preview.stretch = true
	_preview.custom_minimum_size.y = UI.px(170)
	side.add_child(_preview)
	side.add_child(UI.label("The script it writes (yours to change afterwards):", true))
	_code = CodeEdit.new()
	_code.editable = false
	_code.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_code.gutters_draw_line_numbers = true
	if ClassDB.class_exists(&"GDScriptSyntaxHighlighter") and ClassDB.can_instantiate(&"GDScriptSyntaxHighlighter"):
		_code.syntax_highlighter = ClassDB.instantiate(&"GDScriptSyntaxHighlighter") as SyntaxHighlighter
	side.add_child(_code)
	# where each line of the script comes from: the same fills as the lines above
	_legend_template = UI.label("")
	var yours := UI.label("Your rows on the left")
	var base := UI.dim("No colour: in every entity script", false)
	var legend := HFlowContainer.new()
	legend.add_theme_constant_override("h_separation", UI.px(8))
	legend.add_theme_constant_override("v_separation", UI.px(4))
	legend.add_child(_tinted(_legend_template, "template"))
	legend.add_child(_tinted(yours, "yours"))
	legend.add_child(UI.margin(base, 2))
	side.add_child(legend)

	var body := UI.column(8)
	var columns := UI.row([scroll, side], 12)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(columns)
	_outcome = UI.label("", false, true)
	body.add_child(_outcome)
	add_child(body)
	register_text_enter(_name)
	# the level editor's footer: what is left of the window's choices at the left, the window's own
	# action (Create, the primary) with Cancel at the right
	_open_after = CheckBox.new()
	_open_after.text = "Open the scene when it is created"
	_open_after.button_pressed = true
	var footer := get_ok_button().get_parent()
	for child in footer.get_children():
		if child is Control and not child is BaseButton:
			(child as Control).size_flags_horizontal = Control.SIZE_FILL  # the dialog's own spacers
	footer.add_child(_open_after)
	footer.move_child(_open_after, 0)
	var push := Control.new()
	push.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(push)
	footer.move_child(push, 1)
	get_ok_button().theme_type_variation = "PrimaryButton"
	get_ok_button().custom_minimum_size.x = UI.px(88)
	get_cancel_button().custom_minimum_size.x = UI.px(88)


## Opens the window empty, on `template`, with `prefill` (a request, see entity_scaffold.gd) on top.
func open_for(template: String, categories: PackedStringArray, prefill := {}) -> void:
	var menu := _categories.get_popup()
	menu.clear()
	for category in categories:
		menu.add_item(category)
	_categories.visible = not categories.is_empty()
	var start := {"name": "", "category": "", "template": template, "description": "", "look": "blank", "properties": [], "inputs": [], "outputs": []}
	start.merge(prefill, true)
	fill(start)
	popup_centered_clamped(Vector2i(UI.px(1360), UI.px(760)), 0.9)
	_name.grab_focus()


## Puts a request into the fields (the keys it has; the lists are replaced).
func fill(values: Dictionary) -> void:
	_filling = true
	if values.has("name"): _name.text = str(values.name)
	if values.has("category"): _category.text = str(values.category)
	if values.has("description"): _description.text = str(values.description)
	if values.has("template"): _template.select(maxi(0, Scaffold.TEMPLATES.find(str(values.template))))
	if values.has("look"): _look.select(Presets.ORDER.find(str(values.look)) + 1)
	for key: String in LISTS:
		if values.has(key):
			for row in (_rows[key] as Control).get_children():
				_drop_row(row)
			for entry: Dictionary in values[key]:
				_add_row(key, entry)
	_filling = false
	_changed()


## What the fields say now, as entity_scaffold.gd takes it.
func request() -> Dictionary:
	var out := {"name": _name.text, "category": _category.text, "template": Scaffold.TEMPLATES[_template.selected],
		"description": _description.text, "look": "blank" if _look.selected <= 0 else Presets.ORDER[_look.selected - 1]}
	for key: String in LISTS:
		var list := []
		for row in (_rows[key] as Control).get_children():
			if row.is_queued_for_deletion():
				continue
			var entry := {"name": (row.get_child(0) as LineEdit).text, "type": str((row.get_child(1) as OptionButton).get_selected_metadata())}
			if key == "properties":
				entry["default"] = (row.get_child(2) as LineEdit).text
			list.append(entry)
		out[key] = list
	return out


## plan() of what the fields say now.
func plan() -> Dictionary:
	return Scaffold.plan(request())


## Presses Create. Returns the scaffold's result (`ok` false: nothing was written, the window stays).
func confirm() -> Dictionary:
	var result := Scaffold.create(request())
	if result.ok:
		hide()
		created.emit(result, _open_after.button_pressed)
	else:
		_show_outcome(result)
	return result


func _on_confirmed() -> void:
	confirm()


func _field(text: String, control: Control) -> HBoxContainer:
	var caption := UI.label(text)
	caption.custom_minimum_size.x = UI.px(96)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return UI.row([caption, control], 8)


## The fill of a line of the script by where it comes from ("template", "yours"; anything else: none).
static func origin_color(origin: String) -> Color:
	match origin:
		"template": return Color(UI.color("accent_color"), 0.16)
		"yours": return Color(UI.color("success_color"), 0.16)
	return Color(0, 0, 0, 0)


## `control` on the fill of `origin` (a fill, never a border).
func _tinted(control: Control, origin: String) -> PanelContainer:
	var box := StyleBoxFlat.new()
	box.bg_color = origin_color(origin)
	box.set_corner_radius_all(UI.px(3))
	box.content_margin_left = UI.px(6)
	box.content_margin_right = UI.px(6)
	box.content_margin_top = UI.px(2)
	box.content_margin_bottom = UI.px(2)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", box)
	panel.add_child(control)
	return panel


func _indented(control: Control) -> HBoxContainer:
	var gap := Control.new()
	gap.custom_minimum_size.x = UI.px(96)
	return UI.row([gap, control], 8)


func _add_row(key: String, entry: Dictionary) -> void:
	var name_field := LineEdit.new()
	name_field.theme_type_variation = "LeveldotField"
	name_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_field.placeholder_text = LISTS[key].placeholder
	name_field.text = str(entry.get("name", ""))
	name_field.text_changed.connect(_edited)
	var type := OptionButton.new()
	var types: Array = Scaffold.PROPERTY_TYPES if key == "properties" else Scaffold.PORT_TYPES
	for id: String in types:
		type.add_item(id if key == "properties" else PORT_LABELS[id])
		type.set_item_metadata(type.item_count - 1, id)
	type.select(maxi(0, types.find(str(entry.get("type", types[0])))))
	type.tooltip_text = "The value's type." if key == "properties" else "The value it carries, if any."
	type.item_selected.connect(_edited)
	var row := UI.row([name_field, type], 6)
	if key == "properties":
		var initial := LineEdit.new()
		initial.theme_type_variation = "LeveldotField"
		initial.custom_minimum_size.x = UI.px(110)
		initial.placeholder_text = "default"
		initial.text = str(entry.get("default", ""))
		initial.tooltip_text = "The value before the level sets one. Empty: false, 0, \"\", white."
		initial.text_changed.connect(_edited)
		row.add_child(initial)
	row.add_child(UI.tool_button("Remove", "Remove this row.", func() -> void:
		_drop_row(row)
		_changed.call_deferred()))
	(_rows[key] as Control).add_child(row)
	if not _filling:
		name_field.grab_focus()
		_changed()


func _drop_row(row: Node) -> void:
	row.hide()
	row.queue_free()


func _edited(_value: Variant = null) -> void:
	if not _filling:
		_changed()


func _changed() -> void:
	var template: String = Scaffold.TEMPLATES[_template.selected]
	_template_note.text = Scaffold.TEMPLATE_INFO[template].description
	var template_name: String = Scaffold.TEMPLATE_INFO[template].name
	_legend_template.text = "From Starts as: " + template_name
	_legend_template.get_parent().visible = template != "empty"
	for key: String in LISTS:
		var parts: Array = Scaffold.TEMPLATE_PARTS[template][key]
		var names := PackedStringArray()
		for part: Array in parts:
			if key == "properties":
				names.append("%s (%s, %s)" % [part[0], part[1], part[2]])
			else:
				names.append(part[0] if part[1] == "" else "%s (%s)" % [part[0], part[1]])
		_given[key][0].visible = not names.is_empty()
		_given[key][1].text = "Already in the script, from %s:  %s" % [template_name, "  ·  ".join(names)]
	_look_row.visible = template == "effect"
	title = "New Particle Effect" if template == "effect" else "New Entity Type"
	_show_outcome(plan())
	_show_preview(template)


func _show_outcome(result: Dictionary) -> void:
	get_ok_button().disabled = not result.ok
	if result.ok or result.script != "":
		var scroll := _code.scroll_vertical
		_code.text = result.script
		var origins: PackedStringArray = result.get("origins", PackedStringArray())
		for line in _code.get_line_count():
			_code.set_line_background_color(line, origin_color(origins[line] if line < origins.size() else ""))
		_code.scroll_vertical = scroll
	elif _code.text == "":
		_code.text = "# The script appears here once the fields are filled in.\n"
	if result.ok:
		_outcome.remove_theme_color_override("font_color")
		_outcome.text = "Creates %s and %s   ·   type %s   ·   category %s" % [result.scene_path, str(result.script_path).get_file(), result.type_id, result.category]
		return
	var errors := PackedStringArray(result.errors)
	if errors.size() == 1 and _name.text.strip_edges() == "":
		_outcome.remove_theme_color_override("font_color")  # nothing typed yet is not a mistake
	else:
		_outcome.add_theme_color_override("font_color", UI.color("error_color"))
	_outcome.text = "\n".join(errors)


## The particle preview: only for an effect, and only in a real window.
func _show_preview(template: String) -> void:
	_preview.visible = template == "effect" and DisplayServer.get_name() != "headless"
	if not _preview.visible:
		if _stage != null:
			_stage.queue_free()
			_stage = null
		return
	var look := "blank" if _look.selected <= 0 else str(Presets.ORDER[_look.selected - 1])
	if _stage != null and _stage.get_meta("look", "") == look:
		return
	if _stage == null:
		var viewport := SubViewport.new()
		viewport.own_world_3d = true
		viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_preview.add_child(viewport)
		_stage = Node3D.new()
		viewport.add_child(_stage)
		var sky := Environment.new()
		sky.background_mode = Environment.BG_COLOR
		sky.background_color = Color(0.11, 0.12, 0.14)
		sky.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		sky.ambient_light_color = Color.WHITE
		var world := WorldEnvironment.new()
		world.environment = sky
		_stage.add_child(world)
		var camera := Camera3D.new()
		camera.position = Vector3(0.0, 1.3, 4.2)
		camera.fov = 50.0
		_stage.add_child(camera)
	for child in _stage.get_children():
		if child is GPUParticles3D:
			child.queue_free()
	var particles := GPUParticles3D.new()
	if look == "blank":
		Scaffold._blank_particles(particles)
	else:
		Presets.configure(particles, look, Presets.defaults(look))
	_stage.add_child(particles)
	_stage.set_meta("look", look)
