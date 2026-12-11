class_name DetectionHistory
extends Node
## Log of when a helipad was in view. One entry per sighting: a run of hits is
## one entry that records the best confidence, and it closes when the pad is
## lost or the downlink drops. Polls arrive several times a second, so one
## entry per poll would flood the list.

@export var detection_client_path: NodePath

## Oldest entries are dropped first, so memory use is bounded.
@export_range(1, 500, 1) var capacity: int = 50:
	set(value):
		capacity = maxi(1, value)
		_trim()
		history_changed.emit()

## Label stored with each entry. The client only forwards landable pads.
@export var target_name: String = "PAD"

signal history_changed()

## Times are seconds since the scene started, not wall-clock time.
class Entry:
	var target: String
	var started_seconds: float
	var last_seen_seconds: float
	var best_confidence: float
	var hit_count: int

	func _init(
		entry_target: String, at_seconds: float, confidence: float
	) -> void:
		target = entry_target
		started_seconds = at_seconds
		last_seen_seconds = at_seconds
		best_confidence = confidence
		hit_count = 1

	func timestamp_text() -> String:
		var total := int(floor(started_seconds))
		return "%02d:%02d" % [total / 60, total % 60]

	func confidence_percent() -> int:
		return int(round(best_confidence * 100.0))


var _entries: Array[Entry] = []
var _open_entry: Entry = null
var _client: Node = null
var _elapsed_seconds: float = 0.0


func _ready() -> void:
	_resolve_client()


func _process(delta: float) -> void:
	_elapsed_seconds += delta


func _resolve_client() -> void:
	if detection_client_path == NodePath():
		push_warning("DetectionHistory has no detection_client_path; nothing will be recorded.")
		return
	var candidate := get_node_or_null(detection_client_path)
	if candidate == null or not candidate.has_signal("detections_updated"):
		push_warning(
			"DetectionHistory cannot use detection_client_path \"%s\" " % detection_client_path
			+ "(missing, or not a detection client); nothing will be recorded."
		)
		return
	_client = candidate
	_client.connect("detections_updated", _on_detections_updated)
	_client.connect("detection_unreachable", _on_detection_unreachable)


func get_elapsed_seconds() -> float:
	return _elapsed_seconds


## Oldest first. Returns a copy.
func get_entries() -> Array[Entry]:
	return _entries.duplicate()


func get_entry_count() -> int:
	return _entries.size()


func has_open_episode() -> bool:
	return _open_entry != null


func clear() -> void:
	_entries.clear()
	_open_entry = null
	history_changed.emit()


## A sighting means "some pad in frame", not one pad: pad numbers are reused,
## so they make poor history keys.
func _on_detections_updated(detections: Array) -> void:
	if detections.is_empty():
		_close_episode()
		return
	var confidence: float = 0.0
	for detection in detections:
		confidence = maxf(confidence, float(detection.confidence))
	if _open_entry != null:
		# Same sighting: extend the open entry.
		_open_entry.last_seen_seconds = _elapsed_seconds
		_open_entry.best_confidence = maxf(_open_entry.best_confidence, confidence)
		_open_entry.hit_count += 1
		history_changed.emit()
		return
	_open_entry = Entry.new(target_name, _elapsed_seconds, confidence)
	_entries.append(_open_entry)
	_trim()
	history_changed.emit()


func _on_detection_unreachable(_reason: String) -> void:
	_close_episode()


func _close_episode() -> void:
	if _open_entry == null:
		return
	_open_entry = null
	history_changed.emit()


## Drops the oldest entry. The open entry is always the newest, so it is never
## the one dropped.
func _trim() -> void:
	while _entries.size() > capacity:
		_entries.remove_at(0)
