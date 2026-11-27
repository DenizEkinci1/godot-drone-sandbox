class_name AutoLandingHud
extends Control
##
## Everything the player sees and presses for an automatic landing: the offer,
## the running status, the outcome, and the two keys.
##
## Rendering and input only. It decides nothing about the landing itself - it
## asks the autopilot what may be offered and what is happening, and forwards
## two key presses. That keeps one authority over the landing, so the prompt can
## never offer something select() would refuse: both are built from the same
## get_selectable_numbers().
##
## The prompt appears only while a pad is actually in shot, because that is the
## same condition the autopilot approves on. An offer that outlived the
## detection would be an offer to land at a pad the drone can no longer see.

# Preloaded rather than reached by class_name: the global class registry is
# built by the editor and is not available to a plain `--script` run, which is
# how this project's gates execute.
const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")

## The autopilot this drives and reports.
@export var autopilot_path: NodePath

## The settings menu, so its keys and these two never both fire on one press.
@export var settings_menu_path: NodePath

## Distance from the bottom of the window, in pixels. Sits above the control
## hint rather than over it.
@export_range(0, 600, 1) var bottom_margin: int = 64:
	set(value):
		bottom_margin = value
		_apply_layout()

@export var background_color: Color = Color(0.05, 0.06, 0.08, 0.78)
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.5)
@export var text_color: Color = Color(1.0, 1.0, 1.0, 1.0)
## Used for the offer, so it reads as something asking for an answer.
@export var prompt_color: Color = Color(1.0, 0.847059, 0.360784, 1.0)
## Used when a landing was stopped for a reason the player did not choose.
@export var alert_color: Color = Color(1.0, 0.541176, 0.396078, 1.0)
@export_range(8, 40, 1) var font_size: int = 18

## Highest pad number a key exists for, matching the client's own cap and the
## nine select_target_N actions the project declares.
const MAX_SELECTABLE := 9

## Built per frame from the numbers actually on offer, so the line names the
## keys that will work and no others. There is one approval path - press the
## number beside the pad - including when only one pad is visible: a second,
## number-free shortcut would be a way to start a landing without having said
## which pad, which is the one thing selection exists to prevent.
const PROMPT_PREFIX := "Helipad tespit edildi — inecek pisti seçin:"
const CANCEL_HINT := "    [X] İptal"

var _autopilot: Node = null
var _background: ColorRect = null
var _border: ColorRect = null
var _label: Label = null


func _ready() -> void:
	# The HUD must never eat clicks meant for anything underneath it.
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
	# The offer follows the detection, which can appear and disappear without
	# any state change to hang a signal on, so the line is re-derived each frame
	# rather than only on a signal. How long a finished landing stays readable
	# is the autopilot's own business, not this panel's.
	_refresh()


func _unhandled_input(event: InputEvent) -> void:
	if _autopilot == null or not event.is_pressed() or event.is_echo():
		return
	# A digit typed while the settings menu is open belongs to the menu, not to a
	# landing the player cannot currently see being offered. The menu carries a
	# numeric field, so this is not hypothetical.
	if _menu_is_open():
		return
	for number in range(1, MAX_SELECTABLE + 1):
		if event.is_action_pressed("select_target_%d" % number):
			# Handled whether or not the landing starts: the key belongs to this
			# HUD either way, and a number for a pad that just left frame should
			# do nothing rather than fall through to whatever else reads digits.
			get_viewport().set_input_as_handled()
			if _autopilot.select(number):
				_refresh()
			return
	if event.is_action_pressed("cancel_landing"):
		if _autopilot.cancel():
			get_viewport().set_input_as_handled()
			_refresh()


## True while the settings menu is covering the screen.
func _menu_is_open() -> bool:
	if settings_menu_path == NodePath():
		return false
	var menu := get_node_or_null(settings_menu_path)
	return menu != null and menu.has_method("is_open") and bool(menu.call("is_open"))


## The line the player should be reading right now, and the colour it is in.
## Returns an empty string when the HUD has nothing to say, which is what hides
## the panel entirely rather than leaving an empty box on screen.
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
