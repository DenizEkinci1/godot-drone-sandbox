extends SceneTree
##
## FG1 - static load gate.
##
## Loads every script and every scene in the project and verifies that the
## declared input actions really bind a key, then exits non-zero if anything
## failed. Run it with:
##
##   bash tools/godot.sh --headless --path . --script res://tests/static_check.gd
##
## The declared main scene must exist and load: a project that cannot start is
## not a passing project, whatever else loads.

## Each action with the physical key it must be bound to. Checking the keycode
## rather than only the presence of an event is what keeps the README control
## table honest: a rebind to the wrong key would otherwise pass silently.
const REQUIRED_ACTIONS: Dictionary = {
	"move_forward": KEY_W,
	"move_back": KEY_S,
	"move_left": KEY_A,
	"move_right": KEY_D,
	"move_up": KEY_Q,
	"move_down": KEY_E,
	"boost": KEY_SHIFT,
	"reset_drone": KEY_R,
	"release_cursor": KEY_ESCAPE,
	"toggle_settings": KEY_TAB,
	"fpv_pitch_up": KEY_UP,
	"fpv_pitch_down": KEY_DOWN,
	"cancel_landing": KEY_X,
	# The LiDAR trigger. One key, two meanings: a tap scans once, holding it
	# keeps the scanner turning. Pinned like the rest so a rebind is named.
	"lidar_scan": KEY_L,
	# Puts the trial obstacle on the main helipad and takes it off again.
	"test_obstacle": KEY_O,
	# One key per selectable pad. Pinned individually rather than generated in
	# a loop so a missing or misbound single key is named in the failure.
	"select_target_1": KEY_1,
	"select_target_2": KEY_2,
	"select_target_3": KEY_3,
	"select_target_4": KEY_4,
	"select_target_5": KEY_5,
	"select_target_6": KEY_6,
	"select_target_7": KEY_7,
	"select_target_8": KEY_8,
	"select_target_9": KEY_9,
}


## The README states how many validation commands this project has and how they
## split between headless and windowed. Those three numbers had gone stale twice
## before this check existed - the second time by incrementing already-wrong
## figures rather than recounting - so they are now counted from the README's own
## fenced commands instead of by hand.
func _readme_command_count_failures() -> Array[String]:
	var failures: Array[String] = []
	var file := FileAccess.open("res://README.md", FileAccess.READ)
	if file == null:
		return ["README.md could not be read to check its command counts"]
	var text := file.get_as_text()
	file.close()

	var commands := RegEx.create_from_string(
		"bash tools/godot\\.sh (--headless )?--path \\. --script res://tests/[a-z_]+\\.gd"
	)
	var total := 0
	var headless := 0
	for match in commands.search_all(text):
		total += 1
		if not match.get_string(1).is_empty():
			headless += 1

	# The counter above compares the README with itself. This compares it with
	# the project: a documented command naming a script that no longer exists is
	# a broken instruction whatever the totals say.
	var named := RegEx.create_from_string("res://tests/([a-z_]+\\.gd)")
	for match in named.search_all(text):
		var script_path := "res://tests/%s" % match.get_string(1)
		if not FileAccess.file_exists(script_path):
			failures.append(
				"README documents a command running %s, which does not exist" % script_path
			)

	var claim := RegEx.create_from_string(
		# The suffix vowel follows the number in Turkish - 8'i but 9'u - so the
		# pattern accepts any of them rather than pinning one and failing the
		# gate the next time a count crosses into a different vowel.
		"Toplam (\\d+) doğrulama komutu vardır; (\\d+)'[iıuü] headless, (\\d+)"
	)
	var stated := claim.search(text)
	if stated == null:
		failures.append(
			"README no longer states its validation command counts in the expected form, "
			+ "so they cannot be checked against the commands it lists"
		)
		return failures
	var claimed_total := int(stated.get_string(1))
	var claimed_headless := int(stated.get_string(2))
	var claimed_windowed := int(stated.get_string(3))
	if claimed_total != total or claimed_headless != headless \
			or claimed_windowed != total - headless:
		failures.append(
			"README claims %d validation commands (%d headless, %d windowed) but lists %d (%d headless, %d windowed)"
			% [claimed_total, claimed_headless, claimed_windowed,
				total, headless, total - headless]
		)
	return failures


