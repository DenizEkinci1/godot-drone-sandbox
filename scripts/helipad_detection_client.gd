class_name HelipadDetectionClient
extends Node
##
## Polls the FPV rig's latest captured frame and sends it to the local
## helipad-detector Python service over real HTTP.
##
## This node only fetches, classifies and tracks; it never draws anything. The
## result is published as one of two signals - detections_updated carrying the
## whole current set, or detection_unreachable - and HelipadDetectionOverlay is
## the only thing that turns those into pixels. Nothing here touches
## FpvCameraRig's capture cadence or FpvPanel's layout; both are read through
## their existing public API only.
##
## Tracking lives here rather than in a sibling node because the grace period a
## number survives on is defined against the poll cadence, and this node is what
## owns that cadence. Numbers are the player's handle on a pad: they press one
## to land at it, so a number that moved between polls would land the drone at
## the wrong pad.
##
## Every distinct HTTPRequest failure - cannot connect, cannot resolve, a
## connection error, a timeout, an HTTP error status, or a response body that
## does not parse as the expected JSON shape - is folded into the same
## "unreachable" outcome, because a player-facing HUD only needs to know
## "no usable answer right now", and treating every non-success path the same
## way is what keeps a single bug in one branch from ever reaching a crash.

## Base URL of the detection service. Matches services/helipad-detector's own
## documented default; not runtime-configurable by design (see task exclusions).
@export var service_base_url: String = "http://127.0.0.1:8000"

## Seconds between two polls. ~300ms per the task's own request; kept well
## inside the rig's own 2-5 fps capture cadence, so most polls see a fresh frame.
@export_range(0.05, 5.0, 0.05) var poll_interval_seconds: float = 0.3:
	set(value):
		poll_interval_seconds = maxf(0.05, value)
		if _timer != null:
			_timer.wait_time = poll_interval_seconds

## How long one request may take before HTTPRequest reports RESULT_TIMEOUT.
@export_range(0.1, 30.0, 0.1) var request_timeout_seconds: float = 1.5:
	set(value):
		request_timeout_seconds = maxf(0.1, value)
		if _http != null:
			_http.timeout = request_timeout_seconds

## When false, polling stops entirely (Timer paused) regardless of visibility.
@export var polling_enabled: bool = true:
	set(value):
		polling_enabled = value
		_apply_timer_paused_state()

## The Control whose visibility gates polling - FpvPanel hides itself on a
## narrow window, and there is nothing useful to fetch for a panel nobody can
## see. Left unset, polling is never paused by visibility.
@export var visibility_source_path: NodePath

## Floor on how long a number and its identity survive without being reported.
##
## Defaults above AutoLandingController.detection_timeout_seconds (3.0 s) on
## purpose: a landing waits that long for its pad before giving up, and if the
## identity it is holding expires first, a pad that merely blinked comes back as
## a different pad and the landing aborts with the pad in plain view. Nothing
## reads this across nodes - tests/static_check.gd asserts the relationship on
## the shipped scene instead, so changing either number fails a gate rather than
## quietly reopening the gap.
##
## The value actually used is get_number_grace_seconds(), which never falls
## below the current poll cadence - see there for why a fixed floor alone is
## not enough.
@export_range(0.0, 10.0, 0.05) var number_grace_seconds: float = 3.5

## How far a box may move between polls and still be recognised as the same pad,
## as a multiple of its own larger side.
##
## Expressed relative to the box rather than in absolute pixels because a pad
## 40 m away is a handful of pixels wide and one 8 m away fills the frame: the
## same absolute tolerance would be far too loose for the first and far too
## tight for the second. Above this, a pad is treated as new and gets a new
## number, which is the safe direction to fail - a renumbered pad is visible to
## the player, whereas a number silently adopted by a different pad is not.
@export_range(0.1, 10.0, 0.1) var match_radius_factor: float = 1.5

## The FpvSignalLink whose blackout state gates polling. When the downlink is
## down the drone is not sending usable pictures, so there is nothing to detect
## in: polling stops until the link returns. Left unset, polling is never
## paused by link state, which is how every pre-link caller still behaves.
@export var link_source_path: NodePath

