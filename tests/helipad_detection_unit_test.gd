extends SceneTree
##
## FG1 - detection bridge unit gate.
##
## Everything here is provable without a rendering device or a live network
## call: the multipart wire format, the HTTPRequest failure-code mapping, the
## letterbox-aware coordinate math, the percentage label format, the
## single-in-flight poll guard, and the visibility-based pause. The hit and
## service-down/recovery paths against a real running service need a drawn
## frame and a live process and are proven by the windowed scenario instead.
##
##   bash tools/godot.sh --headless --path . --script res://tests/helipad_detection_unit_test.gd

# The global class_name registry is built by the editor and is not available to
# a plain `--script` run, so both types are preloaded explicitly (matching the
# established pattern in fpv_unit_test.gd).
const ClientScript := preload("res://scripts/helipad_detection_client.gd")
const OverlayScript := preload("res://scripts/helipad_detection_overlay.gd")

var _failures: Array[String] = []
var _checks: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var client := ClientScript.new()
	root.add_child(client)
	await process_frame
	await process_frame

	_multipart_body_has_the_expected_shape(client)
	_multipart_boundaries_are_unique_per_request(client)
	_every_documented_http_failure_maps_to_a_stable_reason(client)
	_an_unknown_result_code_still_maps_to_something_stable(client)
	_single_in_flight_guard_skips_a_tick_while_busy(client)
	await _polling_pauses_and_resumes_with_visibility(client)

	var overlay := OverlayScript.new()
	root.add_child(overlay)
	await process_frame
	overlay.set_process(false)

	_coordinate_mapping_is_identity_when_sizes_match(overlay)
	_coordinate_mapping_letterboxes_a_wide_texture_in_a_square_panel(overlay)
	_coordinate_mapping_letterboxes_a_wide_texture_in_a_tall_panel(overlay)
	# Awaited. Without it this returns at its first `await process_frame` and the
	# suite prints its result and quits before a single one of its checks runs -
	# which is what it did from the day it was written until the multi-target
	# work counted its checks against a baseline and found four missing.
	await _percentage_label_matches_round_half_up_of_confidence()

	await _numbers_stay_on_the_pad_they_were_given_to()
	await _a_pad_that_misses_one_poll_keeps_its_number()
	await _a_pad_gone_past_the_grace_period_loses_its_number()
	await _two_pads_passing_close_together_do_not_swap_numbers()
	await _a_tenth_pad_is_reported_without_a_number()
	await _only_landable_detections_are_numbered()
	await _a_response_with_no_detections_array_still_reports_its_pad()
	await _a_list_with_nothing_landable_in_it_offers_nothing()
	await _the_service_decides_which_class_may_be_landed_at()
	await _a_padded_declaration_still_names_the_class_it_names()
	await _a_response_that_declares_no_target_class_is_refused()

	print("HELIPAD_DETECTION_UNIT_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	for failure in _failures:
		printerr("FAIL: ", failure)
	quit(1 if not _failures.is_empty() else 0)


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-56s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])
		print("  FAIL %-56s %s" % [name, detail])


func _multipart_body_has_the_expected_shape(client: Node) -> void:
	var boundary: String = client.call("_make_boundary")
	var payload := PackedByteArray([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3])
	var body: PackedByteArray = client.call("_build_multipart_body", payload, boundary)

	var head := (
		"--%s\r\n" % boundary
		+ "Content-Disposition: form-data; name=\"file\"; filename=\"frame.png\"\r\n"
		+ "Content-Type: image/png\r\n\r\n"
	)
	var tail := "\r\n--%s--\r\n" % boundary
	var head_bytes := head.to_utf8_buffer()
	var tail_bytes := tail.to_utf8_buffer()

	_check(
		"body_starts_with_boundary_and_headers",
		body.slice(0, head_bytes.size()) == head_bytes,
		"expected exact head bytes for boundary %s" % boundary,
	)
	_check(
		"body_carries_the_file_bytes_unmodified",
		body.slice(head_bytes.size(), head_bytes.size() + payload.size()) == payload,
		"the PNG bytes must pass through untouched, including the leading PNG signature",
	)
	_check(
		"body_ends_with_the_closing_boundary",
		body.slice(body.size() - tail_bytes.size()) == tail_bytes,
		"expected exact tail bytes for boundary %s" % boundary,
	)
	_check(
		"body_length_is_exactly_head_plus_payload_plus_tail",
		body.size() == head_bytes.size() + payload.size() + tail_bytes.size(),
		"no stray bytes anywhere in the body",
	)