## Every node the auto-landing gates are calibrated against, with the transform
## and collider size it had before the multi-target map work.
##
## tests/auto_landing_unit_test.gd measures against this geometry directly - its
## roof-edge case reads Building7's roof at y=30.00 and its +x edge at x=43.60,
## its estimator sweep flies five poses at the origin pad, and its occlusion
## case depends on Building2 standing exactly where it does. New world content
## is free to be added around all of that, but moving, resizing or renaming any
## of it would silently invalidate a suite that has been through thirteen formal
## review passes, without that suite necessarily noticing. So it is pinned here.
const PREEXISTING_BODIES: Dictionary = {
	"Buildings/Building1": [Vector3(-22, 7, -18), Vector3(8, 14, 8)],
	"Buildings/Building2": [Vector3(18, 11, -26), Vector3(10, 22, 10)],
	"Buildings/Building3": [Vector3(30, 4.5, 8), Vector3(9, 9, 12)],
	"Buildings/Building4": [Vector3(-30, 8.5, 14), Vector3(12, 17, 9)],
	"Buildings/Building5": [Vector3(6, 5.5, 34), Vector3(14, 11, 10)],
	"Buildings/Building6": [Vector3(-14, 13, 40), Vector3(8, 26, 8)],
	"Buildings/Building7": [Vector3(40, 15, -8), Vector3(7, 30, 7)],
}

## The trees, pinned for position only: their colliders are shared sub-resources
## and one shape change would show up on every tree at once, which the scene
## load already exercises.
const PREEXISTING_TREES: Dictionary = {
	"Trees/Tree1": Vector3(-10, 0, -9),
	"Trees/Tree2": Vector3(12, 0, -7),
	"Trees/Tree3": Vector3(-17, 0, 6),
	"Trees/Tree4": Vector3(15, 0, 17),
	"Trees/Tree5": Vector3(-7, 0, 24),
	"Trees/Tree6": Vector3(24, 0, 27),
	"Trees/Tree7": Vector3(-26, 0, -4),
	"Trees/Tree8": Vector3(33, 0, 24),
}


## Checks that nothing the auto-landing gates measure against has moved.
func _preexisting_geometry_failures() -> Array[String]:
	var failures: Array[String] = []
	var packed := load("res://scenes/main.tscn") as PackedScene
	if packed == null:
		return ["main scene could not be loaded to check its pre-existing geometry"]
	var scene := packed.instantiate()
	if scene == null:
		return ["main scene could not be instantiated to check its pre-existing geometry"]

	for path in PREEXISTING_BODIES:
		var expected: Array = PREEXISTING_BODIES[path]
		var node := scene.get_node_or_null(NodePath(path)) as Node3D
		if node == null:
			failures.append("pre-existing node is gone: %s" % path)
			continue
		if not node.position.is_equal_approx(expected[0]):
			failures.append(
				"pre-existing node %s moved: at %s, expected %s"
				% [path, node.position, expected[0]]
			)
		var shape := node.get_node_or_null("CollisionShape3D") as CollisionShape3D
		var box := shape.shape as BoxShape3D if shape != null else null
		if box == null:
			failures.append("pre-existing node %s lost its box collider" % path)
		elif not box.size.is_equal_approx(expected[1]):
			failures.append(
				"pre-existing node %s resized: %s, expected %s"
				% [path, box.size, expected[1]]
			)

	for path in PREEXISTING_TREES:
		var node_tree := scene.get_node_or_null(NodePath(path)) as Node3D
		if node_tree == null:
			failures.append("pre-existing node is gone: %s" % path)
		elif not node_tree.position.is_equal_approx(PREEXISTING_TREES[path]):
			failures.append(
				"pre-existing node %s moved: at %s, expected %s"
				% [path, node_tree.position, PREEXISTING_TREES[path]]
			)

	# The ground pad is the origin every estimator measurement is stated against.
	var pad := scene.get_node_or_null("Helipad") as Node3D
	if pad == null:
		failures.append("the ground Helipad is gone")
	elif not pad.position.is_equal_approx(Vector3.ZERO):
		failures.append("the ground Helipad moved to %s, expected the origin" % pad.position)

	scene.free()
	return failures


