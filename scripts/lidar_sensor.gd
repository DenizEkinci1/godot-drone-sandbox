class_name LidarSensor
extends Node3D
##
## A spinning LiDAR mounted on the drone.
##
## Sweeps a vertical fan of rays through a slice of azimuth every physics frame
## and accumulates the hits in world space. When the azimuth cursor wraps, one
## revolution is finished and the accumulated cloud is published.
##
## Why a slice per frame rather than a whole revolution at once. Measured in
## this scene at 16 channels x 360 azimuth steps (test record 1): a full
## revolution is 5760 rays and costs 6.86 ms, which is 41% of a 16.67 ms frame
## at 60 fps. Spread over revolution_frames the per-frame cost is 960 rays and
## about 1.14 ms. It is also what the hardware does: a real unit at 10 Hz takes
## 100 ms to come round, which is six frames at 60 fps, so the drone genuinely
## has moved between the first point and the last. That motion distortion is
## kept rather than hidden - each slice is cast from the pose the sensor
## actually has on that frame.
##
## Two details that are easy to get wrong and are handled deliberately:
##
##   * The drone's own hull is in the way. A ray cast from a mast above the body
##     and aimed downward hits the drone's own collider: measured, the first
##     probe from 25 m returned "Drone @ 23.2m" and nothing else. The owning
##     CollisionObject3D is excluded from every query, found by walking up the
##     tree so that remounting the sensor cannot silently break it.
##   * The mount is a child of the drone BODY, not of VisualPivot. The body
##     yaws; the forward and bank tilt belong to VisualPivot alone and the
##     collision body stays upright. drone_controller.gd states the same rule
##     for its heading - "the heading comes from the body basis, never from the
##     tilted visual pivot" - and a scanner whose axis rolled with a cosmetic
##     lean would report a tilted world.
##
## This node answers what it saw. It does not decide what the points mean:
## grouping them into objects is lidar_cluster_detector.gd's job, and nothing
## here reads the name of what a ray struck.

## Emitted when a full revolution finishes, with every point it collected in
## world space. The array is a fresh copy, so a consumer may keep it.
signal revolution_completed(points: PackedVector3Array)

## How many revolutions may be queued at once. See request_revolution().
const MAX_PENDING_REVOLUTIONS: int = 1

## Vertical beam count. 16 matches the class of unit this models.
@export_range(1, 128, 1) var channels: int = 16:
	set(value):
		channels = maxi(1, value)

## Azimuth samples per revolution. 360 is one degree of horizontal resolution.
@export_range(4, 4096, 1) var azimuth_steps: int = 360:
	set(value):
		azimuth_steps = maxi(4, value)

## Vertical field of view. Negative looks down, which is where the ground and
## the landing pads are; a little positive keeps building walls in view.
@export_range(-89.0, 0.0, 0.5) var vertical_fov_min_degrees: float = -25.0
@export_range(0.0, 89.0, 0.5) var vertical_fov_max_degrees: float = 10.0

## Beyond this, a beam returns nothing. 120 m covers this world's far side.
@export_range(1.0, 1000.0, 1.0) var max_range_metres: float = 120.0

## How many physics frames one revolution is spread over. Six frames at 60 Hz
## is a 10 Hz scanner, which is the rate the modelled hardware runs at.
@export_range(1, 120, 1) var revolution_frames: int = 6:
	set(value):
		revolution_frames = maxi(1, value)

## Where the scanner sits relative to the body origin. Above the hull, so the
## downward fan clears it even before the exclusion below applies.
@export var mount_offset: Vector3 = Vector3(0.0, 0.45, 0.0)

var _azimuth_cursor: int = 0
var _accumulating: PackedVector3Array = PackedVector3Array()
var _last_cloud: PackedVector3Array = PackedVector3Array()
var _last_ray_count: int = 0
var _rays_this_revolution: int = 0
var _pending_revolutions: int = 0
var _continuous: bool = false
var _completed_revolutions: int = 0
var _excluded: Array[RID] = []
var _last_slice_rays: int = 0
var _last_slice_usec: int = 0


func _ready() -> void:
	_excluded = _own_bodies()


## Ask for a fresh full revolution. Calling it while one is in flight queues
## the next rather than restarting the current one, so a request can never
## produce half a cloud.
##
## The queue is capped at one on purpose. "Make sure a fresh revolution
## happens" is the whole meaning of the request, and one pending revolution
## already satisfies it; letting the count grow would turn a mashed key into
## minutes of spinning that the asker cannot tell apart from a single scan.
func request_revolution() -> void:
	_pending_revolutions = mini(_pending_revolutions + 1, MAX_PENDING_REVOLUTIONS)


## Keep revolving until told otherwise. The revolution in flight is finished
## either way; turning this off never truncates a cloud mid-sweep.
func set_continuous(enabled: bool) -> void:
	_continuous = enabled


