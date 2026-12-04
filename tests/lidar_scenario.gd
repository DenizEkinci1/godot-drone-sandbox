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
##     The layout is checked at several window sizes, not only the one it was
##     designed at, and with the automatic-landing offer actually on screen:
##     the window is resizable, the first version overlapped the hint between
##     656 and 700 px (review finding LIDAR-03), and the second sat on the
##     offer's pad keys at 1280x720 (R2-01) - a line drawn inside a full-screen
##     control, which the panel list used to skip.
##   * The per-frame cost. The scanner spreads a scan over several frames
##     precisely so no single frame pays for all 6144 rays, and detection runs
##     on a worker so the frame a scan ends in does not pay for it either. That
##     only means something against a frame the renderer is actually drawing.
##
## Costs are sampled on PHYSICS frames, where the sensor scans and the overlay
## collects detections, and each cost carries the physics frame it was paid in.
## Sampling on render frames tied the counts to the display rate: a 120 Hz
## screen would have read each slice twice (review finding LIDAR-10).
##
## Writes machine-readable proof to test-output/LIDAR-E2E.json. The name
## is this phase's own; the flag below exists so a later contract borrowing
## this gate writes under its own namespace instead of replacing this verdict.
## The name is a FILE name: one containing a path separator or ".." is refused
## and nothing is written, so a caller cannot place evidence outside
## test-output/ by accident or otherwise.

const ShippedScene := preload("res://tests/shipped_scene.gd")
const EVIDENCE_DIR := "res://test-output"
## This phase's own artifact. A borrowing caller passes
## `-- --evidence-name <name>.json` rather than overwriting it.
const DEFAULT_EVIDENCE_NAME := "LIDAR-E2E.json"
const DEFAULT_RESULT_LABEL := "LIDAR_SCENARIO"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/lidar_scenario.gd"


## Kriter 12: the worst main-thread frame the LiDAR causes while the key is
## held. Measured 2.7-4.6 ms with detection on a worker and 7.1-9.1 ms with it
## in the frame (records 32-35), so the budget passes the one and fails the
## other on every run, while the mean - which swings +/-30% from run to run on
## this machine - is recorded rather than bounded.
const MAX_LIDAR_FRAME_MILLISECONDS := 6.0
## Scans the held-key measurement covers, after a warm-up.
const MEASURED_SCANS := 30
const WARMUP_SCANS := 2
## A physics frame arriving later than this many periods after the last is
## counted as missed. Recorded, with the same count measured idle first: the
## idle run misses frames too on this machine (record 35), so a missed frame is
## not by itself the LiDAR's.
const MISSED_FRAME_FACTOR := 1.5

## Window sizes the layout is checked at: the design size, the band the
## first two versions overlapped in, and both sides of each threshold the panel
## now shows from - 934 wide (20 + 402 + 512 for the right-hand column) and
## 424 tall (98 + 208 for the measured panel + 118 for the landing offer's
## band). All even: on a 2x
## (Retina) display a window is sized in points, so an odd pixel size is
## unreachable - asked for 707, the window measured 706.
const WINDOW_SIZES: Array[Vector2i] = [
	Vector2i(1280, 720), Vector2i(1280, 700), Vector2i(1280, 656),
	Vector2i(1280, 430), Vector2i(1280, 424), Vector2i(1280, 422),
	Vector2i(1100, 720), Vector2i(934, 720), Vector2i(932, 720), Vector2i(900, 720),
]
const DESIGN_SIZE := Vector2i(1280, 720)
const PANEL_SHOWS_FROM := Vector2i(934, 424)
## A size where the open settings menu and the panel do share pixels, so the
## check that the menu covers the panel is not vacuous. The menu is 420 wide
## and centred, so it reaches the 402-wide panel below 1264 px; at 1100 x 720
## it starts at x = 340 (review finding R3-02).
const MENU_OVERLAP_SIZE := Vector2i(1100, 720)
## The landing offer at each size: the three pads the review measured with,
## and the widest offer there can be.
const OFFERED_PADS: Array = [[1, 2, 3], [1, 2, 3, 4, 5, 6, 7, 8, 9]]

