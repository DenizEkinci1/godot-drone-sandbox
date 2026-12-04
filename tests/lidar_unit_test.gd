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
## The sensor scans what the FPV camera sees. This gate checks that three ways,
## each independent of the others: the sensor's pose and field ARE the camera's
## (read off the Camera3D itself, not off the rig's exports); every point it
## returns lies inside the camera's view cone, at the default tilt and at a
## steep one; and what it sees depends on where the drone is facing.
##
## The ground truth for "which returns are ground" and "which object a return
## belongs to" is built here from colliders, and only here. The gate casts its
## own grid through the camera's view and labels each hit; it first proves that
## grid returns exactly the sensor's cloud, so the labels are the sensor's
## points' labels. The detector never sees them: a detector reading colliders
## would be reporting the scene graph rather than the sensor.

const ShippedScene := preload("res://tests/shipped_scene.gd")
const DetectorScript := preload("res://scripts/lidar_cluster_detector.gd")

## The pose the measured figures in the plan were taken at. Fixed rather than
## wherever the drone spawns, so the numbers below mean something across runs.
const PROBE_POSITION := Vector3(20.0, 18.0, 20.0)

## Drone hull radius is 0.85 m; nothing the sensor returns may be inside it.
const HULL_CLEARANCE := 1.0

## Kriter 9: the camera's cone, 128 x 48, in six frames.
const SHIPPED_COLUMNS := 128
const SHIPPED_ROWS := 48
const SHIPPED_SCAN_FRAMES := 6

## A tilt far enough from the default that the two cones barely overlap: at
## -12 the 95-degree field spans +35.5 to -59.5 degrees, at -60 it spans -12.5
## to -107.5. A sensor that did not follow the camera would put most of its
## points outside the tilted cone.
const TILTED_PITCH := -60.0

## Slack on the cone boundary, in tangent units (about 0.06 degrees at the
## centre). The outermost rays sit half a cell inside the boundary, so a point
## outside by more than this was not cast through the camera's view.
const CONE_SLACK := 0.001

## The headings the plan's per-heading figures were measured at.
const HEADINGS: Array[float] = [0.0, 90.0, 180.0, 270.0]

## Opposite headings cannot share most of what they see: the cone is 125.5
## degrees wide, so the cones at 0 and 180 do not overlap at all. Anything both
## see is something wide enough to reach into both. A 360-degree scanner sees
## the same set from every heading, which is a share of 1.0.
const MAX_SHARED_OPPOSITE := 0.5

## Kriter 10.
const GROUND_RECALL_TARGET := 95.0
## Kriter 13: real objects' points removed as ground, at most this share.
const MAX_FALSE_GROUND_REMOVAL := 2.0

## Kriter 14: of the rows the panel shows, at least this many are distinct
## objects - or every row, when it shows fewer.
const MIN_DISTINCT_ROWS := 7

## Kriter 15: a car standing clear of other bodies gets a cluster at least this
## pure, at each of these distances.
const MIN_CAR_PURITY := 0.8
const CAR_DISTANCES: Array[float] = [10.0, 15.0, 20.0, 30.0]
## Height above the car the drone looks from, as in the measurement (record 31).
const CAR_VIEW_HEIGHT := 6.0

## How far the sensor's cloud may sit from the gate's own grid. The drone is
## parked with no gravity and no velocity, so the two casts are the same rays.
const SAME_RAY_TOLERANCE := 0.001

const SHIPPED_HOLD_THRESHOLD := 0.25
## Lowered for the hold case only. Headless frames run far faster than real
## time, so a wall-clock threshold of 0.25 s is unreachable in a few frames.
## The shipped value is asserted separately, or this gate would be measuring
## the figure it eased for itself.
const TEST_HOLD_THRESHOLD := 0.01

var _failures: Array[String] = []
var _checks := 0


func _initialize() -> void:
	var main := ShippedScene.instantiate()
	root.add_child(main)
	await physics_frame
	await physics_frame

	await _the_sensor_scans_from_the_cameras_view(main)
	await _one_scan_covers_the_cone_once(main)
	await _the_cloud_is_exactly_the_cameras_grid(main)
	await _every_point_is_inside_the_cameras_cone(main)
	await _what_is_seen_depends_on_the_heading(main)
	await _the_sensor_never_returns_its_own_hull(main)
	await _the_hull_is_excluded_when_it_is_in_the_way(main)
	await _a_waiting_cloud_is_replaced_by_a_newer_one(main)
	await _a_queued_request_cannot_pile_up(main)
	await _the_grid_sits_at_cell_centres(main)
	await _the_ground_is_removed_point_by_point(main)
	await _the_panel_lists_distinct_objects_nearest_first(main)
	await _a_car_standing_clear_gets_its_own_cluster(main)
	await _clusters_are_extended_things_with_no_labels(main)
	await _an_empty_cloud_detects_nothing()
	await _a_cloud_with_no_floor_keeps_every_point()
	await _the_key_taps_once_and_holds_continuously(main)
	await _a_hold_ends_even_when_its_release_is_lost(main)
	await _the_panel_reports_geometry_and_nothing_else(main)

	_finish()


