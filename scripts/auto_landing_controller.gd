class_name AutoLandingController
extends Node
##
## The automatic landing autopilot: approval, approach, descent, touchdown, and
## every way the whole thing is called off.
##
## It flies the drone by filling in the same FlightCommand the player's sticks
## produce and handing it to DroneController, rather than by writing velocity or
## position directly. That is deliberate: acceleration, damping, the speed
## ceiling and collision all stay in one place, so an automatic landing is
## subject to the same physics as manual flight and cannot teleport, exceed the
## drone's own top speed, or slide through the ground.
##
## Nothing moves without approval. The controller sits in IDLE holding a live
## estimate; approve() is refused unless a detection is actually on screen right
## now, so the player can never authorise a landing at a pad that has already
## gone out of frame.
##
## The target is refined while approaching and latched when descent begins. A
## descending drone is close to the ground and increasingly tilted away from the
## pad, which is exactly when detections get worst; continuing to chase them
## would let a late bad box drag the drone off a good approach.

# Preloaded rather than reached by class_name: the global class registry is
# built by the editor and is not available to a plain `--script` run, which is
# how this project's gates execute.
const DroneControllerScript := preload("res://scripts/drone_controller.gd")

## Where the pad is, and the only thing that answers it.
@export var estimator_path: NodePath
## The drone this flies.
@export var drone_path: NodePath
## The detection client whose published boxes drive the whole feature. The
## autopilot subscribes here itself rather than being fed by the HUD: it is the
## consumer of detections, and routing them through the presentation layer would
## make the offer and the landing depend on the HUD being alive.
@export var detection_client_path: NodePath

## Horizontal distance to the target, in metres, at which the approach ends and
## the descent begins.
@export_range(0.5, 20.0, 0.5) var descent_start_radius: float = 2.0
## Top horizontal speed while approaching, in metres per second. Well under the
## drone's own ceiling: this is a landing, not a race.
@export_range(1.0, 30.0, 0.5) var approach_speed: float = 8.0
## How sharply the approach slows as the target nears, as metres per second of
## demanded speed per metre of remaining distance.
@export_range(0.1, 5.0, 0.1) var approach_gain: float = 0.6
## How fast the nose swings toward the target, in degrees per second.
@export_range(10.0, 360.0, 5.0) var yaw_rate_degrees: float = 90.0

## Descent rate at or above `slow_from_height`, in metres per second.
@export_range(0.2, 10.0, 0.1) var max_descent_speed: float = 4.0
## Descent rate immediately before touchdown, in metres per second.
##
## This is coupled to the descent watchdog and cannot be tuned freely: the
## watchdog demands min_progress_metres of altitude every progress_window_seconds
## right down to the touchdown threshold, where the demanded rate has decayed to
## exactly this value. Set it below that ratio - 0.167 m/s at the shipped
## window - and the last metre of every landing aborts as "no progress". The
## unit gate asserts the relationship rather than leaving it to be rediscovered.
@export_range(0.05, 3.0, 0.05) var min_descent_speed: float = 0.6
## Height above the pad, in metres, from which the descent starts easing off.
@export_range(1.0, 40.0, 0.5) var slow_from_height: float = 12.0
## Height above the pad, in metres, counted as touchdown.
@export_range(0.05, 3.0, 0.05) var touchdown_height: float = 0.45
## How near the target the drone must be horizontally, in metres, for dropping
## below touchdown_height to count as having landed.
##
## Height alone is not touchdown. The descent may begin up to
## descent_start_radius away, and every other guard in this controller is
## vertical, so a target on a raised surface - a roof, a ledge - can be reached
## in height while the drone is still out beyond its edge, hanging in open air.
## Measured on this scene before this bound existed: a landing was reported at
## Building7's roof edge with the ground 30.44 m below the drone.
@export_range(0.1, 5.0, 0.1) var touchdown_radius: float = 1.0
## How far below the drone a surface must actually be found, in metres, for
## dropping into the touchdown band to count as having landed.
##
## Proximity to the latched point is not the same question as whether anything
## is underneath. The target is a point, and a point near the edge of a raised
## surface has open air a few centimetres beside it - so bounding the distance
## to it narrows the mid-air landing window without closing it. Measured on this
## scene with the radius bound already in place: a pad-sized detection over
## Building7's roof near the edge was offered, approved and reported landed at
## x = 43.6 to 44.4, with the ground 30.44 m below the drone. So touchdown asks
## the world directly instead.
@export_range(0.2, 5.0, 0.1) var ground_probe_distance: float = 1.5

