extends SceneTree
## Target estimator geometry and refusals, and the autopilot's states, aborts,
## input lockout and descent profile.
##
##   bash tools/godot.sh --headless --path . --script res://tests/auto_landing_unit_test.gd

const ShippedScene := preload("res://tests/shipped_scene.gd")
const EstimatorScript := preload("res://scripts/landing_target_estimator.gd")
const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")
const HudScript := preload("res://scripts/auto_landing_hud.gd")

class ProbeSampler:
	extends Node

	var autopilot: Node = null
	var answers: Array[bool] = []

	func _physics_process(_delta: float) -> void:
		if autopilot != null:
			answers.append(bool(autopilot._has_ground_beneath()))


class StubEstimator:
	extends Node

	const RealEstimator := preload("res://scripts/landing_target_estimator.gd")

	var next_position: Vector3 = Vector3.ZERO
	var usable: bool = true

	func estimate(_box: Rect2i) -> RefCounted:
		return RealEstimator.Estimate.new(
			usable, next_position, RealEstimator.Refusal.NONE, 0.0
		)

	func is_box_clipped(_box: Rect2i) -> bool:
		return false

	func get_feed_size() -> Vector2i:
		return Vector2i(320, 180)


var _failures: Array[String] = []
var _checks: int = 0
var _completed: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var suite := [
		"_the_number_pressed_is_the_pad_flown_to",
		"_the_pads_not_chosen_are_tracked_and_never_flown_to",
		"_a_number_that_is_not_on_offer_starts_nothing",
		"_another_pad_in_frame_cannot_keep_a_lost_landing_alive",
		"_a_pad_that_inherits_the_chosen_number_is_still_not_the_chosen_pad",
		"_a_second_number_cannot_hijack_a_running_landing",
		"_a_pad_with_no_number_is_not_offered_and_not_selectable",
		"_a_landing_completes_on_a_roof_pad_at_every_height",
		"_a_landing_runs_on_the_identities_the_shipped_client_assigns",
		"_the_key_pressed_decides_which_pad_is_flown_to",
		"_the_estimator_finds_the_pad_from_every_pose_it_is_visible_from",
		"_a_building_between_camera_and_pad_is_refused",
		"_the_ray_never_lands_on_the_drone_that_cast_it",
		"_the_estimator_refuses_rather_than_guessing",
		"_nothing_moves_before_approval",
		"_a_whole_landing_from_approval_to_touchdown",
		"_manual_input_does_nothing_during_a_landing",
		"_the_player_can_cancel_from_either_phase",
		"_a_landing_that_goes_wrong_is_abandoned_safely",
		"_the_descent_slows_as_the_ground_nears",
		"_landings_succeed_from_a_spread_of_starts",
		"_the_shipped_scene_wires_the_whole_feature",
		"_the_prompt_follows_the_detection",
		"_the_two_keys_work_through_the_real_input_path",
		"_every_outcome_is_reported_on_the_hud",
		"_the_autopilot_hears_the_detector_it_ships_with",
		"_an_approach_that_cannot_close_is_abandoned",
		"_a_descent_that_stops_descending_is_abandoned",
		"_a_target_that_is_not_below_the_drone_is_refused",
		"_the_camera_is_locked_while_a_landing_runs",
		"_a_finished_landing_clears_itself_without_a_hud",
		"_the_landing_keys_yield_to_the_settings_menu",
		"_a_target_that_walks_away_in_small_steps_is_caught",
		"_a_target_that_rises_into_the_touchdown_band_is_not_a_landing",
		"_touchdown_requires_being_over_the_target",
		"_an_offer_expires_when_the_detector_goes_quiet",
		"_a_landing_over_open_air_is_not_a_landing",
		"_a_landing_that_arrives_low_creeps_in_rather_than_sinking",
		"_the_offer_age_allows_for_the_detectors_real_cadence",
		"_one_oversized_step_is_caught_even_within_the_cumulative_bound",
		"_the_ground_probe_is_never_satisfied_by_the_drone_itself",
	]
	for name in suite:
		await call(name)

	for name in suite:
		if not _completed.has(name):
			_failures.append(
				"%s did not run to completion; look for a script error above" % name
			)
	if _checks == 0:
		_failures.append("no checks ran at all; the suite did not execute")

	print("AUTO_LANDING_UNIT_RESULT=%s checks=%d failures=%d ran=%d/%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
		_completed.size(), suite.size(),
	])
	for failure in _failures:
		printerr("FAIL: ", failure)
	quit(1 if not _failures.is_empty() else 0)


## Recorded by each test function as its last statement.
func _done(name: String) -> void:
	_completed.append(name)


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-58s %s" % [name, detail])
	else:
		_failures.append("%s: %s" % [name, detail])
		print("  FAIL %-58s %s" % [name, detail])


## Builds the shipped scene with an estimator wired to the real drone, and
## returns [scene, estimator, drone, rig, helipad].
func _scene_with_estimator() -> Array:
	var scene := ShippedScene.instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var drone := scene.get_node("Drone") as CharacterBody3D
	var rig := scene.get_tree().get_first_node_in_group("fpv_rig") as Node3D
	var helipad := scene.get_node("Helipad") as Node3D
	var estimator := EstimatorScript.new()
	estimator.name = "EstimatorUnderTest"
	scene.add_child(estimator)
	estimator._resolve_sources()
	await process_frame
	return [scene, estimator, drone, rig, helipad]


func _pose_and_box(drone: CharacterBody3D, rig: Node3D, helipad: Node3D, position: Vector3, pitch: float) -> Rect2i:
	var flat := Vector3(-position.x, 0.0, -position.z)
	if flat.length_squared() < 0.0001:
		flat = Vector3(0.0, 0.0, -1.0)
	drone.global_transform = Transform3D(
		Basis.looking_at(flat.normalized(), Vector3.UP), position
	)
	rig.fpv_pitch_degrees = pitch
	await process_frame
	await process_frame
	var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	# The pad's silhouette: four points on its rim, projected.
	var radius := 7.0
	var minimum := Vector2(INF, INF)
	var maximum := Vector2(-INF, -INF)
	for index in range(8):
		var angle := TAU * float(index) / 8.0
		var rim := helipad.global_position + Vector3(cos(angle) * radius, 0.2, sin(angle) * radius)
		var projected := camera.unproject_position(rim)
		minimum = Vector2(minf(minimum.x, projected.x), minf(minimum.y, projected.y))
		maximum = Vector2(maxf(maximum.x, projected.x), maxf(maximum.y, projected.y))
	return Rect2i(
		Vector2i(minimum.round()), Vector2i((maximum - minimum).round())
	)


func _the_estimator_finds_the_pad_from_every_pose_it_is_visible_from() -> void:
	var built := await _scene_with_estimator()
	var scene: Node = built[0]
	var estimator: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	_check("the_estimator_resolves_the_fpv_camera", bool(estimator.call("is_ready")),
		"is_ready = %s" % estimator.call("is_ready"))

	var pad_radius := 7.0
	var poses := [
		[Vector3(0.0, 25.0, 30.0), -40.0],
		[Vector3(20.0, 18.0, 20.0), -35.0],
		[Vector3(0.0, 40.0, 10.0), -70.0],
		[Vector3(-15.0, 12.0, 25.0), -25.0],
		[Vector3(10.0, 45.0, 15.0), -62.0],
	]
	var worst := 0.0
	for pose in poses:
		var position: Vector3 = pose[0]
		var box: Rect2i = await _pose_and_box(drone, rig, helipad, position, pose[1])
		var estimate = estimator.call("estimate", box)
		if not estimate.usable:
			_check("estimate_is_usable_from_%s" % str(position), false,
				"refused: %s" % EstimatorScript.refusal_text(estimate.refusal))
			continue
		var error := Vector2(estimate.position.x, estimate.position.z).distance_to(
			Vector2(helipad.global_position.x, helipad.global_position.z)
		)
		worst = maxf(worst, error)
		_check("estimate_lands_on_the_pad_from_%s" % str(position),
			error < pad_radius,
			"%.4f m from the pad centre, against a %.1f m radius" % [error, pad_radius])

	_check("every_pose_estimated_well_inside_the_pad",
		worst < pad_radius * 0.5,
		"worst error across %d poses was %.4f m, against half a pad radius (%.2f m)" % [
			poses.size(), worst, pad_radius * 0.5])

	scene.queue_free()
	await process_frame


	_done("_the_estimator_finds_the_pad_from_every_pose_it_is_visible_from")


func _a_building_between_camera_and_pad_is_refused() -> void:
	var built := await _scene_with_estimator()
	var scene: Node = built[0]
	var estimator: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	var box: Rect2i = await _pose_and_box(
		drone, rig, helipad, Vector3(35.0, 30.0, -35.0), -38.0
	)
	var occluded = estimator.call("estimate", box)
	_check("a_pad_seen_through_a_building_is_refused",
		not occluded.usable
			and occluded.refusal == EstimatorScript.Refusal.SURFACE_TOO_STEEP,
		"refusal = %s at %.1f degrees of tilt" % [
			EstimatorScript.refusal_text(occluded.refusal),
			occluded.surface_tilt_degrees])

	scene.queue_free()
	await process_frame


	_done("_a_building_between_camera_and_pad_is_refused")


func _the_ray_never_lands_on_the_drone_that_cast_it() -> void:
	var built := await _scene_with_estimator()
	var scene: Node = built[0]
	var estimator: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 3.0, 30.0)
	)
	rig.fpv_pitch_degrees = -10.0
	for _frame in range(6):
		await process_frame

	var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var hull := drone.get_node_or_null("CollisionShape3D") as CollisionShape3D
	var cylinder := hull.shape as CylinderShape3D if hull != null else null
	var offset := camera.global_position - drone.global_position
	var horizontal := Vector2(offset.x, offset.z).length()
	_check("the_camera_still_sits_inside_the_drone_hull",
		cylinder != null and horizontal < cylinder.radius,
		"camera is %.3f m out from the axis, hull radius is %.3f m" % [
			horizontal, cylinder.radius if cylinder != null else NAN])

	var viewport := rig.get_node("FpvViewport") as SubViewport
	var centre_box := Rect2i(
		Vector2i(int(viewport.size.x / 2) - 8, int(viewport.size.y / 2) - 8),
		Vector2i(16, 16)
	)
	var estimate = estimator.call("estimate", centre_box)
	var distance_to_self: float = (
		estimate.position.distance_to(drone.global_position) if estimate.usable else INF
	)
	# Ground is plainly in shot from this pose, so a refusal is as wrong as a
	# self-hit: it would mean the ray found the hull and called it too steep.
	_check("the_estimate_is_never_the_drone_itself",
		estimate.usable and distance_to_self > 2.0,
		"estimate %s, %.2f m from the drone" % [
			"usable" if estimate.usable else (
				"REFUSED as " + EstimatorScript.refusal_text(estimate.refusal)
			), distance_to_self])

	scene.queue_free()
	await process_frame


	_done("_the_ray_never_lands_on_the_drone_that_cast_it")


