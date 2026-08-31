class_name DroneController
extends CharacterBody3D
##
## Kinematic drone flight controller.
##
## Motion is a damped hover model with no gravity: horizontal velocity is
## accelerated toward a target derived from the drone's own heading and decays
## back to exactly zero when the sticks are released, so the drone holds its
## altitude instead of falling. All translation goes through move_and_slide(),
## which is Godot's user-controlled kinematic path and gives sliding collision
## against the ground and the world blocks.
##
## Two rules keep the feel honest:
##
##   * The horizontal mouse axis yaws this body, so W/A/S/D always follow the
##     drone's nose. The vertical mouse axis pitches only the camera boom.
##   * The forward/bank tilt is applied to VisualPivot alone. The collision
##     shape and the direction of travel are never derived from the tilted
##     pivot, otherwise a nose-down drone would slowly fly into the ground.
##
## Every value below is an @export: this script is the only place a tuning
## number is defined, and the scene, the HUD and the tests all read it from here.

## Top horizontal speed in metres per second before boost is applied.
@export_range(1.0, 80.0, 0.5) var max_speed: float = 18.0
## How quickly horizontal and vertical velocity build up, in m/s^2.
@export_range(1.0, 200.0, 1.0) var acceleration: float = 45.0
## How quickly velocity bleeds off once input stops, in m/s^2.
@export_range(1.0, 200.0, 1.0) var deceleration: float = 30.0
## Climb and descend speed for Q and E, in metres per second.
@export_range(0.5, 40.0, 0.5) var vertical_speed: float = 9.0
## Speed ceiling multiplier while the boost action is held.
@export_range(1.0, 5.0, 0.1) var boost_multiplier: float = 1.8
## Degrees of body yaw per pixel of horizontal mouse motion.
@export_range(0.01, 1.0, 0.01) var yaw_sensitivity: float = 0.12
## Degrees of camera pitch per pixel of vertical mouse motion.
@export_range(0.01, 1.0, 0.01) var pitch_sensitivity: float = 0.12
## Lowest camera pitch, in degrees. Negative looks down at the drone.
@export_range(-89.0, 0.0, 1.0) var min_pitch_degrees: float = -70.0
## Highest camera pitch, in degrees.
@export_range(0.0, 89.0, 1.0) var max_pitch_degrees: float = 35.0
## Maximum visual lean while flying at full speed, in degrees.
@export_range(0.0, 45.0, 0.5) var max_tilt_degrees: float = 18.0
## How fast the visual lean follows the velocity. Higher is snappier.
@export_range(0.5, 30.0, 0.5) var tilt_response: float = 7.0
## Distance of the chase camera behind the drone, in metres.
@export_range(1.0, 30.0, 0.5) var camera_distance: float = 6.0:
	set(value):
		camera_distance = value
		if is_node_ready():
			_apply_camera_layout()
## Height of the camera boom pivot above the drone, in metres.
@export_range(0.0, 10.0, 0.1) var camera_height: float = 1.1:
	set(value):
		camera_height = value
		if is_node_ready():
			_apply_camera_layout()
## Propeller spin rate in radians per second.
@export_range(0.0, 120.0, 1.0) var propeller_spin_speed: float = 28.0

## One frame of flight command, expressed in exactly the units the player's
## sticks produce. The autopilot fills this in instead of the keyboard, which is
## what lets both fly through the same acceleration, damping and speed-ceiling
## code below rather than through a second, subtly different motion model.
class FlightCommand:
	## Horizontal stick: x strafes, y drives forward. Never longer than 1.
	var move: Vector2
	## Vertical stick: -1 is full descent, +1 is full climb.
	var lift: float
	## Whether the speed ceiling is raised this frame.
	var boost: bool
	## Body yaw to apply this frame, in degrees.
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


## Applies the exported camera geometry to the boom. Called on ready so the
## exports stay the single authority over the chase camera placement.
func _apply_camera_layout() -> void:
	_camera_boom.position = Vector3(0.0, camera_height, 0.0)
	_camera_boom.spring_length = camera_distance
	# The boom cast starts inside the drone hull, so exclude the drone itself or
	# the camera would be pulled onto the body and the view would go black.
	_camera_boom.add_excluded_object(get_rid())


