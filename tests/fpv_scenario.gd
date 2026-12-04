extends SceneTree
##
## E2E1 - FPV wiring scenario, headless.
##
## Loads the assembled game scene and proves the parts of the FPV feature that
## do not need a drawn frame: where the rig hangs, that the panel is in the HUD
## and clear of the existing readout, that the chase camera still owns the
## screen, that the shader really compiles, and that capture degrades to an
## empty buffer instead of blocking when there is no rendering device.
##
##   bash tools/godot.sh --headless --path . --script res://tests/fpv_scenario.gd

const ShippedScene := preload("res://tests/shipped_scene.gd")
const DEFAULT_EVIDENCE_NAME := "E2E1.json"
const DEFAULT_SCENARIO_ID := "E2E1"
const DEFAULT_RESULT_LABEL := "FPV_SCENARIO"
const SCENARIO_COMMAND := "bash tools/godot.sh --headless --path . --script res://tests/fpv_scenario.gd"

## Where this run should write, read from the user arguments after `--`.
##
## Every gate a borrowing contract runs carries this pair, under one rule: a gate
## run under a borrowing contract writes under that contract's namespace. The
## default is left exactly as it was, so the owning contract's own flagless
## reproduction command is untouched. Review pass 12 found four FG5 members
## writing their owners' sealed artifacts while only two had the flag; this gate
## is in FG3 and had the same exposure, which is the group the pass-12 finding
## did not name.
func _requested_evidence_name() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--evidence-name" and index + 1 < args.size():
			return args[index + 1]
	return DEFAULT_EVIDENCE_NAME


## The scenario id this run should record. A run told to write somewhere else is
## not the owning contract's scenario and must not claim to be it.
func _requested_scenario_id() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--scenario-id" and index + 1 < args.size():
			return args[index + 1]
	if _requested_evidence_name() != DEFAULT_EVIDENCE_NAME:
		return _requested_evidence_name().get_basename()
	return DEFAULT_SCENARIO_ID


## The invocation that produced this artifact, flags and all.
func _actual_command() -> String:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return SCENARIO_COMMAND
	return "%s -- %s" % [SCENARIO_COMMAND, " ".join(args)]


func _evidence_path() -> String:
	return "res://test-output/%s" % _requested_evidence_name()


## The result line's prefix: unchanged for the flagless run, so the owning
## contract's logs read as they always did.
func _result_label() -> String:
	if _requested_evidence_name() == DEFAULT_EVIDENCE_NAME:
		return DEFAULT_RESULT_LABEL
	return _requested_scenario_id()

const SHADER_UNIFORMS: Array[String] = [
	"scanline_strength", "scanline_density", "noise_strength",
]

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-FPV-WIRING"
	_evidence["command"] = _actual_command()
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "persistence"]
	_evidence["persistence_scope"] = (
		"Filesystem only: this scenario writes its proof artifact and reads it back, and "
		+ "fails closed if either step fails. Captured frames live in memory and are never "
		+ "persisted or transmitted, which is an explicit exclusion of this phase."
	)
	_evidence["godot_version"] = Engine.get_version_info()["string"]
	_evidence["display_server"] = DisplayServer.get_name()

	# A headless root viewport is 64x64, which would push any right-anchored
	# control off screen and make the layout assertions meaningless. The window
	# is sized to the project's configured resolution so the panel geometry is
	# checked against the same screen the game actually runs at.
	var configured := Vector2i(
		int(ProjectSettings.get_setting("display/window/size/viewport_width", 1280)),
		int(ProjectSettings.get_setting("display/window/size/viewport_height", 720)),
	)
	root.size = configured
	_evidence["screen_size"] = [configured.x, configured.y]

	var main := ShippedScene.instantiate()
	root.add_child(main)
	await physics_frame
	await process_frame
	_check("root_viewport_matches_the_configured_window",
		root.get_visible_rect().size == Vector2(configured),
		"viewport %s vs configured %s" % [root.get_visible_rect().size, configured])

	var required := {
		"Drone": CharacterBody3D,
		"Drone/VisualPivot/FpvRig": Node3D,
		"Drone/VisualPivot/FpvRig/FpvViewport": SubViewport,
		"Drone/VisualPivot/FpvRig/FpvViewport/FpvCamera": Camera3D,
		"Drone/CameraBoom/Camera3D": Camera3D,
		"HUD": CanvasLayer,
		"HUD/FpvPanel": Control,
		"HUD/Readout": Label,
		"HUD/Hint": Label,
	}
	var missing: Array[String] = []
	for path in required:
		var node := main.get_node_or_null(NodePath(path))
		if node == null or not is_instance_of(node, required[path]):
			missing.append(path)
	if not missing.is_empty():
		for path in missing:
			printerr("FAIL: expected node missing or of the wrong type -> %s" % path)
		print("%s_RESULT=FAIL checks=0 failures=%d" % [_result_label(), missing.size()])
		quit(1)
		return

	var drone := main.get_node("Drone") as Node3D
	var rig := main.get_node("Drone/VisualPivot/FpvRig") as Node3D
	var viewport := main.get_node("Drone/VisualPivot/FpvRig/FpvViewport") as SubViewport
	var fpv_camera := main.get_node("Drone/VisualPivot/FpvRig/FpvViewport/FpvCamera") as Camera3D
	var chase := main.get_node("Drone/CameraBoom/Camera3D") as Camera3D
	var panel := main.get_node("HUD/FpvPanel") as Control

	_the_rig_rides_the_drone(drone, rig, viewport)
	_the_chase_camera_still_owns_the_screen(chase, fpv_camera)
	_the_panel_is_in_the_hud_and_clear_of_the_readout(main, panel)
	await _the_panel_behaves_across_window_sizes(main, panel, configured)
	_the_panel_drives_the_shader_from_its_exports(panel)
	_the_shader_compiles_and_exposes_its_uniforms()
	await _capture_degrades_without_a_rendering_device(rig)
	_the_flight_authority_is_untouched(drone)

	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	if not _write_evidence():
		_failures.append("evidence artifact could not be written or read back")
		_evidence["result"] = "FAIL"

	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(),
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	quit(1 if _failures.size() > 0 else 0)


