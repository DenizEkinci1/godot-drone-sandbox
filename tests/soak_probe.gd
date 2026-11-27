extends SceneTree
##
## E2E2 - the ten-minute soak.
##
## Runs the real scene, in a real window, uninterrupted, for a full ten minutes
## with all four features active and the drone continuously crossing the
## degradation bands, and asks whether anything drifts.
##
##   bash tools/godot.sh --path . --script res://tests/soak_probe.gd
##
## What is measured, and why it is not simply the frame rate:
##
## tests/fpv_render_probe.gd already documents that on this machine the main
## loop stays pinned to the display refresh whatever is asked of it - vsync
## disabled, Engine.max_fps zeroed, all of it still delivers the monitor's rate.
## Godot's own documentation adds that TIME_FPS is only updated once a second.
## So an average frame rate here would read the monitor back to itself and would
## say "60" however expensive the scene became. It is recorded, because it is
## what the acceptance criterion names, but it is not what the pass rests on.
##
## What carries the signal instead is drift over the run, which is exactly the
## workflow Unity's own memory-leak documentation prescribes and what Godot's
## Performance monitors are for: static memory, live node and object counts, and
## orphaned nodes - which Godot documents as a leak indicator. Each is compared
## between the first third of the run and the last third, so a slow upward trend
## is caught rather than a single end-of-run reading that a garbage collection
## could have flattered. Frame time is compared the same way, which does
## discriminate even under a pinned loop: a loop pinned at 16.7ms that starts
## missing its deadline shows up as a rising mean and as late frames.
##
## Every threshold is an @export-style constant here with its reasoning, so a
## failure says which budget was exceeded and by how much rather than just
## "soak failed".

const DEFAULT_EVIDENCE_NAME := "FINAL-POLISH-SOAK.json"
const DEFAULT_SCENARIO_ID := "E2E2"
const DEFAULT_RESULT_LABEL := "SOAK"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/soak_probe.gd"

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

const TEST_SETTINGS_PATH := "user://__final_polish_soak_settings.cfg"

## Full duration. The acceptance criterion is a ten-minute uninterrupted run, so
## this is ten real minutes rather than an accelerated proxy.
const SOAK_SECONDS := 600.0
## How often a sample is taken. Every two seconds gives 300 samples, enough for
## a trend without the sampling itself becoming the load being measured.
const SAMPLE_INTERVAL_SECONDS := 2.0
## Samples ignored at the start, while shaders compile and the scene settles.
const WARMUP_SECONDS := 10.0

## Static memory may grow by at most this much between the first and last third.
## The ring buffer, the history and the shader cache all legitimately settle
## into a steady size; what must not happen is unbounded growth.
const MAX_MEMORY_GROWTH_BYTES := 8 * 1024 * 1024
## Orphans are nodes outside the tree. Godot's documentation calls them a leak
## indicator, and this scene creates none by design, so the count must not rise
## at all across the run.
const MAX_ORPHAN_GROWTH := 0
## Live nodes and objects settle at a fixed count: the history panel recycles
## its rows and nothing else is created per frame.
const MAX_NODE_GROWTH := 8
const MAX_OBJECT_GROWTH := 256
## Frame time may not drift upward by more than a tenth between the first and
## last third of the run.
const MAX_FRAME_TIME_GROWTH_RATIO := 1.10

## How far out the drone flies. Past lost_distance, so every lap crosses the
## clean band, the degradation ramp and a full blackout, exercising the
## detection gate's suspend and resume repeatedly.
const FLIGHT_RADIUS_METRES := 320.0
## Seconds for one out-and-back lap.
const LAP_SECONDS := 40.0

## Detection traffic is driven synthetically, by emitting the client's own
## outcome signals rather than by running the Python service.
##
## That is deliberate and it is what makes this check mean anything: without it
## no detection ever fires here, the history stays empty for the whole run, and
## the "history stays within its cap" and "no nodes accumulate" checks would
## pass while proving nothing about the feature they name. What the soak is
## looking for is drift on the Godot side - rows created and recycled, entries
## appended and evicted - and these signals are the exact interface the history
## and its panel consume, so driving them exercises the real code path. The HTTP
## path itself is not what this measures and is covered live elsewhere.
##
## One sighting every few seconds fills the 50-entry ring many times over across
## ten minutes, so eviction runs continuously rather than never.
const SECONDS_PER_SIGHTING := 2.5
const SIGHTING_HOLD_SECONDS := 1.0