## Each refusal is a case where a plausible-looking vector would be worse than
## no answer, so each is driven rather than reasoned about.
func _the_estimator_refuses_rather_than_guessing() -> void:
	# No camera at all: constructed outside any scene, so nothing resolves.
	var orphan := EstimatorScript.new()
	root.add_child(orphan)
	await process_frame
	var no_camera = orphan.call("estimate", Rect2i(10, 10, 20, 20))
	_check("an_estimator_with_no_camera_refuses",
		not no_camera.usable and no_camera.refusal == EstimatorScript.Refusal.NO_CAMERA,
		"refusal = %s" % EstimatorScript.refusal_text(no_camera.refusal))
	orphan.queue_free()
	await process_frame

	var built := await _scene_with_estimator()
	var scene: Node = built[0]
	var estimator: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	await _pose_and_box(drone, rig, helipad, Vector3(0.0, 25.0, 30.0), -40.0)
	for outside in [Rect2i(-400, 40, 20, 20), Rect2i(4000, 40, 20, 20), Rect2i(40, -900, 20, 20)]:
		var refused = estimator.call("estimate", outside)
		_check("a_box_centred_outside_the_feed_is_refused_%s" % str(outside.position),
			not refused.usable and refused.refusal == EstimatorScript.Refusal.BOX_OUTSIDE_FEED,
			"refusal = %s" % EstimatorScript.refusal_text(refused.refusal))

	for empty in [Rect2i(160, 90, 0, 0), Rect2i(160, 90, 12, 0), Rect2i(160, 90, 0, 12),
			Rect2i(160, 90, -8, -8)]:
		var nothing = estimator.call("estimate", empty)
		_check("a_box_with_no_area_is_refused_%s" % str(empty.size),
			not nothing.usable and nothing.refusal == EstimatorScript.Refusal.BOX_EMPTY,
			"refusal = %s" % EstimatorScript.refusal_text(nothing.refusal))

	# Pointing at the sky: the ray leaves the world and hits nothing.
	rig.fpv_pitch_degrees = 25.0
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 60.0, 0.0)
	)
	await process_frame
	await process_frame
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var sky_box := Rect2i(
		Vector2i(int(viewport.size.x / 2) - 10, 2), Vector2i(20, 20)
	)
	var sky = estimator.call("estimate", sky_box)
	_check("a_ray_that_leaves_the_world_is_refused",
		not sky.usable and sky.refusal == EstimatorScript.Refusal.NOTHING_HIT,
		"refusal = %s (position %s)" % [
			EstimatorScript.refusal_text(sky.refusal), str(sky.position)])

	# A wall is a hit like any other; the tilt rule is what tells it from
	# ground. Building2 is a 10x22x10 block at (18, 11, -26).
	var building := scene.get_node_or_null("Buildings/Building2") as Node3D
	if building != null:
		var side := building.global_position + Vector3(0.0, 0.0, 18.0)
		drone.global_transform = Transform3D(
			Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP),
			side + Vector3(0.0, 2.0, 0.0)
		)
		rig.fpv_pitch_degrees = 0.0
		await process_frame
		await process_frame
		var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
		var wall_point := building.global_position + Vector3(0.0, 2.0, 5.0)
		var wall_px := camera.unproject_position(wall_point)
		var wall_box := Rect2i(Vector2i(wall_px.round()) - Vector2i(8, 8), Vector2i(16, 16))
		var wall = estimator.call("estimate", wall_box)
		_check("a_wall_is_refused_as_a_landing_site",
			not wall.usable and wall.refusal == EstimatorScript.Refusal.SURFACE_TOO_STEEP,
			"refusal = %s at %.1f degrees of tilt" % [
				EstimatorScript.refusal_text(wall.refusal), wall.surface_tilt_degrees])
	else:
		_check("the_scene_still_has_the_building_this_case_needs", false,
			"Buildings/Building2 is missing")

	scene.queue_free()
	await process_frame



	_done("_the_estimator_refuses_rather_than_guessing")


## Builds the shipped scene with an estimator and an autopilot wired to the real
## drone, and returns [scene, autopilot, drone, rig, helipad, estimator].
func _scene_with_autopilot() -> Array:
	var built := await _scene_with_estimator()
	var scene: Node = built[0]
	var estimator: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]
	var autopilot := AutopilotScript.new()
	autopilot.name = "AutopilotUnderTest"
	scene.add_child(autopilot)
	autopilot.estimator_path = autopilot.get_path_to(estimator)
	autopilot.drone_path = autopilot.get_path_to(drone)
	autopilot._resolve_sources()
	await process_frame
	return [scene, autopilot, drone, rig, helipad, estimator]


func _live_box(rig: Node3D, helipad: Node3D) -> Rect2i:
	var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var radius := 7.0
	var minimum := Vector2(INF, INF)
	var maximum := Vector2(-INF, -INF)
	for index in range(8):
		var angle := TAU * float(index) / 8.0
		var rim := helipad.global_position + Vector3(cos(angle) * radius, 0.2, sin(angle) * radius)
		if camera.is_position_behind(rim):
			return Rect2i()
		var projected := camera.unproject_position(rim)
		minimum = Vector2(minf(minimum.x, projected.x), minf(minimum.y, projected.y))
		maximum = Vector2(maxf(maximum.x, projected.x), maxf(maximum.y, projected.y))
	var feed := Rect2(Vector2.ZERO, Vector2(viewport.size))
	var visible := Rect2(minimum, maximum - minimum).intersection(feed)
	if visible.size.x < 1.0 or visible.size.y < 1.0:
		return Rect2i()
	return Rect2i(Vector2i(visible.position.round()), Vector2i(visible.size.round()))


func _fly(
	autopilot: Node,
	drone: CharacterBody3D,
	rig: Node3D,
	helipad: Node3D,
	seconds: float,
	interval: float = 0.4,
	feed_detections: bool = true,
) -> Dictionary:
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var since_detection := interval
	var states: Array[int] = []
	var min_horizontal := INF
	var max_speed_seen := 0.0
	var detections := 0
	var losses := 0
	while elapsed < seconds:
		if feed_detections:
			since_detection += step
			if since_detection >= interval:
				since_detection = 0.0
				var box := _live_box(rig, helipad)
				if box.size == Vector2i.ZERO:
					losses += 1
					autopilot.report_detections([])
				else:
					detections += 1
					autopilot.report_detections([_detection(box, 0.9)])
		await physics_frame
		elapsed += step
		var state: int = autopilot.get_state()
		if states.is_empty() or states[-1] != state:
			states.append(state)
		var flat := Vector2(
			drone.global_position.x - helipad.global_position.x,
			drone.global_position.z - helipad.global_position.z
		)
		min_horizontal = minf(min_horizontal, flat.length())
		max_speed_seen = maxf(max_speed_seen, drone.velocity.length())
		if not autopilot.is_running():
			break
	return {
		"states": states,
		"min_horizontal": min_horizontal,
		"max_speed": max_speed_seen,
		"detections": detections,
		"losses": losses,
		"elapsed": elapsed,
	}


