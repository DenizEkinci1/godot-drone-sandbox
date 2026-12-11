extends SceneTree
##
## Landing-zone safety, in a real window (Faz 2).
##
## Flies whole automatic landings at all four pads of the shipped scene, with a
## rendering device, the real autopilot, the real LiDAR and the real
## landing-zone monitor, and checks what the player would see:
##
##   - an empty pad is landed on as before, with no alarm (Kriter 3);
##   - the camera and the LiDAR look straight down for the whole descent, the
##     zone stays in view, and the player's angle comes back (Kriter 4);
##   - a car parked 3.5 m from the centre stops the landing before its descent,
##     and the HUD says why on screen (Kriter 10) - on the main pad the car is
##     the player's own, put down with the O key (Kriter 6);
##   - a car that arrives once the descent has begun stops it before touchdown
##     (Kriter 2): a second into the descent, and again with the drone 2 m
##     above the deck - the lowest arrival seen at all four pads. Below about
##     1 m a car 3.5 m from the centre is outside the downward camera's view
##     and is not seen at the three roof pads (record 127);
##   - a car on the centre is never landed on: the pad is not offered, or the
##     landing stops (Kriter 10);
##   - chosen from a steep angle, the target falls on that car's roof, and the
##     landing still stops (Kriter 11);
##   - the LiDAR's worst main-thread frame during all of it stays in budget
##     (Kriter 9).
##
## The detector is the one substitution, as in auto_landing_scenario.gd: the
## detection service finds a pad only from nearly overhead, so the boxes are
## computed by projecting the real pad through the real FPV camera, and the
## client's polling is switched off so it cannot report the absent service as
## a lost detection. Everything downstream of the box is the shipped code.
##
##   bash tools/godot.sh --path . --script res://tests/landing_zone_scenario.gd

const ShippedScene := preload("res://tests/shipped_scene.gd")
const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")
const ClientScript := preload("res://scripts/helipad_detection_client.gd")

const PADS: Array[String] = ["Helipad", "HelipadRoofLow", "HelipadRoofMid", "HelipadRoofHigh"]
const CAR_SIZE := Vector3(1.8, 1.5, 4.2)
## Where a parked car stands: the trial obstacle's own offset.
const OFFSET := Vector3(3.5, 0.0, 0.0)
## The angle every landing here starts from: the landing gates' approach angle.
const APPROACH_PITCH := -32.0
## Karar A: the descent looks straight down, less the rig's last degree.
const DESCENT_PITCH := -89.0
## The zone, from the pad's centre (7 m pad plus 1 m for the hull).
const ZONE_RADIUS := 8.0
## Kriter 4: the share of the zone seen at the descent's start and halfway
## down. Measured 98-100% at both (record 96).
const MIN_DESCENT_COVERAGE := 0.98
## The height above the deck counted as "halfway down": the descent starts 25 m
## up.
const MID_DESCENT_HEIGHT := 10.0
## Near the end of the descent the view narrows; the share seen here is
## reported, not judged - the README quotes it.
const LOW_DESCENT_HEIGHT := 3.0
## The latest a car arrives in the scenario: when the drone is this high above
## the deck. Caught at all four pads from 8 m down to 2 m; at 1 m and 0.6 m only
## at the main pad (record 127).
const LATE_ARRIVAL_HEIGHT := 2.0
## How close to a zone point something may stand and not count as hiding it:
## the deck the point lies on.
const HIDDEN_TOLERANCE := 0.3
## Kriter 9: the LiDAR's worst main-thread frame, the same budget as holding
## the scan key (Faz 1 Kriter 12). A landing's scan is spread over twelve frames
## to meet it (lidar_sensor.gd, records 118-122).
const MAX_LIDAR_FRAME_MILLISECONDS := 6.0
const ABORT_LINE := "Landing stopped — Obstacle on the pad"

var _failures: Array[String] = []
var _checks := 0
var _main: Node = null
var _autopilot: Node = null
var _monitor: Node = null
var _drone: CharacterBody3D = null
var _rig: Node3D = null
var _sensor: Node = null
var _overlay: Node = null
var _hud: Node = null
var _trial: Node = null
## Physics frame -> {"s": slice microseconds, "r": collection microseconds},
## gathered across every landing flown.
var _costs: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_check("the_scenario_really_has_a_rendering_device",
		DisplayServer.get_name() != "headless", "display server is %s" % DisplayServer.get_name())
	if DisplayServer.get_name() == "headless":
		_finish()
		return
	root.size = Vector2i(
		int(ProjectSettings.get_setting("display/window/size/viewport_width", 1280)),
		int(ProjectSettings.get_setting("display/window/size/viewport_height", 720)))
	_main = ShippedScene.instantiate()
	root.add_child(_main)
	for _frame in range(4):
		await process_frame
	_autopilot = _main.get_node("AutoLandingController")
	_monitor = _main.get_node("LandingZoneMonitor")
	_drone = _main.get_node("Drone") as CharacterBody3D
	_rig = _drone.get_node("VisualPivot/FpvRig") as Node3D
	_sensor = _drone.get_node("LidarSensor")
	_overlay = _main.get_node("LidarOverlay")
	_hud = _main.get_node("HUD/AutoLandingHud")
	_trial = _main.get_node("TestObstacle")
	_main.get_node("HUD/HelipadDetectionClient").set("polling_enabled", false)

	for pad_name in PADS:
		await _the_pad(pad_name)
	_the_frame_budget_held()

	_main.queue_free()
	await process_frame
	_finish()


