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
}


func _initialize() -> void:
	var failures: Array[String] = []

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