## The most important rule: a detection on screen must not move anything by
## itself.
func _nothing_moves_before_approval() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	var before := drone.global_position

	# Twenty detections, no approval.
	for _tick in range(20):
		autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
		await physics_frame

	_check("a_detection_alone_starts_nothing",
		autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control(),
		"state = %s, automatic = %s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			drone.is_under_automatic_control()])
	_check("the_drone_has_not_moved_without_approval",
		before.distance_to(drone.global_position) < 0.01,
		"moved %.4f m over 20 detections" % before.distance_to(drone.global_position))
	_check("but_the_landing_is_now_offered",
		autopilot.can_select() and autopilot.has_live_target(),
		"can_select = %s" % autopilot.can_select())

	# And with no pad in shot there is nothing to select.
	autopilot.report_detections([])
	_check("approval_is_refused_without_a_live_detection",
		not autopilot.can_select() and not autopilot.select(1)
			and autopilot.get_state() == AutopilotScript.State.IDLE,
		"state after a refused select = %s" % AutopilotScript.state_text(autopilot.get_state()))
	_check("a_refused_approval_leaves_the_drone_manual",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame


	_done("_nothing_moves_before_approval")


## The whole point of the feature, flown end to end in physics.
func _a_whole_landing_from_approval_to_touchdown() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	var approved: bool = autopilot.select(1)
	_check("approval_with_a_live_detection_starts_the_approach",
		approved and autopilot.get_state() == AutopilotScript.State.APPROACHING
			and drone.is_under_automatic_control(),
		"state = %s" % AutopilotScript.state_text(autopilot.get_state()))

	var flight := await _fly(autopilot, drone, rig, helipad, 90.0)
	var names := PackedStringArray()
	for state in flight["states"]:
		names.append(AutopilotScript.state_text(state))

	_check("the_landing_reaches_touchdown",
		autopilot.get_state() == AutopilotScript.State.LANDED,
		"ended in %s after %.1f s, via %s (%d detections, %d losses)" % [
			AutopilotScript.state_text(autopilot.get_state()), flight["elapsed"],
			", ".join(names), flight["detections"], flight["losses"]])
	var landed_off := Vector2(
		drone.global_position.x - helipad.global_position.x,
		drone.global_position.z - helipad.global_position.z
	).length()
	_check("it_touches_down_on_the_pad",
		landed_off < 3.5,
		"%.2f m from the pad centre, against half a 7.0 m pad radius" % landed_off)
	_check("the_approach_never_exceeded_the_drone_speed_ceiling",
		flight["max_speed"] <= drone.max_speed * drone.boost_multiplier + 0.01,
		"peak speed %.2f m/s against a ceiling of %.2f" % [
			flight["max_speed"], drone.max_speed * drone.boost_multiplier])
	_check("manual_control_is_returned_after_touchdown",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame
	_done("_a_whole_landing_from_approval_to_touchdown")


func _manual_input_does_nothing_during_a_landing() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	autopilot.select(1)

	# Full manual deflection, held, in the direction away from the pad.
	Input.action_press("move_back")
	Input.action_press("move_up")
	Input.action_press("boost")
	var heading_before := drone.global_rotation.y
	drone.apply_look(Vector2(400.0, 200.0))
	var yawed_by_mouse := absf(wrapf(drone.global_rotation.y - heading_before, -PI, PI))

	var flight := await _fly(autopilot, drone, rig, helipad, 40.0)
	Input.action_release("move_back")
	Input.action_release("move_up")
	Input.action_release("boost")

	_check("mouse_look_cannot_yaw_the_drone_mid_landing",
		yawed_by_mouse < 0.0001,
		"a 400 px mouse sweep yawed the body by %.5f rad" % yawed_by_mouse)
	_check("held_keys_do_not_stop_the_landing",
		autopilot.get_state() == AutopilotScript.State.LANDED,
		"ended in %s with move_back, move_up and boost held down" % [
			AutopilotScript.state_text(autopilot.get_state())])
	_check("held_boost_cannot_raise_the_speed_ceiling",
		flight["max_speed"] <= autopilot.approach_speed + 0.5,
		"peak speed %.2f m/s with boost held, against an approach speed of %.2f" % [
			flight["max_speed"], autopilot.approach_speed])

	scene.queue_free()
	await process_frame
	_done("_manual_input_does_nothing_during_a_landing")


## The player must be able to take the drone back at any moment, from either
## phase, and get a drone that is actually theirs to fly.
func _the_player_can_cancel_from_either_phase() -> void:
	for phase in [AutopilotScript.State.APPROACHING, AutopilotScript.State.DESCENDING]:
		var built := await _scene_with_autopilot()
		var scene: Node = built[0]
		var autopilot: Node = built[1]
		var drone: CharacterBody3D = built[2]
		var rig: Node3D = built[3]
		var helipad: Node3D = built[4]

		drone.global_transform = Transform3D(
			Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
		)
		rig.fpv_pitch_degrees = -32.0
		for _frame in range(4):
			await process_frame
		autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
		autopilot.select(1)

		# Fly until the phase under test is the live one.
		var step := 1.0 / float(Engine.physics_ticks_per_second)
		var waited := 0.0
		var since := 0.4
		while autopilot.get_state() != phase and waited < 40.0 and autopilot.is_running():
			since += step
			if since >= 0.4:
				since = 0.0
				var box := _live_box(rig, helipad)
				if box.size == Vector2i.ZERO:
					autopilot.report_detections([])
				else:
					autopilot.report_detections([_detection(box, 0.9)])
			await physics_frame
			waited += step

		var reached: bool = autopilot.get_state() == phase
		for _settle in range(20):
			await physics_frame
		var speed_before_cancel := drone.velocity.length()
		var cancelled: bool = autopilot.cancel()
		await physics_frame
		_check("cancel_during_%s_is_accepted" % AutopilotScript.state_text(phase),
			reached and cancelled
				and autopilot.get_state() == AutopilotScript.State.CANCELLED,
			"reached the phase = %s, cancel returned %s, state = %s" % [
				reached, cancelled, AutopilotScript.state_text(autopilot.get_state())])
		_check("cancel_during_%s_returns_manual_control" % AutopilotScript.state_text(phase),
			not drone.is_under_automatic_control(),
			"automatic = %s" % drone.is_under_automatic_control())
		_check("cancel_during_%s_had_a_moving_drone_to_stop" % AutopilotScript.state_text(phase),
			speed_before_cancel > 0.25,
			"autopilot was carrying %.3f m/s at the moment of cancel" % speed_before_cancel)
		# The player must not get back a drone still moving under a command
		# they never gave.
		_check("cancel_during_%s_hands_back_a_stationary_drone" % AutopilotScript.state_text(phase),
			drone.velocity.length() < 0.001,
			"speed under autopilot was %.3f m/s, speed handed back %.4f m/s" % [
				speed_before_cancel, drone.velocity.length()])

		# And the drone the player gets back is not still coasting.
		var position_at_cancel := drone.global_position
		for _frame in range(30):
			await physics_frame
		_check("a_cancelled_drone_does_not_drift_on",
			position_at_cancel.distance_to(drone.global_position) < 0.5,
			"drifted %.3f m over 30 frames after cancel from %s" % [
				position_at_cancel.distance_to(drone.global_position),
				AutopilotScript.state_text(phase)])

		scene.queue_free()
		await process_frame
	_done("_the_player_can_cancel_from_either_phase")


## Both abort rules, driven rather than reasoned about, plus the guarantee that
## an abort always hands the drone back.
func _a_landing_that_goes_wrong_is_abandoned_safely() -> void:
	# Detection lost during the approach.
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 60.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	autopilot.select(1)
	var reasons: Array[int] = []
	autopilot.aborted.connect(func(reason: int) -> void: reasons.append(reason))
	# Feed nothing at all: the watchdog should fire.
	var lost := await _fly(autopilot, drone, rig, helipad, 20.0, 0.4, false)
	_check("an_approach_with_no_detections_aborts",
		autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.DETECTION_LOST,
		"ended in %s (%s) after %.1f s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()), lost["elapsed"]])
	_check("the_abort_is_announced_once",
		reasons.size() == 1 and reasons[0] == AutopilotScript.Abort.DETECTION_LOST,
		"aborted fired %d time(s): %s" % [reasons.size(), str(reasons)])
	_check("an_aborted_landing_returns_manual_control",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())
	_check("the_watchdog_waits_about_as_long_as_configured",
		lost["elapsed"] >= autopilot.detection_timeout_seconds
			and lost["elapsed"] < autopilot.detection_timeout_seconds + 1.0,
		"aborted after %.2f s against a %.2f s timeout" % [
			lost["elapsed"], autopilot.detection_timeout_seconds])
	scene.queue_free()
	await process_frame

	# A target that jumps to a different object.
	var built2 := await _scene_with_autopilot()
	var scene2: Node = built2[0]
	var autopilot2: Node = built2[1]
	var drone2: CharacterBody3D = built2[2]
	var rig2: Node3D = built2[3]
	var helipad2: Node3D = built2[4]
	drone2.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig2.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot2.report_detections([_detection(_live_box(rig2, helipad2), 0.9)])
	autopilot2.select(1)
	for _frame in range(10):
		await physics_frame
	var camera2 := rig2.get_node("FpvViewport/FpvCamera") as Camera3D
	var estimator2: Node = built2[5]
	# Open ground 25 m beyond the pad, measured clear of every building.
	var elsewhere := helipad2.global_position + Vector3(0.0, 0.2, -25.0)
	var pixel := camera2.unproject_position(elsewhere)
	var corner := Rect2i(Vector2i(pixel.round()) - Vector2i(6, 6), Vector2i(12, 12))
	var probe = estimator2.estimate(corner)
	var jump_distance: float = (
		probe.position.distance_to(autopilot2.get_target()) if probe.usable else 0.0
	)
	# The precondition: this really is a jump, and a big one. Without this the
	# check could pass because nothing was detected at all.
	_check("the_jump_case_really_does_move_the_target_a_long_way",
		probe.usable and jump_distance > autopilot2.max_target_jump_metres,
		"a box at %s resolves %.1f m from the target, against a %.1f m limit" % [
			str(corner.position), jump_distance, autopilot2.max_target_jump_metres])
	var before_jump: int = autopilot2.get_state()
	autopilot2.report_detections([_detection(corner, 0.9)])
	await physics_frame
	_check("a_target_that_jumps_to_another_object_aborts",
		before_jump == AutopilotScript.State.APPROACHING
			and autopilot2.get_state() == AutopilotScript.State.ABORTED
			and autopilot2.get_abort_reason() == AutopilotScript.Abort.TARGET_JUMPED,
		"%s -> %s (%s)" % [
			AutopilotScript.state_text(before_jump),
			AutopilotScript.state_text(autopilot2.get_state()),
			AutopilotScript.abort_text(autopilot2.get_abort_reason())])
	_check("a_jumped_target_returns_manual_control",
		not drone2.is_under_automatic_control(),
		"automatic = %s" % drone2.is_under_automatic_control())
	scene2.queue_free()
	await process_frame
	_done("_a_landing_that_goes_wrong_is_abandoned_safely")


## The descent must ease off as the ground nears - that is what makes it a
## landing rather than a fall - and must never be faster low than high.
func _the_descent_slows_as_the_ground_nears() -> void:
	var autopilot := AutopilotScript.new()
	root.add_child(autopilot)
	await process_frame

	var previous := -1.0
	var monotonic := true
	var samples := PackedStringArray()
	for height in [0.0, 0.5, 1.0, 2.0, 4.0, 8.0, 12.0, 20.0, 60.0]:
		var speed: float = autopilot.descent_speed_at(height)
		if speed < previous - 0.0001:
			monotonic = false
		previous = speed
		samples.append("%.0fm=%.2f" % [height, speed])
	_check("the_descent_rate_never_increases_toward_the_ground",
		monotonic, "; ".join(samples))
	_check("the_last_metre_is_flown_at_the_slow_rate",
		is_equal_approx(autopilot.descent_speed_at(0.0), autopilot.min_descent_speed),
		"%.3f m/s at the pad against a configured minimum of %.3f" % [
			autopilot.descent_speed_at(0.0), autopilot.min_descent_speed])
	var probe_estimator := EstimatorScript.new()
	var tilt_limit: float = probe_estimator.max_surface_tilt_degrees
	probe_estimator.free()
	var reach_needed: float = autopilot.touchdown_height \
		+ autopilot.touchdown_radius * tan(deg_to_rad(tilt_limit))
	_check("the_ground_probe_reaches_past_the_touchdown_geometry",
		autopilot.ground_probe_distance > reach_needed,
		"probe reaches %.2f m against %.2f m needed (band %.2f + %.2f m out on a %.0f degree surface)" % [
			autopilot.ground_probe_distance, reach_needed,
			autopilot.touchdown_height, autopilot.touchdown_radius, tilt_limit])

	_check("the_touchdown_radius_sits_inside_the_descent_radius",
		autopilot.touchdown_radius < autopilot.descent_start_radius,
		"touchdown within %.2f m, descent begins at %.2f m" % [
			autopilot.touchdown_radius, autopilot.descent_start_radius])

	var demanded: float = autopilot.min_progress_metres / autopilot.progress_window_seconds
	_check("the_slowest_descent_still_outruns_its_own_watchdog",
		autopilot.min_descent_speed > demanded,
		"slowest descent %.3f m/s against a watchdog demanding %.3f m/s (%.1f m per %.1f s)" % [
			autopilot.min_descent_speed, demanded,
			autopilot.min_progress_metres, autopilot.progress_window_seconds])

	_check("the_per_step_target_bound_sits_inside_the_cumulative_one",
		autopilot.max_target_drift_metres >= autopilot.max_target_jump_metres,
		"a single step may move the target %.1f m, total drift is capped at %.1f m" % [
			autopilot.max_target_jump_metres, autopilot.max_target_drift_metres])

	_check("the_descent_rate_is_capped_however_high_the_drone_is",
		is_equal_approx(autopilot.descent_speed_at(9999.0), autopilot.max_descent_speed),
		"%.3f m/s at 9999 m against a configured maximum of %.3f" % [
			autopilot.descent_speed_at(9999.0), autopilot.max_descent_speed])

	autopilot.queue_free()
	await process_frame
	_done("_the_descent_slows_as_the_ground_nears")


func _landings_succeed_from_a_spread_of_starts() -> void:
	var starts := [
		[Vector3(0.0, 25.0, 40.0), -32.0],
		[Vector3(30.0, 18.0, 30.0), -28.0],
		[Vector3(-25.0, 30.0, 35.0), -38.0],
		[Vector3(0.0, 45.0, 55.0), -35.0],
		[Vector3(0.0, 16.0, -40.0), -24.0],
	]
	var landed := 0
	var outcomes := PackedStringArray()
	for start in starts:
		var built := await _scene_with_autopilot()
		var scene: Node = built[0]
		var autopilot: Node = built[1]
		var drone: CharacterBody3D = built[2]
		var rig: Node3D = built[3]
		var helipad: Node3D = built[4]
		var position: Vector3 = start[0]
		var flat := Vector3(-position.x, 0.0, -position.z).normalized()
		drone.global_transform = Transform3D(Basis.looking_at(flat, Vector3.UP), position)
		rig.fpv_pitch_degrees = start[1]
		for _frame in range(4):
			await process_frame
		autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
		var approved: bool = autopilot.select(1)
		var flight := await _fly(autopilot, drone, rig, helipad, 120.0)
		var off := Vector2(
			drone.global_position.x - helipad.global_position.x,
			drone.global_position.z - helipad.global_position.z
		).length()
		var ok: bool = (
			approved
			and autopilot.get_state() == AutopilotScript.State.LANDED
			and off < 3.5
		)
		if ok:
			landed += 1
		outcomes.append("%s -> %s at %.1f m in %.0fs" % [
			str(position), AutopilotScript.state_text(autopilot.get_state()),
			off, flight["elapsed"]])
		scene.queue_free()
		await process_frame

	_check("every_realistic_start_reaches_the_pad",
		landed == starts.size(),
		"%d of %d landed | %s" % [landed, starts.size(), " | ".join(outcomes)])
	_done("_landings_succeed_from_a_spread_of_starts")



## The shipped scene's own nodes, not test-built copies. A landing that only
## works when the test assembles it is not a feature the player has.
func _shipped_scene() -> Array:
	var scene := ShippedScene.instantiate()
	root.add_child(scene)
	for _frame in range(4):
		await process_frame
	return [
		scene,
		scene.get_node_or_null("AutoLandingController"),
		scene.get_node_or_null("HUD/AutoLandingHud"),
		scene.get_node_or_null("LandingTargetEstimator"),
		scene.get_node("Drone") as CharacterBody3D,
		scene.get_tree().get_first_node_in_group("fpv_rig") as Node3D,
		scene.get_node("Helipad") as Node3D,
	]


func _press(keycode: Key) -> void:
	var down := InputEventKey.new()
	down.physical_keycode = keycode
	down.keycode = keycode
	down.pressed = true
	root.push_input(down)
	await process_frame
	var up := InputEventKey.new()
	up.physical_keycode = keycode
	up.keycode = keycode
	up.pressed = false
	root.push_input(up)
	await process_frame


func _the_shipped_scene_wires_the_whole_feature() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var hud: Node = built[2]
	var estimator: Node = built[3]

	_check("the_scene_ships_an_autopilot", autopilot != null,
		"AutoLandingController = %s" % ("present" if autopilot != null else "MISSING"))
	_check("the_scene_ships_a_landing_hud", hud != null,
		"HUD/AutoLandingHud = %s" % ("present" if hud != null else "MISSING"))
	_check("the_scene_ships_a_target_estimator", estimator != null,
		"LandingTargetEstimator = %s" % ("present" if estimator != null else "MISSING"))
	if autopilot != null:
		# Resolved, not merely declared: a NodePath that points at nothing is
		# exactly the failure this is meant to catch.
		var wired_estimator: Node = autopilot.get_node_or_null(
			autopilot.get("estimator_path"))
		var wired_drone: Node = autopilot.get_node_or_null(autopilot.get("drone_path"))
		_check("the_shipped_autopilot_found_its_estimator_and_drone",
			wired_estimator == estimator and wired_drone == scene.get_node("Drone")
				and bool(wired_estimator.call("is_ready")),
			"estimator_path -> %s, drone_path -> %s" % [
				wired_estimator.name if wired_estimator != null else "NOTHING",
				wired_drone.name if wired_drone != null else "NOTHING"])
		_check("the_shipped_autopilot_is_subscribed_to_the_detector",
			autopilot.get("detection_client_path") != NodePath()
				and scene.get_node_or_null(
					NodePath("HUD/HelipadDetectionClient")) != null,
			"detection_client_path = %s" % str(autopilot.get("detection_client_path")))
	if estimator != null:
		_check("the_shipped_estimator_resolves_the_fpv_camera",
			bool(estimator.call("is_ready")),
			"is_ready = %s" % estimator.call("is_ready"))

	var body := built[4] as CharacterBody3D
	_check("the_drone_still_flies_in_floating_motion_mode",
		body.motion_mode == CharacterBody3D.MOTION_MODE_FLOATING,
		"motion_mode = %d (floating is %d); is_on_floor() cannot fire in this mode" % [
			body.motion_mode, CharacterBody3D.MOTION_MODE_FLOATING])

	scene.queue_free()
	await process_frame
	_done("_the_shipped_scene_wires_the_whole_feature")


## The prompt is the only thing standing between a detection and a moving
## drone, so it is checked against the same condition the autopilot selects on.
func _the_prompt_follows_the_detection() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var hud: Node = built[2]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var helipad: Node3D = built[6]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	_check("with_no_detection_the_hud_says_nothing",
		String(hud.call("current_line")).is_empty(),
		"line = \"%s\"" % hud.call("current_line"))

	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	_check("a_detection_raises_the_offer",
		String(hud.call("current_line")) == HudScript.PROMPT_PREFIX + "    [1]",
		"line = \"%s\"" % hud.call("current_line"))

	autopilot.report_detections([])
	await process_frame
	_check("losing_the_detection_withdraws_the_offer",
		String(hud.call("current_line")).is_empty() and not autopilot.can_select(),
		"line = \"%s\", can_select = %s" % [
			hud.call("current_line"), autopilot.can_select()])

	scene.queue_free()
	await process_frame
	_done("_the_prompt_follows_the_detection")


## Both keys, pressed for real. This is the check that would fail if the actions
## were unbound, the handler deleted, or the HUD wired to nothing.
func _the_two_keys_work_through_the_real_input_path() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var hud: Node = built[2]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var helipad: Node3D = built[6]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	# A number key with nothing detected must not start anything.
	await _press(KEY_1)
	_check("a_number_key_does_nothing_without_a_detection",
		autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control(),
		"state = %s" % AutopilotScript.state_text(autopilot.get_state()))

	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	await _press(KEY_1)
	_check("the_pads_own_number_starts_its_landing",
		autopilot.get_state() == AutopilotScript.State.APPROACHING
			and drone.is_under_automatic_control(),
		"state = %s, automatic = %s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			drone.is_under_automatic_control()])
	_check("the_running_landing_shows_its_status_and_the_cancel_key",
		String(hud.call("current_line")).begins_with(
			AutopilotScript.state_text(AutopilotScript.State.APPROACHING))
			and String(hud.call("current_line")).contains("[X]"),
		"line = \"%s\"" % hud.call("current_line"))

	await _press(KEY_X)
	_check("x_cancels_a_running_landing",
		autopilot.get_state() == AutopilotScript.State.CANCELLED
			and not drone.is_under_automatic_control(),
		"state = %s, automatic = %s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			drone.is_under_automatic_control()])

	scene.queue_free()
	await process_frame
	_done("_the_two_keys_work_through_the_real_input_path")


func _every_outcome_is_reported_on_the_hud() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var hud: Node = built[2]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var helipad: Node3D = built[6]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	var lines := {}
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	lines["offer"] = String(hud.call("current_line"))
	autopilot.select(1)
	await physics_frame
	await process_frame
	lines["approaching"] = String(hud.call("current_line"))
	# Descending and landed are reached by flying, not by forcing the state, so
	# the words come from the same path the player would see them on.
	var step_seconds := 1.0 / float(Engine.physics_ticks_per_second)
	var flown := 0.0
	var since_detection := 0.4
	while flown < 60.0 and autopilot.is_running():
		since_detection += step_seconds
		if since_detection >= 0.4:
			since_detection = 0.0
			var box := _live_box(rig, helipad)
			if box.size == Vector2i.ZERO:
				autopilot.report_detections([])
			else:
				autopilot.report_detections([_detection(box, 0.9)])
		await physics_frame
		flown += step_seconds
		if autopilot.get_state() == AutopilotScript.State.DESCENDING \
				and not lines.has("descending"):
			await process_frame
			lines["descending"] = String(hud.call("current_line"))
	await process_frame
	lines["landed"] = String(hud.call("current_line"))

	# The drone is on the pad now, where no landing is offered, so it goes back
	# up before the remaining outcomes are driven.
	autopilot.reset()
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(6):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	autopilot.select(1)
	await physics_frame
	autopilot.cancel()
	await process_frame
	lines["cancelled"] = String(hud.call("current_line"))

	autopilot.reset()
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	for _frame in range(6):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	autopilot.select(1)
	await physics_frame
	# Starve it of detections until the watchdog fires.
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var waited := 0.0
	while waited < 12.0 and autopilot.is_running():
		await physics_frame
		waited += step
	await process_frame
	lines["aborted"] = String(hud.call("current_line"))

	var spoken := PackedStringArray()
	var all_spoken := true
	for key in ["offer", "approaching", "descending", "landed", "cancelled", "aborted"]:
		if not lines.has(key):
			lines[key] = ""
		var line: String = lines[key]
		spoken.append("%s=\"%s\"" % [key, line])
		if line.is_empty():
			all_spoken = false
	_check("the_hud_says_something_at_every_stage", all_spoken, ", ".join(spoken))
	_check("the_hud_announces_the_descent_and_the_completed_landing",
		String(lines["descending"]).begins_with("Landing" + HudScript.CANCEL_HINT)
			and String(lines["landed"]) == "Landing complete",
		"descending = \"%s\", landed = \"%s\"" % [lines["descending"], lines["landed"]])
	_check("the_running_status_names_the_phase",
		String(lines["approaching"]).begins_with("Approaching"),
		"approaching line = \"%s\"" % lines["approaching"])
	_check("an_abort_tells_the_player_why",
		String(lines["aborted"]).contains("Target lost from view"),
		"aborted line = \"%s\"" % lines["aborted"])

	# The three states the task names must be exactly the words it names.
	_check("the_three_named_statuses_read_as_specified",
		AutopilotScript.state_text(AutopilotScript.State.APPROACHING) == "Approaching"
			and AutopilotScript.state_text(AutopilotScript.State.DESCENDING) == "Landing"
			and AutopilotScript.state_text(AutopilotScript.State.LANDED) == "Landing complete",
		"%s / %s / %s" % [
			AutopilotScript.state_text(AutopilotScript.State.APPROACHING),
			AutopilotScript.state_text(AutopilotScript.State.DESCENDING),
			AutopilotScript.state_text(AutopilotScript.State.LANDED)])
	var reasons := PackedStringArray()
	var all_explained := true
	for reason in [
		AutopilotScript.Abort.DETECTION_LOST, AutopilotScript.Abort.TARGET_JUMPED,
		AutopilotScript.Abort.NO_PROGRESS, AutopilotScript.Abort.TARGET_UNUSABLE,
		AutopilotScript.Abort.NO_DRONE,
	]:
		var text := AutopilotScript.abort_text(reason)
		reasons.append(text)
		if text.is_empty() or text.begins_with("Bilinmeyen"):
			all_explained = false
	_check("every_abort_reason_has_words", all_explained, ", ".join(reasons))

	scene.queue_free()
	await process_frame
	_done("_every_outcome_is_reported_on_the_hud")



func _the_autopilot_hears_the_detector_it_ships_with() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var helipad: Node3D = built[6]
	var client: Node = scene.get_node_or_null("HUD/HelipadDetectionClient")

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	_check("the_scene_has_a_detection_client_to_hear", client != null,
		"HUD/HelipadDetectionClient = %s" % ("present" if client != null else "MISSING"))
	if client == null:
		scene.queue_free()
		await process_frame
		_done("_the_autopilot_hears_the_detector_it_ships_with")
		return

	# Published by the client, not handed to the autopilot: this is the seam.
	client.detections_updated.emit([_detection(_live_box(rig, helipad), 0.82)])
	await process_frame
	_check("a_published_detection_reaches_the_autopilot",
		autopilot.has_live_target() and autopilot.can_select(),
		"live target = %s, can_select = %s" % [
			autopilot.has_live_target(), autopilot.can_select()])

	client.detections_updated.emit([])
	await process_frame
	_check("a_cleared_detection_reaches_the_autopilot",
		not autopilot.has_live_target(),
		"live target = %s" % autopilot.has_live_target())

	client.detections_updated.emit([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	client.detection_unreachable.emit("service down")
	await process_frame
	_check("an_unreachable_detector_reaches_the_autopilot",
		not autopilot.has_live_target(),
		"live target after unreachable = %s" % autopilot.has_live_target())

	scene.queue_free()
	await process_frame
	_done("_the_autopilot_hears_the_detector_it_ships_with")


func _an_approach_that_cannot_close_is_abandoned() -> void:
	for held_at in [3.5, 4.0, 6.0, 12.0]:
		var built := await _scene_with_autopilot()
		var scene: Node = built[0]
		var autopilot: Node = built[1]
		var drone: CharacterBody3D = built[2]
		var rig: Node3D = built[3]
		var helipad: Node3D = built[4]

		var pinned := Vector3(0.0, 20.0, helipad.global_position.z + held_at)
		drone.global_transform = Transform3D(
			Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), pinned
		)
		rig.fpv_pitch_degrees = -60.0
		for _frame in range(6):
			await process_frame
		autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
		var approved: bool = autopilot.select(1)
		var target_distance := Vector2(
			pinned.x - autopilot.get_target().x, pinned.z - autopilot.get_target().z
		).length()
		var closest_target := target_distance
		var farthest_target := target_distance
		var ever_descending := false
		var step := 1.0 / float(Engine.physics_ticks_per_second)
		var waited := 0.0
		var since := 0.4
		while waited < 20.0 and autopilot.is_running():
			drone.global_position = pinned
			drone.velocity = Vector3.ZERO
			since += step
			if since >= 0.4:
				since = 0.0
				var box := _live_box(rig, helipad)
				if box.size != Vector2i.ZERO:
					autopilot.report_detections([_detection(box, 0.9)])
			await physics_frame
			waited += step
			if autopilot.get_state() == AutopilotScript.State.DESCENDING:
				ever_descending = true
			var live := Vector2(
				pinned.x - autopilot.get_target().x, pinned.z - autopilot.get_target().z
			).length()
			closest_target = minf(closest_target, live)
			farthest_target = maxf(farthest_target, live)

		_check("an_approach_pinned_at_%.1f_m_is_abandoned" % held_at,
			approved
				and autopilot.get_state() == AutopilotScript.State.ABORTED
				and autopilot.get_abort_reason() == AutopilotScript.Abort.NO_PROGRESS,
			"target %.2f m away; ended %s (%s) after %.2f s" % [
				target_distance, AutopilotScript.state_text(autopilot.get_state()),
				AutopilotScript.abort_text(autopilot.get_abort_reason()), waited])
		if held_at <= 4.0:
			_check("the_pinned_case_at_%.1f_m_really_sits_in_the_old_dead_band" % held_at,
				closest_target > autopilot.descent_start_radius
					and farthest_target < autopilot.descent_start_radius
						+ autopilot.min_progress_metres
					and not ever_descending,
				"target stayed %.3f..%.3f m away, band is %.1f..%.1f m, ever descended = %s" % [
					closest_target, farthest_target, autopilot.descent_start_radius,
					autopilot.descent_start_radius + autopilot.min_progress_metres,
					ever_descending])
		_check("a_pinned_approach_gives_the_drone_back_%.1f_m" % held_at,
			not drone.is_under_automatic_control(),
			"automatic = %s" % drone.is_under_automatic_control())

		scene.queue_free()
		await process_frame
	_done("_an_approach_that_cannot_close_is_abandoned")


func _a_descent_that_stops_descending_is_abandoned() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	autopilot.select(1)

	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var waited := 0.0
	var since := 0.4
	# Fly the approach normally until the descent starts.
	while waited < 40.0 and autopilot.get_state() != AutopilotScript.State.DESCENDING \
			and autopilot.is_running():
		since += step
		if since >= 0.4:
			since = 0.0
			var box := _live_box(rig, helipad)
			if box.size == Vector2i.ZERO:
				autopilot.report_detections([])
			else:
				autopilot.report_detections([_detection(box, 0.9)])
		await physics_frame
		waited += step
	var reached_descent: bool = autopilot.get_state() == AutopilotScript.State.DESCENDING

	# Now snag it: held at a fixed altitude well above the pad.
	var stuck := drone.global_position
	var descending_for := 0.0
	while descending_for < 20.0 and autopilot.is_running():
		drone.global_position = stuck
		drone.velocity = Vector3.ZERO
		await physics_frame
		descending_for += step

	_check("a_descent_that_stops_descending_is_abandoned",
		reached_descent
			and autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.NO_PROGRESS,
		"reached descent = %s, ended %s (%s) after %.2f s of being stuck at %.1f m" % [
			reached_descent, AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()),
			descending_for, stuck.y - helipad.global_position.y])
	_check("a_snagged_descent_gives_the_drone_back",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame
	_done("_a_descent_that_stops_descending_is_abandoned")


func _a_target_that_is_not_below_the_drone_is_refused() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var straight_down := Rect2i(
		Vector2i(int(viewport.size.x / 2) - 8, int(viewport.size.y / 2) - 8),
		Vector2i(16, 16)
	)

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP),
		helipad.global_position + Vector3(0.0, 0.30, 0.0)
	)
	rig.fpv_pitch_degrees = -70.0
	for _frame in range(6):
		await process_frame
	autopilot.report_detections([_detection(straight_down, 0.9)])
	await process_frame

	var seen: bool = autopilot.has_live_target()
	var before := drone.global_position
	var approved: bool = autopilot.select(1)
	for _frame in range(20):
		await physics_frame
	await process_frame

	_check("a_pad_underfoot_is_still_detected",
		seen, "live target = %s" % seen)
	_check("a_pad_the_drone_is_already_on_is_not_offered",
		not autopilot.can_select() and not autopilot.is_number_landable(1),
		"can_select = %s, landable = %s, target %.2f m below a drone at %.2f m" % [
			autopilot.can_select(), autopilot.is_number_landable(1),
			drone.global_position.y - Vector3(autopilot.get_target()).y
				if autopilot.has_live_target() else NAN,
			drone.global_position.y])
	_check("selecting_it_changes_nothing",
		not approved and autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control()
			and before.distance_to(drone.global_position) < 0.5,
		"select returned %s, state = %s, automatic = %s, moved %.3f m" % [
			approved, AutopilotScript.state_text(autopilot.get_state()),
			drone.is_under_automatic_control(),
			before.distance_to(drone.global_position)])

	# The control: lift off and the very same pad becomes landable again, so the
	# checks above are about the geometry and not about a pad that never worked.
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP),
		helipad.global_position + Vector3(0.0, 18.0, 0.0)
	)
	for _frame in range(6):
		await process_frame
	autopilot.report_detections([_detection(straight_down, 0.9)])
	await process_frame
	_check("the_same_pad_is_offered_again_from_altitude",
		autopilot.can_select() and autopilot.is_number_landable(1),
		"can_select = %s at %.1f m up" % [
			autopilot.can_select(), drone.global_position.y])

	scene.queue_free()
	await process_frame
	_done("_a_target_that_is_not_below_the_drone_is_refused")


func _the_camera_is_locked_while_a_landing_runs() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	# The negative control: the keys really do aim the camera when nothing is
	# holding them, otherwise the lock below would prove nothing.
	Input.action_press("fpv_pitch_up")
	var free_before: float = rig.fpv_pitch_degrees
	for _frame in range(30):
		await process_frame
	var free_swept: float = absf(rig.fpv_pitch_degrees - free_before)
	Input.action_release("fpv_pitch_up")
	await process_frame
	_check("the_camera_keys_work_when_no_landing_is_running",
		free_swept > 1.0,
		"30 frames of the pitch key swept %.2f degrees" % free_swept)

	rig.fpv_pitch_degrees = -32.0
	for _frame in range(2):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	autopilot.select(1)
	await physics_frame

	Input.action_press("fpv_pitch_up")
	var locked_before: float = rig.fpv_pitch_degrees
	for _frame in range(30):
		await physics_frame
		await process_frame
	var locked_swept: float = absf(rig.fpv_pitch_degrees - locked_before)
	Input.action_release("fpv_pitch_up")
	await process_frame
	_check("the_camera_cannot_be_aimed_during_a_landing",
		locked_swept < 0.001,
		"30 frames of the pitch key swept %.4f degrees mid-landing" % locked_swept)

	autopilot.cancel()
	await process_frame
	Input.action_press("fpv_pitch_up")
	var after_before: float = rig.fpv_pitch_degrees
	for _frame in range(30):
		await process_frame
	var after_swept: float = absf(rig.fpv_pitch_degrees - after_before)
	Input.action_release("fpv_pitch_up")
	await process_frame
	_check("cancelling_gives_the_camera_back",
		after_swept > 1.0,
		"30 frames of the pitch key swept %.2f degrees after cancel" % after_swept)

	scene.queue_free()
	await process_frame
	_done("_the_camera_is_locked_while_a_landing_runs")


func _a_finished_landing_clears_itself_without_a_hud() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	# No HUD is involved here at all: this autopilot was built by the test.
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	autopilot.select(1)
	await physics_frame
	autopilot.cancel()
	await process_frame
	var terminal: bool = autopilot.get_state() == AutopilotScript.State.CANCELLED

	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var waited := 0.0
	while waited < autopilot.result_hold_seconds + 3.0 \
			and autopilot.get_state() != AutopilotScript.State.IDLE:
		await physics_frame
		waited += step
	await process_frame

	_check("a_terminal_state_clears_itself_with_no_hud_present",
		terminal and autopilot.get_state() == AutopilotScript.State.IDLE,
		"reached a terminal state = %s, back to %s after %.2f s (hold is %.1f s)" % [
			terminal, AutopilotScript.state_text(autopilot.get_state()),
			waited, autopilot.result_hold_seconds])
	_check("the_outcome_is_held_long_enough_to_be_read",
		waited >= autopilot.result_hold_seconds - 0.2,
		"cleared after %.2f s against a %.1f s hold" % [
			waited, autopilot.result_hold_seconds])

	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	_check("a_second_landing_can_be_offered_afterwards",
		autopilot.can_select(),
		"can_select = %s" % autopilot.can_select())

	scene.queue_free()
	await process_frame
	_done("_a_finished_landing_clears_itself_without_a_hud")


func _the_landing_keys_yield_to_the_settings_menu() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var hud: Node = built[2]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var helipad: Node3D = built[6]
	var menu: Node = scene.get_node_or_null("HUD/SettingsMenu")

	_check("the_hud_knows_where_the_settings_menu_is",
		menu != null and hud.get("settings_menu_path") != NodePath(),
		"settings_menu_path = %s" % str(hud.get("settings_menu_path")))
	if menu == null:
		scene.queue_free()
		await process_frame
		_done("_the_landing_keys_yield_to_the_settings_menu")
		return

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame

	menu.set_open(true)
	await process_frame
	await _press(KEY_1)
	_check("a_number_key_does_not_select_while_the_settings_menu_is_open",
		autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control(),
		"state = %s with the menu open" % AutopilotScript.state_text(autopilot.get_state()))

	# The control: with the menu closed the very same press must select, or the
	# check above would pass for a key that never worked at all.
	menu.set_open(false)
	await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	await _press(KEY_1)
	_check("the_number_key_selects_again_once_the_menu_is_closed",
		autopilot.get_state() == AutopilotScript.State.APPROACHING,
		"state = %s with the menu closed" % AutopilotScript.state_text(autopilot.get_state()))
	autopilot.cancel()

	scene.queue_free()
	await process_frame
	_done("_the_landing_keys_yield_to_the_settings_menu")


func _a_target_that_walks_away_in_small_steps_is_caught() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]

	var stub := StubEstimator.new()
	stub.name = "StubEstimator"
	scene.add_child(stub)
	autopilot.estimator_path = autopilot.get_path_to(stub)
	autopilot._estimator = stub
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 30.0, 0.0)
	)
	for _frame in range(4):
		await process_frame

	stub.next_position = Vector3(0.0, 0.2, 0.0)
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await process_frame
	var approved: bool = autopilot.select(1)

	# Each step is well under max_target_jump_metres, so the per-step rule can
	# never fire; only the cumulative bound can.
	var step_size: float = autopilot.max_target_jump_metres * 0.7
	var walked := 0
	var largest_step := 0.0
	var previous := stub.next_position
	while autopilot.is_running() and walked < 12:
		var next := previous + Vector3(step_size, 0.0, 0.0)
		largest_step = maxf(largest_step, previous.distance_to(next))
		previous = next
		stub.next_position = next
		autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
		walked += 1
		await physics_frame

	var drift: float = Vector3(0.0, 0.2, 0.0).distance_to(previous)
	_check("no_single_step_of_the_walk_was_large_enough_to_be_caught_alone",
		largest_step < autopilot.max_target_jump_metres,
		"largest single step %.2f m against a per-step limit of %.1f m" % [
			largest_step, autopilot.max_target_jump_metres])
	_check("a_target_that_walks_too_far_from_the_approved_point_is_caught",
		approved
			and autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.TARGET_JUMPED,
		"after %d steps the target had drifted %.1f m (limit %.1f m); ended %s (%s)" % [
			walked, drift, autopilot.max_target_drift_metres,
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason())])
	_check("a_walked_target_gives_the_drone_back",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame
	_done("_a_target_that_walks_away_in_small_steps_is_caught")


func _a_target_that_rises_into_the_touchdown_band_is_not_a_landing() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]

	var stub := StubEstimator.new()
	stub.name = "StubEstimator"
	scene.add_child(stub)
	autopilot.estimator_path = autopilot.get_path_to(stub)
	autopilot._estimator = stub
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 10.0, 6.0)
	)
	for _frame in range(4):
		await process_frame

	stub.next_position = Vector3(0.0, 0.2, 0.0)
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await process_frame
	var approved: bool = autopilot.select(1)

	# Raise the target to just under the drone, inside the touchdown band, in
	# steps small enough that neither movement rule fires.
	var raised := Vector3(0.0, drone.global_position.y - 0.30, 0.0)
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var target_height := 0.2
	while autopilot.is_running() and elapsed < 25.0:
		target_height = minf(target_height + 3.0, raised.y)
		stub.next_position = Vector3(0.0, target_height, 0.0)
		autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
		for _frame in range(12):
			await physics_frame
			elapsed += step
			if not autopilot.is_running():
				break

	var height_at_end: float = drone.global_position.y - Vector3(autopilot.get_target()).y
	_check("a_target_risen_into_the_touchdown_band_is_not_reported_as_a_landing",
		approved and autopilot.get_state() != AutopilotScript.State.LANDED,
		"ended %s (%s) with the target %.2f m below a drone at %.2f m" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()),
			height_at_end, drone.global_position.y])
	var total_drift: float = Vector3(0.0, 0.2, 0.0).distance_to(
		Vector3(autopilot.get_target()))
	_check("it_is_called_what_it_is",
		autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.TARGET_UNUSABLE,
		"reason = %s after %.1f m of drift (the cumulative limit is %.1f m, so it was not that rule)" % [
			AutopilotScript.abort_text(autopilot.get_abort_reason()),
			total_drift, autopilot.max_target_drift_metres])
	_check("a_risen_target_gives_the_drone_back",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame
	_done("_a_target_that_rises_into_the_touchdown_band_is_not_a_landing")


func _touchdown_requires_being_over_the_target() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	autopilot.select(1)

	# Fly the real approach until the descent starts and the target is latched.
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var waited := 0.0
	var since := 0.4
	while waited < 40.0 and autopilot.get_state() != AutopilotScript.State.DESCENDING \
			and autopilot.is_running():
		since += step
		if since >= 0.4:
			since = 0.0
			var box := _live_box(rig, helipad)
			if box.size == Vector2i.ZERO:
				autopilot.report_detections([])
			else:
				autopilot.report_detections([_detection(box, 0.9)])
		await physics_frame
		waited += step
	var reached_descent: bool = autopilot.get_state() == AutopilotScript.State.DESCENDING
	var target: Vector3 = autopilot.get_target()

	# Put the drone at touchdown height but out beyond touchdown_radius, which
	# is exactly the roof-edge geometry, and hold it there.
	var offset: float = autopilot.touchdown_radius + 0.8
	var hanging := Vector3(
		target.x + offset, target.y + autopilot.touchdown_height * 0.5, target.z
	)
	var held := 0.0
	var landed_while_hanging := false
	while held < 12.0 and autopilot.is_running():
		drone.global_position = hanging
		drone.velocity = Vector3.ZERO
		await physics_frame
		held += step
		if autopilot.get_state() == AutopilotScript.State.LANDED:
			landed_while_hanging = true
			break

	_check("the_descent_was_actually_reached_before_this_case",
		reached_descent, "state on entering the case = %s" % [
			AutopilotScript.state_text(AutopilotScript.State.DESCENDING)
				if reached_descent else "not descending"])
	_check("being_low_but_not_over_the_target_is_not_a_landing",
		not landed_while_hanging,
		"held %.2f m above the target and %.2f m out (radius %.2f m); state = %s" % [
			hanging.y - target.y, offset, autopilot.touchdown_radius,
			AutopilotScript.state_text(autopilot.get_state())])
	_check("a_landing_that_cannot_get_over_the_pad_is_abandoned",
		autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.NO_PROGRESS,
		"ended %s (%s) after %.2f s of hanging" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()), held])
	_check("a_drone_that_never_landed_is_given_back",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame
	_done("_touchdown_requires_being_over_the_target")


func _an_offer_expires_when_the_detector_goes_quiet() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame

	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	_check("a_fresh_detection_is_offered", autopilot.can_select(),
		"can_select = %s" % autopilot.can_select())

	var refreshed_frames := 0
	var stayed_offered := true
	while refreshed_frames < 600:
		if refreshed_frames % 10 == 0:
			autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
		await process_frame
		refreshed_frames += 1
		if not autopilot.can_select():
			stayed_offered = false
			break
	_check("a_refreshed_detection_keeps_the_offer_up",
		stayed_offered,
		"still offered after %d frames of refreshes every 10" % refreshed_frames)

	# Now the detector simply stops, with no signal of any kind - which is what
	# hiding the FPV panel does.
	var quiet_frames := 0
	while quiet_frames < 900 and autopilot.can_select():
		await process_frame
		quiet_frames += 1
	_check("the_offer_expires_when_the_detector_stops_saying_anything",
		not autopilot.can_select() and not autopilot.has_live_target(),
		"withdrawn after %d silent frames (cap 900)" % quiet_frames)
	_check("the_offer_is_not_withdrawn_the_instant_a_frame_passes",
		quiet_frames > 10,
		"withdrawn after %d silent frames" % quiet_frames)

	var before := drone.global_position
	var approved: bool = autopilot.select(1)
	for _frame in range(20):
		await physics_frame
	_check("a_stale_target_cannot_be_approved",
		not approved and autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control()
			and before.distance_to(drone.global_position) < 0.5,
		"select returned %s, state = %s, moved %.3f m" % [
			approved, AutopilotScript.state_text(autopilot.get_state()),
			before.distance_to(drone.global_position)])

	scene.queue_free()
	await process_frame
	_done("_an_offer_expires_when_the_detector_goes_quiet")


## Finds a raised surface and its +x edge by asking the physics world, and
## returns {"roof_y": float, "edge_x": float, "centre": Vector3}.
func _roof_edge(scene: Node, drone: CharacterBody3D, path: String) -> Dictionary:
	var building := scene.get_node(path) as Node3D
	var space := drone.get_world_3d().direct_space_state
	var centre := building.global_position
	var roof_y := -INF
	var down := PhysicsRayQueryParameters3D.create(
		Vector3(centre.x, centre.y + 60.0, centre.z), Vector3(centre.x, -5.0, centre.z)
	)
	var hit := space.intersect_ray(down)
	if hit.has("position"):
		roof_y = Vector3(hit["position"]).y
	var edge_x := centre.x
	for index in range(200):
		var x := centre.x + float(index) * 0.1
		var probe := PhysicsRayQueryParameters3D.create(
			Vector3(x, roof_y + 5.0, centre.z), Vector3(x, roof_y - 1.0, centre.z)
		)
		if not space.intersect_ray(probe).has("position"):
			edge_x = x
			break
	return {"roof_y": roof_y, "edge_x": edge_x, "centre": centre}


func _a_landing_over_open_air_is_not_a_landing() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]

	var stub := StubEstimator.new()
	stub.name = "StubEstimator"
	scene.add_child(stub)
	autopilot.estimator_path = autopilot.get_path_to(stub)
	autopilot._estimator = stub
	await process_frame

	var space := drone.get_world_3d().direct_space_state
	var roof := await _roof_edge(scene, drone, "Buildings/Building7")
	var roof_y: float = roof["roof_y"]
	var edge_x: float = roof["edge_x"]
	var centre: Vector3 = roof["centre"]
	_check("the_roof_and_its_edge_were_found",
		roof_y > 0.0 and edge_x > centre.x,
		"roof at y=%.2f, +x edge at x=%.2f (building centre x=%.2f)" % [
			roof_y, edge_x, centre.x])

	# Latch a target just inside the roof edge, approved from well above it.
	var target := Vector3(edge_x - 0.3, roof_y, centre.z)
	stub.next_position = target
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP),
		Vector3(target.x, roof_y + 12.0, target.z)
	)
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await process_frame
	var approved: bool = autopilot.select(1)

	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var waited := 0.0
	while waited < 30.0 and autopilot.get_state() != AutopilotScript.State.DESCENDING \
			and autopilot.is_running():
		autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
		await physics_frame
		waited += step
	var reached_descent: bool = autopilot.get_state() == AutopilotScript.State.DESCENDING

	# Now put the drone just beyond the edge: within touchdown_radius of the
	# target and inside the touchdown band, but over nothing at all.
	var hanging := Vector3(edge_x + 0.5, roof_y + 0.30, centre.z)
	var separation := Vector2(hanging.x - target.x, hanging.z - target.z).length()
	var held := 0.0
	var landed_over_air := false
	while held < 10.0 and autopilot.is_running():
		drone.global_position = hanging
		drone.velocity = Vector3.ZERO
		await physics_frame
		held += step
		if autopilot.get_state() == AutopilotScript.State.LANDED:
			landed_over_air = true
			break

	# The case only means something if it really is inside both old bounds.
	var below := INF
	var down := PhysicsRayQueryParameters3D.create(hanging, hanging + Vector3.DOWN * 200.0)
	var ground := space.intersect_ray(down)
	if ground.has("position"):
		below = hanging.y - Vector3(ground["position"]).y
	_check("the_open_air_case_really_satisfies_the_old_touchdown_test",
		approved and reached_descent
			and separation <= autopilot.touchdown_radius
			and hanging.y - target.y <= autopilot.touchdown_height,
		"%.2f m from the target (radius %.2f), %.2f m above it (band %.2f)" % [
			separation, autopilot.touchdown_radius,
			hanging.y - target.y, autopilot.touchdown_height])
	_check("there_really_is_open_air_under_the_drone",
		below > autopilot.ground_probe_distance,
		"nearest ground %.2f m below, probe reaches %.2f m" % [
			below, autopilot.ground_probe_distance])
	_check("hanging_over_open_air_is_never_reported_as_a_landing",
		not landed_over_air,
		"state = %s after %.2f s over %.2f m of open air" % [
			AutopilotScript.state_text(autopilot.get_state()), held, below])

	scene.queue_free()
	await process_frame
	_done("_a_landing_over_open_air_is_not_a_landing")


