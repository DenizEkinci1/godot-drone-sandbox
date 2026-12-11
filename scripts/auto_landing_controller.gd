class_name AutoLandingController
extends Node
## Automatic landing: offer, approach, descent, touchdown and every way it can
## stop. It flies by filling in the same FlightCommand the player's keys
## produce, and nothing moves until the player presses a pad's number. The
## target follows detections during the approach and is fixed for the descent,
## when the FPV camera (and the LiDAR) look straight down.

# preload rather than class_name: the class registry doesn't exist when the
# tests run the project with --script.
const DroneControllerScript := preload("res://scripts/drone_controller.gd")

@export var estimator_path: NodePath
@export var drone_path: NodePath
@export var detection_client_path: NodePath

## Horizontal distance (m) at which the approach turns into the descent.
@export_range(0.5, 20.0, 0.5) var descent_start_radius: float = 2.0
## m/s, well under the drone's top speed.
@export_range(1.0, 30.0, 0.5) var approach_speed: float = 8.0
## Demanded speed (m/s) per metre left, so the approach slows as it arrives.
@export_range(0.1, 5.0, 0.1) var approach_gain: float = 0.6
## Degrees per second.
@export_range(10.0, 360.0, 5.0) var yaw_rate_degrees: float = 90.0

## m/s at or above slow_from_height.
@export_range(0.2, 10.0, 0.1) var max_descent_speed: float = 4.0
## m/s just before touchdown. The descent watchdog wants min_progress_metres
## every progress_window_seconds, so keep this above that ratio (0.167 m/s by
## default) or the last metre of every landing aborts.
@export_range(0.05, 3.0, 0.05) var min_descent_speed: float = 0.6
## Height above the pad (m) where the descent starts slowing down.
@export_range(1.0, 40.0, 0.5) var slow_from_height: float = 12.0
## Height above the pad (m) that counts as touchdown.
@export_range(0.05, 3.0, 0.05) var touchdown_height: float = 0.45
## Touchdown also needs the drone this close (m) to the target. Without it a
## target near a roof edge could "land" with the drone hanging past the edge.
@export_range(0.1, 5.0, 0.1) var touchdown_radius: float = 1.0
## Touchdown also needs a surface within this distance (m) straight below.
@export_range(0.2, 5.0, 0.1) var ground_probe_distance: float = 1.5

## Seconds without a detection before the approach aborts.
@export_range(0.5, 20.0, 0.5) var detection_timeout_seconds: float = 3.0
## Lower bound (s) on how long an offer survives without new detections. The
## client can stop polling without saying so, for example when the FPV panel
## hides, so the offer needs its own timeout. See get_live_target_max_age().
@export_range(0.2, 30.0, 0.1) var live_target_max_age_seconds: float = 1.5
## A single refinement bigger than this (m) is treated as a different object.
@export_range(1.0, 100.0, 1.0) var max_target_jump_metres: float = 12.0
## How far (m) the target may end up from where the player approved it. Many
## small refinements could otherwise walk it onto another surface. Keep it at
## least max_target_jump_metres.
@export_range(1.0, 200.0, 1.0) var max_target_drift_metres: float = 15.0
## The approach and the descent must each gain min_progress_metres this often.
@export_range(1.0, 60.0, 0.5) var progress_window_seconds: float = 6.0
@export_range(0.1, 20.0, 0.1) var min_progress_metres: float = 1.0
## How long a finished landing's result stays up before going back to idle.
@export_range(0.5, 30.0, 0.5) var result_hold_seconds: float = 4.0
## FPV pitch during the descent. -89 is as far down as the rig goes.
@export_range(-89.0, 30.0, 0.5) var descent_camera_pitch_degrees: float = -89.0

## A pad the player could pick, and how long since it was last seen.
class _Candidate:
	var position: Vector3
	var age: float
	## The client's track id. Numbers are reused when pads leave; ids never are.
	var track_id: int

	func _init(at: Vector3, id: int) -> void:
		position = at
		age = 0.0
		track_id = id


## CANCELLED is the player's choice; ABORTED is a failure the HUD explains.
enum State { IDLE, APPROACHING, DESCENDING, LANDED, CANCELLED, ABORTED }