const ClientScript := preload("res://scripts/helipad_detection_client.gd")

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

	var main := ShippedScene.instantiate()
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
		window.x == DESIGN_SIZE.x and window.y == DESIGN_SIZE.y,
		"%dx%d" % [window.x, window.y])
	_check("a_rendering_device_exists",
		RenderingServer.get_video_adapter_name() != "",
		"adapter: %s" % RenderingServer.get_video_adapter_name())

	await _the_empty_state_text_is_readable(panel)
	await _one_scan_costs_no_frame_too_much(sensor)
	await _the_boxes_and_the_list_agree(sensor, overlay, panel)
	_every_row_is_inside_the_panel(panel)
	_the_hud_panels_do_not_overlap(main)
	if overlay != null:
		await _holding_the_key_stays_within_the_frame_budget(main, sensor, overlay)
	await _the_panel_clears_the_bottom_band_at_every_size(main)
	await _the_open_menu_covers_the_panel(main)

	_finish()


## The slice budget, measured frame by frame through a whole scan.
func _one_scan_costs_no_frame_too_much(sensor: Node) -> void:
	var before := int(sensor.call("get_completed_scans"))
	sensor.call("request_scan")
	var slices := {}
	var frames := 0
	while frames < 90 and int(sensor.call("get_completed_scans")) == before:
		await physics_frame
		frames += 1
		_collect_slice(sensor, slices)
	var worst := 0.0
	var most_rays := 0
	var total_rays := 0
	var milliseconds: Array[float] = []
	for frame in slices:
		var cost: Dictionary = slices[frame]
		worst = maxf(worst, float(cost["microseconds"]) / 1000.0)
		milliseconds.append(float(cost["microseconds"]) / 1000.0)
		most_rays = maxi(most_rays, int(cost["rays"]))
		total_rays += int(cost["rays"])
	var expected: int = int(sensor.columns) * int(sensor.rows)
	var per_slice: int = int(ceil(float(int(sensor.columns)) / float(int(sensor.scan_frames)))) \
		* int(sensor.rows)
	_evidence["slice_milliseconds"] = milliseconds
	_evidence["worst_slice_milliseconds"] = worst
	_evidence["most_rays_in_one_slice"] = most_rays
	_evidence["slices_per_scan"] = slices.size()
	_evidence["rays_per_scan"] = int(sensor.call("get_last_ray_count"))

	_check("a_scan_is_spread_over_its_frames",
		slices.size() == int(sensor.scan_frames),
		"%d slices for scan_frames = %d, in %d physics frames" % [
			slices.size(), int(sensor.scan_frames), frames,
		])
	# The sensor's own count, and the sum of what was sampled: equal only if
	# every slice was read exactly once.
	_check("a_scan_still_casts_every_ray",
		int(sensor.call("get_last_ray_count")) == expected and total_rays == expected,
		"sensor %d, sampled %d, for %d x %d" % [
			int(sensor.call("get_last_ray_count")), total_rays,
			int(sensor.columns), int(sensor.rows),
		])
	# Counted in RAYS, not milliseconds. The regression this guards is a whole
	# scan cast in one frame, which is six slices' worth of rays whatever the
	# machine's speed. A time limit here was the withdrawn Kriter 5 (2.0 ms, a
	# figure never grounded in a project rule); slice time swings 2-5x with
	# this machine's state (record 49) and failed one run at 2.079 ms while the
	# real budget, Kriter 12's worst LiDAR frame, held. Time is still recorded.
	_check("no_single_frame_pays_for_the_whole_scan",
		most_rays <= per_slice and most_rays * 2 <= expected,
		"at most %d rays in one frame (a slice is %d of %d); worst slice %.3f ms" % [
			most_rays, per_slice, expected, worst,
		])


