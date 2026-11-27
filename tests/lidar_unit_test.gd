extends SceneTree
##
## FG — LiDAR sensor, clustering and trigger, headless.
##
##   bash tools/godot.sh --headless --path . --script res://tests/lidar_unit_test.gd
##
## Raycasts work without a rendering device, which is what lets this gate be
## headless and deterministic: the same pose against the same static geometry
## returns the same cloud every run. Measured during discovery rather than
## assumed - the first probe returned a hit from a headless run.
##
## Two things this gate deliberately does NOT measure, because headless cannot:
## the HUD layout and the per-frame cost. Headless runs a 64x64 viewport, so
## bottom-anchored controls collapse - the control hint measures at (20, 20)
## instead of (20, 676) and every panel hides itself for lack of room. Both
## belong to tests/lidar_scenario.gd, which runs in a real window.
##
## The ground truth for "which returns are ground" is built here from collider
## names, and only here. The detector never sees them: a detector reading
## collider names would be reporting the scene graph rather than the sensor.

const DetectorScript := preload("res://scripts/lidar_cluster_detector.gd")

## The pose the measured figures in the plan were taken at. Fixed rather than
## wherever the drone spawns, so the numbers below mean something across runs.
const PROBE_POSITION := Vector3(20.0, 18.0, 20.0)

## Drone hull radius is 0.85 m; nothing the sensor returns may be inside it.
const HULL_CLEARANCE := 1.0

const SHIPPED_HOLD_THRESHOLD := 0.25
## Lowered for the hold case only. Headless frames run far faster than real
## time, so a wall-clock threshold of 0.25 s is unreachable in a few frames.
## The shipped value is asserted separately, or this gate would be measuring
## the figure it eased for itself.
const TEST_HOLD_THRESHOLD := 0.01

var _failures: Array[String] = []
var _checks := 0


func _initialize() -> void:
	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await physics_frame
	await physics_frame

	await _the_sensor_is_mounted_on_the_body(main)
	await _one_revolution_casts_every_beam_once(main)
	await _the_sensor_never_returns_its_own_hull(main)
	await _a_queued_request_cannot_pile_up(main)
	await _a_single_beam_looks_down_the_middle(main)
	await _the_ground_is_estimated_from_the_points(main)
	await _clusters_are_extended_things_with_no_labels(main)
	await _an_empty_cloud_detects_nothing()
	await _a_cloud_with_no_floor_keeps_every_point()
	await _the_key_taps_once_and_holds_continuously(main)
	await _the_panel_reports_geometry_and_nothing_else(main)

	_finish()


## The scanner's axis must not roll with the cosmetic lean.
##
## The body yaws; the forward and bank tilt belong to VisualPivot alone, and
## drone_controller.gd states the same rule for its heading. Remounting the
## sensor under the pivot would have it report a tilted world, so the mount
## point is pinned here rather than left to whoever edits the scene next.
func _the_sensor_is_mounted_on_the_body(main: Node) -> void:
	var drone := main.get_node("Drone") as Node3D
	var sensor := drone.get_node_or_null("LidarSensor")
	_check("the_sensor_exists", sensor != null, "Drone/LidarSensor = %s" % str(sensor))
	if sensor == null:
		return
	_check("the_sensor_hangs_off_the_body_not_the_visual_pivot",
		sensor.get_parent() == drone,
		"parent is %s" % sensor.get_parent().name)
	await process_frame


