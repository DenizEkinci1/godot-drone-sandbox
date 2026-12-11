class_name LidarSensor
extends Node3D
## A LiDAR that scans what the FPV camera sees: a grid of rays, evenly spaced on
## the image plane, cast from the camera's pose. A scan is spread over several
## physics frames, and over more of them during a landing, when downward rays
## cost more. The drone's own bodies are excluded from every ray.

## Every point of a finished scan, in world space. The array is a copy.
signal scan_completed(points: PackedVector3Array)

const MAX_PENDING_SCANS: int = 1

@export var fpv_rig_path: NodePath

## 128 x 48 is about one degree by two. With fewer rows a far building face
## splits into several objects.
@export_range(1, 1024, 1) var columns: int = 128:
	set(value):
		columns = maxi(1, value)

@export_range(1, 512, 1) var rows: int = 48:
	set(value):
		rows = maxi(1, value)

@export_range(1.0, 1000.0, 1.0) var max_range_metres: float = 120.0

## Physics frames per scan. 6 at 60 Hz is a 10 Hz scan.
@export_range(1, 120, 1) var scan_frames: int = 6:
	set(value):
		scan_frames = maxi(1, value)

## Physics frames per scan during an automatic landing (5 Hz). Six frames would
## push the worst frame of a landing over budget.
@export_range(1, 120, 1) var landing_scan_frames: int = 12:
	set(value):
		landing_scan_frames = maxi(1, value)

var _rig: Node3D = null
var _cursor: int = 0
var _accumulating: PackedVector3Array = PackedVector3Array()
var _last_ray_count: int = 0
var _rays_this_scan: int = 0
var _slices_this_scan: int = 0
var _last_scan_slices: int = 0
var _pending_scans: int = 0
var _key_scan: bool = false
var _landing_scan: bool = false
var _completed_scans: int = 0
var _excluded: Array[RID] = []
var _last_slice_rays: int = 0
var _last_slice_usec: int = 0
var _last_slice_frame: int = -1
var _slice_origin: Vector3 = Vector3.ZERO
var _last_scan_origin: Vector3 = Vector3.ZERO
var _warned_about_rig: bool = false


func _ready() -> void:
	_excluded = _own_bodies()
	_rig = get_node_or_null(fpv_rig_path) as Node3D


## Asks for one full scan. A request during a scan is covered by that scan, so
## mashing the key still gives one scan. A running scan is never restarted.
func request_scan() -> void:
	_pending_scans = mini(_pending_scans + 1, MAX_PENDING_SCANS)


## Continuous scanning has two owners and runs while either wants it: the
## player (scan key held) and the autopilot (during a landing). Turning one off
## never cuts the scan in flight.
func set_key_scan(enabled: bool) -> void:
	_key_scan = enabled


func set_landing_scan(enabled: bool) -> void:
	_landing_scan = enabled


func is_key_scan() -> bool:
	return _key_scan


func is_landing_scan() -> bool:
	return _landing_scan


## The slower of the two rates applies when the key and a landing both scan.
func get_scan_frames() -> int:
	if _landing_scan:
		return maxi(scan_frames, landing_scan_frames)
	return scan_frames


func is_continuous() -> bool:
	return _key_scan or _landing_scan


func is_scanning() -> bool:
	return is_continuous() or _pending_scans > 0 or _cursor > 0


## Rays cast by the last scan, including ones that hit nothing.
func get_last_ray_count() -> int:
	return _last_ray_count


func get_completed_scans() -> int:
	return _completed_scans


func get_last_scan_slice_count() -> int:
	return _last_scan_slices


## The camera position on the last slice. Distances are measured from here.
func get_last_scan_origin() -> Vector3:
	return _last_scan_origin


## Rays, microseconds and physics frame number of the most recent slice. The
## frame that finishes a scan also pays for the scan_completed listeners.
func get_last_slice_cost() -> Dictionary:
	return {
		"rays": _last_slice_rays, "microseconds": _last_slice_usec,
		"frame": _last_slice_frame,
	}


