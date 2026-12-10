class_name LidarSensor
extends Node3D
##
## A forward-looking LiDAR that scans exactly what the FPV camera sees.
##
## It casts a grid of rays across the onboard camera's own field of view, from
## the camera's own position, along the camera's own view direction - so when
## the camera tilts with the Up/Down keys, the scan tilts with it, and what is
## behind the drone is never scanned. That is the solid-state, camera-aligned
## kind of unit a real drone sensor head carries, and it is what the user
## asked for after trying the first version in the field: "sadece kameranın
## gördüğü yeri yapması gerekmiyor mu". The first version was a 360-degree
## spinning scanner; with a 120 m range in a world about 200 m across it saw
## most of the map from the middle, behind the drone included.
##
## The view is READ from the FPV rig, never copied: its pose comes from
## FpvCameraRig.get_view_transform(), the same method the onboard camera itself
## is posed from, and its field of view and aspect from the rig's fpv_fov and
## fpv_resolution. Change the camera and the scan follows. A second copy of the
## pose formula would drift from the first the moment one of them was edited.
##
## The grid is evenly spaced in the IMAGE PLANE, not in angle, so each ray
## corresponds to a pixel position the camera actually draws. 128 columns by
## 48 rows across the camera's 95-degree vertical and ~125.5-degree horizontal
## field is about one degree by two. Measured at the reference pose (test record
## 26) the scan sees 19, 16, 6 and 9 distinct objects at headings 0, 90, 180 and
## 270 - where the spinning version saw 25 regardless of heading.
##
## A scan is spread over scan_frames physics frames, one slice of columns per
## frame. Six frames at 60 Hz is a 10 Hz scan, which is the rate solid-state
## units of this class run at, and it keeps any single frame from paying for
## all 6144 rays. Each slice is cast from the pose the camera has on that frame,
## so the drone genuinely moves during a scan and that distortion is kept rather
## than hidden.
##
## An automatic landing's scan is spread over landing_scan_frames instead -
## twelve, a 5 Hz scan. The landing looks straight down from close to the
## ground, and there each ray costs two to three times what it does at the pose
## the 6-frame rate was measured at: 6 frames put the landing's worst frame at
## 7.2-8.8 ms against a 6.0 ms budget, 12 put it at 4.2-5.3 ms (Faz 2, records
## 118-122). Half the rate still sees an obstacle within a fifth of a second.
## When the key and a landing both want scanning, the slower rate applies, as
## it is the landing's frame budget that the faster one would break.
##
## The drone's own hull is excluded from every ray. A ray cast from above the
## body and aimed down strikes its own collider - measured, the very first
## probe from 25 m returned "Drone @ 23.2m" and nothing else. From today's lens,
## which sits inside the hull collider, a ray would pass out of the hull anyway
## (rays starting inside a shape do not hit it by default), but the exclusion
## keeps the hull out wherever the camera is mounted. Every owning
## CollisionObject3D is found by walking up the tree, so remounting this node
## cannot silently break it.
##
## This node answers what it saw. It does not decide what the points mean:
## grouping them into objects is lidar_cluster_detector.gd's job, and nothing
## here reads the name of what a ray struck.

## Emitted when a full scan finishes, with every point it collected in world
## space. The array is a fresh copy, so a consumer may keep it.
signal scan_completed(points: PackedVector3Array)

## How many scans may be queued at once. See request_scan().
const MAX_PENDING_SCANS: int = 1

## The FPV rig whose view this scans. Its pose, field of view and aspect are
## read every frame.
@export var fpv_rig_path: NodePath

## Grid across the camera's field of view. 128 x 48 is about one degree by two;
## 128 x 32 was measured too sparse vertically to join a building face into one
## object at heading 90 (test record 26).
@export_range(1, 1024, 1) var columns: int = 128:
	set(value):
		columns = maxi(1, value)

@export_range(1, 512, 1) var rows: int = 48:
	set(value):
		rows = maxi(1, value)

## Beyond this, a beam returns nothing. 120 m covers this world's far side.
@export_range(1.0, 1000.0, 1.0) var max_range_metres: float = 120.0

## Physics frames one scan is spread over. Six at 60 Hz is a 10 Hz scan.
@export_range(1, 120, 1) var scan_frames: int = 6:
	set(value):
		scan_frames = maxi(1, value)

## Physics frames one scan is spread over while an automatic landing asks for
## scanning. Twelve at 60 Hz is a 5 Hz scan; see the class notes for why.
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


## Ask for a full scan. It never restarts a scan in flight, so a request can
## never produce half a cloud.
##
## A request made while a scan is already in flight is satisfied by THAT scan:
## the pending count is spent when a scan finishes, and it is capped at one, so
## the second request finds it already full. Two taps within one scan (about
## 100 ms at the shipped rate) therefore give one scan, not two - measured, five
## requests in a row give one. The cap is deliberate: letting the count grow
## would turn a mashed key into seconds of scanning that the asker cannot tell
## apart from a single one.
func request_scan() -> void:
	_pending_scans = mini(_pending_scans + 1, MAX_PENDING_SCANS)