## How long the approach tolerates no new detection before aborting, in seconds.
@export_range(0.5, 20.0, 0.5) var detection_timeout_seconds: float = 3.0
## How long a live target may go unrefreshed before the offer is withdrawn, in
## seconds.
##
## The offer must not outlive the detection, and it is not enough to rely on the
## detector saying so. Its client stops polling for three separate reasons and
## announces only one of them: hiding the FPV panel - which it does to itself
## whenever the window is too short for it - simply stops the stream with no
## signal at all. Without an age of its own the last estimate would stand
## indefinitely and a landing could be approved against a target the camera
## stopped confirming long ago. Comfortably longer than the detector's own poll
## interval, so an ordinary gap between frames never withdraws the offer.
##
## This is a floor, not the whole answer. The detector's real publish cadence is
## not its poll interval: the timer free-runs, so a tick that arrives while a
## request is still in flight is simply dropped, and the gap between two
## published detections stretches to the poll interval plus the round trip.
## Measured against the real client, a 0.3 s poll with a 1.20 s response left a
## 1.512 s gap and a 1.0 s poll left 2.003 s - both of which this floor alone
## would have treated as the detector having gone silent, withdrawing the offer
## during ordinary healthy detection. The effective age therefore also allows
## for the client's own configured interval and timeout; see
## get_live_target_max_age().
@export_range(0.2, 30.0, 0.1) var live_target_max_age_seconds: float = 1.5
## How far a fresh estimate may move the target during approach, in metres,
## before it is treated as a different object rather than a refinement.
@export_range(1.0, 100.0, 1.0) var max_target_jump_metres: float = 12.0
## How far the target may end up from the point the player actually approved,
## in metres, however many small steps it took to get there.
##
## Must not be set below max_target_jump_metres. The two describe a per-step
## bound sitting inside a wider cumulative one; invert them and the per-step
## rule becomes dead, since every refinement it would allow is already refused
## by this one. The unit gate asserts the relationship.
##
## The per-step rule above cannot answer this on its own: it compares each new
## estimate with the current target and then adopts it, so a walk of N
## refinements can migrate the target by N times the step limit without ever
## tripping it - and a normal approach carries twenty or more refinements. That
## matters because the step rule is what the estimator's own documentation names
## as the thing that catches its worst case, a flat roof read as a landing site
## 28 m from the pad; reached in three small steps, nothing caught it. Measured
## refinement error is under 1.7 m, so this bound leaves an order of magnitude
## of room for honest refinement while still catching that walk.
@export_range(1.0, 200.0, 1.0) var max_target_drift_metres: float = 15.0
## How long the approach may fail to close on the target before aborting.
@export_range(1.0, 60.0, 0.5) var progress_window_seconds: float = 6.0
## How much closer the approach must get within that window, in metres.
@export_range(0.1, 20.0, 0.1) var min_progress_metres: float = 1.0
## How long a finished landing's outcome is held before the autopilot returns
## to idle and a new landing can be offered, in seconds. Held here rather than
## in the HUD: recovering from a terminal state is part of running a landing,
## and a feature that cannot start again without a HUD alive would contradict
## the reason this controller subscribes to detections itself.
@export_range(0.5, 30.0, 0.5) var result_hold_seconds: float = 4.0

## What the autopilot is doing. CANCELLED and ABORTED are distinct because one
## is the player's choice and the other is a failure the player must be told
## about.
enum State { IDLE, APPROACHING, DESCENDING, LANDED, CANCELLED, ABORTED }

## Why an automatic landing stopped short.
enum Abort {
	NONE,
	DETECTION_LOST,
	TARGET_JUMPED,
	NO_PROGRESS,
	TARGET_UNUSABLE,
	NO_DRONE,
}

signal state_changed(state: State)
## Emitted once when a landing ends badly, so the HUD can say why.
signal aborted(reason: Abort)
## Emitted whenever the live estimate appears or disappears, so the prompt can
## follow it without polling.
signal target_availability_changed(available: bool)

