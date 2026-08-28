class_name SettingsMenu
extends Control
##
## In-flight settings panel, opened and closed with the toggle_settings action.
##
## The simulation keeps running while it is open: the point of these two
## settings is that a change is visible at once, and pausing would hide exactly
## the thing the player is adjusting.
##
## The cursor is NOT touched here. SessionController is this project's sole
## cursor authority and already owns capture, release and click-to-recapture;
## this node only announces that it opened or closed, and that node decides what
## the cursor does about it. Two scripts both assigning Input.mouse_mode would
## be two authorities racing over one piece of state.
##
## This node owns no settings state. Every control reads its value from
## SettingsStore and writes back through it, so the panel can be closed, the
## values changed from elsewhere and the panel reopened without the two
## disagreeing. The store is what applies and persists; the menu only asks.
##
## The toggle is handled in _input rather than _unhandled_input because Tab is
## also Godot's built-in ui_focus_next. Godot's own input documentation is
## explicit that _input runs before the GUI system sees an event, so consuming
## it there is what stops the same key press from both opening the panel and
## walking focus inside it.

## The SettingsStore this menu reads and writes.
@export var settings_store_path: NodePath

## Colours and sizes taken from the existing HUD so the panel reads as part of
## it rather than as a second visual language.
@export var panel_color: Color = Color(0.05, 0.06, 0.08, 0.88)
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.85)
@export var text_color: Color = Color(0.878431, 0.898039, 0.921569, 1.0)
@export_range(8, 48, 1) var title_font_size: int = 20
@export_range(8, 48, 1) var label_font_size: int = 16
@export var panel_size: Vector2i = Vector2i(420, 210)

## Preloaded rather than referenced by class_name, because the global class
## registry is built by the editor and is not available to a plain --script run,
## which is how every headless gate in this project loads scenes.
const SettingsStoreScript := preload("res://scripts/settings_store.gd")

const TOGGLE_ACTION := &"toggle_settings"
const TITLE_TEXT := "AYARLAR"
const HINT_TEXT := "Tab  kapat"
const INTERVAL_LABEL := "Tespit aralığı"
const RESOLUTION_LABEL := "FPV çözünürlüğü"

## Emitted whenever the panel opens or closes, so anything that cares about the
## cursor or about input focus can react without polling visibility.
signal opened_changed(is_open: bool)

var _store: Node = null
var _interval_slider: HSlider = null
var _interval_value: Label = null
var _resolution_options: OptionButton = null
var _is_open: bool = false


func _ready() -> void:
	_resolve_store()
	_build_ui()
	_sync_from_store()
	set_open(false)


func _resolve_store() -> void:
	if settings_store_path != NodePath():
		var candidate := get_node_or_null(settings_store_path)
		# Shape-checked for the same reason every other cross-node reference in
		# this project is: the class registry is unavailable to a --script run.
		if candidate != null and candidate.has_method("get_detection_interval"):
			_store = candidate
			return
	push_warning(
		"SettingsMenu cannot use settings_store_path \"%s\" " % settings_store_path
		+ "(missing, or not a SettingsStore); the panel opens but changes nothing."
	)


## True while the panel is on screen.
func is_open() -> bool:
	return _is_open


## Opens or closes the panel and moves the cursor with it.
func set_open(open: bool) -> void:
	_is_open = open
	visible = open
	if open:
		# Re-read on every open so a value changed elsewhere since the panel was
		# last seen is shown, rather than the stale one it was built with.
		_sync_from_store()
	opened_changed.emit(_is_open)


func toggle() -> void:
	set_open(not _is_open)


func _input(event: InputEvent) -> void:
	if not event.is_action_pressed(TOGGLE_ACTION):
		return
	toggle()
	# Consumed here so the same Tab press cannot also reach ui_focus_next.
	get_viewport().set_input_as_handled()


## Rebuilds every control from the store. Called on open as well as on ready, so
## a value changed elsewhere is reflected the next time the panel is seen.
func _sync_from_store() -> void:
	if _store == null:
		return
	if _interval_slider != null:
		var interval: float = _store.call("get_detection_interval")
		_interval_slider.set_value_no_signal(interval)
		_update_interval_readout(interval)
	if _resolution_options != null:
		var resolution: Vector2i = _store.call("get_fpv_resolution")
		for index in range(_resolution_options.item_count):
			if SettingsStoreScript.RESOLUTION_PRESETS[index] == resolution:
				_resolution_options.select(index)
				break