func _multipart_boundaries_are_unique_per_request(client: Node) -> void:
	var seen: Dictionary = {}
	var collisions := 0
	for i in range(50):
		var boundary: String = client.call("_make_boundary")
		if seen.has(boundary):
			collisions += 1
		seen[boundary] = true
	_check(
		"fifty_boundaries_in_a_row_never_collide",
		collisions == 0,
		"%d collisions out of 50 generated boundaries" % collisions,
	)


func _every_documented_http_failure_maps_to_a_stable_reason(client: Node) -> void:
	var cases := {
		HTTPRequest.RESULT_CANT_CONNECT: "cant_connect",
		HTTPRequest.RESULT_CANT_RESOLVE: "cant_resolve",
		HTTPRequest.RESULT_CONNECTION_ERROR: "connection_error",
		HTTPRequest.RESULT_TIMEOUT: "timeout",
	}
	for result_code in cases:
		var reason: String = client.call("_reason_for_result", result_code)
		_check(
			"result_code_%d_maps_to_%s" % [result_code, cases[result_code]],
			reason == cases[result_code],
			"got %s" % reason,
		)


func _an_unknown_result_code_still_maps_to_something_stable(client: Node) -> void:
	var reason: String = client.call("_reason_for_result", 999)
	_check(
		"unknown_result_code_falls_back_to_a_labelled_transport_error",
		reason == "transport_error:999",
		"got %s - an unmapped HTTPRequest result must never be silently dropped" % reason,
	)


func _single_in_flight_guard_skips_a_tick_while_busy(client: Node) -> void:
	var StubRig := GDScript.new()
	StubRig.source_code = (
		"extends Node\n"
		+ "var calls: int = 0\n"
		+ "func get_latest_frame() -> PackedByteArray:\n"
		+ "\tcalls += 1\n"
		+ "\treturn PackedByteArray([1, 2, 3])\n"
	)
	StubRig.reload()
	var stub_rig = StubRig.new()
	root.add_child(stub_rig)

	client.set("_rig", stub_rig)
	client.set("_request_in_flight", true)
	client.call("_on_poll_tick")
	_check(
		"a_tick_while_a_request_is_in_flight_never_touches_the_rig",
		stub_rig.calls == 0,
		"get_latest_frame was called %d times while busy" % stub_rig.calls,
	)
	stub_rig.queue_free()


func _polling_pauses_and_resumes_with_visibility(client: Node) -> void:
	var source := Control.new()
	root.add_child(source)
	source.visible = true
	await process_frame

	client.set("_visibility_source", source)
	client.call("_apply_timer_paused_state")
	var timer: Timer = client.get("_timer")
	_check(
		"timer_runs_while_the_visibility_source_is_visible",
		not timer.paused,
		"Timer.paused=%s while source.visible=true" % timer.paused,
	)

	source.visible = false
	await process_frame
	client.call("_apply_timer_paused_state")
	_check(
		"timer_pauses_when_the_visibility_source_hides",
		timer.paused,
		"Timer.paused=%s while source.visible=false" % timer.paused,
	)

	source.visible = true
	await process_frame
	client.call("_apply_timer_paused_state")
	_check(
		"timer_resumes_when_the_visibility_source_is_visible_again",
		not timer.paused,
		"Timer.paused=%s after source became visible again" % timer.paused,
	)
	source.queue_free()