## Every case at one pad.
func _the_pad(pad_name: String) -> void:
	var key := pad_name.to_lower()
	var clear := await _fly(pad_name, "none")
	_check("%s_empty_is_landed_on_without_an_alarm" % key,
		int(clear["state"]) == AutopilotScript.State.LANDED and int(clear["alarms"]) == 0,
		_text(clear))
	_check("%s_descends_looking_down_with_the_zone_in_view" % key,
		bool(clear["descended"]) and bool(clear["down_throughout"])
			and float(clear["coverage_start"]) >= MIN_DESCENT_COVERAGE
			and float(clear["coverage_mid"]) >= MIN_DESCENT_COVERAGE
			and is_equal_approx(float(clear["pitch_after"]), APPROACH_PITCH),
		"zone in view %.1f%% at the descent's start, %.1f%% at %.0f m (%.1f%% at %.0f m, not judged); %s" % [
			float(clear["coverage_start"]) * 100.0, float(clear["coverage_mid"]) * 100.0,
			MID_DESCENT_HEIGHT, float(clear["coverage_low"]) * 100.0, LOW_DESCENT_HEIGHT,
			_text(clear)])

	var parked := await _fly(pad_name, "o_key" if pad_name == "Helipad" else "before")
	_check("%s_a_parked_car_stops_the_landing_before_its_descent" % key,
		_stopped_by_the_zone(parked) and not bool(parked["descended"]),
		_text(parked))
	_check("%s_the_hud_says_why_on_screen" % key,
		str(parked["line"]) == ABORT_LINE and bool(parked["line_on_screen"]),
		"\"%s\", on screen %s" % [str(parked["line"]), str(parked["line_on_screen"])])

	var late := await _fly(pad_name, "during_descent")
	_check("%s_a_car_arriving_in_the_descent_stops_it_before_touchdown" % key,
		_stopped_by_the_zone(late) and bool(late["descended"]), _text(late))

	var low := await _fly(pad_name, "near_the_deck")
	_check("%s_a_car_arriving_%d_m_above_the_deck_stops_it_before_touchdown" % [
			key, int(LATE_ARRIVAL_HEIGHT)],
		_stopped_by_the_zone(low) and float(low["placed_at"]) > 0.0,
		"placed with the drone %.2f m above the deck, stopped at %.2f m; %s" % [
			float(low["placed_at"]), float(low["stopped_at"]), _text(low)])

	var centre := await _fly(pad_name, "centre")
	_check("%s_a_car_on_the_centre_is_never_landed_on" % key,
		not bool(centre["started"]) or _stopped_by_the_zone(centre), _text(centre))

	var steep := await _fly(pad_name, "centre_steep")
	_check("%s_a_target_on_the_cars_roof_still_stops_the_landing" % key,
		bool(steep["started"]) and float(steep["target_above_deck"]) > 1.0
			and _stopped_by_the_zone(steep),
		"target %.2f m above the deck; %s" % [float(steep["target_above_deck"]), _text(steep)])


## Kriter 9 over every landing flown.
func _the_frame_budget_held() -> void:
	var worst := 0.0
	var worst_frame := -1
	for frame in _costs:
		var parts: Dictionary = _costs[frame]
		var sum_ms := float(int(parts.get("s", 0)) + int(parts.get("r", 0))) / 1000.0
		if sum_ms > worst:
			worst = sum_ms
			worst_frame = frame
	var parts: Dictionary = _costs.get(worst_frame, {})
	_check("the_worst_lidar_frame_during_landings_is_within_budget",
		not _costs.is_empty() and worst <= MAX_LIDAR_FRAME_MILLISECONDS,
		"worst %.3f ms (slice %.3f, collection %.3f) over %d scanning frames, landing scans of %d frames; budget %.1f ms" % [
			worst, float(int(parts.get("s", 0))) / 1000.0, float(int(parts.get("r", 0))) / 1000.0,
			_costs.size(), int(_sensor.get("landing_scan_frames")), MAX_LIDAR_FRAME_MILLISECONDS])