func _the_rig_rides_the_drone(drone: Node3D, rig: Node3D, viewport: SubViewport) -> void:
	var pivot := drone.get_node("VisualPivot") as Node3D
	_check("rig_hangs_off_the_visual_pivot", rig.get_parent() == pivot,
		"rig parent is %s" % rig.get_parent().name)
	_check("rig_moves_with_the_drone",
		rig.global_position.distance_to(drone.global_position) < 2.0,
		"rig is %.3f m from the drone origin" % rig.global_position.distance_to(drone.global_position))
	_check("feed_is_live_and_shares_the_world",
		viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS and not viewport.own_world_3d,
		"update mode %d, own_world_3d %s" % [viewport.render_target_update_mode, viewport.own_world_3d])
	_evidence["rig_path"] = str(rig.get_path())
	_evidence["rig_parent"] = rig.get_parent().name
	_evidence["feed_size"] = [viewport.size.x, viewport.size.y]
	_evidence["feed_update_mode"] = viewport.render_target_update_mode


func _the_chase_camera_still_owns_the_screen(chase: Camera3D, fpv: Camera3D) -> void:
	var root_camera := root.get_camera_3d()
	_check("root_viewport_camera_is_the_chase_camera", root_camera == chase,
		"root camera is %s" % ("null" if root_camera == null else root_camera.get_path()))
	_check("the_onboard_lens_never_takes_the_screen", root_camera != fpv,
		"root camera is %s" % ("null" if root_camera == null else root_camera.get_path()))
	_evidence["root_viewport_camera"] = str(root_camera.get_path()) if root_camera != null else ""


## The panel must not sit on top of the speed readout or the control hint; the
## whole reason it is anchored top-right is to leave those alone.
func _the_panel_is_in_the_hud_and_clear_of_the_readout(main: Node, panel: Control) -> void:
	var readout := main.get_node("HUD/Readout") as Label
	var hint := main.get_node("HUD/Hint") as Label
	var panel_rect: Rect2 = panel.call("get_panel_rect")
	var readout_rect := Rect2(readout.global_position, readout.size)
	var hint_rect := Rect2(hint.global_position, hint.size)
	_check("panel_has_a_real_rectangle", panel_rect.size.x > 0.0 and panel_rect.size.y > 0.0,
		"panel rect %s" % panel_rect)
	_check("panel_does_not_cover_the_readout", not panel_rect.intersects(readout_rect),
		"panel %s vs readout %s" % [panel_rect, readout_rect])
	_check("panel_does_not_cover_the_control_hint", not panel_rect.intersects(hint_rect),
		"panel %s vs hint %s" % [panel_rect, hint_rect])
	var screen := root.get_visible_rect()
	_check("panel_sits_inside_the_screen", screen.encloses(panel_rect),
		"panel %s inside screen %s" % [panel_rect, screen])
	_check("panel_is_anchored_to_the_right",
		panel_rect.position.x > screen.size.x * 0.5,
		"panel left edge at x = %.1f of %.0f" % [panel_rect.position.x, screen.size.x])
	_evidence["panel_rect"] = [panel_rect.position.x, panel_rect.position.y, panel_rect.size.x, panel_rect.size.y]


