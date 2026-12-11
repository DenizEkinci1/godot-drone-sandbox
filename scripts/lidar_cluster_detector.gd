class_name LidarClusterDetector
extends RefCounted
## Groups a LiDAR cloud into objects from the points alone: the lowest large
## horizontal band is removed as ground, the rest is grouped by voxel
## neighbours. Hovering low over a roof makes that roof the ground.

## One object. Geometry only, no class name.
class Cluster extends RefCounted:
	var centre: Vector3
	## Metres.
	var size: Vector3
	## From the sensor to the centre, in metres.
	var distance: float
	var point_count: int
	## World-space points, kept so tests can check a cluster is one object.
	var points: PackedVector3Array

	func _init(
		centre_in: Vector3, size_in: Vector3, distance_in: float,
		points_in: PackedVector3Array
	) -> void:
		centre = centre_in
		size = size_in
		distance = distance_in
		points = points_in
		point_count = points_in.size()

	func to_aabb() -> AABB:
		return AABB(centre - size * 0.5, size)


## Half-thickness of the ground band. Ground hits land at exactly y = 0, so
## this only absorbs float noise. A much wider band would also remove the
## helipad that sits on the ground.
var ground_band_metres: float = 0.15

## Not the minimum, so one stray low point can't drag the ground down.
var ground_percentile: float = 0.05

## Otherwise a scan of a wall would call its lowest points the floor.
var ground_min_share: float = 0.10

## Voxel size for neighbour checks. Smaller values split far building faces
## into strips; larger ones merge small objects into their neighbours. Even at
## 2 m, a car within about 2-3.5 m of a wall joins the wall.
var cluster_voxel_metres: float = 2.0

## The sensor has no noise, and far small objects only get a few rays.
var min_cluster_points: int = 4

## Nearest first, capped for the panel.
var max_clusters: int = 16

var _last_ground_points: int = 0
var _last_ground_height: float = 0.0
var _last_ground_found: bool = false


func get_last_ground_point_count() -> int:
	return _last_ground_points


func get_last_ground_height() -> float:
	return _last_ground_height


func get_last_ground_found() -> bool:
	return _last_ground_found


## sensor_origin only affects distances and ordering, not grouping. Pass
## LidarSensor.get_last_scan_origin().
func detect(points: PackedVector3Array, sensor_origin: Vector3) -> Array[Cluster]:
	var result: Array[Cluster] = []
	var standing := remove_ground(points)
	if standing.is_empty():
		return result
	return _cluster(standing, sensor_origin)


## Returns the points that aren't ground. Public so tests can check point by
## point.
func remove_ground(points: PackedVector3Array) -> PackedVector3Array:
	_last_ground_points = 0
	_last_ground_height = 0.0
	_last_ground_found = false
	if points.is_empty():
		return points

	var heights := PackedFloat32Array()
	heights.resize(points.size())
	for index in range(points.size()):
		heights[index] = points[index].y
	var sorted := Array(heights)
	sorted.sort()

	var slot := clampi(
		int(floor(ground_percentile * float(sorted.size()))), 0, sorted.size() - 1
	)
	var candidate: float = sorted[slot]

	var in_band := 0
	for height in sorted:
		if absf(float(height) - candidate) <= ground_band_metres:
			in_band += 1
	if float(in_band) < ground_min_share * float(points.size()):
		# No large low surface in view, so nothing is ground.
		return points

	_last_ground_found = true
	_last_ground_height = candidate
	var standing := PackedVector3Array()
	for point in points:
		if absf(point.y - candidate) <= ground_band_metres:
			_last_ground_points += 1
		else:
			standing.append(point)
	return standing


## Voxel grid instead of pairwise distances (which would be quadratic). All 26
## neighbouring cells count, so unevenly sampled faces still join up.
func _cluster(points: PackedVector3Array, sensor_origin: Vector3) -> Array[Cluster]:
	var edge: float = maxf(0.01, cluster_voxel_metres)
	var cells := {}
	for index in range(points.size()):
		var point := points[index]
		var key := Vector3i(
			int(floor(point.x / edge)), int(floor(point.y / edge)), int(floor(point.z / edge))
		)
		if not cells.has(key):
			cells[key] = PackedInt32Array()
		var bucket: PackedInt32Array = cells[key]
		bucket.append(index)
		cells[key] = bucket

	var visited := {}
	var groups: Array[PackedInt32Array] = []
	for key in cells:
		if visited.has(key):
			continue
		# Iterative flood fill; recursion could run out of stack.
		var queue: Array[Vector3i] = [key]
		visited[key] = true
		var members := PackedInt32Array()
		while not queue.is_empty():
			var cell: Vector3i = queue.pop_back()
			members.append_array(cells[cell])
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					for dz in range(-1, 2):
						if dx == 0 and dy == 0 and dz == 0:
							continue
						var neighbour := cell + Vector3i(dx, dy, dz)
						if cells.has(neighbour) and not visited.has(neighbour):
							visited[neighbour] = true
							queue.append(neighbour)
		if members.size() >= min_cluster_points:
			groups.append(members)

	var clusters: Array[Cluster] = []
	for members in groups:
		var low := points[members[0]]
		var high := low
		for index in members:
			var point := points[index]
			low = Vector3(minf(low.x, point.x), minf(low.y, point.y), minf(low.z, point.z))
			high = Vector3(maxf(high.x, point.x), maxf(high.y, point.y), maxf(high.z, point.z))
		var centre := (low + high) * 0.5
		var member_points := PackedVector3Array()
		member_points.resize(members.size())
		for slot in range(members.size()):
			member_points[slot] = points[members[slot]]
		clusters.append(Cluster.new(
			centre, high - low, sensor_origin.distance_to(centre), member_points
		))

	clusters.sort_custom(func(a: Cluster, b: Cluster) -> bool:
		return a.distance < b.distance
	)
	if clusters.size() > max_clusters:
		clusters.resize(max_clusters)
	return clusters
