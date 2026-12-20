@tool
extends RefCounted
## The Leveldot screen's theme: the level editor's structure and shape (cards on a canvas, quiet
## bar buttons, a segment track for the pages, bands, chips, a status bar; DESIGN_DIRECTION.md §3–4)
## in the host editor's colours. Canvas, card, well, hover, border and text are read from Godot's
## editor theme, so the screen sits right in a dark or a light editor theme and at every editor
## scale; only the accent is the level editor's own teal. The theme holds only these type variations
## and a few items of Tree / PopupMenu: anything else falls through to the editor theme.

## No stylebox draws a highlighted border: what is on, selected or focused is a fill (a house
## rule); the only line is the neutral divider under a card's header.
## The level editor's accent (Slate) and a darker one that reads on a light editor theme.
const TEAL_DARK := Color("4fd1b5")
const TEAL_LIGHT := Color("13806c")


## The colours the screen is drawn with, from the editor theme now.
static func palette() -> Dictionary:
	var theme := EditorInterface.get_editor_theme()
	var base := _color(theme, "base_color", Color("2b2b2b"))
	var text := theme.get_color("font_color", "Label") if theme.has_color("font_color", "Label") else Color("e0e0e0")
	var dark := base.get_luminance() < 0.5
	if theme.has_constant("dark_theme", "Editor"):
		dark = theme.get_constant("dark_theme", "Editor") != 0
	var accent := TEAL_DARK if dark else TEAL_LIGHT
	var p := {
		"dark": dark,
		"canvas": _color(theme, "dark_color_2", base.darkened(0.25)),
		"card": base,
		"well": _color(theme, "dark_color_3", base.darkened(0.4)),
		"band": base.lerp(text, 0.05),
		"hover": base.lerp(text, 0.12),
		"border": _color(theme, "contrast_color_1", base.lerp(text, 0.18)),
		"text": text,
		"dim": text.lerp(base, 0.38),
		"disabled": text.lerp(base, 0.62),
		"accent": accent,
		"on_accent": Color("0f1216") if dark else Color.WHITE,
		"selection": Color(accent, 0.24 if dark else 0.2),
		"success": _color(theme, "success_color", Color("6abf95")),
		"warning": _color(theme, "warning_color", Color("e0b45c")),
		"error": _color(theme, "error_color", Color("e06b75")),
		"info": _color(theme, "accent_color", Color("70bafa")),
		"font_size": theme.default_font_size if theme.default_font_size > 0 else int(round(14 * EditorInterface.get_editor_scale())),
	}
	return p


static func _color(theme: Theme, name: String, fallback: Color) -> Color:
	return theme.get_color(name, "Editor") if theme.has_color(name, "Editor") else fallback


static func _px(value: float) -> int:
	return int(round(value * EditorInterface.get_editor_scale()))


static func _flat(colour: Color, radius := 4, margin_h := 6, margin_v := 3, border := Color(0, 0, 0, 0), width := 0) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = colour
	box.set_corner_radius_all(_px(radius))
	box.content_margin_left = _px(margin_h)
	box.content_margin_right = _px(margin_h)
	box.content_margin_top = _px(margin_v)
	box.content_margin_bottom = _px(margin_v)
	if width > 0:
		box.border_color = border
		box.set_border_width_all(maxi(1, _px(width)))
	box.anti_aliasing = radius > 0
	return box


static func _clear() -> StyleBoxEmpty:
	return StyleBoxEmpty.new()


