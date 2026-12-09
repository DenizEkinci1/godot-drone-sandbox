class_name LandingZoneMonitor
extends Node
##
## Watches the landing zone with the LiDAR while an automatic landing runs, and
## says so when something stands on the pad.
##
## The zone is a circle around the autopilot's target: zone_radius_metres
## across the ground (the pad's own 7 m plus 1 m for the hull), and anything
## that stands more than lift_metres above the pad's deck with at least
## min_obstacle_points LiDAR returns is an obstacle. Measured in the shipped
## scene (Faz 2, record 96): over the four empty pads, at every approach and
## descent pose, not one return stood 0.3 m above the deck, while a car-sized
## box on the pad drew 4 returns from 40 m back and over a thousand from 3 m up.
##
## The deck's height is MEASURED from the cloud, not taken from the target.
## The target is where the estimator's ray struck, and with a car in the middle
## of the pad that ray can strike the car: from a steep angle the target lands
## on its roof, 1.5 m above the deck (record 103), and "0.3 m above the target"
## would then never see the car the drone is about to land on. So the deck is
## the lowest DENSE surface within deck_radius_metres of the target - the lowest
## height that min_deck_points returns share within deck_band_metres. That circle
## must stay on the pad, or the roof around a roof pad, the ground around a
## ground one - both 0.2 m below the deck - or the street below a roof pad would
## be taken for the deck. It is centred on the target, not on the pad, and in
## real flights the target sat up to 1.73 m from the pad's centre; a 6 m circle
## then reached 7.73 m, past the pad's 7 m edge, and measured the deck 0.2 m low
## during every descent. 4.5 m plus that 1.73 m is 6.23 m, inside the pad. A scan
## that finds no deck makes no call either way.
##
## Raw points, not clusters: the detector's 2 m voxels put a car standing on
## the deck in the same cluster as the deck itself, so a cluster-level rule
## would not see it as a separate thing.
##
## The landing's LiDAR is switched here too: the sensor is asked to scan for
## exactly as long as the autopilot is running a landing (Karar C), through the
## sensor's landing owner, so the player's scan key neither starts nor stops it.
##
## This node only reports. It hands each obstructed verdict to the autopilot's
## report_zone_obstructed(), and the autopilot decides what a report means. The
## wiring lives here because this node already names both ends of it.

## Emitted for each scan that finds the zone obstructed, with the count.
signal zone_obstructed(obstacle_points: int)

@export var sensor_path: NodePath
@export var autopilot_path: NodePath

## Karar E: the pad's 7 m plus 1 m for the drone's hull.
@export_range(1.0, 50.0, 0.5) var zone_radius_metres: float = 8.0
## Karar E: higher than this above the deck counts.
@export_range(0.05, 5.0, 0.05) var lift_metres: float = 0.3
## Karar E: this many returns make an obstacle. The same 4 as the detector's
## smallest cluster - the simulated sensor has no noise.
@export_range(1, 100, 1) var min_obstacle_points: int = 4

## Where the deck is looked for: a circle round the target that stays on the
## pad even with the target off its centre. See the class comment.
@export_range(0.5, 20.0, 0.5) var deck_radius_metres: float = 4.5
## How flat a surface must be to be taken as the deck.
@export_range(0.01, 1.0, 0.01) var deck_band_metres: float = 0.15
## How many returns must share that band.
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


## Whether the landing scan is on because a landing is running.
func is_watching() -> bool:
	return _watching


## The verdict on the last scan judged during a landing - see assess() - or an
## empty dictionary when none has been.
func get_last_verdict() -> Dictionary:
	return _last


## How many scans have been judged since the start.
func get_verdict_count() -> int:
	return _verdicts


## Forget the last verdict, so a new landing starts from nothing.
func clear() -> void:
	_last = {}


## Judges one cloud against a zone centred on centre. Pure: reads nothing but
## its arguments and this node's settings, so a gate can drive it with exact
## clouds.
##
## Returns {judged, deck, obstacle_points, zone_points, obstructed}. judged is
## false when no deck was found, and then nothing else means anything.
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


## Every state change of the autopilot, approach to descent included. The scan
## follows is_running() rather than any one state, so the descent keeps the
## approach's scan and every way a landing ends - touchdown, the player's
## cancel, an abort - turns it off alike.
func _on_autopilot_state_changed(_state: int) -> void:
	var running := bool(_autopilot.call("is_running"))
	if running and not _watching:
		# A new landing judges its own zone, not the last one's.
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


## The lowest height that min_deck_points heights share within deck_band_metres,
## or INF when there is none.
func _lowest_dense_height(heights: PackedFloat32Array) -> float:
	if heights.size() < min_deck_points:
		return INF
	var sorted := heights.duplicate()
	sorted.sort()
	for index in range(sorted.size() - min_deck_points + 1):
		if sorted[index + min_deck_points - 1] - sorted[index] <= deck_band_metres:
			return sorted[index]
	return INF
