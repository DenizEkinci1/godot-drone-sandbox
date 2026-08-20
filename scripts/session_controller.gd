extends Node3D
##
## Cursor policy for the flight session, and nothing else.
##
## The cursor is captured on start so the mouse can turn the drone without
## running into a screen edge, which is the standard pointer-lock behaviour for
## 3D view control. Escape hands the cursor back, and a click takes it again.
##
## Relative motion is forwarded to the drone. Godot's input documentation is
## explicit that the absolute position is meaningless while captured, and that
## `screen_relative` keeps the look speed identical across window sizes.

var _drone: Node3D = null


func _ready() -> void:
	_drone = get_tree().get_first_node_in_group("drone") as Node3D
	if _drone == null:
		push_warning("SessionController found no node in the \"drone\" group; look input is inert.")
	capture_cursor()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("release_cursor"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			capture_cursor()
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if _drone != null:
			_drone.apply_look((event as InputEventMouseMotion).screen_relative)


## Hides and locks the cursor to the window so look input is unbounded.
func capture_cursor() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
