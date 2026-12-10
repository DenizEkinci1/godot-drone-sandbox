extends SceneTree
##
## FG2 - final-polish unit gate.
##
## Covers the authorities added by the final-polish task in isolation, without
## a rendering device. This file grows with the task; right now it covers the
## downlink quality ramp, its blackout threshold, the detection client's
## extended pause gate and what a blackout publishes, plus the real wiring in
## scenes/main.tscn. What needs a drawn frame - that a degraded feed actually
## looks degraded, that a resolution change is visible, that the HUD regions do
## not overlap - is proven by the windowed scenario instead.
##
##   bash tools/godot.sh --headless --path . --script res://tests/final_polish_unit_test.gd

# The global class_name registry is built by the editor and is not available to
# a plain `--script` run, so every type is preloaded explicitly (matching the
# established pattern in fpv_unit_test.gd and helipad_detection_unit_test.gd).
const LinkScript := preload("res://scripts/fpv_signal_link.gd")
const ClientScript := preload("res://scripts/helipad_detection_client.gd")
const PanelScript := preload("res://scripts/fpv_panel.gd")
const StoreScript := preload("res://scripts/settings_store.gd")
const MenuScript := preload("res://scripts/settings_menu.gd")
const HistoryScript := preload("res://scripts/detection_history.gd")
const HistoryPanelScript := preload("res://scripts/detection_history_panel.gd")

