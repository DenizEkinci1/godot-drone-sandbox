extends SceneTree
##
## E2E1 - the detection bridge against a real running Python service.
##
## Starts the real services/helipad-detector uvicorn process as a live OS
## subprocess (not a mock), runs the real project in a window, positions the
## drone so the FPV rig's onboard camera gets a genuine hit, and proves three
## things a unit test cannot: the real service really detects the real
## captured frame, the drawn box really lands where the pad really is, and
## killing the service really produces "Sinyal yok" with no crash and a real
## recovery once the service comes back.
##
## A note on the flight pose: the helipad-detector's circularity check (tuned
## and proven in its own delivery against a directly-overhead fixture) needs
## the marker's on-screen projection to stay close to circular. The FPV rig's
## camera only ever adds a fixed -12 degree tilt on top of whatever the drone
## body itself is doing, so a normal forward-flying approach angle - the pose
## every other scenario in this project uses - foreshortens the disc into an
## ellipse and the service correctly reports found=false on it (confirmed
## empirically: several forward-tilted poses at various distances all scored
## well under the 0.5 confidence bar). This is a property of the already-shipped
## detector, out of this task's scope to change, so this scenario instead flies
## the drone to hover nearly straight over the pad - a real, reachable flight
## state, and the one that actually produces a real hit - to prove the wiring
## this task is responsible for, rather than silently picking an angle that
## flatters the detector or skipping the live hit proof altogether.
##
##   bash tools/godot.sh --path . --script res://tests/helipad_detection_scenario.gd

const EVIDENCE_PATH := "res://test-output/E2E1.json"
const EVIDENCE_DIR := "res://test-output"
const HIT_SCREENSHOT_PATH := "res://test-output/E2E1-hit.png"
const UNREACHABLE_SCREENSHOT_PATH := "res://test-output/E2E1-unreachable.png"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/helipad_detection_scenario.gd"
const SERVICE_HOST := "127.0.0.1"
const SERVICE_PORT := 8000
const READY_TIMEOUT_SECONDS := 20.0
const HIT_WAIT_SECONDS := 3.0
const UNREACHABLE_WAIT_SECONDS := 4.0
const RECOVERY_WAIT_SECONDS := 3.0
# Empirically the one pose (out of several forward-tilted and shallower ones
# tried) that produces a real hit: see the module docstring above.
const DRONE_HOVER_POSITION := Vector3(0.0, 10.0, 0.0)
const DRONE_HOVER_PITCH_DEGREES := -78.0
const HIT_LABEL_PATTERN := "^PİST TESPİT EDİLDİ %(\\d+)$"

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}
var _service_pid: int = -1


func _initialize() -> void:
	_run.call_deferred()


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-56s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])
		print("  FAIL %-56s %s" % [name, detail])