func _make_stub_panel_and_rig(panel_size: Vector2i, fpv_resolution: Vector2i) -> Node:
	var script := GDScript.new()
	script.source_code = (
		"extends Control\n"
		+ "var panel_size: Vector2i = Vector2i(%d, %d)\n" % [panel_size.x, panel_size.y]
		+ "var fpv_resolution: Vector2i = Vector2i(%d, %d)\n" % [fpv_resolution.x, fpv_resolution.y]
	)
	script.reload()
	var node = script.new()
	root.add_child(node)
	return node


func _coordinate_mapping_is_identity_when_sizes_match(overlay: Control) -> void:
	var stub := _make_stub_panel_and_rig(Vector2i(320, 180), Vector2i(320, 180))
	overlay.set("_panel", stub)
	overlay.set("_rig", stub)
	overlay.size = Vector2(320, 180)
	var box: Rect2 = overlay.call("_box_in_local_space", Rect2i(100, 50, 40, 30))
	_check(
		"identity_mapping_preserves_position",
		box.position.is_equal_approx(Vector2(100, 50)),
		str(box),
	)
	_check(
		"identity_mapping_preserves_size",
		box.size.is_equal_approx(Vector2(40, 30)),
		str(box),
	)
	stub.queue_free()


func _coordinate_mapping_letterboxes_a_wide_texture_in_a_square_panel(overlay: Control) -> void:
	# 320x180 (16:9) into a 200x200 container: scale = min(200/320, 200/180)
	# = min(0.625, 1.111) = 0.625; displayed 200x112.5, vertical letterbox of
	# (200-112.5)/2 = 43.75 on each side.
	var stub := _make_stub_panel_and_rig(Vector2i(200, 200), Vector2i(320, 180))
	overlay.set("_panel", stub)
	overlay.set("_rig", stub)
	overlay.size = Vector2(200, 200)
	var box: Rect2 = overlay.call("_box_in_local_space", Rect2i(0, 0, 320, 180))
	_check("wide_in_square_offset_y", is_equal_approx(box.position.y, 43.75), str(box))
	_check("wide_in_square_offset_x", is_equal_approx(box.position.x, 0.0), str(box))
	_check("wide_in_square_width", is_equal_approx(box.size.x, 200.0), str(box))
	_check("wide_in_square_height", is_equal_approx(box.size.y, 112.5), str(box))
	stub.queue_free()


func _coordinate_mapping_letterboxes_a_wide_texture_in_a_tall_panel(overlay: Control) -> void:
	# 320x180 (16:9) into a 100x300 tall/narrow container: scale =
	# min(100/320, 300/180) = min(0.3125, 1.667) = 0.3125; displayed
	# 100x56.25, horizontal fit exact, vertical letterbox (300-56.25)/2 = 121.875.
	var stub := _make_stub_panel_and_rig(Vector2i(100, 300), Vector2i(320, 180))
	overlay.set("_panel", stub)
	overlay.set("_rig", stub)
	overlay.size = Vector2(100, 300)
	var box: Rect2 = overlay.call("_box_in_local_space", Rect2i(0, 0, 320, 180))
	_check("tall_container_offset_x", is_equal_approx(box.position.x, 0.0), str(box))
	_check("tall_container_offset_y", is_equal_approx(box.position.y, 121.875), str(box))
	_check("tall_container_width", is_equal_approx(box.size.x, 100.0), str(box))
	_check("tall_container_height", is_equal_approx(box.size.y, 56.25), str(box))
	stub.queue_free()