var _estimator: Node = null
## Unlike _client below, this is never guarded with is_instance_valid: the
## drone is a scene-lifetime sibling wired once at startup and never freed
## while this controller is, so a staleness guard here would never fire.
var _drone: CharacterBody3D = null
var _state: State = State.IDLE
var _abort_reason: Abort = Abort.NONE

## The most recent usable estimate, refreshed by detections. Null when the pad
## is not currently visible.
var _live_target: Variant = null
## The target actually being flown to. Follows _live_target while approaching
## and stops following it at descent.
var _target: Vector3 = Vector3.ZERO
## Where the target was when the player approved. Refinement is measured against
## this as well as against the previous estimate, so many small steps cannot do
## what one large step is forbidden from doing.
var _approved_target: Vector3 = Vector3.ZERO
var _has_target: bool = false

var _seconds_since_detection: float = 0.0
## Age of the live target, ticked whether or not a landing is running. This is
## what expires an offer when the detector goes quiet without saying so.
var _live_target_age: float = 0.0
var _closest_distance: float = INF
var _seconds_since_progress: float = 0.0
## Descent has its own progress watchdog. The approach's rules are about
## closing horizontally and say nothing once the drone is coming down, so
## without this a descent that stops descending - snagged on a roof edge, or
## held off by anything the latched target did not know about - would hang
## under automatic control with no way out but the cancel key.
var _lowest_height: float = INF
var _seconds_since_descent_progress: float = 0.0
var _seconds_in_result: float = 0.0
var _rig: Node = null
var _client: Node = null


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
	client.detection_hit.connect(_on_detection_hit)
	client.detection_clear.connect(report_detection_lost)
	client.detection_unreachable.connect(_on_detection_unreachable)


func _on_detection_hit(box: Rect2i, _confidence: float) -> void:
	report_detection(box)


func _on_detection_unreachable(_reason: String) -> void:
	# An unreachable detector is not a pad that moved; it is no information at
	# all, which is exactly what a lost detection means here.
	report_detection_lost()


func _resolve_sources() -> void:
	if _estimator == null and estimator_path != NodePath():
		_estimator = get_node_or_null(estimator_path)
	if _drone == null and drone_path != NodePath():
		_drone = get_node_or_null(drone_path) as CharacterBody3D
	if _rig == null:
		_rig = get_tree().get_first_node_in_group(&"fpv_rig")


## The FPV camera is a manual control like any other, and not a harmless one:
## it aims the camera the estimator casts its ray from, so a player sweeping
## the pitch keys mid-approach drags the target across the ground or pushes the
## pad out of frame entirely and forces a detection-lost abort.
func _set_manual_camera_enabled(enabled: bool) -> void:
	if _rig != null and _rig.has_method("set_pitch_input_enabled"):
		_rig.set_pitch_input_enabled(enabled)


## Called for every detection the bridge publishes. During IDLE this is what
## makes the prompt appear; during APPROACHING it refines the target; during
## DESCENDING the target is latched and this only keeps the watchdog fed.
func report_detection(box: Rect2i) -> void:
	_resolve_sources()
	if _estimator == null:
		return
	var estimate = _estimator.estimate(box)
	if not estimate.usable:
		# A refused estimate is not a detection for this purpose: it carries no
		# position. It deliberately does not feed the watchdog either, or a pad
		# that had drifted behind a wall would keep an approach alive forever on
		# a stream of refusals while the drone flew at nothing.
		_set_live_target(null)
		return
	_seconds_since_detection = 0.0
	_set_live_target(estimate.position)

	# A box the feed cut off has its centre in the middle of the visible
	# fragment rather than of the pad, so it is a fine sign of life but a bad
	# position. This matters exactly at the end of an approach, where the pad
	# grows until it overflows the frame: refining from those boxes walks the
	# target steadily off the pad and turns a centred landing into a near miss
	# at the rim. Such a detection still feeds the watchdog above - the pad is
	# plainly visible - it just does not move the target.
	if _estimator.is_box_clipped(box):
		return

	if _state == State.APPROACHING:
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


## Called when the detector reports nothing, or cannot be reached at all. The
## prompt disappears immediately; the approach has its own grace period.
func report_detection_lost() -> void:
	_set_live_target(null)


func _set_live_target(position: Variant) -> void:
	var had := _live_target != null
	_live_target = position
	_live_target_age = 0.0
	if (position != null) != had:
		target_availability_changed.emit(position != null)