func _a_landing_that_arrives_low_creeps_in_rather_than_sinking() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]

	var stub := StubEstimator.new()
	stub.name = "StubEstimator"
	scene.add_child(stub)
	autopilot.estimator_path = autopilot.get_path_to(stub)
	autopilot._estimator = stub
	await process_frame

	var roof := await _roof_edge(scene, drone, "Buildings/Building7")
	var roof_y: float = roof["roof_y"]
	var edge_x: float = roof["edge_x"]
	var centre: Vector3 = roof["centre"]

	var target := Vector3(edge_x - 0.3, roof_y, centre.z)
	stub.next_position = target
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP),
		Vector3(target.x, roof_y + 12.0, target.z)
	)
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await process_frame
	autopilot.select(1)

	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var waited := 0.0
	while waited < 30.0 and autopilot.get_state() != AutopilotScript.State.DESCENDING \
			and autopilot.is_running():
		autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
		await physics_frame
		waited += step
	var reached_descent: bool = autopilot.get_state() == AutopilotScript.State.DESCENDING

	drone.global_position = Vector3(edge_x + 0.5, roof_y + 0.30, centre.z)
	drone.velocity = Vector3.ZERO
	var lowest := INF
	var flown := 0.0
	while flown < 2.5 and autopilot.is_running():
		await physics_frame
		flown += step
		lowest = minf(lowest, drone.global_position.y)

	_check("the_ledge_case_reached_the_descent",
		reached_descent, "state was %s" % AutopilotScript.state_text(autopilot.get_state()))
	_check("arriving_low_over_a_ledge_holds_altitude_instead_of_sinking",
		lowest > target.y + autopilot.touchdown_height * 0.4,
		"lowest y was %.3f over %.2f s, against a target at %.2f and a band of %.2f" % [
			lowest, flown, target.y, autopilot.touchdown_height])
	_check("holding_altitude_is_what_turns_the_ledge_case_into_a_landing",
		autopilot.get_state() == AutopilotScript.State.LANDED
			and autopilot.get_abort_reason() != AutopilotScript.Abort.TARGET_UNUSABLE,
		"ended %s (%s) at %.2f m from the target" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()),
			Vector2(drone.global_position.x - target.x,
				drone.global_position.z - target.z).length()])

	scene.queue_free()
	await process_frame
	_done("_a_landing_that_arrives_low_creeps_in_rather_than_sinking")