## Every selection key the project declares must actually be read.
##
## The HUD loops 1..MAX_SELECTABLE to decide which select_target_N actions it
## listens for, and the client caps numbering at its own MAX_NUMBER. Those three
## numbers have to agree: lowering the HUD's cap silently kills the keys above
## it - the actions still exist, static_check still finds them bound, and a
## player pressing 7 on a pad labelled 7 gets nothing. Cutting it from 9 to 4
## passed every gate in the suite before this check existed.
func _every_declared_key_is_actually_read_failures() -> Array[String]:
	var failures: Array[String] = []
	var declared := 0
	for action in REQUIRED_ACTIONS:
		if str(action).begins_with("select_target_"):
			declared += 1
	var hud_cap: int = load("res://scripts/auto_landing_hud.gd").get("MAX_SELECTABLE")
	var client_cap: int = load("res://scripts/helipad_detection_client.gd").get("MAX_NUMBER")
	if hud_cap != declared:
		failures.append(
			("AutoLandingHud reads keys 1..%d but the project declares %d select_target "
			+ "actions; the keys above %d are dead") % [hud_cap, declared, hud_cap]
		)
	if client_cap != declared:
		failures.append(
			("HelipadDetectionClient numbers pads up to %d but the project declares %d "
			+ "select_target actions") % [client_cap, declared]
		)
	failures.append_array(_lidar_scan_is_read_failures())
	failures.append_array(_test_obstacle_is_read_failures())
	return failures


## test_obstacle is declared, so the shipped scene must hold exactly one
## TestObstacle reading it, and it must put the obstacle on the MAIN helipad -
## the pad the hint and the README promise - not on a roof pad or on nothing.
func _test_obstacle_is_read_failures() -> Array[String]:
	var failures: Array[String] = []
	var script := load("res://scripts/test_obstacle.gd") as Script
	if not script.source_code.contains("\"test_obstacle\""):
		failures.append("test_obstacle.gd does not read the test_obstacle action")
	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	var readers: Array[Node] = []
	var pending: Array[Node] = [main]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		if node.get_script() == script:
			readers.append(node)
		pending.append_array(node.get_children())
	if readers.size() != 1:
		failures.append(
			"main.tscn has %d TestObstacle nodes; exactly one must read test_obstacle"
			% readers.size()
		)
	for reader in readers:
		var path: NodePath = reader.get("pad_path")
		var pad := reader.get_node_or_null(path)
		if pad == null or pad != main.get_node_or_null("Helipad"):
			failures.append(
				"%s reads test_obstacle but its pad_path %s is not the main Helipad"
				% [str(main.get_path_to(reader)), str(path)]
			)
	main.free()
	return failures


