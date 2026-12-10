extends SceneTree
##
## E2E4 - rendered frame proof.
##
## Runs the real project in a window through the normal renderer, captures a
## chase frame and a top-down helipad frame, and verifies the helipad marking by
## sampling pixels at projected world coordinates rather than by eye. Writes
## test-output/E2E4.json plus both PNG files.
##
##   bash tools/godot.sh --path . --script res://tests/render_probe.gd
##
## This one deliberately does not use --headless: a headless run has no
## rendering device, so it could not prove that anything is drawn at all.

const DroneScript := preload("res://scripts/drone_controller.gd")
const ShippedScene := preload("res://tests/shipped_scene.gd")
const EVIDENCE_DIR := "res://test-output"
const DEFAULT_EVIDENCE_NAME := "E2E4.json"
const DEFAULT_SCENARIO_ID := "E2E4"
const DEFAULT_RESULT_LABEL := "RENDER"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/render_probe.gd"

## Where this run should write, read from the user arguments after `--`.
##
## Every gate a borrowing contract runs carries this pair, under one rule: a gate
## run under a borrowing contract writes under that contract's namespace. The
## default is left exactly as it was, so the owning contract's own flagless
## reproduction command is untouched. Review pass 12 found this gate among four
## that still wrote their owners' sealed artifacts while only two had been given
## the flag - a site-level fix mistaken for a class-level one.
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


## The invocation that produced this artifact, flags and all. Recording the bare
## command would have a redirected run claim to be the flagless one, whose
## artifact is somebody else's proof.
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

## Both PNGs follow the artifact name, so a redirected run leaves the sealed
## E2E4-chase.png and E2E4-helipad.png alone too.
func _chase_image() -> String:
	return "%s-chase.png" % _requested_evidence_name().get_basename()


func _helipad_image() -> String:
	return "%s-helipad.png" % _requested_evidence_name().get_basename()


## Points on the helipad, with the colour each one must show. The radii follow
## the disc stack in scenes/helipad.tscn: H marking, red centre (< 4.8), white
## ring (4.8 - 5.6), red ring (5.6 - 6.4), white rim (6.4 - 7.0), then grass.
const SAMPLES: Array = [
	{"name": "h_marking", "point": Vector3(0.0, 0.21, 0.0), "expect": "white"},
	{"name": "red_centre", "point": Vector3(3.6, 0.19, 0.0), "expect": "red"},
	{"name": "white_ring", "point": Vector3(5.2, 0.17, 0.0), "expect": "white"},
	{"name": "red_ring", "point": Vector3(6.0, 0.15, 0.0), "expect": "red"},
	{"name": "white_rim", "point": Vector3(6.7, 0.13, 0.0), "expect": "white"},
	{"name": "grass_off_pad", "point": Vector3(12.0, 0.01, 0.0), "expect": "neither"},
]

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var main := ShippedScene.instantiate(str(ProjectSettings.get_setting("application/run/main_scene")))
	root.add_child(main)
	# The session script captures the cursor for play; a probe must give it back.
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	var drone := get_first_node_in_group("drone") as DroneScript
	_check("world_loads", drone != null,
		"drone in the rendered scene: %s" % ("present" if drone != null else "absent"))
	if drone == null:
		_finish()
		return

	# Fly forward so the chase frame shows the drone leaning into the motion and
	# so the drone is clear of the pad for the top-down frame.
	Input.action_press("move_forward")
	await _advance(55)
	Input.action_release("move_forward")
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	var chase := await _capture()
	_save(chase, _chase_image())
	_evidence["chase_size"] = [chase.get_width(), chase.get_height()]
	_evidence["chase_tilt_degrees"] = rad_to_deg((drone.get_node("VisualPivot") as Node3D).rotation.x)
	_check(
		"chase_frame_is_rendered",
		chase.get_width() > 0 and chase.get_height() > 0,
		"%d x %d px" % [chase.get_width(), chase.get_height()],
	)
	var contrast := _luminance_range(chase)
	_evidence["chase_luminance_range"] = contrast
	_check(
		"chase_frame_is_not_blank",
		contrast > 0.15,
		"luminance range %.4f across the frame" % contrast,
	)
	_check(
		"chase_frame_shows_the_forward_lean",
		_evidence["chase_tilt_degrees"] < -1.0,
		"visual pivot pitch %.2f deg while flying forward" % _evidence["chase_tilt_degrees"],
	)

	var top_camera := Camera3D.new()
	top_camera.transform = Transform3D(Basis(Vector3(1, 0, 0), deg_to_rad(-90.0)), Vector3(0.0, 20.0, 0.0))
	root.add_child(top_camera)
	top_camera.current = true
	# The HUD is hidden for this capture. These samples are the 3D marker's own
	# pixels, read out of a full-screen grab by projecting world points into it,
	# and the HUD draws over that screen: the enlarged detection history panel
	# covers (776,298)-(1260,488), which is exactly where the red ring and the
	# white rim project to. Reading the panel's background and calling it a
	# marker fault would be measuring the wrong thing.
	var hud := main.get_node_or_null("HUD") as CanvasLayer
	var hud_was_visible := hud != null and hud.visible
	if hud != null:
		hud.visible = false
	await _advance(2)
	var helipad := await _capture()
	if hud != null:
		hud.visible = hud_was_visible
	_save(helipad, _helipad_image())
	_evidence["helipad_size"] = [helipad.get_width(), helipad.get_height()]

	var sampled := {}
	for sample in SAMPLES:
		var screen := top_camera.unproject_position(sample["point"] as Vector3)
		var x := int(round(screen.x))
		var y := int(round(screen.y))
		if x < 0 or y < 0 or x >= helipad.get_width() or y >= helipad.get_height():
			_check("sample_%s" % sample["name"], false, "projected off-frame at (%d, %d)" % [x, y])
			continue
		var colour := helipad.get_pixel(x, y)
		var classified := _classify(colour)
		sampled[sample["name"]] = {
			"screen": [x, y],
			"rgb": [snappedf(colour.r, 0.001), snappedf(colour.g, 0.001), snappedf(colour.b, 0.001)],
			"classified": classified,
			"expected": sample["expect"],
		}
		_check(
			"sample_%s" % sample["name"],
			classified == sample["expect"],
			"(%d, %d) rgb(%.3f, %.3f, %.3f) reads as %s" % [x, y, colour.r, colour.g, colour.b, classified],
		)
	_evidence["helipad_samples"] = sampled
	_finish()