func _stopped_by_the_zone(flight: Dictionary) -> bool:
	return int(flight["state"]) == AutopilotScript.State.ABORTED \
		and int(flight["reason"]) == AutopilotScript.Abort.ZONE_OBSTRUCTED


## One landing at pad_name, flown to its end. car is "none"; "before" (a car
## OFFSET from the centre before the landing starts); "o_key" (the same, put
## down with the O key); "during_descent" (put there a second into the
## descent); "near_the_deck" (put there once the drone is LATE_ARRIVAL_HEIGHT
## above the deck); "centre" (on the centre); "centre_steep" (on the centre, the pad
## chosen from 6 m back at -70 degrees, where the target falls on its roof).
func _fly(pad_name: String, car: String) -> Dictionary:
	var pad := _main.get_node(pad_name) as Node3D
	var deck := pad.global_position + Vector3(0.0, 0.2, 0.0)
	var alarms := [0]
	var on_alarm := func(_points: int) -> void: alarms[0] += 1
	_monitor.connect("zone_obstructed", on_alarm)
	_autopilot.call("reset")
	var body: StaticBody3D = null
	match car:
		"before":
			body = _car(deck + OFFSET)
		"centre", "centre_steep":
			body = _car(deck)
		"o_key":
			await _press(KEY_O)
	for _frame in range(3):
		await physics_frame

	var back := 6.0 if car == "centre_steep" else 30.0
	var pitch := -70.0 if car == "centre_steep" else APPROACH_PITCH
	await _pose(deck + Vector3(0.0, 25.0, back), deck, pitch)
	_report_pad(pad)
	await physics_frame
	var started := bool(_autopilot.call("select", 1))
	var target_above_deck := Vector3(_autopilot.call("get_target")).y - deck.y if started else 0.0

	var descended := false
	var down_throughout := true
	var descent_frames := 0
	var coverage_start := -1.0
	var coverage_mid := -1.0
	var coverage_low := -1.0
	var line := ""
	var line_on_screen := false
	var placed_at := -1.0
	var frames := 0
	while frames < 60 * 60 and bool(_autopilot.call("is_running")):
		if int(_autopilot.call("get_state")) == AutopilotScript.State.APPROACHING:
			if frames % 6 == 0:
				_report_pad(pad)
		else:
			descended = true
			descent_frames += 1
			down_throughout = down_throughout \
				and is_equal_approx(float(_rig.get("fpv_pitch_degrees")), DESCENT_PITCH)
			if coverage_start < 0.0:
				coverage_start = _coverage(deck, pad)
			var height := _drone.global_position.y - deck.y
			if coverage_mid < 0.0 and height <= MID_DESCENT_HEIGHT:
				coverage_mid = _coverage(deck, pad)
			if coverage_low < 0.0 and height <= LOW_DESCENT_HEIGHT:
				coverage_low = _coverage(deck, pad)
			if descent_frames == 60 and car == "during_descent":
				body = _car(deck + OFFSET)
			if car == "near_the_deck" and body == null and height <= LATE_ARRIVAL_HEIGHT:
				body = _car(deck + OFFSET)
				placed_at = height
		await physics_frame
		frames += 1
		_collect_costs()
	# What the player reads once it is over: the status line, drawn.
	await process_frame
	await process_frame
	var label := _hud.get_node_or_null("Status") as Label
	if label != null:
		line = label.text
		var screen := Rect2(Vector2.ZERO, root.get_visible_rect().size)
		line_on_screen = label.is_visible_in_tree() \
			and screen.encloses(Rect2(label.global_position, label.size))

	var result := {
		"pad": pad_name, "car": car, "started": started,
		"state": int(_autopilot.call("get_state")),
		"reason": int(_autopilot.call("get_abort_reason")),
		"descended": descended, "down_throughout": down_throughout,
		"pitch_after": float(_rig.get("fpv_pitch_degrees")), "alarms": alarms[0],
		"seconds": float(frames) / 60.0, "coverage_start": coverage_start,
		"coverage_mid": coverage_mid, "coverage_low": coverage_low, "line": line, "line_on_screen": line_on_screen,
		"target_above_deck": target_above_deck,
		"placed_at": placed_at, "stopped_at": _drone.global_position.y - deck.y,
	}
	_monitor.disconnect("zone_obstructed", on_alarm)
	if body != null:
		body.free()
	if car == "o_key":
		await _press(KEY_O)
	_autopilot.call("reset")
	_drone.velocity = Vector3.ZERO
	await physics_frame
	return result