## A button look: `normal` fill (clear when alpha 0), hover, pressed (the "on" block).
static func _button(theme: Theme, type: String, p: Dictionary, normal: Color, pressed: Color, pressed_text: Color, margin_h := 7, margin_v := 4) -> void:
	theme.set_type_variation(type, "Button")
	theme.set_stylebox("normal", type, _flat(normal, 4, margin_h, margin_v))
	theme.set_stylebox("hover", type, _flat(p.hover if normal.a == 0.0 else normal.lerp(p.text, 0.1), 4, margin_h, margin_v))
	theme.set_stylebox("pressed", type, _flat(pressed, 4, margin_h, margin_v))
	theme.set_stylebox("hover_pressed", type, _flat(pressed.lerp(p.text, 0.08), 4, margin_h, margin_v))
	theme.set_stylebox("disabled", type, _flat(Color(normal, normal.a * 0.5), 4, margin_h, margin_v))
	theme.set_stylebox("focus", type, _clear())
	theme.set_color("font_color", type, p.text)
	theme.set_color("font_hover_color", type, p.text)
	theme.set_color("font_focus_color", type, p.text)
	theme.set_color("font_pressed_color", type, pressed_text)
	theme.set_color("font_hover_pressed_color", type, pressed_text)
	theme.set_color("font_disabled_color", type, p.disabled)
	theme.set_color("icon_normal_color", type, p.text)
	theme.set_color("icon_hover_color", type, p.text)
	theme.set_color("icon_focus_color", type, p.text)
	theme.set_color("icon_pressed_color", type, pressed_text)
	theme.set_color("icon_hover_pressed_color", type, pressed_text)
	theme.set_color("icon_disabled_color", type, Color(p.text, 0.4))
	theme.set_constant("h_separation", type, _px(5))


