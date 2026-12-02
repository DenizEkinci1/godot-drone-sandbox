extends SceneTree
##
## Faz 2 — landing-zone safety check, headless.
##
##   bash tools/godot.sh --headless --path . --script res://tests/landing_zone_unit_test.gd
##
## Raycasts and the autopilot's state machine run without a rendering device,
## so the zone rule, the landing's own scanning and the autopilot's response
## are all measured here deterministically, against the real scene. What needs
## a window - real landings flown to touchdown and the frame cost - belongs to
## tests/landing_zone_scenario.gd.

## The pose the plan's discovery measured from.
const PROBE_POSITION := Vector3(20.0, 18.0, 20.0)

## Lowered for the hold case only; the shipped 0.25 s is unreachable in a few
## headless frames. tests/lidar_unit_test.gd asserts the shipped value.
const TEST_HOLD_THRESHOLD := 0.01

var _failures: Array[String] = []
var _checks := 0


func _initialize() -> void:
	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await physics_frame
	await physics_frame

	await _the_landing_scans_on_its_own(main)
	await _a_released_key_does_not_stop_the_landing_scan(main)
	await _a_finished_landing_does_not_stop_a_held_key(main)

	_finish()


## Kriter 7, first half: the landing's request alone keeps the sensor scanning,
## and withdrawing it stops scanning with at most the scan in flight finishing.
func _the_landing_scans_on_its_own(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var before := int(sensor.call("get_completed_scans"))
	sensor.call("set_landing_scan", true)
	for _index in range(30):
		await physics_frame
	var during := int(sensor.call("get_completed_scans")) - before
	_check("the_landing_request_alone_keeps_scanning",
		bool(sensor.call("is_continuous")) and during >= 3,
		"%d scans in 30 frames, continuous = %s" % [during, str(sensor.call("is_continuous"))])
	sensor.call("set_landing_scan", false)
	var at_stop := int(sensor.call("get_completed_scans"))
	for _index in range(30):
		await physics_frame
	var trailing := int(sensor.call("get_completed_scans")) - at_stop
	_check("withdrawing_the_landing_request_stops_scanning",
		not bool(sensor.call("is_scanning")) and trailing <= 1,
		"%d scans after the request was withdrawn, scanning = %s" % [
			trailing, str(sensor.call("is_scanning")),
		])


## Kriter 7: releasing the scan key during a landing leaves the landing's own
## scanning running. With one shared flag, the release would have stopped it.
func _a_released_key_does_not_stop_the_landing_scan(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var input_node := main.get_node("HUD/LidarScanInput")
	input_node.set("hold_threshold_seconds", TEST_HOLD_THRESHOLD)
	sensor.call("set_landing_scan", true)
	_send_key(true)
	await _settle_input()
	await _wait_for_hold(input_node)
	var held := bool(sensor.call("is_key_scan"))
	_send_key(false)
	await _settle_input()
	var before := int(sensor.call("get_completed_scans"))
	for _index in range(30):
		await physics_frame
	var after_release := int(sensor.call("get_completed_scans")) - before
	_check("releasing_the_key_leaves_the_landing_scan_running",
		held and not bool(sensor.call("is_key_scan")) and bool(sensor.call("is_landing_scan"))
			and after_release >= 3,
		"key held %s; after release: key %s, landing %s, %d scans in 30 frames" % [
			str(held), str(sensor.call("is_key_scan")), str(sensor.call("is_landing_scan")),
			after_release,
		])
	sensor.call("set_landing_scan", false)
	input_node.set("hold_threshold_seconds", 0.25)
	await _drain(sensor)


## Kriter 7: the landing ending leaves a scan the player is holding running.
func _a_finished_landing_does_not_stop_a_held_key(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var input_node := main.get_node("HUD/LidarScanInput")
	input_node.set("hold_threshold_seconds", TEST_HOLD_THRESHOLD)
	sensor.call("set_landing_scan", true)
	_send_key(true)
	await _settle_input()
	await _wait_for_hold(input_node)
	sensor.call("set_landing_scan", false)
	var before := int(sensor.call("get_completed_scans"))
	for _index in range(30):
		await physics_frame
	var after_landing := int(sensor.call("get_completed_scans")) - before
	_check("a_finished_landing_leaves_a_held_key_scanning",
		bool(sensor.call("is_key_scan")) and not bool(sensor.call("is_landing_scan"))
			and after_landing >= 3,
		"after the landing request ended: key %s, landing %s, %d scans in 30 frames" % [
			str(sensor.call("is_key_scan")), str(sensor.call("is_landing_scan")), after_landing,
		])
	_send_key(false)
	await _settle_input()
	input_node.set("hold_threshold_seconds", 0.25)
	await _drain(sensor)
	_check("nothing_is_left_scanning",
		not bool(sensor.call("is_scanning")),
		"scanning = %s" % str(sensor.call("is_scanning")))


# --- helpers


func _settled_sensor(main: Node) -> Node:
	var drone := main.get_node("Drone") as CharacterBody3D
	drone.global_position = PROBE_POSITION
	drone.rotation = Vector3.ZERO
	drone.velocity = Vector3.ZERO
	await physics_frame
	await physics_frame
	return drone.get_node("LidarSensor")


## Lets the scan in flight finish.
func _drain(sensor: Node) -> void:
	var frames := 0
	while frames < 30 and bool(sensor.call("is_scanning")):
		await physics_frame
		frames += 1


func _send_key(pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = KEY_L
	event.pressed = pressed
	Input.parse_input_event(event)


func _settle_input() -> void:
	for _index in range(3):
		await process_frame


func _wait_for_hold(input_node: Node) -> void:
	var waited := 0
	while waited < 30 and not bool(input_node.call("is_hold_engaged")):
		await process_frame
		waited += 1


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-56s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])


func _finish() -> void:
	for failure in _failures:
		printerr("FAIL: ", failure)
	print("LANDING_ZONE_UNIT_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size()
	])
	quit(0 if _failures.is_empty() else 1)