## True when a landing may be approved right now: idle, with a pad actually on
## screen. This is what the prompt is bound to, so the offer and the action
## cannot disagree.
func can_approve() -> bool:
	return _state == State.IDLE and _live_target != null and is_target_landable()


## Whether the live target is something this autopilot could actually fly to.
##
## Descent is its only vertical move - the approach holds altitude and nothing
## ever climbs - so the target has to be below the drone by more than the
## touchdown threshold. That rules out two things at once: a target above the
## drone, which cannot be reached at all, and a pad the drone is already sitting
## on, where there is simply nothing left to do.
##
## This gates the offer rather than the approval, so an unlandable target is
## never proposed in the first place. Refusing after the fact would have to
## either fail silently on a key press, or announce a failure about a pad that
## is in perfectly good order.
func is_target_landable() -> bool:
	if _live_target == null or _drone == null:
		return false
	var target: Vector3 = _live_target
	return target.y < _drone.global_position.y - touchdown_height


## Begins an automatic landing. Returns false, and changes nothing, if there is
## no live detection to land at.
func approve() -> bool:
	_resolve_sources()
	if _drone == null and _live_target != null:
		_abort(Abort.NO_DRONE)
		return false
	if not can_approve():
		return false
	var target: Vector3 = _live_target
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


## The player taking control back. Allowed at any moment of a running landing,
## and a no-op otherwise so a stray key press cannot corrupt the state.
func cancel() -> bool:
	if not is_running():
		return false
	_release_drone()
	_enter(State.CANCELLED)
	return true


## True while the autopilot is flying, in either phase.
func is_running() -> bool:
	return _state == State.APPROACHING or _state == State.DESCENDING


func get_state() -> State:
	return _state


func get_abort_reason() -> Abort:
	return _abort_reason


## The point being flown to. Only meaningful while running.
func get_target() -> Vector3:
	return _target


func has_live_target() -> bool:
	return _live_target != null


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
	_set_manual_camera_enabled(true)
	if _drone != null and _drone.is_under_automatic_control():
		_drone.clear_flight_input_source()
		# Stop dead rather than handing the player a drone already moving under
		# a command they did not give.
		_drone.velocity = Vector3.ZERO


func _process(delta: float) -> void:
	# The offer ages out on its own. A detector that stops publishing without
	# announcing it must not leave a landing on the table.
	if _live_target != null:
		_live_target_age += delta
		if _live_target_age > get_live_target_max_age():
			_set_live_target(null)

	# A terminal state is held long enough to be read and then cleared, so the
	# next landing can be offered. This lives here rather than in the HUD so a
	# scene without one still recovers.
	if _state == State.LANDED or _state == State.CANCELLED or _state == State.ABORTED:
		_seconds_in_result += delta
		if _seconds_in_result >= result_hold_seconds:
			reset()


## Puts the autopilot back to IDLE so another landing can be offered. Kept
## explicit rather than automatic: the HUD needs the terminal state to stay
## readable until the player has seen it.
func reset() -> void:
	_release_drone()
	_abort_reason = Abort.NONE
	_has_target = false
	_enter(State.IDLE)


## The descent rate at a given height above the pad. Falls off linearly and is
## never faster higher up than lower down, which is what makes the last metre
## gentle instead of a drop.
func descent_speed_at(height: float) -> float:
	var span := maxf(slow_from_height, 0.001)
	var fraction := clampf(height / span, 0.0, 1.0)
	return lerpf(min_descent_speed, max_descent_speed, fraction)


