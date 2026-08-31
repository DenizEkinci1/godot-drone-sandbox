extends SceneTree
##
## FG2 - FPV rig unit gate.
##
## Instantiates the real drone scene and asserts the boundaries the FPV rig
## promises. Everything here is provable without a rendering device: the mount,
## the pose sync, the exported surface, the cadence gate and the graceful path
## when no image can be produced. Real capture and ring eviction need a drawn
## frame and are proven by the windowed probe instead.
##
##   bash tools/godot.sh --headless --path . --script res://tests/fpv_unit_test.gd

# The global class_name registry is built by the editor and is not available to
# a plain `--script` run, so both types are preloaded explicitly.
const DroneScript := preload("res://scripts/drone_controller.gd")
const RigScript := preload("res://scripts/fpv_camera_rig.gd")

const EXPORTED_PARAMETERS: Array[String] = [
	"fpv_resolution", "fpv_fov", "fpv_pitch_degrees", "pitch_adjust_speed_degrees",
	"capture_enabled", "captures_per_second", "buffer_frame_count",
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
	await process_frame

	# Resolve every node up front and fail fast if the scene is not wired as
	# expected. Reaching into a missing node mid-test leaves the SceneTree
	# running with no path to quit(), and a gate that hangs is worse than one
	# that fails.
	var required := {
		"VisualPivot": Node3D,
		"VisualPivot/FpvRig": Node3D,
		"VisualPivot/FpvRig/FpvViewport": SubViewport,
		"VisualPivot/FpvRig/FpvViewport/FpvCamera": Camera3D,
		"CameraBoom/Camera3D": Camera3D,
	}
	var missing: Array[String] = []
	for path in required:
		var node := drone.get_node_or_null(NodePath(path))
		if node == null or not is_instance_of(node, required[path]):
			missing.append(path)
	if not missing.is_empty():
		for path in missing:
			printerr("FAIL: expected node missing or of the wrong type -> %s" % path)
		print("FPV_UNIT_RESULT=FAIL checks=0 failures=%d" % missing.size())
		quit(1)
		return

	var pivot := drone.get_node("VisualPivot") as Node3D
	var rig := drone.get_node("VisualPivot/FpvRig") as RigScript
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var fpv_camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var chase_camera := drone.get_node("CameraBoom/Camera3D") as Camera3D

	_rig_hangs_off_the_visual_pivot(drone, pivot, rig)
	_subviewport_is_a_live_shared_feed(rig, viewport)
	_chase_camera_is_the_only_current_camera(chase_camera, fpv_camera)
	await _fpv_camera_applies_the_exported_pitch(rig, fpv_camera)
	await _the_pitch_setter_clamps_out_of_range_values(rig)
	await _arrow_keys_sweep_the_pitch_and_reach_the_lens(rig, fpv_camera)
	await _fpv_camera_leans_with_the_visual_pivot(drone, pivot, rig, fpv_camera)
	await _resolution_and_fov_exports_reach_the_feed(rig, viewport, fpv_camera)
	_capture_rate_is_clamped_to_the_supported_band(rig)
	_buffer_bound_never_drops_below_one_frame(rig)
	await _capture_degrades_gracefully_without_a_rendering_device(rig)
	await _the_cadence_gate_fires_only_after_the_interval(rig)
	_disabled_capture_never_attempts_a_frame(rig)
	_every_tuning_value_is_exported(rig)
	_handed_out_frames_are_copies(rig)
	_the_rig_adds_no_collision_to_the_drone(drone)

	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("FPV_UNIT_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	quit(1 if _failures.size() > 0 else 0)


## The rig must hang off the pivot that leans, not off the body. Mounted on the
## body the feed would stay level and the FPV character would be lost.
func _rig_hangs_off_the_visual_pivot(drone: DroneScript, pivot: Node3D, rig: Node3D) -> void:
	_check("rig_parent_is_the_visual_pivot", rig.get_parent() == pivot,
		"parent is %s" % rig.get_parent().name)
	_check("rig_sits_ahead_of_the_drone_centre", rig.position.z < 0.0,
		"rig local z = %.3f (negative is forward)" % rig.position.z)
	_check("rig_is_in_the_lookup_group", rig.is_in_group("fpv_rig"),
		"groups = %s" % str(rig.get_groups()))
	_check("drone_is_still_the_physics_body", drone is CharacterBody3D,
		"drone type = %s" % drone.get_class())


## The feed must redraw every frame and share the main world, or the panel
## freezes on one frame or shows an empty scene.
func _subviewport_is_a_live_shared_feed(rig: RigScript, viewport: SubViewport) -> void:
	_check("feed_updates_every_frame",
		viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS,
		"update mode = %d" % viewport.render_target_update_mode)
	_check("feed_shares_the_main_world", not viewport.own_world_3d,
		"own_world_3d = %s" % viewport.own_world_3d)
	_check("feed_size_matches_the_export",
		viewport.size == rig.fpv_resolution,
		"viewport %s vs export %s" % [viewport.size, rig.fpv_resolution])


## The onboard camera lives inside its own viewport and must never take over the
## screen; the chase camera stays the one the player looks through.
func _chase_camera_is_the_only_current_camera(chase: Camera3D, fpv: Camera3D) -> void:
	var root_camera := root.get_camera_3d()
	_check("root_viewport_uses_the_chase_camera", root_camera == chase,
		"root camera = %s" % ("null" if root_camera == null else root_camera.get_path()))
	_check("fpv_camera_is_not_the_root_camera", root_camera != fpv,
		"root camera = %s" % ("null" if root_camera == null else root_camera.get_path()))
	_check("fpv_camera_belongs_to_the_sub_viewport",
		fpv.get_viewport() is SubViewport,
		"fpv viewport = %s" % fpv.get_viewport().get_class())


## With the drone level the lens must point down by exactly the exported tilt.
func _fpv_camera_applies_the_exported_pitch(rig: RigScript, fpv: Camera3D) -> void:
	rig.get_parent().rotation = Vector3.ZERO
	await _advance(2)
	var forward := -fpv.global_transform.basis.z
	var pitch := rad_to_deg(asin(clampf(forward.y, -1.0, 1.0)))
	_check("fpv_camera_uses_the_exported_pitch",
		absf(pitch - rig.fpv_pitch_degrees) < 0.5,
		"lens pitch %.3f deg vs export %.3f deg" % [pitch, rig.fpv_pitch_degrees])


## fpv_pitch_degrees is written by code (the arrow-key sweep below), not only
## dragged in the Inspector, so the export_range slider bound is not what
## actually protects the camera from an absurd angle - the setter has to.
func _the_pitch_setter_clamps_out_of_range_values(rig: RigScript) -> void:
	rig.fpv_pitch_degrees = -500.0
	_check("the_setter_clamps_a_value_far_below_the_minimum",
		is_equal_approx(rig.fpv_pitch_degrees, RigScript.MIN_PITCH_DEGREES),
		"fpv_pitch_degrees = %.2f (expected the minimum, %.2f)" % [
			rig.fpv_pitch_degrees, RigScript.MIN_PITCH_DEGREES])
	rig.fpv_pitch_degrees = 500.0
	_check("the_setter_clamps_a_value_far_above_the_maximum",
		is_equal_approx(rig.fpv_pitch_degrees, RigScript.MAX_PITCH_DEGREES),
		"fpv_pitch_degrees = %.2f (expected the maximum, %.2f)" % [
			rig.fpv_pitch_degrees, RigScript.MAX_PITCH_DEGREES])
	rig.fpv_pitch_degrees = -12.0
	await process_frame


## The whole point of the feature: holding Down tilts the lens further toward
## the ground, holding Up brings it back level, and holding either long enough
## reaches its clamp rather than overshooting past it. Driven through the real
## Input actions - the same ones a key press feeds - not by calling a method
## directly, since the input wiring itself is what this proves.
func _arrow_keys_sweep_the_pitch_and_reach_the_lens(rig: RigScript, fpv: Camera3D) -> void:
	rig.get_parent().rotation = Vector3.ZERO
	rig.fpv_pitch_degrees = -12.0
	await process_frame

	_check("neither_arrow_key_leaves_the_pitch_unchanged",
		is_equal_approx(rig.fpv_pitch_degrees, -12.0),
		"fpv_pitch_degrees drifted to %.2f with no key held" % rig.fpv_pitch_degrees)

	Input.action_press("fpv_pitch_down")
	for i in range(6):
		await process_frame
	Input.action_release("fpv_pitch_down")
	var after_a_few_frames := rig.fpv_pitch_degrees
	_check("holding_down_tilts_the_lens_further_toward_the_ground",
		after_a_few_frames < -12.0,
		"fpv_pitch_degrees moved to %.2f (expected below -12.0)" % after_a_few_frames)

	# Held long enough, Down must reach the clamp and stop exactly there -
	# never past it, and never short of it given enough time. The frame count
	# is generous rather than derived from a measured delta, so the check does
	# not depend on how fast this machine happens to run headless.
	Input.action_press("fpv_pitch_down")
	for i in range(700):
		await process_frame
	Input.action_release("fpv_pitch_down")
	_check("holding_down_long_enough_reaches_the_minimum_and_stops_there",
		is_equal_approx(rig.fpv_pitch_degrees, RigScript.MIN_PITCH_DEGREES),
		"fpv_pitch_degrees settled at %.2f (expected the minimum, %.2f)" % [
			rig.fpv_pitch_degrees, RigScript.MIN_PITCH_DEGREES])

	# And the lens itself follows, not just the export - the same live-pose
	# assertion _fpv_camera_applies_the_exported_pitch makes, at the new angle.
	await process_frame
	var lens_pitch := _lens_pitch_degrees(fpv)
	_check("the_lens_follows_the_pitch_down_to_the_clamp",
		absf(lens_pitch - rig.fpv_pitch_degrees) < 0.5,
		"lens pitch %.3f deg vs export %.3f deg" % [lens_pitch, rig.fpv_pitch_degrees])

	Input.action_press("fpv_pitch_up")
	for i in range(700):
		await process_frame
	Input.action_release("fpv_pitch_up")
	_check("holding_up_long_enough_reaches_the_maximum_and_stops_there",
		is_equal_approx(rig.fpv_pitch_degrees, RigScript.MAX_PITCH_DEGREES),
		"fpv_pitch_degrees settled at %.2f (expected the maximum, %.2f)" % [
			rig.fpv_pitch_degrees, RigScript.MAX_PITCH_DEGREES])

	rig.fpv_pitch_degrees = -12.0
	await process_frame


## The whole reason for mounting on the pivot: when the drone leans, the feed
## leans with it. A camera left on the body would not move here.
func _fpv_camera_leans_with_the_visual_pivot(
	drone: DroneScript, pivot: Node3D, rig: RigScript, fpv: Camera3D
) -> void:
	# The controller lerps the pivot back toward its velocity-derived target on
	# every physics frame, so its physics step is paused here; otherwise the
	# lean under test decays before the lens can be sampled.
	drone.set_physics_process(false)
	pivot.rotation = Vector3.ZERO
	await process_frame
	var level_pitch := _lens_pitch_degrees(fpv)
	pivot.rotation.x = deg_to_rad(-20.0)
	await process_frame
	var leaned_pitch := _lens_pitch_degrees(fpv)
	var delta_pitch := leaned_pitch - level_pitch
	_check("fpv_feed_leans_with_the_drone",
		absf(delta_pitch - (-20.0)) < 0.5,
		"lens pitch moved %.3f deg for a 20 deg nose-down lean" % delta_pitch)
	pivot.rotation = Vector3.ZERO
	await process_frame
	drone.set_physics_process(true)


func _lens_pitch_degrees(fpv: Camera3D) -> float:
	return rad_to_deg(asin(clampf(-fpv.global_transform.basis.z.y, -1.0, 1.0)))


func _resolution_and_fov_exports_reach_the_feed(
	rig: RigScript, viewport: SubViewport, fpv: Camera3D
) -> void:
	var original_resolution := rig.fpv_resolution
	var original_fov := rig.fpv_fov
	rig.fpv_resolution = Vector2i(original_resolution.x + 96, original_resolution.y + 54)
	rig.fpv_fov = original_fov - 17.0
	await _advance(2)
	_check("resolution_export_resizes_the_feed",
		viewport.size == Vector2i(original_resolution.x + 96, original_resolution.y + 54),
		"viewport %s" % viewport.size)
	_check("fov_export_reaches_the_lens",
		is_equal_approx(fpv.fov, original_fov - 17.0),
		"lens fov %.3f" % fpv.fov)
	rig.fpv_resolution = original_resolution
	rig.fpv_fov = original_fov
	await _advance(2)


## The rate is documented as two to five per second, so values outside that band
## must be pulled back rather than honoured.
func _capture_rate_is_clamped_to_the_supported_band(rig: RigScript) -> void:
	var original := rig.captures_per_second
	rig.captures_per_second = 0.25
	_check("rate_clamps_up_to_the_floor",
		is_equal_approx(rig.get_effective_captures_per_second(), rig.MIN_CAPTURES_PER_SECOND),
		"effective %.3f for a requested 0.25" % rig.get_effective_captures_per_second())
	rig.captures_per_second = 60.0
	_check("rate_clamps_down_to_the_ceiling",
		is_equal_approx(rig.get_effective_captures_per_second(), rig.MAX_CAPTURES_PER_SECOND),
		"effective %.3f for a requested 60.0" % rig.get_effective_captures_per_second())
	rig.captures_per_second = original
	_check("interval_is_the_inverse_of_the_effective_rate",
		is_equal_approx(rig.get_capture_interval(), 1.0 / rig.get_effective_captures_per_second()),
		"interval %.4f s at %.2f fps" % [rig.get_capture_interval(), rig.get_effective_captures_per_second()])


func _buffer_bound_never_drops_below_one_frame(rig: RigScript) -> void:
	var original := rig.buffer_frame_count
	rig.buffer_frame_count = 0
	_check("buffer_bound_floors_at_one", rig.buffer_frame_count == rig.MIN_BUFFER_FRAMES,
		"bound = %d for a requested 0" % rig.buffer_frame_count)
	rig.buffer_frame_count = 100000
	_check("buffer_bound_honours_its_declared_ceiling",
		rig.buffer_frame_count == rig.MAX_BUFFER_FRAMES,
		"bound = %d for a requested 100000" % rig.buffer_frame_count)
	rig.buffer_frame_count = original
	var original_resolution := rig.fpv_resolution
	rig.fpv_resolution = Vector2i(99999, 0)
	_check("feed_resolution_is_clamped_to_its_declared_range",
		rig.fpv_resolution == Vector2i(rig.MAX_FEED_SIDE, rig.MIN_FEED_SIDE),
		"resolution %s for a requested (99999, 0)" % rig.fpv_resolution)
	rig.fpv_resolution = original_resolution


## Headless has no rendering device. Capture must say so and return nothing
## rather than crash, block on a frame that will never be drawn, or store junk.
func _capture_degrades_gracefully_without_a_rendering_device(rig: RigScript) -> void:
	# The resolution exports were exercised just above, and a resize holds the
	# readback off for a couple of frames; let those elapse so this measures the
	# no-device path rather than the not-yet-drawn one.
	await _advance(4)
	_check("capability_is_unknown_before_anything_tries",
		rig.get_feed_capability() == rig.FeedCapability.UNKNOWN
			or rig.get_feed_capability() == rig.FeedCapability.UNAVAILABLE,
		"capability is %d before the first probe" % rig.get_feed_capability())
	var skipped_before := rig.get_skipped_capture_count()
	var buffer := rig.capture_now()
	_check("capture_returns_an_empty_buffer_without_a_device", buffer.is_empty(),
		"returned %d bytes" % buffer.size())
	_check("nothing_invalid_is_stored", rig.get_buffered_frame_count() == 0,
		"buffer holds %d frames" % rig.get_buffered_frame_count())
	_check("the_skip_is_counted", rig.get_skipped_capture_count() == skipped_before + 1,
		"skipped went %d -> %d" % [skipped_before, rig.get_skipped_capture_count()])
	_check("latest_frame_is_empty_when_nothing_was_captured",
		rig.get_latest_frame().is_empty(),
		"latest frame holds %d bytes" % rig.get_latest_frame().size())
	_check("a_failed_probe_marks_the_feed_uncapturable",
		rig.get_feed_capability() == rig.FeedCapability.UNAVAILABLE and not rig.feed_is_capturable(),
		"capability is %d after a failed probe" % rig.get_feed_capability())


## Drives the cadence with controlled deltas. Headless frames advance far faster
## than real time, so a wall-clock wait would never reach a 4 Hz interval inside
## a bounded number of frames; _process is the engine's own entry point and is
## called here directly with a known delta.
func _the_cadence_gate_fires_only_after_the_interval(rig: RigScript) -> void:
	rig.set_process(false)
	rig.capture_enabled = true
	var interval := rig.get_capture_interval()

	# The latch from the earlier probe would suppress the cadence entirely, so
	# the gate is measured on a second rig that has not probed yet.
	var fresh := (load("res://scenes/drone.tscn") as PackedScene).instantiate()
	root.add_child(fresh)
	await process_frame
	var probe := fresh.get_node("VisualPivot/FpvRig") as RigScript
	probe.set_process(false)
	probe.capture_enabled = true

	var before_short := probe.get_skipped_capture_count()
	probe._process(interval * 0.4)
	_check("no_capture_before_the_interval_elapses",
		probe.get_skipped_capture_count() == before_short,
		"%.3f s of a %.3f s interval produced %d attempts" % [
			interval * 0.4, interval, probe.get_skipped_capture_count() - before_short])

	var before_long := probe.get_skipped_capture_count()
	probe._process(interval * 0.7)
	_check("one_capture_once_the_interval_is_reached",
		probe.get_skipped_capture_count() == before_long + 1,
		"crossing the interval produced %d attempt(s)" % (
			probe.get_skipped_capture_count() - before_long))

	# A frame hitch must drop the captures it missed, not fire a burst that
	# exceeds the declared rate. Measured on a second fresh rig, because the one
	# above has now latched off after its failed probe.
	var burst_scene := (load("res://scenes/drone.tscn") as PackedScene).instantiate()
	root.add_child(burst_scene)
	await process_frame
	var burst_rig := burst_scene.get_node("VisualPivot/FpvRig") as RigScript
	burst_rig.set_process(false)
	burst_rig.capture_enabled = true
	var before_burst := burst_rig.get_skipped_capture_count()
	burst_rig._process(interval * 10.0)
	_check("a_long_hitch_drops_captures_instead_of_bursting",
		burst_rig.get_skipped_capture_count() == before_burst + 1,
		"a %.2f s frame produced %d attempt(s)" % [
			interval * 10.0, burst_rig.get_skipped_capture_count() - before_burst])
	burst_scene.queue_free()
	await process_frame

	# That attempt failed, so the cadence must now be latched off rather than
	# retrying several times a second for the rest of the run.
	var before_latched := probe.get_skipped_capture_count()
	probe._process(interval * 10.0)
	probe._process(interval * 10.0)
	_check("the_cadence_latches_off_after_a_failed_probe",
		probe.get_skipped_capture_count() == before_latched,
		"two further intervals produced %d attempts" % (
			probe.get_skipped_capture_count() - before_latched))
	fresh.queue_free()
	await process_frame
	rig.set_process(true)


func _disabled_capture_never_attempts_a_frame(rig: RigScript) -> void:
	rig.set_process(false)
	rig.capture_enabled = false
	var before := rig.get_skipped_capture_count()
	rig._process(rig.get_capture_interval() * 5.0)
	_check("disabled_capture_stays_idle", rig.get_skipped_capture_count() == before,
		"attempts went %d -> %d while disabled" % [before, rig.get_skipped_capture_count()])
	rig.capture_enabled = true
	rig.set_process(true)


func _every_tuning_value_is_exported(rig: RigScript) -> void:
	var exported: Dictionary = {}
	for property in rig.get_property_list():
		if int(property["usage"]) & PROPERTY_USAGE_EDITOR:
			exported[property["name"]] = true
	var missing: Array[String] = []
	for name in EXPORTED_PARAMETERS:
		if not exported.has(name):
			missing.append(name)
	_check("every_tuning_value_is_exported", missing.is_empty(),
		"missing exports: %s" % str(missing))


## A caller writing into a frame it was handed must not reach into the ring.
## Without a device the ring stays empty, so this checks the copy contract on
## the empty path and the windowed probe checks it on a real frame.
func _handed_out_frames_are_copies(rig: RigScript) -> void:
	var handed := rig.get_latest_frame()
	handed.append(1)
	_check("a_handed_out_frame_is_detached_from_the_ring",
		rig.get_latest_frame().is_empty(),
		"ring still reports %d bytes after the caller appended" % rig.get_latest_frame().size())


## The rig is visual only. If it ever brought a collider the drone would start
## bumping into the world with its camera.
func _the_rig_adds_no_collision_to_the_drone(drone: DroneScript) -> void:
	var shapes := 0
	for child in drone.get_children():
		if child is CollisionShape3D:
			shapes += 1
	_check("drone_still_has_exactly_one_collision_shape", shapes == 1,
		"found %d collision shapes on the body" % shapes)
	_check("rig_subtree_has_no_collision_shape",
		_count_collision_shapes(drone.get_node("VisualPivot/FpvRig")) == 0,
		"rig subtree carries %d collision shapes" % _count_collision_shapes(
			drone.get_node("VisualPivot/FpvRig")))


func _count_collision_shapes(node: Node) -> int:
	var total := 0
	for child in node.get_children():
		if child is CollisionShape3D:
			total += 1
		total += _count_collision_shapes(child)
	return total


func _advance(frames: int) -> void:
	for i in range(frames):
		await physics_frame
	await process_frame


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-52s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])