## The empty-state line holds 4.5:1 - the WCAG minimum for small text - against
## the panel's real background, read back from the rendered frame, and against
## the worst case: the panel's own translucent background over a pure white sky.
## Run before the first scan, while the panel is empty. The first version drew
## it at 55% of the text colour: 3.36:1 here.
func _the_empty_state_text_is_readable(panel: Node) -> void:
	if panel == null:
		return
	var control := panel as Control
	var empty := panel.get_node_or_null("Column/Empty") as Label
	_check("the_panel_is_empty_before_the_first_scan",
		empty != null and empty.is_visible_in_tree(),
		"empty line visible: %s" % str(empty != null and empty.is_visible_in_tree()))
	for _index in range(3):
		await process_frame
	await RenderingServer.frame_post_draw
	var image := get_root().get_texture().get_image()
	var rect := control.get_global_rect()
	var scale := Vector2(image.get_size()) / Vector2(get_root().size)
	# The lower part of an empty panel holds no text: it is pure background.
	var lightest := Color.BLACK
	for y in range(int(rect.position.y + 80.0), int(rect.end.y - 8.0), 6):
		for x in range(int(rect.position.x + 12.0), int(rect.end.x - 12.0), 6):
			var pixel := image.get_pixel(int(x * scale.x), int(y * scale.y))
			if _luminance(pixel) > _luminance(lightest):
				lightest = pixel
	# The colour the label is actually drawn in, not the panel's export: if the
	# two ever drifted apart, the export would describe text nobody sees
	# (review finding R7-02).
	var text: Color = empty.get_theme_color("font_color") if empty != null \
		else Color(1, 1, 1, 0)
	var rendered := _contrast(_over(text, lightest), lightest)
	var background: Color = panel.get("background_color")
	var white_sky := _over(background, Color.WHITE)
	var worst := _contrast(_over(text, white_sky), white_sky)
	_evidence["empty_text_contrast"] = {
		"rendered_background": lightest.to_html(false), "rendered": rendered,
		"over_white_sky": worst, "alpha": text.a,
	}
	_check("the_empty_state_text_is_readable",
		rendered >= 4.5 and worst >= 4.5,
		"%.2f:1 on the rendered background #%s, %.2f:1 over a white sky (need 4.5:1)" % [
			rendered, lightest.to_html(false), worst,
		])


func _over(top: Color, bottom: Color) -> Color:
	return Color(
		top.r * top.a + bottom.r * (1.0 - top.a),
		top.g * top.a + bottom.g * (1.0 - top.a),
		top.b * top.a + bottom.b * (1.0 - top.a)
	)


func _luminance(colour: Color) -> float:
	var channels: Array[float] = []
	for value in [colour.r, colour.g, colour.b]:
		channels.append(value / 12.92 if value <= 0.03928 else pow((value + 0.055) / 1.055, 2.4))
	return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]


