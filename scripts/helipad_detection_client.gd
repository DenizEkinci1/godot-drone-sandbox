class_name HelipadDetectionClient
extends Node
##
## Polls the FPV rig's latest captured frame and sends it to the local
## helipad-detector Python service over real HTTP.
##
## This node only fetches and classifies; it never draws anything. The result
## is published as one of three signals - detection_hit, detection_clear, or
## detection_unreachable - and HelipadDetectionOverlay is the only thing that
## turns those into pixels. Nothing here touches FpvCameraRig's capture cadence
## or FpvPanel's layout; both are read through their existing public API only.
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

## The FpvSignalLink whose blackout state gates polling. When the downlink is
## down the drone is not sending usable pictures, so there is nothing to detect
## in: polling stops until the link returns. Left unset, polling is never
## paused by link state, which is how every pre-link caller still behaves.
@export var link_source_path: NodePath

const FPV_RIG_GROUP := &"fpv_rig"
const DETECT_PATH := "/detect"
const FILE_FIELD_NAME := "file"
const FILE_FIELD_FILENAME := "frame.png"

## Emitted when the service reports a hit. box is in the rig's fpv_resolution
## pixel space, not screen space - the overlay is responsible for mapping it.
signal detection_hit(box: Rect2i, confidence: float)
## Emitted when the service responds normally but reports no detection.
signal detection_clear()
## Emitted for every non-usable outcome: transport failure, timeout, an HTTP
## error status, or a response body that does not match the expected shape.
signal detection_unreachable(reason: String)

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
	if payload.get("found") != true:
		detection_clear.emit()
		return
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
	var confidence: float = float(payload.get("confidence", 0.0))
	detection_hit.emit(
		Rect2i(
			int(box_dict["x"]), int(box_dict["y"]),
			int(box_dict["width"]), int(box_dict["height"]),
		),
		confidence,
	)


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
