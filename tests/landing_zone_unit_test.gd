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

const ShippedScene := preload("res://tests/shipped_scene.gd")
const SettingsStoreScript := preload("res://scripts/settings_store.gd")
const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")
const ClientScript := preload("res://scripts/helipad_detection_client.gd")

## The pose the plan's discovery measured from.
const PROBE_POSITION := Vector3(20.0, 18.0, 20.0)

## Lowered for the hold case only; the shipped 0.25 s is unreachable in a few
## headless frames. tests/lidar_unit_test.gd asserts the shipped value.
const TEST_HOLD_THRESHOLD := 0.01

## How long the landing's own scanning is watched: five 12-frame landing scans,
## so three complete ones are owed whatever the phase it starts at.
const LANDING_WINDOW_FRAMES := 60

## The four pads and the car-sized box the plan's discovery measured with.
## The camera angle every landing here starts from: the existing landing
## gates' approach angle.
const APPROACH_PITCH := -32.0
const PADS: Array[String] = ["Helipad", "HelipadRoofLow", "HelipadRoofMid", "HelipadRoofHigh"]
const CAR_SIZE := Vector3(1.8, 1.5, 4.2)
## Where the trial obstacle stands: inside the zone, clear of the drone's spawn.
const OFFSET := Vector3(3.5, 0.0, 0.0)

var _failures: Array[String] = []
var _checks := 0


func _initialize() -> void:
	var main := ShippedScene.instantiate()
	root.add_child(main)
	await physics_frame
	await physics_frame

	_the_scene_is_loaded_without_the_players_settings(main)
	await _the_landing_scans_on_its_own(main)
	await _a_released_key_does_not_stop_the_landing_scan(main)
	await _a_finished_landing_does_not_stop_a_held_key(main)
	await _a_landing_scan_is_spread_over_twelve_frames(main)
	await _the_zone_rule_holds_at_its_boundaries(main)
	await _the_deck_is_measured_from_the_cloud(main)
	await _real_scans_of_the_four_pads(main)
	await _the_monitor_judges_only_during_a_landing(main)

	# Step 4: the autopilot and the monitor together.
	main.get_node("HUD/HelipadDetectionClient").set("polling_enabled", false)
	await _the_landing_switches_its_own_scan(main)
	await _a_report_stops_only_a_running_landing(main)
	await _real_landings_with_and_without_a_car(main)

	# Step 5: the trial obstacle on the O key.
	await _the_o_key_puts_the_obstacle_on_the_main_pad(main)
	await _the_open_menu_keeps_the_o_key(main)
	await _the_o_key_obstacle_stops_a_landing(main)

	_finish()


## Kriter 12: the scene a test loads reads the tests' own settings file, never
## the player's, and that file is reset on every load. A player who picked a
## 640x360 feed once failed a check written for the default 320x180 one (Faz 2,
## record 105).
func _the_scene_is_loaded_without_the_players_settings(main: Node) -> void:
	var stores := ShippedScene.settings_stores(main)
	var redirected := stores.size() == 1
	for store in stores:
		redirected = redirected and str(store.get("settings_path")) == ShippedScene.SETTINGS_PATH
	_check("the_test_scene_reads_the_tests_own_settings", redirected,
		"%d store(s), path %s" % [
			stores.size(), str(stores[0].get("settings_path")) if not stores.is_empty() else "-",
		])
	var defaults: bool = not stores.is_empty() \
		and stores[0].call("get_fpv_resolution") == SettingsStoreScript.DEFAULT_RESOLUTION \
		and is_equal_approx(float(stores[0].call("get_detection_interval")),
			SettingsStoreScript.DEFAULT_INTERVAL_SECONDS)
	_check("the_test_scene_starts_from_the_default_settings", defaults,
		"feed %s, interval %s" % [
			str(stores[0].call("get_fpv_resolution")) if not stores.is_empty() else "-",
			str(stores[0].call("get_detection_interval")) if not stores.is_empty() else "-",
		])
	# What one test saves must not reach the next: seed the tests' file with a
	# non-default feed, load again, and the file is gone before anything reads it.
	var file := ConfigFile.new()
	file.set_value("fpv", "resolution", Vector2i(640, 360))
	file.save(ShippedScene.SETTINGS_PATH)
	var seeded := FileAccess.file_exists(ShippedScene.SETTINGS_PATH)
	var second := ShippedScene.instantiate()
	var reset := not FileAccess.file_exists(ShippedScene.SETTINGS_PATH)
	second.free()
	_check("each_load_resets_the_tests_settings", seeded and reset,
		"seeded %s, gone after the next load %s" % [str(seeded), str(reset)])