## The sensor's pose and field are the camera's, read off the Camera3D.
##
## Not off the rig's exports alone: the camera is what the player sees, and a
## rig that exported 95 degrees while its camera drew something else would let
## a check against the exports pass over a sensor scanning the wrong cone.
func _the_sensor_scans_from_the_cameras_view(main: Node) -> void:
	var drone := main.get_node("Drone") as Node3D
	var sensor := drone.get_node_or_null("LidarSensor")
	var rig := drone.get_node_or_null("VisualPivot/FpvRig") as Node3D
	var camera := drone.get_node_or_null(
		"VisualPivot/FpvRig/FpvViewport/FpvCamera"
	) as Camera3D
	_check("the_sensor_exists", sensor != null, "Drone/LidarSensor = %s" % str(sensor))
	_check("the_fpv_camera_exists", rig != null and camera != null,
		"rig = %s, camera = %s" % [str(rig), str(camera)])
	if sensor == null or rig == null or camera == null:
		return
	_check("the_sensor_reads_the_fpv_rig",
		sensor.get_node_or_null(sensor.fpv_rig_path) == rig,
		"fpv_rig_path = %s" % str(sensor.fpv_rig_path))

	await _settled_sensor(main)
	# The camera is posed in the rig's _process. process_frame fires BEFORE the
	# nodes' _process, so the first await resumes ahead of the rig and the camera
	# still holds its previous pose; the second resumes after it has run.
	await process_frame
	await process_frame
	var view: Transform3D = sensor.call("get_view_transform")
	_check("the_sensor_pose_is_the_cameras_pose",
		view.is_equal_approx(camera.global_transform),
		"sensor at %s looking %s, camera at %s looking %s" % [
			str(view.origin), str(-view.basis.z),
			str(camera.global_transform.origin), str(-camera.global_transform.basis.z),
		])

	# fpv_fov is vertical only because the camera keeps its height; pin that
	# rather than assume it, since it decides which tangent is which.
	_check("the_camera_field_is_vertical", camera.keep_aspect == Camera3D.KEEP_HEIGHT,
		"keep_aspect = %d" % camera.keep_aspect)
	var viewport := camera.get_viewport() as SubViewport
	var tangent_v := tan(deg_to_rad(camera.fov) * 0.5)
	var tangent_h := tangent_v * float(viewport.size.x) / float(viewport.size.y)
	var tangents: Vector2 = sensor.call("get_frustum_tangents")
	_check("the_sensor_field_is_the_cameras_field",
		is_equal_approx(tangents.x, tangent_h) and is_equal_approx(tangents.y, tangent_v),
		"sensor %.4f x %.4f, camera %.4f x %.4f (fov %.1f, %dx%d)" % [
			tangents.x, tangents.y, tangent_h, tangent_v, camera.fov,
			viewport.size.x, viewport.size.y,
		])