var _failures: Array[String] = []
var _checks: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var link := LinkScript.new()
	# The ramp tests are about distance alone, so the random schedule is off:
	# a dropout firing mid-assertion would zero a quality the test is checking.
	link.dropouts_enabled = false
	root.add_child(link)
	await process_frame

	_quality_is_full_inside_the_clean_radius(link)
	_quality_is_zero_at_and_beyond_the_lost_radius(link)
	_quality_ramps_monotonically_across_the_band(link)
	_an_inverted_band_drops_rather_than_ramping_upward(link)
	_an_unresolved_endpoint_reports_a_full_link_not_a_blackout(link)
	_blackout_follows_the_threshold_not_exact_zero(link)
	await _a_forced_dropout_blacks_out_at_any_distance(link)
	await _quality_and_blackout_signals_fire_only_on_a_real_change(link)

	await _polling_pauses_while_the_link_is_down(link)
	await _a_blackout_publishes_unreachable_instead_of_going_quiet()
	await _a_response_that_lands_during_a_blackout_is_dropped()
	await _a_wrong_typed_link_path_is_refused_by_both_consumers()
	link.queue_free()
	await process_frame

	await _distance_alone_drives_the_blackout_gate()
	await _the_threshold_setter_takes_effect_without_waiting_a_frame()
	await _the_blackout_gate_does_not_chatter_on_the_boundary()
	await _a_dropout_inside_the_hysteresis_band_does_not_latch_the_link_down()
	await _the_gate_predicates_never_overlap_at_a_zero_margin()
	await _the_recovery_point_stays_reachable_at_the_extremes()
	await _the_margin_setter_takes_effect_without_waiting_a_frame()
	await _the_band_setters_take_effect_without_waiting_a_frame()
	await _a_panel_resolving_an_already_down_link_starts_degraded()
	await _the_initial_publish_does_not_duplicate_a_real_edge()
	await _a_client_that_starts_during_a_blackout_is_told_about_it()
	await _the_shipped_scene_is_actually_wired_to_the_link()

	await _a_missing_settings_file_yields_defaults()
	await _settings_survive_a_reload()
	await _a_hostile_settings_file_falls_back_without_crashing()
	await _the_store_clamps_and_snaps_what_it_is_given()
	await _a_setting_reaches_the_live_nodes_at_once()
	await _saved_settings_are_applied_on_load_not_after()
	await _loading_does_not_rewrite_the_file()
	await _changing_the_resolution_leaves_the_panel_rect_alone()
	await _the_menu_toggles_open_and_closed()
	await _the_menu_controls_cannot_steal_the_toggle_key()
	await _operating_a_control_writes_through_to_the_live_node()
	await _the_cursor_policy_follows_the_menu()

	await _one_continuous_sighting_is_one_entry()
	await _an_entry_keeps_the_strongest_confidence_it_saw()
	await _the_history_never_grows_past_its_capacity()
	await _an_evicted_open_episode_does_not_swallow_the_next_sighting()
	await _entries_are_stamped_with_mission_elapsed_time()
	await _the_panel_shows_the_newest_sightings_first()
	await _the_panel_recycles_its_rows_instead_of_rebuilding_them()
	await _the_shipped_scene_records_and_shows_history()
	await _the_tab_key_actually_opens_and_closes_the_menu()

	print("FINAL_POLISH_UNIT_RESULT=%s checks=%d failures=%d" % [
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
		_failures.append("%s: %s" % [name, detail])
		print("  FAIL %-56s %s" % [name, detail])


func _quality_is_full_inside_the_clean_radius(link: Node) -> void:
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	for distance in [0.0, 1.0, 50.0, 99.9, 100.0]:
		var quality: float = link.call("quality_for_distance", distance)
		_check("quality_is_full_at_%.1fm" % distance, is_equal_approx(quality, 1.0),
			"quality = %.4f" % quality)


func _quality_is_zero_at_and_beyond_the_lost_radius(link: Node) -> void:
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	for distance in [180.0, 180.1, 500.0, 4000.0]:
		var quality: float = link.call("quality_for_distance", distance)
		_check("quality_is_zero_at_%.1fm" % distance, is_zero_approx(quality),
			"quality = %.4f" % quality)


## The ramp is the whole feature: if it were not monotonic, flying further out
## could make the picture cleaner, which is the one thing a range effect must
## never do.
func _quality_ramps_monotonically_across_the_band(link: Node) -> void:
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	var previous := 2.0
	var strictly_decreasing_inside_band := true
	var samples: Array[float] = []
	for step in range(0, 101):
		var distance := 100.0 + (80.0 * float(step) / 100.0)
		var quality: float = link.call("quality_for_distance", distance)
		samples.append(quality)
		if quality > previous:
			strictly_decreasing_inside_band = false
		previous = quality
	_check("quality_never_rises_as_distance_grows", strictly_decreasing_inside_band,
		"101 samples from 100m to 180m, first %.3f last %.3f" % [samples[0], samples[100]])
	# The midpoint is the value a linear ramp must produce; an eased or clamped
	# curve would still be monotonic but would not be the declared behaviour.
	var midpoint: float = link.call("quality_for_distance", 140.0)
	_check("quality_is_half_at_the_band_midpoint", is_equal_approx(midpoint, 0.5),
		"quality at 140m = %.4f" % midpoint)


## A band configured backwards is a misconfiguration, not a licence to divide by
## zero or to ramp the wrong way.
func _an_inverted_band_drops_rather_than_ramping_upward(link: Node) -> void:
	link.clean_distance = 180.0
	link.lost_distance = 100.0
	var inside: float = link.call("quality_for_distance", 50.0)
	var outside: float = link.call("quality_for_distance", 200.0)
	_check("inverted_band_is_full_inside_the_clean_radius", is_equal_approx(inside, 1.0),
		"quality at 50m = %.4f" % inside)
	_check("inverted_band_drops_to_zero_past_it", is_zero_approx(outside),
		"quality at 200m = %.4f" % outside)
	link.clean_distance = 100.0
	link.lost_distance = 180.0


## An unresolved drone or station must not read as "out of range", or the feed
## would black out for a frame at startup before the groups resolve.
func _an_unresolved_endpoint_reports_a_full_link_not_a_blackout(link: Node) -> void:
	var distance: float = link.call("get_station_distance")
	_check("unresolved_endpoints_report_negative_distance", distance < 0.0,
		"get_station_distance() = %.2f" % distance)
	var quality: float = link.call("quality_for_distance", distance)
	_check("unknown_distance_is_treated_as_a_full_link", is_equal_approx(quality, 1.0),
		"quality for %.2f = %.4f" % [distance, quality])


## Blackout is a threshold, not an exact zero: a picture at 2% quality is not a
## working downlink, and leaving the detector running against it would be worse
## than admitting the link is down.
func _blackout_follows_the_threshold_not_exact_zero(link: Node) -> void:
	link.blackout_quality_threshold = 0.05
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	# 0.05 quality sits 95% of the way through the band.
	var just_above := 100.0 + 80.0 * 0.94
	var just_below := 100.0 + 80.0 * 0.96
	var above: float = link.call("quality_for_distance", just_above)
	var below: float = link.call("quality_for_distance", just_below)
	_check("quality_just_inside_the_threshold_is_above_it", above > 0.05,
		"quality at %.2fm = %.4f" % [just_above, above])
	_check("quality_just_past_the_threshold_is_at_or_below_it", below <= 0.05,
		"quality at %.2fm = %.4f" % [just_below, below])


func _a_forced_dropout_blacks_out_at_any_distance(link: Node) -> void:
	link.dropouts_enabled = false
	link.call("force_dropout", 5.0)
	await process_frame
	_check("a_dropout_is_reported_as_in_dropout", bool(link.call("is_in_dropout")),
		"is_in_dropout = %s" % link.call("is_in_dropout"))
	_check("a_dropout_zeroes_quality_regardless_of_distance",
		is_zero_approx(link.call("get_link_quality")),
		"quality = %.4f at distance %.2f" % [
			link.call("get_link_quality"), link.call("get_station_distance")])
	_check("a_dropout_counts_as_a_blackout", bool(link.call("is_blacked_out")),
		"is_blacked_out = %s" % link.call("is_blacked_out"))
	link.call("force_dropout", 0.0)
	await process_frame
	_check("clearing_the_dropout_restores_the_link",
		not bool(link.call("is_blacked_out")) and is_equal_approx(link.call("get_link_quality"), 1.0),
		"quality = %.4f blacked_out = %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])


## A signal that re-emits an unchanged value every frame would make every
## consumer do redundant work sixty times a second - including the panel, which
## pushes seven uniforms each time it is told the quality moved.
func _quality_and_blackout_signals_fire_only_on_a_real_change(link: Node) -> void:
	var quality_emissions: Array[float] = []
	var blackout_emissions: Array[bool] = []
	var on_quality := func(value: float) -> void: quality_emissions.append(value)
	var on_blackout := func(value: bool) -> void: blackout_emissions.append(value)
	link.connect("link_quality_changed", on_quality)
	link.connect("blackout_changed", on_blackout)

	link.call("force_dropout", 5.0)
	await process_frame
	await process_frame
	await process_frame
	var quality_after_entering := quality_emissions.size()
	var blackout_after_entering := blackout_emissions.size()
	_check("entering_a_blackout_emits_each_signal_once",
		quality_after_entering == 1 and blackout_after_entering == 1,
		"quality emissions %d, blackout emissions %d over three frames" % [
			quality_after_entering, blackout_after_entering])

	link.call("force_dropout", 0.0)
	await process_frame
	await process_frame
	_check("leaving_a_blackout_emits_each_signal_once_more",
		quality_emissions.size() == 2 and blackout_emissions.size() == 2,
		"quality emissions %d, blackout emissions %d" % [
			quality_emissions.size(), blackout_emissions.size()])
	_check("the_blackout_signal_carries_the_new_state",
		blackout_emissions[0] == true and blackout_emissions[1] == false,
		"blackout emissions = %s" % str(blackout_emissions))

	link.disconnect("link_quality_changed", on_quality)
	link.disconnect("blackout_changed", on_blackout)


## The client already paused on configuration and on visibility. The link is a
## third reason, and all three have to AND together through the one gate: two
## overlapping reasons must not leave the timer running.
func _polling_pauses_while_the_link_is_down(link: Node) -> void:
	var client := ClientScript.new()
	root.add_child(client)
	await process_frame
	# Wired by hand rather than through link_source_path, because that export is
	# read once in _ready and this test needs one client observed across both
	# link states rather than two differently-constructed clients. The gate
	# itself - the thing under test - is exercised exactly as production does.
	client._link_source = link
	link.connect("blackout_changed", client._on_link_blackout_changed)
	client._apply_timer_paused_state()

	var timer := client._timer as Timer
	_check("polling_runs_while_the_link_is_up", not timer.paused,
		"timer.paused = %s, blacked_out = %s" % [timer.paused, link.call("is_blacked_out")])

	link.call("force_dropout", 5.0)
	await process_frame
	_check("polling_pauses_while_the_link_is_down", timer.paused,
		"timer.paused = %s, blacked_out = %s" % [timer.paused, link.call("is_blacked_out")])

	# Both reasons at once, then only one cleared: the gate must stay closed.
	client.polling_enabled = false
	link.call("force_dropout", 0.0)
	await process_frame
	_check("clearing_only_the_link_reason_leaves_polling_paused", timer.paused,
		"timer.paused = %s with polling_enabled = %s, blacked_out = %s" % [
			timer.paused, client.polling_enabled, link.call("is_blacked_out")])

	client.polling_enabled = true
	await process_frame
	_check("clearing_every_reason_resumes_polling", not timer.paused,
		"timer.paused = %s" % timer.paused)

	link.disconnect("blackout_changed", client._on_link_blackout_changed)
	client.queue_free()
	await process_frame


## Pausing the timer is not enough. The overlay only changes what it draws when
## one of the client's three signals fires, so a blackout that merely stopped
## asking would leave the last hit's box and percentage sitting on top of a feed
## that is showing nothing. Losing the link has to be published as an outcome.
func _a_blackout_publishes_unreachable_instead_of_going_quiet() -> void:
	var link := LinkScript.new()
	link.dropouts_enabled = false
	root.add_child(link)
	var client := ClientScript.new()
	root.add_child(client)
	await process_frame
	client._link_source = link
	link.connect("blackout_changed", client._on_link_blackout_changed)

	var reasons: Array[String] = []
	var on_unreachable := func(reason: String) -> void: reasons.append(reason)
	client.detection_unreachable.connect(on_unreachable)

	# What a consumer SEES when the signal arrives matters as much as that it
	# arrives: the client must already be settled, or an overlay that reacts by
	# asking the client anything would read a half-updated object.
	# Recorded into a Dictionary, not into two bool locals: a GDScript lambda
	# captures locals by value, so assigning to a captured bool inside the
	# handler would never be visible out here and this check would silently
	# assert its own initial values.
	var seen := {"paused": false, "in_flight": true}
	var on_state := func(_reason: String) -> void:
		seen["paused"] = (client._timer as Timer).paused
		seen["in_flight"] = client._request_in_flight
	client.detection_unreachable.connect(on_state)

	# A request genuinely on the wire when the link drops, so the cancel path is
	# exercised rather than skipped by the not-in-flight early return.
	client._request_in_flight = true

	link.call("force_dropout", 5.0)
	await process_frame
	_check("losing_the_link_publishes_an_unreachable_outcome", reasons.size() == 1,
		"emitted %d unreachable signals: %s" % [reasons.size(), str(reasons)])
	_check("the_unreachable_reason_names_the_link", reasons.size() == 1 and reasons[0] == "link_down",
		"reason = %s" % ("<none>" if reasons.is_empty() else reasons[0]))
	_check("losing_the_link_clears_the_in_flight_guard", not client._request_in_flight,
		"_request_in_flight = %s" % client._request_in_flight)
	_check("the_outcome_is_published_only_after_the_gate_has_settled",
		bool(seen["paused"]) and not bool(seen["in_flight"]),
		"at emit time: timer.paused = %s, _request_in_flight = %s" % [
			seen["paused"], seen["in_flight"]])

	# Recovering must not publish a second "unreachable"; the next real poll
	# result is what tells the overlay what to draw again.
	link.call("force_dropout", 0.0)
	await process_frame
	_check("recovering_publishes_no_further_unreachable", reasons.size() == 1,
		"total unreachable signals after recovery = %d" % reasons.size())

	# The guard being left set is the difference between "detection resumes" and
	# "detection is dead for the rest of the session": _on_poll_tick returns
	# early forever while it is true, so a poll after recovery has to be able to
	# reach the send path again.
	client._rig = _StubRig.new()
	root.add_child(client._rig)
	await process_frame
	client.call("_on_poll_tick")
	_check("a_poll_after_recovery_reaches_the_send_path_again", client._request_in_flight,
		"_request_in_flight after a post-recovery poll = %s" % client._request_in_flight)
	client._abandon_in_flight_request()
	client._rig.queue_free()
	client._rig = null

	client.detection_unreachable.disconnect(on_state)
	client.detection_unreachable.disconnect(on_unreachable)
	link.disconnect("blackout_changed", client._on_link_blackout_changed)
	client.queue_free()
	link.queue_free()
	await process_frame


## A request already on the wire when the link drops describes a picture the
## player never received. It must not be able to publish a hit, or the history
## would record a detection made during a blackout.
func _a_response_that_lands_during_a_blackout_is_dropped() -> void:
	var link := LinkScript.new()
	link.dropouts_enabled = false
	root.add_child(link)
	var client := ClientScript.new()
	root.add_child(client)
	await process_frame
	client._link_source = link
	link.connect("blackout_changed", client._on_link_blackout_changed)

	var hits: Array[float] = []
	var clears := 0
	# One signal now carries the whole set, so a hit is a non-empty publication
	# and a clear is an empty one.
	var on_update := func(detections: Array) -> void:
		if detections.is_empty():
			clears += 1
			return
		hits.append(float(detections[0].confidence))
	client.detections_updated.connect(on_update)

	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {"x": 10, "y": 20, "width": 30, "height": 40},
		"confidence": 0.93,
	}).to_utf8_buffer()

	# Baseline: with the link up the very same response does publish a hit, so
	# this test cannot pass merely because the response was malformed.
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	_check("the_same_response_publishes_a_hit_while_the_link_is_up", hits.size() == 1,
		"hits = %d" % hits.size())

	link.call("force_dropout", 5.0)
	await process_frame
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	_check("a_response_arriving_during_a_blackout_publishes_no_hit", hits.size() == 1,
		"hits after the blacked-out response = %d (expected to stay 1)" % hits.size())
	_check("the_dropped_response_still_clears_the_in_flight_guard",
		not client._request_in_flight,
		"_request_in_flight = %s" % client._request_in_flight)

	client.detections_updated.disconnect(on_update)
	link.disconnect("blackout_changed", client._on_link_blackout_changed)
	client.queue_free()
	link.queue_free()
	await process_frame


## A path that resolves to the wrong kind of node must not leave the two
## consumers disagreeing - one drawing a perfect picture while the other has
## silently killed detection.
func _a_wrong_typed_link_path_is_refused_by_both_consumers() -> void:
	var decoy := Node.new()
	decoy.name = "NotALink"
	root.add_child(decoy)

	var client := ClientScript.new()
	client.link_source_path = NodePath("../NotALink")
	root.add_child(client)
	var panel := PanelScript.new()
	panel.signal_link_path = NodePath("../NotALink")
	root.add_child(panel)
	await process_frame
	await process_frame

	_check("a_wrong_typed_link_is_refused_by_the_client", client._link_source == null,
		"_link_source = %s" % str(client._link_source))
	_check("a_refused_link_leaves_the_client_polling_rather_than_dead",
		not (client._timer as Timer).paused,
		"timer.paused = %s" % (client._timer as Timer).paused)
	_check("a_wrong_typed_link_is_refused_by_the_panel", panel._link == null,
		"_link = %s" % str(panel._link))
	_check("both_consumers_fall_back_to_the_same_full_link_state",
		is_equal_approx(panel.call("get_signal_quality"), 1.0) and client.call("_is_link_up"),
		"panel quality = %.3f, client link up = %s" % [
			panel.call("get_signal_quality"), client.call("_is_link_up")])

	panel.queue_free()
	client.queue_free()
	decoy.queue_free()
	await process_frame


## The blackout gate is what stops detection, and until this existed nothing
## asserted it: deleting the threshold entirely left the whole suite green.
## Driven by real distance rather than a forced dropout, because distance is the
## cause the task is actually about.
func _distance_alone_drives_the_blackout_gate() -> void:
	var station := Node3D.new()
	station.name = "Station"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "ProbeDrone"
	drone.add_to_group("drone")
	root.add_child(drone)

	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.05
	root.add_child(link)
	link.station_path = link.get_path_to(station)
	await process_frame
	await process_frame

	_check("the_link_resolves_a_real_distance", link.call("get_station_distance") >= 0.0,
		"distance = %.2f" % link.call("get_station_distance"))

	# Well inside: link up.
	drone.global_position = Vector3(50.0, 0.0, 0.0)
	await process_frame
	_check("distance_inside_the_clean_radius_is_not_a_blackout",
		not bool(link.call("is_blacked_out")),
		"at 50m quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# Mid-band: degraded but still a usable link.
	drone.global_position = Vector3(140.0, 0.0, 0.0)
	await process_frame
	_check("a_half_degraded_link_is_not_yet_a_blackout",
		not bool(link.call("is_blacked_out")) and is_equal_approx(link.call("get_link_quality"), 0.5),
		"at 140m quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# Past the threshold but before total loss: this is the case the threshold
	# exists for, and the case a deleted threshold would get wrong.
	drone.global_position = Vector3(176.8, 0.0, 0.0)
	await process_frame
	_check("quality_at_or_below_the_threshold_is_a_blackout_before_total_loss",
		bool(link.call("is_blacked_out")) and link.call("get_link_quality") > 0.0,
		"at 176.8m quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	drone.global_position = Vector3(300.0, 0.0, 0.0)
	await process_frame
	_check("distance_beyond_the_lost_radius_is_a_blackout", bool(link.call("is_blacked_out")),
		"at 300m quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# A zero threshold means only a genuinely dead link counts as down. Entering
	# from a recovered state on purpose: with hysteresis the answer legitimately
	# depends on where the link is coming from, so a test that walked in from a
	# blackout would be asserting the recovery rule instead of the entry rule.
	link.blackout_quality_threshold = 0.0
	link.blackout_recovery_margin = 0.0
	drone.global_position = Vector3(10.0, 0.0, 0.0)
	await process_frame
	_check("the_link_is_recovered_before_the_zero_threshold_case",
		not bool(link.call("is_blacked_out")),
		"at 10m: blacked_out %s" % link.call("is_blacked_out"))
	drone.global_position = Vector3(176.8, 0.0, 0.0)
	await process_frame
	_check("a_zero_threshold_keeps_a_barely_alive_link_up",
		not bool(link.call("is_blacked_out")),
		"at 176.8m with threshold 0.0: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# The maximum threshold treats anything below half quality as down.
	link.blackout_quality_threshold = 0.5
	drone.global_position = Vector3(141.0, 0.0, 0.0)
	await process_frame
	_check("the_maximum_threshold_calls_a_half_quality_link_down",
		bool(link.call("is_blacked_out")),
		"at 141m with threshold 0.5: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## Everything above builds its own graph by hand, which proves the logic but
## would not notice if scenes/main.tscn stopped pointing at the link at all.
## This drives the shipped scene instead.
func _the_shipped_scene_is_actually_wired_to_the_link() -> void:
	var packed := load("res://scenes/main.tscn") as PackedScene
	_check("the_main_scene_loads", packed != null, "packed = %s" % str(packed))
	if packed == null:
		return
	# The store is pointed at the test settings file before the scene enters the
	# tree, as _instantiate_main_scene_with_test_settings() does: otherwise this
	# check reads the player's own saved settings (Faz 2, Kriter 12).
	var scene := packed.instantiate()
	var store := scene.get_node_or_null("HUD/SettingsStore")
	if store != null:
		store.settings_path = _test_settings_path()
	root.add_child(scene)
	await process_frame
	await process_frame

	var link := scene.get_node_or_null("FpvSignalLink")
	var panel := scene.get_node_or_null("HUD/FpvPanel")
	var client := scene.get_node_or_null("HUD/HelipadDetectionClient")
	var drone := scene.get_node_or_null("Drone")
	_check("the_scene_contains_a_signal_link", link != null, "FpvSignalLink = %s" % str(link))
	if link == null or panel == null or client == null or drone == null:
		scene.queue_free()
		await process_frame
		return

	_check("the_panel_is_wired_to_the_scene_link", panel._link == link,
		"panel._link = %s, scene link = %s" % [str(panel._link), str(link)])
	_check("the_client_is_wired_to_the_same_link", client._link_source == link,
		"client._link_source = %s" % str(client._link_source))
	_check("the_link_resolves_the_scene_station_and_drone",
		link.call("get_station_distance") >= 0.0,
		"distance = %.2f" % link.call("get_station_distance"))

	# Dropouts off so the assertions below are about distance only.
	link.dropouts_enabled = false
	await process_frame

	var material := (panel.get_node("Border/Feed") as TextureRect).material as ShaderMaterial
	_check("the_feed_still_carries_the_shader", material != null,
		"material = %s" % str(material))

	# Headless gives the HUD no room, so FpvPanel hides itself and the client's
	# visibility gate pauses polling on its own - correct pre-existing behaviour
	# that would mask whichever way the link gate went. The visibility source is
	# therefore dropped for the rest of this check so the timer reflects only
	# the link; visibility gating itself is already covered, both by
	# helipad_detection_unit_test.gd and by the three-reason AND test above.
	var timer := client._timer as Timer
	_check("headless_hides_the_panel_so_the_visibility_gate_is_isolated_here",
		not panel.visible,
		"panel.visible = %s, viewport = %s" % [panel.visible, str(panel.get_viewport_rect().size)])
	client._visibility_source = null
	client._apply_timer_paused_state()

	drone.global_position = Vector3(0.0, 1.6, 0.0)
	await process_frame
	_check("on_the_pad_the_link_is_up_and_the_feed_is_clean",
		not bool(link.call("is_blacked_out")) and not timer.paused
			and is_equal_approx(material.get_shader_parameter("signal_quality"), 1.0),
		"quality %.4f, uniform %.4f, timer.paused %s" % [
			link.call("get_link_quality"),
			material.get_shader_parameter("signal_quality"), timer.paused])

	drone.global_position = Vector3(400.0, 1.6, 0.0)
	await process_frame
	await process_frame
	_check("far_out_the_link_the_shader_and_the_gate_all_agree_it_is_down",
		bool(link.call("is_blacked_out")) and timer.paused
			and is_zero_approx(material.get_shader_parameter("signal_quality")),
		"quality %.4f, uniform %.4f, timer.paused %s" % [
			link.call("get_link_quality"),
			material.get_shader_parameter("signal_quality"), timer.paused])

	drone.global_position = Vector3(0.0, 1.6, 0.0)
	await process_frame
	await process_frame
	_check("returning_restores_the_link_the_shader_and_the_gate_together",
		not bool(link.call("is_blacked_out")) and not timer.paused
			and is_equal_approx(material.get_shader_parameter("signal_quality"), 1.0),
		"quality %.4f, uniform %.4f, timer.paused %s" % [
			link.call("get_link_quality"),
			material.get_shader_parameter("signal_quality"), timer.paused])

	# The Feed's stretch mode is the precondition the shader's pass-through
	# guarantee rests on: KEEP_ASPECT_CENTERED keeps UV inside [0,1], so the
	# clamp in the shader is the identity. TILE would not.
	var feed := panel.get_node("Border/Feed") as TextureRect
	_check("the_feed_still_uses_keep_aspect_centered",
		feed.stretch_mode == TextureRect.STRETCH_KEEP_ASPECT_CENTERED,
		"stretch_mode = %d (expected %d)" % [
			feed.stretch_mode, TextureRect.STRETCH_KEEP_ASPECT_CENTERED])

	scene.queue_free()
	await process_frame


## Minimal stand-in for FpvCameraRig: the client only ever asks it for the
## latest frame, and only whether the bytes are empty decides whether a poll
## reaches the send path.
class _StubRig extends Node:
	## Stands in for FpvCameraRig for both things the code under test asks of
	## it: the latest frame (only emptiness matters to the poll gate) and the
	## feed resolution the settings store writes.
	var fpv_resolution: Vector2i = Vector2i(320, 180)

	func get_latest_frame() -> PackedByteArray:
		return PackedByteArray([0x89, 0x50, 0x4E, 0x47])


## The threshold setter claims a change takes effect at once rather than on the
## next frame. Asserted in the SAME frame as the write, with no await, because
## _process would refresh the state anyway and hide a setter that does nothing.
func _the_threshold_setter_takes_effect_without_waiting_a_frame() -> void:
	var station := Node3D.new()
	station.name = "SetterStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "SetterDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.0
	link.blackout_recovery_margin = 0.0
	root.add_child(link)
	link.station_path = link.get_path_to(station)
	drone.global_position = Vector3(140.0, 0.0, 0.0)
	await process_frame
	await process_frame

	_check("half_quality_is_not_a_blackout_at_a_zero_threshold",
		not bool(link.call("is_blacked_out")),
		"quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# No await between the write and the read: only the setter's own refresh can
	# make this true.
	link.blackout_quality_threshold = 0.5
	_check("raising_the_threshold_blacks_out_in_the_same_frame",
		bool(link.call("is_blacked_out")),
		"immediately after the write: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## A drone parked exactly on the threshold must settle, not oscillate: every
## down-edge now cancels an in-flight request, so chatter would cancel every
## request before it could finish and starve detection while looking busy.
func _the_blackout_gate_does_not_chatter_on_the_boundary() -> void:
	var station := Node3D.new()
	station.name = "ChatterStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "ChatterDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.05
	link.blackout_recovery_margin = 0.05
	root.add_child(link)
	link.station_path = link.get_path_to(station)
	await process_frame

	# Counted into a Dictionary, not an int: a GDScript lambda captures locals by
	# value, so an int counter would increment the handler's own copy and this
	# check would assert 0 <= 1 no matter what the gate did.
	var edges := {"n": 0}
	var on_edge := func(_down: bool) -> void: edges["n"] += 1
	link.connect("blackout_changed", on_edge)

	# Straddle the bare threshold: 176.8m is quality 0.04 (below it) and 175.2m
	# is 0.06 (above it). Without hysteresis that is an edge every frame.
	for i in range(60):
		drone.global_position = Vector3(176.8 if i % 2 == 0 else 175.2, 0.0, 0.0)
		await process_frame
	var damped: int = edges["n"]
	_check("rocking_across_the_bare_threshold_settles_instead_of_flipping",
		damped <= 1,
		"%d blackout edges over 60 alternating frames (expected at most 1)" % damped)

	# Negative control. Without it, deleting the hysteresis or ignoring the
	# margin would still satisfy the check above whenever the counter happened
	# to read low. With a zero margin the two predicates are exact complements,
	# so the same rocking motion must chatter freely - and that difference is
	# the only thing that proves the margin is what damped it.
	drone.global_position = Vector3(10.0, 0.0, 0.0)
	await process_frame
	link.blackout_recovery_margin = 0.0
	edges["n"] = 0
	for i in range(60):
		drone.global_position = Vector3(176.8 if i % 2 == 0 else 175.2, 0.0, 0.0)
		await process_frame
	var undamped: int = edges["n"]
	_check("the_same_motion_chatters_freely_once_the_margin_is_removed",
		undamped > 10 and undamped > damped * 5,
		"%d edges with margin 0.0 versus %d with margin 0.05" % [undamped, damped])
	link.blackout_recovery_margin = 0.05

	# Recovering for real - back inside the clean radius - must still be seen.
	drone.global_position = Vector3(10.0, 0.0, 0.0)
	await process_frame
	_check("a_genuine_recovery_still_produces_an_edge",
		not bool(link.call("is_blacked_out")),
		"after returning to 10m: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	link.disconnect("blackout_changed", on_edge)
	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## Publishing is edge-triggered, so a client that becomes ready while the link
## is already down has no edge to react to and would leave its overlay showing
## the clear state over a feed that is already dead.
func _a_client_that_starts_during_a_blackout_is_told_about_it() -> void:
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.name = "AlreadyDownLink"
	root.add_child(link)
	link.call("force_dropout", 60.0)
	await process_frame
	_check("the_link_is_already_down_before_the_client_exists",
		bool(link.call("is_blacked_out")),
		"blacked_out = %s" % link.call("is_blacked_out"))

	var client := ClientScript.new()
	client.link_source_path = NodePath("../AlreadyDownLink")
	var reasons: Array[String] = []
	root.add_child(client)
	# Connected immediately after entering the tree, which is what a sibling
	# consumer declared later in the scene effectively does.
	client.detection_unreachable.connect(func(reason: String) -> void: reasons.append(reason))
	await process_frame
	await process_frame

	_check("a_client_starting_during_a_blackout_publishes_it_anyway",
		reasons.has("link_down"),
		"reasons = %s" % str(reasons))

	client.queue_free()
	link.queue_free()
	await process_frame


## Hysteresis must not outlive the cause it was added for.
##
## A dropout is a discrete episode, not a drone hovering on a boundary. If its
## end had to clear the recovery margin too, then anywhere the distance quality
## sits between the threshold and the recovery point, a sub-second radio glitch
## would black the link out permanently - and the panel would keep drawing a
## visible picture while the HUD said "Sinyal yok".
func _a_dropout_inside_the_hysteresis_band_does_not_latch_the_link_down() -> void:
	var station := Node3D.new()
	station.name = "BandStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "BandDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.05
	link.blackout_recovery_margin = 0.05
	root.add_child(link)
	link.station_path = link.get_path_to(station)

	# 173m is quality 0.0875: above the 0.05 entry point, below the 0.10
	# recovery point - squarely inside the band where latching would happen.
	drone.global_position = Vector3(173.0, 0.0, 0.0)
	await process_frame
	await process_frame
	var quality_before: float = link.call("get_link_quality")
	_check("the_probe_position_is_inside_the_hysteresis_band",
		quality_before > 0.05 and quality_before < 0.10 and not bool(link.call("is_blacked_out")),
		"at 173m quality %.4f blacked_out %s (recovery point %.4f)" % [
			quality_before, link.call("is_blacked_out"), link.call("get_recovery_quality")])

	link.call("force_dropout", 0.3)
	await process_frame
	_check("a_dropout_blacks_the_link_out_inside_the_band",
		bool(link.call("is_blacked_out")),
		"during the dropout: blacked_out %s" % link.call("is_blacked_out"))

	link.call("force_dropout", 0.0)
	await process_frame
	await process_frame
	_check("the_link_recovers_as_soon_as_the_dropout_ends",
		not bool(link.call("is_blacked_out")),
		"after the dropout: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])
	_check("the_feed_and_the_gate_agree_again_after_the_dropout",
		is_equal_approx(link.call("get_link_quality"), quality_before)
			and not bool(link.call("is_blacked_out")),
		"quality returned to %.4f (was %.4f), blacked_out %s" % [
			link.call("get_link_quality"), quality_before, link.call("is_blacked_out")])

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## The entry and recovery predicates have to partition the range. If both can
## hold at the same quality - which happens at a zero margin if entry uses <=
## and recovery uses < against the same number - the gate flips every frame,
## which is the chatter the margin was introduced to stop.
func _the_gate_predicates_never_overlap_at_a_zero_margin() -> void:
	var station := Node3D.new()
	station.name = "EdgeStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "EdgeDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.0
	link.blackout_recovery_margin = 0.0
	root.add_child(link)
	link.station_path = link.get_path_to(station)
	# Beyond lost_distance, so quality is exactly 0.0 - the value both
	# predicates would claim if they were not complements.
	drone.global_position = Vector3(300.0, 0.0, 0.0)
	await process_frame
	await process_frame

	var states: Array[bool] = []
	for i in range(10):
		await process_frame
		states.append(bool(link.call("is_blacked_out")))
	var flips := 0
	for i in range(1, states.size()):
		if states[i] != states[i - 1]:
			flips += 1
	_check("a_quality_sitting_exactly_on_the_threshold_holds_one_state",
		flips == 0,
		"%d state changes over 10 settled frames: %s" % [flips, str(states)])
	_check("that_settled_state_is_blacked_out",
		states.size() > 0 and states[0],
		"settled state = %s at quality %.4f" % [
			"down" if states.size() > 0 and states[0] else "up", link.call("get_link_quality")])

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## The recovery point must stay somewhere the drone can actually reach. Both
## exports clamp to 0.5, so their sum can reach 1.0 - a quality only attainable
## inside the clean radius, which would strand the link across the whole ramp.
func _the_recovery_point_stays_reachable_at_the_extremes() -> void:
	var station := Node3D.new()
	station.name = "ReachStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "ReachDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	root.add_child(link)
	link.station_path = link.get_path_to(station)
	await process_frame

	link.blackout_quality_threshold = 0.5
	link.blackout_recovery_margin = 0.5

	# Behavioural, not arithmetic. Asserting only that the recovery point is
	# below 1.0 is a tautology any value under 1.0 satisfies, including
	# 0.999999999, which would restore the very trap the cap exists to prevent
	# while reading as "capped". What actually matters is whether a drone flying
	# home clears the blackout somewhere on the ramp rather than only at its very
	# end, so this walks the drone in and records where the link came back.
	drone.global_position = Vector3(300.0, 0.0, 0.0)
	await process_frame
	await process_frame
	_check("the_extreme_configuration_starts_blacked_out",
		bool(link.call("is_blacked_out")),
		"at 300m: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	var recovered_at := -1.0
	var distance := 110.0
	while distance >= 100.0:
		drone.global_position = Vector3(distance, 0.0, 0.0)
		await process_frame
		if not bool(link.call("is_blacked_out")):
			recovered_at = distance
			break
		distance -= 0.1
	_check("the_link_recovers_while_still_out_on_the_ramp",
		recovered_at >= link.clean_distance + 0.5,
		"recovered at %.2fm with clean_distance %.1fm and recovery point %.6f" % [
			recovered_at, link.clean_distance, link.call("get_recovery_quality")])

	link.blackout_quality_threshold = 0.05
	link.blackout_recovery_margin = 0.05
	_check("an_ordinary_configuration_is_not_capped",
		is_equal_approx(link.call("get_recovery_quality"), 0.10),
		"threshold 0.05 + margin 0.05 gives %.4f" % link.call("get_recovery_quality"))

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## Same guarantee F17 pins for the threshold, for the export added beside it.
func _the_margin_setter_takes_effect_without_waiting_a_frame() -> void:
	var station := Node3D.new()
	station.name = "MarginStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "MarginDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.05
	link.blackout_recovery_margin = 0.0
	root.add_child(link)
	link.station_path = link.get_path_to(station)

	# Take the link down, then come back to a quality above the bare threshold
	# but below where a larger margin would put the recovery point.
	drone.global_position = Vector3(300.0, 0.0, 0.0)
	await process_frame
	await process_frame
	drone.global_position = Vector3(173.0, 0.0, 0.0)
	await process_frame
	await process_frame
	_check("a_zero_margin_lets_the_link_recover_at_173m",
		not bool(link.call("is_blacked_out")),
		"quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# Now hold the link DOWN with a wide margin at the same position, so that
	# narrowing the margin is the only thing that can release it. Asserted on
	# is_blacked_out rather than on get_recovery_quality: the latter is a pure
	# function of the two exports and would report the new value whether or not
	# the setter refreshed anything, which is exactly the mutation this is for.
	link.blackout_recovery_margin = 0.5
	drone.global_position = Vector3(300.0, 0.0, 0.0)
	await process_frame
	await process_frame
	drone.global_position = Vector3(173.0, 0.0, 0.0)
	await process_frame
	await process_frame
	_check("a_wide_margin_holds_the_link_down_at_173m",
		bool(link.call("is_blacked_out")),
		"quality %.4f recovery point %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("get_recovery_quality"),
			link.call("is_blacked_out")])

	# No await between the write and the read: only the setter's own refresh
	# can release the link in this frame.
	link.blackout_recovery_margin = 0.0
	_check("narrowing_the_margin_releases_the_link_in_the_same_frame",
		not bool(link.call("is_blacked_out")),
		"immediately after the write: quality %.4f recovery point %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("get_recovery_quality"),
			link.call("is_blacked_out")])

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## The deferred initial publish and a real edge must not both report the same
## down-link episode: anything counting outcomes would see it twice.
func _the_initial_publish_does_not_duplicate_a_real_edge() -> void:
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.name = "DoublePublishLink"
	root.add_child(link)
	await process_frame

	var client := ClientScript.new()
	client.link_source_path = NodePath("../DoublePublishLink")
	var reasons: Array[String] = []
	root.add_child(client)
	client.detection_unreachable.connect(func(reason: String) -> void: reasons.append(reason))
	# Down in the SAME frame the client entered the tree, so the real edge lands
	# before the deferred initial publish runs.
	link.call("force_dropout", 30.0)
	await process_frame
	await process_frame
	_check("a_down_link_episode_is_published_exactly_once",
		reasons.size() == 1 and reasons[0] == "link_down",
		"reasons = %s" % str(reasons))

	client.queue_free()
	link.queue_free()
	await process_frame


## clean_distance and lost_distance both declare a setter that refreshes, for
## the same reason the threshold and margin setters do. Nothing asserted it, so
## deleting either refresh left the suite green.
func _the_band_setters_take_effect_without_waiting_a_frame() -> void:
	var station := Node3D.new()
	station.name = "BandSetterStation"
	root.add_child(station)
	var drone := Node3D.new()
	drone.name = "BandSetterDrone"
	drone.add_to_group("drone")
	root.add_child(drone)
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.clean_distance = 100.0
	link.lost_distance = 180.0
	link.blackout_quality_threshold = 0.05
	link.blackout_recovery_margin = 0.0
	root.add_child(link)
	link.station_path = link.get_path_to(station)
	drone.global_position = Vector3(140.0, 0.0, 0.0)
	await process_frame
	await process_frame
	_check("the_link_is_up_at_the_band_midpoint",
		not bool(link.call("is_blacked_out"))
			and is_equal_approx(link.call("get_link_quality"), 0.5),
		"quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# Pulling the lost radius in below the drone's distance must black it out
	# immediately; only the setter's own refresh can do that this frame.
	link.lost_distance = 120.0
	_check("shrinking_lost_distance_blacks_out_in_the_same_frame",
		bool(link.call("is_blacked_out")) and is_zero_approx(link.call("get_link_quality")),
		"immediately after the write: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	# Pushing the clean radius out past the drone must restore it, again in the
	# same frame and through the other setter.
	link.clean_distance = 150.0
	_check("growing_clean_distance_restores_the_link_in_the_same_frame",
		not bool(link.call("is_blacked_out"))
			and is_equal_approx(link.call("get_link_quality"), 1.0),
		"immediately after the write: quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	link.queue_free()
	drone.queue_free()
	station.queue_free()
	await process_frame


## The panel reads the link's current quality when it resolves it, rather than
## waiting for the next change. Without that, a panel that becomes ready during
## a blackout would draw one clean frame over a dead feed - the panel-side twin
## of the client's initial-publish problem.
func _a_panel_resolving_an_already_down_link_starts_degraded() -> void:
	var link := LinkScript.new()
	link.dropouts_enabled = false
	link.name = "AlreadyDownForPanel"
	root.add_child(link)
	link.call("force_dropout", 60.0)
	await process_frame
	_check("the_link_is_already_down_before_the_panel_exists",
		bool(link.call("is_blacked_out"))
			and is_zero_approx(link.call("get_link_quality")),
		"quality %.4f blacked_out %s" % [
			link.call("get_link_quality"), link.call("is_blacked_out")])

	var panel := PanelScript.new()
	panel.signal_link_path = NodePath("../AlreadyDownForPanel")
	root.add_child(panel)
	await process_frame

	_check("the_panel_adopts_the_links_current_quality_on_resolve",
		is_zero_approx(panel.call("get_signal_quality")),
		"panel quality on its first frame = %.4f (link reports %.4f)" % [
			panel.call("get_signal_quality"), link.call("get_link_quality")])

	# And it still tracks later changes, so adopting the initial value has not
	# replaced the subscription.
	link.call("force_dropout", 0.0)
	await process_frame
	_check("the_panel_still_follows_the_link_after_recovery",
		is_equal_approx(panel.call("get_signal_quality"), 1.0),
		"panel quality after recovery = %.4f" % panel.call("get_signal_quality"))

	panel.queue_free()
	link.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# STEP-2: settings store, settings menu, cursor policy
# ---------------------------------------------------------------------------

## Every settings check writes here instead of user://settings.cfg, so running
## the gate never touches the player's own saved settings.
func _test_settings_path() -> String:
	return "user://__final_polish_test_settings.cfg"


func _clear_test_settings() -> void:
	var absolute := ProjectSettings.globalize_path(_test_settings_path())
	if FileAccess.file_exists(_test_settings_path()):
		DirAccess.remove_absolute(absolute)


func _write_raw_settings(contents: String) -> void:
	var file := FileAccess.open(_test_settings_path(), FileAccess.WRITE)
	file.store_string(contents)
	file.close()


## Builds an unparented store pointed at the test settings file. Targets are
## given as sibling paths rather than through get_path_to, because that needs
## both nodes already in the tree and this store is configured before it is
## added - which is also how the shipped scene does it.
## Instantiates the shipped scene with its SettingsStore already pointed at the
## test settings file, then adds it to the tree. The redirect happens before the
## node enters the tree, because instantiate() does not run _ready: doing it
## afterwards would leave a window in which the store is live on the player's
## real settings path.
func _instantiate_main_scene_with_test_settings() -> Node:
	var packed := load("res://scenes/main.tscn") as PackedScene
	var scene := packed.instantiate()
	var store := scene.get_node_or_null("HUD/SettingsStore")
	if store != null:
		store.settings_path = _test_settings_path()
	root.add_child(scene)
	await process_frame
	await process_frame
	return scene


func _new_store(client: Node = null, rig: Node = null) -> Node:
	var store := StoreScript.new()
	store.settings_path = _test_settings_path()
	if client != null:
		store.detection_client_path = NodePath("../" + str(client.name))
	if rig != null:
		store.fpv_rig_path = NodePath("../" + str(rig.name))
	return store


## A first run has no file. That is not an error and must not be reported as
## one; it simply means the defaults are in force.
func _a_missing_settings_file_yields_defaults() -> void:
	_clear_test_settings()
	var store := _new_store()
	root.add_child(store)
	await process_frame
	_check("a_missing_file_reports_that_it_did_not_load",
		not bool(store.call("load_settings")),
		"load_settings() = %s" % store.call("load_settings"))
	_check("a_missing_file_leaves_the_default_interval",
		is_equal_approx(store.call("get_detection_interval"), 0.3),
		"interval = %.4f" % store.call("get_detection_interval"))
	_check("a_missing_file_leaves_the_default_resolution",
		store.call("get_fpv_resolution") == Vector2i(320, 180),
		"resolution = %s" % str(store.call("get_fpv_resolution")))
	store.queue_free()
	await process_frame


## The whole point of persisting: what one run saved, the next run restores.
func _settings_survive_a_reload() -> void:
	_clear_test_settings()
	var first := _new_store()
	root.add_child(first)
	await process_frame
	first.call("set_detection_interval", 0.75)
	first.call("set_fpv_resolution", Vector2i(640, 360))
	first.queue_free()
	await process_frame

	var second := _new_store()
	root.add_child(second)
	await process_frame
	_check("a_saved_interval_is_restored_by_the_next_run",
		is_equal_approx(second.call("get_detection_interval"), 0.75),
		"interval after reload = %.4f (expected 0.75)" % second.call("get_detection_interval"))
	_check("a_saved_resolution_is_restored_by_the_next_run",
		second.call("get_fpv_resolution") == Vector2i(640, 360),
		"resolution after reload = %s (expected 640x360)" % str(second.call("get_fpv_resolution")))
	second.queue_free()
	await process_frame


## A settings file is data, and data can be wrong. None of these may crash, and
## none may install a value the owning node would refuse.
func _a_hostile_settings_file_falls_back_without_crashing() -> void:
	# Each case names the EXACT value expected, not merely "something in range".
	# A value that is merely in range is too weak a claim: float("soon") is 0.0,
	# which clamps to the minimum and would look perfectly healthy while proving
	# the store had trusted a string where a number belongs.
	var cases := [
		{
			"name": "not_ini_at_all",
			"body": "this is not a config file at all !!! ][ = =",
			"interval": 0.3, "resolution": Vector2i(320, 180),
		},
		{
			"name": "wrong_types",
			"body": "[detection]\npoll_interval_seconds=\"soon\"\n[fpv]\nresolution=\"big\"\n",
			"interval": 0.3, "resolution": Vector2i(320, 180),
		},
		{
			"name": "out_of_range_interval",
			"body": "[detection]\npoll_interval_seconds=9999.0\n",
			"interval": 5.0, "resolution": Vector2i(320, 180),
		},
		{
			"name": "negative_interval",
			"body": "[detection]\npoll_interval_seconds=-42.0\n",
			"interval": 0.05, "resolution": Vector2i(320, 180),
		},
		{
			"name": "absurd_resolution",
			"body": "[fpv]\nresolution=Vector2i(99999, 99999)\n",
			"interval": 0.3, "resolution": Vector2i(640, 360),
		},
		{
			"name": "empty_file",
			"body": "",
			"interval": 0.3, "resolution": Vector2i(320, 180),
		},
		{
			# ConfigFile parses this as a real float, and clampf(nan) is nan -
			# so without an explicit guard a NaN would travel all the way into
			# the detection client's running Timer.
			"name": "nan_interval",
			"body": "[detection]\npoll_interval_seconds=nan\n",
			"interval": 0.3, "resolution": Vector2i(320, 180),
		},
		{
			"name": "inf_interval",
			"body": "[detection]\npoll_interval_seconds=inf\n",
			"interval": 0.3, "resolution": Vector2i(320, 180),
		},
	]
	for case in cases:
		_clear_test_settings()
		_write_raw_settings(str(case["body"]))
		var store := _new_store()
		root.add_child(store)
		await process_frame
		var interval: float = store.call("get_detection_interval")
		var resolution: Vector2i = store.call("get_fpv_resolution")
		_check("corrupt_file_%s_yields_the_expected_interval" % case["name"],
			is_equal_approx(interval, float(case["interval"])),
			"interval %.4f, expected %.4f" % [interval, float(case["interval"])])
		_check("corrupt_file_%s_yields_the_expected_resolution" % case["name"],
			resolution == case["resolution"],
			"resolution %s, expected %s" % [str(resolution), str(case["resolution"])])
		store.queue_free()
		await process_frame
	_clear_test_settings()


## The store clamps rather than trusting its caller, so no path through the menu
## can install an interval the detection client would reject.
func _the_store_clamps_and_snaps_what_it_is_given() -> void:
	_clear_test_settings()
	var store := _new_store()
	root.add_child(store)
	await process_frame

	store.call("set_detection_interval", 999.0)
	_check("an_absurdly_large_interval_is_clamped_to_the_maximum",
		is_equal_approx(store.call("get_detection_interval"), 5.0),
		"interval = %.4f" % store.call("get_detection_interval"))
	store.call("set_detection_interval", -1.0)
	_check("a_negative_interval_is_clamped_to_the_minimum",
		is_equal_approx(store.call("get_detection_interval"), 0.05),
		"interval = %.4f" % store.call("get_detection_interval"))

	# Snapping, not clamping: the presets are a closed set, so a size between
	# two of them has to land on one rather than be stored as-is.
	store.call("set_fpv_resolution", Vector2i(300, 170))
	_check("an_off_preset_resolution_snaps_to_the_nearest_preset",
		store.call("get_fpv_resolution") == Vector2i(320, 180),
		"resolution = %s" % str(store.call("get_fpv_resolution")))
	store.call("set_fpv_resolution", Vector2i(4000, 4000))
	_check("an_enormous_resolution_snaps_to_the_largest_preset",
		store.call("get_fpv_resolution") == Vector2i(640, 360),
		"resolution = %s" % str(store.call("get_fpv_resolution")))
	store.call("set_fpv_resolution", Vector2i(1, 1))
	_check("a_tiny_resolution_snaps_to_the_smallest_preset",
		store.call("get_fpv_resolution") == Vector2i(160, 90),
		"resolution = %s" % str(store.call("get_fpv_resolution")))

	store.queue_free()
	await process_frame
	_clear_test_settings()


## "Changes take effect immediately" is the acceptance criterion, so the write
## has to reach the live nodes, not just the store's own copy - and for the
## interval it has to reach the running Timer, not only the property.
func _a_setting_reaches_the_live_nodes_at_once() -> void:
	_clear_test_settings()
	var rig := _StubRig.new()
	rig.name = "StubRigForSettings"
	root.add_child(rig)
	var client := ClientScript.new()
	client.name = "StubClientForSettings"
	root.add_child(client)
	await process_frame

	var store := _new_store(client, rig)
	root.add_child(store)
	await process_frame

	var timer := client._timer as Timer
	store.call("set_detection_interval", 0.85)
	_check("the_interval_reaches_the_client_property_immediately",
		is_equal_approx(client.poll_interval_seconds, 0.85),
		"client.poll_interval_seconds = %.4f" % client.poll_interval_seconds)
	_check("the_interval_reaches_the_running_timer_immediately",
		is_equal_approx(timer.wait_time, 0.85),
		"timer.wait_time = %.4f" % timer.wait_time)

	store.call("set_fpv_resolution", Vector2i(640, 360))
	_check("the_resolution_reaches_the_rig_immediately",
		rig.fpv_resolution == Vector2i(640, 360),
		"rig.fpv_resolution = %s" % str(rig.fpv_resolution))

	# And the client is retuned rather than replaced: the same Timer instance
	# must still be the one running, or an in-flight poll would be dropped.
	_check("changing_the_interval_keeps_the_same_timer",
		client._timer == timer,
		"timer identity preserved = %s" % (client._timer == timer))

	store.queue_free()
	client.queue_free()
	rig.queue_free()
	await process_frame
	_clear_test_settings()


## Saved values must be in force on the first frame, not applied a moment after
## the world is already running at the wrong resolution.
func _saved_settings_are_applied_on_load_not_after() -> void:
	_clear_test_settings()
	_write_raw_settings(
		"[detection]\npoll_interval_seconds=0.55\n[fpv]\nresolution=Vector2i(160, 90)\n"
	)
	var rig := _StubRig.new()
	rig.name = "StubRigForLoad"
	root.add_child(rig)
	var client := ClientScript.new()
	client.name = "StubClientForLoad"
	root.add_child(client)
	await process_frame

	var store := _new_store(client, rig)
	root.add_child(store)
	# One frame only: _ready has run, nothing else has.
	await process_frame
	_check("a_saved_interval_is_applied_to_the_client_on_load",
		is_equal_approx(client.poll_interval_seconds, 0.55),
		"client.poll_interval_seconds = %.4f" % client.poll_interval_seconds)
	_check("a_saved_resolution_is_applied_to_the_rig_on_load",
		rig.fpv_resolution == Vector2i(160, 90),
		"rig.fpv_resolution = %s" % str(rig.fpv_resolution))

	store.queue_free()
	client.queue_free()
	rig.queue_free()
	await process_frame
	_clear_test_settings()


## Loading must not write the file straight back out, or every launch would be a
## disk write and a crash mid-load could rewrite a file it only meant to read.
func _loading_does_not_rewrite_the_file() -> void:
	_clear_test_settings()
	var first := _new_store()
	root.add_child(first)
	await process_frame
	first.call("set_detection_interval", 0.45)
	first.queue_free()
	await process_frame

	# A sentinel comment the store would never write back. Comparing the file to
	# itself would prove nothing - a rewrite with the same values produces the
	# same bytes - so the file is given a feature that survives being read and
	# would not survive being re-saved.
	var contents_before := FileAccess.get_file_as_string(_test_settings_path())
	_write_raw_settings("; sentinel comment\n" + contents_before)
	var seeded := FileAccess.get_file_as_string(_test_settings_path())

	var second := _new_store()
	root.add_child(second)
	await process_frame
	var contents_after := FileAccess.get_file_as_string(_test_settings_path())
	_check("loading_leaves_the_file_untouched",
		contents_after == seeded and contents_after.contains("sentinel"),
		"sentinel %s after load; %d bytes seeded, %d after" % [
			"survived" if contents_after.contains("sentinel") else "was erased",
			seeded.length(), contents_after.length()])
	_check("the_seeded_file_still_loaded_correctly",
		is_equal_approx(second.call("get_detection_interval"), 0.45),
		"interval after loading the seeded file = %.4f" % second.call("get_detection_interval"))
	second.queue_free()
	await process_frame
	_clear_test_settings()


## The panel's on-screen size is the thing the user chose to keep fixed, so
## changing the feed resolution must not move or resize it.
func _changing_the_resolution_leaves_the_panel_rect_alone() -> void:
	# Redirected BEFORE the scene enters the tree. instantiate() does not run
	# _ready, so setting the path here closes the window in which the store
	# would otherwise be pointed at the player's real settings file.
	var scene: Node = await _instantiate_main_scene_with_test_settings()

	var panel := scene.get_node_or_null("HUD/FpvPanel")
	var store := scene.get_node_or_null("HUD/SettingsStore")
	var rig := scene.get_tree().get_first_node_in_group("fpv_rig")
	if panel == null or store == null or rig == null:
		_check("the_scene_exposes_panel_store_and_rig", false,
			"panel %s store %s rig %s" % [str(panel), str(store), str(rig)])
		scene.queue_free()
		await process_frame
		return

	var rect_before: Rect2 = panel.call("get_panel_rect")
	store.call("set_fpv_resolution", Vector2i(640, 360))
	await process_frame
	await process_frame
	var rect_after: Rect2 = panel.call("get_panel_rect")
	_check("the_feed_resolution_actually_changed_on_the_rig",
		rig.get("fpv_resolution") == Vector2i(640, 360),
		"rig.fpv_resolution = %s" % str(rig.get("fpv_resolution")))
	_check("the_panel_rect_is_unchanged_by_a_resolution_change",
		rect_before == rect_after,
		"panel rect %s before, %s after" % [str(rect_before), str(rect_after)])

	store.call("set_fpv_resolution", Vector2i(160, 90))
	await process_frame
	await process_frame
	_check("the_panel_rect_is_unchanged_by_the_opposite_change",
		panel.call("get_panel_rect") == rect_before,
		"panel rect %s after shrinking the feed" % str(panel.call("get_panel_rect")))

	scene.queue_free()
	await process_frame
	_clear_test_settings()


## Builds the menu wired to a store, both parented to root, and waits for their
## ready cascade. Returns [menu, store].
func _menu_with_store() -> Array:
	var store := _new_store()
	store.name = "StoreForMenu"
	root.add_child(store)
	var menu := MenuScript.new()
	menu.name = "MenuUnderTest"
	menu.settings_store_path = NodePath("../StoreForMenu")
	root.add_child(menu)
	await process_frame
	await process_frame
	return [menu, store]


## The panel starts closed, toggles on the action, and reports its own state
## honestly - the session controller's cursor policy reads that state.
func _the_menu_toggles_open_and_closed() -> void:
	_clear_test_settings()
	var pair := await _menu_with_store()
	var menu: Control = pair[0]
	var store: Node = pair[1]

	_check("the_menu_starts_closed",
		not bool(menu.call("is_open")) and not menu.visible,
		"is_open %s visible %s" % [menu.call("is_open"), menu.visible])
	menu.call("toggle")
	_check("toggling_opens_the_menu",
		bool(menu.call("is_open")) and menu.visible,
		"is_open %s visible %s" % [menu.call("is_open"), menu.visible])
	menu.call("toggle")
	_check("toggling_again_closes_it",
		not bool(menu.call("is_open")) and not menu.visible,
		"is_open %s visible %s" % [menu.call("is_open"), menu.visible])

	menu.queue_free()
	store.queue_free()
	await process_frame
	_clear_test_settings()


## Tab is also Godot's built-in ui_focus_next. If the panel's controls could
## take focus, one Tab press would both close the panel and walk focus inside
## it, so every control opts out of focus.
func _the_menu_controls_cannot_steal_the_toggle_key() -> void:
	_clear_test_settings()
	var pair := await _menu_with_store()
	var menu: Control = pair[0]
	var store: Node = pair[1]

	var focusable: Array[String] = []
	var stack: Array[Node] = [menu]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child in node.get_children():
			stack.append(child)
		if node is Control and node != menu:
			var control := node as Control
			if control.focus_mode != Control.FOCUS_NONE:
				focusable.append("%s(%s)" % [control.name, control.get_class()])
	_check("no_menu_control_accepts_focus",
		focusable.is_empty(),
		"controls accepting focus: %s" % str(focusable))

	menu.queue_free()
	store.queue_free()
	await process_frame
	_clear_test_settings()


## The controls are the player's only route to these settings, so moving one has
## to reach the store - and through it the live node - not just repaint itself.
func _operating_a_control_writes_through_to_the_live_node() -> void:
	_clear_test_settings()
	var rig := _StubRig.new()
	rig.name = "StubRigForMenu"
	root.add_child(rig)
	var client := ClientScript.new()
	client.name = "StubClientForMenu"
	root.add_child(client)
	await process_frame

	var store := _new_store(client, rig)
	store.name = "StoreForMenuWrite"
	root.add_child(store)
	var menu := MenuScript.new()
	menu.name = "MenuWriteUnderTest"
	menu.settings_store_path = NodePath("../StoreForMenuWrite")
	root.add_child(menu)
	await process_frame
	await process_frame
	menu.call("set_open", true)

	# Driven through the control's own signal, the way a click does, rather than
	# by calling the store directly - that is the path this check exists for.
	var slider: HSlider = menu._interval_slider
	_check("the_menu_exposes_an_interval_slider", slider != null,
		"slider = %s" % str(slider))
	if slider != null:
		slider.value = 0.65
		_check("moving_the_slider_reaches_the_store",
			is_equal_approx(store.call("get_detection_interval"), 0.65),
			"store interval = %.4f" % store.call("get_detection_interval"))
		_check("moving_the_slider_reaches_the_live_client",
			is_equal_approx(client.poll_interval_seconds, 0.65)
				and is_equal_approx((client._timer as Timer).wait_time, 0.65),
			"client %.4f, timer %.4f" % [
				client.poll_interval_seconds, (client._timer as Timer).wait_time])

	var options: OptionButton = menu._resolution_options
	_check("the_menu_exposes_a_resolution_chooser", options != null,
		"options = %s" % str(options))
	if options != null:
		_check("the_chooser_offers_every_preset",
			options.item_count == StoreScript.RESOLUTION_PRESETS.size(),
			"%d items for %d presets" % [
				options.item_count, StoreScript.RESOLUTION_PRESETS.size()])
		# item_selected is what a click emits; select() alone does not.
		options.select(2)
		options.item_selected.emit(2)
		_check("choosing_a_resolution_reaches_the_live_rig",
			rig.fpv_resolution == StoreScript.RESOLUTION_PRESETS[2],
			"rig.fpv_resolution = %s, expected %s" % [
				str(rig.fpv_resolution), str(StoreScript.RESOLUTION_PRESETS[2])])

	# Reopening must show what the store now holds, not what the panel was
	# built with, so a value changed while it was closed is not overwritten by
	# a stale control the next time the player touches it.
	menu.call("set_open", false)
	store.call("set_detection_interval", 0.2)
	menu.call("set_open", true)
	_check("reopening_resyncs_the_controls_from_the_store",
		is_equal_approx(menu._interval_slider.value, 0.2),
		"slider shows %.4f, store holds %.4f" % [
			menu._interval_slider.value, store.call("get_detection_interval")])

	menu.queue_free()
	store.queue_free()
	client.queue_free()
	rig.queue_free()
	await process_frame
	_clear_test_settings()


## The cursor must be free while the panel is up and locked again after, and
## nothing may lock it out from under a player still using the panel. A headless
## display server ignores Input.mouse_mode entirely, so the decision is what is
## asserted here; the windowed scenario checks the cursor itself.
func _the_cursor_policy_follows_the_menu() -> void:
	_clear_test_settings()
	var scene: Node = await _instantiate_main_scene_with_test_settings()

	var menu := scene.get_node_or_null("HUD/SettingsMenu")
	var store := scene.get_node_or_null("HUD/SettingsStore")
	if menu == null or store == null:
		_check("the_scene_exposes_the_menu_and_store", false,
			"menu %s store %s" % [str(menu), str(store)])
		scene.queue_free()
		await process_frame
		return

	_check("the_session_controller_is_wired_to_the_menu",
		scene._menu == menu,
		"session._menu = %s, scene menu = %s" % [str(scene._menu), str(menu)])
	_check("the_cursor_is_wanted_captured_while_the_menu_is_closed",
		bool(scene.call("wants_cursor_captured")),
		"wants_cursor_captured = %s, menu open = %s" % [
			scene.call("wants_cursor_captured"), menu.call("is_open")])

	menu.call("set_open", true)
	_check("opening_the_menu_releases_the_cursor",
		not bool(scene.call("wants_cursor_captured")),
		"wants_cursor_captured = %s while the menu is open" % scene.call("wants_cursor_captured"))
	# The click-to-recapture path must not fight the open panel. Asserted on
	# what capture_cursor() actually did, not on the menu state it was asked
	# about: re-reading the menu state would be true whether the guard ran or
	# not, and would pass with the guard deleted.
	_check("capture_is_refused_while_the_menu_is_open",
		not bool(scene.call("capture_cursor")),
		"capture_cursor() returned %s while the menu was open" % scene.call("capture_cursor"))

	menu.call("set_open", false)
	_check("closing_the_menu_takes_the_cursor_back",
		bool(scene.call("wants_cursor_captured")) and bool(scene.call("capture_cursor")),
		"wants_cursor_captured = %s, capture_cursor() = %s after closing" % [
			scene.call("wants_cursor_captured"), scene.call("capture_cursor")])

	scene.queue_free()
	await process_frame
	_clear_test_settings()


# ---------------------------------------------------------------------------
# STEP-3: detection history
# ---------------------------------------------------------------------------

func _history_with_client() -> Array:
	var client := ClientScript.new()
	client.name = "ClientForHistory"
	root.add_child(client)
	var history := HistoryScript.new()
	history.name = "HistoryUnderTest"
	history.detection_client_path = NodePath("../ClientForHistory")
	root.add_child(history)
	await process_frame
	return [history, client]


## The whole reason episodes exist: at three polls a second, one entry per poll
## would fill the list with the same sighting and grow without bound.
func _one_continuous_sighting_is_one_entry() -> void:
	var pair := await _history_with_client()
	var history: Node = pair[0]
	var client: Node = pair[1]

	for i in range(25):
		client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.5)])
	_check("twenty_five_consecutive_hits_make_one_entry",
		history.call("get_entry_count") == 1,
		"entry count = %d after 25 hits" % history.call("get_entry_count"))
	_check("the_open_episode_counts_every_hit",
		history.call("get_entries")[0].hit_count == 25,
		"hit_count = %d" % history.call("get_entries")[0].hit_count)

	# Losing the target and finding it again is a second sighting, not more of
	# the first.
	client.detections_updated.emit([])
	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.5)])
	_check("reacquiring_after_a_clear_opens_a_second_entry",
		history.call("get_entry_count") == 2,
		"entry count = %d" % history.call("get_entry_count"))

	# A blackout also ends a sighting: the picture stopped arriving, so what was
	# being tracked is no longer being seen.
	client.detection_unreachable.emit("link_down")
	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.5)])
	_check("reacquiring_after_a_blackout_opens_a_third_entry",
		history.call("get_entry_count") == 3,
		"entry count = %d" % history.call("get_entry_count"))

	history.queue_free()
	client.queue_free()
	await process_frame


## The entry reports the best look the drone got, not whichever poll happened to
## land last.
func _an_entry_keeps_the_strongest_confidence_it_saw() -> void:
	var pair := await _history_with_client()
	var history: Node = pair[0]
	var client: Node = pair[1]

	for confidence in [0.40, 0.93, 0.55, 0.61]:
		client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), confidence)])
	var entry = history.call("get_entries")[0]
	_check("the_entry_keeps_the_highest_confidence_not_the_last",
		is_equal_approx(entry.best_confidence, 0.93),
		"best_confidence = %.4f after 0.40, 0.93, 0.55, 0.61" % entry.best_confidence)
	_check("the_percentage_is_rounded_from_the_best_confidence",
		entry.confidence_percent() == 93,
		"confidence_percent() = %d" % entry.confidence_percent())

	history.queue_free()
	client.queue_free()
	await process_frame


## The cap is what makes the history safe to leave running for ten minutes.
func _the_history_never_grows_past_its_capacity() -> void:
	var pair := await _history_with_client()
	var history: Node = pair[0]
	var client: Node = pair[1]
	history.capacity = 5

	# Each clear/hit pair is a distinct sighting, so this asks for 40 entries
	# from a list that may hold 5.
	for i in range(40):
		client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), float(i) / 100.0)])
		client.detections_updated.emit([])
	_check("the_history_stops_at_its_capacity",
		history.call("get_entry_count") == 5,
		"entry count = %d after 40 sightings with capacity 5" % history.call("get_entry_count"))

	# Oldest-first eviction: the survivors must be the LAST five, identified by
	# the confidences they were given.
	var entries: Array = history.call("get_entries")
	var kept: Array[int] = []
	for entry in entries:
		kept.append(entry.confidence_percent())
	_check("the_oldest_entries_are_the_ones_dropped",
		kept == [35, 36, 37, 38, 39],
		"kept confidences %s, expected the last five (35-39)" % str(kept))

	# Lowering the cap on a full list must evict immediately, not on next write.
	history.capacity = 2
	_check("lowering_the_capacity_trims_at_once",
		history.call("get_entry_count") == 2,
		"entry count = %d after lowering capacity to 2" % history.call("get_entry_count"))

	history.queue_free()
	client.queue_free()
	await process_frame


