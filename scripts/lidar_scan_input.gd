class_name LidarScanInput
extends Node
## The LiDAR key: a tap scans once, holding it scans continuously until
## released. Keys typed while the settings menu is open are left to the menu.

@export var sensor_path: NodePath

## Optional.
@export var settings_menu_path: NodePath

## Held longer than this, a press becomes a hold. One scan (about 100 ms) is
## already done by then.
@export_range(0.05, 2.0, 0.01) var hold_threshold_seconds: float = 0.25

var _sensor: Node = null
var _pressed_at_msec: int = -1
var _hold_engaged: bool = false


func _ready() -> void:
	_sensor = get_node_or_null(sensor_path)


func _process(_delta: float) -> void:
	if not is_instance_valid(_sensor) or _pressed_at_msec < 0:
		return
	# Poll the key instead of waiting for the release event, which can be lost
	# (menu open, window lost focus) and leave scanning on for good.
	if not Input.is_action_pressed("lidar_scan"):
		_end_press()
		return
	if _hold_engaged:
		return
	var held_msec := Time.get_ticks_msec() - _pressed_at_msec
	if float(held_msec) / 1000.0 >= hold_threshold_seconds:
		_hold_engaged = true
		_sensor.call("set_key_scan", true)


func _unhandled_input(event: InputEvent) -> void:
	if not is_instance_valid(_sensor) or event.is_echo():
		return
	if not (event.is_action_pressed("lidar_scan") or event.is_action_released("lidar_scan")):
		return

	if event.is_action_released("lidar_scan"):
		# A release ends this node's press even if the menu opened in between.
		if _pressed_at_msec >= 0:
			get_viewport().set_input_as_handled()
		_end_press()
		return

	if _menu_is_open():
		return
	get_viewport().set_input_as_handled()
	_pressed_at_msec = Time.get_ticks_msec()
	_hold_engaged = false
	# Scan on the way down, so a quick tap still gets a whole scan.
	_sensor.call("request_scan")


## The scan in flight still finishes.
func _end_press() -> void:
	_pressed_at_msec = -1
	if _hold_engaged:
		_hold_engaged = false
		_sensor.call("set_key_scan", false)


func _menu_is_open() -> bool:
	if settings_menu_path == NodePath():
		return false
	var menu := get_node_or_null(settings_menu_path)
	return menu != null and menu.has_method("is_open") and bool(menu.call("is_open"))


## Used by the tests.
func is_hold_engaged() -> bool:
	return _hold_engaged