func _the_offer_age_allows_for_the_detectors_real_cadence() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var client: Node = scene.get_node_or_null("HUD/HelipadDetectionClient")
	if client == null:
		_check("the_scene_has_a_detection_client_to_read", false, "MISSING")
		scene.queue_free()
		await process_frame
		_done("_the_offer_age_allows_for_the_detectors_real_cadence")
		return

	# Driven across the interval range the settings menu actually offers, not
	# just the shipped default.
	var worst_margin := INF
	var rows := PackedStringArray()
	var original_timeout: float = client.request_timeout_seconds
	for pair in [[0.05, 0.1], [0.05, 30.0], [0.3, 1.5], [1.0, 1.5], [5.0, 0.1], [5.0, 30.0]]:
		var interval: float = pair[0]
		client.poll_interval_seconds = interval
		client.request_timeout_seconds = pair[1]
		await process_frame
		var timeout: float = client.request_timeout_seconds
		# The longest legitimate gap: one dropped tick plus a request that runs
		# to the very edge of its own timeout.
		var worst_gap: float = interval + timeout
		var allowed: float = autopilot.get_live_target_max_age()
		worst_margin = minf(worst_margin, allowed - worst_gap)
		rows.append("poll %.2f timeout %.1f -> allows %.2f s vs a %.2f s worst gap" % [
			interval, timeout, allowed, worst_gap])
	client.request_timeout_seconds = original_timeout
	await process_frame
	client.poll_interval_seconds = 1.0
	await process_frame
	var floor_seconds: float = autopilot.live_target_max_age_seconds
	var allowed_now: float = autopilot.get_live_target_max_age()
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await process_frame
	var aged := 0.0
	var frames := 0
	while autopilot.has_live_target() and frames < 3000:
		await process_frame
		aged += autopilot.get_process_delta_time()
		frames += 1
	_check("the_offer_really_outlives_the_flat_floor_when_polling_is_slow",
		aged > floor_seconds * 1.25 and frames < 3000,
		"target survived %.2f s at a 1.0 s poll; floor is %.2f s, cadence-aware age is %.2f s" % [
			aged, floor_seconds, allowed_now])

	_check("the_offer_outlives_the_slowest_honest_detection_gap",
		worst_margin > 0.0,
		"tightest margin %.2f s | %s" % [worst_margin, "; ".join(rows)])

	scene.queue_free()
	await process_frame
	_done("_the_offer_age_allows_for_the_detectors_real_cadence")