enum Abort {
	NONE,
	DETECTION_LOST,
	TARGET_JUMPED,
	NO_PROGRESS,
	TARGET_UNUSABLE,
	NO_DRONE,
	## Added last so the earlier values keep their numbers.
	ZONE_OBSTRUCTED,
}

signal state_changed(state: State)
## Emitted once when a landing ends badly.
signal aborted(reason: Abort)
signal target_availability_changed(available: bool)

var _estimator: Node = null
var _drone: CharacterBody3D = null
var _state: State = State.IDLE
var _abort_reason: Abort = Abort.NONE

## Visible pads with a usable estimate, keyed by the number the player presses.
## Only the selected pad ever affects a running landing.
var _candidates: Dictionary = {}
var _selected_number: int = 0
## A running landing matches pads by track id, not by number: the client can
## hand a freed number to a new pad mid-landing, but never an id.
var _selected_track_id: int = 0
var _target_available: bool = false
## Follows the selected pad during the approach; fixed during the descent.
var _target: Vector3 = Vector3.ZERO
## Where the target was when the player approved it.
var _approved_target: Vector3 = Vector3.ZERO
var _has_target: bool = false

var _seconds_since_detection: float = 0.0
var _closest_distance: float = INF
var _seconds_since_progress: float = 0.0
# The descent has its own watchdog, so a descent that stalls still ends.
var _lowest_height: float = INF
var _seconds_since_descent_progress: float = 0.0
var _seconds_in_result: float = 0.0
var _rig: Node = null
var _client: Node = null
## The player's FPV pitch, put back when the landing ends. NAN if nothing is
## owed.
var _pitch_to_restore: float = NAN


func _ready() -> void:
	_resolve_sources()
	_subscribe_to_detections()


func _subscribe_to_detections() -> void:
	if detection_client_path == NodePath():
		return
	var client := get_node_or_null(detection_client_path)
	if client == null:
		push_warning(
			"AutoLandingController found no detection client at \"%s\"; " % detection_client_path
			+ "no landing can be offered."
		)
		return
	_client = client
	client.detections_updated.connect(_on_detections_updated)
	client.detection_unreachable.connect(_on_detection_unreachable)


func _on_detections_updated(detections: Array) -> void:
	report_detections(detections)


func _on_detection_unreachable(_reason: String) -> void:
	# No detector means no information. Treat it as an empty poll so offers age
	# out and a running approach times out.
	report_detections([])


func _resolve_sources() -> void:
	if _estimator == null and estimator_path != NodePath():
		_estimator = get_node_or_null(estimator_path)
	if _drone == null and drone_path != NodePath():
		_drone = get_node_or_null(drone_path) as CharacterBody3D
	if _rig == null:
		_rig = get_tree().get_first_node_in_group(&"fpv_rig")


## The FPV camera is locked during a landing: the target estimate is cast
## from it.
func _set_manual_camera_enabled(enabled: bool) -> void:
	if _rig != null and _rig.has_method("set_pitch_input_enabled"):
		_rig.set_pitch_input_enabled(enabled)


## Takes one detection poll. Every visible pad is kept so its number stays on
## offer, but only the selected pad refines the target and feeds the watchdog.
func report_detections(items: Array) -> void:
	_resolve_sources()
	if _estimator == null:
		return
	# Rebuilt each poll: a pad missing from the poll is one the detector can't
	# see.
	var refreshed: Dictionary = {}
	for item in items:
		var number := int(item.number)
		var track_id := int(item.track_id)
		# Pads past the ninth have no key, so they can't be picked.
		if number <= 0:
			continue
		var estimate = _estimator.estimate(item.box)
		# An unusable estimate has no position and doesn't count as a sighting.
		if not estimate.usable:
			continue
		# Keep the record while the track id matches; a reused number is a new
		# pad.
		var existing: Variant = _candidates.get(number)
		var candidate: _Candidate = (
			existing if existing != null and (existing as _Candidate).track_id == track_id
			else _Candidate.new(estimate.position, track_id)
		)
		candidate.position = estimate.position
		candidate.age = 0.0
		refreshed[number] = candidate
		if _state == State.IDLE:
			_seconds_since_detection = 0.0
		elif track_id != 0 and track_id == _selected_track_id:
			_seconds_since_detection = 0.0
			_refine_selected_target(estimate, item.box)
	_candidates = refreshed
	_publish_availability()