## An episode evicted while still open must not stay open, or the next hit would
## extend a row that is no longer in the list and the sighting would vanish.
func _an_evicted_open_episode_does_not_swallow_the_next_sighting() -> void:
	var pair := await _history_with_client()
	var history: Node = pair[0]
	var client: Node = pair[1]
	history.capacity = 1

	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.10)])
	_check("the_first_sighting_is_open", bool(history.call("has_open_episode")),
		"has_open_episode = %s" % history.call("has_open_episode"))
	client.detections_updated.emit([])
	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.20)])
	client.detections_updated.emit([])
	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.30)])
	var entries: Array = history.call("get_entries")
	_check("the_surviving_entry_is_the_newest_sighting",
		entries.size() == 1 and entries[0].confidence_percent() == 30,
		"%d entries, newest confidence %d%%" % [
			entries.size(), entries[0].confidence_percent() if entries.size() > 0 else -1])

	# The history must hand out a copy: a caller that holds the returned array
	# should not be able to reorder or extend the record.
	var handed_out: Array = history.call("get_entries")
	var count_before: int = history.call("get_entry_count")
	handed_out.clear()
	_check("get_entries_hands_out_a_copy_not_the_live_record",
		history.call("get_entry_count") == count_before,
		"entry count %d before clearing the returned array, %d after" % [
			count_before, history.call("get_entry_count")])

	history.queue_free()
	client.queue_free()
	await process_frame