## A revolution is every beam once: channels x azimuth steps, no more, no less.
func _one_revolution_casts_every_beam_once(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var captured := await _one_revolution(sensor, 60)
	_check("a_revolution_completes", captured.size() == 1,
		"%d revolutions" % captured.size())
	if captured.is_empty():
		return
	var expected: int = int(sensor.channels) * int(sensor.azimuth_steps)
	_check("a_revolution_casts_every_beam_once",
		int(sensor.get_last_ray_count()) == expected,
		"%d rays for %d channels x %d azimuth steps" % [
			int(sensor.get_last_ray_count()), int(sensor.channels),
			int(sensor.azimuth_steps),
		])
	_check("a_revolution_returns_a_usable_cloud", captured[0].size() > 1000,
		"%d points" % captured[0].size())


## The hull is in the way and must be excluded.
##
## Measured before the exclusion existed: a downward beam from a mast above the
## body returned "Drone @ 23.2m" and nothing else. If the exclusion regresses,
## every beam stops on the drone and this check is what says so.
func _the_sensor_never_returns_its_own_hull(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var captured := await _one_revolution(sensor, 60)
	if captured.is_empty():
		_check("the_cloud_clears_the_hull", false, "no revolution to measure")
		return
	var origin: Vector3 = (sensor as Node3D).global_transform * sensor.mount_offset
	var inside := 0
	var nearest := INF
	for point in captured[0]:
		var distance := origin.distance_to(point)
		nearest = minf(nearest, distance)
		if distance < HULL_CLEARANCE:
			inside += 1
	_check("the_cloud_clears_the_hull", inside == 0,
		"%d points within %.1f m, nearest %.2f m" % [inside, HULL_CLEARANCE, nearest])


## A mashed key must not turn into minutes of spinning.
func _a_queued_request_cannot_pile_up(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var before: int = int(sensor.get_completed_revolutions())
	for _index in range(5):
		sensor.call("request_revolution")
	var frames := 0
	while frames < 90 and bool(sensor.call("is_scanning")):
		await physics_frame
		frames += 1
	var revolutions: int = int(sensor.get_completed_revolutions()) - before
	_check("five_requests_do_not_become_five_revolutions", revolutions <= 2,
		"%d revolutions in %d frames" % [revolutions, frames])
	_check("the_queue_cap_is_one", int(sensor.MAX_PENDING_REVOLUTIONS) == 1,
		"MAX_PENDING_REVOLUTIONS = %d" % int(sensor.MAX_PENDING_REVOLUTIONS))


## One beam has no spacing to divide, so it must look along the middle of the
## field rather than at its lower edge - which is where dividing by
## channels - 1 would aim it, quietly pointing a one-beam rig at the floor.
func _a_single_beam_looks_down_the_middle(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var low: float = sensor.vertical_fov_min_degrees
	var high: float = sensor.vertical_fov_max_degrees
	var channels_was: int = sensor.channels
	sensor.channels = 1
	var pitch := float(sensor.call("_channel_pitch", 0))
	sensor.channels = channels_was
	_check("a_single_beam_aims_at_the_middle_of_the_field",
		is_equal_approx(rad_to_deg(pitch), (low + high) * 0.5),
		"%.2f deg, field %.1f..%.1f" % [rad_to_deg(pitch), low, high])
	await process_frame


## The ground is found from the cloud, and taken out of it.
##
## The share is measured against a ground truth built from collider names, so a
## regression that silently stops removing the floor is named rather than
## showing up later as one cluster containing the world.
func _the_ground_is_estimated_from_the_points(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var truth := _ground_truth(main)
	var captured := await _one_revolution(sensor, 60)
	if captured.is_empty():
		_check("the_ground_is_removed", false, "no revolution to measure")
		return
	var origin: Vector3 = (sensor as Node3D).global_transform * sensor.mount_offset
	var detector = DetectorScript.new()
	detector.detect(captured[0], origin)

	_check("a_dominant_low_plane_is_found", bool(detector.get_last_ground_found()),
		"found = %s" % str(detector.get_last_ground_found()))
	_check("the_estimated_plane_is_the_real_one",
		absf(float(detector.get_last_ground_height())) < 1.0,
		"estimated y = %.2f, world boundary at y = 0" % float(detector.get_last_ground_height()))
	var ground_hits: int = int(truth["ground"])
	var removed: int = int(detector.get_last_ground_point_count())
	var share := 100.0 * float(removed) / float(maxi(1, ground_hits))
	_check("nearly_every_ground_return_is_removed", share >= 95.0,
		"%d of a reference %d -> %.1f%%" % [removed, ground_hits, share])
	_check("more_than_two_other_objects_were_in_view", int(truth["objects"]) >= 3,
		"%d distinct non-ground colliders" % int(truth["objects"]))


## Clusters are real extended things, and carry no identity.
##
## "Extended" is the diagonal and two positive axes, NOT every axis: the rays
## that sample an axis-aligned building face are coplanar, so one extent is
## legitimately zero. Measured example from the discovery run:
## 0.0 x 13.9 x 19.2 m.
func _clusters_are_extended_things_with_no_labels(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var captured := await _one_revolution(sensor, 60)
	if captured.is_empty():
		_check("clusters_are_reported", false, "no revolution to measure")
		return
	var origin: Vector3 = (sensor as Node3D).global_transform * sensor.mount_offset
	var detector = DetectorScript.new()
	var clusters: Array = detector.detect(captured[0], origin)

	_check("clusters_are_reported", clusters.size() >= 3, "%d clusters" % clusters.size())
	if clusters.is_empty():
		return

	var degenerate: Array[String] = []
	var widest := 0.0
	for cluster in clusters:
		widest = maxf(widest, cluster.size.length())
		var positive := 0
		for extent in [cluster.size.x, cluster.size.y, cluster.size.z]:
			if float(extent) > 0.0:
				positive += 1
		if cluster.size.length() <= 0.0 or positive < 2:
			degenerate.append("%.1fx%.1fx%.1f" % [cluster.size.x, cluster.size.y, cluster.size.z])
	_check("every_cluster_is_an_extended_thing", degenerate.is_empty(),
		"collapsed: %s" % str(degenerate))
	# The world is about 200 m across. One cluster spanning half of it means the
	# ground came through and everything merged.
	_check("no_cluster_swallows_the_world", widest < 100.0,
		"widest diagonal %.1f m" % widest)

	var label_fields: Array[String] = []
	for property in (clusters[0] as Object).get_property_list():
		var field := str(property.get("name", "")).to_lower()
		if field in ["name", "class_name", "label", "category", "type", "collider"]:
			label_fields.append(field)
	_check("a_cluster_carries_no_identity", label_fields.is_empty(),
		"label-ish fields: %s" % str(label_fields))
	_check("a_cluster_reports_a_distance", float(clusters[0].distance) > 0.0,
		"%.1f m" % float(clusters[0].distance))


func _an_empty_cloud_detects_nothing() -> void:
	var detector = DetectorScript.new()
	var clusters: Array = detector.detect(PackedVector3Array(), Vector3.ZERO)
	_check("an_empty_cloud_detects_nothing", clusters.is_empty(),
		"%d clusters" % clusters.size())
	_check("an_empty_cloud_claims_no_ground", not bool(detector.get_last_ground_found()),
		"found = %s" % str(detector.get_last_ground_found()))
	await process_frame


## A sensor aimed at a wall with no floor in view must not invent one out of
## whichever points happen to be lowest.
func _a_cloud_with_no_floor_keeps_every_point() -> void:
	var detector = DetectorScript.new()
	# A thin vertical line of points: no band around any height holds a tenth
	# of them, so there is no dominant low plane to remove.
	var cloud := PackedVector3Array()
	for index in range(40):
		cloud.append(Vector3(5.0, 2.0 + float(index) * 1.0, 5.0))
	detector.detect(cloud, Vector3.ZERO)
	_check("a_cloud_with_no_floor_has_no_ground_removed",
		int(detector.get_last_ground_point_count()) == 0
			and not bool(detector.get_last_ground_found()),
		"removed %d, found = %s" % [
			int(detector.get_last_ground_point_count()),
			str(detector.get_last_ground_found()),
		])
	await process_frame


## One key, two meanings, driven by real input events.
##
## parse_input_event does not deliver immediately, so every press and release
## is settled before anything is read; four false readings came of not doing
## that.
func _the_key_taps_once_and_holds_continuously(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var input_node := main.get_node_or_null("HUD/LidarScanInput")
	_check("the_trigger_is_wired", input_node != null, str(input_node))
	_check("the_action_exists", InputMap.has_action("lidar_scan"),
		"lidar_scan = %s" % str(InputMap.has_action("lidar_scan")))
	if input_node == null:
		return
	_check("the_shipped_hold_threshold_is_a_quarter_second",
		is_equal_approx(float(input_node.hold_threshold_seconds), SHIPPED_HOLD_THRESHOLD),
		"%.2f s" % float(input_node.hold_threshold_seconds))

	# A tap, at the shipped threshold: down and straight back up.
	var before: int = int(sensor.get_completed_revolutions())
	await _tap()
	var frames := 0
	while frames < 90 and bool(sensor.call("is_scanning")):
		await physics_frame
		frames += 1
	_check("a_tap_turns_exactly_once",
		int(sensor.get_completed_revolutions()) - before == 1,
		"%d revolutions in %d frames" % [
			int(sensor.get_completed_revolutions()) - before, frames
		])
	_check("a_tap_does_not_latch_continuous", not bool(sensor.call("is_continuous")),
		"continuous = %s" % str(sensor.call("is_continuous")))

	# A hold, with the threshold lowered so headless frames can reach it.
	input_node.hold_threshold_seconds = TEST_HOLD_THRESHOLD
	before = int(sensor.get_completed_revolutions())
	_send_key(true)
	await _settle_input()
	var waited := 0
	while waited < 30 and not bool(input_node.call("is_hold_engaged")):
		await process_frame
		waited += 1
	_check("holding_engages_continuous", bool(sensor.call("is_continuous")),
		"engaged after %d frames" % waited)
	for _index in range(40):
		await physics_frame
	_check("holding_turns_more_than_once",
		int(sensor.get_completed_revolutions()) - before >= 2,
		"%d revolutions" % [int(sensor.get_completed_revolutions()) - before])

	_send_key(false)
	await _settle_input()
	_check("releasing_stops_asking", not bool(sensor.call("is_continuous")),
		"continuous = %s" % str(sensor.call("is_continuous")))
	var at_release: int = int(sensor.get_completed_revolutions())
	for _index in range(30):
		await physics_frame
	_check("releasing_leaves_at_most_one_revolution_in_flight",
		int(sensor.get_completed_revolutions()) - at_release <= 1,
		"%d trailing" % [int(sensor.get_completed_revolutions()) - at_release])
	input_node.hold_threshold_seconds = SHIPPED_HOLD_THRESHOLD

	# The settings menu carries its own controls; a key typed into it is the
	# menu's, not the drone's.
	var menu := main.get_node_or_null("HUD/SettingsMenu")
	if menu != null and menu.has_method("set_open"):
		menu.call("set_open", true)
		await _settle_input()
		before = int(sensor.get_completed_revolutions())
		await _tap()
		for _index in range(20):
			await physics_frame
		_check("the_key_is_the_menus_while_the_menu_is_open",
			int(sensor.get_completed_revolutions()) - before == 0,
			"%d revolutions" % [int(sensor.get_completed_revolutions()) - before])
		menu.call("set_open", false)
		await _settle_input()
	else:
		_check("the_settings_menu_is_present", false, "HUD/SettingsMenu missing")


## The panel reads the overlay rather than detecting again, so the list and the
## boxes can never disagree - and it reports geometry only.
func _the_panel_reports_geometry_and_nothing_else(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var overlay := main.get_node_or_null("LidarOverlay")
	var panel := main.get_node_or_null("HUD/LidarPanel")
	_check("the_overlay_is_wired", overlay != null, str(overlay))
	_check("the_panel_is_wired", panel != null, str(panel))
	if overlay == null or panel == null:
		return

	overlay.call("clear")
	await process_frame
	_check("the_panel_is_empty_before_a_scan",
		(panel.call("get_visible_lines") as Array).is_empty(),
		"%d rows" % (panel.call("get_visible_lines") as Array).size())

	sensor.call("request_revolution")
	var frames := 0
	while frames < 90 and (overlay.call("get_clusters") as Array).is_empty():
		await physics_frame
		frames += 1
	var clusters: Array = overlay.call("get_clusters")
	var lines: Array = panel.call("get_visible_lines")
	_check("the_panel_lists_what_was_found", lines.size() >= 3,
		"%d rows for %d clusters" % [lines.size(), clusters.size()])

	# The boxes are drawn from the same clusters: twelve edges, two vertices
	# each, so 24 vertices per cluster and nothing left over.
	var boxes := overlay.get_node_or_null("ClusterBoxes") as MeshInstance3D
	_check("the_boxes_exist", boxes != null, str(boxes))
	if boxes != null and boxes.mesh != null:
		var mesh := boxes.mesh as ImmediateMesh
		_check("the_boxes_are_one_surface", mesh.get_surface_count() == 1,
			"%d surfaces" % mesh.get_surface_count())
		if mesh.get_surface_count() == 1:
			var vertices: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
			_check("every_cluster_gets_twelve_edges",
				vertices.size() == clusters.size() * 24,
				"%d vertices for %d clusters" % [vertices.size(), clusters.size()])
		_check("the_boxes_are_drawn_in_world_space", boxes.top_level,
			"top_level = %s" % str(boxes.top_level))

	var named: Array[String] = []
	for line in lines:
		var lowered := str(line).to_lower()
		for word in ["building", "tree", "car", "helipad", "ground", "bina", "ağaç", "araç", "zemin"]:
			if lowered.contains(word):
				named.append(str(line))
				break
	_check("no_row_names_an_object", named.is_empty(), "rows naming things: %s" % str(named))


# --- helpers


## The sensor, parked at the pose the plan's figures were measured at.
func _settled_sensor(main: Node) -> Node:
	var drone := main.get_node("Drone") as Node3D
	drone.global_position = PROBE_POSITION
	drone.velocity = Vector3.ZERO
	await physics_frame
	await physics_frame
	return drone.get_node("LidarSensor")


## One revolution, captured by appending to an array.
##
## An array, not a variable: a lambda captures a local BY VALUE, so assigning
## the cloud to an outer variable inside the handler leaves that variable empty
## and the wait spins out. That cost a run that printed PASS over an empty
## cloud before this gate existed.
func _one_revolution(sensor: Node, budget_frames: int) -> Array[PackedVector3Array]:
	var captured: Array[PackedVector3Array] = []
	var handler := func(points: PackedVector3Array) -> void: captured.append(points)
	sensor.connect("revolution_completed", handler)
	sensor.call("request_revolution")
	var frames := 0
	while frames < budget_frames and captured.is_empty():
		await physics_frame
		frames += 1
	sensor.disconnect("revolution_completed", handler)
	return captured


func _send_key(pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = KEY_L
	event.pressed = pressed
	Input.parse_input_event(event)


func _settle_input() -> void:
	for _index in range(3):
		await process_frame


func _tap() -> void:
	_send_key(true)
	await _settle_input()
	_send_key(false)
	await _settle_input()


## Which returns are ground, and how many distinct things are in view.
##
## Built from collider names, which is legitimate HERE and nowhere else: a gate
## needs an answer to measure the detector against, and the detector itself is
## never given one.
func _ground_truth(main: Node) -> Dictionary:
	var drone := main.get_node("Drone") as Node3D
	var sensor := drone.get_node("LidarSensor")
	var space := main.get_viewport().world_3d.direct_space_state
	var origin: Vector3 = (sensor as Node3D).global_transform * sensor.mount_offset
	var basis: Basis = (sensor as Node3D).global_transform.basis
	var exclude: Array[RID] = [(drone as CollisionObject3D).get_rid()]
	var ground := 0
	var others := {}
	var channels: int = sensor.channels
	var azimuths: int = sensor.azimuth_steps
	var low: float = sensor.vertical_fov_min_degrees
	var high: float = sensor.vertical_fov_max_degrees
	for channel in range(channels):
		var ratio := float(channel) / float(maxi(1, channels - 1))
		var pitch := deg_to_rad(low + (high - low) * ratio)
		for step in range(azimuths):
			var yaw := TAU * float(step) / float(azimuths)
			var direction := basis * Vector3(
				cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)
			)
			var query := PhysicsRayQueryParameters3D.create(
				origin, origin + direction * float(sensor.max_range_metres)
			)
			query.exclude = exclude
			var hit := space.intersect_ray(query)
			if hit.has("position"):
				var collider = hit.get("collider")
				var collider_name: String = collider.name if collider else "?"
				if collider_name == "Ground":
					ground += 1
				else:
					others[collider_name] = true
	return {"ground": ground, "objects": others.size()}


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-54s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])


func _finish() -> void:
	for failure in _failures:
		printerr("FAIL: ", failure)
	print("LIDAR_UNIT_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size()
	])
	quit(0 if _failures.is_empty() else 1)
