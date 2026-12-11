class_name LidarOverlay
extends Node3D
## Runs LidarClusterDetector on each finished scan on a worker thread, keeps the
## result and draws a wireframe box per object. LidarPanel reads the same
## result. Only the newest waiting cloud is kept.

## Emitted when a detection lands.
signal detection_updated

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
	# Don't leave a task (and its cloud) behind.
	if _task_id != -1:
		WorkerThreadPool.wait_for_task_completion(_task_id)
		_task_id = -1


## Nearest first.
func get_clusters() -> Array:
	return _clusters


func get_last_cloud_size() -> int:
	return _last_cloud_size


## Time spent on the worker, not on the main thread. See get_last_reap_cost().
func get_last_detect_usec() -> int:
	return _last_detect_usec


## Used by the tests to check detection really ran on a worker.
func get_last_detect_off_main_thread() -> bool:
	return _last_detect_off_main_thread


## Main-thread cost of collecting a result (including the panel redraw) and the
## physics frame it happened in.
func get_last_reap_cost() -> Dictionary:
	return {"microseconds": _last_reap_usec, "frame": _last_reap_frame}


func get_detection_count() -> int:
	return _detections


## Waiting clouds replaced by a newer one before they were processed.
func get_replaced_cloud_count() -> int:
	return _replaced_clouds


func is_detecting() -> bool:
	return _task_id != -1 or _has_waiting_cloud


func get_ground_height() -> float:
	return _ground_height


func get_ground_found() -> bool:
	return _ground_found


func get_ground_point_count() -> int:
	return _ground_points


## Drops the result and the boxes. A running detection is waited out and
## discarded.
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
	# Measure from the camera lens, where the rays started.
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


## Worker thread. Only touches the mutex-guarded result.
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
	# Vertices are already in world space.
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
