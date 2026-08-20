extends SceneTree
##
## E2E1 - integrated flight scenario against the real assembled world.
##
## Loads res://scenes/main.tscn into a live SceneTree, flies it with the real
## InputMap actions, and checks the things that only exist once ground, blocks,
## helipad, drone and HUD are wired together. Writes machine-readable proof to
## test-output/E2E1.json.
##
##   bash tools/godot.sh --headless --path . --script res://tests/flight_scenario.gd

# The global class_name registry is built by the editor and is not available to
# a plain `--script` run, so the controller type is preloaded explicitly here.
const DroneScript := preload("res://scripts/drone_controller.gd")

const MOVEMENT_ACTIONS: Array[String] = [
	"move_forward", "move_back", "move_left", "move_right",
	"move_up", "move_down", "boost", "reset_drone",
]
const EVIDENCE_PATH := "res://test-output/E2E1.json"

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var main_scene_path := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main_scene_path.is_empty() or not ResourceLoader.exists(main_scene_path):
		printerr("FAIL: declared main scene is missing: %s" % main_scene_path)
		print("SCENARIO_RESULT=FAIL checks=0 failures=1")
		quit(1)
		return

	var main := (load(main_scene_path) as PackedScene).instantiate()
	root.add_child(main)
	await physics_frame

	var drone := get_first_node_in_group("drone") as DroneScript
	var hud := main.get_node_or_null("HUD")
	_check("world_loads_with_a_drone", drone != null, "main scene: %s" % main_scene_path)
	_check("world_loads_with_a_hud", hud != null, "HUD node present")
	if drone == null or hud == null:
		_finish()
		return

	var hull := (drone.get_node("CollisionShape3D") as CollisionShape3D).shape as CylinderShape3D
	_evidence["godot_version"] = Engine.get_version_info()["string"]
	_evidence["main_scene"] = main_scene_path
	_evidence["spawn"] = _vector(drone.global_position)
	_evidence["hull_radius"] = hull.radius
	_evidence["hull_height"] = hull.height

	await _spawn_sits_over_the_helipad(main, drone)
	await _every_direction_flies_in_the_world(drone)
	await _boost_raises_the_speed_ceiling(drone)
	await _hud_reports_what_the_controller_holds(drone, hud)
	await _the_helipad_and_the_ground_stop_a_descent(main, drone, hull)
	await _a_block_stops_forward_flight(main, drone, hull)
	await _tree_collision_follows_the_drawn_tree(main, drone, hull)
	await _flight_follows_the_nose_after_a_mouse_turn(drone)
	await _idle_flight_never_sinks(drone)
	await _the_reset_key_returns_the_drone_to_the_helipad(drone)
	_finish()


func _spawn_sits_over_the_helipad(main: Node, drone: DroneScript) -> void:
	var helipad := main.get_node_or_null("Helipad") as Node3D
	_check("helipad_is_in_the_world", helipad != null, "Helipad node present")
	if helipad == null:
		return
	var offset := Vector2(
		drone.global_position.x - helipad.global_position.x,
		drone.global_position.z - helipad.global_position.z,
	)
	_check(
		"drone_spawns_over_the_helipad",
		offset.length() < 7.0 and drone.global_position.y > helipad.global_position.y,
		"%.2f m from the pad centre, %.2f m up" % [offset.length(), drone.global_position.y],
	)
	await _advance(1)


func _every_direction_flies_in_the_world(drone: DroneScript) -> void:
	var expectations := {
		"move_forward": Vector3(0, 0, -1),
		"move_back": Vector3(0, 0, 1),
		"move_left": Vector3(-1, 0, 0),
		"move_right": Vector3(1, 0, 0),
		"move_up": Vector3(0, 1, 0),
		"move_down": Vector3(0, -1, 0),
	}
	var travelled := {}
	for action in expectations:
		drone.reset_to_spawn()
		await _advance(2)
		var start := drone.global_position
		Input.action_press(action)
		await _advance(45)
		Input.action_release(action)
		var moved := drone.global_position - start
		var expected := expectations[action] as Vector3
		travelled[action] = _vector(moved)
		_check(
			"world_direction_%s" % action,
			moved.dot(expected) > 0.5,
			"moved %.2f m along %s" % [moved.dot(expected), expected],
		)
	_evidence["direction_displacement"] = travelled
	_release_all()