var _failures: Array[String] = []
var _checks: int = 0
var _samples: Array[Dictionary] = []


func _initialize() -> void:
	_run.call_deferred()


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-52s %s" % [name, detail])
	else:
		_failures.append("%s: %s" % [name, detail])
		print("  FAIL %-52s %s" % [name, detail])


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		printerr("FAIL: the soak needs a real rendering device; run it without --headless")
		quit(1)
		return

	var packed := load("res://scenes/main.tscn") as PackedScene
	var scene := packed.instantiate()
	var store := scene.get_node_or_null("HUD/SettingsStore")
	if store != null:
		# Redirected before the scene enters the tree, so a soak never rewrites
		# the player's own settings.
		store.settings_path = TEST_SETTINGS_PATH
	root.add_child(scene)

	var drone := scene.get_node_or_null("Drone")
	var link := scene.get_node_or_null("FpvSignalLink")
	var history := scene.get_node_or_null("HUD/DetectionHistory")
	var client := scene.get_node_or_null("HUD/HelipadDetectionClient")
	if drone == null or link == null or history == null or client == null:
		printerr("FAIL: the scene is missing a node the soak needs")
		quit(1)
		return

	print("  soaking for %.0f seconds with the drone crossing the degradation bands" % SOAK_SECONDS)
	print("  sampling every %.0fs; renderer %s" % [
		SAMPLE_INTERVAL_SECONDS, RenderingServer.get_video_adapter_name()])

	var started := Time.get_ticks_msec()
	var next_sample := WARMUP_SECONDS
	var last_frame_usec := Time.get_ticks_usec()
	var frame_times: Array[float] = []
	var elapsed := 0.0
	var next_sighting := 1.0
	var sighting_ends := -1.0
	var sightings_driven := 0

	while elapsed < SOAK_SECONDS:
		await process_frame
		var now_usec := Time.get_ticks_usec()
		frame_times.append(float(now_usec - last_frame_usec) / 1000.0)
		last_frame_usec = now_usec
		elapsed = float(Time.get_ticks_msec() - started) / 1000.0

		# Fly a continuous out-and-back lap so the run keeps crossing the clean
		# band, the ramp and the blackout rather than sitting in one state.
		var phase := fmod(elapsed, LAP_SECONDS) / LAP_SECONDS
		var distance: float = FLIGHT_RADIUS_METRES * (
			phase * 2.0 if phase < 0.5 else (1.0 - phase) * 2.0
		)
		var heading := elapsed * 0.05
		drone.global_position = Vector3(
			cos(heading) * distance, 1.6 + sin(elapsed * 0.1) * 4.0, sin(heading) * distance
		)

		# Synthetic detection traffic, so the history and its panel are actually
		# under load for the whole run rather than sitting empty.
		if sighting_ends > 0.0 and elapsed >= sighting_ends:
			client.detections_updated.emit([])
			sighting_ends = -1.0
		elif sighting_ends > 0.0:
			# A sighting in progress keeps producing hits, which is what makes
			# the episode logic and the panel repaint on every one of them.
			client.detections_updated.emit([_detection(Rect2i(20, 20, 60, 60), 0.5 + fmod(elapsed, 0.4))])
		elif elapsed >= next_sighting:
			client.detections_updated.emit([_detection(Rect2i(20, 20, 60, 60), 0.5)])
			sighting_ends = elapsed + SIGHTING_HOLD_SECONDS
			next_sighting = elapsed + SECONDS_PER_SIGHTING
			sightings_driven += 1

		if elapsed >= next_sample:
			next_sample += SAMPLE_INTERVAL_SECONDS
			var mean_frame_ms := 0.0
			for value in frame_times:
				mean_frame_ms += value
			mean_frame_ms /= maxf(float(frame_times.size()), 1.0)
			frame_times.clear()
			_samples.append({
				"elapsed_seconds": snappedf(elapsed, 0.01),
				"memory_static": int(Performance.get_monitor(Performance.MEMORY_STATIC)),
				"node_count": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
				"orphan_count": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
				"object_count": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
				"fps": snappedf(Performance.get_monitor(Performance.TIME_FPS), 0.01),
				"mean_frame_ms": snappedf(mean_frame_ms, 0.004),
				"history_entries": history.call("get_entry_count"),
				"blacked_out": bool(link.call("is_blacked_out")),
			})
			if _samples.size() % 30 == 0:
				print("    %5.0fs  mem %8d  nodes %4d  orphans %3d  frame %.2fms" % [
					elapsed, _samples[-1]["memory_static"], _samples[-1]["node_count"],
					_samples[-1]["orphan_count"], _samples[-1]["mean_frame_ms"]])

	print("  drove %d synthetic sightings through the history" % sightings_driven)
	_evaluate(elapsed, sightings_driven)
	_write_evidence(elapsed, sightings_driven)

	print("%s_RESULT=%s checks=%d failures=%d samples=%d" % [
		_result_label(),
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(), _samples.size(),
	])
	for failure in _failures:
		printerr("FAIL: ", failure)
	scene.queue_free()
	if FileAccess.file_exists(TEST_SETTINGS_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS_PATH))
	quit(1 if not _failures.is_empty() else 0)