func _contrast(a: Color, b: Color) -> float:
	var la := _luminance(a)
	var lb := _luminance(b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


## What is drawn and what is listed come from one detection.
func _the_boxes_and_the_list_agree(sensor: Node, overlay: Node, panel: Node) -> void:
	_check("the_overlay_is_present", overlay != null, str(overlay))
	_check("the_panel_is_present", panel != null, str(panel))
	if overlay == null or panel == null:
		return
	var frames := 0
	while frames < 120 and (
		(overlay.call("get_clusters") as Array).is_empty() or bool(overlay.call("is_detecting"))
	):
		await physics_frame
		frames += 1
	var clusters: Array = overlay.call("get_clusters")
	var lines: Array = panel.call("get_visible_lines")
	_evidence["clusters"] = clusters.size()
	_evidence["panel_rows"] = lines.size()
	_evidence["panel_lines"] = lines
	_evidence["cloud_points"] = int(overlay.call("get_last_cloud_size"))
	_evidence["ground_height"] = float(overlay.call("get_ground_height"))
	_evidence["ground_points_removed"] = int(overlay.call("get_ground_point_count"))
	_evidence["detect_microseconds"] = int(overlay.call("get_last_detect_usec"))
	_evidence["detect_off_main_thread"] = bool(overlay.call("get_last_detect_off_main_thread"))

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


## R3-01: every row the panel shows is drawn inside the panel's own box.
##
## Run after a detection has filled all eight rows. The first version was 160
## px tall for 196 px of text, so the last rows fell below its background onto
## the sky; the gates read the rows' text and never where it was drawn.
func _every_row_is_inside_the_panel(panel: Node) -> void:
	if panel == null:
		return
	var box := (panel as Control).get_global_rect()
	var rows := panel.get_node_or_null("Column/Rows")
	var shown := 0
	var outside: Array[String] = []
	if rows != null:
		for row in rows.get_children():
			var label := row as Label
			if label == null or not label.is_visible_in_tree():
				continue
			shown += 1
			# This covers the text as well as the row: a Label in a container is
			# never laid out narrower than its text, so text too wide for the
			# panel widens the label's own box past the panel's edge.
			if not box.encloses(label.get_global_rect()):
				outside.append("%s %s" % [label.text.substr(0, 3), str(label.get_global_rect())])
	_evidence["panel_rect"] = [box.position.x, box.position.y, box.size.x, box.size.y]
	_evidence["panel_rows_outside_the_box"] = outside
	_check("every_row_is_inside_the_panel",
		shown == int(panel.get("MAX_ROWS")) and outside.is_empty(),
		"%d rows shown in %s; outside the box: %s" % [shown, str(box), str(outside)])


## R3-02: the open settings menu is drawn over the LiDAR panel, as it is over
## every other panel - not under it.
##
## Measured at a size where the two really overlap, so the order matters. Draw
## order between siblings is tree order (later on top) unless a z_index says
## otherwise, so both are checked.
func _the_open_menu_covers_the_panel(main: Node) -> void:
	var panel := main.get_node_or_null("HUD/LidarPanel") as Control
	var menu := main.get_node_or_null("HUD/SettingsMenu") as Control
	if panel == null or menu == null or not menu.has_method("set_open"):
		_check("the_open_menu_covers_the_panel", false, "panel %s, menu %s" % [str(panel), str(menu)])
		return
	var original := DisplayServer.window_get_size()
	# At the design size the open menu must not meet the panel at all: that is
	# the project's rule (final_polish_scenario), and the reason it is 402 wide.
	menu.call("set_open", true)
	await process_frame
	await process_frame
	var at_design := panel.get_global_rect().intersection(menu.get_global_rect())
	var design_clear := get_root().size == DESIGN_SIZE and panel.is_visible_in_tree() \
		and (at_design.size.x <= 0.0 or at_design.size.y <= 0.0)
	menu.call("set_open", false)
	await process_frame
	DisplayServer.window_set_size(MENU_OVERLAP_SIZE)
	var waited := 0
	while waited < 60 and get_root().size != MENU_OVERLAP_SIZE:
		await process_frame
		waited += 1
	menu.call("set_open", true)
	await process_frame
	await process_frame
	var shared := panel.get_global_rect().intersection(menu.get_global_rect())
	var overlapping := panel.is_visible_in_tree() and menu.is_visible_in_tree() \
		and shared.size.x > 0.0 and shared.size.y > 0.0
	var under := panel.get_index() < menu.get_index() and panel.z_index <= menu.z_index
	# Everything else drawn over the open menu is recorded, not failed: the
	# landing HUD comes after it too, and predates this phase.
	var above_menu: Array[String] = []
	for child in menu.get_parent().get_children():
		if child is CanvasItem and child.get_index() > menu.get_index() \
				and (child as CanvasItem).is_visible_in_tree():
			above_menu.append(str(child.name))
	_evidence["menu_check"] = {
		"window": [get_root().size.x, get_root().size.y],
		"shared": [shared.size.x, shared.size.y],
		"panel_index": panel.get_index(), "menu_index": menu.get_index(),
		"drawn_after_the_menu": above_menu,
	}
	menu.call("set_open", false)
	DisplayServer.window_set_size(original)
	var restore := 0
	while restore < 60 and get_root().size != original:
		await process_frame
		restore += 1
	_check("the_open_menu_misses_the_panel_at_the_design_size", design_clear,
		"shared %s at %dx%d; panel %s, menu at %dx%d centred" % [
			str(at_design.size), DESIGN_SIZE.x, DESIGN_SIZE.y,
			str(panel.get_global_rect()), int(menu.size.x), int(menu.size.y),
		])
	_check("the_open_menu_overlaps_the_panel_at_the_tested_size", overlapping,
		"%s shared at %dx%d" % [str(shared.size), MENU_OVERLAP_SIZE.x, MENU_OVERLAP_SIZE.y])
	_check("the_open_menu_covers_the_panel", under,
		"panel index %d, menu index %d; drawn after the menu: %s" % [
			panel.get_index(), menu.get_index(), str(above_menu),
		])


## The layout measurement headless cannot make.
func _the_hud_panels_do_not_overlap(main: Node) -> void:
	var rects := _hud_panel_rects(main)
	var screen := Vector2(get_root().size)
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
	var lidar_collisions := _lidar_panel_collisions(rects)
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


## Kriter 12: holding the key keeps the LiDAR's worst main-thread frame within
## budget, with detection running off the main thread.
##
## Idle first, then held, through the real input path: the first mode measured
## after the scene loads takes its start-up hitches (shader compilation,
## probably), and the idle run absorbs them instead of the LiDAR. The LiDAR's
## cost in a frame is its slice - including handing a finished cloud on - plus
## collecting a finished detection, which includes the boxes and the panel
## redrawing. Both report the physics frame they were paid in.
func _holding_the_key_stays_within_the_frame_budget(
	main: Node, sensor: Node, overlay: Node
) -> void:
	var input_node := main.get_node_or_null("HUD/LidarScanInput")
	_check("the_scan_key_is_wired", input_node != null, str(input_node))
	if input_node == null:
		return
	var frames_per_scan: int = int(sensor.scan_frames)
	var period_ms := 1000.0 / float(Engine.physics_ticks_per_second)

	# Idle: nothing scanning, nothing detecting.
	while bool(sensor.call("is_scanning")) or bool(overlay.call("is_detecting")):
		await physics_frame
	var idle := await _measure_frames(sensor, overlay, MEASURED_SCANS * frames_per_scan, -1)

	# Held: down through the real input path, until the hold engages.
	var last_cloud: Array[PackedVector3Array] = []
	var keep_last := func(points: PackedVector3Array) -> void:
		last_cloud.clear()
		last_cloud.append(points)
	sensor.connect("scan_completed", keep_last)
	_send_key(true)
	var waited := 0
	while waited < 120 and not bool(input_node.call("is_hold_engaged")):
		await physics_frame
		waited += 1
	_check("holding_the_key_engages_continuous_scanning",
		bool(input_node.call("is_hold_engaged")) and bool(sensor.call("is_continuous")),
		"engaged after %d physics frames" % waited)
	var warm := int(sensor.call("get_completed_scans")) + WARMUP_SCANS
	while int(sensor.call("get_completed_scans")) < warm:
		await physics_frame
	var detections_before := int(overlay.call("get_detection_count"))
	var replaced_before := int(overlay.call("get_replaced_cloud_count"))
	var scans_before := int(sensor.call("get_completed_scans"))
	var held := await _measure_frames(sensor, overlay, -1, scans_before + MEASURED_SCANS)
	var detections := int(overlay.call("get_detection_count")) - detections_before
	var replaced := int(overlay.call("get_replaced_cloud_count")) - replaced_before

	_send_key(false)
	var settle := 0
	while settle < 120 and (
		bool(sensor.call("is_scanning")) or bool(overlay.call("is_detecting"))
	):
		await physics_frame
		settle += 1
	sensor.disconnect("scan_completed", keep_last)

	_evidence["hold"] = {
		"physics_period_milliseconds": period_ms,
		"idle": idle,
		"held": held,
		"scans_measured": MEASURED_SCANS,
		"detections_landed": detections,
		"clouds_replaced_while_busy": replaced,
		"budget_milliseconds": MAX_LIDAR_FRAME_MILLISECONDS,
	}
	_check("the_worst_lidar_frame_while_holding_is_within_budget",
		float(held["worst_lidar_milliseconds"]) <= MAX_LIDAR_FRAME_MILLISECONDS,
		"worst %.3f ms, mean %.3f ms over %d frames (budget %.1f ms); missed frames %d held vs %d idle; costliest %s" % [
			float(held["worst_lidar_milliseconds"]), float(held["mean_lidar_milliseconds"]),
			int(held["frames"]), MAX_LIDAR_FRAME_MILLISECONDS,
			int(held["missed_frames"]), int(idle["missed_frames"]),
			str(held["costliest_frames"]),
		])
	_check("detection_ran_off_the_main_thread",
		bool(overlay.call("get_last_detect_off_main_thread")),
		"off main thread = %s" % str(overlay.call("get_last_detect_off_main_thread")))
	# Every scan was detected, or replaced while a detection ran by a newer one
	# that was; one may still be in flight at the moment counting stops.
	_check("every_held_scan_is_detected_or_superseded",
		detections + replaced >= MEASURED_SCANS - 1,
		"%d detected + %d superseded of %d scans" % [detections, replaced, MEASURED_SCANS])
	# What is left on screen describes the scan that finished last.
	var final_size := -1 if last_cloud.is_empty() else last_cloud[0].size()
	_check("the_boxes_left_on_screen_are_the_last_scans",
		final_size >= 0 and int(overlay.call("get_last_cloud_size")) == final_size
			and not bool(overlay.call("is_detecting")),
		"last scan %d points, shown detection %d points" % [
			final_size, int(overlay.call("get_last_cloud_size")),
		])


## Physics frames, each with the LiDAR's main-thread cost and the wall-clock
## gap since the previous one. Stops after frame_count frames, or once the
## sensor has completed until_scans scans.
func _measure_frames(sensor: Node, overlay: Node, frame_count: int, until_scans: int) -> Dictionary:
	var period_ms := 1000.0 / float(Engine.physics_ticks_per_second)
	var costs := {}
	var gaps: Array[float] = []
	var last_wall := -1
	var frames := 0
	# Read after each physics_frame, which fires BEFORE that frame's nodes run:
	# what is read is the previous frame's cost, so the check for stopping
	# comes after the read, or the frame that completed the last scan would go
	# unmeasured.
	while frames < 2000:
		await physics_frame
		frames += 1
		var now := Time.get_ticks_usec()
		if last_wall >= 0:
			gaps.append(float(now - last_wall) / 1000.0)
		last_wall = now
		var slice: Dictionary = sensor.call("get_last_slice_cost")
		if int(slice["microseconds"]) > 0:
			var frame := int(slice["frame"])
			costs[frame] = _merge_cost(costs, frame, "s", int(slice["microseconds"]))
		var reap: Dictionary = overlay.call("get_last_reap_cost")
		if int(reap["microseconds"]) > 0:
			var frame := int(reap["frame"])
			costs[frame] = _merge_cost(costs, frame, "r", int(reap["microseconds"]))
		if frame_count >= 0 and frames >= frame_count:
			break
		if until_scans >= 0 and int(sensor.call("get_completed_scans")) >= until_scans:
			break
	var worst := 0.0
	var total := 0.0
	var ranked: Array = []
	for frame in costs:
		var parts: Dictionary = costs[frame]
		var sum_ms := float(int(parts.get("s", 0)) + int(parts.get("r", 0))) / 1000.0
		worst = maxf(worst, sum_ms)
		total += sum_ms
		ranked.append([sum_ms, float(int(parts.get("s", 0))) / 1000.0,
			float(int(parts.get("r", 0))) / 1000.0])
	# The costliest frames, each split into its slice and its collection, so a
	# breach says WHICH part of the LiDAR's work paid for it.
	ranked.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) > float(b[0]))
	var costliest: Array = []
	for entry in ranked.slice(0, 5):
		costliest.append({"total": entry[0], "slice": entry[1], "collect": entry[2]})
	var slice_only: Array[float] = []
	for entry in ranked:
		slice_only.append(float(entry[1]))
	slice_only.sort()
	var slice_median := 0.0 if slice_only.is_empty() else slice_only[slice_only.size() / 2]
	var missed := 0
	var worst_gap := 0.0
	for gap in gaps:
		worst_gap = maxf(worst_gap, gap)
		if gap > period_ms * MISSED_FRAME_FACTOR:
			missed += 1
	return {
		"frames": frames,
		"worst_lidar_milliseconds": worst,
		"mean_lidar_milliseconds": total / float(maxi(1, frames)),
		"worst_gap_milliseconds": worst_gap,
		"missed_frames": missed,
		"costliest_frames": costliest,
		"median_slice_milliseconds": slice_median,
	}


