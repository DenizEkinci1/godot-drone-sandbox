class_name HelipadDetectionOverlay
extends Control
##
## Draws HelipadDetectionClient's results on top of the FPV panel: one outlined
## box per detected pad, each labelled with the number the player presses to
## land at it and how sure the detector is, or a "Sinyal yok" status label when
## the service is unreachable. Nothing here decides anything - not even which
## number a box carries, which the client assigns and this only renders - it
## turns the client's signals into pixels, mapped from the rig's fpv_resolution
## pixel space into the panel's actual on-screen sub-rect, which can be
## smaller than the panel itself, letterboxed, whenever FpvPanel.panel_size
## and FpvCameraRig.fpv_resolution have different aspect ratios (FpvPanel's
## Feed uses STRETCH_KEEP_ASPECT_CENTERED).
##
## Reads FpvPanel and FpvCameraRig through their existing public API only;
## neither is modified by this task.

## The FpvPanel this overlay tracks and draws on top of.
@export var fpv_panel_path: NodePath
## The HelipadDetectionClient this overlay listens to.
@export var detection_client_path: NodePath

## Point size of the per-box number label. Sized for the enlarged 480x270
## feed: at the old 320x180 size the default theme size was already close to
## the smallest legible against a moving picture, and the boxes are now half
## again as far apart, so the label grew with them.
@export_range(8, 40, 1) var label_font_size: int = 18

@export var box_color: Color = Color(1.0, 0.290196, 0.290196, 0.95)
@export_range(1.0, 8.0, 0.5) var box_line_width: float = 2.0
@export var hit_label_color: Color = Color(1.0, 0.290196, 0.290196, 1.0)
@export var unreachable_label_color: Color = Color(0.9, 0.9, 0.9, 0.9)

const FPV_RIG_GROUP := &"fpv_rig"
const UNREACHABLE_TEXT := "Sinyal yok"
const LABEL_GAP := 4.0
## Number meaning "visible but not selectable", matching the client's own.
const NO_NUMBER := 0

enum State { CLEAR, HIT, UNREACHABLE }

## One label per box, created on demand and reused. Labels are hidden rather
## than freed when the count drops, because the count changes several times a
## second as pads enter and leave frame and churning Nodes at that rate is the
## kind of allocation the soak gate exists to catch.
var _hit_labels: Array[Label] = []
@onready var _status_label: Label = Label.new()

var _panel: Control = null
var _client: Node = null
var _rig: Node = null

var _state: int = State.CLEAR
## The current set, exactly as the client published it.
var _detections: Array = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_TOP_LEFT)

	_status_label.add_theme_color_override("font_color", unreachable_label_color)
	_status_label.text = UNREACHABLE_TEXT
	_status_label.visible = false
	add_child(_status_label)

	if fpv_panel_path != NodePath():
		_panel = get_node_or_null(fpv_panel_path) as Control
	if _panel == null:
		push_warning("HelipadDetectionOverlay has no valid fpv_panel_path; it will never draw.")

	if detection_client_path != NodePath():
		_client = get_node_or_null(detection_client_path)
	if _client != null:
		_client.connect("detections_updated", _on_detections_updated)
		_client.connect("detection_unreachable", _on_detection_unreachable)
	else:
		push_warning(
			"HelipadDetectionOverlay has no valid detection_client_path; it will never draw."
		)

	get_viewport().size_changed.connect(_sync_to_panel)
	_sync_to_panel()
	set_process(true)


func _process(_delta: float) -> void:
	if _rig == null:
		_rig = get_tree().get_first_node_in_group(FPV_RIG_GROUP)
	if _panel != null:
		# The panel can appear or resize independently of a viewport-size
		# event (its own layout only re-runs on that signal or an @export
		# change), so this stays cheap but current every frame until resolved.
		_sync_to_panel()
	if _rig != null and _panel != null:
		set_process(false)


func _sync_to_panel() -> void:
	if _panel == null:
		visible = false
		return
	visible = _panel.visible
	if not visible:
		return
	var panel_rect: Rect2 = _panel.call("get_panel_rect")
	global_position = panel_rect.position
	size = panel_rect.size
	_layout_status_label()
	queue_redraw()