func get_frustum_tangents() -> Vector2:
	if not _rig_is_usable():
		return Vector2.ZERO
	var vertical := tan(deg_to_rad(float(_rig.get("fpv_fov"))) * 0.5)
	var resolution: Vector2i = _rig.get("fpv_resolution")
	var aspect := float(resolution.x) / float(maxi(1, resolution.y))
	return Vector2(vertical * aspect, vertical)


func get_view_transform() -> Transform3D:
	if not _rig_is_usable():
		return global_transform
	return _rig.call("get_view_transform")


func _physics_process(_delta: float) -> void:
	if not is_scanning():
		_last_slice_rays = 0
		_last_slice_usec = 0
		return
	_sweep_one_slice()


## Casts this frame's columns. The slice width is recomputed every frame, so
## changing settings mid-scan can't leave a scan unfinished.
func _sweep_one_slice() -> void:
	var space := _space_state()
	if space == null:
		return
	if not _rig_is_usable():
		return

	var view := get_view_transform()
	var tangents := get_frustum_tangents()
	var origin := view.origin
	_slice_origin = origin
	var width := _columns_per_slice()
	var started := Time.get_ticks_usec()
	var cast := 0

	# One query object reused for every ray; allocating one per ray is slow.
	var query := PhysicsRayQueryParameters3D.new()
	query.exclude = _excluded
	query.from = origin

	for _column in range(width):
		if _cursor >= columns:
			break
		var x := _grid_coordinate(_cursor, columns)
		for row in range(rows):
			var y := _grid_coordinate(row, rows)
			# Camera space looks down -Z; this point is on the image plane one
			# unit ahead.
			var direction := view.basis * Vector3(
				x * tangents.x, y * tangents.y, -1.0
			).normalized()
			query.to = origin + direction * max_range_metres
			cast += 1
			var hit := space.intersect_ray(query)
			if hit.has("position"):
				_accumulating.append(hit["position"])
		_cursor += 1

	_rays_this_scan += cast
	_slices_this_scan += 1
	_last_slice_rays = cast

	if _cursor >= columns:
		_finish_scan()
	_last_slice_usec = Time.get_ticks_usec() - started
	_last_slice_frame = Engine.get_physics_frames()


func _finish_scan() -> void:
	var finished := _accumulating
	_last_ray_count = _rays_this_scan
	_last_scan_slices = _slices_this_scan
	_last_scan_origin = _slice_origin
	_completed_scans += 1
	_accumulating = PackedVector3Array()
	_rays_this_scan = 0
	_slices_this_scan = 0
	_cursor = 0
	if _pending_scans > 0:
		_pending_scans -= 1
	scan_completed.emit(finished)


## Cell centre in -1..1, so the outer rays sit half a cell inside the frustum.
func _grid_coordinate(index: int, count: int) -> float:
	return (float(index) + 0.5) / float(count) * 2.0 - 1.0


## Rounded up, so a scan never needs an extra frame.
func _columns_per_slice() -> int:
	return maxi(1, int(ceil(float(columns) / float(get_scan_frames()))))


func _rig_is_usable() -> bool:
	if _rig != null and is_instance_valid(_rig) and _rig.has_method("get_view_transform"):
		return true
	if not _warned_about_rig:
		_warned_about_rig = true
		push_warning(
			"LidarSensor has no usable FPV rig at %s, so it cannot know what the "
			% str(fpv_rig_path) + "camera sees and does not scan."
		)
	return false


func _space_state() -> PhysicsDirectSpaceState3D:
	var world := get_world_3d()
	if world == null:
		return null
	return world.direct_space_state


## Every collision body above this node, up to the root, so a mount between the
## sensor and the drone doesn't break the exclusion.
func _own_bodies() -> Array[RID]:
	var rids: Array[RID] = []
	var node: Node = self
	while node != null:
		if node is CollisionObject3D:
			rids.append((node as CollisionObject3D).get_rid())
		node = node.get_parent()
	return rids