## Fills in one frame of flight for DroneController. This is the only place the
## autopilot moves anything.
func poll_flight_command(delta: float) -> RefCounted:
	var idle := DroneControllerScript.FlightCommand.new()
	if not is_running() or _drone == null or not _has_target:
		return idle

	var to_target := _target - _drone.global_position
	var horizontal := Vector2(to_target.x, to_target.z)
	var distance := horizontal.length()

	_seconds_since_detection += delta
	if _state == State.APPROACHING:
		# Detection loss only aborts the approach. Once descending the target is
		# latched, and the pad is expected to leave the frame as the drone comes
		# down on top of it.
		if _seconds_since_detection > detection_timeout_seconds:
			_abort(Abort.DETECTION_LOST)
			return idle
		# The progress rule stops exactly where the descent begins, and not one
		# metre earlier. An earlier cut-off leaves a band the drone can sit in
		# forever: too close to be held to the rule, too far to trigger the
		# descent, with the window being zeroed every frame.
		var still_travelling := distance > descent_start_radius
		if still_travelling and not _making_progress(distance, delta):
			_abort(Abort.NO_PROGRESS)
			return idle

	# Yaw the nose toward the pad, so the approach is flown forward and the pad
	# stays in the FPV camera's view rather than sliding out sideways.
	var yaw := 0.0
	if distance > 0.05:
		var desired := atan2(-horizontal.x, -horizontal.y)
		var difference := wrapf(desired - _drone.global_rotation.y, -PI, PI)
		var step := deg_to_rad(yaw_rate_degrees) * delta
		yaw = rad_to_deg(clampf(difference, -step, step))

	if _state == State.APPROACHING and distance <= descent_start_radius:
		# The same rule that gates the offer, re-asked at the moment it starts to
		# matter. A target that rose during the approach can sit inside the
		# touchdown band by the time the descent begins, and the touchdown test
		# would then fire on the very first descending frame - reporting a
		# completed landing after a purely horizontal flight, having never
		# descended at all. Better to say the target became unusable.
		if _target.y >= _drone.global_position.y - touchdown_height:
			_abort(Abort.TARGET_UNUSABLE)
			return idle
		# Latch the target: from here the estimate stops being trusted.
		_enter(State.DESCENDING)

	var height := _drone.global_position.y - _target.y
	if _state == State.DESCENDING:
		# Defence in depth, not the primary guard. The boundary check above
		# guarantees height starts above touchdown_height, the target is latched
		# from that moment, and the drone only ever descends - so there is no
		# path left by which this fires today. It is kept because height is
		# signed: without it, any future change that let the drone end up below
		# its target would report a completed landing in mid-air rather than an
		# abort, which is what this cost when the touchdown test was one-sided.
		if height < 0.0:
			_abort(Abort.TARGET_UNUSABLE)
			return idle
		# Touchdown is three conditions together: inside the height band, within
		# touchdown_radius of the latched target, and with a surface actually
		# found beneath. There is deliberately no is_on_floor() among them: the
		# drone is a CharacterBody3D in MOTION_MODE_FLOATING, where Godot reports
		# every contact as a wall, so is_on_floor() is false even with the body
		# at rest on the ground. A disjunct that can never fire would only
		# suggest a physical backstop exists here when it does not - what
		# actually catches a descent that cannot finish is the watchdog below.
		# The unit gate pins the motion mode so this reasoning fails loudly if it
		# ever changes.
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
		# Down in the touchdown band without having earned a landing - not over
		# the target, or nothing found beneath - means descending further would
		# fly past the edge of whatever the target sits on. Hold the altitude and
		# keep creeping in instead. If the drone cannot close that gap the
		# descent stops making progress and the watchdog above ends it, which is
		# the honest outcome - it could not get over the pad - rather than a
		# reported landing.
		if settled:
			descent = 0.0
		var lift := -descent / maxf(_drone.vertical_speed, 0.001)
		# Hold station horizontally while descending, correcting any drift the
		# latched target reveals, but never faster than a slow creep.
		var creep := _horizontal_move(horizontal, distance, min(approach_speed, 2.0))
		return DroneControllerScript.FlightCommand.new(creep, lift, false, yaw)

	# Approaching: close horizontally while holding the approach altitude.
	var move := _horizontal_move(horizontal, distance, approach_speed)
	return DroneControllerScript.FlightCommand.new(move, 0.0, false, yaw)


## Converts a world-space horizontal error into a stick deflection in the
## drone's own frame, slowing down as the target nears so the approach settles
## instead of overshooting and hunting.
func _horizontal_move(horizontal: Vector2, distance: float, speed_limit: float) -> Vector2:
	if distance < 0.01 or _drone == null:
		return Vector2.ZERO
	var wanted := minf(distance * approach_gain, speed_limit)
	var world := Vector3(horizontal.x, 0.0, horizontal.y).normalized()
	var local := _drone.global_transform.basis.inverse() * world
	var fraction := clampf(wanted / maxf(_drone.max_speed, 0.001), 0.0, 1.0)
	return Vector2(local.x, -local.z).limit_length(1.0) * fraction