## Continuous scanning has two independent owners, and the sensor scans while
## EITHER wants it. The player holds the scan key; the autopilot scans for the
## whole of an automatic landing, to check the landing zone. One flag shared by
## both would let a released key stop the landing's own scanning, or a finished
## landing stop a scan the player is still holding. Turning an owner's request
## off never truncates the scan in flight.

## The player's request: true while the scan key is held.
func set_key_scan(enabled: bool) -> void:
	_key_scan = enabled


## The autopilot's request: true while an automatic landing runs.
func set_landing_scan(enabled: bool) -> void:
	_landing_scan = enabled


func is_key_scan() -> bool:
	return _key_scan


func is_landing_scan() -> bool:
	return _landing_scan


## Physics frames the scan now being swept is spread over: scan_frames, or
## landing_scan_frames while a landing asks for scanning, whichever is slower.
func get_scan_frames() -> int:
	if _landing_scan:
		return maxi(scan_frames, landing_scan_frames)
	return scan_frames


## Whether anyone is asking for continuous scanning.
func is_continuous() -> bool:
	return _key_scan or _landing_scan


## True while a scan is actually being swept or is queued to start on the next
## physics frame.
func is_scanning() -> bool:
	return is_continuous() or _pending_scans > 0 or _cursor > 0


## How many rays the last completed scan actually cast. This is the number a
## gate checks against columns * rows; it counts rays cast, not points returned,
## because a beam that reaches nothing is still a beam.
func get_last_ray_count() -> int:
	return _last_ray_count


func get_completed_scans() -> int:
	return _completed_scans


## How many physics frames the last completed scan was swept over - one slice
## is one frame. A gate checks it against get_scan_frames().
func get_last_scan_slice_count() -> int:
	return _last_scan_slices


## Where the last completed scan was cast from - the camera's position on its
## final slice. This is the point a reported distance is measured from; the
## node's own origin is the hull centre, about half a metre behind the lens.
func get_last_scan_origin() -> Vector3:
	return _last_scan_origin


## What the most recent physics frame cost the main thread here: the rays it
## cast, the microseconds, and which physics frame it was. On the frame a scan
## finishes, the cost includes handing the cloud on - the signal and whatever
## its listeners do synchronously - because that is paid in this frame too.
## The frame number lets a caller sampling from outside attribute each cost to
## exactly one physics frame, however its own frames line up with them.
func get_last_slice_cost() -> Dictionary:
	return {
		"rays": _last_slice_rays, "microseconds": _last_slice_usec,
		"frame": _last_slice_frame,
	}


## The camera's field of view as this sensor sees it: the tangents of the half
## angles, horizontal then vertical. Read by the gates, so they check against
## the same frustum this node casts into rather than re-deriving it.
func get_frustum_tangents() -> Vector2:
	if not _rig_is_usable():
		return Vector2.ZERO
	var vertical := tan(deg_to_rad(float(_rig.get("fpv_fov"))) * 0.5)
	var resolution: Vector2i = _rig.get("fpv_resolution")
	var aspect := float(resolution.x) / float(maxi(1, resolution.y))
	return Vector2(vertical * aspect, vertical)


## The camera pose this sensor scans from, exactly as the camera is posed.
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


## One frame's worth of columns, each a full vertical line of rays.
##
## The column width is recomputed every frame from columns and get_scan_frames(),
## so changing an export live, or a landing starting or ending mid-scan, cannot
## leave a scan unfinishable.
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

	# One query for the whole slice, re-aimed per ray. Creating one per ray
	# allocated 1024 objects a frame and was 26% of the slice's cost, for the
	# same points (record 48) - and the slice is what a held key pays for every
	# frame (records 46 and 49).
	var query := PhysicsRayQueryParameters3D.new()
	query.exclude = _excluded
	query.from = origin

	for _column in range(width):
		if _cursor >= columns:
			break
		var x := _grid_coordinate(_cursor, columns)
		for row in range(rows):
			var y := _grid_coordinate(row, rows)
			# Camera space looks down -Z. The point (x*tan_h, y*tan_v, -1) is on
			# the image plane one unit in front of the lens; normalising it gives
			# the ray through that pixel.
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


## Position of cell index across a grid of count cells, in -1..1, at the cell's
## centre. Centres rather than edges, so the outermost rays sit half a cell in
## from the frustum boundary instead of on it.
func _grid_coordinate(index: int, count: int) -> float:
	return (float(index) + 0.5) / float(count) * 2.0 - 1.0


## Columns to cover this frame.
##
## Rounded up, so the frame count is a ceiling on how long a scan takes rather than
## a figure the sweep can overrun: 128 over 6 is 21.3, and rounding down would
## need a seventh frame to finish.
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
