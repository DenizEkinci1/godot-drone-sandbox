class_name LidarOverlay
extends Node3D
##
## Runs the detector on each finished scan, keeps the result, and draws
## one wireframe box per object in the world.
##
## It is the holder as well as the 3D renderer, the way DetectionHistory holds
## sightings that DetectionHistoryPanel only draws: lidar_panel.gd reads its
## clusters rather than detecting again, so the list on the HUD and the boxes in
## the world can never disagree about what was found.
##
## Detection runs on a WorkerThreadPool thread, not in the frame. The first
## version ran it synchronously inside the physics step the scan finished in,
## and that frame paid for the slice AND the whole detection: an independent
## review measured 11.05 ms for it while scanning continuously, and the
## discovery that followed measured the worst LiDAR frame at 7.1-9.1 ms
## synchronous against 2.7-4.6 ms on a worker (records 32-35, real window).
## The pattern is fpv_camera_rig.gd's PNG encode: the result is written under a
## mutex, the main thread collects it on a later physics frame, and the task is
## reaped with wait_for_task_completion so its record - and the cloud bound into
## it - is not held for the life of the run.
##
## One scan's cloud may wait while a detection is running, and only one: a
## newer cloud replaces it. The work therefore cannot queue up faster than it
## drains, and the scan that finished LAST is always the one detected last, so
## the boxes left on screen when scanning stops describe the final scan rather
## than the one before it.
##
## Redrawn once per detection, not once per frame. The cluster set only changes
## when a detection lands - about every six frames while scanning, and never
## while idle - so rebuilding the line mesh on a frame timer would be work with
## nothing to show for it.
##
## The boxes are drawn with ImmediateMesh lines and an unshaded material, so
## they read the same against a bright roof and a dark wall and cost no lighting
## work. A box whose depth is zero - which is what an axis-aligned building face
## honestly measures, since the rays that sampled it are coplanar - draws as a
## flat rectangle rather than being padded out to look solid.
##
## The detector's tuning lives in lidar_cluster_detector.gd and nowhere else;
## each detection makes a fresh detector with those values. A fresh one per
## task also means no detector state is ever shared between threads.

## Emitted after a detection has landed, so the panel can redraw.
signal detection_updated

## The sensor to listen to.
@export var sensor_path: NodePath

@export var box_color: Color = Color(0.35, 0.85, 1.0, 0.9)

const DetectorScript := preload("res://scripts/lidar_cluster_detector.gd")

var _sensor: Node = null
var _mesh_instance: MeshInstance3D = null
var _mesh: ImmediateMesh = null
var _clusters: Array = []
var _last_cloud_size: int = 0
var _last_detect_usec: int = 0
var _last_detect_off_main_thread: bool = false
var _ground_found: bool = false
var _ground_height: float = 0.0
var _ground_points: int = 0
var _detections: int = 0

var _task_id: int = -1
var _result_mutex := Mutex.new()
var _result: Dictionary = {}
var _waiting_cloud: PackedVector3Array = PackedVector3Array()
var _waiting_origin: Vector3 = Vector3.ZERO
var _has_waiting_cloud: bool = false
var _replaced_clouds: int = 0

var _last_reap_usec: int = 0
var _last_reap_frame: int = -1


func _ready() -> void:
	_build_mesh()
	_sensor = get_node_or_null(sensor_path)
	if is_instance_valid(_sensor) and _sensor.has_signal("scan_completed"):
		_sensor.connect("scan_completed", _on_scan_completed)


func _exit_tree() -> void:
	# Leaving the tree with a task in flight would strand its record and the
	# cloud bound into it.
	if _task_id != -1:
		WorkerThreadPool.wait_for_task_completion(_task_id)
		_task_id = -1


## The objects found in the most recent detection, nearest first.
func get_clusters() -> Array:
	return _clusters


func get_last_cloud_size() -> int:
	return _last_cloud_size


## Microseconds the last detect() took on its worker. This is NOT a frame cost
## - it runs off the main thread; get_last_reap_cost() is the part that is.
func get_last_detect_usec() -> int:
	return _last_detect_usec


## Whether the last detection really ran off the main thread. Read by the gate,
## so "detection runs outside the frame" is measured rather than assumed.
func get_last_detect_off_main_thread() -> bool:
	return _last_detect_off_main_thread


## What collecting a finished detection cost the main thread - taking the result,
## rebuilding the boxes, and the panel's redraw that the signal triggers - and
## the physics frame it was paid in. Zero on frames with nothing to collect.
func get_last_reap_cost() -> Dictionary:
	return {"microseconds": _last_reap_usec, "frame": _last_reap_frame}


## Detections that have landed since the start.
func get_detection_count() -> int:
	return _detections


## Clouds that waited for a running detection and were replaced by a newer one
## before it finished.
func get_replaced_cloud_count() -> int:
	return _replaced_clouds


## True while a detection is running or a cloud is waiting for one.
func is_detecting() -> bool:
	return _task_id != -1 or _has_waiting_cloud


func get_ground_height() -> float:
	return _ground_height


func get_ground_found() -> bool:
	return _ground_found


func get_ground_point_count() -> int:
	return _ground_points