const FPV_RIG_GROUP := &"fpv_rig"
const DETECT_PATH := "/detect"
const FILE_FIELD_NAME := "file"
const FILE_FIELD_FILENAME := "frame.png"

## Numbers the player can actually press. A tenth simultaneous pad is still
## reported and still drawn - it is simply not selectable, which is honest,
## rather than being hidden or renumbering the nine that already have a number.
const MAX_NUMBER := 9

## Number meaning "visible but not selectable".
const NO_NUMBER := 0

## Track id meaning "not tracked", which is what an unnumbered pad carries.
const NO_TRACK := 0

## Emitted on every usable answer with the WHOLE current set, which is empty
## when the service responded normally and found nothing. One signal rather than
## a hit/clear pair because a consumer needs the set, not an edge: with several
## pads in frame, "one of them went away" is not something an edge can say.
##
## Each entry is a TrackedDetection. Boxes are in the rig's fpv_resolution pixel
## space, not screen space - the overlay is responsible for mapping them.
signal detections_updated(detections: Array)
## Emitted for every non-usable outcome: transport failure, timeout, an HTTP
## error status, or a response body that does not match the expected shape.
signal detection_unreachable(reason: String)

## One tracked detection: where it is, how sure the detector is, and which key
## the player presses to select it.
class TrackedDetection:
	## In the rig's fpv_resolution pixel space, exactly as the service reported.
	var box: Rect2i
	var confidence: float
	## 1..9, or NO_NUMBER when more than nine pads are in frame at once.
	##
	## This is a KEY, not an identity. It is deliberately small so the player can
	## press it, which means it has to be reused: when a pad stops being reported
	## for long enough, its number goes back in the pool and the next new pad
	## takes it. Anything that must still mean "the same pad" a second later has
	## to use track_id instead.
	var number: int
	## Identity. Monotonic within this client's lifetime and never reused, so an
	## id belonging to a pad that has gone away is never handed to a later one.
	## What this does NOT claim: a pad appearing close enough to a live track to
	## match it by proximity inherits that track, and with it that id - which is
	## the tracker doing its job, since two pads that close are not separable
	## from detections alone. NO_TRACK when the pad is not tracked at all, which
	## is the case past the ninth.
	var track_id: int

	func _init(
		detection_box: Rect2i, detection_confidence: float,
		assigned: int, id: int = NO_TRACK
	) -> void:
		box = detection_box
		confidence = detection_confidence
		number = assigned
		track_id = id

	## Centre in the same pixel space, which is what frames are matched on.
	func centre() -> Vector2:
		return Vector2(box.position) + Vector2(box.size) * 0.5


## What a number is currently attached to. Kept for a short while after the pad
## stops being reported, so a single missed poll does not renumber the frame.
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
## Set the moment a down-link is published by any route. Its only job is to stop
## the one deferred initial publish from repeating an edge that already fired in
## the same frame; it is never cleared, because that deferred call runs exactly
## once and nothing reads the flag afterwards.
var _published_link_state: bool = false
var _request_in_flight: bool = false
var _warned_about_missing_rig: bool = false
## Counter folded into each request's boundary marker so two boundaries never
## collide within this node's lifetime, which matters because a colliding
## boundary embedded in the PNG bytes would corrupt the parse on the far end.
var _boundary_counter: int = 0
## Live number assignments, including ones inside their grace period.
var _tracks: Array[_Track] = []
## Next identity to hand out. Only ever increases, so an id is never reused.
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
		# A node that resolves but is not a link is worse than no link at all:
		# an unguarded call() would fail closed here and fail open in the panel,
		# leaving a clean picture over dead detection. Both consumers therefore
		# check the shape first and fall back to "no link", which is the one
		# state they already agree on. Mirrors the `is CanvasItem` guard the
		# visibility source has used since this file was written.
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
	# Publishing is otherwise edge-triggered, so a client that becomes ready
	# while the link is already down would never say so and its overlay would
	# sit in the clear state over a dead feed. Deferred rather than emitted
	# here because sibling consumers connect in their own _ready, which for a
	# node declared after this one has not run yet.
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