## The approach must actually be closing on the pad. Without this a drone held
## off by wind, geometry or a target behind a building would hover forever
## believing it was still on its way.
func _making_progress(distance: float, delta: float) -> bool:
	# The record only moves when a full min_progress_metres has been won since
	# the last time it moved. Creeping it down to the current distance on every
	# frame instead would be the same as measuring progress against where the
	# drone already is, so no amount of flying could ever beat it and every
	# approach longer than the window would abort while closing perfectly.
	if distance < _closest_distance - min_progress_metres:
		_closest_distance = distance
		_seconds_since_progress = 0.0
		return true
	_seconds_since_progress += delta
	return _seconds_since_progress <= progress_window_seconds


## How stale a live target may get before the offer is withdrawn, in seconds.
##
## Read live rather than latched, because the detector's poll interval is a
## setting the player can change while flying.
##
## The longest honest gap between two published detections is one dropped tick
## plus a request that runs to the edge of its own timeout - one interval plus
## one timeout. This allows two intervals plus the timeout, so the margin is a
## whole extra poll interval at every setting in the store's range.
func get_live_target_max_age() -> float:
	var floor_seconds := live_target_max_age_seconds
	# is_instance_valid, not a null check: a freed client is not null, and a
	# client without these properties answers Nil rather than a number. Either
	# would otherwise turn the age into NAN and stop the offer ever expiring.
	if not is_instance_valid(_client):
		return floor_seconds
	var raw_poll: Variant = _client.get("poll_interval_seconds")
	var raw_timeout: Variant = _client.get("request_timeout_seconds")
	if not (raw_poll is float or raw_poll is int):
		return floor_seconds
	if not (raw_timeout is float or raw_timeout is int):
		return floor_seconds
	return maxf(floor_seconds, float(raw_poll) * 2.0 + float(raw_timeout))


## Whether there is a surface close enough below the drone to have landed on.
##
## The drone is excluded explicitly. The ray does start inside its own hull, and
## Godot will not normally report a shape a ray begins inside - but that holds
## only while the collider agrees with the transform, and a body moved from
## outside the physics step leaves a stale one behind. Reproduced in the shipped
## scene: the probe answered "Drone at 0.090 m below" and a landing was declared
## over 30.44 m of open air. Every other guard here fails closed; without the
## exclusion this one fails open, which is the wrong direction for the check
## that decides whether there is ground under an aircraft.
##
## The target estimator casts from the same hull and needs no exclusion, which
## is a difference of mounting rather than of principle: its ray leaves a camera
## 0.52 m forward of the hull centre and travels away from the body, while this
## one starts at the hull centre and travels straight down through it.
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


## The same window rule as the approach, applied to height instead of distance.
## A descent that stops losing altitude is not descending, whatever the state
## says, and must not be allowed to hold the drone indefinitely.
func _descending_is_making_progress(height: float, delta: float) -> bool:
	if height < _lowest_height - min_progress_metres:
		_lowest_height = height
		_seconds_since_descent_progress = 0.0
		return true
	_seconds_since_descent_progress += delta
	return _seconds_since_descent_progress <= progress_window_seconds


## Human-readable state, in the language the HUD speaks.
static func state_text(state: State) -> String:
	match state:
		State.IDLE:
			return "Hazır"
		State.APPROACHING:
			return "Yaklaşılıyor"
		State.DESCENDING:
			return "İniş yapılıyor"
		State.LANDED:
			return "İniş tamamlandı"
		State.CANCELLED:
			return "İniş iptal edildi"
		State.ABORTED:
			return "İniş durduruldu"
	return "Bilinmiyor"


## Human-readable abort reason, for the line under the status.
static func abort_text(reason: Abort) -> String:
	match reason:
		Abort.NONE:
			return ""
		Abort.DETECTION_LOST:
			return "Hedef görüntüden kayboldu"
		Abort.TARGET_JUMPED:
			return "Hedef konumu aniden değişti"
		Abort.NO_PROGRESS:
			return "Hedefe yaklaşılamıyor"
		Abort.TARGET_UNUSABLE:
			return "Hedef iniş için uygun değil"
		Abort.NO_DRONE:
			return "Drone bulunamadı"
	return "Bilinmeyen nedenle durduruldu"