## lidar_scan is declared, so something in the shipped scene must read it and
## drive a sensor with it. Without this, deleting HUD/LidarScanInput from
## main.tscn would leave a declared key that does nothing and this check
## passing (review finding LIDAR-05).
func _lidar_scan_is_read_failures() -> Array[String]:
	var failures: Array[String] = []
	var input_script := load("res://scripts/lidar_scan_input.gd") as Script
	var sensor_script := load("res://scripts/lidar_sensor.gd") as Script
	if not input_script.source_code.contains("\"lidar_scan\""):
		failures.append("lidar_scan_input.gd does not read the lidar_scan action")
	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	var readers: Array[Node] = []
	var pending: Array[Node] = [main]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		if node.get_script() == input_script:
			readers.append(node)
		pending.append_array(node.get_children())
	if readers.size() != 1:
		failures.append(
			"main.tscn has %d LidarScanInput nodes; exactly one must read lidar_scan"
			% readers.size()
		)
	for reader in readers:
		var path: NodePath = reader.get("sensor_path")
		var sensor := reader.get_node_or_null(path)
		if sensor == null or sensor.get_script() != sensor_script:
			failures.append(
				"%s reads lidar_scan but its sensor_path %s is not a LidarSensor"
				% [str(main.get_path_to(reader)), str(path)]
			)
	main.free()
	return failures


## A pad's identity must outlive the landing that depends on it.
##
## HelipadDetectionClient releases a number AND its identity after
## get_number_grace_seconds(); AutoLandingController waits
## detection_timeout_seconds before abandoning an approach whose pad it has
## stopped seeing. If the identity expires first there is a window in which the
## approach is still alive but its pad is no longer the pad it selected - which
## is how a landing came to follow a pad the player never chose, 14.68 m off
## target, and to keep running at 8.02 s when it should have aborted at 3.03 s.
## Asserted here rather than commented in either file, because it is a
## relationship between two nodes and neither owns it alone.
func _identity_outlives_the_landing_failures() -> Array[String]:
	var failures: Array[String] = []
	var packed := load("res://scenes/main.tscn") as PackedScene
	if packed == null:
		return ["main scene could not be loaded to check the identity lifetime"]
	var scene := packed.instantiate()
	var client := scene.get_node_or_null("HUD/HelipadDetectionClient")
	var autopilot := scene.get_node_or_null("AutoLandingController")
	if client == null or autopilot == null:
		failures.append(
			"main scene is missing the detection client or the autopilot, so the "
			+ "identity lifetime cannot be checked"
		)
		scene.free()
		return failures
	var grace: float = client.call("get_number_grace_seconds")
	var patience: float = autopilot.get("detection_timeout_seconds")
	if grace <= patience:
		failures.append(
			("a pad's identity expires after %.2f s but a landing waits %.2f s for it; "
			+ "the identity must outlive the landing or a recycled number can be "
			+ "adopted as the selected pad") % [grace, patience]
		)
	scene.free()
	return failures