func _text(flight: Dictionary) -> String:
	return "%s/%s: started %s, %s%s, descended %s, -89 throughout %s, angle after %.1f, %d alarms, %.1f s" % [
		flight["pad"], flight["car"], str(flight["started"]),
		AutopilotScript.state_text(flight["state"]),
		"" if int(flight["reason"]) == AutopilotScript.Abort.NONE
			else " (%s)" % AutopilotScript.abort_text(flight["reason"]),
		str(flight["descended"]), str(flight["down_throughout"]),
		float(flight["pitch_after"]), int(flight["alarms"]), float(flight["seconds"]),
	]


## The share of the zone, from the pad's centre, that the camera sees right now:
## a point is seen when it is inside the camera's view and nothing stands
## between the lens and it. The point need not lie on a surface: at the highest
## roof pad the roof's edge falls on the zone's 8 m rim, and a ray to a rim
## point there grazes the edge and lands in the street - unhidden, in view, and
## so seen (plan v5, record 117).
func _coverage(deck: Vector3, _pad: Node3D) -> float:
	var view: Transform3D = _sensor.call("get_view_transform")
	var tangents: Vector2 = _sensor.call("get_frustum_tangents")
	var space := _drone.get_world_3d().direct_space_state
	var inverse := view.affine_inverse()
	var total := 0
	var seen := 0
	for ix in range(-8, 9):
		for iz in range(-8, 9):
			if Vector2(float(ix), float(iz)).length() > ZONE_RADIUS:
				continue
			total += 1
			var point := deck + Vector3(float(ix), 0.0, float(iz))
			var local := inverse * point
			var depth := -local.z
			if depth <= 0.0 or absf(local.x / depth) > tangents.x or absf(local.y / depth) > tangents.y:
				continue
			# Stopped just short of the point, so the surface the point lies on
			# does not count as hiding it.
			var query := PhysicsRayQueryParameters3D.create(
				view.origin, point - (point - view.origin).normalized() * HIDDEN_TOLERANCE)
			query.exclude = [_drone.get_rid()]
			if space.intersect_ray(query).is_empty():
				seen += 1
	return float(seen) / float(maxi(1, total))


## The LiDAR's main-thread cost in the frame just run: its slice, and the
## overlay collecting a finished detection. Each reports the physics frame it
## was paid in, so a cost is counted once however often it is read.
func _collect_costs() -> void:
	var slice: Dictionary = _sensor.call("get_last_slice_cost")
	if int(slice["microseconds"]) > 0:
		var frame := int(slice["frame"])
		var parts: Dictionary = _costs.get(frame, {})
		parts["s"] = int(slice["microseconds"])
		_costs[frame] = parts
	var reap: Dictionary = _overlay.call("get_last_reap_cost")
	if int(reap["microseconds"]) > 0:
		var frame := int(reap["frame"])
		var parts: Dictionary = _costs.get(frame, {})
		parts["r"] = int(reap["microseconds"])
		_costs[frame] = parts


func _pose(at: Vector3, look: Vector3, pitch: float) -> void:
	var facing := look - at
	_drone.global_position = at
	_drone.rotation = Vector3(0.0, atan2(-facing.x, -facing.z), 0.0)
	_drone.velocity = Vector3.ZERO
	_rig.set("fpv_pitch_degrees", pitch)
	for _frame in range(3):
		await physics_frame
	await process_frame


## Reports pad as detection 1, with the box its rim makes in the camera now.
## Nothing is reported while the rim is out of frame, as the detector would
## report nothing.
func _report_pad(pad: Node3D) -> void:
	var camera := _rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var viewport := _rig.get_node("FpvViewport") as SubViewport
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
	_autopilot.call("report_detections", [ClientScript.TrackedDetection.new(box, 0.9, 1, 1)])


func _car(at_deck: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = CAR_SIZE
	shape.shape = box
	body.add_child(shape)
	var mesh := MeshInstance3D.new()
	var visual := BoxMesh.new()
	visual.size = CAR_SIZE
	mesh.mesh = visual
	body.add_child(mesh)
	_main.add_child(body)
	body.global_position = at_deck + Vector3(0.0, CAR_SIZE.y * 0.5, 0.0)
	return body


## A real key press and release, through the same input path as the keyboard.
func _press(keycode: Key) -> void:
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.physical_keycode = keycode
		event.pressed = pressed
		Input.parse_input_event(event)
		await process_frame
		await process_frame


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-60s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])
		print("  FAIL %-60s %s" % [name, detail])


func _finish() -> void:
	for failure in _failures:
		printerr("FAIL: ", failure)
	print("LANDING_ZONE_SCENARIO_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size()])
	quit(0 if _failures.is_empty() else 1)