## Timestamps are mission-elapsed, so the panel says where in this flight a
## sighting happened rather than what the wall clock read.
func _entries_are_stamped_with_mission_elapsed_time() -> void:
	var pair := await _history_with_client()
	var history: Node = pair[0]
	var client: Node = pair[1]

	var before: float = history.call("get_elapsed_seconds")
	_check("the_mission_clock_starts_near_zero", before < 1.0,
		"elapsed = %.4f on the first frame" % before)
	for i in range(6):
		await process_frame
	var after: float = history.call("get_elapsed_seconds")
	_check("the_mission_clock_advances_with_the_frames", after > before,
		"elapsed %.4f -> %.4f" % [before, after])

	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.5)])
	var entry = history.call("get_entries")[0]
	_check("the_entry_is_stamped_from_the_mission_clock",
		is_equal_approx(entry.started_seconds, after) or absf(entry.started_seconds - after) < 0.5,
		"entry stamped %.4f against a clock reading %.4f" % [entry.started_seconds, after])
	_check("the_timestamp_renders_as_minutes_and_seconds",
		entry.timestamp_text().length() == 5 and entry.timestamp_text().contains(":"),
		"timestamp_text() = %s" % entry.timestamp_text())

	# The format has to survive passing a minute, which "%d:%d" would not.
	var minutes_in := HistoryScript.Entry.new("PİST", 125.0, 0.5)
	_check("a_two_minute_stamp_is_zero_padded",
		minutes_in.timestamp_text() == "02:05",
		"125s renders as %s, expected 02:05" % minutes_in.timestamp_text())

	history.queue_free()
	client.queue_free()
	await process_frame