func _update_interval_readout(seconds: float) -> void:
	if _interval_value != null:
		_interval_value.text = "%d ms" % int(round(seconds * 1000.0))


func _on_interval_changed(value: float) -> void:
	_update_interval_readout(value)
	if _store != null:
		_store.call("set_detection_interval", value)


func _on_resolution_selected(index: int) -> void:
	if _store == null:
		return
	if index < 0 or index >= SettingsStoreScript.RESOLUTION_PRESETS.size():
		return
	_store.call("set_fpv_resolution", SettingsStoreScript.RESOLUTION_PRESETS[index])


func _styled_label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_color_override("font_color", text_color)
	label.add_theme_font_size_override("font_size", font_size)
	return label


func _build_ui() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_preset(Control.PRESET_CENTER)
	size = Vector2(panel_size)
	# PRESET_CENTER anchors the control's own origin to the centre, so the panel
	# has to be pulled back by half its size to sit centred rather than
	# starting there.
	offset_left = -panel_size.x / 2.0
	offset_top = -panel_size.y / 2.0
	offset_right = panel_size.x / 2.0
	offset_bottom = panel_size.y / 2.0

	var border := ColorRect.new()
	border.color = border_color
	border.set_anchors_preset(Control.PRESET_FULL_RECT)
	border.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(border)

	var background := ColorRect.new()
	background.color = panel_color
	background.set_anchors_preset(Control.PRESET_FULL_RECT)
	background.offset_left = 2.0
	background.offset_top = 2.0
	background.offset_right = -2.0
	background.offset_bottom = -2.0
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(background)

	var rows := VBoxContainer.new()
	rows.set_anchors_preset(Control.PRESET_FULL_RECT)
	rows.offset_left = 18.0
	rows.offset_top = 14.0
	rows.offset_right = -18.0
	rows.offset_bottom = -14.0
	rows.add_theme_constant_override("separation", 10)
	add_child(rows)

	var heading := HBoxContainer.new()
	heading.add_child(_styled_label(TITLE_TEXT, title_font_size))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_child(spacer)
	heading.add_child(_styled_label(HINT_TEXT, label_font_size))
	rows.add_child(heading)

	var interval_row := HBoxContainer.new()
	interval_row.add_theme_constant_override("separation", 12)
	var interval_caption := _styled_label(INTERVAL_LABEL, label_font_size)
	interval_caption.custom_minimum_size = Vector2(150.0, 0.0)
	interval_row.add_child(interval_caption)
	_interval_slider = HSlider.new()
	_interval_slider.min_value = SettingsStoreScript.MIN_INTERVAL_SECONDS
	_interval_slider.max_value = 1.0
	_interval_slider.step = 0.05
	_interval_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_interval_slider.custom_minimum_size = Vector2(0.0, 20.0)
	# Focus is deliberately off: Tab is the toggle for this panel, so letting
	# the controls take focus would make one key press both close the panel and
	# move focus inside it.
	_interval_slider.focus_mode = Control.FOCUS_NONE
	_interval_slider.value_changed.connect(_on_interval_changed)
	interval_row.add_child(_interval_slider)
	_interval_value = _styled_label("", label_font_size)
	_interval_value.custom_minimum_size = Vector2(70.0, 0.0)
	_interval_value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	interval_row.add_child(_interval_value)
	rows.add_child(interval_row)

	var resolution_row := HBoxContainer.new()
	resolution_row.add_theme_constant_override("separation", 12)
	var resolution_caption := _styled_label(RESOLUTION_LABEL, label_font_size)
	resolution_caption.custom_minimum_size = Vector2(150.0, 0.0)
	resolution_row.add_child(resolution_caption)
	_resolution_options = OptionButton.new()
	_resolution_options.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_resolution_options.focus_mode = Control.FOCUS_NONE
	for preset in SettingsStoreScript.RESOLUTION_PRESETS:
		_resolution_options.add_item("%d x %d" % [preset.x, preset.y])
	_resolution_options.item_selected.connect(_on_resolution_selected)
	resolution_row.add_child(_resolution_options)
	rows.add_child(resolution_row)

	var note := _styled_label(
		"Değişiklikler anında uygulanır ve kaydedilir.", label_font_size
	)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rows.add_child(note)

