class_name SettingsStore
extends Node
## Loads, checks, saves and applies the detection interval and FPV resolution.
## It writes straight to the client and the rig, and every set_* call both
## applies and saves.

const DEFAULT_SETTINGS_PATH := "user://settings.cfg"

## Tests point this at their own file so the player's settings stay untouched.
@export_global_file var settings_path: String = DEFAULT_SETTINGS_PATH

const DETECTION_SECTION := "detection"
const FPV_SECTION := "fpv"
const INTERVAL_KEY := "poll_interval_seconds"
const RESOLUTION_KEY := "resolution"

## Same range as HelipadDetectionClient.poll_interval_seconds.
const MIN_INTERVAL_SECONDS := 0.05
const MAX_INTERVAL_SECONDS := 5.0
const DEFAULT_INTERVAL_SECONDS := 0.3

## Offered feed sizes, smallest first.
const RESOLUTION_PRESETS: Array[Vector2i] = [
	Vector2i(160, 90),
	Vector2i(320, 180),
	Vector2i(640, 360),
]
const DEFAULT_RESOLUTION := Vector2i(320, 180)

@export var detection_client_path: NodePath
## Optional; falls back to the "fpv_rig" group.
@export var fpv_rig_path: NodePath

const FPV_RIG_GROUP := &"fpv_rig"

## Emitted after a change is applied and saved.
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


func get_detection_interval() -> float:
	return _interval_seconds


func get_fpv_resolution() -> Vector2i:
	return _resolution


## Clamps, applies to the client and saves.
func set_detection_interval(seconds: float) -> void:
	var clamped := clampf(seconds, MIN_INTERVAL_SECONDS, MAX_INTERVAL_SECONDS)
	if is_equal_approx(clamped, _interval_seconds):
		return
	_interval_seconds = clamped
	_apply_detection_interval()
	save_settings()
	settings_changed.emit()


## Snaps to the nearest preset, applies to the rig and saves.
func set_fpv_resolution(resolution: Vector2i) -> void:
	var snapped := nearest_resolution_preset(resolution)
	if snapped == _resolution:
		return
	_resolution = snapped
	_apply_fpv_resolution()
	save_settings()
	settings_changed.emit()


## Closest preset by pixel count.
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
	_client.set("poll_interval_seconds", _interval_seconds)


func _apply_fpv_resolution() -> void:
	if _rig == null:
		return
	_rig.set("fpv_resolution", _resolution)


## Pushes both values to the live nodes without saving.
func apply_to_targets() -> void:
	_apply_detection_interval()
	_apply_fpv_resolution()


## Loads the file, using defaults for anything missing or invalid, then applies
## it. Returns false when defaults were used.
func load_settings() -> bool:
	var file := ConfigFile.new()
	var error := file.load(settings_path)
	var loaded := error == OK
	if not loaded:
		# No file is a normal first run; a file that won't parse is worth a
		# warning.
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
	# Don't write back on load.
	apply_to_targets()
	return loaded


## Anything that isn't a finite number becomes the default.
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


## Returns the engine error code. A failed save never interrupts the game.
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