## Mean of one sample field over a slice of the run.
func _mean(field: String, from_index: int, to_index: int) -> float:
	var total := 0.0
	var count := 0
	for index in range(from_index, mini(to_index, _samples.size())):
		total += float(_samples[index][field])
		count += 1
	return total / maxf(float(count), 1.0)


func _max(field: String) -> int:
	var highest := 0
	for sample in _samples:
		highest = maxi(highest, int(sample[field]))
	return highest


## First third against last third. A trend, not an end-point: a single final
## reading can be flattered by whatever the engine happened to release just
## before it, and would miss a slow steady climb entirely.
func _evaluate(elapsed: float, sightings_driven: int) -> void:
	_check("the_run_lasted_the_full_ten_minutes", elapsed >= SOAK_SECONDS,
		"ran for %.1f seconds against a %.0f second target" % [elapsed, SOAK_SECONDS])
	_check("enough_samples_were_taken_to_show_a_trend", _samples.size() >= 100,
		"%d samples at %.0fs intervals" % [_samples.size(), SAMPLE_INTERVAL_SECONDS])
	if _samples.size() < 6:
		return

	var third := _samples.size() / 3
	var first_from := 0
	var first_to := third
	var last_from := _samples.size() - third
	var last_to := _samples.size()

	var memory_first := _mean("memory_static", first_from, first_to)
	var memory_last := _mean("memory_static", last_from, last_to)
	var memory_growth := memory_last - memory_first
	_check("static_memory_does_not_climb_across_the_run",
		memory_growth <= float(MAX_MEMORY_GROWTH_BYTES),
		"%.0f bytes in the first third, %.0f in the last: growth %.0f against a %d allowance" % [
			memory_first, memory_last, memory_growth, MAX_MEMORY_GROWTH_BYTES])

	var orphan_first := _mean("orphan_count", first_from, first_to)
	var orphan_last := _mean("orphan_count", last_from, last_to)
	_check("no_orphaned_nodes_accumulate",
		orphan_last - orphan_first <= float(MAX_ORPHAN_GROWTH),
		"%.2f orphans in the first third, %.2f in the last (peak %d)" % [
			orphan_first, orphan_last, _max("orphan_count")])

	var nodes_first := _mean("node_count", first_from, first_to)
	var nodes_last := _mean("node_count", last_from, last_to)
	_check("the_live_node_count_settles",
		nodes_last - nodes_first <= float(MAX_NODE_GROWTH),
		"%.1f nodes in the first third, %.1f in the last: growth %.1f against a %d allowance" % [
			nodes_first, nodes_last, nodes_last - nodes_first, MAX_NODE_GROWTH])

	var objects_first := _mean("object_count", first_from, first_to)
	var objects_last := _mean("object_count", last_from, last_to)
	_check("the_live_object_count_settles",
		objects_last - objects_first <= float(MAX_OBJECT_GROWTH),
		"%.1f objects in the first third, %.1f in the last: growth %.1f against a %d allowance" % [
			objects_first, objects_last, objects_last - objects_first, MAX_OBJECT_GROWTH])

	var frame_first := _mean("mean_frame_ms", first_from, first_to)
	var frame_last := _mean("mean_frame_ms", last_from, last_to)
	var ratio := frame_last / maxf(frame_first, 0.0001)
	_check("frame_time_does_not_drift_upward",
		ratio <= MAX_FRAME_TIME_GROWTH_RATIO,
		"%.3f ms in the first third, %.3f in the last: ratio %.3f against a %.2f ceiling" % [
			frame_first, frame_last, ratio, MAX_FRAME_TIME_GROWTH_RATIO])

	# The history is the one structure that grows with events rather than with
	# time, so its cap is what keeps the run bounded. Asserted directly - and
	# only after confirming it was actually filled far past that cap, because
	# "never exceeded 50" is trivially true of a history nothing ever wrote to.
	_check("the_history_was_driven_well_past_its_own_cap",
		sightings_driven > 100,
		"%d sightings driven against a 50-entry cap" % sightings_driven)
	_check("the_detection_history_stays_within_its_cap",
		_max("history_entries") <= 50 and _max("history_entries") > 0,
		"the history peaked at %d entries against a cap of 50" % _max("history_entries"))

	# Recorded, not asserted: under a loop pinned to the display refresh this
	# reads the monitor back to itself. It is here because the acceptance
	# criterion names frame rate, and it would still catch a catastrophic drop.
	var fps_first := _mean("fps", first_from, first_to)
	var fps_last := _mean("fps", last_from, last_to)
	_check("the_frame_rate_does_not_collapse", fps_last >= fps_first * 0.5,
		"%.1f fps in the first third, %.1f in the last (recorded; a pinned loop "
		% [fps_first, fps_last] + "makes this non-discriminating on its own)")


