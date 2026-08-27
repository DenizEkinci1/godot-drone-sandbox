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
	_percentage_label_matches_round_half_up_of_confidence(client)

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
	overlay.set("_box_image_space", Rect2i(100, 50, 40, 30))
	var box: Rect2 = overlay.call("_box_in_local_space")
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
	overlay.set("_box_image_space", Rect2i(0, 0, 320, 180))
	var box: Rect2 = overlay.call("_box_in_local_space")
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
	overlay.set("_box_image_space", Rect2i(0, 0, 320, 180))
	var box: Rect2 = overlay.call("_box_in_local_space")
	_check("tall_container_offset_x", is_equal_approx(box.position.x, 0.0), str(box))
	_check("tall_container_offset_y", is_equal_approx(box.position.y, 121.875), str(box))
	_check("tall_container_width", is_equal_approx(box.size.x, 100.0), str(box))
	_check("tall_container_height", is_equal_approx(box.size.y, 56.25), str(box))
	stub.queue_free()


func _percentage_label_matches_round_half_up_of_confidence(client: Node) -> void:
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
	for confidence in cases:
		overlay.call("_on_detection_hit", Rect2i(0, 0, 10, 10), confidence)
		var hit_label: Label = overlay.get("_hit_label")
		var expected := "PİST TESPİT EDİLDİ %%%d" % cases[confidence]
		_check(
			"confidence_%s_formats_as_%s" % [confidence, expected],
			hit_label.text == expected,
			"got %s" % hit_label.text,
		)
	overlay.queue_free()
