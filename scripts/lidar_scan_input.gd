class_name LidarScanInput
extends Node
##
## Turns the scan key into sensor commands.
##
## A tap scans once; holding the key keeps the scanner turning until it is let
## go. Both come from one key, which is what makes the distinction worth
## writing down: the tap has to produce a whole revolution even though the key
## was already up long before that revolution finishes, and the hold must not
## also fire a tap.
##
## Why this is its own node rather than part of lidar_sensor.gd. The sensor is
## a device; whether a key press belongs to the scanner at all is a HUD
## question - the settings menu carries its own controls and a key typed into
## it is the menu's, not the drone's. auto_landing_hud.gd reads digits the same
## way and guards them the same way, so the guard lives at the same layer here
## instead of leaking the menu into the device.

## The sensor this drives.
@export var sensor_path: NodePath

## The settings menu, so a key typed into it is left alone. Optional: with no
## menu wired, nothing is swallowed.
@export var settings_menu_path: NodePath

## Held longer than this and the key means "keep scanning" rather than "scan
## once". 250 ms is above a deliberate tap and below a held key, and it is
## shorter than one revolution (about 100 ms at the shipped rate) so a hold is
## recognised before the tap's own revolution has finished.
@export_range(0.05, 2.0, 0.01) var hold_threshold_seconds: float = 0.25

var _sensor: Node = null
var _pressed_at_msec: int = -1
var _hold_engaged: bool = false


func _ready() -> void:
	_sensor = get_node_or_null(sensor_path)


func _process(_delta: float) -> void:
	if _sensor == null or _pressed_at_msec < 0 or _hold_engaged:
		return
	# The press is still down and has outlived the threshold, so it was a hold
	# all along. Checked every frame rather than on release, because continuous
	# scanning has to start while the key is still down to be any use.
	var held_msec := Time.get_ticks_msec() - _pressed_at_msec
	if float(held_msec) / 1000.0 >= hold_threshold_seconds:
		_hold_engaged = true
		_sensor.call("set_continuous", true)


func _unhandled_input(event: InputEvent) -> void:
	if _sensor == null or event.is_echo():
		return
	if not (event.is_action_pressed("lidar_scan") or event.is_action_released("lidar_scan")):
		return
	if _menu_is_open():
		return
	# Handled either way: the key belongs to the scanner whenever the menu is
	# closed, and letting it fall through would hand a release to whatever else
	# reads this key next.
	get_viewport().set_input_as_handled()

	if event.is_action_pressed("lidar_scan"):
		_pressed_at_msec = Time.get_ticks_msec()
		_hold_engaged = false
		# Asked for on the way down, not on release. A tap must deliver a whole
		# revolution, and a revolution takes about six frames - far longer than
		# the key is down - so waiting for the release would only delay it.
		_sensor.call("request_revolution")
		return

	_pressed_at_msec = -1
	if _hold_engaged:
		_hold_engaged = false
		# Stops asking for more; the revolution in flight still finishes, so a
		# release never leaves half a cloud on screen.
		_sensor.call("set_continuous", false)


## True while the settings menu is covering the screen.
func _menu_is_open() -> bool:
	if settings_menu_path == NodePath():
		return false
	var menu := get_node_or_null(settings_menu_path)
	return menu != null and menu.has_method("is_open") and bool(menu.call("is_open"))


## Whether a hold is currently driving continuous scanning. Read by the gate;
## the sensor's own continuous flag cannot tell a hold apart from a caller that
## set it directly.
func is_hold_engaged() -> bool:
	return _hold_engaged
