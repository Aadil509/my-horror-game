@tool
extends Button
## Compact persistent refresh status indicator placed on the Godot editor's top toolbar
## (EditorPlugin.CONTAINER_TOOLBAR, available in Godot 4.4+).
## Visible from every main screen (2D / 3D / Script / AssetLib / Leveldot).
## Shows states with filled backgrounds (never accent-coloured borders, ADR-166).
## Clicking opens the Leveldot screen at the reported level.

const RefreshStatus := preload("refresh_status.gd")
const UI := preload("screen_ui.gd")

signal open_requested(dir: String)

var _dir := ""
var _record := {}
var _state := ""
var _applying := false
var _visual_key := ""


func _init() -> void:
	name = "LeveldotToolbarStatus"
	focus_mode = Control.FOCUS_NONE
	flat = false
	clip_text = true
	text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	alignment = HORIZONTAL_ALIGNMENT_LEFT
	text = "Leveldot"
	pressed.connect(func() -> void: open_requested.emit(_dir))


func _ready() -> void:
	_apply_visuals(true)


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and not _applying and is_inside_tree():
		_apply_visuals.call_deferred(false)


## Updates the control from a refresh record (from RefreshStatus / AutoRefresh).
func show_record(dir: String, record: Dictionary) -> void:
	_dir = dir
	_record = record.duplicate(true) if not record.is_empty() else {}
	_state = RefreshStatus.effective_state(_record) if not _record.is_empty() else ""
	_apply_visuals(false)


func current_dir() -> String:
	return _dir


func current_state() -> String:
	return _state


func _theme_signature() -> String:
	var editor_theme := EditorInterface.get_editor_theme()
	var text_color := editor_theme.get_color("font_color", "Label") if editor_theme != null and editor_theme.has_color("font_color", "Label") else Color.WHITE
	return "%s|%s|%s|%s|%s|%.2f" % [
		text_color.to_html(true),
		UI.color("success_color").to_html(true),
		UI.color("warning_color").to_html(true),
		UI.color("error_color").to_html(true),
		UI.color("accent_color").to_html(true),
		UI.scale(),
	]


func _apply_visuals(force := false) -> void:
	if _applying:
		return
	var next_text := RefreshStatus.toolbar_text(_record)
	var next_tip := RefreshStatus.toolbar_tooltip(_record, _dir)
	var next_key := "%s|%s|%s|%s" % [next_text, _state, str(_record.get("skip_reason", "")), _theme_signature()]
	if not force and next_key == _visual_key:
		tooltip_text = next_tip
		return
	_applying = true
	_visual_key = next_key
	text = next_text
	tooltip_text = next_tip
	icon = _state_icon()
	var editor_theme := EditorInterface.get_editor_theme()
	var text_color := editor_theme.get_color("font_color", "Label") if editor_theme != null and editor_theme.has_color("font_color", "Label") else Color.WHITE
	var fill := _state_fill(text_color)
	var hover_fill := Color(fill.r, fill.g, fill.b, clampf(fill.a + 0.10, 0.12, 0.55))
	var pressed_fill := Color(fill.r, fill.g, fill.b, clampf(fill.a + 0.16, 0.16, 0.65))
	begin_bulk_theme_override()
	add_theme_stylebox_override("normal", _pill_box(fill))
	add_theme_stylebox_override("hover", _pill_box(hover_fill))
	add_theme_stylebox_override("pressed", _pill_box(pressed_fill))
	add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	add_theme_color_override("font_color", text_color)
	add_theme_color_override("font_hover_color", text_color)
	add_theme_color_override("font_pressed_color", text_color)
	add_theme_color_override("font_focus_color", text_color)
	end_bulk_theme_override()
	# Cap width so long level names never crowd the editor toolbar.
	var font := get_theme_font("font")
	var font_size := get_theme_font_size("font_size")
	if font != null:
		# text + icon + the gap between them + the pill's side margins (+ a little slack so the
		# ellipsis never cuts a text that fits)
		var text_w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		var icon_w := float(icon.get_width()) if icon != null else 0.0
		var max_icon := get_theme_constant("icon_max_width")
		if max_icon > 0:
			icon_w = minf(icon_w, float(max_icon))
		var gap := float(get_theme_constant("h_separation")) if icon != null else 0.0
		var wanted := ceilf(text_w) + icon_w + gap + float(UI.px(8) * 2) + float(UI.px(6))
		custom_minimum_size.x = clampf(wanted, float(UI.px(84)), float(UI.px(320)))
	else:
		custom_minimum_size.x = float(UI.px(96))
	_applying = false


func _state_icon() -> Texture2D:
	match _state:
		RefreshStatus.STATE_OK:
			return UI.icon("StatusSuccess")
		RefreshStatus.STATE_WARNINGS:
			return UI.icon("StatusWarning")
		RefreshStatus.STATE_FAILED:
			return UI.icon("StatusError")
		RefreshStatus.STATE_NOTICED, RefreshStatus.STATE_WAITING, RefreshStatus.STATE_REFRESHING:
			return UI.icon("Reload")
		RefreshStatus.STATE_SKIPPED:
			if str(_record.get("skip_reason", "")) == RefreshStatus.SKIP_AUTO_OFF:
				return UI.icon("Pause")
			return UI.icon("StatusSuccess")
	return UI.screen_icon()


func _state_fill(text_color: Color) -> Color:
	match _state:
		RefreshStatus.STATE_OK:
			return Color(UI.color("success_color"), 0.22)
		RefreshStatus.STATE_WARNINGS:
			return Color(UI.color("warning_color"), 0.24)
		RefreshStatus.STATE_FAILED:
			return Color(UI.color("error_color"), 0.28)
		RefreshStatus.STATE_NOTICED, RefreshStatus.STATE_WAITING, RefreshStatus.STATE_REFRESHING:
			return Color(UI.color("accent_color"), 0.22)
		RefreshStatus.STATE_SKIPPED:
			if str(_record.get("skip_reason", "")) == RefreshStatus.SKIP_AUTO_OFF:
				return Color(UI.color("warning_color"), 0.20)
			return Color(text_color, 0.10)
	return Color(text_color, 0.08)


func _pill_box(fill: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.set_corner_radius_all(UI.px(4))
	box.content_margin_left = UI.px(8)
	box.content_margin_right = UI.px(8)
	box.content_margin_top = UI.px(3)
	box.content_margin_bottom = UI.px(3)
	box.anti_aliasing = true
	return box