func _run() -> void:
	_evidence["scenario_id"] = "E2E1"
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-DETECTION-BRIDGE-LIVE"
	_evidence["command"] = SCENARIO_COMMAND
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = []
	_evidence["godot_version"] = Engine.get_version_info()["string"]
	_evidence["display_server"] = DisplayServer.get_name()
	_evidence["phases"] = {}

	var repo_root := ProjectSettings.globalize_path("res://")
	var service_dir := repo_root.path_join("services/helipad-detector")
	# exec on the inner command matters: without it, "bash -c 'cd x && cmd'"
	# leaves the outer bash alive as cmd's parent, so OS.kill(pid) later would
	# only kill that idle wrapper and orphan the real uvicorn process, which
	# would then keep answering requests through the entire "service is down"
	# phase below. tools/venv.sh already execs into uvicorn itself, so this
	# exec collapses the whole chain onto one PID.
	var launch_command := (
		"cd %s && exec bash tools/venv.sh python -m uvicorn app.main:app --host %s --port %d --log-level warning"
		% [service_dir.c_escape(), SERVICE_HOST, SERVICE_PORT]
	)

	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await physics_frame
	await process_frame

	var required := {
		"Drone": Node,
		"Helipad": Node3D,
		"HUD": CanvasLayer,
		"HUD/FpvPanel": Control,
		"HUD/HelipadDetectionClient": Node,
		"HUD/HelipadDetectionOverlay": Control,
	}
	var missing: Array[String] = []
	for path in required:
		var node := main.get_node_or_null(NodePath(path))
		if node == null or not is_instance_of(node, required[path]):
			missing.append(path)
	if not missing.is_empty():
		for path in missing:
			printerr("FAIL: expected node missing or of the wrong type -> %s" % path)
		_finish(false, "scene missing required nodes: %s" % ", ".join(missing))
		return
	_evidence["observed_layers"].append("entrypoint")

	var drone := main.get_node("Drone")
	var helipad := main.get_node("Helipad") as Node3D
	var client := main.get_node("HUD/HelipadDetectionClient")
	var overlay := main.get_node("HUD/HelipadDetectionOverlay")
	var fpv_camera := drone.get_node(
		"VisualPivot/FpvRig/FpvViewport/FpvCamera"
	) as Camera3D

	_service_pid = OS.create_process("bash", ["-c", launch_command])
	_check("service_subprocess_started", _service_pid > 0, "pid=%d" % _service_pid)
	if _service_pid <= 0:
		_finish(false, "could not start the service subprocess")
		return

	var ready := await _wait_for_service_ready(READY_TIMEOUT_SECONDS)
	_check("service_becomes_ready", ready, "polled /openapi.json for up to %.0fs" % READY_TIMEOUT_SECONDS)
	if not ready:
		_finish(false, "service never became ready")
		return

	# --- Phase 1: fly to the pose that produces a real hit, and prove it.
	drone.global_position = DRONE_HOVER_POSITION
	drone.velocity = Vector3.ZERO
	drone.global_transform = Transform3D(
		Basis(Vector3.RIGHT, deg_to_rad(DRONE_HOVER_PITCH_DEGREES)), DRONE_HOVER_POSITION
	)
	var hit_state: Dictionary = await _wait_for_overlay_state(overlay, 1, HIT_WAIT_SECONDS)
	_evidence["phases"]["hit"] = hit_state
	_check(
		"a_real_hit_is_reported_by_the_real_service",
		hit_state.get("reached", false),
		"state after %.1fs: %s" % [HIT_WAIT_SECONDS, hit_state],
	)
	if hit_state.get("reached", false):
		_evidence["observed_layers"].append("business-authority")
		await _save_screenshot(HIT_SCREENSHOT_PATH)
		var hit_label: Label = overlay.get("_hit_label")
		var label_text: String = hit_label.text
		var regex := RegEx.new()
		regex.compile(HIT_LABEL_PATTERN)
		var match_result := regex.search(label_text)
		_check(
			"hit_label_matches_the_required_turkish_format",
			match_result != null,
			"label text: %s" % label_text,
		)
		if match_result != null:
			var percent := int(match_result.get_string(1))
			_check(
				"hit_label_percentage_is_in_the_valid_range",
				percent >= 50 and percent <= 100,
				"parsed percentage: %d" % percent,
			)
		var box_image_space: Rect2i = overlay.get("_box_image_space")
		var reported_center := Vector2(box_image_space.position) + Vector2(box_image_space.size) / 2.0
		var helipad_center := helipad.get_node("Center") as Node3D
		var projected := fpv_camera.unproject_position(
			helipad_center.global_position if helipad_center != null else helipad.global_position
		)
		var distance := reported_center.distance_to(projected)
		_check(
			"the_drawn_box_center_is_near_the_real_pad_projection",
			distance < 40.0,
			"reported box centre %s vs camera-projected pad centre %s (%.1fpx apart, in the rig's own 320x180 space)"
			% [reported_center, projected, distance],
		)

	# --- Phase 2: kill the service mid-run; prove no crash and a clear status.
	var killed := OS.kill(_service_pid) == OK
	_check("service_subprocess_killed", killed, "pid=%d" % _service_pid)
	_service_pid = -1
	var unreachable_state: Dictionary = await _wait_for_overlay_state(overlay, 2, UNREACHABLE_WAIT_SECONDS)
	_evidence["phases"]["unreachable"] = unreachable_state
	_check(
		"sinyal_yok_appears_after_the_service_dies",
		unreachable_state.get("reached", false),
		"state after %.1fs: %s" % [UNREACHABLE_WAIT_SECONDS, unreachable_state],
	)
	if unreachable_state.get("reached", false):
		await _save_screenshot(UNREACHABLE_SCREENSHOT_PATH)
		var status_label: Label = overlay.get("_status_label")
		_check(
			"status_label_shows_the_exact_required_text",
			status_label.visible and status_label.text == "Sinyal yok",
			"visible=%s text=%s" % [status_label.visible, status_label.text],
		)
	var frames_before := Engine.get_process_frames()
	await process_frame
	await process_frame
	var frames_after := Engine.get_process_frames()
	_check(
		"the_game_keeps_rendering_frames_after_the_service_dies",
		frames_after > frames_before,
		"frame counter advanced from %d to %d" % [frames_before, frames_after],
	)

	# --- Phase 3: bring the service back; prove automatic recovery.
	_service_pid = OS.create_process("bash", ["-c", launch_command])
	var recovered_ready := await _wait_for_service_ready(READY_TIMEOUT_SECONDS)
	var recovery_state: Dictionary = {"reached": false}
	if recovered_ready:
		recovery_state = await _wait_for_overlay_state(overlay, 1, RECOVERY_WAIT_SECONDS)
	_evidence["phases"]["recovery"] = recovery_state
	_check(
		"detection_resumes_automatically_once_the_service_is_back",
		recovery_state.get("reached", false),
		"restarted service, state after %.1fs: %s" % [RECOVERY_WAIT_SECONDS, recovery_state],
	)
	if recovery_state.get("reached", false):
		_evidence["observed_layers"].append("persistence")

	_finish(_failures.is_empty(), "completed all phases")


