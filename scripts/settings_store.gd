class_name SettingsStore
extends Node
##
## The only place player-adjustable settings are read, written, clamped and
## persisted, and the only place they are pushed onto the live nodes.
##
## Two values are adjustable, both named by the task: the detection poll
## interval and the FPV feed resolution. Each has exactly one owner elsewhere in
## the project - HelipadDetectionClient.poll_interval_seconds and
## FpvCameraRig.fpv_resolution - and this node writes those properties rather
## than keeping a parallel copy, so there is never a second answer to "what is
## the feed resolution".
##
## Applying and persisting are deliberately the same call. A settings menu that
## could change a value without saving it, or save one without applying it,
## would have two states to keep in step; here a set_* call always does both.
##
## The file is read once on ready and applied before anything else runs, so a
## saved resolution is in force on the first drawn frame rather than snapping
## into place a moment later. A missing file is the normal first-run case. A
## corrupt or hostile one is treated the same way as a missing one: every value
## that survives parsing is clamped into range, anything that does not is
## replaced by its default, and nothing from the file is trusted enough to be
## used unchecked.

## Where the settings live by default. user:// is the platform's per-user data
## directory, which is the location Godot documents for exactly this.
const DEFAULT_SETTINGS_PATH := "user://settings.cfg"

## The file actually used. Exported so a test can point at its own path instead
## of the player's real settings, which otherwise would have to be overwritten
## and restored around every check that touches persistence.
@export_global_file var settings_path: String = DEFAULT_SETTINGS_PATH

const DETECTION_SECTION := "detection"
const FPV_SECTION := "fpv"
const INTERVAL_KEY := "poll_interval_seconds"
const RESOLUTION_KEY := "resolution"

## Matches HelipadDetectionClient.poll_interval_seconds' own exported range, so
## a value written here can never be one the client would refuse.
const MIN_INTERVAL_SECONDS := 0.05
const MAX_INTERVAL_SECONDS := 5.0
const DEFAULT_INTERVAL_SECONDS := 0.3

## The offered feed resolutions, coarsest first. A closed set rather than a free
## number: these are the sizes the panel letterboxes cleanly, and an arbitrary
## resolution is not something a player has any way to choose sensibly.
const RESOLUTION_PRESETS: Array[Vector2i] = [
	Vector2i(160, 90),
	Vector2i(320, 180),
	Vector2i(640, 360),
]
const DEFAULT_RESOLUTION := Vector2i(320, 180)

## The detection client whose poll interval this store owns.
@export var detection_client_path: NodePath
## The FPV rig whose feed resolution this store owns. Left unset, the rig is
## found through the group the rest of the project already uses for it.
@export var fpv_rig_path: NodePath

const FPV_RIG_GROUP := &"fpv_rig"

## Emitted after any change has been applied and saved, so a menu can redraw
## from the store rather than tracking its own copy.
signal settings_changed()

var _interval_seconds: float = DEFAULT_INTERVAL_SECONDS
var _resolution: Vector2i = DEFAULT_RESOLUTION
var _client: Node = null
var _rig: Node = null


func _ready() -> void:
	_resolve_targets()
	load_settings()


func _resolve_targets() -> void:
	if detection_client_path != NodePath():
		var client := get_node_or_null(detection_client_path)
		# Shape-checked rather than cast: the global class registry is not built
		# for a plain --script run, and a wrong node here would otherwise fail
		# with a nonexistent-property error deep inside an apply.
		if client != null and "poll_interval_seconds" in client:
			_client = client
		else:
			push_warning(
				"SettingsStore cannot use detection_client_path \"%s\" " % detection_client_path
				+ "(missing, or not a detection client); the poll interval is stored but not applied."
			)
	if fpv_rig_path != NodePath():
		_rig = get_node_or_null(fpv_rig_path)
	if _rig == null:
		_rig = get_tree().get_first_node_in_group(FPV_RIG_GROUP)
	if _rig != null and not ("fpv_resolution" in _rig):
		push_warning(
			"SettingsStore resolved an FPV rig without an fpv_resolution property; "
			+ "the feed resolution is stored but not applied."
		)
		_rig = null


## Current detection poll interval in seconds.
func get_detection_interval() -> float:
	return _interval_seconds


## Current FPV feed resolution in pixels.
func get_fpv_resolution() -> Vector2i:
	return _resolution


## Sets the detection poll interval, applies it to the live client and saves.
## The value is clamped, so a caller cannot install one the client would reject.
func set_detection_interval(seconds: float) -> void:
	var clamped := clampf(seconds, MIN_INTERVAL_SECONDS, MAX_INTERVAL_SECONDS)
	if is_equal_approx(clamped, _interval_seconds):
		return
	_interval_seconds = clamped
	_apply_detection_interval()
	save_settings()
	settings_changed.emit()


