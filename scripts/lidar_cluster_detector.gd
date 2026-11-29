class_name LidarClusterDetector
extends RefCounted
##
## Turns a LiDAR point cloud into objects, using nothing but the points.
##
## Two stages. First the ground is estimated from the cloud itself and removed;
## measured in this scene with the first, spinning version of the sensor,
## 43.4% of the returns were ground (test record 1), and clustering without removing them yields one blob containing
## the whole world. Then what is left is grouped by proximity, and each group
## is reported with its bounding box, its centre, its distance and its size.
##
## It never asks what a point belongs to. The sensor knows which collider a ray
## struck and deliberately does not pass it on: a detector that read collider
## names would be reporting the scene graph, not the sensor, and would be
## perfect for exactly the reason that makes it worthless. Node names are used
## only by the gates, to build their own ground truth to measure this against.
##
## Why the ground is "the lowest extensive horizontal band" and not "the
## horizontal surfaces". This world's roofs are horizontal too, and three of
## them carry landing pads at 12, 20 and 34 m; removing horizontal surfaces as
## a class would erase them. Taking a band around the dominant LOW plane keeps
## them, with one consequence worth stating: a drone directly above a roof,
## close enough that the roof is the lowest extensive surface in view, has that
## roof removed as ground. That is the honest answer rather than a bug - from
## up there the roof is the floor - but it does mean the roof stops being
## reported as an object while you hover over it.

## One detected object. Geometry only: there is no name or class field, and
## adding one would be a change to what this phase promised.
class Cluster extends RefCounted:
	## Centre of the bounding box, in world space.
	var centre: Vector3
	## Full extent of the bounding box, in metres.
	var size: Vector3
	## Distance from the sensor to the centre, in metres.
	var distance: float
	## How many returns formed it. A caller sorting by confidence sorts by this.
	var point_count: int
	## The returns themselves, in world space. Kept so a gate can say which
	## object each of them came from and so measure whether a cluster is ONE
	## thing; a box alone cannot answer that, since boxes of neighbouring
	## objects overlap.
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

	## The box, for a consumer that draws it.
	func to_aabb() -> AABB:
		return AABB(centre - size * 0.5, size)


## Half-thickness of the band removed around the estimated ground plane.
##
## The ground is a WorldBoundaryShape3D and every ground return measured lands
## at exactly y = 0.0000, so the band has no sensor spread to absorb; it only
## has to swallow float noise. 0.15 m removes 100% of the ground points and
## 0.6% of the rest (test record 28). The first value, 0.60 m, removed no more
## ground but took 13.2% of the real objects' points with it - and erased the
## helipad that lies on the ground, whose deck stands above this band.
var ground_band_metres: float = 0.15

## Which height in the sorted cloud is taken as the ground candidate. The fifth
## percentile rather than the minimum, so one stray low return cannot drag the
## estimate below the surface and leave the whole ground standing.
var ground_percentile: float = 0.05

## The band has to hold at least this share of the cloud to count as ground.
## Without it, a sensor aimed at a wall with no ground in view would delete its
## lowest few points and call them a floor.
var ground_min_share: float = 0.10

## Edge of the voxel that decides whether two points are neighbours.
##
## 2.0 m, measured against ground truth (records 27 and 36). At 1.5 m the rays'
## spacing on a far building face left gaps wider than a voxel, the face split
## into strips, and one building filled the panel five times over. 2.0 halves
## that splitting and represents the most bodies; 3.0 ends it but swallows
## small objects into their neighbours. The cost of 2.0 is a known limit: a
## car parked within about 2-3.5 m of a wall joins that wall's cluster (Car2
## and Car4 in this scene), while a car standing clear of anything gets its own
## cluster at 10, 15, 20 and 30 m (record 31).
var cluster_voxel_metres: float = 2.0

## Groups smaller than this are dropped. 4, not more: the simulated sensor has
## no noise, so four returns are real geometry, and a small object far away
## only ever receives a handful of rays.
var min_cluster_points: int = 4

## Reported NEAREST first, and capped so a panel has a bound. Nearest first
## because the nearest object is the one a pilot has to act on; ordering by
## point count put whichever building filled the view at the top, several
## times, and pushed small near objects off the list.
var max_clusters: int = 16

var _last_ground_points: int = 0
var _last_ground_height: float = 0.0
var _last_ground_found: bool = false


## Points removed as ground by the most recent detect() call.
func get_last_ground_point_count() -> int:
	return _last_ground_points


## Estimated ground height from the most recent detect() call. Only meaningful
## when get_last_ground_found() is true.
func get_last_ground_height() -> float:
	return _last_ground_height


## Whether the most recent call found a dominant low plane at all.
func get_last_ground_found() -> bool:
	return _last_ground_found


## Group a cloud into objects, as seen from sensor_origin.
##
## sensor_origin is where distances are measured from: each cluster's
## reported distance, and so the nearest-first order and which clusters survive
## the max_clusters cap. It does not filter or weight the points, so it cannot
## change how the cloud is grouped - only how the groups are ranked. Pass the
## point the rays were actually cast from (LidarSensor.get_last_scan_origin()).
func detect(points: PackedVector3Array, sensor_origin: Vector3) -> Array[Cluster]:
	var result: Array[Cluster] = []
	var standing := remove_ground(points)
	if standing.is_empty():
		return result
	return _cluster(standing, sensor_origin)


## Drop the band around the dominant low plane, and return what is left.
##
## Public so a gate can measure the removal POINT BY POINT - which of the points
## it knows to be ground were taken, and which of the points it knows are not
## ground were taken with them. A count alone cannot tell those apart: a
## detector that removed everything would pass a count.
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
		# No dominant low surface in view. Removing anything here would be
		# inventing a floor out of whichever points happen to be lowest.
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


## Group by voxel adjacency.
##
## A voxel grid rather than pairwise distances: this runs on a few thousand
## points every scan, and the pairwise form is quadratic. Neighbours are
## the 26 surrounding cells, so a face sampled unevenly across a scan
## still joins up instead of splitting into stripes.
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
		# Breadth-first over occupied neighbours, iterative because a recursive
		# flood fill on a few thousand cells can exhaust the script stack.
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
