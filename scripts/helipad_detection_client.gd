class_name HelipadDetectionClient
extends Node
## Sends the FPV rig's latest frame to the local helipad-detector service and
## publishes the result. It also numbers the pads and keeps each number on its
## pad between polls. Every kind of failure becomes one "unreachable" outcome.

## The service's default address.
@export var service_base_url: String = "http://127.0.0.1:8000"

## Seconds between polls. The settings menu can change this.
@export_range(0.05, 5.0, 0.05) var poll_interval_seconds: float = 0.3:
	set(value):
		poll_interval_seconds = maxf(0.05, value)
		if _timer != null:
			_timer.wait_time = poll_interval_seconds

## Seconds before a request counts as timed out.
@export_range(0.1, 30.0, 0.1) var request_timeout_seconds: float = 1.5:
	set(value):
		request_timeout_seconds = maxf(0.1, value)
		if _http != null:
			_http.timeout = request_timeout_seconds

@export var polling_enabled: bool = true:
	set(value):
		polling_enabled = value
		_apply_timer_paused_state()

## Polling stops while this Control (the FPV panel) is hidden.
@export var visibility_source_path: NodePath

## How long a pad keeps its number after it stops being reported. Keep it above
## AutoLandingController.detection_timeout_seconds (3.0 s), or a pad that
## blinks during a landing comes back as a new pad. static_check enforces this.
## See also get_number_grace_seconds().
@export_range(0.0, 10.0, 0.05) var number_grace_seconds: float = 3.5

## How far a box may move between polls and still be the same pad, as a
## multiple of its larger side. Relative, because a far pad is a few pixels
## wide and a near one fills the frame.
@export_range(0.1, 10.0, 0.1) var match_radius_factor: float = 1.5

## Optional FpvSignalLink. Polling stops while the link is down.
@export var link_source_path: NodePath

const FPV_RIG_GROUP := &"fpv_rig"
const DETECT_PATH := "/detect"
const FILE_FIELD_NAME := "file"
const FILE_FIELD_FILENAME := "frame.png"

## A tenth pad is still drawn, just without a number.
const MAX_NUMBER := 9

## A pad that is shown but has no key.
const NO_NUMBER := 0

## Track id of a pad without a number.
const NO_TRACK := 0

## Every usable answer, with the whole current set of TrackedDetection (empty if
## nothing was found). Boxes are in fpv_resolution pixels, not screen pixels.
signal detections_updated(detections: Array)
## Any answer that can't be used.
signal detection_unreachable(reason: String)

class TrackedDetection:
	var box: Rect2i
	var confidence: float
	## The key to press, 1-9, or NO_NUMBER. Numbers are reused once a pad has
	## been gone for a while; use track_id to follow one pad over time.
	var number: int
	## Never reused while this client is alive.
	var track_id: int

	func _init(
		detection_box: Rect2i, detection_confidence: float,
		assigned: int, id: int = NO_TRACK
	) -> void:
		box = detection_box
		confidence = detection_confidence
		number = assigned
		track_id = id

	func centre() -> Vector2:
		return Vector2(box.position) + Vector2(box.size) * 0.5


## Kept for a grace period, so one missed poll doesn't renumber the frame.
class _Track:
	var number: int
	var track_id: int
	var box: Rect2i
	var last_seen_seconds: float

	func _init(assigned: int, id: int, seen_box: Rect2i, at_seconds: float) -> void:
		number = assigned
		track_id = id
		box = seen_box
		last_seen_seconds = at_seconds

	func centre() -> Vector2:
		return Vector2(box.position) + Vector2(box.size) * 0.5


@onready var _timer: Timer = Timer.new()
@onready var _http: HTTPRequest = HTTPRequest.new()

var _rig: Node = null
var _visibility_source: Node = null
var _link_source: Node = null
# Stops the deferred initial publish from repeating a link-down that already
# fired.
var _published_link_state: bool = false
var _request_in_flight: bool = false
var _warned_about_missing_rig: bool = false
# Makes every multipart boundary unique.
var _boundary_counter: int = 0
var _tracks: Array[_Track] = []
# Only ever increases.
var _next_track_id: int = 1