## The panel renders what the history holds, newest first, and says so plainly
## when there is nothing yet.
func _the_panel_shows_the_newest_sightings_first() -> void:
	var client := ClientScript.new()
	client.name = "ClientForPanel"
	root.add_child(client)
	var history := HistoryScript.new()
	history.name = "HistoryForPanel"
	history.detection_client_path = NodePath("../ClientForPanel")
	root.add_child(history)
	var panel := HistoryPanelScript.new()
	panel.name = "HistoryPanelUnderTest"
	panel.detection_history_path = NodePath("../HistoryForPanel")
	root.add_child(panel)
	await process_frame

	_check("an_empty_history_renders_no_rows",
		_rendered_rows(panel).is_empty() and panel.call("get_visible_lines").is_empty(),
		"rendered %s, reported %s" % [
			str(_rendered_rows(panel)), str(panel.call("get_visible_lines"))])
	_check("an_empty_history_says_so_on_screen",
		panel._empty != null and panel._empty.visible,
		"empty label visible = %s" % (panel._empty.visible if panel._empty != null else "no label"))

	# A sighting still in progress must appear at once. Asserted before any
	# clear, because a clear also announces a change and would refresh the panel
	# on its own - masking a hit that never announced itself.
	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.11)])
	_check("an_open_sighting_is_rendered_before_it_ends",
		_rendered_rows(panel).size() == 1,
		"rendered %s while the sighting is still open" % str(_rendered_rows(panel)))
	_check("the_empty_notice_is_hidden_once_something_is_listed",
		panel._empty != null and not panel._empty.visible,
		"empty label visible = %s with 1 entry" % (
			panel._empty.visible if panel._empty != null else "no label"))
	# A sighting that improves while it is still open must repaint: the row
	# reports the best look so far, so a better one has to reach the screen
	# rather than waiting for the sighting to end.
	client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.64)])
	_check("an_improving_open_sighting_updates_on_screen",
		_rendered_rows(panel).size() == 1 and str(_rendered_rows(panel)[0]).contains("%64"),
		"rendered %s after improving 0.11 to 0.64" % str(_rendered_rows(panel)))
	client.detections_updated.emit([])

	for confidence in [0.22, 0.33]:
		client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), confidence)])
		client.detections_updated.emit([])
	var lines: Array = panel.call("get_visible_lines")
	# Read off the actual Labels, not only the helper. get_visible_lines() is a
	# pure read of the history, so asserting it alone would pass even if the
	# panel never redrew - which is precisely the mutation this must catch.
	var rendered := _rendered_rows(panel)
	_check("the_panel_lists_every_sighting", lines.size() == 3,
		"%d lines for 3 sightings: %s" % [lines.size(), str(lines)])
	_check("the_rendered_rows_match_what_the_panel_reports",
		rendered == lines,
		"rendered %s against reported %s" % [str(rendered), str(lines)])
	_check("the_newest_sighting_is_rendered_first",
		rendered.size() == 3 and str(rendered[0]).contains("%33")
			and str(rendered[2]).contains("%64"),
		"rendered rows = %s (oldest reads %%64: it opened at 0.11 and improved to 0.64)"
			% str(rendered))
	_check("each_rendered_row_carries_a_time_a_target_and_a_percentage",
		rendered.size() > 0 and str(rendered[0]).contains(":")
			and str(rendered[0]).contains("PİST"),
		"first rendered row = %s" % str(rendered[0]))

	panel.queue_free()
	history.queue_free()
	client.queue_free()
	await process_frame


