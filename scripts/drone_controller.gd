class_name DroneController
extends CharacterBody3D
## Kinematic hover model: no gravity, and velocity eases back to zero when the
## sticks are released, so the drone holds its altitude.
##
## Mouse X yaws the body, so W/A/S/D always follow the nose; mouse Y only
## pitches the camera. The lean is applied to VisualPivot alone, so it never
## changes the collision shape or the direction of travel.

# Speeds are in m/s, rates in m/s^2, angles in degrees and sensitivities in
# degrees per mouse pixel.
@export_range(1.0, 80.0, 0.5) var max_speed: float = 18.0
@export_range(1.0, 200.0, 1.0) var acceleration: float = 45.0
@export_range(1.0, 200.0, 1.0) var deceleration: float = 30.0
@export_range(0.5, 40.0, 0.5) var vertical_speed: float = 9.0
@export_range(1.0, 5.0, 0.1) var boost_multiplier: float = 1.8
@export_range(0.01, 1.0, 0.01) var yaw_sensitivity: float = 0.12
@export_range(0.01, 1.0, 0.01) var pitch_sensitivity: float = 0.12
## Negative looks down at the drone.
@export_range(-89.0, 0.0, 1.0) var min_pitch_degrees: float = -70.0
@export_range(0.0, 89.0, 1.0) var max_pitch_degrees: float = 35.0
@export_range(0.0, 45.0, 0.5) var max_tilt_degrees: float = 18.0
## How fast the lean follows the velocity. Higher is snappier.
@export_range(0.5, 30.0, 0.5) var tilt_response: float = 7.0
@export_range(1.0, 30.0, 0.5) var camera_distance: float = 6.0:
	set(value):
		camera_distance = value
		if is_node_ready():
			_apply_camera_layout()
@export_range(0.0, 10.0, 0.1) var camera_height: float = 1.1:
	set(value):
		camera_height = value
		if is_node_ready():
			_apply_camera_layout()
## Radians per second.
@export_range(0.0, 120.0, 1.0) var propeller_spin_speed: float = 28.0

## One frame of stick input. The autopilot fills this in instead of the
## keyboard, so both fly through the same motion code.
class FlightCommand:
	## x strafes, y drives forward. Never longer than 1.
	var move: Vector2
	## -1 is full descent, +1 is full climb.
	var lift: float
	var boost: bool
	var yaw_degrees: float

	func _init(
		move_input: Vector2 = Vector2.ZERO,
		lift_input: float = 0.0,
		use_boost: bool = false,
		yaw: float = 0.0,
	) -> void:
		move = move_input.limit_length(1.0)
		lift = clampf(lift_input, -1.0, 1.0)
		boost = use_boost
		yaw_degrees = yaw


@onready var _visual_pivot: Node3D = $VisualPivot
@onready var _rotors: Node3D = $VisualPivot/Rotors
@onready var _camera_boom: SpringArm3D = $CameraBoom

var _camera_pitch_degrees: float = 0.0
var _spawn_transform: Transform3D = Transform3D.IDENTITY
var _flight_input_source: Object = null


func _ready() -> void:
	_spawn_transform = global_transform
	_apply_camera_layout()


func _apply_camera_layout() -> void:
	_camera_boom.position = Vector3(0.0, camera_height, 0.0)
	_camera_boom.spring_length = camera_distance
	# The boom's ray starts inside the hull; without this the camera snaps onto
	# the body.
	_camera_boom.add_excluded_object(get_rid())


## Hands control to `source`, which must have poll_flight_command(delta).
## While it flies, the player's input is ignored rather than blended.
func set_flight_input_source(source: Object) -> void:
	if source != null and not source.has_method("poll_flight_command"):
		push_error(
			"DroneController was handed a flight input source without a "
			+ "poll_flight_command(delta) method; manual control is kept."
		)
		return
	_flight_input_source = source


func clear_flight_input_source() -> void:
	_flight_input_source = null


func is_under_automatic_control() -> bool:
	return is_instance_valid(_flight_input_source)