func _write_evidence(elapsed: float, sightings_driven: int) -> void:
	var evidence := {
		# Binding fields the contract's scenario record is checked against.
		"scenario_id": _requested_scenario_id(),
		"kind": "integrated-e2e",
		"baseline_id": "BASELINE-FINAL-POLISH-SOAK",
		"command": _actual_command(),
		"real_runtime": true,
		"mock_only": false,
		"observed_layers": ["entrypoint", "business-authority", "persistence"],
		"persistence_scope": (
			"Filesystem only: this probe writes its own sample series, and drives a "
			+ "SettingsStore pointed at a test path so a ten-minute run never rewrites the "
			+ "player's real user://settings.cfg. The detection history it exercises is "
			+ "in-memory only and is never persisted."
		),
		"exit_code": 0 if _failures.is_empty() else 1,
		"result": "PASS" if _failures.is_empty() else "FAIL",
		"checks": _checks,
		"failures": _failures,
		"elapsed_seconds": snappedf(elapsed, 0.01),
		"target_seconds": SOAK_SECONDS,
		"sample_interval_seconds": SAMPLE_INTERVAL_SECONDS,
		"sample_count": _samples.size(),
		"synthetic_sightings_driven": sightings_driven,
		"renderer": RenderingServer.get_video_adapter_name(),
		"engine_version": Engine.get_version_info()["string"],
		"allowances": {
			"memory_growth_bytes": MAX_MEMORY_GROWTH_BYTES,
			"orphan_growth": MAX_ORPHAN_GROWTH,
			"node_growth": MAX_NODE_GROWTH,
			"object_growth": MAX_OBJECT_GROWTH,
			"frame_time_growth_ratio": MAX_FRAME_TIME_GROWTH_RATIO,
		},
		"samples": _samples,
	}
	DirAccess.make_dir_recursive_absolute(
		ProjectSettings.globalize_path(_evidence_path().get_base_dir())
	)
	var file := FileAccess.open(_evidence_path(), FileAccess.WRITE)
	if file == null:
		printerr("FAIL: cannot write evidence to %s" % _evidence_path())
		return
	file.store_string(JSON.stringify(evidence, "  "))
	file.close()
	print("  evidence: %s (%d samples)" % [_evidence_path(), _samples.size()])


## Builds one entry of the set HelipadDetectionClient publishes.
##
## The client's own inner class rather than a stand-in, so these tests exercise
## the same object the shipped consumers read - a Dictionary would not, since
## GDScript has no dot access for one and every consumer reads .box/.confidence.
func _detection(
	box: Rect2i, confidence: float, number: int = 1, track_id: int = -1
) -> Object:
	# track_id defaults to the number, which gives each number one stable
	# identity for the whole of a case - what these tests mean when they report
	# "pad 1" twice. A case that needs a RECYCLED number, the same key on a
	# different pad, passes a different track_id explicitly.
	return preload("res://scripts/helipad_detection_client.gd").TrackedDetection.new(
		box, confidence, number, number if track_id < 0 else track_id
	)