func _refine_selected_target(estimate: Variant, box: Rect2i) -> void:
	if _state != State.APPROACHING:
		return
	# A box cut off by the frame edge is centred on the visible part, not on the
	# pad. It still counts as a sighting but doesn't move the target.
	if _estimator.is_box_clipped(box):
		return
	var jump: float = estimate.position.distance_to(_target)
	if jump > max_target_jump_metres:
		_abort(Abort.TARGET_JUMPED)
		return
	var drift: float = estimate.position.distance_to(_approved_target)
	if drift > max_target_drift_metres:
		_abort(Abort.TARGET_JUMPED)
		return
	_target = estimate.position
	_has_target = true


func _publish_availability() -> void:
	var available := not _candidates.is_empty()
	if available == _target_available:
		return
	_target_available = available
	target_availability_changed.emit(available)


## Numbers the player could press right now, lowest first. The prompt uses this.
func get_selectable_numbers() -> Array:
	if _state != State.IDLE:
		return []
	var numbers: Array = []
	for number in _candidates:
		if is_number_landable(number):
			numbers.append(number)
	numbers.sort()
	return numbers


## The autopilot only ever descends, so the pad must be below the drone by more
## than touchdown_height. Checked before offering, so a bad pad is never shown.
func is_number_landable(number: int) -> bool:
	if _drone == null or not _candidates.has(number):
		return false
	var candidate: _Candidate = _candidates[number]
	return candidate.position.y < _drone.global_position.y - touchdown_height


func can_select() -> bool:
	return not get_selectable_numbers().is_empty()


func get_selected_number() -> int:
	return _selected_number


## Starts a landing at one pad. Returns false and changes nothing if that
## number isn't on offer.
func select(number: int) -> bool:
	_resolve_sources()
	if _drone == null and _candidates.has(number):
		_abort(Abort.NO_DRONE)
		return false
	if _state != State.IDLE:
		return false
	if not is_number_landable(number):
		return false
	var candidate: _Candidate = _candidates[number]
	var target: Vector3 = candidate.position
	_selected_number = number
	_selected_track_id = candidate.track_id
	_target = target
	_approved_target = target
	_has_target = true
	_seconds_since_detection = 0.0
	_closest_distance = INF
	_seconds_since_progress = 0.0
	_lowest_height = INF
	_seconds_since_descent_progress = 0.0
	_drone.set_flight_input_source(self)
	_set_manual_camera_enabled(false)
	_enter(State.APPROACHING)
	return true


## Called by LandingZoneMonitor. Stops a running landing; ignored otherwise.
func report_zone_obstructed(_obstacle_points: int) -> void:
	if not is_running():
		return
	_abort(Abort.ZONE_OBSTRUCTED)


## The player taking control back. Does nothing unless a landing is running.
func cancel() -> bool:
	if not is_running():
		return false
	_release_drone()
	_enter(State.CANCELLED)
	return true


func is_running() -> bool:
	return _state == State.APPROACHING or _state == State.DESCENDING


func get_state() -> State:
	return _state


func get_abort_reason() -> Abort:
	return _abort_reason


func get_target() -> Vector3:
	return _target


## Any pad tracked, landable or not (unlike can_select()).
func has_live_target() -> bool:
	return not _candidates.is_empty()


func _enter(next: State) -> void:
	if _state == next:
		return
	_state = next
	_seconds_in_result = 0.0
	state_changed.emit(_state)


func _abort(reason: Abort) -> void:
	_release_drone()
	_abort_reason = reason
	_enter(State.ABORTED)
	aborted.emit(reason)


func _release_drone() -> void:
	_restore_camera_pitch()
	_set_manual_camera_enabled(true)
	if _drone != null and _drone.is_under_automatic_control():
		_drone.clear_flight_input_source()
		# Stop dead so the player doesn't get a drone that is still moving.
		_drone.velocity = Vector3.ZERO