## Rows are allocated once and recycled. Rebuilding them per update would churn
## Labels several times a second for the length of a ten-minute session, which
## is exactly what the fourth requirement rules out.
func _the_panel_recycles_its_rows_instead_of_rebuilding_them() -> void:
	var client := ClientScript.new()
	client.name = "ClientForChurn"
	root.add_child(client)
	var history := HistoryScript.new()
	history.name = "HistoryForChurn"
	history.detection_client_path = NodePath("../ClientForChurn")
	root.add_child(history)
	var panel := HistoryPanelScript.new()
	panel.name = "HistoryPanelChurn"
	panel.detection_history_path = NodePath("../HistoryForChurn")
	root.add_child(panel)
	await process_frame

	var nodes_before := panel.get_child_count()
	var descendants_before := _count_descendants(panel)
	for i in range(200):
		client.detections_updated.emit([_detection(Rect2i(0, 0, 10, 10), 0.5)])
		client.detections_updated.emit([])
	await process_frame
	var descendants_after := _count_descendants(panel)
	_check("two_hundred_sightings_add_no_nodes_to_the_panel",
		descendants_after == descendants_before,
		"%d descendants before, %d after (%d direct children before)" % [
			descendants_before, descendants_after, nodes_before])

	panel.queue_free()
	history.queue_free()
	client.queue_free()
	await process_frame


