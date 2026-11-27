class_name DetectionHistory
extends Node
##
## The record of what was detected and when.
##
## Sole authority on two things: what counts as one detection, and how many are
## kept. The panel only renders what this exposes.
##
## Detections arrive as a poll result several times a second, so recording one
## entry per result would be the wrong unit twice over. It would fill the list
## with dozens of rows describing a single helipad the drone never lost sight
## of, and at three polls a second it would grow without bound - which is the
## memory leak the fourth requirement of this task forbids. So the unit here is
## the EPISODE: a run of consecutive hits is one entry, opened by the first hit
## and closed when the target is lost. Seeing the same target again after losing
## it is a new episode, because that is a second sighting rather than more of
## the first.
##
## An episode stays open while hits keep arriving and records the strongest
## confidence seen during it, so the entry reports the best look the drone got
## rather than whichever frame happened to be last.
##
## Losing the downlink closes an episode too. A blackout means the picture
## stopped arriving, so whatever was being tracked is no longer being seen;
## leaving the episode open across it would merge two separate sightings into
## one and attribute the gap to a detection that was not happening.

## The detection client whose outcomes are recorded.
@export var detection_client_path: NodePath

## How many entries are retained. The oldest is dropped first once full, so the
## list has a fixed maximum footprint however long the session runs.
@export_range(1, 500, 1) var capacity: int = 50:
	set(value):
		capacity = maxi(1, value)
		_trim()
		history_changed.emit()

## Name recorded for what the detector reports. The service reports a helipad
## and nothing else, so this is one value rather than a class list; it exists so
## the label is not hard-coded into the panel.
@export var target_name: String = "PİST"

## Emitted whenever the list changes: a new episode, an updated one, or a trim.
signal history_changed()

## One recorded sighting.
##
## started_seconds is mission-elapsed rather than wall-clock: the player cares
## where in this flight it happened, and a wall clock would also make the
## panel's contents differ between two otherwise identical runs.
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

	## Mission-elapsed start time as mm:ss, which is the form the panel shows.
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
	# The clock this node stamps entries with. Driven from _process rather than
	# read from Time so that it measures time this scene has actually been
	# running, which is what "when in the flight" means.
	_elapsed_seconds += delta


func _resolve_client() -> void:
	if detection_client_path == NodePath():
		push_warning("DetectionHistory has no detection_client_path; nothing will be recorded.")
		return
	var candidate := get_node_or_null(detection_client_path)
	# Shape-checked like every other cross-node reference in this project: the
	# global class registry is not built for a plain --script run.
	if candidate == null or not candidate.has_signal("detections_updated"):
		push_warning(
			"DetectionHistory cannot use detection_client_path \"%s\" " % detection_client_path
			+ "(missing, or not a detection client); nothing will be recorded."
		)
		return
	_client = candidate
	_client.connect("detections_updated", _on_detections_updated)
	_client.connect("detection_unreachable", _on_detection_unreachable)


## Mission-elapsed seconds since this node started running.
func get_elapsed_seconds() -> float:
	return _elapsed_seconds


## The recorded entries, oldest first. The array itself is a copy, so a caller
## cannot reorder or extend the history by holding onto it.
func get_entries() -> Array[Entry]:
	return _entries.duplicate()


func get_entry_count() -> int:
	return _entries.size()


## True while a sighting is still in progress. Exposed so a test can tell an
## open episode from a closed one without reaching into private state.
func has_open_episode() -> bool:
	return _open_entry != null


func clear() -> void:
	_entries.clear()
	_open_entry = null
	history_changed.emit()


## An episode is "at least one pad in frame", not "this particular pad".
##
## Deliberately aggregate. The panel is a log of when the drone was looking at
## something, and splitting it per number would make the numbers - which are a
## momentary handle for the selection keys, reused as pads come and go - into
## historical identities they were never meant to be. The strongest confidence
## in the frame is the one recorded, which is the same "best look the drone got"
## rule the single-target version used.
func _on_detections_updated(detections: Array) -> void:
	if detections.is_empty():
		_close_episode()
		return
	var confidence: float = 0.0
	for detection in detections:
		confidence = maxf(confidence, float(detection.confidence))
	if _open_entry != null:
		# Still the same sighting: extend it rather than recording it twice.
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
	# The downlink stopped, so the target is no longer being seen. Closing here
	# keeps a sighting before the blackout and one after it as two entries
	# rather than one that claims to span a gap nothing was observed in.
	_close_episode()


func _close_episode() -> void:
	if _open_entry == null:
		return
	_open_entry = null
	history_changed.emit()


## Drops from the front, which is the oldest sighting.
##
## The open episode is never at risk here: a new entry is only appended while no
## episode is open, so the open one is always the newest, and capacity cannot go
## below one. That is why there is no "was the dropped entry the open one" guard
## - it would be unreachable, and an unreachable guard is a claim a later reader
## would trust.
func _trim() -> void:
	while _entries.size() > capacity:
		_entries.remove_at(0)
