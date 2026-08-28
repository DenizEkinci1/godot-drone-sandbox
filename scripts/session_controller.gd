extends Node3D
##
## Cursor policy for the flight session, and nothing else.
##
## The cursor is captured on start so the mouse can turn the drone without
## running into a screen edge, which is the standard pointer-lock behaviour for
## 3D view control. Escape hands the cursor back, and a click takes it again.
##
## The settings panel needs the opposite while it is open, so this node watches
## it and frees the cursor for as long as it is up. That reversal lives here
## rather than in the panel because this is the only script in the project that
## assigns Input.mouse_mode: a second one doing it would mean two authorities
## racing over one piece of state, and the loser would be whichever ran last.
##
## Relative motion is forwarded to the drone. Godot's input documentation is
## explicit that the absolute position is meaningless while captured, and that
## `screen_relative` keeps the look speed identical across window sizes.

## The settings panel whose open state suspends cursor capture. Left unset, the
## cursor behaves exactly as it did before the panel existed.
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
	# Shape-checked like every other cross-node reference here: the global class
	# registry is not built for a plain --script run.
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


## True while the settings panel is up, in which case the cursor stays free.
func _menu_is_open() -> bool:
	return _menu != null and bool(_menu.call("is_open"))


## Whether this node currently wants the cursor locked to the window.
##
## Exposed as its own function because a headless display server ignores
## Input.mouse_mode entirely - it reads back 0 whatever is assigned - so the
## decision is the only part of this policy a headless gate can check. The
## windowed scenario asserts the cursor itself.
func wants_cursor_captured() -> bool:
	return not _menu_is_open()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("release_cursor"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		# A click anywhere outside the panel would otherwise steal the cursor
		# back while the player is still using the panel. Clicks on the panel
		# itself never arrive here at all, because its controls consume them.
		if _menu_is_open():
			return
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			capture_cursor()
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if _drone != null:
			_drone.apply_look((event as InputEventMouseMotion).screen_relative)


## Hides and locks the cursor to the window so look input is unbounded. Refused
## while the settings panel is open, so nothing can lock the cursor out from
## under a player who is still adjusting a setting.
##
## Returns whether it actually captured. The result exists because a headless
## display server ignores Input.mouse_mode - it reads back 0 whatever is
## assigned - so this is the only way a headless gate can tell a refusal from a
## capture. Callers in the game itself ignore it.
func capture_cursor() -> bool:
	if not wants_cursor_captured():
		return false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	return true