## Losing the link is a detection outcome, not just a reason to stop asking.
##
## Pausing the timer alone would leave the last result standing: the overlay
## only changes state when one of the three signals fires, so a hit drawn just
## before a blackout would keep its box and its percentage on top of a feed that
## is no longer showing anything. Worse, a request already in flight when the
## link drops would land up to request_timeout_seconds later and publish a fresh
## hit from a picture the player never saw.
##
## So going down cancels the outstanding request and publishes "unreachable",
## which is the state that already means "no usable answer right now" and that
## the overlay already renders as "Sinyal yok".
func _on_link_blackout_changed(blacked_out: bool) -> void:
	if blacked_out:
		_abandon_in_flight_request()
	_apply_timer_paused_state()
	if blacked_out:
		_publish_link_down()


func _publish_initial_link_state() -> void:
	if not is_inside_tree():
		return
	# A real edge landing before this deferred call runs has already published
	# the same outcome; publishing again would put two identical entries in
	# front of every consumer, including the detection history this delivery
	# adds later, which counts what it is told.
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
	# cancel_request() is safe to call when nothing is pending, but the flag has
	# to be cleared either way or the next poll after recovery would be skipped
	# by the single-in-flight guard forever.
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


## The one place that decides whether polling runs. Every reason to stop -
## disabled by configuration, a panel nobody can see, a downlink that is down -
## is ANDed here rather than each owning its own pause flag, so two reasons
## overlapping can never leave the timer running.
func _apply_timer_paused_state() -> void:
	if _timer == null:
		return
	_timer.paused = not (
		polling_enabled and _is_visibility_source_visible() and _is_link_up()
	)


func _on_poll_tick() -> void:
	if _request_in_flight:
		# A poll firing while the previous request is still outstanding is
		# skipped rather than queued - matching HTTPRequest's own single
		# in-flight-request constraint (a second call while busy is ERR_BUSY).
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
	# A response that was already on the wire when the link dropped describes a
	# picture the player never received. Cancelling above usually prevents this
	# from arriving at all; dropping it here as well means a response that races
	# the cancel cannot publish a hit from a dead downlink either.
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

	# Which class may be landed at is the SERVICE's answer, not this client's.
	# It is configurable there (YOLO_TARGET_CLASS_NAME), so a client holding its
	# own constant is guessing - and it got the guess wrong in both directions
	# before this: it offered a bus as a landing pad when the service was aimed
	# at something else, and then, once that was filtered out, published nothing
	# at all against a service correctly reporting a find.
	#
	# Checked before the miss return below, not after, so the rule has no
	# exception: a response that does not say what it was looking for is
	# malformed whether it found something or not. Review found the two orders
	# disagreeing with the README, and one rule is easier to be right about than
	# one rule with a carve-out.
	# Type-checked like every other field this handler reads, and for the same
	# reason: str() launders a null into "<null>" and the number 42 into "42",
	# both of which clear an emptiness test, match no detection, and leave the
	# client announcing a confident empty set. That reads to the player exactly
	# like a working service seeing nothing, which is the one thing the
	# malformed path exists to tell apart.
	#
	# strip_edges() matches the service's handling for ASCII whitespace, which is
	# all this service can produce: both backends send a value Python's str.strip()
	# has already normalised. It is NOT a claim that the two ends agree in general
	# - measured in a real Godot run, strip_edges() leaves U+00A0 and U+3000 in
	# place while Python's strip() removes them, so a non-breaking-space-padded
	# declaration would clear this guard and match nothing. The service refuses
	# such a value before it reaches the wire, so the route is only open to a
	# proxy or a reimplementation of this endpoint; recorded rather than
	# over-claimed, because the previous version of this comment asserted the
	# general agreement and review pass 12 measured it false.
	var declared: Variant = payload.get("target_class_name")
	if not (declared is String) or (declared as String).strip_edges().is_empty():
		detection_unreachable.emit("malformed_response")
		return
	# Stripped, not raw. The guard above strips to DECIDE whether the declaration
	# is empty; comparing the raw value three lines later would mean the value
	# validated and the value matched are different values. A service aimed at
	# "bus " - one trailing space in a .env or a shell export - would then clear
	# this guard, match no detection, and get published as a confident empty set:
	# exactly the outcome the comment above says this guard exists to prevent.
	var landable_class := (declared as String).strip_edges()

	if payload.get("found") != true:
		_publish(([] as Array[Rect2i]), ([] as Array[float]))
		return

	# The headline answer is parsed first and always: it is the one field every
	# backend has always sent, and a response claiming found without a usable
	# box is malformed however many entries its detections array has.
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

	# The headline answer stands in only when the backend reported NO list at
	# all - an older service, or one that does not enumerate what it saw. Then
	# the single box is all there is and dropping it would lose a real pad.
	#
	# When a list IS present, it is authoritative even if nothing in it is
	# landable. Falling back there would undo the class filter above at exactly
	# the moment it did its job: a YOLO backend aimed at some other class
	# reports found=true with, say, a bus as its headline, and this would hand
	# the player a bus with a number on it and fly the drone at it. Measured in
	# review: a body with found=true, a bus headline and no helipad in the list
	# published that bus as pad 1 with a track id of its own.
	if boxes.is_empty() and not (listed is Array):
		boxes.append(best_box)
		confidences.append(best_confidence)

	_publish(boxes, confidences)