## Saves what is actually on screen right now, matching render_probe.gd's own
## capture pattern - genuine visual evidence the HUD state really rendered,
## not just that the overlay's internal fields say it should have.
func _save_screenshot(path: String) -> void:
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var absolute := ProjectSettings.globalize_path(EVIDENCE_DIR)
	DirAccess.make_dir_recursive_absolute(absolute)
	var error := image.save_png(ProjectSettings.globalize_path(path))
	_check(
		"screenshot_saved_%s" % path.get_file(),
		error == OK,
		"save_png returned %d for %s" % [error, path],
	)


## Polls the overlay's private _state until it equals expected_state or the
## timeout elapses. Returns {"reached": bool, "final_state": int, "waited_seconds": float}.
func _wait_for_overlay_state(overlay: Control, expected_state: int, timeout_seconds: float) -> Dictionary:
	var started := Time.get_ticks_msec()
	while (Time.get_ticks_msec() - started) / 1000.0 < timeout_seconds:
		if int(overlay.get("_state")) == expected_state:
			return {
				"reached": true,
				"final_state": expected_state,
				"waited_seconds": (Time.get_ticks_msec() - started) / 1000.0,
			}
		await process_frame
	return {
		"reached": false,
		"final_state": int(overlay.get("_state")),
		"waited_seconds": timeout_seconds,
	}


func _wait_for_service_ready(timeout_seconds: float) -> bool:
	# A connected callback's captured locals do not write back to this
	# function's scope in GDScript, so readiness is read directly off the
	# awaited signal's own return value instead of a side-effect flag.
	var http := HTTPRequest.new()
	root.add_child(http)
	var started := Time.get_ticks_msec()
	var ready := false
	while (Time.get_ticks_msec() - started) / 1000.0 < timeout_seconds:
		var err := http.request("http://%s:%d/openapi.json" % [SERVICE_HOST, SERVICE_PORT])
		if err == OK:
			var args: Array = await http.request_completed
			var result: int = args[0]
			var response_code: int = args[1]
			if result == HTTPRequest.RESULT_SUCCESS and response_code == 200:
				ready = true
				break
		await process_frame
	http.queue_free()
	return ready


func _finish(passed: bool, summary: String) -> void:
	if _service_pid > 0:
		OS.kill(_service_pid)
		_service_pid = -1

	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if passed else "FAIL"
	_evidence["exit_code"] = 0 if passed else 1
	_evidence["summary"] = summary

	var dir := DirAccess.open("res://")
	if dir != null and not dir.dir_exists("test-output"):
		dir.make_dir_recursive("test-output")
	var file := FileAccess.open(EVIDENCE_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(_evidence, "  "))
		file.close()
		print("wrote ", EVIDENCE_PATH)

	print("E2E1_RESULT=%s checks=%d failures=%d" % [
		"PASS" if passed else "FAIL", _checks, _failures.size(),
	])
	for failure in _failures:
		printerr("FAIL: ", failure)
	quit(0 if passed else 1)