func _boost_raises_the_speed_ceiling(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	await _advance(2)
	Input.action_press("move_up")
	await _advance(60)
	Input.action_release("move_up")
	Input.action_press("move_forward")
	await _advance(200)
	var cruise := drone.get_horizontal_speed()
	Input.action_press("boost")
	await _advance(200)
	var boosted := drone.get_horizontal_speed()
	_release_all()
	_evidence["cruise_speed"] = cruise
	_evidence["boost_speed"] = boosted
	_check(
		"boost_is_faster_than_cruise",
		boosted > cruise + 1.0 and boosted <= drone.max_speed * drone.boost_multiplier + 0.001,
		"cruise %.3f m/s, boost %.3f m/s, ceiling %.3f m/s" % [
			cruise, boosted, drone.max_speed * drone.boost_multiplier,
		],
	)


func _hud_reports_what_the_controller_holds(drone: DroneScript, hud: Node) -> void:
	drone.reset_to_spawn()
	await _advance(2)
	# Sample while the speed is pinned at the cruise ceiling. The HUD redraws in
	# _process and the controller moves in _physics_process, so during
	# acceleration or deceleration the label is legitimately one frame behind;
	# in a steady state the two must agree exactly, and a frozen label still
	# fails because it would read 0.0 while the drone cruises.
	Input.action_press("move_forward")
	await _advance(200)
	await process_frame
	# Assert on the Label the player actually sees, not on a recomputation: a
	# frozen readout must fail this. The format string stays defined only in
	# drone_hud.gd, so this test cannot drift from it either.
	var label := hud.get_node("Readout") as Label
	var on_screen := label.text
	var computed := str(hud.get_readout_text())
	var speed := drone.get_horizontal_speed()
	var altitude := drone.get_altitude()
	_evidence["hud_in_flight"] = on_screen
	_check(
		"hud_label_shows_the_live_readout",
		on_screen == computed and not on_screen.is_empty(),
		"label reads %s" % on_screen.replace("\n", " | "),
	)
	_check(
		"hud_readout_tracks_the_controller",
		speed > 1.0 and on_screen.contains("%.1f" % speed) and on_screen.contains("%.1f" % altitude),
		"controller holds %.1f m/s at %.1f m and the label shows %s" % [
			speed, altitude, on_screen.replace("\n", " | "),
		],
	)
	Input.action_release("move_forward")
	_release_all()


func _the_helipad_and_the_ground_stop_a_descent(
	main: Node, drone: DroneScript, hull: CylinderShape3D
) -> void:
	var helipad := main.get_node("Helipad") as Node3D
	var pad_shape := (helipad.get_node("CollisionShape3D") as CollisionShape3D)
	var pad_top := pad_shape.global_position.y + (pad_shape.shape as CylinderShape3D).height * 0.5
	var resting_offset := hull.height * 0.5

	drone.reset_to_spawn()
	await _advance(2)
	Input.action_press("move_down")
	await _advance(240)
	var on_pad := drone.global_position.y
	Input.action_release("move_down")
	_evidence["landed_on_helipad_y"] = on_pad
	_check(
		"helipad_stops_the_descent",
		absf(on_pad - (pad_top + resting_offset)) < 0.02 and drone.get_slide_collision_count() > 0,
		"rested at y=%.5f, expected pad top %.2f + hull %.2f" % [on_pad, pad_top, resting_offset],
	)

	# Away from the pad the ground plane has to catch the drone instead.
	drone.reset_to_spawn()
	await _advance(2)
	drone.global_position = Vector3(0.0, 12.0, 40.0)
	Input.action_press("move_down")
	await _advance(300)
	var on_ground := drone.global_position.y
	Input.action_release("move_down")
	_evidence["landed_on_ground_y"] = on_ground
	_check(
		"ground_stops_the_descent",
		absf(on_ground - resting_offset) < 0.02,
		"rested at y=%.5f, expected hull half height %.2f" % [on_ground, resting_offset],
	)
	_release_all()


func _a_block_stops_forward_flight(
	main: Node, drone: DroneScript, hull: CylinderShape3D
) -> void:
	var block := main.get_node_or_null("Buildings/Building1") as StaticBody3D
	_check("world_has_reference_blocks", block != null, "Buildings/Building1 present")
	if block == null:
		return
	var box := ((block.get_node("CollisionShape3D") as CollisionShape3D).shape as BoxShape3D).size
	var near_face_z := block.global_position.z + box.z * 0.5
	var stop_z := near_face_z + hull.radius

	drone.reset_to_spawn()
	await _advance(2)
	drone.global_position = Vector3(block.global_position.x, block.global_position.y, near_face_z + 12.0)
	drone.velocity = Vector3.ZERO
	await _advance(2)
	Input.action_press("move_forward")
	await _advance(180)
	Input.action_release("move_forward")
	var final_z := drone.global_position.z
	_evidence["block_stop_z"] = final_z
	_evidence["block_expected_stop_z"] = stop_z
	_check(
		"a_block_stops_forward_flight",
		final_z >= stop_z - 0.05 and final_z < near_face_z + 4.0,
		"stopped at z=%.4f, block face at z=%.2f, expected stop z=%.4f" % [final_z, near_face_z, stop_z],
	)
	_release_all()


## A tree must block the drone where the tree is *drawn*, and nowhere else.
##
## Every expectation below is derived from the trunk and leaf meshes, never from
## the colliders under test. Deriving them from the collider would let a phantom
## collider move the test lane along with it and still report PASS.
func _tree_collision_follows_the_drawn_tree(
	main: Node, drone: DroneScript, hull: CylinderShape3D
) -> void:
	var tree := main.get_node_or_null("Trees/Tree1") as StaticBody3D
	_check("world_has_tree_placeholders", tree != null, "Trees/Tree1 present")
	if tree == null:
		return
	var trunk_node := tree.get_node("Trunk") as MeshInstance3D
	var leaves_node := tree.get_node("Leaves") as MeshInstance3D
	var trunk_mesh := trunk_node.mesh as CylinderMesh
	var leaves_mesh := leaves_node.mesh as SphereMesh
	var drawn_trunk_radius := maxf(trunk_mesh.top_radius, trunk_mesh.bottom_radius)
	var drawn_canopy_radius := leaves_mesh.radius

	var trunk_collider := tree.get_node("TrunkCollider") as CollisionShape3D
	var canopy_collider := tree.get_node("CanopyCollider") as CollisionShape3D
	var trunk_shape := trunk_collider.shape as CylinderShape3D
	var canopy_shape := canopy_collider.shape as SphereShape3D
	_check(
		"trunk_collider_matches_the_drawn_trunk",
		absf(trunk_shape.radius - drawn_trunk_radius) <= 0.05
			and absf(trunk_shape.height - trunk_mesh.height) <= 0.05
			and absf(trunk_collider.position.y - trunk_node.position.y) <= 0.05,
		"collider r=%.3f h=%.3f y=%.3f vs drawn r=%.3f h=%.3f y=%.3f" % [
			trunk_shape.radius, trunk_shape.height, trunk_collider.position.y,
			drawn_trunk_radius, trunk_mesh.height, trunk_node.position.y,
		],
	)
	_check(
		"canopy_collider_matches_the_drawn_canopy",
		absf(canopy_shape.radius - drawn_canopy_radius) <= 0.05
			and absf(canopy_collider.position.y - leaves_node.position.y) <= 0.05,
		"collider r=%.3f y=%.3f vs drawn r=%.3f y=%.3f" % [
			canopy_shape.radius, canopy_collider.position.y,
			drawn_canopy_radius, leaves_node.position.y,
		],
	)
	# The shapes must overlap vertically, or a band of the trunk would be open
	# air between the trunk cap and the underside of the canopy sphere.
	var trunk_top := trunk_collider.position.y + trunk_shape.height * 0.5
	var canopy_bottom := canopy_collider.position.y - canopy_shape.radius
	_check(
		"trunk_and_canopy_colliders_leave_no_gap",
		canopy_bottom <= trunk_top,
		"canopy starts at y=%.3f, trunk ends at y=%.3f" % [canopy_bottom, trunk_top],
	)

	var lane_offset := drawn_trunk_radius + hull.radius + 0.25
	_check(
		"the_test_lane_would_be_blocked_by_a_canopy_sized_collider",
		lane_offset < drawn_canopy_radius + hull.radius,
		"lane %.3f m from the trunk axis, canopy reach %.3f m" % [
			lane_offset, drawn_canopy_radius + hull.radius,
		],
	)

	# Below the canopy, just outside the drawn trunk: this lane must be clear.
	drone.reset_to_spawn()
	await _advance(2)
	drone.global_position = Vector3(tree.global_position.x + lane_offset, 1.0, tree.global_position.z + 12.0)
	drone.velocity = Vector3.ZERO
	await _advance(2)
	Input.action_press("move_forward")
	await _advance(180)
	Input.action_release("move_forward")
	var passed_z := drone.global_position.z
	_evidence["tree_lane_end_z"] = passed_z
	_check(
		"low_flight_passes_beside_a_trunk",
		passed_z < tree.global_position.z - 4.0,
		"reached z=%.3f flying past a trunk drawn at r=%.2f, lane %.3f m out" % [
			passed_z, drawn_trunk_radius, lane_offset,
		],
	)

	# Head-on at trunk height and again at canopy height: each must stop where
	# the drawing says, so a fatter or thinner collider fails.
	await _head_on_stop_matches_the_drawing(
		drone, tree, hull, "trunk", trunk_node.position.y, drawn_trunk_radius
	)
	await _head_on_stop_matches_the_drawing(
		drone, tree, hull, "canopy", leaves_node.position.y, drawn_canopy_radius
	)
	_release_all()


## Flies straight at the tree axis at one height and requires the stop distance
## to match the drawn radius plus the drone hull, within a tolerance that admits
## a slightly generous collider but not a phantom one.
func _head_on_stop_matches_the_drawing(
	drone: DroneScript,
	tree: Node3D,
	hull: CylinderShape3D,
	label: String,
	height: float,
	drawn_radius: float,
) -> void:
	drone.reset_to_spawn()
	await _advance(2)
	drone.global_position = Vector3(tree.global_position.x, height, tree.global_position.z + 12.0)
	drone.velocity = Vector3.ZERO
	await _advance(2)
	Input.action_press("move_forward")
	await _advance(180)
	Input.action_release("move_forward")
	var stop_distance := drone.global_position.z - tree.global_position.z
	var expected := drawn_radius + hull.radius
	_evidence["tree_%s_stop_distance" % label] = stop_distance
	_check(
		"the_%s_stops_a_head_on_flight_where_it_is_drawn" % label,
		absf(stop_distance - expected) <= 0.15,
		"stopped %.4f m from the axis at y=%.2f; the drawing implies %.4f m" % [
			stop_distance, height, expected,
		],
	)


func _flight_follows_the_nose_after_a_mouse_turn(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	await _advance(2)
	drone.apply_look(Vector2(750.0, 0.0))
	await _advance(2)
	var nose := -drone.global_transform.basis.z
	var start := drone.global_position
	Input.action_press("move_forward")
	await _advance(60)
	Input.action_release("move_forward")
	var moved := (drone.global_position - start).normalized()
	_evidence["nose_after_turn"] = _vector(nose)
	_evidence["travel_after_turn"] = _vector(moved)
	_check(
		"flight_follows_the_nose_after_a_turn",
		moved.dot(nose) > 0.999,
		"nose %s, travel %s, alignment %.6f" % [nose, moved, moved.dot(nose)],
	)
	_release_all()


func _idle_flight_never_sinks(drone: DroneScript) -> void:
	drone.reset_to_spawn()
	await _advance(2)
	drone.global_position = Vector3(0.0, 30.0, 25.0)
	await _advance(600)
	_evidence["idle_altitude_after_10s"] = drone.global_position.y
	_check(
		"idle_flight_holds_altitude",
		drone.global_position.y == 30.0,
		"altitude after 600 idle frames = %.9f" % drone.global_position.y,
	)


func _the_reset_key_returns_the_drone_to_the_helipad(drone: DroneScript) -> void:
	var spawn := Vector3(_evidence["spawn"][0], _evidence["spawn"][1], _evidence["spawn"][2])
	Input.action_press("move_forward")
	Input.action_press("move_up")
	await _advance(120)
	_release_all()
	drone.apply_look(Vector2(300.0, 200.0))
	await _advance(2)
	# Press the real R key rather than calling the method directly.
	Input.action_press("reset_drone")
	await _advance(2)
	Input.action_release("reset_drone")
	await _advance(2)
	_evidence["after_reset"] = _vector(drone.global_position)
	_check(
		"the_reset_key_restores_the_spawn_state",
		drone.global_position.distance_to(spawn) < 0.001
			and drone.velocity == Vector3.ZERO
			and drone.get_camera_pitch_degrees() == 0.0,
		"back at %s with velocity %s and pitch %.3f" % [
			drone.global_position, drone.velocity, drone.get_camera_pitch_degrees(),
		],
	)
	_release_all()


func _finish() -> void:
	_evidence["scenario_id"] = "E2E1"
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-FLIGHT"
	_evidence["command"] = "bash tools/godot.sh --headless --path . --script res://tests/flight_scenario.gd"
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	# entrypoint: the declared main scene loaded by the real engine.
	# business-authority: DroneController drives every assertion above.
	# persistence: this proof is written to disk and read back before exiting.
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "persistence"]
	_evidence["persistence_scope"] = (
		"Filesystem only: this scenario writes its proof artifact and reads it back, "
		+ "and fails closed if either step fails. The delivered project persists no "
		+ "game state; save files are an explicit exclusion of this task."
	)
	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	if not _write_evidence():
		_failures.append("evidence artifact could not be written and read back at %s" % EVIDENCE_PATH)
	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("SCENARIO_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	quit(1 if _failures.size() > 0 else 0)


## Writes the proof and reads it back. Returns false if either step fails, so an
## unwritable evidence directory fails the gate instead of leaving a green
## result pointing at an absent or stale artifact.
func _write_evidence() -> bool:
	var absolute := ProjectSettings.globalize_path(EVIDENCE_PATH)
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	var file := FileAccess.open(absolute, FileAccess.WRITE)
	if file == null:
		printerr("FAIL: could not write evidence to %s (error %d)" % [absolute, FileAccess.get_open_error()])
		return false
	file.store_string(JSON.stringify(_evidence, "  "))
	file.close()
	var written := FileAccess.open(absolute, FileAccess.READ)
	if written == null:
		printerr("FAIL: evidence could not be read back from %s" % absolute)
		return false
	var parsed: Variant = JSON.parse_string(written.get_as_text())
	written.close()
	if not (parsed is Dictionary) or (parsed as Dictionary).get("scenario_id") != "E2E1":
		printerr("FAIL: evidence did not round-trip from %s" % absolute)
		return false
	print("  evidence: %s (round-trip verified)" % EVIDENCE_PATH)
	return true


func _vector(value: Vector3) -> Array:
	return [value.x, value.y, value.z]


func _check(name: String, condition: bool, detail: String) -> void:
	_checks += 1
	if condition:
		print("  PASS %-42s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])


func _advance(frames: int) -> void:
	for i in range(frames):
		await physics_frame


func _release_all() -> void:
	for action in MOVEMENT_ACTIONS:
		Input.action_release(action)