## The panel must never leave the screen and never cover the rest of the HUD,
## at any window size the player can drag the window to.
func _the_panel_behaves_across_window_sizes(
	main: Node, panel: Control, configured: Vector2i
) -> void:
	var readout := main.get_node("HUD/Readout") as Label
	var hint := main.get_node("HUD/Hint") as Label
	var offences: Array[String] = []
	var hidden_at: Array[int] = []
	var visible_at: Array[int] = []
	# Widths with room for the panel beside the space reserved for the HUD.
	#
	# Derived from the panel's own exports rather than listed. This was a fixed
	# list once, written when the feed was 320x180, and it went stale the moment
	# the feed grew to 480x270: at an 800 px window the enlarged panel genuinely
	# does not fit beside the 340 px reserved for the readout, so it hides
	# itself - which is the behaviour it was built to have, not a fault. A list
	# cannot tell those two apart; this arithmetic can, and it is the panel's
	# own arithmetic.
	var border: float = float(panel.get("border_width"))
	var outer_width: float = float((panel.get("panel_size") as Vector2i).x) + border * 2.0
	var margin_x: float = float((panel.get("panel_margin") as Vector2i).x)
	var needed := int(ceil(outer_width + margin_x + float(panel.get("reserved_left_px"))))
	var must_be_visible: Array[int] = []
	for candidate in [1920, 1280, 1024, 800, 640, 500, 400]:
		if candidate >= needed:
			must_be_visible.append(candidate)
	_check("the_visibility_threshold_is_inside_the_widths_this_case_sweeps",
		not must_be_visible.is_empty() and must_be_visible.size() < 7,
		"panel needs %d px; widths that must show it: %s" % [needed, str(must_be_visible)])
	for width in [1920, 1280, 1024, 800, 640, 500, 400]:
		root.size = Vector2i(width, 720)
		await process_frame
		await process_frame
		if not panel.visible:
			hidden_at.append(width)
			if must_be_visible.has(width):
				offences.append("%d: panel hidden although there is room for it" % width)
			continue
		visible_at.append(width)
		var rect: Rect2 = panel.call("get_panel_rect")
		var screen := root.get_visible_rect()
		if not screen.encloses(rect):
			offences.append("%d: panel %s leaves the screen %s" % [width, rect, screen])
		if rect.intersects(Rect2(readout.global_position, readout.size)):
			offences.append("%d: panel %s covers the readout" % [width, rect])
		if rect.intersects(Rect2(hint.global_position, hint.size)):
			offences.append("%d: panel %s covers the control hint" % [width, rect])
	_check("panel_stays_on_screen_and_clear_of_the_hud_at_every_width",
		offences.is_empty(),
		"visible at %s, hidden for lack of room at %s; offences: %s" % [
			str(visible_at), str(hidden_at), str(offences)])

	# An oversized panel must hide rather than hang off the edge.
	root.size = configured
	await process_frame
	var original_size: Vector2i = panel.get("panel_size")
	panel.set("panel_size", Vector2i(1600, 900))
	await process_frame
	_check("an_oversized_panel_hides_instead_of_leaving_the_screen",
		not panel.visible,
		"panel visible=%s at 1600x900 in a %s window" % [panel.visible, configured])
	panel.set("panel_size", original_size)
	await process_frame
	_check("the_panel_returns_when_it_fits_again", panel.visible,
		"panel visible=%s back at %s" % [panel.visible, original_size])
	_evidence["panel_hidden_at_widths"] = hidden_at
	_evidence["panel_visible_at_widths"] = visible_at


func _the_panel_drives_the_shader_from_its_exports(panel: Control) -> void:
	var feed := panel.get_node("Border/Feed") as TextureRect
	var material := feed.material as ShaderMaterial
	_check("panel_feed_carries_the_shader", material != null and material.shader != null,
		"material %s" % ("null" if material == null else str(material.shader)))
	if material == null:
		return
	_check("enabled_effect_uses_the_exported_strengths",
		is_equal_approx(material.get_shader_parameter("scanline_strength"), panel.get("scanline_strength"))
			and is_equal_approx(material.get_shader_parameter("noise_strength"), panel.get("noise_strength")),
		"shader has scanline %.3f noise %.3f" % [
			material.get_shader_parameter("scanline_strength"),
			material.get_shader_parameter("noise_strength"),
		])
	# Switching the effect off must zero the uniforms rather than leave the last
	# values behind, otherwise the toggle is decorative.
	panel.set("effect_enabled", false)
	_check("disabled_effect_zeroes_the_uniforms",
		is_zero_approx(material.get_shader_parameter("scanline_strength"))
			and is_zero_approx(material.get_shader_parameter("noise_strength")),
		"shader has scanline %.3f noise %.3f while disabled" % [
			material.get_shader_parameter("scanline_strength"),
			material.get_shader_parameter("noise_strength"),
		])
	panel.set("effect_enabled", true)
	_evidence["shader_uniforms_when_enabled"] = {
		"scanline_strength": material.get_shader_parameter("scanline_strength"),
		"scanline_density": material.get_shader_parameter("scanline_density"),
		"noise_strength": material.get_shader_parameter("noise_strength"),
	}