func _initialize() -> void:
	var failures: Array[String] = []
	failures.append_array(_readme_command_count_failures())
	failures.append_array(_preexisting_geometry_failures())
	failures.append_array(_identity_outlives_the_landing_failures())
	failures.append_array(_every_declared_key_is_actually_read_failures())

	# This gate runs as a script itself. Re-parsing the running script - either
	# through GDScript.reload() or through a CACHE_MODE_IGNORE load - crashes the
	# engine with signal 11 on 4.7.2, so this file is verified by the fact that it
	# is executing and every other script is loaded through the resource cache.
	var self_path := (get_script() as Script).resource_path
	var script_paths := _project_files("res://", "gd")
	for path in script_paths:
		if path == self_path:
			continue
		var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE)
		if resource == null or not (resource is GDScript):
			failures.append("script did not load: %s" % path)
			continue
		if (resource as GDScript).get_instance_base_type().is_empty():
			failures.append("script has no resolvable base type: %s" % path)

	var scene_paths := _project_files("res://", "tscn")
	for path in scene_paths:
		var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
		if resource == null or not (resource is PackedScene):
			failures.append("scene did not load: %s" % path)
			continue
		var scene := resource as PackedScene
		if not scene.can_instantiate():
			failures.append("scene cannot be instantiated: %s" % path)
			continue
		var instance := scene.instantiate()
		if instance == null:
			failures.append("scene instantiated to null: %s" % path)
		else:
			instance.free()

	for action in REQUIRED_ACTIONS:
		if not InputMap.has_action(action):
			failures.append("input action missing: %s" % action)
			continue
		var events := InputMap.action_get_events(action)
		if events.is_empty():
			# A declared action with no event silently swallows the key: the
			# action exists, code compiles, and nothing happens when pressed.
			failures.append("input action has no bound event: %s" % action)
			continue
		var expected: int = REQUIRED_ACTIONS[action]
		var bound: Array[int] = []
		var usable := false
		var modifier_only := false
		for event in events:
			if not (event is InputEventKey):
				continue
			var key := event as InputEventKey
			bound.append(key.physical_keycode)
			if key.physical_keycode != expected:
				continue
			# Godot ignores modifiers on the incoming event but requires any
			# modifier stored on the binding to be held. A binding saved with
			# Ctrl set is therefore dead on a plain key press. A modifier key
			# bound as itself is the exception: pressing Shift always carries
			# the Shift flag, so its own bit does not make the binding dead.
			if key.get_modifiers_mask() & ~_own_modifier_bit(key.physical_keycode) == 0:
				usable = true
			else:
				modifier_only = true
		# The rule is that the documented key is bound and usable on its own,
		# not that it is the only binding: an arrow key next to W is fine.
		if modifier_only and not usable:
			failures.append(
				"input action %s binds %d (%s) only with modifiers held, so a plain key press does nothing"
				% [action, expected, OS.get_keycode_string(expected)]
			)
		elif not usable:
			failures.append(
				"input action %s is bound to physical keycodes %s, expected to include %d (%s)"
				% [action, bound, expected, OS.get_keycode_string(expected)]
			)
		else:
			var extra := " (+%d more binding(s))" % (bound.size() - 1) if bound.size() > 1 else ""
			print("  action %-16s -> %s%s" % [action, OS.get_keycode_string(expected), extra])

	var main_scene := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	var main_scene_state := "OK"
	if main_scene.is_empty():
		failures.append("application/run/main_scene is not declared")
		main_scene_state = "MISSING_SETTING"
	elif not ResourceLoader.exists(main_scene):
		failures.append("declared main scene does not exist: %s" % main_scene)
		main_scene_state = "MISSING_FILE"
	elif ResourceLoader.load(main_scene, "", ResourceLoader.CACHE_MODE_IGNORE) == null:
		failures.append("declared main scene did not load: %s" % main_scene)
		main_scene_state = "BROKEN"

	print("  scripts checked: %d" % script_paths.size())
	print("  scenes checked:  %d" % scene_paths.size())
	print("  main scene:      %s (%s)" % [main_scene, main_scene_state])
	for failure in failures:
		printerr("FAIL: %s" % failure)
	print("STATIC_CHECK_RESULT=%s failures=%d" % ["PASS" if failures.is_empty() else "FAIL", failures.size()])
	quit(1 if failures.size() > 0 else 0)


## The modifier bit a key sets by being pressed at all. Bound as its own action,
## a modifier key always arrives with this flag, so it must not be read as a
## requirement to hold something else.
func _own_modifier_bit(keycode: int) -> int:
	match keycode:
		KEY_SHIFT:
			return KEY_MASK_SHIFT
		KEY_CTRL:
			return KEY_MASK_CTRL
		KEY_ALT:
			return KEY_MASK_ALT
		KEY_META:
			return KEY_MASK_META
	return 0


## Returns every project file with the given extension, skipping hidden
## directories such as the engine-generated .godot import cache.
func _project_files(root: String, extension: String) -> Array[String]:
	var found: Array[String] = []
	var directory := DirAccess.open(root)
	if directory == null:
		printerr("FAIL: cannot open directory: %s" % root)
		return found
	directory.list_dir_begin()
	var entry := directory.get_next()
	while entry != "":
		if not entry.begins_with("."):
			var path := root.path_join(entry)
			if directory.current_is_dir():
				found.append_array(_project_files(path, extension))
			elif entry.get_extension() == extension:
				found.append(path)
		entry = directory.get_next()
	directory.list_dir_end()
	found.sort()
	return found