## Kriter 7, first half: the landing's request alone keeps the sensor scanning,
## and withdrawing it stops scanning with at most the scan in flight finishing.
func _the_landing_scans_on_its_own(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var before := int(sensor.call("get_completed_scans"))
	sensor.call("set_landing_scan", true)
	for _index in range(LANDING_WINDOW_FRAMES):
		await physics_frame
	var during := int(sensor.call("get_completed_scans")) - before
	_check("the_landing_request_alone_keeps_scanning",
		bool(sensor.call("is_continuous")) and during >= 3,
		"%d scans in %d frames, continuous = %s" % [
			during, LANDING_WINDOW_FRAMES, str(sensor.call("is_continuous"))])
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
	for _index in range(LANDING_WINDOW_FRAMES):
		await physics_frame
	var after_release := int(sensor.call("get_completed_scans")) - before
	_check("releasing_the_key_leaves_the_landing_scan_running",
		held and not bool(sensor.call("is_key_scan")) and bool(sensor.call("is_landing_scan"))
			and after_release >= 3,
		"key held %s; after release: key %s, landing %s, %d scans in %d frames" % [
			str(held), str(sensor.call("is_key_scan")), str(sensor.call("is_landing_scan")),
			after_release, LANDING_WINDOW_FRAMES,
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


## Kriter 9: a landing's scan is spread over twelve frames (5 Hz), so its
## worst frame fits the budget looking straight down near the ground (records
## 118-122); the key's own scan stays at six (10 Hz); with both, the landing's
## twelve. Each case is judged on a whole scan begun under it.
func _a_landing_scan_is_spread_over_twelve_frames(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	_check("the_shipped_landing_scan_is_twelve_frames_and_the_keys_six",
		int(sensor.get("landing_scan_frames")) == 12 and int(sensor.get("scan_frames")) == 6,
		"landing_scan_frames = %d, scan_frames = %d" % [
			int(sensor.get("landing_scan_frames")), int(sensor.get("scan_frames"))])
	for owners in [["landing"], ["key"], ["key", "landing"]]:
		await _drain(sensor)
		sensor.call("set_landing_scan", owners.has("landing"))
		sensor.call("set_key_scan", owners.has("key"))
		var expected := 12 if owners.has("landing") else 6
		var widest := ceili(float(int(sensor.get("columns"))) / float(expected)) \
			* int(sensor.get("rows"))
		# The first scan begins under these owners; the second is judged whole.
		var start := int(sensor.call("get_completed_scans"))
		var most_rays := 0
		var frames := 0
		while frames < 60 and int(sensor.call("get_completed_scans")) < start + 2:
			await physics_frame
			frames += 1
			most_rays = maxi(most_rays, int(sensor.call("get_last_slice_cost")["rays"]))
		var slices := int(sensor.call("get_last_scan_slice_count"))
		_check("a_scan_for_%s_is_spread_over_%d_frames" % ["_and_".join(owners), expected],
			int(sensor.call("get_scan_frames")) == expected and slices == expected
				and most_rays <= widest,
			"%d slices, scan frames %d, widest slice %d rays (at most %d)" % [
				slices, int(sensor.call("get_scan_frames")), most_rays, widest])
	sensor.call("set_landing_scan", false)
	sensor.call("set_key_scan", false)
	await _drain(sensor)


## Kriter 5: the zone rule at each of its edges, on exact clouds. A deck of
## points every metre out to 6 m at y = 0.2, plus a probe of n points.
func _the_zone_rule_holds_at_its_boundaries(main: Node) -> void:
	var monitor := main.get_node("LandingZoneMonitor")
	var centre := Vector3(0.0, 0.2, 0.0)
	var empty: Dictionary = monitor.call("assess", _deck(centre, 6.0), centre)
	_check("an_empty_deck_is_judged_clear",
		bool(empty["judged"]) and not bool(empty["obstructed"]) and int(empty["obstacle_points"]) == 0
			and is_equal_approx(float(empty["deck"]), 0.2),
		"deck %.2f, %d above, obstructed %s" % [
			float(empty["deck"]), int(empty["obstacle_points"]), str(empty["obstructed"])])
	var cases := [
		["four_points_7_9_m_out_and_0_31_m_up_are_an_obstacle", 7.9, 0.31, 4, true],
		["four_points_8_1_m_out_are_outside_the_zone", 8.1, 0.31, 4, false],
		["four_points_0_29_m_up_are_not_high_enough", 2.0, 0.29, 4, false],
		["three_points_are_not_enough", 2.0, 0.31, 3, false],
		["four_points_are_enough", 2.0, 0.31, 4, true],
	]
	for case in cases:
		var cloud := _deck(centre, 6.0)
		for index in range(int(case[3])):
			cloud.append(centre + Vector3(float(case[1]), float(case[2]), float(index) * 0.01))
		var verdict: Dictionary = monitor.call("assess", cloud, centre)
		_check(str(case[0]), bool(verdict["obstructed"]) == bool(case[4]),
			"%d above the deck, obstructed %s (expected %s)" % [
				int(verdict["obstacle_points"]), str(verdict["obstructed"]), str(case[4])])
	await process_frame


## Kriter 11: the deck comes from the cloud, not from the target's height.
func _the_deck_is_measured_from_the_cloud(main: Node) -> void:
	var monitor := main.get_node("LandingZoneMonitor")
	var deck := Vector3(0.0, 0.2, 0.0)
	# The target on a car's roof, 1.5 m above the deck: the car is still seen.
	var cloud := _deck(deck, 6.0)
	for x in range(-1, 2):
		for z in range(-2, 3):
			cloud.append(deck + Vector3(float(x) * 0.8, 1.5, float(z) * 0.9))
	var on_roof: Dictionary = monitor.call("assess", cloud, deck + Vector3(0.0, 1.5, 0.0))
	_check("a_target_on_an_obstacles_roof_still_sees_the_obstacle",
		bool(on_roof["obstructed"]) and is_equal_approx(float(on_roof["deck"]), 0.2),
		"deck %.2f, %d above, obstructed %s" % [
			float(on_roof["deck"]), int(on_roof["obstacle_points"]), str(on_roof["obstructed"])])
	# A roof pad: the street 12 m below shows inside 8 m but outside 6 m.
	var roof := Vector3(0.0, 12.2, 0.0)
	var with_street := _deck(roof, 6.0)
	for index in range(20):
		with_street.append(Vector3(7.5, 0.0, float(index) * 0.2))
	var street: Dictionary = monitor.call("assess", with_street, roof)
	_check("the_street_below_a_roof_pad_is_not_the_deck",
		is_equal_approx(float(street["deck"]), 12.2) and not bool(street["obstructed"]),
		"deck %.2f, obstructed %s" % [float(street["deck"]), str(street["obstructed"])])
	# The target off the pad's centre by what real flights measured (1.73 m),
	# with the ground 0.2 m below the deck from the pad's 7 m edge outwards: the
	# deck is still the pad's own.
	var off_centre := _deck(deck, 7.0)
	for x in range(-9, 10):
		for z in range(-9, 10):
			var flat := Vector2(float(x), float(z)).length()
			if flat > 7.0 and flat <= 9.0:
				off_centre.append(Vector3(float(x), 0.0, float(z)))
	var shifted: Dictionary = monitor.call("assess", off_centre, deck + Vector3(1.73, 0.0, 0.0))
	_check("a_target_off_the_pads_centre_still_finds_the_pads_deck",
		bool(shifted["judged"]) and is_equal_approx(float(shifted["deck"]), 0.2),
		"deck %.2f, %d above" % [float(shifted["deck"]), int(shifted["obstacle_points"])])
	# A few stray returns below the deck are not a surface.
	var strays := _deck(deck, 6.0)
	for index in range(3):
		strays.append(deck + Vector3(1.0 + float(index), -0.6, 0.0))
	var stray: Dictionary = monitor.call("assess", strays, deck)
	_check("stray_low_returns_are_not_the_deck",
		is_equal_approx(float(stray["deck"]), 0.2) and not bool(stray["obstructed"]),
		"deck %.2f, obstructed %s" % [float(stray["deck"]), str(stray["obstructed"])])
	# No surface at all: no call is made either way.
	var sparse := PackedVector3Array([deck, deck + Vector3(3.0, 1.0, 0.0)])
	var none: Dictionary = monitor.call("assess", sparse, deck)
	_check("without_a_deck_no_call_is_made",
		not bool(none["judged"]) and not bool(none["obstructed"]),
		"judged %s, obstructed %s" % [str(none["judged"]), str(none["obstructed"])])
	await process_frame


## Kriter 3, 10, 11 against the real scene: the sensor's own scan of each pad,
## empty and with the car-sized box, judged by the monitor's rule.
func _real_scans_of_the_four_pads(main: Node) -> void:
	var monitor := main.get_node("LandingZoneMonitor")
	var drone := main.get_node("Drone") as CharacterBody3D
	var rig := drone.get_node("VisualPivot/FpvRig") as Node3D
	var sensor := drone.get_node("LidarSensor")
	var pitch_was := float(rig.get("fpv_pitch_degrees"))
	var false_alarms: Array[String] = []
	var missed: Array[String] = []
	var poses := [
		["approach 30 m back", Vector3(0.0, 25.0, 30.0), -32.0, OFFSET, Vector3.ZERO],
		["descent start", Vector3(0.0, 25.0, 2.0), -89.0, OFFSET, Vector3.ZERO],
		["steep, target on the roof", Vector3(0.0, 25.0, 6.0), -70.0, Vector3.ZERO, Vector3(0.0, 1.5, 0.0)],
	]
	for pad_name in PADS:
		var deck := (main.get_node(pad_name) as Node3D).global_position + Vector3(0.0, 0.2, 0.0)
		for pose in poses:
			await _pose(drone, rig, deck + Vector3(pose[1]), deck, float(pose[2]))
			var target: Vector3 = deck + Vector3(pose[4])
			var empty := await _scan(sensor)
			var clear: Dictionary = monitor.call("assess", empty, target)
			if bool(clear["obstructed"]) or not bool(clear["judged"]):
				false_alarms.append("%s %s: %s" % [pad_name, pose[0], str(clear)])
			var car := _car(main, deck + Vector3(pose[3]))
			await physics_frame
			await physics_frame
			var with_car := await _scan(sensor)
			var seen: Dictionary = monitor.call("assess", with_car, target)
			if not bool(seen["obstructed"]):
				missed.append("%s %s: %d points" % [pad_name, pose[0], int(seen["obstacle_points"])])
			car.free()
			await physics_frame
	rig.set("fpv_pitch_degrees", pitch_was)
	_check("no_empty_pad_raises_an_alarm", false_alarms.is_empty(),
		"%d pads x %d poses; alarms: %s" % [PADS.size(), poses.size(), str(false_alarms)])
	_check("every_car_on_a_pad_is_seen", missed.is_empty(),
		"%d pads x %d poses; missed: %s" % [PADS.size(), poses.size(), str(missed)])


## The monitor makes no call while no landing runs, however many scans finish.
func _the_monitor_judges_only_during_a_landing(main: Node) -> void:
	var monitor := main.get_node("LandingZoneMonitor")
	var autopilot := main.get_node("AutoLandingController")
	var sensor := await _settled_sensor(main)
	var before := int(monitor.call("get_verdict_count"))
	await _scan(sensor)
	await _scan(sensor)
	_check("no_call_is_made_while_no_landing_runs",
		not bool(autopilot.call("is_running")) and int(monitor.call("get_verdict_count")) == before,
		"landing running %s, %d verdicts" % [
			str(autopilot.call("is_running")), int(monitor.call("get_verdict_count")) - before])


## Kriter 7: the LiDAR scans because a landing started, and stops because it
## ended - by the player's cancel or by an abort alike - with at most the scan
## in flight finishing.
func _the_landing_switches_its_own_scan(main: Node) -> void:
	var autopilot := main.get_node("AutoLandingController")
	var monitor := main.get_node("LandingZoneMonitor")
	var drone := main.get_node("Drone") as CharacterBody3D
	var rig := drone.get_node("VisualPivot/FpvRig") as Node3D
	var sensor := drone.get_node("LidarSensor")
	var helipad := main.get_node("Helipad") as Node3D
	for ending in ["cancel", "abort"]:
		autopilot.call("reset")
		await _drain(sensor)
		var started := await _start_landing(main, helipad)
		var on := started and bool(sensor.call("is_landing_scan")) \
			and bool(monitor.call("is_watching")) and not bool(sensor.call("is_key_scan"))
		if ending == "cancel":
			autopilot.call("cancel")
		else:
			autopilot.call("report_zone_obstructed", 99)
		var off_at := int(sensor.call("get_completed_scans"))
		for _index in range(30):
			await physics_frame
		var trailing := int(sensor.call("get_completed_scans")) - off_at
		var off := not bool(sensor.call("is_landing_scan")) \
			and not bool(sensor.call("is_scanning")) and trailing <= 1
		_check("the_landing_scans_from_its_start_to_its_%s" % ending, on and off,
			"started %s, scanning during %s, after: landing scan %s, %d trailing scans" % [
				str(started), str(on), str(sensor.call("is_landing_scan")), trailing,
			])
	autopilot.call("reset")
	drone.velocity = Vector3.ZERO
	rig.set("fpv_pitch_degrees", -12.0)


## Karar B: a report stops a running landing as "Obstacle on the pad", and nothing
## else; a report with no landing running changes nothing.
func _a_report_stops_only_a_running_landing(main: Node) -> void:
	var autopilot := main.get_node("AutoLandingController")
	var drone := main.get_node("Drone") as CharacterBody3D
	var hud := main.get_node("HUD/AutoLandingHud")
	var helipad := main.get_node("Helipad") as Node3D
	autopilot.call("reset")
	autopilot.call("report_zone_obstructed", 99)
	_check("a_report_with_no_landing_changes_nothing",
		int(autopilot.call("get_state")) == AutopilotScript.State.IDLE
			and int(autopilot.call("get_abort_reason")) == AutopilotScript.Abort.NONE,
		"state %d, reason %d" % [int(autopilot.call("get_state")), int(autopilot.call("get_abort_reason"))])
	var started := await _start_landing(main, helipad)
	autopilot.call("report_zone_obstructed", 99)
	await process_frame
	var line := str(hud.call("current_line"))
	_check("a_report_stops_the_landing_with_its_reason",
		started and int(autopilot.call("get_state")) == AutopilotScript.State.ABORTED
			and int(autopilot.call("get_abort_reason")) == AutopilotScript.Abort.ZONE_OBSTRUCTED
			and not bool(drone.call("is_under_automatic_control"))
			and line == "Landing stopped — Obstacle on the pad",
		"started %s, state %d, reason %d, HUD \"%s\"" % [
			str(started), int(autopilot.call("get_state")),
			int(autopilot.call("get_abort_reason")), line,
		])
	autopilot.call("reset")


## Kriter 2, 3, 4 and 10 in the shipped scene, flown to the end by the real
## autopilot with the real LiDAR and monitor: only the detections are fed by
## hand, from the pad's own projection in the camera, because the detector is a
## separate service that finds a pad only from nearly overhead.
## landing_zone_scenario.gd flies the same landings at all four pads in a real
## window, still fed from the projection, and adds the frame budget.
func _real_landings_with_and_without_a_car(main: Node) -> void:
	for pad_name in ["Helipad", "HelipadRoofHigh"]:
		var clear := await _fly(main, pad_name, "none")
		_check("%s_lands_with_nothing_on_it" % pad_name.to_lower(),
			int(clear["state"]) == AutopilotScript.State.LANDED and int(clear["alarms"]) == 0,
			_flight_text(clear))
		_check("%s_descends_looking_straight_down_and_gives_the_angle_back" % pad_name.to_lower(),
			bool(clear["descended"]) and bool(clear["down_throughout"])
				and is_equal_approx(float(clear["pitch_after"]), APPROACH_PITCH),
			_flight_text(clear))
		var parked := await _fly(main, pad_name, "before")
		_check("%s_with_a_car_stops_before_the_descent" % pad_name.to_lower(),
			int(parked["state"]) == AutopilotScript.State.ABORTED
				and int(parked["reason"]) == AutopilotScript.Abort.ZONE_OBSTRUCTED
				and not bool(parked["descended"])
				and is_equal_approx(float(parked["pitch_after"]), APPROACH_PITCH),
			_flight_text(parked))
		var late := await _fly(main, pad_name, "during_descent")
		var scans := int(clear["judged"]) + int(parked["judged"]) + int(late["judged"])
		var wrong := int(clear["off_deck"]) + int(parked["off_deck"]) + int(late["off_deck"])
		_check("%s_every_scan_measures_the_pads_own_deck" % pad_name.to_lower(),
			scans > 0 and wrong == 0,
			"%d scans judged over three landings, %d with the deck more than 5 cm off the pad's" % [
				scans, wrong])
		_check("%s_a_car_that_arrives_during_the_descent_stops_it" % pad_name.to_lower(),
			int(late["state"]) == AutopilotScript.State.ABORTED
				and int(late["reason"]) == AutopilotScript.Abort.ZONE_OBSTRUCTED
				and bool(late["descended"])
				and is_equal_approx(float(late["pitch_after"]), APPROACH_PITCH),
			_flight_text(late))
	var cancelled := await _fly(main, "Helipad", "cancel_in_descent")
	_check("a_cancel_in_the_descent_gives_the_angle_back",
		int(cancelled["state"]) == AutopilotScript.State.CANCELLED and bool(cancelled["descended"])
			and is_equal_approx(float(cancelled["pitch_after"]), APPROACH_PITCH),
		_flight_text(cancelled))
	var sensor := main.get_node("Drone/LidarSensor")
	await _drain(sensor)
	_check("no_landing_scan_is_left_on", not bool(sensor.call("is_landing_scan"))
		and not bool(sensor.call("is_scanning")),
		"landing scan %s, scanning %s" % [
			str(sensor.call("is_landing_scan")), str(sensor.call("is_scanning")),
		])


## One landing at pad_name, flown until it ends. car is "none", "before" (on
## the deck OFFSET from the centre before the landing starts), "during_descent"
## (put there a second into the descent), "cancel_in_descent" (no car; the
## player cancels a second into the descent) or "o_key" (the player's trial
## obstacle, put down and taken off with the O key).
func _fly(main: Node, pad_name: String, car: String) -> Dictionary:
	var autopilot := main.get_node("AutoLandingController")
	var monitor := main.get_node("LandingZoneMonitor")
	var drone := main.get_node("Drone") as CharacterBody3D
	var rig := drone.get_node("VisualPivot/FpvRig") as Node3D
	var pad := main.get_node(pad_name) as Node3D
	var deck := pad.global_position + Vector3(0.0, 0.2, 0.0)
	var alarms := [0]
	var on_alarm := func(_points: int) -> void: alarms[0] += 1
	monitor.connect("zone_obstructed", on_alarm)
	autopilot.call("reset")
	var body: StaticBody3D = null
	if car == "before":
		body = _car(main, deck + OFFSET)
	elif car == "o_key":
		await _press(KEY_O)
	var started := await _start_landing(main, pad)
	var descended := false
	var down_throughout := true
	var counted := int(monitor.call("get_verdict_count"))
	var decks: Array[float] = []
	var descent_frames := 0
	var frames := 0
	while frames < 60 * 60 and bool(autopilot.call("is_running")):
		if int(autopilot.call("get_state")) == AutopilotScript.State.APPROACHING:
			if frames % 6 == 0:
				_report_pad(autopilot, rig, pad)
		else:
			descended = true
			descent_frames += 1
			down_throughout = down_throughout and is_equal_approx(
				float(rig.get("fpv_pitch_degrees")), -89.0)
			if descent_frames == 60:
				if car == "during_descent":
					body = _car(main, deck + OFFSET)
				elif car == "cancel_in_descent":
					autopilot.call("cancel")
		await physics_frame
		frames += 1
		if int(monitor.call("get_verdict_count")) != counted:
			counted = int(monitor.call("get_verdict_count"))
			var verdict: Dictionary = monitor.call("get_last_verdict")
			if bool(verdict.get("judged", false)):
				decks.append(float(verdict["deck"]))
	var off_deck := 0
	for measured in decks:
		if absf(measured - deck.y) > 0.05:
			off_deck += 1
	var result := {
		"pad": pad_name, "car": car, "started": started,
		"state": int(autopilot.call("get_state")), "reason": int(autopilot.call("get_abort_reason")),
		"descended": descended, "down_throughout": down_throughout,
		"pitch_after": float(rig.get("fpv_pitch_degrees")), "alarms": alarms[0],
		"seconds": float(frames) / 60.0, "verdicts": int(monitor.call("get_verdict_count")),
		"last": monitor.call("get_last_verdict"),
		"judged": decks.size(), "off_deck": off_deck,
		"target_off_centre": Vector2(
			Vector3(autopilot.call("get_target")).x - pad.global_position.x,
			Vector3(autopilot.call("get_target")).z - pad.global_position.z).length(),
	}
	monitor.disconnect("zone_obstructed", on_alarm)
	if body != null:
		body.free()
	if car == "o_key":
		await _press(KEY_O)
	autopilot.call("reset")
	await physics_frame
	return result


func _flight_text(flight: Dictionary) -> String:
	var last: Dictionary = flight["last"]
	return "%s/%s: started %s, state %s, reason %s, descended %s, -89 throughout %s, angle after %.1f, %d alarms, %.1f s, target %.2f m off centre, %d scans judged, %d with the deck off the pad's, last verdict %s" % [
		flight["pad"], flight["car"], str(flight["started"]),
		AutopilotScript.state_text(flight["state"]), AutopilotScript.abort_text(flight["reason"]),
		str(flight["descended"]), str(flight["down_throughout"]), float(flight["pitch_after"]),
		int(flight["alarms"]), float(flight["seconds"]), float(flight["target_off_centre"]),
		int(flight["judged"]), int(flight["off_deck"]),
		"-" if last.is_empty() else "deck %.2f, %d above, %d in zone" % [
			float(last["deck"]), int(last["obstacle_points"]), int(last["zone_points"]),
		],
	]


## Puts the drone where a landing at pad starts - 25 m up, 30 m back, camera at
## the approach angle - offers the pad and selects it.
func _start_landing(main: Node, pad: Node3D) -> bool:
	var autopilot := main.get_node("AutoLandingController")
	var drone := main.get_node("Drone") as CharacterBody3D
	var rig := drone.get_node("VisualPivot/FpvRig") as Node3D
	var deck := pad.global_position + Vector3(0.0, 0.2, 0.0)
	await _pose(drone, rig, deck + Vector3(0.0, 25.0, 30.0), deck, APPROACH_PITCH)
	await process_frame
	_report_pad(autopilot, rig, pad)
	await physics_frame
	return bool(autopilot.call("select", 1))


## Reports pad as detection 1, with the box its rim makes in the camera now -
## what the detector would draw. Nothing is reported while the rim is out of
## frame, as the detector would report nothing.
func _report_pad(autopilot: Node, rig: Node3D, pad: Node3D) -> void:
	var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for index in range(16):
		var angle := TAU * float(index) / 16.0
		var rim := pad.global_position + Vector3(cos(angle) * 7.0, 0.2, sin(angle) * 7.0)
		if camera.is_position_behind(rim):
			return
		var p := camera.unproject_position(rim)
		low = Vector2(minf(low.x, p.x), minf(low.y, p.y))
		high = Vector2(maxf(high.x, p.x), maxf(high.y, p.y))
	var seen := Rect2(low, high - low).intersection(Rect2(Vector2.ZERO, Vector2(viewport.size)))
	if seen.size.x < 2.0 or seen.size.y < 2.0:
		return
	var box := Rect2i(Vector2i(seen.position.round()), Vector2i(seen.size.round()))
	autopilot.call("report_detections", [ClientScript.TrackedDetection.new(box, 0.9, 1, 1)])


## Kriter 6: O puts a car-sized box on the main helipad, 3.5 m from its centre
## and standing on its deck, solid to the LiDAR's rays; O again takes it off.
func _the_o_key_puts_the_obstacle_on_the_main_pad(main: Node) -> void:
	var trial := main.get_node("TestObstacle")
	var helipad := main.get_node("Helipad") as Node3D
	await _press(KEY_O)
	var body: StaticBody3D = trial.call("get_obstacle")
	var placed := body != null
	var offset := Vector2.ZERO
	var bottom := INF
	var size := Vector3.ZERO
	var solid := false
	if placed:
		offset = Vector2(body.global_position.x - helipad.global_position.x,
			body.global_position.z - helipad.global_position.z)
		var shape := body.get_child(0) as CollisionShape3D
		size = (shape.shape as BoxShape3D).size
		bottom = body.global_position.y - size.y * 0.5
		var query := PhysicsRayQueryParameters3D.create(
			body.global_position + Vector3(0.0, 10.0, 0.0), body.global_position)
		var hit := main.get_viewport().world_3d.direct_space_state.intersect_ray(query)
		solid = hit.has("collider") and hit["collider"] == body
	_check("the_o_key_puts_a_car_on_the_main_pad",
		placed and is_equal_approx(offset.length(), 3.5)
			and is_equal_approx(bottom, helipad.global_position.y + 0.2)
			and size.is_equal_approx(CAR_SIZE) and solid,
		"placed %s, %.2f m from the centre, bottom %.2f, size %s, solid %s" % [
			str(placed), offset.length(), bottom, str(size), str(solid)])
	await _press(KEY_O)
	_check("the_o_key_again_takes_it_off", not bool(trial.call("is_placed")),
		"placed after the second press: %s" % str(trial.call("is_placed")))


## Kriter 6: while the settings menu is open, O is the menu's.
func _the_open_menu_keeps_the_o_key(main: Node) -> void:
	var trial := main.get_node("TestObstacle")
	var menu := main.get_node("HUD/SettingsMenu")
	menu.call("set_open", true)
	await process_frame
	await _press(KEY_O)
	var placed_in_menu := bool(trial.call("is_placed"))
	menu.call("set_open", false)
	await process_frame
	await _press(KEY_O)
	var placed_after := bool(trial.call("is_placed"))
	await _press(KEY_O)
	_check("the_open_menu_keeps_the_o_key", not placed_in_menu and placed_after,
		"placed with the menu open %s, after it closed %s" % [
			str(placed_in_menu), str(placed_after)])


## Kriter 6 and 10 together: the obstacle the player puts down with O is one
## the landing check sees - a landing at the main pad stops before its descent.
func _the_o_key_obstacle_stops_a_landing(main: Node) -> void:
	var flight := await _fly(main, "Helipad", "o_key")
	_check("the_o_key_obstacle_stops_a_landing_before_the_descent",
		int(flight["state"]) == AutopilotScript.State.ABORTED
			and int(flight["reason"]) == AutopilotScript.Abort.ZONE_OBSTRUCTED
			and not bool(flight["descended"])
			and not bool(main.get_node("TestObstacle").call("is_placed")),
		_flight_text(flight))


## A real key press and release, through the same input path as the keyboard.
func _press(keycode: Key) -> void:
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.physical_keycode = keycode
		event.pressed = pressed
		Input.parse_input_event(event)
		await process_frame
		await process_frame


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


## Deck points every metre out to radius around centre.
func _deck(centre: Vector3, radius: float) -> PackedVector3Array:
	var cloud := PackedVector3Array()
	for x in range(-int(radius), int(radius) + 1):
		for z in range(-int(radius), int(radius) + 1):
			if Vector2(float(x), float(z)).length() <= radius:
				cloud.append(centre + Vector3(float(x), 0.0, float(z)))
	return cloud


func _car(main: Node, at_deck: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = CAR_SIZE
	shape.shape = box
	body.add_child(shape)
	main.add_child(body)
	body.global_position = at_deck + Vector3(0.0, CAR_SIZE.y * 0.5, 0.0)
	return body


func _pose(drone: CharacterBody3D, rig: Node3D, at: Vector3, look: Vector3, pitch: float) -> void:
	var facing := look - at
	drone.global_position = at
	drone.rotation = Vector3(0.0, atan2(-facing.x, -facing.z), 0.0)
	drone.velocity = Vector3.ZERO
	rig.set("fpv_pitch_degrees", pitch)
	await physics_frame
	await physics_frame


## One full scan, its cloud captured through the signal.
func _scan(sensor: Node) -> PackedVector3Array:
	var captured: Array[PackedVector3Array] = []
	var handler := func(points: PackedVector3Array) -> void: captured.append(points)
	sensor.connect("scan_completed", handler)
	sensor.call("request_scan")
	var frames := 0
	while frames < 60 and captured.is_empty():
		await physics_frame
		frames += 1
	sensor.disconnect("scan_completed", handler)
	return captured[0] if not captured.is_empty() else PackedVector3Array()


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