func _publish(boxes: Array[Rect2i], confidences: Array[float]) -> void:
	detections_updated.emit(_assign_numbers(boxes, confidences))


## How long a number survives without being reported.
##
## Never shorter than a poll interval plus a request timeout, whatever the
## exported floor says, because those are runtime-adjustable: the settings menu
## can widen the detection interval to seconds, and a grace period shorter than
## the gap between two answers would expire every number between every pair of
## healthy polls. Every pad in frame would then be renumbered continuously, and
## the number the player is reading would not be the number they press.
func get_number_grace_seconds() -> float:
	return maxf(number_grace_seconds, poll_interval_seconds + request_timeout_seconds)


## Monotonic seconds. Real time rather than an accumulated _process delta,
## because _process here stops the moment the rig resolves.
func _now_seconds() -> float:
	return float(Time.get_ticks_msec()) / 1000.0


## Turns this poll's boxes into numbered detections, keeping each number on the
## pad it was already attached to.
##
## Matching is greedy by ascending distance rather than first-come: taking each
## incoming box and giving it its own nearest track lets one track be claimed by
## a box that is not its own best match, which is how two pads passing close
## together swap numbers. Sorting every pair by distance and consuming the
## closest first gives each track to the box that is genuinely nearest it.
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
			# The same pad as last poll: it keeps both its key and its identity.
			var known: _Track = matched_track[box_index]
			number = known.number
			track_id = known.track_id
		else:
			number = _lowest_unused_number()
			if number != NO_NUMBER:
				# A pad nothing was tracking. It may well be reusing a number a
				# different pad held earlier, which is exactly why it gets a
				# fresh identity that nothing can already be holding.
				track_id = _next_track_id
				_next_track_id += 1
				_tracks.append(_Track.new(number, track_id, boxes[box_index], now))
		detections.append(
			TrackedDetection.new(
				boxes[box_index], confidences[box_index], number, track_id
			)
		)
	return detections


## Drops a number once nothing has been reported for it inside the grace period.
func _prune_expired_tracks(now: float) -> void:
	var grace := get_number_grace_seconds()
	var kept: Array[_Track] = []
	for track in _tracks:
		if now - track.last_seen_seconds <= grace:
			kept.append(track)
	_tracks = kept


## The lowest number 1..9 nothing currently holds, or NO_NUMBER when all nine
## are taken. Lowest rather than next-highest so the numbers on screen stay a
## short, stable run instead of climbing for the length of the session.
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


## Builds an RFC 7578 multipart/form-data body carrying exactly one file part
## named "file", matching the shape services/helipad-detector's own hardened
## parser requires (and rejects anything else with a clear 400).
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