func _ready() -> void:
	_timer.wait_time = poll_interval_seconds
	_timer.autostart = false
	_timer.one_shot = false
	add_child(_timer)
	_timer.timeout.connect(_on_poll_tick)

	_http.timeout = request_timeout_seconds
	_http.use_threads = true
	add_child(_http)
	_http.request_completed.connect(_on_request_completed)

	if visibility_source_path != NodePath():
		_visibility_source = get_node_or_null(visibility_source_path)
		if _visibility_source is CanvasItem:
			(_visibility_source as CanvasItem).visibility_changed.connect(_on_visibility_source_changed)

	if link_source_path != NodePath():
		var candidate := get_node_or_null(link_source_path)
		# Anything that isn't a link is treated as no link, same as in FpvPanel,
		# so the two never disagree about the signal.
		if candidate != null and candidate.has_method("is_blacked_out"):
			_link_source = candidate
			_link_source.connect("blackout_changed", _on_link_blackout_changed)
		else:
			push_warning(
				"HelipadDetectionClient cannot use link_source_path \"%s\" " % link_source_path
				+ "(missing, or not an FpvSignalLink); polling is never paused by link state."
			)

	_apply_timer_paused_state()
	_timer.start()
	set_process(true)
	# Say so if the link is already down at start. Deferred so siblings that
	# connect in their own _ready still hear it.
	_publish_initial_link_state.call_deferred()


func _process(_delta: float) -> void:
	if _rig != null:
		set_process(false)
		return
	_resolve_rig()


func _resolve_rig() -> void:
	_rig = get_tree().get_first_node_in_group(FPV_RIG_GROUP)
	if _rig == null:
		if not _warned_about_missing_rig:
			_warned_about_missing_rig = true
			push_warning(
				"HelipadDetectionClient found no node in the \"%s\" group yet; "
				% FPV_RIG_GROUP + "polling stays idle until one appears."
			)
		return
	set_process(false)


func _on_visibility_source_changed() -> void:
	_apply_timer_paused_state()


## Losing the link cancels the request in flight and publishes "unreachable",
## so the overlay doesn't keep showing an old hit over a dead feed.
func _on_link_blackout_changed(blacked_out: bool) -> void:
	if blacked_out:
		_abandon_in_flight_request()
	_apply_timer_paused_state()
	if blacked_out:
		_publish_link_down()


func _publish_initial_link_state() -> void:
	if not is_inside_tree():
		return
	if _published_link_state:
		return
	if not _is_link_up():
		_publish_link_down()


func _publish_link_down() -> void:
	_published_link_state = true
	detection_unreachable.emit("link_down")


func _abandon_in_flight_request() -> void:
	if not _request_in_flight:
		return
	# Clear the flag too, or the next poll would be skipped forever.
	_http.cancel_request()
	_request_in_flight = false


func _is_visibility_source_visible() -> bool:
	if _visibility_source == null:
		return true
	if _visibility_source is CanvasItem:
		return (_visibility_source as CanvasItem).is_visible_in_tree()
	return true


func _is_link_up() -> bool:
	if _link_source == null:
		return true
	return not bool(_link_source.call("is_blacked_out"))


## The only place that pauses polling: disabled, panel hidden, or link down.
func _apply_timer_paused_state() -> void:
	if _timer == null:
		return
	_timer.paused = not (
		polling_enabled and _is_visibility_source_visible() and _is_link_up()
	)


func _on_poll_tick() -> void:
	if _request_in_flight:
		# HTTPRequest allows one request at a time, so skip this tick.
		return
	if _rig == null:
		_resolve_rig()
		if _rig == null:
			return
	var frame: PackedByteArray = _rig.call("get_latest_frame")
	if frame.is_empty():
		return
	_send_frame(frame)