func _on_detections_updated(detections: Array) -> void:
	_detections = detections
	_state = State.CLEAR if detections.is_empty() else State.HIT
	_status_label.visible = false
	_sync_hit_labels()
	queue_redraw()


func _on_detection_unreachable(_reason: String) -> void:
	_state = State.UNREACHABLE
	# The set is dropped, not just hidden. An unreachable service means the last
	# answer describes a picture that is no longer arriving, and leaving the
	# boxes in place would have the player pressing a number for a pad the
	# drone may no longer be looking at.
	_detections = []
	_sync_hit_labels()
	_status_label.visible = true
	_layout_status_label()
	queue_redraw()


## Grows the label pool to fit the current set and hides the rest.
func _sync_hit_labels() -> void:
	while _hit_labels.size() < _detections.size():
		var label := Label.new()
		label.add_theme_color_override("font_color", hit_label_color)
		label.add_theme_font_size_override("font_size", label_font_size)
		label.visible = false
		add_child(label)
		_hit_labels.append(label)
	for index in _hit_labels.size():
		var label: Label = _hit_labels[index]
		if index >= _detections.size():
			label.visible = false
			continue
		label.text = _label_text(_detections[index])
		label.visible = _state == State.HIT


## What one box says: its number, then how sure the detector is.
##
## The number leads because it is what the player acts on - it is the key they
## press. A pad past the ninth carries no number and says so by showing only a
## confidence, rather than borrowing a number that belongs to another pad.
func _label_text(detection: Variant) -> String:
	var percent := int(round(float(detection.confidence) * 100.0))
	if int(detection.number) == NO_NUMBER:
		return "%%%d" % percent
	return "%d · %%%d" % [int(detection.number), percent]


func _layout_status_label() -> void:
	if not _status_label.visible:
		return
	var label_size: Vector2 = _status_label.get_minimum_size()
	_status_label.position = (size - label_size) / 2.0


## Maps a box in the rig's fpv_resolution pixel space into this overlay's local
## coordinates, accounting for FpvPanel.Feed's STRETCH_KEEP_ASPECT_CENTERED
## letterboxing whenever fpv_resolution and panel_size differ in aspect ratio.
## Falls back to the panel's own panel_size (a 1:1 assumption) if the rig has
## not resolved yet, which only ever undershoots a genuine mismatch rather
## than drawing something wildly wrong.
##
## Every box goes through this one mapping. Numbers are drawn from the boxes
## this returns, so a second mapping would be a way for a number to end up
## beside a box other than its own.
func _box_in_local_space(box_image_space: Rect2i) -> Rect2:
	if _panel == null:
		return Rect2()
	var texture_size: Vector2 = (
		Vector2(_rig.get("fpv_resolution")) if _rig != null
		else Vector2(_panel.get("panel_size"))
	)
	if texture_size.x <= 0.0 or texture_size.y <= 0.0:
		return Rect2()
	var container_size: Vector2 = size
	var scale_factor: float = minf(
		container_size.x / texture_size.x, container_size.y / texture_size.y
	)
	var displayed_size := texture_size * scale_factor
	var displayed_offset := (container_size - displayed_size) / 2.0
	return Rect2(
		displayed_offset + Vector2(box_image_space.position) * scale_factor,
		Vector2(box_image_space.size) * scale_factor,
	)


func _draw() -> void:
	if _state != State.HIT or _panel == null:
		return
	for index in _detections.size():
		var box := _box_in_local_space(_detections[index].box)
		if box.size.x <= 0.0 or box.size.y <= 0.0:
			continue
		draw_rect(box, box_color, false, box_line_width)
		if index < _hit_labels.size():
			_place_label(_hit_labels[index], box)


## Puts one label beside its own box.
##
## Prefer just above the box; when the box sits near the panel's own top edge
## (which the label's own height can still overflow even with a maxf(0.0, ...)
## clamp), drop it just below the box instead rather than crowding or
## overlapping the panel border.
func _place_label(label: Label, box: Rect2) -> void:
	var label_height: float = label.get_minimum_size().y
	var above_top := box.position.y - LABEL_GAP - label_height
	var label_y := above_top if above_top >= 0.0 else box.position.y + box.size.y + LABEL_GAP
	label.position = Vector2(maxf(0.0, box.position.x), label_y)