## The text of every row Label the panel is actually showing, top to bottom.
## This is what is on screen, as opposed to what the panel would say if asked.
func _rendered_rows(panel: Node) -> Array[String]:
	var shown: Array[String] = []
	for row in panel._rows:
		if row.visible:
			shown.append(row.text)
	return shown


func _count_descendants(node: Node) -> int:
	var total := 0
	for child in node.get_children():
		total += 1 + _count_descendants(child)
	return total


## The shipped scene has to be wired, or every check above would be testing a
## graph the game never builds.
func _the_shipped_scene_records_and_shows_history() -> void:
	var scene: Node = await _instantiate_main_scene_with_test_settings()
	var history := scene.get_node_or_null("HUD/DetectionHistory")
	var panel := scene.get_node_or_null("HUD/DetectionHistoryPanel")
	var client := scene.get_node_or_null("HUD/HelipadDetectionClient")
	_check("the_scene_contains_a_detection_history",
		history != null and panel != null,
		"history %s panel %s" % [str(history), str(panel)])
	if history == null or panel == null or client == null:
		scene.queue_free()
		await process_frame
		return

	_check("the_history_is_wired_to_the_scene_client",
		history._client == client,
		"history._client = %s" % str(history._client))
	_check("the_panel_is_wired_to_the_scene_history",
		panel._history == history,
		"panel._history = %s" % str(panel._history))

	client.detections_updated.emit([_detection(Rect2i(4, 5, 6, 7), 0.87)])
	await process_frame
	var lines: Array = panel.call("get_visible_lines")
	_check("a_hit_in_the_shipped_scene_reaches_the_panel",
		lines.size() == 1 and str(lines[0]).contains("%87"),
		"lines = %s" % str(lines))

	scene.queue_free()
	await process_frame
	_clear_test_settings()