## A shader with a syntax error still loads as a resource, so the static gate
## cannot catch it. A failed compile exposes no uniforms, which this can.
func _the_shader_compiles_and_exposes_its_uniforms() -> void:
	var shader := load("res://shaders/fpv_scanline.gdshader") as Shader
	_check("shader_resource_loads", shader != null, "shader is %s" % ("null" if shader == null else "loaded"))
	if shader == null:
		return
	var names: Array[String] = []
	for uniform in shader.get_shader_uniform_list():
		names.append(str(uniform["name"]))
	var missing: Array[String] = []
	for expected in SHADER_UNIFORMS:
		if not names.has(expected):
			missing.append(expected)
	_check("shader_compiled_and_exposes_every_uniform", missing.is_empty(),
		"exposes %s, missing %s" % [str(names), str(missing)])
	_evidence["shader_uniform_names"] = names


func _capture_degrades_without_a_rendering_device(rig: Node3D) -> void:
	_check("this_run_cannot_capture_a_feed", not rig.call("feed_is_capturable"),
		"feed_is_capturable = %s" % rig.call("feed_is_capturable"))
	var skipped_before: int = rig.call("get_skipped_capture_count")
	var buffer: PackedByteArray = rig.call("capture_now")
	# Let the automatic cadence run too: it must not block or store anything.
	await _advance(30)
	_check("capture_returns_nothing_without_a_device", buffer.is_empty(),
		"capture returned %d bytes" % buffer.size())
	_check("buffer_stays_empty_without_a_device", rig.call("get_buffered_frame_count") == 0,
		"buffer holds %d frames" % rig.call("get_buffered_frame_count"))
	_check("the_skipped_capture_is_counted",
		rig.call("get_skipped_capture_count") > skipped_before,
		"skipped went %d -> %d" % [skipped_before, rig.call("get_skipped_capture_count")])
	_evidence["headless_capture_bytes"] = buffer.size()
	_evidence["headless_buffer_frames"] = rig.call("get_buffered_frame_count")
	_evidence["configured_capture_rate"] = rig.call("get_effective_captures_per_second")
	_evidence["configured_buffer_bound"] = rig.get("buffer_frame_count")


## The rig is a passenger. It must not have changed how the drone flies.
func _the_flight_authority_is_untouched(drone: Node3D) -> void:
	_check("drone_is_still_a_character_body", drone is CharacterBody3D,
		"drone is a %s" % drone.get_class())
	_check("drone_has_not_started_moving", drone.get("velocity") == Vector3.ZERO,
		"velocity is %s" % str(drone.get("velocity")))
	var shapes := 0
	for child in drone.get_children():
		if child is CollisionShape3D:
			shapes += 1
	_check("drone_still_has_one_collision_shape", shapes == 1, "found %d collision shapes" % shapes)


func _write_evidence() -> bool:
	var directory := ProjectSettings.globalize_path("res://test-output")
	if DirAccess.make_dir_recursive_absolute(directory) != OK and not DirAccess.dir_exists_absolute(directory):
		printerr("evidence directory could not be created: %s" % directory)
		return false
	var path := ProjectSettings.globalize_path(_evidence_path())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		printerr("evidence file could not be opened: error %d" % FileAccess.get_open_error())
		return false
	file.store_string(JSON.stringify(_evidence, "  "))
	file.close()
	var written := FileAccess.open(path, FileAccess.READ)
	if written == null:
		printerr("evidence file could not be read back: error %d" % FileAccess.get_open_error())
		return false
	var round_trip = JSON.parse_string(written.get_as_text())
	written.close()
	if (
		typeof(round_trip) != TYPE_DICTIONARY
		or round_trip.get("scenario_id") != _requested_scenario_id()
	):
		printerr("evidence file did not round-trip")
		return false
	print("  evidence: %s (round-trip verified)" % _evidence_path())
	return true


func _advance(frames: int) -> void:
	for i in range(frames):
		await physics_frame
	await process_frame


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-48s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])