func _send_frame(frame: PackedByteArray) -> void:
	var boundary := _make_boundary()
	var body := _build_multipart_body(frame, boundary)
	var headers := PackedStringArray([
		"Content-Type: multipart/form-data; boundary=" + boundary,
	])
	_request_in_flight = true
	var err := _http.request_raw(
		service_base_url + DETECT_PATH, headers, HTTPClient.METHOD_POST, body
	)
	if err != OK:
		_request_in_flight = false
		detection_unreachable.emit("local_request_error:%d" % err)


func _on_request_completed(
	result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray
) -> void:
	_request_in_flight = false
	# A response that raced a link drop describes a picture the player never
	# saw.
	if not _is_link_up():
		return
	if result != HTTPRequest.RESULT_SUCCESS:
		detection_unreachable.emit(_reason_for_result(result))
		return
	if response_code != 200:
		detection_unreachable.emit("http_%d" % response_code)
		return
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not (parsed is Dictionary) or not (parsed as Dictionary).has("found"):
		detection_unreachable.emit("malformed_response")
		return
	var payload: Dictionary = parsed

	# The service says which class is landable (YOLO_TARGET_CLASS_NAME), so read
	# it from the response instead of hard-coding it. A response without it is
	# malformed, found or not.
	var declared: Variant = payload.get("target_class_name")
	if not (declared is String) or (declared as String).strip_edges().is_empty():
		detection_unreachable.emit("malformed_response")
		return
	# Compare the stripped value, the same one checked above.
	var landable_class := (declared as String).strip_edges()

	if payload.get("found") != true:
		_publish(([] as Array[Rect2i]), ([] as Array[float]))
		return

	# found=true without a usable headline box is malformed.
	var box: Variant = payload.get("box")
	if not (box is Dictionary):
		detection_unreachable.emit("malformed_response")
		return
	var box_dict: Dictionary = box
	if not (
		box_dict.has("x") and box_dict.has("y")
		and box_dict.has("width") and box_dict.has("height")
	):
		detection_unreachable.emit("malformed_response")
		return
	var best_box := Rect2i(
		int(box_dict["x"]), int(box_dict["y"]),
		int(box_dict["width"]), int(box_dict["height"]),
	)
	var best_confidence: float = float(payload.get("confidence", 0.0))

	var boxes: Array[Rect2i] = []
	var confidences: Array[float] = []
	var listed: Variant = payload.get("detections")
	if listed is Array:
		for entry in (listed as Array):
			if not (entry is Dictionary):
				continue
			var item: Dictionary = entry
			if str(item.get("class_name", "")) != landable_class:
				continue
			var item_box: Variant = item.get("box")
			if not (item_box is Dictionary):
				continue
			var item_box_dict: Dictionary = item_box
			if not (
				item_box_dict.has("x") and item_box_dict.has("y")
				and item_box_dict.has("width") and item_box_dict.has("height")
			):
				continue
			boxes.append(Rect2i(
				int(item_box_dict["x"]), int(item_box_dict["y"]),
				int(item_box_dict["width"]), int(item_box_dict["height"]),
			))
			confidences.append(float(item.get("confidence", 0.0)))

	# Use the headline box only if the service sent no list at all. If a list
	# was sent, it wins even when empty, or a non-landable headline (say, a bus)
	# would slip past the class filter.
	if boxes.is_empty() and not (listed is Array):
		boxes.append(best_box)
		confidences.append(best_confidence)

	_publish(boxes, confidences)


func _publish(boxes: Array[Rect2i], confidences: Array[float]) -> void:
	detections_updated.emit(_assign_numbers(boxes, confidences))


## Never shorter than one poll interval plus the timeout. The interval is a
## setting, and a shorter grace would renumber every pad between polls.
func get_number_grace_seconds() -> float:
	return maxf(number_grace_seconds, poll_interval_seconds + request_timeout_seconds)


