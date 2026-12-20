@tool
extends ConfirmationDialog
## Leveldot screen > Entities > a type's Add Property / Add to Performs / Add to Announces:
## asks for one member and shows, while you type, the script with the exact lines it adds (on the
## same fill as the New Entity window's "your rows"), or, when the script cannot be changed
## safely, why and the lines to paste by hand. The planning is entity_script_edit.gd's, the
## writing the screen's (leveldot_screen.gd add_member), on Add.

const UI := preload("screen_ui.gd")
const Scaffold := preload("entity_scaffold.gd")
const EditScript := preload("entity_script_edit.gd")
const NewEntityDialog := preload("new_entity_dialog.gd")

## Add was pressed with a request that plans: the screen writes it.
signal add_requested(request: Dictionary)

const TITLES := {"property": "Add Property", "input": "Add to Performs", "output": "Add to Announces"}
const HINTS := {
	"property": "A setting per entity in the level: an @export var in the script.",
	"input": "Something a connection can make it do: a public func in the script.",
	"output": "Something it tells the level: a signal in the script.",
}
const PLACEHOLDERS := {"property": "speed", "input": "open", "output": "opened"}

## (the screen) Callable() -> {"text", "open", "unsaved"}: the script as it would be changed now.
var source_reader := Callable()
var _kind := "property"
var _script_path := ""
var _type_name := ""
var _name: LineEdit
var _type: OptionButton
var _default_row: Control
var _default: LineEdit
var _description: LineEdit
var _hint: Label
var _where: Label
var _problem: PanelContainer
var _problem_text: Label
var _copy: Button
var _code: CodeEdit
var _plan := {}


func _init() -> void:
	ok_button_text = "Add to Script"
	dialog_hide_on_ok = false
	min_size = Vector2i(UI.px(720), UI.px(440))
	confirmed.connect(confirm)
	var form := UI.column(8)
	_hint = UI.dim("", true)
	form.add_child(_hint)
	_name = LineEdit.new()
	_name.theme_type_variation = "LeveldotField"
	_name.text_changed.connect(func(_text: String) -> void: _changed())
	form.add_child(_field("Name", _name))
	_type = OptionButton.new()
	_type.item_selected.connect(func(_index: int) -> void: _changed())
	form.add_child(_field("Type", _type))
	_default = LineEdit.new()
	_default.theme_type_variation = "LeveldotField"
	_default.placeholder_text = "the type's own default"
	_default.text_changed.connect(func(_text: String) -> void: _changed())
	_default_row = _field("Default", _default)
	form.add_child(_default_row)
	_description = LineEdit.new()
	_description.theme_type_variation = "LeveldotField"
	_description.placeholder_text = "what the level designer reads about it (optional)"
	_description.text_changed.connect(func(_text: String) -> void: _changed())
	form.add_child(_field("Description", _description))
	_problem_text = UI.label("", false, true)
	_problem_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_copy = UI.button("Copy Lines", "ActionCopy", "Copy the lines to paste them into the script yourself.", func() -> void:
		DisplayServer.clipboard_set("\n".join(_plan.get("lines", PackedStringArray())) + "\n"))
	_problem = PanelContainer.new()
	_problem.theme_type_variation = "LeveldotWell"
	_problem.add_child(UI.row([_problem_text, _copy], 8))
	form.add_child(_problem)
	_where = UI.label("", true, true)
	form.add_child(_where)
	_code = CodeEdit.new()
	_code.editable = false
	_code.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_code.custom_minimum_size.y = UI.px(220)
	_code.gutters_draw_line_numbers = true
	if ClassDB.class_exists(&"GDScriptSyntaxHighlighter") and ClassDB.can_instantiate(&"GDScriptSyntaxHighlighter"):
		_code.syntax_highlighter = ClassDB.instantiate(&"GDScriptSyntaxHighlighter") as SyntaxHighlighter
	form.add_child(_code)
	add_child(UI.margin(form, 4))