func _one_oversized_step_is_caught_even_within_the_cumulative_bound() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]

	var stub := StubEstimator.new()
	stub.name = "StubEstimator"
	scene.add_child(stub)
	autopilot.estimator_path = autopilot.get_path_to(stub)
	autopilot._estimator = stub
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 0.0)
	)
	for _frame in range(4):
		await process_frame

	var approved_at := Vector3(0.0, 0.2, 0.0)
	stub.next_position = approved_at
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await process_frame
	var approved: bool = autopilot.select(1)
	await physics_frame

	# One step larger than the per-step bound allows, but landing well inside
	# the cumulative bound measured from the approved point.
	var step_size: float = autopilot.max_target_jump_metres + 1.0
	var within_cumulative: bool = step_size < autopilot.max_target_drift_metres
	stub.next_position = approved_at + Vector3(step_size, 0.0, 0.0)
	autopilot.report_detections([_detection(Rect2i(150, 80, 20, 20), 0.9)])
	await physics_frame
	await process_frame

	_check("the_oversized_step_stays_inside_the_cumulative_bound",
		within_cumulative,
		"one step of %.1f m against a per-step bound of %.1f m and a cumulative bound of %.1f m" % [
			step_size, autopilot.max_target_jump_metres, autopilot.max_target_drift_metres])
	_check("a_single_oversized_step_is_caught_by_the_per_step_rule",
		approved and autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.TARGET_JUMPED,
		"ended %s (%s)" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason())])
	_check("an_oversized_step_gives_the_drone_back",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())

	scene.queue_free()
	await process_frame
	_done("_one_oversized_step_is_caught_even_within_the_cumulative_bound")


