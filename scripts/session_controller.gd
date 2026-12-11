extends Node3D
## Mouse cursor handling for the flight session. The cursor is captured so the
## mouse can turn the drone; Escape releases it and a click captures it again.
## It stays free while the settings menu is open. This is the only script that
## sets Input.mouse_mode. Mouse motion is passed to the drone as
## screen_relative, so look speed doesn't depend on window size.

## Optional. The cursor stays free while this menu is open.
@export var settings_menu_path: NodePath

var _drone: Node3D = null
var _menu: Node = null


func _ready() -> void:
	_drone = get_tree().get_first_node_in_group("drone") as Node3D
	if _drone == null:
		push_warning("SessionController found no node in the \"drone\" group; look input is inert.")
	_resolve_menu()
	capture_cursor()


func _resolve_menu() -> void:
	if settings_menu_path == NodePath():
		return
	var candidate := get_node_or_null(settings_menu_path)
	if candidate == null or not candidate.has_method("is_open"):
		push_warning(
			"SessionController cannot use settings_menu_path \"%s\" " % settings_menu_path
			+ "(missing, or not a SettingsMenu); the cursor ignores the panel."
		)
		return
	_menu = candidate
	_menu.connect("opened_changed", _on_menu_opened_changed)


func _on_menu_opened_changed(is_open: bool) -> void:
	if is_open:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	else:
		capture_cursor()


func _menu_is_open() -> bool:
	return _menu != null and bool(_menu.call("is_open"))


## Separate from capture_cursor() because headless runs ignore Input.mouse_mode.
func wants_cursor_captured() -> bool:
	return not _menu_is_open()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("release_cursor"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		# Clicks outside the open menu shouldn't grab the cursor.
		if _menu_is_open():
			return
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			capture_cursor()
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if _drone != null:
			_drone.apply_look((event as InputEventMouseMotion).screen_relative)


## Captures the cursor unless the settings menu is open. Returns whether it
## did, since headless tests can't read mouse_mode back.
func capture_cursor() -> bool:
	if not wants_cursor_captured():
		return false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	return true