## Kriter 9: one scan is the whole cone once, 128 x 48, in six frames.
func _one_scan_covers_the_cone_once(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	_check("the_shipped_grid_is_128_by_48",
		int(sensor.columns) == SHIPPED_COLUMNS and int(sensor.rows) == SHIPPED_ROWS,
		"%d x %d" % [int(sensor.columns), int(sensor.rows)])
	_check("the_shipped_scan_takes_six_frames",
		int(sensor.scan_frames) == SHIPPED_SCAN_FRAMES,
		"scan_frames = %d" % int(sensor.scan_frames))
	var captured := await _one_scan(sensor, 60)
	_check("a_scan_completes", captured.size() == 1, "%d scans" % captured.size())
	if captured.is_empty():
		return
	var expected: int = int(sensor.columns) * int(sensor.rows)
	_check("a_scan_casts_every_ray_once",
		int(sensor.get_last_ray_count()) == expected,
		"%d rays for %d columns x %d rows" % [
			int(sensor.get_last_ray_count()), int(sensor.columns), int(sensor.rows),
		])
	_check("a_scan_takes_the_configured_frames",
		int(sensor.get_last_scan_slice_count()) == int(sensor.scan_frames),
		"%d slices for scan_frames = %d" % [
			int(sensor.get_last_scan_slice_count()), int(sensor.scan_frames),
		])
	_check("a_scan_returns_a_usable_cloud", captured[0].size() > 1000,
		"%d points" % captured[0].size())


## The sensor's cloud is the gate's own grid through the camera, point for point.
##
## This is what makes every label below the sensor's own: the gate's grid is
## built from the camera's pose and the camera's field, and returns the same
## points in the same order.
func _the_cloud_is_exactly_the_cameras_grid(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var captured := await _one_scan(sensor, 60)
	if captured.is_empty():
		_check("the_cloud_is_exactly_the_cameras_grid", false, "no scan to measure")
		return
	var truth := _labelled_cone(main)
	_check("the_cloud_is_exactly_the_cameras_grid",
		_same_points(captured[0], truth["points"]),
		_difference(captured[0], truth["points"]))


## Kriter 11, first half: every returned point lies inside the camera's cone,
## at the default tilt and at a steep one.
##
## The steep tilt is what proves the sensor FOLLOWS the camera rather than
## having been built facing the default direction: the two cones barely
## overlap, so most of a scan that ignored the tilt would land outside.
func _every_point_is_inside_the_cameras_cone(main: Node) -> void:
	var rig := main.get_node("Drone/VisualPivot/FpvRig")
	var pitch_was := float(rig.fpv_pitch_degrees)
	var default_cone: Transform3D = Transform3D.IDENTITY
	var default_cloud := PackedVector3Array()
	for pitch in [pitch_was, TILTED_PITCH]:
		rig.fpv_pitch_degrees = pitch
		var sensor := await _settled_sensor(main)
		var captured := await _one_scan(sensor, 60)
		if captured.is_empty():
			_check("every_point_is_inside_the_cone_at_%d" % int(pitch), false, "no scan")
			continue
		var view: Transform3D = rig.call("get_view_transform")
		var tangents: Vector2 = sensor.call("get_frustum_tangents")
		var outside := _outside_cone(captured[0], view, tangents)
		_check("every_point_is_inside_the_cone_at_%d_degrees" % int(pitch),
			outside == 0,
			"%d of %d points outside the cone" % [outside, captured[0].size()])
		if is_equal_approx(pitch, pitch_was):
			default_cone = view
			default_cloud = captured[0]
		else:
			var tangents_default: Vector2 = sensor.call("get_frustum_tangents")
			var tilted_outside_default := _outside_cone(captured[0], default_cone, tangents_default)
			var default_outside_tilted := _outside_cone(default_cloud, view, tangents)
			var share := float(tilted_outside_default) / float(maxi(1, captured[0].size()))
			_check("tilting_the_camera_tilts_the_scan", share > 0.25,
				"%.0f%% of the %d-degree scan lies outside the %d-degree cone; %.0f%% the other way" % [
					100.0 * share, int(pitch), int(pitch_was),
					100.0 * float(default_outside_tilted) / float(maxi(1, default_cloud.size())),
				])
	rig.fpv_pitch_degrees = pitch_was
	await physics_frame


## Kriter 11, second half: what the sensor sees depends on where it faces.
##
## Objects are counted by collider identity from the gate's own labelled grid,
## which is first proven equal to the sensor's cloud at every heading.
func _what_is_seen_depends_on_the_heading(main: Node) -> void:
	var seen: Array[Dictionary] = []
	var counts: Array[String] = []
	var identical := true
	var fewest_clusters := 1 << 30
	for heading in HEADINGS:
		var sensor := await _settled_sensor(main, heading)
		var captured := await _one_scan(sensor, 60)
		if captured.is_empty():
			_check("a_scan_completes_at_heading_%d" % int(heading), false, "no scan")
			return
		var truth := _labelled_cone(main)
		if not _same_points(captured[0], truth["points"]):
			identical = false
		seen.append(truth["objects"])
		var detector = DetectorScript.new()
		var clusters: Array = detector.detect(captured[0], sensor.call("get_last_scan_origin"))
		fewest_clusters = mini(fewest_clusters, clusters.size())
		counts.append("%d: %d objects, %d clusters" % [
			int(heading), (truth["objects"] as Dictionary).size(), clusters.size()
		])
	await _settled_sensor(main)

	_check("the_cloud_is_the_cameras_grid_at_every_heading", identical, str(counts))
	var ahead_behind := _shared_share(seen[0], seen[2])
	var left_right := _shared_share(seen[1], seen[3])
	_check("opposite_headings_see_different_things",
		ahead_behind < MAX_SHARED_OPPOSITE and left_right < MAX_SHARED_OPPOSITE,
		"shared 0/180 %.2f, 90/270 %.2f | %s" % [ahead_behind, left_right, str(counts)])
	# Kriter 8 at every heading, not only the one the plan was first measured at.
	_check("every_heading_finds_three_clusters", fewest_clusters >= 3,
		"fewest %d" % fewest_clusters)


## Nothing the sensor returns is on or inside its own hull.
##
## This alone does not prove the hull is excluded: the lens sits INSIDE the
## hull collider (0.52 m forward of its centre, radius 0.85 m), and a ray that
## starts inside a shape passes out of it by default, so from the lens the
## hull is never hit either way. The next check puts the hull in the way.
func _the_sensor_never_returns_its_own_hull(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var captured := await _one_scan(sensor, 60)
	if captured.is_empty():
		_check("the_cloud_clears_the_hull", false, "no scan to measure")
		return
	var origin: Vector3 = sensor.call("get_last_scan_origin")
	var lens: Vector3 = (sensor.call("get_view_transform") as Transform3D).origin
	_check("the_scan_is_cast_from_the_lens", origin.is_equal_approx(lens),
		"scan origin %s, lens %s" % [str(origin), str(lens)])
	var inside := 0
	var nearest := INF
	for point in captured[0]:
		var distance := origin.distance_to(point)
		nearest = minf(nearest, distance)
		if distance < HULL_CLEARANCE:
			inside += 1
	_check("the_cloud_clears_the_hull", inside == 0,
		"%d points within %.1f m, nearest %.2f m" % [inside, HULL_CLEARANCE, nearest])


## Korunan 2: the hull is excluded, measured where it is actually in the way.
##
## The lens is raised above the body and pointed straight down - the pose of
## the very first probe, which returned "Drone @ 23.2m" and nothing else before
## the exclusion existed. The gate's own unexcluded ray proves the hull is in
## the path; the sensor must then see past it.
func _the_hull_is_excluded_when_it_is_in_the_way(main: Node) -> void:
	var drone := main.get_node("Drone") as CharacterBody3D
	var rig := drone.get_node("VisualPivot/FpvRig") as Node3D
	var position_was := rig.position
	var pitch_was := float(rig.fpv_pitch_degrees)
	rig.position = Vector3(0.0, 1.5, 0.0)
	rig.fpv_pitch_degrees = -89.0
	var sensor := await _settled_sensor(main)
	var view: Transform3D = rig.call("get_view_transform")
	var space := main.get_viewport().world_3d.direct_space_state
	var probe := PhysicsRayQueryParameters3D.create(view.origin, view.origin - view.basis.z * 10.0)
	var blocked = space.intersect_ray(probe).get("collider")
	_check("the_hull_is_in_the_way_of_a_lens_above_it", blocked == drone,
		"an unexcluded ray straight down stops on %s" % str(blocked))
	var captured := await _one_scan(sensor, 60)
	var on_hull := 0
	var centre := drone.global_position
	if not captured.is_empty():
		for point in captured[0]:
			var offset := point - centre
			if Vector2(offset.x, offset.z).length() <= 0.86 and absf(offset.y) <= 0.16:
				on_hull += 1
	_check("the_sensor_sees_past_its_own_hull",
		not captured.is_empty() and captured[0].size() > 0 and on_hull == 0,
		"%d of %d points on the hull" % [
			on_hull, 0 if captured.is_empty() else captured[0].size(),
		])
	rig.position = position_was
	rig.fpv_pitch_degrees = pitch_was
	await _settled_sensor(main)


## A cloud that arrives while a detection runs waits; a newer one replaces it,
## and the newest is the one detected last - so the boxes left on screen are
## the last scan's (review finding R2-04: this path ran in no gate).
##
## Driven through the sensor's own signal, three clouds in one frame: the first
## starts a detection, the second waits, the third replaces the second. Within
## one frame the first cannot have been collected, so this is deterministic.
func _a_waiting_cloud_is_replaced_by_a_newer_one(main: Node) -> void:
	var overlay := main.get_node("LidarOverlay")
	var sensor := await _settled_sensor(main)
	var captured := await _one_scan(sensor, 60)
	var frames := 0
	while frames < 120 and bool(overlay.call("is_detecting")):
		await physics_frame
		frames += 1
	if captured.is_empty():
		_check("a_newer_cloud_replaces_a_waiting_one", false, "no scan to replay")
		return
	var full: PackedVector3Array = captured[0]
	var waiting := full.slice(0, full.size() / 2)
	var newest := full.slice(0, full.size() / 3)
	var detections_before := int(overlay.call("get_detection_count"))
	var replaced_before := int(overlay.call("get_replaced_cloud_count"))
	sensor.emit_signal("scan_completed", full)
	sensor.emit_signal("scan_completed", waiting)
	sensor.emit_signal("scan_completed", newest)
	var busy := bool(overlay.call("is_detecting"))
	frames = 0
	while frames < 120 and bool(overlay.call("is_detecting")):
		await physics_frame
		frames += 1
	var detections := int(overlay.call("get_detection_count")) - detections_before
	var replaced := int(overlay.call("get_replaced_cloud_count")) - replaced_before
	_check("a_newer_cloud_replaces_a_waiting_one",
		busy and replaced == 1 and detections == 2
			and int(overlay.call("get_last_cloud_size")) == newest.size(),
		"busy %s, %d replaced, %d detected, last shown %d points (newest %d)" % [
			str(busy), replaced, detections, int(overlay.call("get_last_cloud_size")),
			newest.size(),
		])


## A hold ends when the key comes up, even if this node never sees the
## release: delivered while the settings menu was open, or lost altogether
## (review finding R2-02 - continuous scanning stayed on for good).
func _a_hold_ends_even_when_its_release_is_lost(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var input_node := main.get_node("HUD/LidarScanInput")
	var menu := main.get_node("HUD/SettingsMenu")
	input_node.hold_threshold_seconds = TEST_HOLD_THRESHOLD

	# Held, then the menu opens, then the key comes up while it is open.
	_send_key(true)
	await _settle_input()
	await _wait_for_hold(input_node)
	var engaged := bool(sensor.call("is_continuous"))
	menu.call("set_open", true)
	await _settle_input()
	_send_key(false)
	await _settle_input()
	_check("a_release_while_the_menu_is_open_ends_the_hold",
		engaged and not bool(sensor.call("is_continuous")),
		"engaged %s, continuous after release %s" % [
			str(engaged), str(sensor.call("is_continuous")),
		])
	menu.call("set_open", false)
	await _settle_input()

	# Held, then the key state drops with no event at all.
	_send_key(true)
	await _settle_input()
	await _wait_for_hold(input_node)
	engaged = bool(sensor.call("is_continuous"))
	Input.action_release("lidar_scan")
	await _settle_input()
	_check("a_lost_release_still_ends_the_hold",
		engaged and not bool(sensor.call("is_continuous")),
		"engaged %s, continuous after the key dropped %s" % [
			str(engaged), str(sensor.call("is_continuous")),
		])
	_send_key(false)
	await _settle_input()
	input_node.hold_threshold_seconds = SHIPPED_HOLD_THRESHOLD
	for _index in range(12):
		await physics_frame


func _wait_for_hold(input_node: Node) -> void:
	var waited := 0
	while waited < 30 and not bool(input_node.call("is_hold_engaged")):
		await process_frame
		waited += 1


## A mashed key must not turn into seconds of scanning.
func _a_queued_request_cannot_pile_up(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var before: int = int(sensor.get_completed_scans())
	for _index in range(5):
		sensor.call("request_scan")
	var frames := 0
	while frames < 90 and bool(sensor.call("is_scanning")):
		await physics_frame
		frames += 1
	var scans: int = int(sensor.get_completed_scans()) - before
	_check("five_requests_do_not_become_five_scans", scans <= 2,
		"%d scans in %d frames" % [scans, frames])
	_check("the_queue_cap_is_one", int(sensor.MAX_PENDING_SCANS) == 1,
		"MAX_PENDING_SCANS = %d" % int(sensor.MAX_PENDING_SCANS))


## Rays go through cell centres: a one-cell grid looks straight down the view
## axis, and the outermost rays sit half a cell inside the cone's edge rather
## than on it.
func _the_grid_sits_at_cell_centres(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var single := float(sensor.call("_grid_coordinate", 0, 1))
	_check("a_single_ray_looks_down_the_view_axis", is_zero_approx(single),
		"coordinate %.4f" % single)
	var first := float(sensor.call("_grid_coordinate", 0, SHIPPED_COLUMNS))
	var last := float(sensor.call("_grid_coordinate", SHIPPED_COLUMNS - 1, SHIPPED_COLUMNS))
	_check("the_outer_rays_sit_half_a_cell_inside_the_edge",
		is_equal_approx(first, -last) and is_equal_approx(last, 1.0 - 1.0 / float(SHIPPED_COLUMNS)),
		"first %.5f, last %.5f" % [first, last])


## Kriter 10: the ground is found from the cloud and taken out of it, measured
## POINT BY POINT.
##
## A count is not enough: removing every point would pass a count. So each
## point's label is known (from the gate's grid, proven equal to the sensor's),
## and the measure is which ground points went - recall - and which non-ground
## points went with them - false removal (Kriter 13). The helipad lying on the
## ground is checked by itself: the first band, 0.60 m, removed it as ground.
func _the_ground_is_removed_point_by_point(main: Node) -> void:
	await _settled_sensor(main)
	var truth := _labelled_cone(main)
	var points: PackedVector3Array = truth["points"]
	var is_ground: Array[bool] = truth["ground"]
	var owners: Array[int] = truth["owners"]
	var ground_pad := main.get_node("Helipad")
	var detector = DetectorScript.new()
	var standing: PackedVector3Array = detector.remove_ground(points)

	_check("a_dominant_low_plane_is_found", bool(detector.get_last_ground_found()),
		"found = %s" % str(detector.get_last_ground_found()))
	_check("the_estimated_plane_is_the_real_one",
		absf(float(detector.get_last_ground_height())) < 1.0,
		"estimated y = %.2f, world boundary at y = 0" % float(detector.get_last_ground_height()))

	var left := {}
	for point in standing:
		left[point] = int(left.get(point, 0)) + 1
	var ground_total := 0
	var ground_removed := 0
	var other_total := 0
	var other_removed := 0
	var pad_deck := 0
	var pad_deck_removed := 0
	var pad_rim_removed := 0
	for index in range(points.size()):
		var point := points[index]
		var removed := true
		if int(left.get(point, 0)) > 0:
			left[point] = int(left[point]) - 1
			removed = false
		if is_ground[index]:
			ground_total += 1
			if removed:
				ground_removed += 1
		else:
			other_total += 1
			if removed:
				other_removed += 1
			if _belongs_to(owners[index], ground_pad):
				if point.y > float(detector.ground_band_metres):
					pad_deck += 1
					if removed:
						pad_deck_removed += 1
				elif removed:
					pad_rim_removed += 1
	var recall := 100.0 * float(ground_removed) / float(maxi(1, ground_total))
	var false_removal := 100.0 * float(other_removed) / float(maxi(1, other_total))
	_check("nearly_every_ground_point_is_removed", recall >= GROUND_RECALL_TARGET,
		"%d of %d ground points -> %.1f%% (target %.0f%%)" % [
			ground_removed, ground_total, recall, GROUND_RECALL_TARGET,
		])
	_check("few_real_object_points_are_removed_as_ground",
		false_removal <= MAX_FALSE_GROUND_REMOVAL,
		"%d of %d non-ground points -> %.1f%% (limit %.0f%%)" % [
			other_removed, other_total, false_removal, MAX_FALSE_GROUND_REMOVAL,
		])
	# The pad's collider is 0.2 m tall, so its deck stands above the band and the
	# lowest 0.15 m of its rim cannot be told from the ground by height. What
	# must not happen is what 0.60 m did: the deck going as ground, and the pad
	# vanishing from the result.
	var clusters: Array = DetectorScript.new().detect(points, view_origin(main))
	var owner_of := _owner_lookup(truth)
	var pad_found := false
	for cluster in clusters:
		if _belongs_to(_majority_owner(cluster.points, owner_of), ground_pad):
			pad_found = true
	_check("the_helipad_on_the_ground_is_not_removed_as_ground",
		pad_deck > 0 and pad_deck_removed == 0 and pad_found,
		"deck: %d of %d points removed; rim points inside the band removed: %d; still an object: %s" % [
			pad_deck_removed, pad_deck, pad_rim_removed, str(pad_found),
		])
	_check("the_removal_is_consistent_with_its_count",
		ground_removed + other_removed == int(detector.get_last_ground_point_count()),
		"%d + %d vs reported %d" % [
			ground_removed, other_removed, int(detector.get_last_ground_point_count()),
		])
	_check("more_than_two_other_objects_were_in_view",
		(truth["objects"] as Dictionary).size() >= 3,
		"%d distinct non-ground colliders" % (truth["objects"] as Dictionary).size())


## Clusters are real extended things, and carry no identity.
##
## "Extended" is the diagonal and two positive axes, NOT every axis: the rays
## that sample an axis-aligned building face are coplanar, so one extent is
## legitimately zero. Measured example from the discovery run:
## 0.0 x 13.9 x 19.2 m.
func _clusters_are_extended_things_with_no_labels(main: Node) -> void:
	var sensor := await _settled_sensor(main)
	var captured := await _one_scan(sensor, 60)
	if captured.is_empty():
		_check("clusters_are_reported", false, "no scan to measure")
		return
	var detector = DetectorScript.new()
	var clusters: Array = detector.detect(captured[0], sensor.call("get_last_scan_origin"))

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
	var before: int = int(sensor.get_completed_scans())
	await _tap()
	var frames := 0
	while frames < 90 and bool(sensor.call("is_scanning")):
		await physics_frame
		frames += 1
	_check("a_tap_scans_exactly_once",
		int(sensor.get_completed_scans()) - before == 1,
		"%d scans in %d frames" % [int(sensor.get_completed_scans()) - before, frames])
	_check("a_tap_does_not_latch_continuous", not bool(sensor.call("is_continuous")),
		"continuous = %s" % str(sensor.call("is_continuous")))

	# A hold, with the threshold lowered so headless frames can reach it.
	input_node.hold_threshold_seconds = TEST_HOLD_THRESHOLD
	before = int(sensor.get_completed_scans())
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
	_check("holding_scans_more_than_once",
		int(sensor.get_completed_scans()) - before >= 2,
		"%d scans" % [int(sensor.get_completed_scans()) - before])

	_send_key(false)
	await _settle_input()
	_check("releasing_stops_asking", not bool(sensor.call("is_continuous")),
		"continuous = %s" % str(sensor.call("is_continuous")))
	var at_release: int = int(sensor.get_completed_scans())
	for _index in range(30):
		await physics_frame
	_check("releasing_leaves_at_most_one_scan_in_flight",
		int(sensor.get_completed_scans()) - at_release <= 1,
		"%d trailing" % [int(sensor.get_completed_scans()) - at_release])
	input_node.hold_threshold_seconds = SHIPPED_HOLD_THRESHOLD

	# The settings menu carries its own controls; a key typed into it is the
	# menu's, not the drone's.
	var menu := main.get_node_or_null("HUD/SettingsMenu")
	if menu != null and menu.has_method("set_open"):
		menu.call("set_open", true)
		await _settle_input()
		before = int(sensor.get_completed_scans())
		await _tap()
		for _index in range(20):
			await physics_frame
		_check("the_key_is_the_menus_while_the_menu_is_open",
			int(sensor.get_completed_scans()) - before == 0,
			"%d scans" % [int(sensor.get_completed_scans()) - before])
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

	await _scan_and_detect(sensor, overlay)
	var clusters: Array = overlay.call("get_clusters")
	var lines: Array = panel.call("get_visible_lines")
	_check("the_panel_lists_what_was_found", lines.size() >= 3,
		"%d rows for %d clusters" % [lines.size(), clusters.size()])
	_check("detection_runs_off_the_main_thread",
		bool(overlay.call("get_last_detect_off_main_thread")),
		"off main thread = %s" % str(overlay.call("get_last_detect_off_main_thread")))

	# Distances are measured from the lens the rays left, not from the sensor
	# node at the hull centre half a metre behind it (review finding LIDAR-06).
	var lens: Vector3 = sensor.call("get_last_scan_origin")
	var hull: Vector3 = (sensor as Node3D).global_transform.origin
	var misplaced := 0
	for cluster in clusters:
		if not is_equal_approx(float(cluster.distance), lens.distance_to(cluster.centre)):
			misplaced += 1
	_check("distances_are_measured_from_the_lens", misplaced == 0 and lens.distance_to(hull) > 0.3,
		"%d of %d clusters measured elsewhere; lens is %.2f m from the sensor node" % [
			misplaced, clusters.size(), lens.distance_to(hull),
		])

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


## Kriter 14: the panel lists the nearest object first, and its rows are
## distinct objects - measured against which object each row's points came
## from, at the four reference headings.
##
## Ownership is by MEMBERSHIP: the object most of a cluster's own points belong
## to. A box-containment test was tried first and misread the scene - neighbour
## boxes overlap, and a car seen side-on is a thin slice whose box does not
## contain its own centre (record 30).
func _the_panel_lists_distinct_objects_nearest_first(main: Node) -> void:
	var overlay := main.get_node("LidarOverlay")
	var panel := main.get_node("HUD/LidarPanel")
	var summary: Array[String] = []
	var distinct_ok := true
	var non_building_ok := true
	var nearest_first := true
	for heading in HEADINGS:
		var sensor := await _settled_sensor(main, heading)
		var cloud := await _scan_and_detect(sensor, overlay)
		var truth := _labelled_cone(main)
		if not _same_points(cloud, truth["points"]):
			distinct_ok = false
			summary.append("%d: labels do not match the cloud" % int(heading))
			continue
		var owner_of := _owner_lookup(truth, cloud)
		var clusters: Array = overlay.call("get_clusters")
		var lines: Array = panel.call("get_visible_lines")
		var shown := mini(lines.size(), clusters.size())
		var owners := {}
		var non_building := 0
		var previous := -1.0
		for index in range(shown):
			var cluster = clusters[index]
			var owner := _majority_owner(cluster.points, owner_of)
			owners[owner] = true
			var owner_node := instance_from_id(owner) as Node
			if owner_node != null and not str(owner_node.name).begins_with("Building"):
				non_building += 1
			if float(cluster.distance) < previous:
				nearest_first = false
			previous = float(cluster.distance)
		if owners.size() < mini(MIN_DISTINCT_ROWS, shown):
			distinct_ok = false
		if non_building < 1:
			non_building_ok = false
		summary.append("%d: %d rows, %d distinct, %d not buildings" % [
			int(heading), shown, owners.size(), non_building,
		])
	await _settled_sensor(main)
	_check("the_panel_lists_the_nearest_object_first", nearest_first, str(summary))
	_check("the_panel_rows_are_distinct_objects", distinct_ok,
		"at least %d distinct, or every row when fewer are shown | %s" % [
			MIN_DISTINCT_ROWS, str(summary),
		])
	_check("every_heading_lists_something_that_is_not_a_building", non_building_ok,
		str(summary))


## Kriter 15: a car standing clear of every other body gets a cluster of its
## own at 10, 15, 20 and 30 m, at least 80% pure by membership.
##
## "Clear" is decided from geometry, not from a list of names: a car whose
## bounding box is separated from every other body's by at least two voxel
## edges along some axis. Two points can only be voxel neighbours if they are
## less than two edges apart on EVERY axis, so a gap that wide cannot be
## bridged directly. A car closer than that to a wall may merge with it - the
## known limit of distance-based clustering - and is recorded, not failed.
func _a_car_standing_clear_gets_its_own_cluster(main: Node) -> void:
	var drone := main.get_node("Drone") as Node3D
	var edge: float = DetectorScript.new().cluster_voxel_metres
	var bodies := _body_boxes(main)
	var cars: Array[Node3D] = []
	var clear := {}
	var clearances: Array[String] = []
	for car in main.get_node("Cars").get_children():
		var gap := INF
		var nearest := ""
		for body in bodies:
			if body == car:
				continue
			var separation := _box_separation(bodies[car], bodies[body])
			if separation < gap:
				gap = separation
				nearest = str(body.name)
		clearances.append("%s %.1f m from %s" % [car.name, gap, nearest])
		cars.append(car as Node3D)
		clear[car] = gap >= 2.0 * edge
	print("  NOTE car clearances (clear at %.1f m or more): %s" % [2.0 * edge, str(clearances)])
	var clear_count := 0
	for car in cars:
		if clear[car]:
			clear_count += 1
	_check("enough_cars_stand_clear_to_measure", clear_count >= 2,
		"%d cars clear of other bodies" % clear_count)

	var passed := 0
	var total := 0
	var misses: Array[String] = []
	var recorded: Array[String] = []
	for car in cars:
		for distance in CAR_DISTANCES:
			var target := car.global_position
			var position := target + Vector3(distance, CAR_VIEW_HEIGHT, 0.0)
			var facing := target - position
			drone.global_position = position
			drone.rotation = Vector3(0.0, atan2(-facing.x, -facing.z), 0.0)
			drone.velocity = Vector3.ZERO
			await physics_frame
			await physics_frame
			var sensor := drone.get_node("LidarSensor")
			var captured := await _one_scan(sensor, 60)
			if clear[car]:
				total += 1
			if captured.is_empty():
				misses.append("%s %.0f m: no scan" % [car.name, distance])
				continue
			var truth := _labelled_cone(main)
			if not _same_points(captured[0], truth["points"]):
				misses.append("%s %.0f m: labels do not match the cloud" % [car.name, distance])
				continue
			var owner_of := _owner_lookup(truth, captured[0])
			var clusters: Array = DetectorScript.new().detect(
				captured[0], sensor.call("get_last_scan_origin")
			)
			var car_id := car.get_instance_id()
			var best_hits := 0
			var best_size := 0
			for cluster in clusters:
				var hits := 0
				for point in cluster.points:
					if int(owner_of.get(point, 0)) == car_id:
						hits += 1
				if hits > best_hits:
					best_hits = hits
					best_size = int(cluster.point_count)
			var purity := float(best_hits) / float(maxi(1, best_size))
			var own := best_hits > 0 and purity >= MIN_CAR_PURITY
			var line := "%s %.0f m: %d car points in a %d-point cluster (%.0f%%)" % [
				car.name, distance, best_hits, best_size, purity * 100.0,
			]
			if not clear[car]:
				# Near another body: the known limit. Recorded, not failed.
				recorded.append(line + (" own" if own else " merged"))
				continue
			if own:
				passed += 1
			else:
				misses.append(line)
	await _settled_sensor(main)
	print("  NOTE cars near another body (known limit): %s" % str(recorded))
	_check("a_car_standing_clear_gets_its_own_cluster", total > 0 and passed == total,
		"%d of %d cases at least %.0f%% pure; misses %s" % [
			passed, total, MIN_CAR_PURITY * 100.0, str(misses),
		])


# --- helpers


## The sensor, parked at the pose the plan's figures were measured at, facing
## the given heading. The drone has no gravity and is given no velocity, so it
## stays exactly here for the whole scan.
func _settled_sensor(main: Node, heading_degrees: float = 0.0) -> Node:
	var drone := main.get_node("Drone") as Node3D
	drone.global_position = PROBE_POSITION
	drone.rotation = Vector3(0.0, deg_to_rad(heading_degrees), 0.0)
	drone.velocity = Vector3.ZERO
	await physics_frame
	await physics_frame
	return drone.get_node("LidarSensor")


## One scan, captured by appending to an array.
##
## An array, not a variable: a lambda captures a local BY VALUE, so assigning
## the cloud to an outer variable inside the handler leaves that variable empty
## and the wait spins out. That cost a run that printed PASS over an empty
## cloud before this gate existed.
func _one_scan(sensor: Node, budget_frames: int) -> Array[PackedVector3Array]:
	var captured: Array[PackedVector3Array] = []
	var handler := func(points: PackedVector3Array) -> void: captured.append(points)
	sensor.connect("scan_completed", handler)
	sensor.call("request_scan")
	var frames := 0
	while frames < budget_frames and captured.is_empty():
		await physics_frame
		frames += 1
	sensor.disconnect("scan_completed", handler)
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


## The gate's own grid through the camera's view, with every hit labelled.
##
## Built from the CAMERA - its pose, its vertical field and its viewport's
## aspect - and from the sensor's grid size, which is the sensor's spec. Labels
## come from colliders, which is legitimate HERE and nowhere else: a gate needs
## an answer to measure the detector against, and the detector itself is never
## given one.
func _labelled_cone(main: Node) -> Dictionary:
	var drone := main.get_node("Drone") as Node3D
	var sensor := drone.get_node("LidarSensor")
	var rig := drone.get_node("VisualPivot/FpvRig")
	var ground_body := main.get_node("Ground")
	var space := main.get_viewport().world_3d.direct_space_state
	var view: Transform3D = rig.call("get_view_transform")
	var resolution: Vector2i = rig.fpv_resolution
	var tangent_v := tan(deg_to_rad(float(rig.fpv_fov)) * 0.5)
	var tangent_h := tangent_v * float(resolution.x) / float(resolution.y)
	var exclude: Array[RID] = [(drone as CollisionObject3D).get_rid()]
	var columns: int = sensor.columns
	var rows: int = sensor.rows
	var reach: float = sensor.max_range_metres

	var points := PackedVector3Array()
	var ground: Array[bool] = []
	var owners: Array[int] = []
	var objects := {}
	for column in range(columns):
		var x := (float(column) + 0.5) / float(columns) * 2.0 - 1.0
		for row in range(rows):
			var y := (float(row) + 0.5) / float(rows) * 2.0 - 1.0
			var direction := view.basis * Vector3(x * tangent_h, y * tangent_v, -1.0).normalized()
			var query := PhysicsRayQueryParameters3D.create(
				view.origin, view.origin + direction * reach
			)
			query.exclude = exclude
			var hit := space.intersect_ray(query)
			if not hit.has("position"):
				continue
			points.append(hit["position"])
			var collider = hit.get("collider")
			var on_ground: bool = collider == ground_body
			ground.append(on_ground)
			var id := 0 if collider == null else (collider as Object).get_instance_id()
			owners.append(id)
			if not on_ground and collider != null:
				objects[id] = true
	return {"points": points, "ground": ground, "owners": owners, "objects": objects}


## How many points lie outside the cone of the given view and field.
func _outside_cone(points: PackedVector3Array, view: Transform3D, tangents: Vector2) -> int:
	var to_camera := view.affine_inverse()
	var outside := 0
	for point in points:
		var local := to_camera * point
		var depth := -local.z
		if depth <= 0.0:
			outside += 1
			continue
		if absf(local.x / depth) > tangents.x + CONE_SLACK \
				or absf(local.y / depth) > tangents.y + CONE_SLACK:
			outside += 1
	return outside


func _same_points(a: PackedVector3Array, b: PackedVector3Array) -> bool:
	if a.size() != b.size():
		return false
	for index in range(a.size()):
		if a[index].distance_to(b[index]) > SAME_RAY_TOLERANCE:
			return false
	return true


func _difference(a: PackedVector3Array, b: PackedVector3Array) -> String:
	if a.size() != b.size():
		return "sensor %d points, camera grid %d" % [a.size(), b.size()]
	var worst := 0.0
	for index in range(a.size()):
		worst = maxf(worst, a[index].distance_to(b[index]))
	return "%d points, largest gap %.6f m" % [a.size(), worst]


## Share of the smaller set that the other also contains.
func _shared_share(a: Dictionary, b: Dictionary) -> float:
	var smaller := a if a.size() <= b.size() else b
	var larger := b if smaller == a else a
	if smaller.is_empty():
		return 0.0
	var shared := 0
	for key in smaller:
		if larger.has(key):
			shared += 1
	return float(shared) / float(smaller.size())


## A scan, then wait until the overlay's worker has detected it. Returns the
## scan's cloud - the one the overlay was handed.
func _scan_and_detect(sensor: Node, overlay: Node) -> PackedVector3Array:
	var before := int(overlay.call("get_detection_count"))
	var captured := await _one_scan(sensor, 60)
	var frames := 0
	while frames < 120 and (int(overlay.call("get_detection_count")) <= before
			or bool(overlay.call("is_detecting"))):
		await physics_frame
		frames += 1
	return captured[0] if not captured.is_empty() else PackedVector3Array()


## Where the camera is looking from right now.
func view_origin(main: Node) -> Vector3:
	var rig := main.get_node("Drone/VisualPivot/FpvRig")
	return (rig.call("get_view_transform") as Transform3D).origin


## Point -> owning collider id, from the gate's labelled grid.
##
## Keyed by the SENSOR's points when a cloud is given, matched by index. The
## two casts are the same rays in the same order, but not bit-identical - they
## differ by up to about 2e-5 m - so looking a sensor point up by the gate's
## coordinates would silently lose its owner. Callers prove the two clouds
## correspond (_same_points) before relying on this.
func _owner_lookup(truth: Dictionary, cloud: PackedVector3Array = PackedVector3Array()) -> Dictionary:
	var points: PackedVector3Array = truth["points"]
	var owners: Array[int] = truth["owners"]
	var keys := cloud if cloud.size() == points.size() else points
	var lookup := {}
	for index in range(keys.size()):
		lookup[keys[index]] = owners[index]
	return lookup


## The object most of these points belong to.
func _majority_owner(points: PackedVector3Array, owner_of: Dictionary) -> int:
	var counts := {}
	for point in points:
		var owner := int(owner_of.get(point, 0))
		counts[owner] = int(counts.get(owner, 0)) + 1
	var best := 0
	var best_count := -1
	for owner in counts:
		if int(counts[owner]) > best_count:
			best_count = int(counts[owner])
			best = int(owner)
	return best


## Whether the collider with this id is the node or inside it.
func _belongs_to(collider_id: int, node: Node) -> bool:
	var collider := instance_from_id(collider_id) as Node
	return collider != null and (collider == node or node.is_ancestor_of(collider))


## World-space box of every static body except the ground, from its shapes.
func _body_boxes(main: Node) -> Dictionary:
	var ground := main.get_node("Ground")
	var boxes := {}
	var pending: Array[Node] = [main]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		pending.append_array(node.get_children())
		if not (node is StaticBody3D) or node == ground:
			continue
		var box := AABB()
		var has_box := false
		for child in node.get_children():
			if not (child is CollisionShape3D) or (child as CollisionShape3D).shape == null:
				continue
			var shape := child as CollisionShape3D
			var local := shape.shape.get_debug_mesh().get_aabb()
			var world := shape.global_transform * local
			box = world if not has_box else box.merge(world)
			has_box = true
		if has_box:
			boxes[node] = box
	return boxes


## The largest separation between two boxes along any one axis; zero or less
## when they touch or overlap.
func _box_separation(a: AABB, b: AABB) -> float:
	var gap := -INF
	for axis in range(3):
		gap = maxf(gap, maxf(a.position[axis] - b.end[axis], b.position[axis] - a.end[axis]))
	return gap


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