func _the_ground_probe_is_never_satisfied_by_the_drone_itself() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]

	var sampler := ProbeSampler.new()
	sampler.name = "ProbeSampler"
	sampler.autopilot = autopilot
	scene.add_child(sampler)
	await process_frame

	# Open air well clear of every collider in the scene, climbing each frame so
	# the collider the physics server holds is always a frame behind.
	var start := Vector3(200.0, 60.0, 200.0)
	drone.global_position = start
	drone.velocity = Vector3.ZERO
	await physics_frame
	sampler.answers.clear()
	for index in range(12):
		drone.global_position = start + Vector3(0.0, 0.30 * float(index + 1), 0.0)
		await physics_frame
	await process_frame

	var said_ground := 0
	for answer in sampler.answers:
		if answer:
			said_ground += 1
	var below := INF
	var space := drone.get_world_3d().direct_space_state
	var down := PhysicsRayQueryParameters3D.create(
		drone.global_position, drone.global_position + Vector3.DOWN * 500.0
	)
	var ground := space.intersect_ray(down)
	if ground.has("position"):
		below = drone.global_position.y - Vector3(ground["position"]).y

	_check("the_probe_case_really_is_over_open_air",
		below > autopilot.ground_probe_distance and sampler.answers.size() >= 10,
		"nearest ground %.1f m below, probe reaches %.2f m, %d samples taken" % [
			below, autopilot.ground_probe_distance, sampler.answers.size()])
	_check("the_ground_probe_never_answers_yes_over_open_air",
		said_ground == 0,
		"probe said ground was there on %d of %d frames while %.1f m above anything" % [
			said_ground, sampler.answers.size(), below])

	scene.queue_free()
	await process_frame
	_done("_the_ground_probe_is_never_satisfied_by_the_drone_itself")


func _detection(
	box: Rect2i, confidence: float, number: int = 1, track_id: int = -1
) -> Object:
	return preload("res://scripts/helipad_detection_client.gd").TrackedDetection.new(
		box, confidence, number, number if track_id < 0 else track_id
	)

func _the_number_pressed_is_the_pad_flown_to() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var near: Node3D = built[4]
	var far := scene.get_node("HelipadRoofLow") as Node3D

	# High and back enough to see the ground pad at the origin and the roof pad
	# on Building8 at (-42, 12, -42) in the same shot.
	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(-1.0, -0.55, -1.0).normalized(), Vector3.UP),
		Vector3(22.0, 52.0, 22.0)
	)
	rig.fpv_pitch_degrees = -30.0
	for _frame in range(6):
		await process_frame

	var near_box := _live_box(rig, near)
	var far_box := _live_box(rig, far)
	if near_box.size.x <= 0 or far_box.size.x <= 0:
		_check("two_pads_are_visible_from_this_pose", false,
			"near %s far %s - the pose no longer shows both, so this case cannot run"
			% [str(near_box), str(far_box)])
		scene.queue_free()
		await process_frame
		_done("_the_number_pressed_is_the_pad_flown_to")
		return

	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	_check("both_pads_are_on_offer",
		autopilot.get_selectable_numbers() == [1, 2],
		"selectable = %s" % str(autopilot.get_selectable_numbers()))

	_check("selecting_2_directly_selects_pad_2", autopilot.select(2),
		"select(2) -> selected %d" % autopilot.get_selected_number())
	_check("the_autopilot_records_which_pad_was_chosen",
		autopilot.get_selected_number() == 2,
		"selected = %d" % autopilot.get_selected_number())

	var target: Vector3 = autopilot.get_target()
	var to_far := target.distance_to(far.global_position)
	var to_near := target.distance_to(near.global_position)
	_check("the_target_is_the_pad_whose_number_was_pressed",
		to_far < to_near and to_far <= 3.5,
		"target %s is %.2f m from pad 2 and %.2f m from pad 1" % [
			str(target), to_far, to_near])

	autopilot.cancel()
	autopilot.reset()
	await process_frame
	_check("the_selection_does_not_outlive_its_landing",
		autopilot.get_selected_number() == 0,
		"selected = %d after the landing ended" % autopilot.get_selected_number())

	scene.queue_free()
	await process_frame
	_done("_the_number_pressed_is_the_pad_flown_to")


## The other pads keep being tracked throughout - their numbers and boxes stay
## live on screen - but nothing they report may reach the running landing.
func _the_pads_not_chosen_are_tracked_and_never_flown_to() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var near: Node3D = built[4]
	var far := scene.get_node("HelipadRoofLow") as Node3D

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(-1.0, -0.55, -1.0).normalized(), Vector3.UP),
		Vector3(22.0, 52.0, 22.0)
	)
	rig.fpv_pitch_degrees = -30.0
	for _frame in range(6):
		await process_frame
	var near_box := _live_box(rig, near)
	var far_box := _live_box(rig, far)
	if near_box.size.x <= 0 or far_box.size.x <= 0:
		# Reported rather than returned quietly: a case that skips itself and
		# says nothing is indistinguishable from one that passed.
		_check("two_pads_are_visible_for_the_unchosen_pad_case", false,
			"near %s far %s - the pose no longer shows both" % [str(near_box), str(far_box)])
		scene.queue_free()
		await process_frame
		_done("_the_pads_not_chosen_are_tracked_and_never_flown_to")
		return

	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	autopilot.select(1)
	var chosen: Vector3 = autopilot.get_target()

	# Keep reporting BOTH for a while. Pad 2 is metres away from pad 1, so if
	# anything let an unchosen pad refine the target it would move a long way.
	for _frame in range(30):
		var a := _live_box(rig, near)
		var b := _live_box(rig, far)
		var items: Array = []
		if a.size.x > 0:
			items.append(_detection(a, 0.9, 1))
		if b.size.x > 0:
			items.append(_detection(b, 0.8, 2))
		autopilot.report_detections(items)
		await process_frame
		if not autopilot.is_running():
			break

	_check("the_landing_is_still_running_with_the_other_pad_in_view",
		autopilot.is_running(),
		"state = %s, abort = %s - the other pad interfered with the landing" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason())])
	var drifted: float = autopilot.get_target().distance_to(chosen)
	_check("the_unchosen_pad_never_moves_the_target",
		drifted <= 3.0,
		"target moved %.2f m while the other pad was reported every frame" % drifted)
	_check("the_landing_is_still_the_one_that_was_chosen",
		autopilot.get_selected_number() == 1,
		"selected = %d" % autopilot.get_selected_number())
	_check("the_other_pad_is_still_being_tracked",
		autopilot.has_live_target(),
		"tracked = %s (this case is only meaningful while something is)"
			% autopilot.has_live_target())

	scene.queue_free()
	await process_frame
	_done("_the_pads_not_chosen_are_tracked_and_never_flown_to")


## A key for a pad that is not currently offered must do nothing at all, rather
## than flying at where that pad used to be.
func _a_number_that_is_not_on_offer_starts_nothing() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(4):
		await process_frame
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9, 1)])
	await process_frame

	_check("a_number_nobody_is_offering_is_refused",
		not autopilot.select(4),
		"select(4) with only pad 1 in frame -> state %s" % AutopilotScript.state_text(autopilot.get_state()))
	_check("refusing_leaves_the_autopilot_idle",
		autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control(),
		"state = %s" % AutopilotScript.state_text(autopilot.get_state()))

	# The pad leaves frame, and its own number stops working with it.
	autopilot.report_detections([])
	await process_frame
	_check("a_number_whose_pad_just_left_frame_is_refused",
		not autopilot.select(1),
		"select(1) with the pad no longer reported -> state %s" % AutopilotScript.state_text(autopilot.get_state()))
	_check("the_control_that_the_same_number_did_work_a_moment_ago",
		autopilot.get_state() == AutopilotScript.State.IDLE,
		"state = %s" % AutopilotScript.state_text(autopilot.get_state()))

	scene.queue_free()
	await process_frame
	_done("_a_number_that_is_not_on_offer_starts_nothing")


func _another_pad_in_frame_cannot_keep_a_lost_landing_alive() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var near: Node3D = built[4]
	var far := scene.get_node("HelipadRoofLow") as Node3D

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(-1.0, -0.55, -1.0).normalized(), Vector3.UP),
		Vector3(22.0, 52.0, 22.0)
	)
	rig.fpv_pitch_degrees = -30.0
	for _frame in range(6):
		await process_frame
	var near_box := _live_box(rig, near)
	var far_box := _live_box(rig, far)
	if near_box.size.x <= 0 or far_box.size.x <= 0:
		_check("two_pads_are_visible_for_the_watchdog_case", false,
			"near %s far %s - the pose no longer shows both" % [str(near_box), str(far_box)])
		scene.queue_free()
		await process_frame
		_done("_another_pad_in_frame_cannot_keep_a_lost_landing_alive")
		return

	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	_check("the_landing_started_for_this_case", autopilot.select(1), "selected %d" % autopilot.get_selected_number())

	# Pad 1 is never reported again; pad 2 is reported every single frame.
	var elapsed := 0.0
	var frames := 0
	while autopilot.is_running() and frames < 900:
		var b := _live_box(rig, far)
		autopilot.report_detections([_detection(b, 0.8, 2)] if b.size.x > 0 else [])
		await process_frame
		elapsed += autopilot.get_process_delta_time()
		frames += 1

	_check("the_landing_aborts_although_another_pad_is_in_view",
		autopilot.get_state() == AutopilotScript.State.ABORTED,
		"state = %s after %.1f s with pad 2 reported throughout" % [
			AutopilotScript.state_text(autopilot.get_state()), elapsed])
	_check("it_aborts_for_the_lost_detection_not_something_else",
		autopilot.get_abort_reason() == AutopilotScript.Abort.DETECTION_LOST,
		"reason = %s" % AutopilotScript.abort_text(autopilot.get_abort_reason()))
	_check("control_comes_back_to_the_player",
		not drone.is_under_automatic_control(),
		"automatic control after the abort: %s" % str(drone.is_under_automatic_control()))

	scene.queue_free()
	await process_frame
	_done("_another_pad_in_frame_cannot_keep_a_lost_landing_alive")

func _a_pad_that_inherits_the_chosen_number_is_still_not_the_chosen_pad() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(6):
		await process_frame

	var chosen_box := _live_box(rig, helipad)
	autopilot.report_detections([_detection(chosen_box, 0.9, 1, 11)])
	await process_frame
	_check("the_landing_started_for_the_recycled_number_case",
		autopilot.select(1), "selected %d" % autopilot.get_selected_number())
	var chosen_target: Vector3 = autopilot.get_target()

	var impostor := Rect2i(
		chosen_box.position + Vector2i(int(chosen_box.size.x * 0.6), 0), chosen_box.size
	)
	var elapsed := 0.0
	var frames := 0
	while autopilot.is_running() and frames < 900:
		autopilot.report_detections([_detection(impostor, 0.85, 1, 22)])
		await process_frame
		elapsed += autopilot.get_process_delta_time()
		frames += 1

	var drifted: float = autopilot.get_target().distance_to(chosen_target)
	_check("an_inherited_number_never_moves_the_target",
		drifted <= 0.5,
		"target moved %.2f m onto a pad reported under the chosen number" % drifted)
	_check("an_inherited_number_cannot_keep_the_landing_alive",
		autopilot.get_state() == AutopilotScript.State.ABORTED,
		"state = %s after %.1f s of a different pad reported as number 1" % [
			AutopilotScript.state_text(autopilot.get_state()), elapsed])
	_check("it_aborts_because_its_own_pad_was_lost",
		autopilot.get_abort_reason() == AutopilotScript.Abort.DETECTION_LOST,
		"reason = %s" % AutopilotScript.abort_text(autopilot.get_abort_reason()))

	scene.queue_free()
	await process_frame
	_done("_a_pad_that_inherits_the_chosen_number_is_still_not_the_chosen_pad")