func _read_manual_command() -> FlightCommand:
	var strafe := Input.get_axis("move_left", "move_right")
	var forward := Input.get_axis("move_back", "move_forward")
	return FlightCommand.new(
		Vector2(strafe, forward),
		Input.get_axis("move_down", "move_up"),
		Input.is_action_pressed("boost"),
		0.0,
	)


func _physics_process(delta: float) -> void:
	var command: FlightCommand = null
	if is_instance_valid(_flight_input_source):
		command = _flight_input_source.poll_flight_command(delta)
		if command == null:
			command = FlightCommand.new()
	else:
		if Input.is_action_just_pressed("reset_drone"):
			reset_to_spawn()
			return
		command = _read_manual_command()

	if not is_zero_approx(command.yaw_degrees):
		rotate_y(deg_to_rad(command.yaw_degrees))

	var move_input := command.move
	var lift_input := command.lift
	var speed_cap := max_speed * (boost_multiplier if command.boost else 1.0)

	# Heading comes from the body, never from the tilted pivot.
	var heading := global_transform.basis
	var wish_direction := heading * Vector3(move_input.x, 0.0, -move_input.y)
	var horizontal_target := wish_direction * speed_cap

	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	# Above the ceiling (just after releasing boost, say) slow down at
	# `deceleration` even while a key is held.
	var shedding_overspeed := horizontal.length() > speed_cap
	var building_speed := move_input != Vector2.ZERO and not shedding_overspeed
	var horizontal_rate := acceleration if building_speed else deceleration
	horizontal = horizontal.move_toward(horizontal_target, horizontal_rate * delta)
	# Hard cap, in case velocity was set from outside.
	var absolute_ceiling := max_speed * boost_multiplier
	if horizontal.length() > absolute_ceiling:
		horizontal = horizontal.normalized() * absolute_ceiling

	var vertical_target := lift_input * vertical_speed
	var vertical_rate := acceleration if not is_zero_approx(lift_input) else deceleration
	var vertical := move_toward(velocity.y, vertical_target, vertical_rate * delta)

	velocity = Vector3(horizontal.x, vertical, horizontal.z)
	move_and_slide()
	_update_tilt(delta)


func _process(delta: float) -> void:
	for rotor in _rotors.get_children():
		(rotor as Node3D).rotate_y(propeller_spin_speed * delta)


## Nose down when flying forward, banked into a strafe.
func _update_tilt(delta: float) -> void:
	var local_velocity := global_transform.basis.inverse() * velocity
	var forward_ratio := clampf(-local_velocity.z / max_speed, -1.0, 1.0)
	var strafe_ratio := clampf(local_velocity.x / max_speed, -1.0, 1.0)
	var tilt := deg_to_rad(max_tilt_degrees)
	var weight := clampf(tilt_response * delta, 0.0, 1.0)
	_visual_pivot.rotation.x = lerpf(_visual_pivot.rotation.x, -forward_ratio * tilt, weight)
	_visual_pivot.rotation.z = lerpf(_visual_pivot.rotation.z, -strafe_ratio * tilt, weight)


func apply_look(delta_pixels: Vector2) -> void:
	# The autopilot steers by yawing, so mouse look is off while it flies.
	if is_instance_valid(_flight_input_source):
		return
	rotate_y(deg_to_rad(-delta_pixels.x * yaw_sensitivity))
	_camera_pitch_degrees = clampf(
		_camera_pitch_degrees - delta_pixels.y * pitch_sensitivity,
		min_pitch_degrees,
		max_pitch_degrees,
	)
	_camera_boom.rotation.x = deg_to_rad(_camera_pitch_degrees)


func reset_to_spawn() -> void:
	global_transform = _spawn_transform
	velocity = Vector3.ZERO
	_camera_pitch_degrees = 0.0
	_camera_boom.rotation.x = 0.0
	_visual_pivot.rotation = Vector3.ZERO


func get_horizontal_speed() -> float:
	return Vector3(velocity.x, 0.0, velocity.z).length()


## Height above the ground plane at y = 0.
func get_altitude() -> float:
	return global_position.y


func get_camera_pitch_degrees() -> float:
	return _camera_pitch_degrees
