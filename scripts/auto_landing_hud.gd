class_name AutoLandingHud
extends Control
## The landing prompt, the running status and the result, plus the number and
## cancel keys. It decides nothing itself: the prompt is built from the same
## get_selectable_numbers() that select() checks, so the two can't disagree.

# preload rather than class_name, which isn't available under --script.
const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")

@export var autopilot_path: NodePath

## So a key press goes to the menu or to the landing, never both.
@export var settings_menu_path: NodePath

## Pixels from the bottom of the window; sits just above the control hint.
@export_range(0, 600, 1) var bottom_margin: int = 64:
	set(value):
		bottom_margin = value
		_apply_layout()

@export var background_color: Color = Color(0.05, 0.06, 0.08, 0.78)
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.5)
@export var text_color: Color = Color(1.0, 1.0, 1.0, 1.0)
@export var prompt_color: Color = Color(1.0, 0.847059, 0.360784, 1.0)
@export var alert_color: Color = Color(1.0, 0.541176, 0.396078, 1.0)
@export_range(8, 40, 1) var font_size: int = 18

## Matches the client's cap and the nine select_target_N actions.
const MAX_SELECTABLE := 9

## Even with one pad in view the player presses its number. A number-free
## shortcut would start a landing without saying which pad.
const PROMPT_PREFIX := "Helipad detected — pick a pad to land on:"
const CANCEL_HINT := "    [X] Cancel"

var _autopilot: Node = null
var _background: ColorRect = null
var _border: ColorRect = null
var _label: Label = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build()
	_resolve_autopilot()
	_refresh()


func _build() -> void:
	_border = ColorRect.new()
	_border.name = "Border"
	_border.color = border_color
	_border.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_border)

	_background = ColorRect.new()
	_background.name = "Background"
	_background.color = background_color
	_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_background)

	_label = Label.new()
	_label.name = "Status"
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", font_size)
	_label.add_theme_color_override("font_color", text_color)
	_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.75))
	_label.add_theme_constant_override("outline_size", 5)
	add_child(_label)


func _resolve_autopilot() -> void:
	if _autopilot != null or autopilot_path == NodePath():
		return
	_autopilot = get_node_or_null(autopilot_path)
	if _autopilot == null:
		return
	_autopilot.state_changed.connect(_on_state_changed)
	_autopilot.target_availability_changed.connect(_on_target_availability_changed)


func _on_state_changed(_state: int) -> void:
	_refresh()


func _on_target_availability_changed(_available: bool) -> void:
	_refresh()


func _process(_delta: float) -> void:
	_resolve_autopilot()
	if _autopilot == null:
		return
	# Offers come and go without a state change, so re-check every frame.
	_refresh()


func _unhandled_input(event: InputEvent) -> void:
	if _autopilot == null or not event.is_pressed() or event.is_echo():
		return
	# The menu has a numeric field, so digits typed there belong to it.
	if _menu_is_open():
		return
	for number in range(1, MAX_SELECTABLE + 1):
		if event.is_action_pressed("select_target_%d" % number):
			# Consume the key even if the pad just left the frame.
			get_viewport().set_input_as_handled()
			if _autopilot.select(number):
				_refresh()
			return
	if event.is_action_pressed("cancel_landing"):
		if _autopilot.cancel():
			get_viewport().set_input_as_handled()
			_refresh()


func _menu_is_open() -> bool:
	if settings_menu_path == NodePath():
		return false
	var menu := get_node_or_null(settings_menu_path)
	return menu != null and menu.has_method("is_open") and bool(menu.call("is_open"))


## What the player should read right now. Empty hides the whole panel.
func current_line() -> String:
	if _autopilot == null:
		return ""
	var state: int = _autopilot.get_state()
	match state:
		AutopilotScript.State.IDLE:
			var numbers: Array = _autopilot.get_selectable_numbers()
			if numbers.is_empty():
				return ""
			var keys: Array = []
			for number in numbers:
				keys.append("[%d]" % number)
			return "%s    %s" % [PROMPT_PREFIX, " ".join(keys)]
		AutopilotScript.State.APPROACHING, AutopilotScript.State.DESCENDING:
			return AutopilotScript.state_text(state) + CANCEL_HINT
		AutopilotScript.State.ABORTED:
			var reason := AutopilotScript.abort_text(_autopilot.get_abort_reason())
			if reason.is_empty():
				return AutopilotScript.state_text(state)
			return "%s — %s" % [AutopilotScript.state_text(state), reason]
	return AutopilotScript.state_text(state)


func current_color() -> Color:
	if _autopilot == null:
		return text_color
	var state: int = _autopilot.get_state()
	if state == AutopilotScript.State.IDLE:
		return prompt_color
	if state == AutopilotScript.State.ABORTED:
		return alert_color
	return text_color


func _refresh() -> void:
	if _label == null:
		return
	var line := current_line()
	var showing := not line.is_empty()
	_label.visible = showing
	_background.visible = showing
	_border.visible = showing
	if not showing:
		return
	_label.text = line
	_label.add_theme_color_override("font_color", current_color())
	_apply_layout()


func _apply_layout() -> void:
	if _label == null or not _label.visible:
		return
	var window := get_viewport_rect().size
	var wanted := _label.get_minimum_size()
	var width := minf(maxf(wanted.x + 32.0, 240.0), maxf(window.x - 32.0, 64.0))
	var height := maxf(wanted.y + 18.0, 34.0)
	var origin := Vector2(
		(window.x - width) * 0.5, window.y - float(bottom_margin) - height
	)
	_border.position = origin - Vector2(2.0, 2.0)
	_border.size = Vector2(width + 4.0, height + 4.0)
	_background.position = origin
	_background.size = Vector2(width, height)
	_label.position = origin
	_label.size = Vector2(width, height)