func _percentage_label_matches_round_half_up_of_confidence() -> void:
	var overlay := OverlayScript.new()
	root.add_child(overlay)
	await process_frame
	overlay.set_process(false)

	var cases := {
		0.9487: 95,
		0.5: 50,
		0.995: 100,
		0.501: 50,
	}
	var ClientScript := preload("res://scripts/helipad_detection_client.gd")
	for confidence in cases:
		# The label now leads with the number the player presses, because with
		# several pads in frame the number is what distinguishes one box from
		# another - repeating a sentence beside each of nine boxes would not.
		overlay.call(
			"_on_detections_updated",
			[ClientScript.TrackedDetection.new(Rect2i(0, 0, 10, 10), confidence, 3)],
		)
		var labels: Array = overlay.get("_hit_labels")
		var expected := "3 · %%%d" % cases[confidence]
		_check(
			"confidence_%s_formats_as_%s" % [confidence, expected],
			labels.size() >= 1 and labels[0].text == expected,
			"got %s" % ("<no label>" if labels.is_empty() else labels[0].text),
		)

	# A pad past the ninth carries no number and says so, rather than borrowing
	# one that belongs to another pad.
	overlay.call(
		"_on_detections_updated",
		[ClientScript.TrackedDetection.new(Rect2i(0, 0, 10, 10), 0.5, 0)],
	)
	var unnumbered: Array = overlay.get("_hit_labels")
	_check(
		"an_unnumbered_detection_shows_only_its_confidence",
		unnumbered[0].text == "%50",
		"got %s" % unnumbered[0].text,
	)
	overlay.queue_free()

## A client wired for fast expiry, so a grace-period test finishes in a quarter
## of a second instead of the two-plus seconds the shipped cadence implies.
##
## The floor is left at zero and the cadence numbers do the work, which is the
## same arithmetic the shipped client uses - the test is not reaching past
## get_number_grace_seconds() to a private field.
func _fast_client() -> Node:
	var client := ClientScript.new()
	client.number_grace_seconds = 0.0
	client.poll_interval_seconds = 0.05
	client.request_timeout_seconds = 0.1
	root.add_child(client)
	await process_frame
	return client


## Drives one real service answer through the client's own response handler,
## which is the path a poll actually takes: parse, filter, match, number, emit.
func _post_detections(client: Node, boxes: Array) -> Array:
	var items: Array = []
	for box in boxes:
		items.append({
			"class_name": "helipad",
			"confidence": 0.9,
			"box": {
				"x": box.position.x, "y": box.position.y,
				"width": box.size.x, "height": box.size.y,
			},
		})
	var first: Rect2i = boxes[0] if not boxes.is_empty() else Rect2i()
	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": not boxes.is_empty(),
		"box": {
			"x": first.position.x, "y": first.position.y,
			"width": first.size.x, "height": first.size.y,
		},
		"confidence": 0.9,
		"detections": items,
	}).to_utf8_buffer()
	var published: Array = []
	# A lambda captures a local by value, so rebinding `published` inside one
	# would leave the outer array empty. Mutating the array it already holds is
	# what actually reaches the caller.
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	client.detections_updated.disconnect(capture)
	return published


func _numbers_of(published: Array) -> Array:
	var numbers: Array = []
	for detection in published:
		numbers.append(int(detection.number))
	return numbers


## The whole point of a number: it names the same pad next frame as this one.
func _numbers_stay_on_the_pad_they_were_given_to() -> void:
	var client := await _fast_client()
	var left := Rect2i(20, 20, 40, 40)
	var right := Rect2i(240, 30, 40, 40)

	var first := _post_detections(client, [left, right])
	_check("two_pads_are_numbered_one_and_two",
		_numbers_of(first) == [1, 2], "got %s" % str(_numbers_of(first)))

	# Same pads, drifted a few pixels, and reported in the OPPOSITE order - a
	# number tied to list position rather than to the pad would swap here.
	await create_timer(0.06).timeout
	var second := _post_detections(
		client, [Rect2i(243, 33, 40, 40), Rect2i(23, 22, 40, 40)]
	)
	_check("numbers_follow_the_pad_not_the_list_order",
		_numbers_of(second) == [2, 1], "got %s" % str(_numbers_of(second)))

	client.queue_free()
	await process_frame