static func build(p: Dictionary) -> Theme:
	var theme := Theme.new()
	var size: int = p.font_size
	var small := size - _px(1)
	var tiny := size - _px(2)

	theme.set_type_variation("LeveldotCanvas", "PanelContainer")
	theme.set_stylebox("panel", "LeveldotCanvas", _flat(p.canvas, 0, 4, 4))
	theme.set_type_variation("LeveldotCard", "PanelContainer")
	theme.set_stylebox("panel", "LeveldotCard", _flat(p.card, 6, 0, 0))
	theme.set_type_variation("LeveldotWell", "PanelContainer")
	theme.set_stylebox("panel", "LeveldotWell", _flat(p.well, 4, 8, 6))
	theme.set_type_variation("LeveldotCardHeader", "PanelContainer")
	var header := _flat(p.card, 0, 8, 4)
	header.border_color = Color(p.border, 0.7)
	header.border_width_bottom = maxi(1, _px(1))
	header.corner_radius_top_left = _px(6)
	header.corner_radius_top_right = _px(6)
	theme.set_stylebox("panel", "LeveldotCardHeader", header)

	theme.set_type_variation("PanelTitle", "Label")
	theme.set_color("font_color", "PanelTitle", p.text.lerp(p.dim, 0.45))
	theme.set_font_size("font_size", "PanelTitle", small)
	theme.set_type_variation("DimLabel", "Label")
	theme.set_color("font_color", "DimLabel", p.dim)
	theme.set_font_size("font_size", "DimLabel", small)
	theme.set_type_variation("ValueLabel", "Label")
	theme.set_color("font_color", "ValueLabel", p.text)
	theme.set_type_variation("SubjectLabel", "Label")
	theme.set_color("font_color", "SubjectLabel", p.text)
	theme.set_font_size("font_size", "SubjectLabel", size + _px(3))
	theme.set_type_variation("TableHead", "Label")
	theme.set_color("font_color", "TableHead", p.dim)
	theme.set_font_size("font_size", "TableHead", tiny)

	_button(theme, "BarButton", p, Color(p.card, 0.0), p.accent, p.on_accent)
	# the page in view: a quiet fill, not the accent (the accent is kept for the one primary action)
	_button(theme, "SegmentButton", p, Color(p.card, 0.0), p.selection, p.text, 10, 3)
	theme.set_type_variation("Segment", "PanelContainer")
	theme.set_stylebox("panel", "Segment", _flat(p.well, 6, 2, 2))
	_button(theme, "PrimaryButton", p, p.accent.darkened(0.08), p.accent.darkened(0.25), p.on_accent, 10, 4)
	for key in ["font_color", "font_hover_color", "font_focus_color", "icon_normal_color", "icon_hover_color", "icon_focus_color"]:
		theme.set_color(key, "PrimaryButton", p.on_accent)
	theme.set_stylebox("hover", "PrimaryButton", _flat(p.accent, 4, 10, 4))
	_button(theme, "FormButton", p, p.band.lerp(p.text, 0.06), p.accent, p.on_accent, 8, 4)

	# a foldable section of the details: a band with an arrow, the title and a count
	_button(theme, "Band", p, p.band, p.band, p.text, 6, 4)
	theme.set_color("font_color", "Band", p.text.lerp(p.dim, 0.2))
	theme.set_color("font_pressed_color", "Band", p.text.lerp(p.dim, 0.2))
	theme.set_color("font_hover_pressed_color", "Band", p.text)
	theme.set_color("icon_pressed_color", "Band", p.dim)
	theme.set_color("icon_normal_color", "Band", p.dim)
	theme.set_stylebox("hover_pressed", "Band", _flat(p.band.lerp(p.text, 0.06), 4, 6, 4))

	# chips: a filled block of a state colour, with ink that reads on it
	for name: String in ["Accent", "Ok", "Warning", "Error", "Info", "Quiet"]:
		var fill: Color = {"Accent": p.accent, "Ok": p.success, "Warning": p.warning, "Error": p.error, "Info": p.info, "Quiet": p.hover}[name]
		theme.set_type_variation("Chip" + name, "PanelContainer")
		theme.set_stylebox("panel", "Chip" + name, _flat(fill, 4, 7, 1))
	theme.set_type_variation("ChipLabel", "Label")
	theme.set_color("font_color", "ChipLabel", p.on_accent)
	theme.set_font_size("font_size", "ChipLabel", tiny)
	theme.set_type_variation("QuietChipLabel", "Label")
	theme.set_color("font_color", "QuietChipLabel", p.text)
	theme.set_font_size("font_size", "QuietChipLabel", tiny)

	theme.set_type_variation("StatusBar", "PanelContainer")
	theme.set_stylebox("panel", "StatusBar", _flat(p.card, 6, 6, 2))
	theme.set_type_variation("StatusField", "Label")
	theme.set_color("font_color", "StatusField", p.text.lerp(p.dim, 0.3))
	theme.set_font_size("font_size", "StatusField", small)
	_button(theme, "StatusButton", p, Color(p.card, 0.0), p.hover, p.text, 6, 1)
	theme.set_font_size("font_size", "StatusButton", small)

	# lists inside a card have no box of their own (the level editor's DockTree)
	theme.set_type_variation("LeveldotTree", "Tree")
	theme.set_stylebox("panel", "LeveldotTree", _clear())
	theme.set_stylebox("focus", "LeveldotTree", _clear())
	theme.set_stylebox("selected", "LeveldotTree", _flat(p.selection, 3, 4, 2))
	theme.set_stylebox("selected_focus", "LeveldotTree", _flat(p.selection, 3, 4, 2))
	theme.set_stylebox("hovered", "LeveldotTree", _flat(Color(p.hover, 0.5), 3, 4, 2))
	theme.set_stylebox("title_button_normal", "LeveldotTree", _flat(p.card, 0, 6, 3))
	theme.set_stylebox("title_button_hover", "LeveldotTree", _flat(p.card, 0, 6, 3))
	theme.set_stylebox("title_button_pressed", "LeveldotTree", _flat(p.card, 0, 6, 3))
	theme.set_color("title_button_color", "LeveldotTree", p.dim)
	theme.set_font_size("title_button_font_size", "LeveldotTree", tiny)
	theme.set_color("font_color", "LeveldotTree", p.text)
	theme.set_color("font_selected_color", "LeveldotTree", p.text)
	theme.set_color("guide_color", "LeveldotTree", Color(p.border, 0.0))
	theme.set_constant("v_separation", "LeveldotTree", _px(5))
	theme.set_constant("item_margin", "LeveldotTree", _px(14))
	theme.set_constant("draw_guides", "LeveldotTree", 0)
	theme.set_constant("draw_relationship_lines", "LeveldotTree", 0)

	theme.set_type_variation("LeveldotField", "LineEdit")
	theme.set_stylebox("normal", "LeveldotField", _flat(p.well, 4, 7, 3))
	# focus is a lighter well, never an outline (no border highlights)
	theme.set_stylebox("focus", "LeveldotField", _flat(p.well.lerp(p.text, 0.08), 4, 7, 3))
	theme.set_stylebox("read_only", "LeveldotField", _flat(Color(p.well, 0.6), 4, 7, 3))
	return theme