func _process(delta: float) -> void:
	# Offers expire one pad at a time when detections stop.
	var max_age := get_live_target_max_age()
	var expired: Array = []
	for number in _candidates:
		var candidate: _Candidate = _candidates[number]
		candidate.age += delta
		if candidate.age > max_age:
			expired.append(number)
	for number in expired:
		_candidates.erase(number)
	if not expired.is_empty():
		_publish_availability()

	# Clear a finished landing after result_hold_seconds so a new one can be
	# offered, with or without a HUD.
	if _state == State.LANDED or _state == State.CANCELLED or _state == State.ABORTED:
		_seconds_in_result += delta
		if _seconds_in_result >= result_hold_seconds:
			reset()


## Back to IDLE so another landing can be offered.
func reset() -> void:
	_release_drone()
	_abort_reason = Abort.NONE
	_has_target = false
	# get_selected_number() is public, so the selection ends with the landing.
	_selected_number = 0
	_selected_track_id = 0
	_enter(State.IDLE)


## Linear from max_descent_speed at slow_from_height down to min_descent_speed
## at the pad, so the last metre is gentle.
func descent_speed_at(height: float) -> float:
	var span := maxf(slow_from_height, 0.001)
	var fraction := clampf(height / span, 0.0, 1.0)
	return lerpf(min_descent_speed, max_descent_speed, fraction)


## One frame of flight for DroneController. The only place the autopilot moves
## anything.
func poll_flight_command(delta: float) -> RefCounted:
	var idle := DroneControllerScript.FlightCommand.new()
	if not is_running() or _drone == null or not _has_target:
		return idle

	var to_target := _target - _drone.global_position
	var horizontal := Vector2(to_target.x, to_target.z)
	var distance := horizontal.length()

	_seconds_since_detection += delta
	if _state == State.APPROACHING:
		# Losing the pad only aborts the approach. During the descent it is
		# expected to leave the frame.
		if _seconds_since_detection > detection_timeout_seconds:
			_abort(Abort.DETECTION_LOST)
			return idle
		# The progress rule has to end exactly where the descent starts, or the
		# drone can hover in the gap forever.
		var still_travelling := distance > descent_start_radius
		if still_travelling and not _making_progress(distance, delta):
			_abort(Abort.NO_PROGRESS)
			return idle

	# Turn the nose toward the pad so it stays in the FPV view.
	var yaw := 0.0
	if distance > 0.05:
		var desired := atan2(-horizontal.x, -horizontal.y)
		var difference := wrapf(desired - _drone.global_rotation.y, -PI, PI)
		var step := deg_to_rad(yaw_rate_degrees) * delta
		yaw = rad_to_deg(clampf(difference, -step, step))

	if _state == State.APPROACHING and distance <= descent_start_radius:
		# The target may have risen during the approach. Starting the descent
		# inside the touchdown band would report a landing without any descent.
		if _target.y >= _drone.global_position.y - touchdown_height:
			_abort(Abort.TARGET_UNUSABLE)
			return idle
		# The target is fixed from here on.
		_look_straight_down()
		_enter(State.DESCENDING)

	var height := _drone.global_position.y - _target.y
	if _state == State.DESCENDING:
		# Can't happen today (the target is below the drone when the descent
		# starts), but a landing must never be reported in mid-air.
		if height < 0.0:
			_abort(Abort.TARGET_UNUSABLE)
			return idle
		# is_on_floor() doesn't help: in MOTION_MODE_FLOATING every contact is a
		# wall. Touchdown is height, distance and a ray hit together.
		var over_the_target := distance <= touchdown_radius
		var settled := height <= touchdown_height
		if settled and over_the_target and _has_ground_beneath():
			_release_drone()
			_enter(State.LANDED)
			return idle
		if not _descending_is_making_progress(height, delta):
			_abort(Abort.NO_PROGRESS)
			return idle
		var descent := descent_speed_at(height)
		# Low enough but not over solid ground: hold height and creep in. If
		# that never works, the watchdog ends the landing.
		if settled:
			descent = 0.0
		var lift := -descent / maxf(_drone.vertical_speed, 0.001)
		# Correct horizontal drift slowly while descending.
		var creep := _horizontal_move(horizontal, distance, min(approach_speed, 2.0))
		return DroneControllerScript.FlightCommand.new(creep, lift, false, yaw)

	# Approach: close in while holding altitude.
	var move := _horizontal_move(horizontal, distance, approach_speed)
	return DroneControllerScript.FlightCommand.new(move, 0.0, false, yaw)


