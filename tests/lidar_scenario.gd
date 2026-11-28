extends SceneTree
##
## E2E — LiDAR in a real window.
##
##   bash tools/godot.sh --path . --script res://tests/lidar_scenario.gd
##
## Deliberately not --headless. Two of this phase's acceptance figures cannot
## be measured without a real window:
##
##   * The HUD layout. Headless runs a 64x64 viewport, which collapses
##     bottom-anchored controls - the control hint measures at (20, 20) instead
##     of (20, 676) and every panel hides itself for lack of room. Asserting
##     "the panels do not overlap" there measures the viewport, not the layout.
##   * The per-frame cost. The scanner spreads a scan over several frames
##     precisely so no single frame pays for all 6144 rays, and that only
##     means something against a frame the renderer is actually drawing.
##
## Writes machine-readable proof to test-output/LIDAR-E2E.json. The name
## is this phase's own; the flag below exists so a later contract borrowing
## this gate writes under its own namespace instead of replacing this verdict.
## The name is a FILE name: one containing a path separator or ".." is refused
## and nothing is written, so a caller cannot place evidence outside
## test-output/ by accident or otherwise.

const EVIDENCE_DIR := "res://test-output"
## This phase's own artifact. A borrowing caller passes
## `-- --evidence-name <name>.json` rather than overwriting it.
const DEFAULT_EVIDENCE_NAME := "LIDAR-E2E.json"
const DEFAULT_RESULT_LABEL := "LIDAR_SCENARIO"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/lidar_scenario.gd"

## Frame budget for the scanner's own slice. Measured for the camera cone at
## 1.1 to 1.4 ms per slice (test record 26); 2.0 ms leaves room for a slower
## machine without letting a whole-scan-per-frame regression through.
const MAX_SLICE_MILLISECONDS := 2.0

const PROBE_POSITION := Vector3(20.0, 18.0, 20.0)

var _evidence: Dictionary = {}
var _failures: Array[String] = []
var _checks := 0


func _initialize() -> void:
	var refused := _evidence_name_problem(_requested_evidence_name())
	if refused != "":
		# Nothing is written: the default name is this phase's own verdict, and
		# falling back to it would replace that verdict with a borrowed run's.
		printerr("FAIL: ", refused)
		print("%s_RESULT=FAIL checks=0 failures=1" % DEFAULT_RESULT_LABEL)
		quit(2)
		return

	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	await process_frame

	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "real-runtime"
	_evidence["baseline_id"] = "BASELINE-LIDAR-WINDOWED"
	_evidence["command"] = _actual_command()
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["godot_version"] = Engine.get_version_info()["string"]
	_evidence["display_server"] = DisplayServer.get_name()
	_evidence["video_adapter"] = RenderingServer.get_video_adapter_name()

	var drone := main.get_node("Drone") as Node3D
	var sensor := drone.get_node("LidarSensor")
	var overlay := main.get_node_or_null("LidarOverlay")
	var panel := main.get_node_or_null("HUD/LidarPanel")
	drone.global_position = PROBE_POSITION
	drone.velocity = Vector3.ZERO
	await process_frame
	await process_frame

	var window := get_root().size
	_evidence["window"] = {"x": window.x, "y": window.y}
	_check("the_window_is_the_configured_size",
		window.x == 1280 and window.y == 720,
		"%dx%d" % [window.x, window.y])
	_check("a_rendering_device_exists",
		RenderingServer.get_video_adapter_name() != "",
		"adapter: %s" % RenderingServer.get_video_adapter_name())

	await _one_scan_costs_no_frame_too_much(sensor)
	await _the_boxes_and_the_list_agree(sensor, overlay, panel)
	_the_hud_panels_do_not_overlap(main)

	_finish()


