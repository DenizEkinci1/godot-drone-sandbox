class_name FpvSignalLink
extends Node
## Downlink quality from 0 to 1, read by the FPV panel and the detection
## client. Full out to clean_distance, zero at lost_distance, and random
## dropouts drop it to zero for a moment. A non-zero dropout_seed makes the
## dropouts repeatable.

## The ground station: the main helipad in the main scene.
@export var station_path: NodePath

## Metres. Full quality inside this distance.
@export_range(0.0, 2000.0, 1.0) var clean_distance: float = 100.0:
	set(value):
		clean_distance = maxf(0.0, value)
		_refresh_quality()

## Metres. Zero quality from here on.
@export_range(0.0, 4000.0, 1.0) var lost_distance: float = 180.0:
	set(value):
		lost_distance = maxf(0.0, value)
		_refresh_quality()

## At or below this the link is down: the feed is unusable and detection stops.
@export_range(0.0, 0.5, 0.01) var blackout_quality_threshold: float = 0.05:
	set(value):
		blackout_quality_threshold = clampf(value, 0.0, 0.5)
		_refresh_quality()

## Extra quality needed before a distance blackout clears. Without it a drone
## hovering on the threshold would flip the link every frame and cancel every
## detection request.
@export_range(0.0, 0.5, 0.01) var blackout_recovery_margin: float = 0.05:
	set(value):
		blackout_recovery_margin = clampf(value, 0.0, 0.5)
		_refresh_quality()

## Tests turn this off to check the distance ramp on its own.
@export var dropouts_enabled: bool = true:
	set(value):
		dropouts_enabled = value
		if not dropouts_enabled:
			_dropout_seconds_left = 0.0
		_schedule_next_dropout()
		_refresh_quality()

## Seconds between dropouts.
@export_range(0.5, 600.0, 0.5) var dropout_min_gap_seconds: float = 8.0
@export_range(0.5, 600.0, 0.5) var dropout_max_gap_seconds: float = 20.0

## Length of one dropout in seconds.
@export_range(0.05, 10.0, 0.05) var dropout_min_seconds: float = 0.25
@export_range(0.05, 10.0, 0.05) var dropout_max_seconds: float = 0.7

## 0 picks a random seed.
@export var dropout_seed: int = 0

const DRONE_GROUP := &"drone"

signal link_quality_changed(quality: float)
## Emitted only when the link goes down or comes back.
signal blackout_changed(blacked_out: bool)

var _drone: Node3D = null
var _station: Node3D = null
var _quality: float = 1.0
var _blacked_out: bool = false
# Only the distance cause uses the recovery margin.
var _distance_blacked_out: bool = false
var _dropout_seconds_left: float = 0.0
var _seconds_until_dropout: float = 0.0
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _warned_about_missing_drone: bool = false
var _warned_about_missing_station: bool = false


func _ready() -> void:
	if dropout_seed == 0:
		_rng.randomize()
	else:
		_rng.seed = dropout_seed
	_resolve_endpoints()
	_schedule_next_dropout()
	# Set the starting quality before anything reads it.
	_refresh_quality()


func _process(delta: float) -> void:
	if _drone == null or _station == null:
		_resolve_endpoints()
	_advance_dropouts(delta)
	_refresh_quality()


func get_link_quality() -> float:
	return _quality


## True while the link is down. Detection polling stops while this is true.
func is_blacked_out() -> bool:
	return _blacked_out


func is_in_dropout() -> bool:
	return _dropout_seconds_left > 0.0


## Metres from the station to the drone, or -1.0 if either is missing.
func get_station_distance() -> float:
	if _drone == null or _station == null:
		return -1.0
	return _station.global_position.distance_to(_drone.global_position)


## The quality from distance alone, ignoring dropouts.
func quality_for_distance(distance: float) -> float:
	if distance < 0.0:
		return 1.0
	if distance <= clean_distance:
		return 1.0
	# No ramp: the link just drops past the clean radius.
	if lost_distance <= clean_distance:
		return 0.0
	if distance >= lost_distance:
		return 0.0
	return 1.0 - (distance - clean_distance) / (lost_distance - clean_distance)


func _resolve_endpoints() -> void:
	if _drone == null:
		_drone = get_tree().get_first_node_in_group(DRONE_GROUP) as Node3D
		if _drone == null and not _warned_about_missing_drone:
			_warned_about_missing_drone = true
			push_warning(
				"FpvSignalLink found no node in the \"%s\" group; " % DRONE_GROUP
				+ "the link reports full quality until one appears."
			)
	if _station == null and station_path != NodePath():
		_station = get_node_or_null(station_path) as Node3D
		if _station == null and not _warned_about_missing_station:
			_warned_about_missing_station = true
			push_warning(
				"FpvSignalLink cannot resolve station_path \"%s\"; " % station_path
				+ "the link reports full quality until it resolves."
			)


func _advance_dropouts(delta: float) -> void:
	if _dropout_seconds_left > 0.0:
		_dropout_seconds_left -= delta
		if _dropout_seconds_left <= 0.0:
			_dropout_seconds_left = 0.0
			_schedule_next_dropout()
		return
	if not dropouts_enabled:
		return
	_seconds_until_dropout -= delta
	if _seconds_until_dropout <= 0.0:
		_dropout_seconds_left = _rng.randf_range(
			minf(dropout_min_seconds, dropout_max_seconds),
			maxf(dropout_min_seconds, dropout_max_seconds),
		)


func _schedule_next_dropout() -> void:
	_seconds_until_dropout = _rng.randf_range(
		minf(dropout_min_gap_seconds, dropout_max_gap_seconds),
		maxf(dropout_min_gap_seconds, dropout_max_gap_seconds),
	)


## Starts a dropout now. Used by the tests.
func force_dropout(seconds: float) -> void:
	_dropout_seconds_left = maxf(0.0, seconds)
	_refresh_quality()


## Keeps the recovery point below 1.0 so flying back can always reach it.
const MAX_RECOVERY_QUALITY: float = 0.99


func get_recovery_quality() -> float:
	return minf(
		blackout_quality_threshold + blackout_recovery_margin, MAX_RECOVERY_QUALITY
	)


## Hysteresis applies to distance only; a dropout ends when it ends. The two
## checks are complements, so at a margin of 0 the state still can't chatter.
func _update_distance_blackout(distance_quality: float) -> void:
	if _distance_blacked_out:
		_distance_blacked_out = distance_quality <= get_recovery_quality()
	else:
		_distance_blacked_out = distance_quality <= blackout_quality_threshold


func _refresh_quality() -> void:
	var distance_quality := quality_for_distance(get_station_distance())
	_update_distance_blackout(distance_quality)
	# The worse cause wins.
	var next := 0.0 if is_in_dropout() else distance_quality
	next = clampf(next, 0.0, 1.0)
	var next_blackout := _distance_blacked_out or is_in_dropout()
	if is_equal_approx(next, _quality) and next_blackout == _blacked_out:
		return
	var quality_changed := not is_equal_approx(next, _quality)
	var blackout_flipped := next_blackout != _blacked_out
	_quality = next
	_blacked_out = next_blackout
	if quality_changed:
		link_quality_changed.emit(_quality)
	if blackout_flipped:
		blackout_changed.emit(_blacked_out)
