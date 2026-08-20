extends SceneTree
##
## FG2 - flight authority unit gate.
##
## Instantiates the real drone scene into a live SceneTree and drives it through
## the real InputMap actions, then asserts the boundaries the flight model
## promises. Every assertion is written so that inverting or deleting the
## matching line in scripts/drone_controller.gd turns it red.
##
##   bash tools/godot.sh --headless --path . --script res://tests/flight_unit_test.gd

# The global class_name registry is built by the editor and is not available to
# a plain `--script` run, so the controller type is preloaded explicitly here.
const DroneScript := preload("res://scripts/drone_controller.gd")

const MOVEMENT_ACTIONS: Array[String] = [
	"move_forward", "move_back", "move_left", "move_right",
	"move_up", "move_down", "boost",
]
const EXPORTED_PARAMETERS: Array[String] = [
	"max_speed", "acceleration", "deceleration", "vertical_speed",
	"boost_multiplier", "yaw_sensitivity", "pitch_sensitivity",
	"min_pitch_degrees", "max_pitch_degrees", "max_tilt_degrees",
	"tilt_response", "camera_distance", "camera_height", "propeller_spin_speed",
]
const EPSILON := 0.001

var _failures: Array[String] = []
var _checks: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var drone := (load("res://scenes/drone.tscn") as PackedScene).instantiate() as DroneScript
	root.add_child(drone)
	await physics_frame

	var pivot := drone.get_node("VisualPivot") as Node3D
	var hull := drone.get_node("CollisionShape3D") as CollisionShape3D
	var camera := drone.get_node("CameraBoom/Camera3D") as Camera3D

	await _chase_camera_sits_behind_the_drone(drone, camera)
	await _forward_flight_moves_forward_and_tilts_nose_down(drone, pivot, hull)
	await _speed_stays_under_the_cap_with_and_without_boost(drone)
	await _boost_release_bleeds_off_at_the_deceleration_rate(drone)
	await _released_controls_decay_to_exact_zero(drone)
	await _every_direction_moves_the_expected_axis(drone)
	await _strafing_banks_the_visual_pivot(drone, pivot)
	await _diagonal_and_opposing_input_stay_bounded(drone)
	_look_clamps_pitch_and_yaws_the_body(drone)
	await _reset_restores_the_spawn_state(drone, pivot)
	_every_tuning_value_is_exported(drone)

	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("UNIT_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	quit(1 if _failures.size() > 0 else 0)


## The camera boom must place the camera behind and above the drone; in front of
## it the chase view would look at the drone's tail.
func _chase_camera_sits_behind_the_drone(drone: DroneScript, camera: Camera3D) -> void:
	await _advance(5)
	var local := drone.global_transform.affine_inverse() * camera.global_position
	_check("camera_behind", local.z > 1.0, "camera local z = %.3f (must be positive/behind)" % local.z)
	_check("camera_above", local.y > 0.0, "camera local y = %.3f" % local.y)
	_check(
		"camera_boom_uses_export",
		absf(local.length() - Vector2(drone.camera_distance, drone.camera_height).length()) < 0.2,
		"boom reach %.3f vs export distance %.1f" % [local.length(), drone.camera_distance],
	)

	# Change the exports away from their defaults and require the boom to follow.
	# The originals are captured rather than retyped so the defaults stay defined
	# in exactly one place.
	var boom := drone.get_node("CameraBoom") as SpringArm3D
	var original_distance := drone.camera_distance
	var original_height := drone.camera_height
	drone.camera_distance = original_distance + 3.5
	drone.camera_height = original_height + 1.25
	await _advance(2)
	_check(
		"camera_boom_follows_a_changed_export",
		is_equal_approx(boom.spring_length, original_distance + 3.5)
			and is_equal_approx(boom.position.y, original_height + 1.25),
		"boom length %.3f height %.3f after retuning the exports" % [boom.spring_length, boom.position.y],
	)
	drone.camera_distance = original_distance
	drone.camera_height = original_height
	await _advance(2)


func _forward_flight_moves_forward_and_tilts_nose_down(
	drone: DroneScript, pivot: Node3D, hull: CollisionShape3D
) -> void:
	drone.reset_to_spawn()
	var start := drone.global_position
	Input.action_press("move_forward")
	await _advance(60)
	var moved := drone.global_position - start
	_check("forward_moves_negative_z", moved.z < -1.0, "z delta = %.3f" % moved.z)
	_check("forward_has_no_side_drift", absf(moved.x) < EPSILON, "x drift = %.5f" % moved.x)
	_check("forward_holds_altitude", absf(moved.y) == 0.0, "y drift = %.6f" % moved.y)

	var tilt_degrees := rad_to_deg(pivot.rotation.x)
	_check("forward_tilts_nose_down", tilt_degrees < -1.0, "pivot pitch = %.2f deg" % tilt_degrees)
	_check(
		"tilt_stays_within_export",
		absf(tilt_degrees) <= drone.max_tilt_degrees + EPSILON,
		"pivot pitch %.2f deg vs max %.2f" % [tilt_degrees, drone.max_tilt_degrees],
	)
	# Counterexample guard: the lean must never reach the body or its collider,
	# otherwise the drone would slowly fly into the ground while tilted.
	_check(
		"body_stays_upright",
		absf(drone.rotation.x) == 0.0 and absf(drone.rotation.z) == 0.0,
		"body pitch %.6f roll %.6f" % [drone.rotation.x, drone.rotation.z],
	)
	_check(
		"collider_stays_upright",
		hull.global_transform.basis.y.distance_to(Vector3.UP) < EPSILON,
		"collider up vector = %s" % hull.global_transform.basis.y,
	)
	_release_all()


func _speed_stays_under_the_cap_with_and_without_boost(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	Input.action_press("move_forward")
	await _advance(180)
	var cruise := drone.get_horizontal_speed()
	_check(
		"cruise_reaches_max_speed",
		absf(cruise - drone.max_speed) < 0.05,
		"cruise %.4f vs max_speed %.2f" % [cruise, drone.max_speed],
	)

	Input.action_press("boost")
	await _advance(180)
	var boosted := drone.get_horizontal_speed()
	var ceiling := drone.max_speed * drone.boost_multiplier
	_check(
		"boost_reaches_but_never_exceeds_ceiling",
		boosted <= ceiling + EPSILON and boosted > drone.max_speed + 0.05,
		"boosted %.4f vs ceiling %.4f" % [boosted, ceiling],
	)

	Input.action_release("boost")
	await _advance(1)
	_check(
		"releasing_boost_keeps_momentum_for_a_moment",
		drone.get_horizontal_speed() > drone.max_speed,
		"speed one frame after release = %.4f (should still carry momentum)" % drone.get_horizontal_speed(),
	)
	await _advance(240)
	_check(
		"releasing_boost_settles_back_to_max_speed",
		drone.get_horizontal_speed() <= drone.max_speed + EPSILON,
		"speed after boost release = %.4f" % drone.get_horizontal_speed(),
	)
	_release_all()

	# Direct proof of the ceiling guard: inject an impossible velocity and show
	# that a single physics frame brings it back under the invariant bound.
	drone.reset_to_spawn()
	drone.velocity = Vector3(500.0, 0.0, 0.0)
	await _advance(1)
	_check(
		"injected_overspeed_is_clamped_to_the_ceiling",
		drone.get_horizontal_speed() <= ceiling + EPSILON,
		"speed after injecting 500 m/s = %.4f vs ceiling %.4f" % [drone.get_horizontal_speed(), ceiling],
	)
	_release_all()


func _boost_release_bleeds_off_at_the_deceleration_rate(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	Input.action_press("move_forward")
	Input.action_press("boost")
	await _advance(200)
	var before := drone.get_horizontal_speed()
	# Release boost but keep flying forward: this is the path where the rate
	# choice is visible, because move_input is still non-zero.
	Input.action_release("boost")
	await _advance(1)
	var drop := before - drone.get_horizontal_speed()
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	_check(
		"boost_overspeed_sheds_at_the_deceleration_rate",
		absf(drop - drone.deceleration * step) < 0.05,
		"lost %.4f m/s in one frame; deceleration gives %.4f, acceleration would give %.4f" % [
			drop, drone.deceleration * step, drone.acceleration * step,
		],
	)
	_release_all()


func _released_controls_decay_to_exact_zero(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	Input.action_press("move_forward")
	Input.action_press("move_up")
	await _advance(90)
	_release_all()
	# Let the release coast finish first: the invariant is that a *settled* drone
	# never sinks, not that it stops in the same frame the key is released.
	await _advance(120)
	_check(
		"climb_coast_finishes",
		drone.velocity.y == 0.0,
		"vertical velocity after coast = %.9f" % drone.velocity.y,
	)
	var altitude_before := drone.get_altitude()
	await _advance(300)
	_check(
		"horizontal_speed_decays_to_exact_zero",
		drone.get_horizontal_speed() == 0.0,
		"residual speed = %.9f" % drone.get_horizontal_speed(),
	)
	_check(
		"vertical_speed_decays_to_exact_zero",
		drone.velocity.y == 0.0,
		"residual vertical = %.9f" % drone.velocity.y,
	)
	# No gravity: a hovering drone must not sink by even a millimetre.
	_check(
		"hover_holds_altitude_exactly",
		drone.get_altitude() == altitude_before,
		"altitude drifted by %.9f" % (drone.get_altitude() - altitude_before),
	)


func _every_direction_moves_the_expected_axis(drone: DroneScript) -> void:
	var expectations := {
		"move_forward": Vector3(0, 0, -1),
		"move_back": Vector3(0, 0, 1),
		"move_left": Vector3(-1, 0, 0),
		"move_right": Vector3(1, 0, 0),
		"move_up": Vector3(0, 1, 0),
		"move_down": Vector3(0, -1, 0),
	}
	for action in expectations:
		drone.reset_to_spawn()
		var start := drone.global_position
		Input.action_press(action)
		await _advance(45)
		Input.action_release(action)
		var moved := (drone.global_position - start)
		var expected := expectations[action] as Vector3
		var along := moved.dot(expected)
		var sideways := (moved - expected * along).length()
		_check(
			"direction_%s" % action,
			along > 0.5 and sideways < EPSILON,
			"moved %s, %.3f m along %s, %.5f m off-axis" % [moved, along, expected, sideways],
		)
	_release_all()


func _strafing_banks_the_visual_pivot(drone: DroneScript, pivot: Node3D) -> void:
	drone.reset_to_spawn()
	Input.action_press("move_right")
	await _advance(60)
	var roll_right := rad_to_deg(pivot.rotation.z)
	_release_all()
	drone.reset_to_spawn()
	Input.action_press("move_left")
	await _advance(60)
	var roll_left := rad_to_deg(pivot.rotation.z)
	_release_all()
	_check(
		"strafe_banks_in_opposite_directions",
		roll_right < -1.0 and roll_left > 1.0,
		"roll right %.2f deg, roll left %.2f deg" % [roll_right, roll_left],
	)
	_check(
		"bank_stays_within_export",
		maxf(absf(roll_right), absf(roll_left)) <= drone.max_tilt_degrees + EPSILON,
		"peak bank %.2f deg vs max %.2f" % [maxf(absf(roll_right), absf(roll_left)), drone.max_tilt_degrees],
	)


func _diagonal_and_opposing_input_stay_bounded(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	Input.action_press("move_forward")
	Input.action_press("move_right")
	await _advance(300)
	_check(
		"diagonal_is_not_faster_than_straight",
		drone.get_horizontal_speed() <= drone.max_speed + EPSILON,
		"diagonal speed = %.4f vs max %.2f" % [drone.get_horizontal_speed(), drone.max_speed],
	)
	_release_all()

	drone.reset_to_spawn()
	Input.action_press("move_forward")
	Input.action_press("move_back")
	await _advance(60)
	_check(
		"opposing_keys_cancel",
		drone.get_horizontal_speed() == 0.0,
		"speed with W+S held = %.9f" % drone.get_horizontal_speed(),
	)
	_release_all()


func _look_clamps_pitch_and_yaws_the_body(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	drone.apply_look(Vector2(0.0, 100000.0))
	_check(
		"pitch_clamped_at_minimum",
		is_equal_approx(drone.get_camera_pitch_degrees(), drone.min_pitch_degrees),
		"pitch %.4f vs min %.2f" % [drone.get_camera_pitch_degrees(), drone.min_pitch_degrees],
	)
	drone.apply_look(Vector2(0.0, -200000.0))
	_check(
		"pitch_clamped_at_maximum",
		is_equal_approx(drone.get_camera_pitch_degrees(), drone.max_pitch_degrees),
		"pitch %.4f vs max %.2f" % [drone.get_camera_pitch_degrees(), drone.max_pitch_degrees],
	)

	drone.reset_to_spawn()
	var boom := drone.get_node("CameraBoom") as SpringArm3D
	var yaw_before := drone.rotation.y
	drone.apply_look(Vector2(120.0, 0.0))
	var yaw_delta := rad_to_deg(drone.rotation.y - yaw_before)
	_check(
		"mouse_right_yaws_the_body_right",
		is_equal_approx(yaw_delta, -120.0 * drone.yaw_sensitivity),
		"yaw delta %.4f deg, expected %.4f" % [yaw_delta, -120.0 * drone.yaw_sensitivity],
	)
	_check(
		"yaw_moves_the_body_not_the_boom",
		boom.rotation.y == 0.0,
		"boom yaw = %.6f" % boom.rotation.y,
	)


func _reset_restores_the_spawn_state(drone: DroneScript, pivot: Node3D) -> void:
	Input.action_press("move_forward")
	await _advance(90)
	_release_all()
	drone.apply_look(Vector2(400.0, 300.0))
	await _advance(2)
	drone.reset_to_spawn()
	_check("reset_clears_position", drone.global_position == Vector3.ZERO, "position %s" % drone.global_position)
	_check("reset_clears_velocity", drone.velocity == Vector3.ZERO, "velocity %s" % drone.velocity)
	_check("reset_clears_yaw", drone.rotation.y == 0.0, "yaw %.6f" % drone.rotation.y)
	_check("reset_clears_pitch", drone.get_camera_pitch_degrees() == 0.0, "pitch %.6f" % drone.get_camera_pitch_degrees())
	_check("reset_clears_tilt", pivot.rotation == Vector3.ZERO, "pivot rotation %s" % pivot.rotation)


func _every_tuning_value_is_exported(drone: DroneScript) -> void:
	var exported: Array[String] = []
	for property in drone.get_property_list():
		if (int(property["usage"]) & PROPERTY_USAGE_EDITOR) != 0:
			exported.append(str(property["name"]))
	for parameter in EXPORTED_PARAMETERS:
		_check(
			"export_%s" % parameter,
			exported.has(parameter),
			"inspector exposes %s" % parameter,
		)


func _check(name: String, condition: bool, detail: String) -> void:
	_checks += 1
	if condition:
		print("  PASS %-46s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])


func _advance(frames: int) -> void:
	for i in range(frames):
		await physics_frame


func _release_all() -> void:
	for action in MOVEMENT_ACTIONS:
		Input.action_release(action)