## Hands flight control to `source`, which must answer
## `poll_flight_command(delta) -> FlightCommand`. While a source holds control
## the player's sticks, mouse look and reset key are ignored entirely - not
## blended - so there is no frame in which both are steering. Pass null, or call
## clear_flight_input_source(), to give control back.
func set_flight_input_source(source: Object) -> void:
	if source != null and not source.has_method("poll_flight_command"):
		push_error(
			"DroneController was handed a flight input source without a "
			+ "poll_flight_command(delta) method; manual control is kept."
		)
		return
	_flight_input_source = source


## Returns manual control to the player.
func clear_flight_input_source() -> void:
	_flight_input_source = null


## True while something other than the player is flying.
func is_under_automatic_control() -> bool:
	return is_instance_valid(_flight_input_source)


## The player's sticks, read only when no autopilot holds control. Manual input
## is skipped rather than overridden, so a key held down through an automatic
## landing has no effect at all while it runs.
func _read_manual_command() -> FlightCommand:
	var strafe := Input.get_axis("move_left", "move_right")
	var forward := Input.get_axis("move_back", "move_forward")
	# limit_length keeps a diagonal from being faster than a straight line.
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

	# The heading comes from the body basis, never from the tilted visual pivot.
	var heading := global_transform.basis
	var wish_direction := heading * Vector3(move_input.x, 0.0, -move_input.y)
	var horizontal_target := wish_direction * speed_cap

	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	# Anything above the current ceiling is momentum being shed, so it uses
	# `deceleration` even while a movement key is held. Without this, releasing
	# boost would bleed off at `acceleration` and lowering `deceleration` to
	# soften the fall-off would do nothing.
	var shedding_overspeed := horizontal.length() > speed_cap
	var building_speed := move_input != Vector2.ZERO and not shedding_overspeed
	var horizontal_rate := acceleration if building_speed else deceleration
	horizontal = horizontal.move_toward(horizontal_target, horizontal_rate * delta)
	# This hard ceiling keeps the speed invariant true by construction even if
	# velocity is ever assigned from outside this script.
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


## Leans the visual pivot into the direction of travel: nose down when flying
## forward, banked into the strafe. Only the pivot moves.
func _update_tilt(delta: float) -> void:
	var local_velocity := global_transform.basis.inverse() * velocity
	var forward_ratio := clampf(-local_velocity.z / max_speed, -1.0, 1.0)
	var strafe_ratio := clampf(local_velocity.x / max_speed, -1.0, 1.0)
	var tilt := deg_to_rad(max_tilt_degrees)
	var weight := clampf(tilt_response * delta, 0.0, 1.0)
	_visual_pivot.rotation.x = lerpf(_visual_pivot.rotation.x, -forward_ratio * tilt, weight)
	_visual_pivot.rotation.z = lerpf(_visual_pivot.rotation.z, -strafe_ratio * tilt, weight)


## Single entry point for look input, in mouse pixels. The mouse handler and the
## engine-driven tests both come through here.
func apply_look(delta_pixels: Vector2) -> void:
	# Look is a manual control too. Letting the mouse yaw the body mid-landing
	# would fight the autopilot for the same axis, since it steers by yawing the
	# nose toward the pad and then flying forward.
	if is_instance_valid(_flight_input_source):
		return
	rotate_y(deg_to_rad(-delta_pixels.x * yaw_sensitivity))
	_camera_pitch_degrees = clampf(
		_camera_pitch_degrees - delta_pixels.y * pitch_sensitivity,
		min_pitch_degrees,
		max_pitch_degrees,
	)
	_camera_boom.rotation.x = deg_to_rad(_camera_pitch_degrees)


## Restores the drone to the transform it started at, with no leftover velocity,
## camera pitch or lean.
func reset_to_spawn() -> void:
	global_transform = _spawn_transform
	velocity = Vector3.ZERO
	_camera_pitch_degrees = 0.0
	_camera_boom.rotation.x = 0.0
	_visual_pivot.rotation = Vector3.ZERO


## Ground speed in metres per second, ignoring climb and descent.
func get_horizontal_speed() -> float:
	return Vector3(velocity.x, 0.0, velocity.z).length()


## Height above the world ground plane at y = 0, in metres.
func get_altitude() -> float:
	return global_position.y


## Current camera pitch in degrees, exposed for the tests and the HUD.
func get_camera_pitch_degrees() -> float:
	return _camera_pitch_degrees