## Only the first call saves the player's angle, so the one restored is from
## before the landing.
func _look_straight_down() -> void:
	if _rig == null:
		return
	if is_nan(_pitch_to_restore):
		_pitch_to_restore = float(_rig.get("fpv_pitch_degrees"))
	_rig.set("fpv_pitch_degrees", descent_camera_pitch_degrees)


## Runs before the arrow keys are handed back.
func _restore_camera_pitch() -> void:
	if is_nan(_pitch_to_restore):
		return
	if _rig != null:
		_rig.set("fpv_pitch_degrees", _pitch_to_restore)
	_pitch_to_restore = NAN


## World-space error to a stick deflection in the drone's frame, slowing down
## near the target so it doesn't overshoot.
func _horizontal_move(horizontal: Vector2, distance: float, speed_limit: float) -> Vector2:
	if distance < 0.01 or _drone == null:
		return Vector2.ZERO
	var wanted := minf(distance * approach_gain, speed_limit)
	var world := Vector3(horizontal.x, 0.0, horizontal.y).normalized()
	var local := _drone.global_transform.basis.inverse() * world
	var fraction := clampf(wanted / maxf(_drone.max_speed, 0.001), 0.0, 1.0)
	return Vector2(local.x, -local.z).limit_length(1.0) * fraction


func _making_progress(distance: float, delta: float) -> bool:
	# Only move the record after a full min_progress_metres. Updating it every
	# frame would compare the drone with itself and abort every long approach.
	if distance < _closest_distance - min_progress_metres:
		_closest_distance = distance
		_seconds_since_progress = 0.0
		return true
	_seconds_since_progress += delta
	return _seconds_since_progress <= progress_window_seconds


## Two poll intervals plus the request timeout, never below
## live_target_max_age_seconds. Read live because the player can change the
## interval while flying.
func get_live_target_max_age() -> float:
	var floor_seconds := live_target_max_age_seconds
	# A freed client isn't null, and a missing property reads as Nil.
	if not is_instance_valid(_client):
		return floor_seconds
	var raw_poll: Variant = _client.get("poll_interval_seconds")
	var raw_timeout: Variant = _client.get("request_timeout_seconds")
	if not (raw_poll is float or raw_poll is int):
		return floor_seconds
	if not (raw_timeout is float or raw_timeout is int):
		return floor_seconds
	return maxf(floor_seconds, float(raw_poll) * 2.0 + float(raw_timeout))


## Ray straight down from the drone. The drone is excluded because a body moved
## outside the physics step can leave a stale collider the ray would hit.
func _has_ground_beneath() -> bool:
	if _drone == null:
		return false
	var world := _drone.get_world_3d()
	if world == null:
		return false
	var space := world.direct_space_state
	if space == null:
		return false
	var origin := _drone.global_position
	var query := PhysicsRayQueryParameters3D.create(
		origin, origin + Vector3.DOWN * ground_probe_distance
	)
	query.exclude = [_drone.get_rid()]
	return space.intersect_ray(query).has("position")


## The approach's progress rule, applied to height.
func _descending_is_making_progress(height: float, delta: float) -> bool:
	if height < _lowest_height - min_progress_metres:
		_lowest_height = height
		_seconds_since_descent_progress = 0.0
		return true
	_seconds_since_descent_progress += delta
	return _seconds_since_descent_progress <= progress_window_seconds


## Text shown on the HUD.
static func state_text(state: State) -> String:
	match state:
		State.IDLE:
			return "Ready"
		State.APPROACHING:
			return "Approaching"
		State.DESCENDING:
			return "Landing"
		State.LANDED:
			return "Landing complete"
		State.CANCELLED:
			return "Landing cancelled"
		State.ABORTED:
			return "Landing stopped"
	return "Unknown"


static func abort_text(reason: Abort) -> String:
	match reason:
		Abort.NONE:
			return ""
		Abort.DETECTION_LOST:
			return "Target lost from view"
		Abort.TARGET_JUMPED:
			return "Target position jumped"
		Abort.NO_PROGRESS:
			return "Can't reach the target"
		Abort.TARGET_UNUSABLE:
			return "Target not suitable for landing"
		Abort.NO_DRONE:
			return "Drone not found"
		Abort.ZONE_OBSTRUCTED:
			return "Obstacle on the pad"
	return "Stopped for an unknown reason"