## One frame's cost from one source, recorded once however often it is read.
func _merge_cost(costs: Dictionary, frame: int, source: String, microseconds: int) -> Dictionary:
	var parts: Dictionary = costs.get(frame, {})
	parts[source] = microseconds
	return parts


## LIDAR-03 and R2-01: at every window size, with the landing offer on
## screen, the panel either keeps clear of everything else or hides itself.
##
## The offer is raised for real - detections handed to the autopilot, the way
## the detection client hands them over - with the client's polling off so it
## cannot clear them in between. No pad is selected, so nothing flies.
func _the_panel_clears_the_bottom_band_at_every_size(main: Node) -> void:
	var panel := main.get_node_or_null("HUD/LidarPanel") as Control
	var autopilot := main.get_node_or_null("AutoLandingController")
	var offer_hud := main.get_node_or_null("HUD/AutoLandingHud")
	var client := main.get_node_or_null("HUD/HelipadDetectionClient")
	if panel == null or autopilot == null or offer_hud == null or client == null:
		_check("the_landing_offer_can_be_raised", false,
			"panel %s, autopilot %s, hud %s, client %s" % [
				str(panel), str(autopilot), str(offer_hud), str(client)])
		return
	client.set("polling_enabled", false)
	var rig := main.get_node("Drone/VisualPivot/FpvRig") as Node3D
	var ground_pad := main.get_node("Helipad") as Node3D
	var original := DisplayServer.window_get_size()
	var results := {}
	var reached := true
	var clear := true
	var offered := true
	var shown_as_designed := true
	for size in WINDOW_SIZES:
		DisplayServer.window_set_size(size)
		var waited := 0
		while waited < 60 and get_root().size != size:
			await process_frame
			waited += 1
		await process_frame
		var actual := get_root().size
		if actual != size:
			reached = false
		var expect_shown := actual.x >= PANEL_SHOWS_FROM.x and actual.y >= PANEL_SHOWS_FROM.y
		if panel.visible != expect_shown:
			shown_as_designed = false
		for pads in OFFERED_PADS:
			var drift := await _return_to_probe_pose(main)
			var line := await _raise_offer(autopilot, offer_hud, rig, ground_pad, pads)
			var rects := _hud_panel_rects(main)
			var banner_on_screen := false
			for name in rects:
				if str(name).begins_with("AutoLandingHud/"):
					banner_on_screen = true
			if not banner_on_screen or line.is_empty():
				offered = false
			var collisions := _lidar_panel_collisions(rects)
			if not collisions.is_empty():
				clear = false
			results["%dx%d, %d pads" % [size.x, size.y, pads.size()]] = {
				"window": [actual.x, actual.y], "panel_visible": panel.visible,
				"offer": line, "offer_box_listed": banner_on_screen, "collisions": collisions,
				"yaw_drift_degrees": drift,
			}
	autopilot.call("report_detections", [])
	DisplayServer.window_set_size(original)
	var restore := 0
	while restore < 60 and get_root().size != original:
		await process_frame
		restore += 1
	_evidence["layout_by_size"] = results

	_check("the_window_reaches_every_tested_size", reached, str(results))
	_check("the_landing_offer_is_on_screen_at_every_size", offered, str(results))
	_check("the_lidar_panel_overlaps_nothing_at_any_size", clear, str(results))
	_check("the_lidar_panel_shows_only_where_it_fits", shown_as_designed,
		"shown from %dx%d | %s" % [PANEL_SHOWS_FROM.x, PANEL_SHOWS_FROM.y, str(results)])