func is_continuous() -> bool:
	return _continuous


## True while a revolution is actually being swept, which is not the same as
## having work queued: a queued revolution begins on the next physics frame.
func is_scanning() -> bool:
	return _continuous or _pending_revolutions > 0 or _azimuth_cursor > 0


## The most recently completed revolution. Empty until the first one finishes.
func get_last_cloud() -> PackedVector3Array:
	return _last_cloud.duplicate()


## How many rays the last completed revolution actually cast. This is the
## number a gate checks against channels * azimuth_steps; it counts rays cast,
## not points returned, because a beam that reaches nothing is still a beam.
func get_last_ray_count() -> int:
	return _last_ray_count


func get_completed_revolutions() -> int:
	return _completed_revolutions


## Cost of the most recent slice, in microseconds, with the rays it cast. Read
## by the windowed gate to hold the per-frame budget; kept here rather than
## measured from outside because only this node knows where its own sweep began
## and ended.
func get_last_slice_cost() -> Dictionary:
	return {"rays": _last_slice_rays, "microseconds": _last_slice_usec}


func _physics_process(_delta: float) -> void:
	if not (_continuous or _pending_revolutions > 0 or _azimuth_cursor > 0):
		_last_slice_rays = 0
		_last_slice_usec = 0
		return
	_sweep_one_slice()


## One frame's worth of azimuth columns, each a full vertical fan.
##
## The cursor is the only state that decides where the sweep is; the slice
## width is recomputed from azimuth_steps and revolution_frames every frame so
## that changing either export live cannot leave a revolution unfinishable.
func _sweep_one_slice() -> void:
	var space := _space_state()
	if space == null:
		return

	var columns := _columns_per_slice()
	var origin := global_transform * mount_offset
	var basis := global_transform.basis
	var started := Time.get_ticks_usec()
	var cast := 0

	for _column in range(columns):
		if _azimuth_cursor >= azimuth_steps:
			break
		var yaw := TAU * float(_azimuth_cursor) / float(azimuth_steps)
		for channel in range(channels):
			var pitch := _channel_pitch(channel)
			# Local direction, then rotated into the sensor's own frame, so the
			# fan turns with the drone's heading instead of with the world.
			var direction := basis * Vector3(
				cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)
			)
			var query := PhysicsRayQueryParameters3D.create(
				origin, origin + direction * max_range_metres
			)
			query.exclude = _excluded
			cast += 1
			var hit := space.intersect_ray(query)
			if hit.has("position"):
				_accumulating.append(hit["position"])
		_azimuth_cursor += 1

	_rays_this_revolution += cast
	_last_slice_rays = cast
	_last_slice_usec = Time.get_ticks_usec() - started

	if _azimuth_cursor >= azimuth_steps:
		_finish_revolution()


func _finish_revolution() -> void:
	_last_cloud = _accumulating
	_last_ray_count = _rays_this_revolution
	_completed_revolutions += 1
	_accumulating = PackedVector3Array()
	_rays_this_revolution = 0
	_azimuth_cursor = 0
	if _pending_revolutions > 0:
		_pending_revolutions -= 1
	revolution_completed.emit(_last_cloud.duplicate())


## Azimuth columns to cover this frame.
##
## Rounded up, so revolution_frames is a ceiling on how long a revolution takes
## rather than a figure the sweep can overrun: 360 over 6 is exactly 60, but 360
## over 7 is 51.4 and rounding down would need an eighth frame to finish.
func _columns_per_slice() -> int:
	return maxi(1, int(ceil(float(azimuth_steps) / float(revolution_frames))))


## Elevation of one beam, evenly spaced across the vertical field of view.
##
## A single-channel sensor has no spacing to divide, so it looks along the
## middle of the field rather than at its lower edge - which is what dividing
## by channels - 1 would give after a clamp, and would quietly aim a
## one-beam configuration at the floor.
func _channel_pitch(channel: int) -> float:
	var low := minf(vertical_fov_min_degrees, vertical_fov_max_degrees)
	var high := maxf(vertical_fov_min_degrees, vertical_fov_max_degrees)
	if channels <= 1:
		return deg_to_rad((low + high) * 0.5)
	var ratio := float(channel) / float(channels - 1)
	return deg_to_rad(low + (high - low) * ratio)


func _space_state() -> PhysicsDirectSpaceState3D:
	var world := get_world_3d()
	if world == null:
		return null
	return world.direct_space_state


## Every collision body this sensor is mounted inside.
##
## Walks to the root rather than assuming the parent: the sensor is a child of
## the drone body today, but a mast or a gimbal node between them would leave
## the hull unexcluded and every downward beam would stop on it.
func _own_bodies() -> Array[RID]:
	var rids: Array[RID] = []
	var node: Node = self
	while node != null:
		if node is CollisionObject3D:
			rids.append((node as CollisionObject3D).get_rid())
		node = node.get_parent()
	return rids