## Sets the FPV feed resolution to the nearest offered preset, applies it to the
## live rig and saves. Snapping rather than clamping, because the presets are a
## closed set and a value between two of them is not a resolution this project
## offers.
func set_fpv_resolution(resolution: Vector2i) -> void:
	var snapped := nearest_resolution_preset(resolution)
	if snapped == _resolution:
		return
	_resolution = snapped
	_apply_fpv_resolution()
	save_settings()
	settings_changed.emit()


## The offered preset closest to the given size, measured on total pixel count
## so an odd aspect ratio still lands somewhere sensible.
func nearest_resolution_preset(resolution: Vector2i) -> Vector2i:
	var best := DEFAULT_RESOLUTION
	var best_distance := -1
	var wanted := resolution.x * resolution.y
	for preset in RESOLUTION_PRESETS:
		var distance: int = absi(preset.x * preset.y - wanted)
		if best_distance < 0 or distance < best_distance:
			best_distance = distance
			best = preset
	return best


func _apply_detection_interval() -> void:
	if _client == null:
		return
	# The client's own setter propagates this to its running Timer, which is why
	# the property is written rather than the timer touched directly.
	_client.set("poll_interval_seconds", _interval_seconds)


func _apply_fpv_resolution() -> void:
	if _rig == null:
		return
	# The rig's own setter clamps the size and latches the wait for a redrawn
	# frame, so writing the property is the whole of applying it.
	_rig.set("fpv_resolution", _resolution)


## Pushes both current values onto the live nodes without saving. Used on load
## and available to a caller that has just swapped a target node.
func apply_to_targets() -> void:
	_apply_detection_interval()
	_apply_fpv_resolution()


## Reads the settings file, falling back to defaults for anything missing,
## unparseable or out of range, then applies the result.
##
## Returns true when a file was read, false when defaults were used. The return
## exists so a test can tell "loaded" from "fell back"; nothing in the game
## branches on it.
func load_settings() -> bool:
	var file := ConfigFile.new()
	var error := file.load(settings_path)
	var loaded := error == OK
	if not loaded:
		# A missing file is the ordinary first run. Anything else means the file
		# exists but could not be parsed, which is worth saying once - but it is
		# still not a reason to stop, because defaults are always usable.
		if error != ERR_FILE_NOT_FOUND:
			push_warning(
				"SettingsStore could not read %s (error %d); using defaults."
				% [settings_path, error]
			)
		_interval_seconds = DEFAULT_INTERVAL_SECONDS
		_resolution = DEFAULT_RESOLUTION
	else:
		_interval_seconds = _interval_from(
			file.get_value(DETECTION_SECTION, INTERVAL_KEY, DEFAULT_INTERVAL_SECONDS)
		)
		_resolution = _resolution_from(
			file.get_value(FPV_SECTION, RESOLUTION_KEY, DEFAULT_RESOLUTION)
		)
	# Applied but deliberately not written back: reading a file is not a reason
	# to rewrite it, and a save here would turn every launch into a disk write
	# and would let a half-parsed load overwrite the file it only meant to read.
	apply_to_targets()
	return loaded


## Coerces whatever the file held into a usable interval. A file is data, not
## code: a string, a dictionary or a NaN where a number belongs is a corrupt
## file, not a crash.
func _interval_from(value: Variant) -> float:
	if not (value is float or value is int):
		return DEFAULT_INTERVAL_SECONDS
	var number := float(value)
	if is_nan(number) or is_inf(number):
		return DEFAULT_INTERVAL_SECONDS
	return clampf(number, MIN_INTERVAL_SECONDS, MAX_INTERVAL_SECONDS)


func _resolution_from(value: Variant) -> Vector2i:
	if value is Vector2i:
		return nearest_resolution_preset(value as Vector2i)
	if value is Vector2:
		var vector := value as Vector2
		if is_nan(vector.x) or is_nan(vector.y) or is_inf(vector.x) or is_inf(vector.y):
			return DEFAULT_RESOLUTION
		return nearest_resolution_preset(Vector2i(vector))
	return DEFAULT_RESOLUTION


## Writes the current values. Returns the engine's error code so a caller can
## tell whether the write landed; the game itself carries on either way, because
## failing to persist a preference is not a reason to interrupt a flight.
func save_settings() -> int:
	var file := ConfigFile.new()
	file.set_value(DETECTION_SECTION, INTERVAL_KEY, _interval_seconds)
	file.set_value(FPV_SECTION, RESOLUTION_KEY, _resolution)
	var error := file.save(settings_path)
	if error != OK:
		push_warning(
			"SettingsStore could not write %s (error %d); the change is applied "
			% [settings_path, error] + "but will not survive a restart."
		)
	return error