## Puts the drone back where this gate measures from and returns how far it
## had turned since, in degrees.
##
## The gate owns the pose it measures at. The cursor is captured while the game
## runs, and real mouse motion turns the drone (session_controller.gd ->
## apply_look) - a window resized under the cursor, or a hand on the mouse
## during a long suite, turned the ground pad out of the FPV view and left the
## offer empty from 1100x720 on (record 67). The drift is recorded so that
## explanation is measured rather than assumed.
func _return_to_probe_pose(main: Node) -> float:
	var drone := main.get_node("Drone") as CharacterBody3D
	var drift := rad_to_deg(wrapf(drone.rotation.y, -PI, PI))
	drone.global_position = PROBE_POSITION
	drone.rotation = Vector3.ZERO
	drone.velocity = Vector3.ZERO
	# Physics frames for the body, then render frames so the FPV camera, which
	# is posed in the rig's _process, has caught up before the box is projected.
	await physics_frame
	await physics_frame
	await process_frame
	await process_frame
	return drift


## Hands the autopilot one detection per pad number, all on the ground pad's
## box in the FPV image, and returns the line the offer HUD then shows.
func _raise_offer(
	autopilot: Node, offer_hud: Node, rig: Node3D, pad: Node3D, numbers: Array
) -> String:
	var box := _live_box(rig, pad)
	var items: Array = []
	for number in numbers:
		items.append(ClientScript.TrackedDetection.new(box, 0.9, int(number), int(number)))
	autopilot.call("report_detections", items)
	await process_frame
	await process_frame
	return str(offer_hud.call("current_line"))