## One dropped poll is the ordinary case, not a new pad.
func _a_pad_that_misses_one_poll_keeps_its_number() -> void:
	var client := await _fast_client()
	var left := Rect2i(20, 20, 40, 40)
	var right := Rect2i(240, 30, 40, 40)

	_post_detections(client, [left, right])
	# Two things are needed for this case to be able to fail, and the first
	# version had neither; the second had only one. Real time must pass, so
	# something CAN expire - these settings put the grace at 0.05 + 0.1 = 0.15 s,
	# and the waits below sit inside it. And the polls must be shaped so that
	# renumbering from scratch would give a DIFFERENT answer from tracking: with
	# the same pads reported in the same order every time, a client that had
	# forgotten everything renumbers them 1, 2 and looks identical to one that
	# remembered. So the pad that stays is the SECOND one, and the reunion is
	# reported in the opposite order.
	await create_timer(0.08).timeout
	# Only the right pad, which holds number 2. Renumbering from scratch would
	# hand it 1, the lowest free number.
	var without := _post_detections(client, [right])
	_check("a_pad_that_stays_keeps_its_own_number_not_the_lowest_free_one",
		_numbers_of(without) == [2],
		"got %s - 1 would mean the client had forgotten it" % str(_numbers_of(without)))

	await create_timer(0.04).timeout
	# Both again, reported right-first. Tracking gives [2, 1]; renumbering from
	# scratch gives [1, 2].
	var back := _post_detections(client, [right, left])
	_check("a_pad_back_within_the_grace_period_keeps_its_number",
		_numbers_of(back) == [2, 1],
		"got %s after 0.12 s away against a 0.15 s grace" % str(_numbers_of(back)))

	client.queue_free()
	await process_frame


## The other side of the same rule: a number is not held forever.
func _a_pad_gone_past_the_grace_period_loses_its_number() -> void:
	var client := await _fast_client()
	var left := Rect2i(20, 20, 40, 40)
	var right := Rect2i(240, 30, 40, 40)

	var first := _post_detections(client, [left, right])
	_check("baseline_the_right_pad_is_number_two",
		_numbers_of(first) == [1, 2], "got %s" % str(_numbers_of(first)))

	# Longer than get_number_grace_seconds(), which these settings put at
	# 0.05 + 0.1 = 0.15 s.
	await create_timer(0.3).timeout

	# Only the right pad now. Its old number is gone, so it takes the lowest
	# free one - which is 1, not the 2 it used to hold.
	var after := _post_detections(client, [right])
	_check("a_number_does_not_survive_the_grace_period",
		_numbers_of(after) == [1],
		"got %s (expected the expired pad to be renumbered)" % str(_numbers_of(after)))

	client.queue_free()
	await process_frame


## Greedy-by-distance matching, which is the reason the pairing is sorted rather
## than taken first-come: two pads close together must each keep their own
## number instead of adopting whichever was checked first.
func _two_pads_passing_close_together_do_not_swap_numbers() -> void:
	var client := await _fast_client()
	var a := Rect2i(100, 100, 40, 40)
	var b := Rect2i(150, 100, 40, 40)
	var first := _post_detections(client, [a, b])
	_check("baseline_close_pads_get_distinct_numbers",
		_numbers_of(first) == [1, 2], "got %s" % str(_numbers_of(first)))

	# They converge to 20 px apart - well inside each other's match radius of
	# 40 * 1.5 = 60 px, so both pairings are candidates and only the ordering
	# decides. Reported b-first to make a position-based answer visible.
	var closer := _post_detections(
		client, [Rect2i(140, 100, 40, 40), Rect2i(120, 100, 40, 40)]
	)
	_check("each_pad_keeps_its_own_number_when_they_nearly_touch",
		_numbers_of(closer) == [2, 1], "got %s" % str(_numbers_of(closer)))

	client.queue_free()
	await process_frame


## Nine keys, so a tenth pad is drawn and reported but not selectable. Reported
## rather than dropped, because a pad the player can see but the HUD pretends is
## not there is worse than one it honestly cannot offer a key for.
func _a_tenth_pad_is_reported_without_a_number() -> void:
	var client := await _fast_client()
	var boxes: Array = []
	for index in range(10):
		boxes.append(Rect2i(10 + index * 40, 10, 20, 20))
	var published := _post_detections(client, boxes)
	var numbers := _numbers_of(published)
	_check("all_ten_pads_are_reported", published.size() == 10,
		"got %d" % published.size())
	_check("nine_of_them_carry_the_nine_selectable_numbers",
		_numbers_of(published).filter(func(n: int) -> bool: return n >= 1 and n <= 9).size() == 9,
		"got %s" % str(numbers))
	_check("the_tenth_carries_no_number",
		numbers.count(0) == 1, "got %s" % str(numbers))

	client.queue_free()
	await process_frame