func _a_second_number_cannot_hijack_a_running_landing() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var near: Node3D = built[4]
	var far := scene.get_node("HelipadRoofLow") as Node3D

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(-1.0, -0.55, -1.0).normalized(), Vector3.UP),
		Vector3(22.0, 52.0, 22.0)
	)
	rig.fpv_pitch_degrees = -30.0
	for _frame in range(6):
		await process_frame
	var near_box := _live_box(rig, near)
	var far_box := _live_box(rig, far)
	if near_box.size.x <= 0 or far_box.size.x <= 0:
		_check("two_pads_are_visible_for_the_hijack_case", false,
			"near %s far %s" % [str(near_box), str(far_box)])
		scene.queue_free()
		await process_frame
		_done("_a_second_number_cannot_hijack_a_running_landing")
		return

	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	_check("the_first_landing_started", autopilot.select(1), "selected %d" % autopilot.get_selected_number())
	var first_target: Vector3 = autopilot.get_target()

	# Both pads keep being reported, so pad 2 is genuinely still on offer as far
	# as the detector is concerned - only the autopilot's own state may refuse.
	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	_check("a_second_number_is_refused_while_a_landing_runs",
		not autopilot.select(2), "select(2) mid-landing -> selected %d" % autopilot.get_selected_number())
	_check("the_running_landing_keeps_its_own_pad",
		autopilot.get_selected_number() == 1
			and autopilot.get_target().distance_to(first_target) <= 0.5,
		"selected = %d, target moved %.2f m" % [
			autopilot.get_selected_number(),
			autopilot.get_target().distance_to(first_target)])
	_check("nothing_is_on_offer_while_a_landing_runs",
		autopilot.get_selectable_numbers().is_empty(),
		"selectable = %s" % str(autopilot.get_selectable_numbers()))

	autopilot.cancel()
	scene.queue_free()
	await process_frame
	_done("_a_second_number_cannot_hijack_a_running_landing")


func _a_pad_with_no_number_is_not_offered_and_not_selectable() -> void:
	var built := await _scene_with_autopilot()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[2]
	var rig: Node3D = built[3]
	var helipad: Node3D = built[4]

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(6):
		await process_frame
	var box := _live_box(rig, helipad)

	autopilot.report_detections([_detection(box, 0.9, 0, 0)])
	await process_frame
	_check("an_unnumbered_pad_is_not_on_offer",
		autopilot.get_selectable_numbers().is_empty(),
		"selectable = %s" % str(autopilot.get_selectable_numbers()))
	_check("an_unnumbered_pad_cannot_be_selected",
		not autopilot.select(0) and autopilot.get_state() == AutopilotScript.State.IDLE,
		"state = %s" % AutopilotScript.state_text(autopilot.get_state()))

	# The control: the identical pad WITH a number is offered, so the check
	# above cannot pass merely because the pad was never visible.
	autopilot.report_detections([_detection(box, 0.9, 1)])
	await process_frame
	_check("the_control_that_the_same_pad_with_a_number_is_offered",
		autopilot.get_selectable_numbers() == [1],
		"selectable = %s" % str(autopilot.get_selectable_numbers()))

	scene.queue_free()
	await process_frame
	_done("_a_pad_with_no_number_is_not_offered_and_not_selectable")

func _a_landing_completes_on_a_roof_pad_at_every_height() -> void:
	var roofs := [
		["HelipadRoofLow", Vector3(-42.0, 12.0, -42.0)],
		["HelipadRoofMid", Vector3(46.0, 20.0, 32.0)],
		["HelipadRoofHigh", Vector3(-48.0, 34.0, 28.0)],
	]
	for entry in roofs:
		var pad_name: String = entry[0]
		var pad_at: Vector3 = entry[1]
		var built := await _scene_with_autopilot()
		var scene: Node = built[0]
		var autopilot: Node = built[1]
		var drone: CharacterBody3D = built[2]
		var rig: Node3D = built[3]
		var pad := scene.get_node(pad_name) as Node3D

		# Back and above the pad, looking at it. Approach altitude is measured
		# from the pad, not from the ground, which is the whole point.
		var start := pad_at + Vector3(0.0, 13.0, 34.0)
		drone.global_transform = Transform3D(
			Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), start
		)
		rig.fpv_pitch_degrees = -22.0
		for _frame in range(6):
			await process_frame

		var box := _live_box(rig, pad)
		if box.size.x <= 0:
			_check("%s_is_in_shot_from_its_approach_pose" % pad_name, false,
				"no box for %s from %s" % [pad_name, str(start)])
			scene.queue_free()
			await process_frame
			continue

		autopilot.report_detections([_detection(box, 0.9, 1)])
		await process_frame
		_check("%s_offers_a_landing" % pad_name, autopilot.select(1),
			"pad %.1f m up, select(1) -> %s" % [pad_at.y, autopilot.get_selected_number() == 1])

		var flight := await _fly(autopilot, drone, rig, pad, 90.0)
		var landed := drone.global_position
		var off := Vector2(landed.x - pad_at.x, landed.z - pad_at.z).length()
		_check("%s_reaches_touchdown" % pad_name,
			autopilot.get_state() == AutopilotScript.State.LANDED,
			"ended in %s after %.1f s (%d detections, %d losses)" % [
				AutopilotScript.state_text(autopilot.get_state()),
				flight["elapsed"], flight["detections"], flight["losses"]])
		_check("%s_touchdown_is_on_the_pad" % pad_name, off < 3.5,
			"%.2f m from the pad centre, against half a 7.0 m pad radius" % off)
		# On the ROOF, not on the ground far below it. A landing that fell
		# through would still be "near the pad" in x and z.
		_check("%s_touchdown_is_at_roof_height" % pad_name,
			absf(landed.y - (pad_at.y + 0.2)) < 1.5,
			"touched down at y=%.2f, roof surface is y=%.2f" % [landed.y, pad_at.y + 0.2])

		scene.queue_free()
		await process_frame
	_done("_a_landing_completes_on_a_roof_pad_at_every_height")

func _a_landing_runs_on_the_identities_the_shipped_client_assigns() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var helipad: Node3D = built[6]
	var client: Node = scene.get_node_or_null("HUD/HelipadDetectionClient")
	if client == null:
		_check("the_shipped_scene_has_a_client_for_the_seam_case", false,
			"HUD/HelipadDetectionClient missing")
		scene.queue_free()
		await process_frame
		_done("_a_landing_runs_on_the_identities_the_shipped_client_assigns")
		return

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(0.0, 0.0, -1.0), Vector3.UP), Vector3(0.0, 25.0, 40.0)
	)
	rig.fpv_pitch_degrees = -32.0
	for _frame in range(6):
		await process_frame

	_publish_through_client(client, _live_box(rig, helipad))
	await process_frame
	_check("the_clients_own_answer_puts_a_pad_on_offer",
		autopilot.get_selectable_numbers() == [1],
		"selectable = %s" % str(autopilot.get_selectable_numbers()))
	_check("a_landing_starts_from_the_clients_own_answer",
		autopilot.select(1), "select(1) on the client-published pad -> selected %d" % autopilot.get_selected_number())

	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var since := 0.4
	var polls := 0
	while elapsed < 90.0 and autopilot.is_running():
		since += step
		if since >= 0.4:
			since = 0.0
			var box := _live_box(rig, helipad)
			if box.size == Vector2i.ZERO:
				_publish_empty_through_client(client)
			else:
				polls += 1
				_publish_through_client(client, box)
		await physics_frame
		elapsed += step

	_check("the_landing_completes_on_the_clients_identities",
		autopilot.get_state() == AutopilotScript.State.LANDED,
		"state = %s after %.2f s and %d real client answers" % [
			AutopilotScript.state_text(autopilot.get_state()), elapsed, polls])
	var off := Vector2(
		drone.global_position.x - helipad.global_position.x,
		drone.global_position.z - helipad.global_position.z
	).length()
	_check("it_touches_down_on_the_pad_via_the_client", off < 3.5,
		"%.2f m from the pad centre" % off)

	scene.queue_free()
	await process_frame
	_done("_a_landing_runs_on_the_identities_the_shipped_client_assigns")


## Feeds one real service answer through the client's own response handler, so
## the numbering and identity the landing runs on are the client's own.
func _publish_through_client(client: Node, box: Rect2i) -> void:
	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {
			"x": box.position.x, "y": box.position.y,
			"width": box.size.x, "height": box.size.y,
		},
		"confidence": 0.9,
		"detections": [{
			"class_name": "helipad",
			"confidence": 0.9,
			"box": {
				"x": box.position.x, "y": box.position.y,
				"width": box.size.x, "height": box.size.y,
			},
		}],
	}).to_utf8_buffer()
	client._request_in_flight = true
	client._on_request_completed(
		HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body
	)


func _publish_empty_through_client(client: Node) -> void:
	var body := JSON.stringify({"target_class_name": "helipad", "found": false, "box": null, "confidence": 0.0}).to_utf8_buffer()
	client._request_in_flight = true
	client._on_request_completed(
		HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body
	)

func _the_key_pressed_decides_which_pad_is_flown_to() -> void:
	var built := await _shipped_scene()
	var scene: Node = built[0]
	var autopilot: Node = built[1]
	var drone: CharacterBody3D = built[4]
	var rig: Node3D = built[5]
	var near: Node3D = built[6]
	var far := scene.get_node("HelipadRoofLow") as Node3D

	drone.global_transform = Transform3D(
		Basis.looking_at(Vector3(-1.0, -0.55, -1.0).normalized(), Vector3.UP),
		Vector3(22.0, 52.0, 22.0)
	)
	rig.fpv_pitch_degrees = -30.0
	for _frame in range(6):
		await process_frame
	var near_box := _live_box(rig, near)
	var far_box := _live_box(rig, far)
	if near_box.size.x <= 0 or far_box.size.x <= 0:
		_check("two_pads_are_visible_for_the_key_dispatch_case", false,
			"near %s far %s" % [str(near_box), str(far_box)])
		scene.queue_free()
		await process_frame
		_done("_the_key_pressed_decides_which_pad_is_flown_to")
		return

	# Pad 2 is the roof pad, and its estimate is far from pad 1's, so a landing
	# started for the wrong one is visible in the target rather than subtle.
	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	_check("both_pads_are_on_offer_before_the_key",
		autopilot.get_selectable_numbers() == [1, 2],
		"selectable = %s" % str(autopilot.get_selectable_numbers()))

	await _press(KEY_2)
	_check("pressing_2_selects_pad_2",
		autopilot.get_selected_number() == 2,
		"selected %d after pressing 2" % autopilot.get_selected_number())
	var flown_to: Vector3 = autopilot.get_target()
	var to_far := flown_to.distance_to(far.global_position)
	var to_near := flown_to.distance_to(near.global_position)
	_check("pressing_2_flies_to_pad_2_and_not_to_pad_1",
		to_far < to_near,
		"target is %.2f m from pad 2 and %.2f m from pad 1" % [to_far, to_near])

	autopilot.cancel()
	autopilot.reset()
	await process_frame

	# And the other way round, so the case cannot pass by always choosing the
	# roof pad either.
	near_box = _live_box(rig, near)
	far_box = _live_box(rig, far)
	autopilot.report_detections([_detection(near_box, 0.9, 1), _detection(far_box, 0.8, 2)])
	await process_frame
	await _press(KEY_1)
	_check("pressing_1_selects_pad_1",
		autopilot.get_selected_number() == 1,
		"selected %d after pressing 1" % autopilot.get_selected_number())
	var flown_to_1: Vector3 = autopilot.get_target()
	_check("pressing_1_flies_to_pad_1_and_not_to_pad_2",
		flown_to_1.distance_to(near.global_position)
			< flown_to_1.distance_to(far.global_position),
		"target is %.2f m from pad 1 and %.2f m from pad 2" % [
			flown_to_1.distance_to(near.global_position),
			flown_to_1.distance_to(far.global_position)])

	autopilot.cancel()
	scene.queue_free()
	await process_frame
	_done("_the_key_pressed_decides_which_pad_is_flown_to")