## The ground pad's rim, projected into the FPV image: the box a detector
## would report for it.
func _live_box(rig: Node3D, pad: Node3D) -> Rect2i:
	var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for index in range(8):
		var angle := TAU * float(index) / 8.0
		var rim := pad.global_position + Vector3(cos(angle) * 7.0, 0.2, sin(angle) * 7.0)
		if camera.is_position_behind(rim):
			return Rect2i()
		var projected := camera.unproject_position(rim)
		low = Vector2(minf(low.x, projected.x), minf(low.y, projected.y))
		high = Vector2(maxf(high.x, projected.x), maxf(high.y, projected.y))
	var seen := Rect2(low, high - low).intersection(Rect2(Vector2.ZERO, Vector2(viewport.size)))
	if seen.size.x < 1.0 or seen.size.y < 1.0:
		return Rect2i()
	return Rect2i(Vector2i(seen.position.round()), Vector2i(seen.size.round()))


# --- helpers


## Visible HUD panels by name, with full-screen drawing surfaces left out.
func _hud_panel_rects(main: Node) -> Dictionary:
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
		# Controls with no area of their own, or one covering the whole screen,
		# are drawing surfaces, not panels. What they DRAW still takes space,
		# so their visible boxes are listed by themselves. The landing offer is
		# one: AutoLandingHud is a 0x0 control that positions its border and
		# background absolutely, so skipping it as "too small" is what hid the
		# offer from the first two versions of this check (review finding R2-01).
		var surface := rect.size.x <= 1.0 or rect.size.y <= 1.0 \
			or rect.size.is_equal_approx(screen)
		if surface:
			for part in control.get_children():
				if part is ColorRect and (part as ColorRect).is_visible_in_tree():
					var box := (part as ColorRect).get_global_rect()
					if box.size.x > 1.0 and box.size.y > 1.0 and not box.size.is_equal_approx(screen):
						rects["%s/%s" % [control.name, part.name]] = box
			continue
		rects[control.name] = rect
	return rects


