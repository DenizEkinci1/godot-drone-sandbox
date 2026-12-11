class_name LandingZoneMonitor
extends Node
## Checks the landing zone with the LiDAR during an automatic landing and
## reports anything standing on the pad. The deck height is measured from the
## cloud, since the target ray can hit the roof of a car on the pad. It also
## keeps the landing scan on for exactly as long as a landing runs.

## Emitted for every scan that finds the zone blocked.
signal zone_obstructed(obstacle_points: int)

@export var sensor_path: NodePath
@export var autopilot_path: NodePath

## The pad's 7 m radius plus 1 m for the drone.
@export_range(1.0, 50.0, 0.5) var zone_radius_metres: float = 8.0
## Height above the deck that counts as an obstacle.
@export_range(0.05, 5.0, 0.05) var lift_metres: float = 0.3
## Same as the detector's smallest cluster; the simulated sensor has no noise.
@export_range(1, 100, 1) var min_obstacle_points: int = 4

## Radius around the target searched for the deck. The target can be up to
## about 1.7 m off-centre, so 4.5 m keeps the search on the 7 m pad.
@export_range(0.5, 20.0, 0.5) var deck_radius_metres: float = 4.5
## How flat a surface must be to count as the deck.
@export_range(0.01, 1.0, 0.01) var deck_band_metres: float = 0.15
@export_range(1, 100, 1) var min_deck_points: int = 4

var _sensor: Node = null
var _autopilot: Node = null
var _last: Dictionary = {}
var _verdicts: int = 0
var _watching: bool = false


func _ready() -> void:
	_sensor = get_node_or_null(sensor_path)
	_autopilot = get_node_or_null(autopilot_path)
	if is_instance_valid(_sensor) and _sensor.has_signal("scan_completed"):
		_sensor.connect("scan_completed", _on_scan_completed)
	if is_instance_valid(_autopilot):
		if _autopilot.has_signal("state_changed"):
			_autopilot.connect("state_changed", _on_autopilot_state_changed)
		if _autopilot.has_method("report_zone_obstructed"):
			zone_obstructed.connect(Callable(_autopilot, "report_zone_obstructed"))


func is_watching() -> bool:
	return _watching


## The last verdict from assess(), or {} if there is none.
func get_last_verdict() -> Dictionary:
	return _last


func get_verdict_count() -> int:
	return _verdicts


## Forgets the last verdict.
func clear() -> void:
	_last = {}


## Judges one cloud around centre. Pure, so tests can feed it exact clouds.
## Returns {judged, deck, obstacle_points, zone_points, obstructed}; nothing
## else means anything when judged is false (no deck found).
func assess(points: PackedVector3Array, centre: Vector3) -> Dictionary:
	var zone_sq := zone_radius_metres * zone_radius_metres
	var deck_sq := deck_radius_metres * deck_radius_metres
	var zone_heights := PackedFloat32Array()
	var deck_heights := PackedFloat32Array()
	for point in points:
		var dx := point.x - centre.x
		var dz := point.z - centre.z
		var distance_sq := dx * dx + dz * dz
		if distance_sq > zone_sq:
			continue
		zone_heights.append(point.y)
		if distance_sq <= deck_sq:
			deck_heights.append(point.y)

	var deck := _lowest_dense_height(deck_heights)
	if is_inf(deck):
		return {
			"judged": false, "deck": 0.0, "obstacle_points": 0,
			"zone_points": zone_heights.size(), "obstructed": false,
		}
	var limit := deck + lift_metres
	var above := 0
	for height in zone_heights:
		if height > limit:
			above += 1
	return {
		"judged": true, "deck": deck, "obstacle_points": above,
		"zone_points": zone_heights.size(), "obstructed": above >= min_obstacle_points,
	}


## Scans while is_running() is true, so every way a landing ends stops the scan.
func _on_autopilot_state_changed(_state: int) -> void:
	var running := bool(_autopilot.call("is_running"))
	if running and not _watching:
		# Each landing starts fresh.
		clear()
	_watching = running
	if is_instance_valid(_sensor):
		_sensor.call("set_landing_scan", running)


func _on_scan_completed(points: PackedVector3Array) -> void:
	if not is_instance_valid(_autopilot) or not bool(_autopilot.call("is_running")):
		return
	var verdict := assess(points, _autopilot.call("get_target"))
	_last = verdict
	_verdicts += 1
	if bool(verdict["obstructed"]):
		zone_obstructed.emit(int(verdict["obstacle_points"]))


## Lowest height shared by min_deck_points points within deck_band_metres, or
## INF.
func _lowest_dense_height(heights: PackedFloat32Array) -> float:
	if heights.size() < min_deck_points:
		return INF
	var sorted := heights.duplicate()
	sorted.sort()
	for index in range(sorted.size() - min_deck_points + 1):
		if sorted[index + min_deck_points - 1] - sorted[index] <= deck_band_metres:
			return sorted[index]
	return INF