## The YOLO backend reports every class it sees. A car is not somewhere to land.
func _only_landable_detections_are_numbered() -> void:
	var client := await _fast_client()
	var published: Array = []
	# A lambda captures a local by value, so rebinding `published` inside one
	# would leave the outer array empty. Mutating the array it already holds is
	# what actually reaches the caller.
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)
	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {"x": 20, "y": 20, "width": 40, "height": 40},
		"confidence": 0.9,
		"detections": [
			{"class_name": "car", "confidence": 0.98, "box": {"x": 300, "y": 200, "width": 50, "height": 30}},
			{"class_name": "helipad", "confidence": 0.9, "box": {"x": 20, "y": 20, "width": 40, "height": 40}},
			{"class_name": "person", "confidence": 0.8, "box": {"x": 10, "y": 150, "width": 12, "height": 40}},
		],
	}).to_utf8_buffer()
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	client.detections_updated.disconnect(capture)

	_check("only_the_helipad_is_published", published.size() == 1,
		"got %d entries" % published.size())
	_check("the_published_pad_is_the_helipad_box",
		published.size() == 1 and published[0].box == Rect2i(20, 20, 40, 40),
		"got %s" % ("<none>" if published.is_empty() else str(published[0].box)))

	client.queue_free()
	await process_frame


## A backend that sends no list at all still has its answer reach the player.
func _a_response_with_no_detections_array_still_reports_its_pad() -> void:
	var client := await _fast_client()
	var published: Array = []
	# A lambda captures a local by value, so rebinding `published` inside one
	# would leave the outer array empty. Mutating the array it already holds is
	# what actually reaches the caller.
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)
	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {"x": 11, "y": 22, "width": 33, "height": 44},
		"confidence": 0.77,
	}).to_utf8_buffer()
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	client.detections_updated.disconnect(capture)

	_check("the_headline_pad_survives_a_missing_detections_array",
		published.size() == 1 and published[0].box == Rect2i(11, 22, 33, 44),
		"got %s" % str(published.map(func(d: Object) -> String: return str(d.box))))
	_check("the_fallback_pad_is_numbered_like_any_other",
		published.size() == 1 and int(published[0].number) == 1,
		"got %s" % str(_numbers_of(published)))

	client.queue_free()
	await process_frame

## The class filter must not be undone by the fallback beneath it.
##
## Found in review pass 8, by probe rather than by reading: the fallback fired
## whenever the filtered list came out empty, INCLUDING when a list was present
## and simply held nothing landable. A YOLO backend aimed at some class other
## than a helipad reports found=true with, say, a bus as its headline, and the
## client published that bus as pad 1 with a track id - a non-landable object
## offered to the player as somewhere to land, which is the one thing the class
## filter exists to prevent.
func _a_list_with_nothing_landable_in_it_offers_nothing() -> void:
	var client := await _fast_client()
	var published: Array = []
	# A lambda captures a local by value, so rebinding `published` inside one
	# would leave the outer array empty. Mutating the array it already holds is
	# what actually reaches the caller.
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)

	# found is true and the headline names a real box, but the list the backend
	# enumerated holds no helipad at all.
	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {"x": 300, "y": 200, "width": 90, "height": 60},
		"confidence": 0.94,
		"detections": [
			{"class_name": "bus", "confidence": 0.94, "box": {"x": 300, "y": 200, "width": 90, "height": 60}},
			{"class_name": "person", "confidence": 0.71, "box": {"x": 10, "y": 150, "width": 12, "height": 40}},
		],
	}).to_utf8_buffer()
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	_check("a_list_holding_no_helipad_publishes_nothing",
		published.is_empty(),
		"published %s" % str(published.map(func(d: Object) -> String: return str(d.box))))

	# The control, so this cannot pass merely because the body was rejected:
	# the same shape WITH a helipad in the list publishes it.
	var with_pad := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {"x": 300, "y": 200, "width": 90, "height": 60},
		"confidence": 0.94,
		"detections": [
			{"class_name": "bus", "confidence": 0.94, "box": {"x": 300, "y": 200, "width": 90, "height": 60}},
			{"class_name": "helipad", "confidence": 0.62, "box": {"x": 40, "y": 40, "width": 50, "height": 50}},
		],
	}).to_utf8_buffer()
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), with_pad)
	_check("the_control_that_a_helipad_in_the_same_list_is_published",
		published.size() == 1 and published[0].box == Rect2i(40, 40, 50, 50),
		"published %s" % str(published.map(func(d: Object) -> String: return str(d.box))))

	client.detections_updated.disconnect(capture)
	client.queue_free()
	await process_frame