## What the LiDAR panel touches. Edges touching count: a panel resting on the
## hint's top edge reads as one block.
func _lidar_panel_collisions(rects: Dictionary) -> Array[String]:
	var collisions: Array[String] = []
	if not rects.has("LidarPanel"):
		return collisions
	var mine: Rect2 = rects["LidarPanel"]
	for name in rects:
		if name == "LidarPanel":
			continue
		if mine.intersects(rects[name], true):
			collisions.append(str(name))
	return collisions


func _collect_slice(sensor: Node, slices: Dictionary) -> void:
	var cost: Dictionary = sensor.call("get_last_slice_cost")
	if int(cost["rays"]) > 0:
		slices[int(cost["frame"])] = cost


func _send_key(pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = KEY_L
	event.pressed = pressed
	Input.parse_input_event(event)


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


## Two stages, so the file can never claim a verdict the run did not reach
## (review finding LIDAR-11). The first version fixed result and exit_code
## BEFORE writing and reading back, so a failed round-trip left "PASS" on disk
## while the run exited 1; and a failed open left the previous run's artifact
## in place.
##
##   1. Any earlier artifact at this path is removed.
##   2. The body is written with result "INCOMPLETE" and read back. If either
##      fails, the run fails and the file - if there is one - says INCOMPLETE.
##   3. Only then is the verdict decided, written and read back again.
func _write_evidence() -> void:
	var directory := ProjectSettings.globalize_path(EVIDENCE_DIR)
	DirAccess.make_dir_recursive_absolute(directory)
	var path := ProjectSettings.globalize_path(_evidence_path())
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)

	_evidence["result"] = "INCOMPLETE"
	_evidence["exit_code"] = null
	var problem := _store_and_read_back(path, "INCOMPLETE")
	if problem != "":
		_failures.append(problem)
		return

	_evidence["checks"] = _checks
	_evidence["failures"] = _failures.duplicate()
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	problem = _store_and_read_back(path, str(_evidence["result"]))
	if problem != "":
		_failures.append(problem)
		return
	print("  evidence: %s (round-trip verified)" % _evidence_path())


## Writes the evidence and reads it back; "" when it came back as written.
func _store_and_read_back(path: String, expected_result: String) -> String:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return "evidence could not be written to %s" % _evidence_path()
	file.store_string(JSON.stringify(_evidence, "  "))
	file.close()
	var written := FileAccess.open(path, FileAccess.READ)
	if written == null:
		return "evidence could not be read back from %s" % _evidence_path()
	var parsed = JSON.parse_string(written.get_as_text())
	written.close()
	if not (parsed is Dictionary) \
			or (parsed as Dictionary).get("scenario_id") != _requested_scenario_id() \
			or (parsed as Dictionary).get("result") != expected_result:
		return "evidence did not round-trip at %s" % _evidence_path()
	return ""


func _finish() -> void:
	_write_evidence()
	for failure in _failures:
		printerr("FAIL: ", failure)
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(), "PASS" if _failures.is_empty() else "FAIL",
		_checks, _failures.size(),
	])
	quit(0 if _failures.is_empty() else 1)