## Forget the last result and erase the boxes. A detection still running is
## waited out and discarded, so it cannot repaint what was just cleared.
func clear() -> void:
	if _task_id != -1:
		WorkerThreadPool.wait_for_task_completion(_task_id)
		_task_id = -1
	_result_mutex.lock()
	_result = {}
	_result_mutex.unlock()
	_has_waiting_cloud = false
	_waiting_cloud = PackedVector3Array()
	_clusters = []
	_last_cloud_size = 0
	_redraw()
	detection_updated.emit()


func _physics_process(_delta: float) -> void:
	_last_reap_usec = 0
	if _task_id == -1 or not WorkerThreadPool.is_task_completed(_task_id):
		return
	var started := Time.get_ticks_usec()
	WorkerThreadPool.wait_for_task_completion(_task_id)
	_task_id = -1
	_result_mutex.lock()
	var landed := _result
	_result = {}
	_result_mutex.unlock()
	if _has_waiting_cloud:
		_has_waiting_cloud = false
		_start_detection(_waiting_cloud, _waiting_origin)
		_waiting_cloud = PackedVector3Array()
	if not landed.is_empty():
		_clusters = landed["clusters"]
		_last_cloud_size = int(landed["cloud_size"])
		_last_detect_usec = int(landed["microseconds"])
		_last_detect_off_main_thread = bool(landed["off_main_thread"])
		_ground_found = bool(landed["ground_found"])
		_ground_height = float(landed["ground_height"])
		_ground_points = int(landed["ground_points"])
		_detections += 1
		_redraw()
		detection_updated.emit()
	_last_reap_usec = Time.get_ticks_usec() - started
	_last_reap_frame = Engine.get_physics_frames()


func _on_scan_completed(points: PackedVector3Array) -> void:
	# Distances are measured from where the rays were cast - the camera lens -
	# not from this sensor node, which sits at the hull centre about half a
	# metre behind it.
	var origin := global_transform.origin
	if is_instance_valid(_sensor) and _sensor.has_method("get_last_scan_origin"):
		origin = _sensor.call("get_last_scan_origin")
	if _task_id != -1:
		if _has_waiting_cloud:
			_replaced_clouds += 1
		_waiting_cloud = points
		_waiting_origin = origin
		_has_waiting_cloud = true
		return
	_start_detection(points, origin)


func _start_detection(points: PackedVector3Array, origin: Vector3) -> void:
	_task_id = WorkerThreadPool.add_task(_detect_on_worker.bind(points, origin))


## Runs on a worker thread. Touches nothing of this node but the mutex-guarded
## result: the detector is made here, used here and dropped here.
func _detect_on_worker(points: PackedVector3Array, origin: Vector3) -> void:
	var started := Time.get_ticks_usec()
	var detector = DetectorScript.new()
	var clusters: Array = detector.detect(points, origin)
	var landed := {
		"clusters": clusters,
		"cloud_size": points.size(),
		"microseconds": Time.get_ticks_usec() - started,
		"off_main_thread": OS.get_thread_caller_id() != OS.get_main_thread_id(),
		"ground_found": detector.get_last_ground_found(),
		"ground_height": detector.get_last_ground_height(),
		"ground_points": detector.get_last_ground_point_count(),
	}
	_result_mutex.lock()
	_result = landed
	_result_mutex.unlock()


func _build_mesh() -> void:
	_mesh = ImmediateMesh.new()
	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "ClusterBoxes"
	_mesh_instance.mesh = _mesh
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.disable_receive_shadows = true
	_mesh_instance.material_override = material
	# Lines are drawn in world space, so the instance must not add a transform
	# of its own on top of the vertices.
	_mesh_instance.top_level = true
	add_child(_mesh_instance)


func _redraw() -> void:
	if _mesh == null:
		return
	_mesh.clear_surfaces()
	if _clusters.is_empty():
		return
	_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	for cluster in _clusters:
		_add_box_edges(cluster.to_aabb())
	_mesh.surface_end()


## The twelve edges of one box.
func _add_box_edges(box: AABB) -> void:
	var low := box.position
	var high := box.position + box.size
	var corners: Array[Vector3] = [
		Vector3(low.x, low.y, low.z), Vector3(high.x, low.y, low.z),
		Vector3(high.x, low.y, high.z), Vector3(low.x, low.y, high.z),
		Vector3(low.x, high.y, low.z), Vector3(high.x, high.y, low.z),
		Vector3(high.x, high.y, high.z), Vector3(low.x, high.y, high.z),
	]
	# Bottom ring, top ring, then the four uprights.
	var edges: Array[Vector2i] = [
		Vector2i(0, 1), Vector2i(1, 2), Vector2i(2, 3), Vector2i(3, 0),
		Vector2i(4, 5), Vector2i(5, 6), Vector2i(6, 7), Vector2i(7, 4),
		Vector2i(0, 4), Vector2i(1, 5), Vector2i(2, 6), Vector2i(3, 7),
	]
	for edge in edges:
		_mesh.surface_set_color(box_color)
		_mesh.surface_add_vertex(corners[edge.x])
		_mesh.surface_set_color(box_color)
		_mesh.surface_add_vertex(corners[edge.y])