## The Tab key is the player's only way into the settings menu, and until this
## existed nothing drove it. Every other check reaches the panel by calling
## toggle() or set_open() directly, so deleting SettingsMenu._input outright -
## leaving the menu permanently unopenable - passed the whole suite. The action
## appeared in exactly one place: static_check, which proves the InputMap binds
## Tab but not that anything listens for it.
func _the_tab_key_actually_opens_and_closes_the_menu() -> void:
	var scene: Node = await _instantiate_main_scene_with_test_settings()
	var menu := scene.get_node_or_null("HUD/SettingsMenu")
	if menu == null:
		_check("the_scene_exposes_the_settings_menu", false, "menu is null")
		scene.queue_free()
		await process_frame
		return

	_check("the_menu_starts_closed_in_the_shipped_scene",
		not bool(menu.call("is_open")),
		"is_open = %s" % menu.call("is_open"))

	# A real event pushed through the real viewport, not a direct call: this is
	# the whole point of the check.
	await _press_toggle_key()
	_check("pressing_tab_opens_the_menu",
		bool(menu.call("is_open")),
		"is_open = %s after a Tab press" % menu.call("is_open"))

	await _press_toggle_key()
	_check("pressing_tab_again_closes_it",
		not bool(menu.call("is_open")),
		"is_open = %s after a second Tab press" % menu.call("is_open"))

	# Tab is also Godot's built-in ui_focus_next. Consuming the event is the
	# stated reason the toggle lives in _input rather than _unhandled_input, and
	# it has to be asserted separately: today no HUD control accepts focus, so a
	# missing consumption would go unnoticed until one did.
	var handled := await _press_toggle_key()
	_check("the_toggle_key_is_consumed_so_it_cannot_also_move_focus",
		handled,
		"viewport reported input handled = %s after the Tab press" % handled)
	await _press_toggle_key()

	scene.queue_free()
	await process_frame
	_clear_test_settings()


## Pushes one Tab press through the viewport and reports whether anything
## consumed it. Returns the viewport's own is_input_handled() for that event.
func _press_toggle_key() -> bool:
	var event := InputEventKey.new()
	event.physical_keycode = KEY_TAB
	event.pressed = true
	root.push_input(event)
	var handled := root.is_input_handled()
	# The release, so a held-key state is not left behind for the next press.
	var release := InputEventKey.new()
	release.physical_keycode = KEY_TAB
	release.pressed = false
	root.push_input(release)
	await process_frame
	return handled


## Builds one entry of the set HelipadDetectionClient publishes.
##
## The client's own inner class rather than a stand-in, so these tests exercise
## the same object the shipped consumers read - a Dictionary would not, since
## GDScript has no dot access for one and every consumer reads .box/.confidence.
func _detection(
	box: Rect2i, confidence: float, number: int = 1, track_id: int = -1
) -> Object:
	# track_id defaults to the number, which gives each number one stable
	# identity for the whole of a case - what these tests mean when they report
	# "pad 1" twice. A case that needs a RECYCLED number, the same key on a
	# different pad, passes a different track_id explicitly.
	return preload("res://scripts/helipad_detection_client.gd").TrackedDetection.new(
		box, confidence, number, number if track_id < 0 else track_id
	)