## Seconds since the engine started. Not summed in _process, which stops
## once the rig is found.
func _now_seconds() -> float:
	return float(Time.get_ticks_msec()) / 1000.0


## Gives each box a number, keeping numbers on the pads that had them. Pairs are
## matched closest first, so two pads passing near each other don't swap.
func _assign_numbers(boxes: Array[Rect2i], confidences: Array[float]) -> Array:
	var now := _now_seconds()
	_prune_expired_tracks(now)

	var pairs: Array = []
	for box_index in boxes.size():
		var box: Rect2i = boxes[box_index]
		var reach: float = maxf(float(box.size.x), float(box.size.y)) * match_radius_factor
		var box_centre := Vector2(box.position) + Vector2(box.size) * 0.5
		for track_index in _tracks.size():
			var distance := box_centre.distance_to(_tracks[track_index].centre())
			if distance <= reach:
				pairs.append({"distance": distance, "box": box_index, "track": track_index})
	pairs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["distance"]) < float(b["distance"])
	)

	var matched_track: Dictionary = {}
	var claimed_tracks: Dictionary = {}
	for pair in pairs:
		var box_index: int = int(pair["box"])
		var track_index: int = int(pair["track"])
		if matched_track.has(box_index) or claimed_tracks.has(track_index):
			continue
		matched_track[box_index] = _tracks[track_index]
		claimed_tracks[track_index] = true
		_tracks[track_index].box = boxes[box_index]
		_tracks[track_index].last_seen_seconds = now

	var detections: Array = []
	for box_index in boxes.size():
		var number := NO_NUMBER
		var track_id := NO_TRACK
		if matched_track.has(box_index):
			var known: _Track = matched_track[box_index]
			number = known.number
			track_id = known.track_id
		else:
			number = _lowest_unused_number()
			if number != NO_NUMBER:
				# New pad: fresh id, even if it reuses an old number.
				track_id = _next_track_id
				_next_track_id += 1
				_tracks.append(_Track.new(number, track_id, boxes[box_index], now))
		detections.append(
			TrackedDetection.new(
				boxes[box_index], confidences[box_index], number, track_id
			)
		)
	return detections


func _prune_expired_tracks(now: float) -> void:
	var grace := get_number_grace_seconds()
	var kept: Array[_Track] = []
	for track in _tracks:
		if now - track.last_seen_seconds <= grace:
			kept.append(track)
	_tracks = kept


## Lowest free number, or NO_NUMBER if all nine are taken.
func _lowest_unused_number() -> int:
	var taken: Dictionary = {}
	for track in _tracks:
		taken[track.number] = true
	for candidate in range(1, MAX_NUMBER + 1):
		if not taken.has(candidate):
			return candidate
	return NO_NUMBER


func _reason_for_result(result: int) -> String:
	match result:
		HTTPRequest.RESULT_CANT_CONNECT:
			return "cant_connect"
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "cant_resolve"
		HTTPRequest.RESULT_CONNECTION_ERROR:
			return "connection_error"
		HTTPRequest.RESULT_TIMEOUT:
			return "timeout"
		_:
			return "transport_error:%d" % result


func _make_boundary() -> String:
	_boundary_counter += 1
	return "----GodotHelipadBoundary%d_%d" % [Time.get_ticks_usec(), _boundary_counter]


## multipart/form-data with one part named "file", which is all the service
## accepts.
func _build_multipart_body(file_bytes: PackedByteArray, boundary: String) -> PackedByteArray:
	var head := (
		"--%s\r\n" % boundary
		+ "Content-Disposition: form-data; name=\"%s\"; filename=\"%s\"\r\n"
		% [FILE_FIELD_NAME, FILE_FIELD_FILENAME]
		+ "Content-Type: image/png\r\n\r\n"
	)
	var tail := "\r\n--%s--\r\n" % boundary
	var body := PackedByteArray()
	body.append_array(head.to_utf8_buffer())
	body.append_array(file_bytes)
	body.append_array(tail.to_utf8_buffer())
	return body