## F9-01. Which class may be landed at is the service's answer, not this
## client's, because the service is where it is configured.
##
## The client used to hold its own constant. That was wrong in both directions:
## before the class filter it offered whatever the headline named, so a bus
## reached the player as a landing pad; after it, a service correctly aimed at
## some other target class had every one of its finds silently dropped. Both
## cases are driven here from the same body shape, changing only what the
## service declares.

## The value validated and the value compared have to be the same value.
##
## The guard strips to decide whether the declaration is empty. Comparing the
## raw string three lines later meant a service aimed at "bus " - one trailing
## space in a .env or a shell export - cleared the guard, matched no detection,
## and was published as a confident empty set: the exact outcome the guard
## exists to prevent. Review pass 11 found it. Review pass 12 then found that
## nothing executed the fix, so reverting it left every gate green. This is
## that gate.
func _a_padded_declaration_still_names_the_class_it_names() -> void:
	var client := await _fast_client()
	var published: Array = []
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)

	var body := func(target: String) -> PackedByteArray:
		return JSON.stringify({
			"target_class_name": target,
			"found": true,
			"box": {"x": 300, "y": 200, "width": 90, "height": 60},
			"confidence": 0.94,
			"detections": [
				{"class_name": "bus", "confidence": 0.94,
					"box": {"x": 300, "y": 200, "width": 90, "height": 60}},
			],
		}).to_utf8_buffer()

	var offered: Array[String] = []
	for padded in ["bus ", " bus", "  bus  ", "\tbus"]:
		client._request_in_flight = true
		client._on_request_completed(
			HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body.call(padded)
		)
		offered.append("%s=%d" % [padded.strip_edges(), published.size()])
	_check("a_padded_declaration_still_matches_its_own_class",
		offered == ["bus=1", "bus=1", "bus=1", "bus=1"],
		"published per padded declaration: %s" % str(offered))

	client.detections_updated.disconnect(capture)
	client.queue_free()
	await process_frame

func _the_service_decides_which_class_may_be_landed_at() -> void:
	var client := await _fast_client()
	var published: Array = []
	# A lambda captures a local by value, so rebinding `published` inside one
	# would leave the outer array empty. Mutating the array it already holds is
	# what actually reaches the caller.
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)

	var bus_body := func(target: String) -> PackedByteArray:
		return JSON.stringify({
			"target_class_name": target,
			"found": true,
			"box": {"x": 300, "y": 200, "width": 90, "height": 60},
			"confidence": 0.94,
			"detections": [
				{"class_name": "bus", "confidence": 0.94,
					"box": {"x": 300, "y": 200, "width": 90, "height": 60}},
				{"class_name": "person", "confidence": 0.71,
					"box": {"x": 10, "y": 150, "width": 12, "height": 40}},
			],
		}).to_utf8_buffer()

	# Declared target "bus": the bus IS the landing target for this deployment.
	client._request_in_flight = true
	client._on_request_completed(
		HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), bus_body.call("bus")
	)
	_check("a_declared_target_class_is_what_gets_published",
		published.size() == 1 and published[0].box == Rect2i(300, 200, 90, 60),
		"published %s" % str(published.map(func(d: Object) -> String: return str(d.box))))

	# The identical body, declaring "helipad": now the bus is not landable and
	# nothing may be offered. This is the pass-8 defect, still closed.
	client._request_in_flight = true
	client._on_request_completed(
		HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), bus_body.call("helipad")
	)
	_check("the_same_body_declaring_helipad_publishes_nothing",
		published.is_empty(),
		"published %s" % str(published.map(func(d: Object) -> String: return str(d.box))))

	client.detections_updated.disconnect(capture)
	client.queue_free()
	await process_frame


