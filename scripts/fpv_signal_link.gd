class_name FpvSignalLink
extends Node
##
## Single authority on the quality of the downlink between the drone and the
## ground station.
##
## Everything that reacts to signal quality reads it from here: the FPV panel
## drives its shader from it, and the detection client gates its polling on it.
## Nothing else computes a quality of its own, so the picture the player sees
## and the detection HUD can never disagree about whether the link is up.
##
## Quality is a single float in 0..1 built from two independent causes:
##
##   * Distance. Full quality out to `clean_distance` from the station, then a
##     linear ramp down to zero at `lost_distance`. The ramp is monotonic by
##     construction: flying further away never makes the picture cleaner.
##   * Random dropouts. Short episodes that force quality to zero regardless of
##     distance, so the link also fails occasionally while the drone is close,
##     the way a real radio link does.
##
## The two combine by taking the worse of them, which is what makes a dropout
## near the station and a dropout far from it behave the same way.
##
## Randomness is seeded rather than free-running: `dropout_seed` fixes the
## episode schedule so a test can assert on it, and only a seed of 0 asks the
## generator to randomize itself. That is the difference between a feature that
## can be verified and one that can only be watched.

## Node the link is measured from - the ground station. The helipad in the main
## scene, which is where the drone launches from.
@export var station_path: NodePath

## Distance in metres out to which the link is perfect.
@export_range(0.0, 2000.0, 1.0) var clean_distance: float = 100.0:
	set(value):
		clean_distance = maxf(0.0, value)
		_refresh_quality()

## Distance in metres at which the link is fully lost. Values below
## `clean_distance` would invert the ramp, so the getter treats the band as
## empty in that case and the link snaps from perfect to lost at the threshold.
@export_range(0.0, 4000.0, 1.0) var lost_distance: float = 180.0:
	set(value):
		lost_distance = maxf(0.0, value)
		_refresh_quality()

## At or below this quality the link counts as down: the feed is unusable and
## detection stops. Kept slightly above zero so the last sliver of an unusable
## picture does not keep the detector running.
@export_range(0.0, 0.5, 0.01) var blackout_quality_threshold: float = 0.05:
	set(value):
		blackout_quality_threshold = clampf(value, 0.0, 0.5)
		# Refreshed like every other tuning export here, so raising the
		# threshold takes effect at once instead of on the next frame.
		_refresh_quality()

## Extra quality the link must regain before it counts as recovered, on top of
## `blackout_quality_threshold`.
##
## Without this the threshold is a single point, and a drone held right on it
## flips state every frame. That used to be harmless - the flag was only read -
## but losing the link now cancels the in-flight request and publishes an
## outcome, so chatter at the boundary would cancel every request before it
## could finish and starve detection entirely while looking busy.
@export_range(0.0, 0.5, 0.01) var blackout_recovery_margin: float = 0.05:
	set(value):
		blackout_recovery_margin = clampf(value, 0.0, 0.5)
		_refresh_quality()

## Whether random dropout episodes happen at all. Turned off by tests that are
## asserting the distance ramp on its own.
@export var dropouts_enabled: bool = true:
	set(value):
		dropouts_enabled = value
		if not dropouts_enabled:
			_dropout_seconds_left = 0.0
		_schedule_next_dropout()
		_refresh_quality()

## Shortest and longest gap between two dropout episodes, in seconds.
@export_range(0.5, 600.0, 0.5) var dropout_min_gap_seconds: float = 8.0
@export_range(0.5, 600.0, 0.5) var dropout_max_gap_seconds: float = 20.0

## Shortest and longest length of one dropout episode, in seconds.
@export_range(0.05, 10.0, 0.05) var dropout_min_seconds: float = 0.25
@export_range(0.05, 10.0, 0.05) var dropout_max_seconds: float = 0.7

## Seed for the dropout schedule. 0 randomizes, so normal play differs run to
## run; any other value makes the schedule reproducible for a test.
@export var dropout_seed: int = 0

const DRONE_GROUP := &"drone"

## Emitted whenever the quality actually changes, with the new 0..1 value.
signal link_quality_changed(quality: float)
## Emitted only when the link crosses the blackout threshold in either
## direction, so a consumer that only cares about up/down does not have to
## filter a per-frame stream.
signal blackout_changed(blacked_out: bool)