## Opens the window for `kind` ("property", "input", "output") on the type `type_name` whose
## script is `script_path`, with `values` ({"name", "type", "default", "description"}) filled in.
func open_for(kind: String, type_name: String, script_path: String, values := {}) -> void:
	_kind = kind if kind in EditScript.KINDS else "property"
	_type_name = type_name
	_script_path = script_path
	title = "%s — %s" % [TITLES[_kind], type_name]
	_hint.text = "%s The line goes into %s." % [HINTS[_kind], script_path.get_file()]
	_name.placeholder_text = PLACEHOLDERS[_kind]
	_type.clear()
	var types: Array = Scaffold.PROPERTY_TYPES if _kind == "property" else Scaffold.PORT_TYPES
	for id: String in types:
		_type.add_item(id if _kind == "property" else NewEntityDialog.PORT_LABELS[id])
		_type.set_item_metadata(_type.item_count - 1, id)
	_type.tooltip_text = "The value's type." if _kind == "property" else "The value it carries, if any."
	_default_row.visible = _kind == "property"
	_name.text = ""
	_default.text = ""
	_description.text = ""
	fill(values)
	popup_centered_clamped(Vector2i(UI.px(900), UI.px(640)), 0.9)
	_name.grab_focus()


## Puts values into the fields (the keys it has) and plans again.
func fill(values: Dictionary) -> void:
	if values.has("name"): _name.text = str(values.name)
	if values.has("type"):
		for i in _type.item_count:
			if str(_type.get_item_metadata(i)) == str(values.type):
				_type.select(i)
	if values.has("default"): _default.text = str(values.default)
	if values.has("description"): _description.text = str(values.description)
	_changed()


## What the fields say now, as entity_script_edit.gd takes it.
func request() -> Dictionary:
	return {"kind": _kind, "name": _name.text, "type": str(_type.get_selected_metadata()) if _type.selected >= 0 else "",
		"default": _default.text, "description": _description.text, "script": _script_path}


## The plan shown now (entity_script_edit.gd plan()).
func plan() -> Dictionary:
	return _plan


## Presses Add: asks the screen to write when the plan is placed. Returns the plan.
func confirm() -> Dictionary:
	_changed()
	if _plan.get("placed", false):
		add_requested.emit(request())
	return _plan


func _changed() -> void:
	var source: Dictionary = source_reader.call() if source_reader.is_valid() else EditScript.read_exact(_script_path)
	if not source.get("ok", true):
		source.unsafe = source.why
	_plan = EditScript.plan_source(source, request())
	var ok: bool = _plan.ok and _plan.placed
	get_ok_button().disabled = not ok
	if not _plan.ok:
		_show_problem("\n".join(PackedStringArray(_plan.errors)) if not (_plan.errors as Array).is_empty() else _plan.unsafe, false)
		_where.hide()
		_code.text = str(source.get("text", ""))
		return
	if not _plan.placed:
		_show_problem("%s cannot be changed safely: %s. Paste these lines into it yourself (signals and @export vars near the top, a func at the end):" % [_script_path.get_file(), _plan.unsafe], true)
		_where.hide()
		_code.text = "\n".join(_plan.lines)
		for line in _code.get_line_count():
			_code.set_line_background_color(line, NewEntityDialog.origin_color("yours"))
		return
	_problem.hide()
	var lines: PackedStringArray = _plan.lines
	var open_note := ""
	if source.get("open", false):
		open_note = " It is open in the Script editor: the lines go in there (Ctrl+Z there takes them out)%s." % (", and are saved with your other changes when you save it" if source.get("unsaved", false) else " and it is saved")
	else:
		open_note = " Godot's Undo (Ctrl+Z) takes them out again."
	_where.show()
	_where.text = "Adds %d line%s to %s after line %d.%s" % [lines.size(), "" if lines.size() == 1 else "s", _script_path.get_file(), int(_plan.after), open_note]
	var text := str(_plan.text).replace("\r\n", "\n")
	if _code.text != text:
		_code.text = text
	for line in _code.get_line_count():
		var mine: bool = line >= int(_plan.at) and line < int(_plan.at) + lines.size()
		_code.set_line_background_color(line, NewEntityDialog.origin_color("yours" if mine else ""))
	_code.set_line_as_center_visible.call_deferred(int(_plan.at))


func _show_problem(text: String, with_copy: bool) -> void:
	_problem_text.text = text
	_copy.visible = with_copy
	_problem.visible = text != ""


func _field(text: String, control: Control) -> HBoxContainer:
	var caption := UI.label(text)
	caption.custom_minimum_size.x = UI.px(96)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return UI.row([caption, control], 8)
