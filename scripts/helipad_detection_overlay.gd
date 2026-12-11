class_name HelipadDetectionOverlay
extends Control
## Draws the detection results over the FPV panel: a box per pad labelled with
## its number and confidence, or "No signal" when the service can't be
## reached. The client assigns the numbers; this only draws them.
##
## Boxes arrive in fpv_resolution pixels and are mapped into the feed's
## on-screen area, which is letterboxed when the panel and the feed have
## different aspect ratios.

@export var fpv_panel_path: NodePath
@export var detection_client_path: NodePath

## Sized for the 480x270 panel.
@export_range(8, 40, 1) var label_font_size: int = 18

@export var box_color: Color = Color(1.0, 0.290196, 0.290196, 0.95)
@export_range(1.0, 8.0, 0.5) var box_line_width: float = 2.0
@export var hit_label_color: Color = Color(1.0, 0.290196, 0.290196, 1.0)
@export var unreachable_label_color: Color = Color(0.9, 0.9, 0.9, 0.9)

const FPV_RIG_GROUP := &"fpv_rig"
const UNREACHABLE_TEXT := "No signal"
const LABEL_GAP := 4.0
const NO_NUMBER := 0

enum State { CLEAR, HIT, UNREACHABLE }

# One label per box, created as needed and hidden (not freed) when unused.
var _hit_labels: Array[Label] = []
@onready var _status_label: Label = Label.new()

var _panel: Control = null
var _client: Node = null
var _rig: Node = null

var _state: int = State.CLEAR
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
		# The panel can resize without a viewport event, so sync every frame
		# until set up.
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
	# Drop the old boxes: they describe a picture that is no longer arriving.
	_detections = []
	_sync_hit_labels()
	_status_label.visible = true
	_layout_status_label()
	queue_redraw()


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


## "2 · 87%", or just "87%" for a pad without a number.
func _label_text(detection: Variant) -> String:
	var percent := int(round(float(detection.confidence) * 100.0))
	if int(detection.number) == NO_NUMBER:
		return "%d%%" % percent
	return "%d · %d%%" % [int(detection.number), percent]


func _layout_status_label() -> void:
	if not _status_label.visible:
		return
	var label_size: Vector2 = _status_label.get_minimum_size()
	_status_label.position = (size - label_size) / 2.0


## Maps a box from fpv_resolution pixels into this control, including the
## letterbox offset. Every box and label goes through here.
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


## Above the box, or below it when there is no room at the top.
func _place_label(label: Label, box: Rect2) -> void:
	var label_height: float = label.get_minimum_size().y
	var above_top := box.position.y - LABEL_GAP - label_height
	var label_y := above_top if above_top >= 0.0 else box.position.y + box.size.y + LABEL_GAP
	label.position = Vector2(maxf(0.0, box.position.x), label_y)