## A response that does not say what it is looking for cannot be filtered
## against, and guessing is what this whole change removes. It joins the
## existing malformed-response path rather than getting one of its own.
func _a_response_that_declares_no_target_class_is_refused() -> void:
	var client := await _fast_client()
	var reasons: Array[String] = []
	# A one-cell array, not an int. A GDScript lambda captures a local BY VALUE,
	# so `published += 1` inside one increments the lambda's own copy and the
	# outer counter stays 0 forever - the check below then passes no matter what
	# the client does. Review caught exactly that here, eleven lines under a
	# comment warning about it. Mutating the array the lambda already holds is
	# what actually reaches the caller.
	var published := [0]
	var on_reason := func(reason: String) -> void: reasons.append(reason)
	var on_update := func(_d: Array) -> void: published[0] += 1
	client.detection_unreachable.connect(on_reason)
	client.detections_updated.connect(on_update)

	# A hit and a MISS, undeclared each way. The rule has no exception: a
	# response that does not say what it was looking for is malformed whether it
	# found something or not, and review caught the two orders disagreeing.
	for body in [
		JSON.stringify({"found": true, "box": {"x": 1, "y": 2, "width": 3, "height": 4},
			"confidence": 0.9}),
		JSON.stringify({"target_class_name": "", "found": true,
			"box": {"x": 1, "y": 2, "width": 3, "height": 4}, "confidence": 0.9}),
		JSON.stringify({"found": false, "box": null, "confidence": 0.0, "detections": []}),
		# Not a string. str() would turn each of these into something non-empty
		# that clears an emptiness test and then matches no detection, so the
		# client would announce a confident empty set instead of saying it could
		# not read the answer.
		JSON.stringify({"target_class_name": null, "found": true,
			"box": {"x": 1, "y": 2, "width": 3, "height": 4}, "confidence": 0.9,
			"detections": [{"class_name": "bus", "confidence": 0.9,
				"box": {"x": 1, "y": 2, "width": 3, "height": 4}}]}),
		JSON.stringify({"target_class_name": 42, "found": true,
			"box": {"x": 1, "y": 2, "width": 3, "height": 4}, "confidence": 0.9,
			"detections": [{"class_name": "bus", "confidence": 0.9,
				"box": {"x": 1, "y": 2, "width": 3, "height": 4}}]}),
		# Whitespace only. The service calls this empty; so must the client.
		JSON.stringify({"target_class_name": "   ", "found": true,
			"box": {"x": 1, "y": 2, "width": 3, "height": 4}, "confidence": 0.9,
			"detections": [{"class_name": "bus", "confidence": 0.9,
				"box": {"x": 1, "y": 2, "width": 3, "height": 4}}]}),
	]:
		client._request_in_flight = true
		client._on_request_completed(
			HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body.to_utf8_buffer()
		)
	var expected: Array[String] = []
	for _i in range(6):
		expected.append("malformed_response")
	_check("a_response_with_no_declared_target_is_malformed",
		reasons == expected,
		"reasons = %s" % str(reasons))
	_check("and_it_publishes_nothing", published[0] == 0,
		"published %d times" % published[0])

	client.detection_unreachable.disconnect(on_reason)
	client.detections_updated.disconnect(on_update)
	client.queue_free()
	await process_frame