## The slice budget, measured frame by frame through a whole scan.
func _one_scan_costs_no_frame_too_much(sensor: Node) -> void:
	sensor.call("request_scan")
	var slices: Array[float] = []
	var rays: Array[int] = []
	var frames := 0
	while frames < 90 and bool(sensor.call("is_scanning")):
		await process_frame
		frames += 1
		var cost: Dictionary = sensor.call("get_last_slice_cost")
		if int(cost["rays"]) > 0:
			slices.append(float(cost["microseconds"]) / 1000.0)
			rays.append(int(cost["rays"]))
	var worst := 0.0
	var total_rays := 0
	for value in slices:
		worst = maxf(worst, value)
	for count in rays:
		total_rays += count
	_evidence["slice_milliseconds"] = slices
	_evidence["worst_slice_milliseconds"] = worst
	_evidence["slices_per_scan"] = slices.size()
	_evidence["rays_per_scan"] = total_rays
	_evidence["frame_budget_milliseconds"] = MAX_SLICE_MILLISECONDS

	_check("a_scan_is_spread_over_several_frames", slices.size() >= 2,
		"%d slices in %d frames" % [slices.size(), frames])
	_check("a_scan_still_casts_every_ray",
		total_rays == int(sensor.columns) * int(sensor.rows),
		"%d rays for %d x %d" % [total_rays, int(sensor.columns), int(sensor.rows)])
	_check("no_single_frame_pays_for_the_whole_scan",
		worst <= MAX_SLICE_MILLISECONDS,
		"worst slice %.3f ms against a %.1f ms budget" % [worst, MAX_SLICE_MILLISECONDS])