func _capture() -> Image:
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	return root.get_texture().get_image()


func _save(image: Image, filename: String) -> void:
	var absolute := ProjectSettings.globalize_path(EVIDENCE_DIR).path_join(filename)
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	# A failed write must fail the gate: a green render result pointing at a
	# missing or stale PNG would be worse than no proof at all.
	var error := image.save_png(absolute)
	if error != OK or not FileAccess.file_exists(absolute):
		_check("save_%s" % filename, false, "save_png returned error %d for %s" % [error, absolute])
		return
	_evidence[filename] = {
		"path": "%s/%s" % [EVIDENCE_DIR.trim_prefix("res://"), filename],
		"sha256": FileAccess.get_sha256(absolute),
	}
	print("  saved %s" % filename)


## Widest luminance spread across a sampling grid. A black, frozen or single
## colour frame collapses this to nearly zero.
func _luminance_range(image: Image) -> float:
	var lowest := 1.0
	var highest := 0.0
	for row in range(8):
		for column in range(8):
			var pixel := image.get_pixel(
				int(image.get_width() * (column + 0.5) / 8.0),
				int(image.get_height() * (row + 0.5) / 8.0),
			)
			var luminance := pixel.get_luminance()
			lowest = minf(lowest, luminance)
			highest = maxf(highest, luminance)
	return highest - lowest


func _classify(colour: Color) -> String:
	var brightest := maxf(colour.r, maxf(colour.g, colour.b))
	var dimmest := minf(colour.r, minf(colour.g, colour.b))
	if colour.r > 0.35 and colour.r > colour.g * 1.7 and colour.r > colour.b * 1.7:
		return "red"
	if dimmest > 0.55 and brightest - dimmest < 0.12:
		return "white"
	return "neither"


func _finish() -> void:
	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "real-runtime"
	_evidence["baseline_id"] = "BASELINE-RENDER"
	_evidence["command"] = _actual_command()
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	# entrypoint: the declared main scene, drawn by a real rendering device.
	_evidence["observed_layers"] = ["entrypoint"]
	_evidence["godot_version"] = Engine.get_version_info()["string"]
	_evidence["rendering_driver"] = str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "forward_plus"))
	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	var absolute := ProjectSettings.globalize_path(EVIDENCE_DIR).path_join(_requested_evidence_name())
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	var file := FileAccess.open(absolute, FileAccess.WRITE)
	if file == null:
		printerr("FAIL: could not write evidence to %s (error %d)" % [absolute, FileAccess.get_open_error()])
		_failures.append("evidence artifact could not be written at %s" % absolute)
	else:
		file.store_string(JSON.stringify(_evidence, "  "))
		file.close()
	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(),
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	quit(1 if _failures.size() > 0 else 0)


func _check(name: String, condition: bool, detail: String) -> void:
	_checks += 1
	if condition:
		print("  PASS %-34s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])


func _advance(frames: int) -> void:
	for i in range(frames):
		await physics_frame
