class_name LidarOverlay
extends Node3D
##
## Runs the detector on each finished revolution, keeps the result, and draws
## one wireframe box per object in the world.
##
## It is the holder as well as the 3D renderer, the way DetectionHistory holds
## sightings that DetectionHistoryPanel only draws: lidar_panel.gd reads its
## clusters rather than detecting again, so the list on the HUD and the boxes in
## the world can never disagree about what was found.
##
## Redrawn once per revolution, not once per frame. The cluster set only changes
## when a revolution finishes - about every six frames while scanning, and never
## while idle - so rebuilding the line mesh on a frame timer would be work with
## nothing to show for it.
##
## The boxes are drawn with ImmediateMesh lines and an unshaded material, so
## they read the same against a bright roof and a dark wall and cost no lighting
## work. A box whose depth is zero - which is what an axis-aligned building face
## honestly measures, since the rays that sampled it are coplanar - draws as a
## flat rectangle rather than being padded out to look solid.

## Emitted after a revolution has been detected, so the panel can redraw.
signal detection_updated

## The sensor to listen to.
@export var sensor_path: NodePath

@export var box_color: Color = Color(0.35, 0.85, 1.0, 0.9)
@export_range(0.0, 1.0, 0.01) var ground_band_metres: float = 0.60:
	set(value):
		ground_band_metres = value
		_detector.ground_band_metres = value

@export_range(0.1, 10.0, 0.1) var cluster_voxel_metres: float = 1.50:
	set(value):
		cluster_voxel_metres = value
		_detector.cluster_voxel_metres = value

const DetectorScript := preload("res://scripts/lidar_cluster_detector.gd")

var _detector = DetectorScript.new()
var _sensor: Node = null
var _mesh_instance: MeshInstance3D = null
var _mesh: ImmediateMesh = null
var _clusters: Array = []
var _last_cloud_size: int = 0
var _last_detect_usec: int = 0


func _ready() -> void:
	_build_mesh()
	_detector.ground_band_metres = ground_band_metres
	_detector.cluster_voxel_metres = cluster_voxel_metres
	_sensor = get_node_or_null(sensor_path)
	if _sensor != null and _sensor.has_signal("revolution_completed"):
		_sensor.connect("revolution_completed", _on_revolution_completed)


## The objects found in the most recent revolution, largest first.
func get_clusters() -> Array:
	return _clusters


func get_last_cloud_size() -> int:
	return _last_cloud_size


## Microseconds the last detect() took. Read by the gate; detection runs once
## per revolution rather than per frame, so this is not a frame cost.
func get_last_detect_usec() -> int:
	return _last_detect_usec


func get_ground_height() -> float:
	return _detector.get_last_ground_height()


func get_ground_found() -> bool:
	return _detector.get_last_ground_found()


func get_ground_point_count() -> int:
	return _detector.get_last_ground_point_count()


## Forget the last result and erase the boxes.
func clear() -> void:
	_clusters = []
	_last_cloud_size = 0
	_redraw()
	detection_updated.emit()


func _on_revolution_completed(points: PackedVector3Array) -> void:
	var origin := global_transform.origin
	if _sensor is Node3D:
		origin = (_sensor as Node3D).global_transform.origin
	var started := Time.get_ticks_usec()
	_clusters = _detector.detect(points, origin)
	_last_detect_usec = Time.get_ticks_usec() - started
	_last_cloud_size = points.size()
	_redraw()
	detection_updated.emit()


func _build_mesh() -> void:
	_mesh = ImmediateMesh.new()
	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "ClusterBoxes"
	_mesh_instance.mesh = _mesh
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	# Lines are drawn in world space, so the instance must not add a transform
	# of its own on top of the vertices.
	material.disable_receive_shadows = true
	_mesh_instance.material_override = material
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