var _drone: Node3D = null
var _station: Node3D = null
var _quality: float = 1.0
var _blacked_out: bool = false
## Distance-only blackout state, kept apart from the dropout cause so the
## recovery margin applies to the one that needs it.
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
	# Establish the starting quality before anything reads it, so a consumer
	# that samples on its own _ready does not see a stale 1.0 while the drone
	# is already out of range.
	_refresh_quality()


func _process(delta: float) -> void:
	if _drone == null or _station == null:
		_resolve_endpoints()
	_advance_dropouts(delta)
	_refresh_quality()


## Current link quality, 1.0 for a perfect link and 0.0 for none.
func get_link_quality() -> float:
	return _quality


## True while the link is unusable. This is the condition that suspends
## detection polling; it is deliberately a threshold rather than an exact zero
## so a barely-there picture does not count as a working downlink.
func is_blacked_out() -> bool:
	return _blacked_out


## True while a random dropout episode is running, independent of distance.
## Exposed so a test can tell the two causes apart.
func is_in_dropout() -> bool:
	return _dropout_seconds_left > 0.0


## Distance from the station to the drone in metres, or -1.0 when either end
## has not resolved yet. Negative rather than 0.0 so "unknown" cannot be
## mistaken for "sitting on the pad".
func get_station_distance() -> float:
	if _drone == null or _station == null:
		return -1.0
	return _station.global_position.distance_to(_drone.global_position)


## The quality the distance alone implies, ignoring dropouts. Exposed so the
## monotonicity of the ramp can be asserted directly rather than inferred from
## a sampled quality that a dropout may have zeroed.
func quality_for_distance(distance: float) -> float:
	if distance < 0.0:
		return 1.0
	if distance <= clean_distance:
		return 1.0
	# An empty or inverted band is not a ramp: the link simply drops once the
	# clean radius is exceeded, rather than dividing by zero or ramping upward.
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


## Starts a dropout of the given length immediately. The engine-driven tests
## use this to reach the blackout branch without waiting out a random schedule;
## normal play never calls it.
func force_dropout(seconds: float) -> void:
	_dropout_seconds_left = maxf(0.0, seconds)
	_refresh_quality()


## Highest quality the recovery point may sit at.
##
## quality_for_distance rises continuously to exactly 1.0 at clean_distance, so
## any recovery point strictly below 1.0 is reachable by flying back. Without
## this cap, a threshold and a margin that each clamp to 0.5 could add up to a
## recovery point of 1.0, which no position on the ramp satisfies - the link
## would stay down across the whole 80m band and only clear inside the clean
## radius.
const MAX_RECOVERY_QUALITY: float = 0.99


## The quality the link must climb back to before a distance blackout clears.
func get_recovery_quality() -> float:
	return minf(
		blackout_quality_threshold + blackout_recovery_margin, MAX_RECOVERY_QUALITY
	)


## Hysteresis belongs to distance and to nothing else.
##
## Distance is a continuous quantity a drone can hover exactly on, so it needs a
## band to settle in. A dropout is not: it is a discrete episode that starts and
## ends, and making its end wait for a recovery margin would convert a
## sub-second radio glitch into a blackout that outlives it - permanently, for
## any position whose quality sits between the threshold and the recovery point.
##
## The two predicates are complements, so no quality can satisfy both. That
## matters most at a margin of 0.0, where "enter at <= t" and "leave at < t"
## would otherwise both hold at exactly t and flip the state every frame, which
## is the chatter the margin exists to prevent.
func _update_distance_blackout(distance_quality: float) -> void:
	if _distance_blacked_out:
		_distance_blacked_out = distance_quality <= get_recovery_quality()
	else:
		_distance_blacked_out = distance_quality <= blackout_quality_threshold


func _refresh_quality() -> void:
	var distance_quality := quality_for_distance(get_station_distance())
	_update_distance_blackout(distance_quality)
	# The two causes are independent, so the link is only as good as its worst
	# one: a dropout close in and a dropout far out must look the same.
	var next := 0.0 if is_in_dropout() else distance_quality
	next = clampf(next, 0.0, 1.0)
	# A dropout blacks the link out for exactly as long as it runs; distance
	# blacks it out with hysteresis. Either one is enough to call the link down.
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