## What is drawn and what is listed come from one detection.
func _the_boxes_and_the_list_agree(sensor: Node, overlay: Node, panel: Node) -> void:
	_check("the_overlay_is_present", overlay != null, str(overlay))
	_check("the_panel_is_present", panel != null, str(panel))
	if overlay == null or panel == null:
		return
	var frames := 0
	while frames < 90 and (overlay.call("get_clusters") as Array).is_empty():
		await process_frame
		frames += 1
	var clusters: Array = overlay.call("get_clusters")
	var lines: Array = panel.call("get_visible_lines")
	_evidence["clusters"] = clusters.size()
	_evidence["panel_rows"] = lines.size()
	_evidence["cloud_points"] = int(overlay.call("get_last_cloud_size"))
	_evidence["ground_height"] = float(overlay.call("get_ground_height"))
	_evidence["ground_points_removed"] = int(overlay.call("get_ground_point_count"))
	_evidence["detect_microseconds"] = int(overlay.call("get_last_detect_usec"))

	_check("objects_are_found_in_the_shipped_scene", clusters.size() >= 3,
		"%d clusters from %d points" % [clusters.size(), int(overlay.call("get_last_cloud_size"))])
	_check("the_list_shows_what_was_found", lines.size() >= 3,
		"%d rows" % lines.size())

	var boxes := overlay.get_node_or_null("ClusterBoxes") as MeshInstance3D
	_check("the_boxes_are_drawn", boxes != null and boxes.mesh != null, str(boxes))
	if boxes != null and boxes.mesh != null:
		var mesh := boxes.mesh as ImmediateMesh
		var vertices := 0
		if mesh.get_surface_count() == 1:
			vertices = (mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		_evidence["box_vertices"] = vertices
		_check("the_drawn_boxes_match_the_listed_objects",
			vertices == clusters.size() * 24,
			"%d vertices for %d clusters" % [vertices, clusters.size()])
		_check("the_boxes_are_visible", boxes.visible, "visible = %s" % str(boxes.visible))


## The layout measurement headless cannot make.
func _the_hud_panels_do_not_overlap(main: Node) -> void:
	var hud := main.get_node("HUD")
	var screen := Vector2(get_root().size)
	var rects := {}
	for child in hud.get_children():
		if not (child is Control):
			continue
		var control := child as Control
		if not control.visible:
			continue
		var rect := control.get_global_rect()
		# Full-screen controls are drawing surfaces, not panels: the autopilot
		# HUD and the detection overlay both cover the screen on purpose.
		if rect.size.x <= 1.0 or rect.size.y <= 1.0:
			continue
		if rect.size.is_equal_approx(screen):
			continue
		rects[control.name] = rect

	var listed := {}
	for name in rects:
		var rect: Rect2 = rects[name]
		listed[name] = [rect.position.x, rect.position.y, rect.size.x, rect.size.y]
	_evidence["hud_panels"] = listed

	# The whole matrix goes into the evidence, including pairs this gate does
	# not fail on. One such pair exists and predates this phase:
	# HelipadDetectionOverlay draws detection boxes ONTO the FPV feed, so being
	# coincident with FpvPanel is its purpose. Silencing it by name would hide
	# it; recording it and asserting the narrower thing does not.
	var overlaps: Array[String] = []
	var names: Array = rects.keys()
	for first in range(names.size()):
		for second in range(first + 1, names.size()):
			var a: Rect2 = rects[names[first]]
			var b: Rect2 = rects[names[second]]
			if a.intersects(b, true):
				overlaps.append("%s x %s" % [names[first], names[second]])
	_evidence["hud_overlaps"] = overlaps

	# What this phase is answerable for: the panel it added takes space nothing
	# else was using.
	var lidar_collisions: Array[String] = []
	if rects.has("LidarPanel"):
		var mine: Rect2 = rects["LidarPanel"]
		for name in rects:
			if name == "LidarPanel":
				continue
			if mine.intersects(rects[name], true):
				lidar_collisions.append(str(name))
	_evidence["lidar_panel_collisions"] = lidar_collisions

	_check("the_lidar_panel_is_on_screen", rects.has("LidarPanel"),
		"visible panels: %s" % str(rects.keys()))
	_check("the_lidar_panel_overlaps_nothing", lidar_collisions.is_empty(),
		"%d panels on screen, colliding with the new one: %s" % [
			rects.size(), str(lidar_collisions)
		])
	if rects.has("LidarPanel"):
		var panel_rect: Rect2 = rects["LidarPanel"]
		_check("the_lidar_panel_sits_inside_the_window",
			Rect2(Vector2.ZERO, screen).encloses(panel_rect),
			"panel %s inside %s" % [str(panel_rect), str(screen)])


# --- helpers


func _requested_evidence_name() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--evidence-name" and index + 1 < args.size():
			return args[index + 1]
	return DEFAULT_EVIDENCE_NAME


func _requested_scenario_id() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--scenario-id" and index + 1 < args.size():
			return args[index + 1]
	if _requested_evidence_name() != DEFAULT_EVIDENCE_NAME:
		return _requested_evidence_name().get_basename()
	return DEFAULT_EVIDENCE_NAME.get_basename()


## Why a requested evidence name is refused, or "" when it is a plain file name.
func _evidence_name_problem(name: String) -> String:
	if name.is_empty():
		return "--evidence-name is empty"
	if name.contains("/") or name.contains("\\") or name.contains(".."):
		return "--evidence-name %s is a path, not a file name; refused" % name
	return ""


func _actual_command() -> String:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return SCENARIO_COMMAND
	return "%s -- %s" % [SCENARIO_COMMAND, " ".join(args)]


func _result_label() -> String:
	if _requested_evidence_name() == DEFAULT_EVIDENCE_NAME:
		return DEFAULT_RESULT_LABEL
	return _requested_scenario_id()


func _evidence_path() -> String:
	return "%s/%s" % [EVIDENCE_DIR, _requested_evidence_name()]


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-52s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])


func _write_evidence() -> void:
	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	var directory := ProjectSettings.globalize_path(EVIDENCE_DIR)
	DirAccess.make_dir_recursive_absolute(directory)
	var path := ProjectSettings.globalize_path(_evidence_path())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_failures.append("evidence could not be written to %s" % _evidence_path())
		return
	file.store_string(JSON.stringify(_evidence, "  "))
	file.close()
	var written := FileAccess.open(path, FileAccess.READ)
	if written == null:
		_failures.append("evidence could not be read back from %s" % _evidence_path())
		return
	var parsed = JSON.parse_string(written.get_as_text())
	written.close()
	if not (parsed is Dictionary) or (parsed as Dictionary).get("scenario_id") != _requested_scenario_id():
		_failures.append("evidence did not round-trip at %s" % _evidence_path())
		return
	print("  evidence: %s (round-trip verified)" % _evidence_path())


func _finish() -> void:
	_write_evidence()
	for failure in _failures:
		printerr("FAIL: ", failure)
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(), "PASS" if _failures.is_empty() else "FAIL",
		_checks, _failures.size(),
	])
	quit(0 if _failures.is_empty() else 1)
