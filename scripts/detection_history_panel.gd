class_name DetectionHistoryPanel
extends Control
##
## Shows DetectionHistory's entries as a simple list on the HUD.
##
## Rendering only. It holds no history of its own and decides nothing about what
## counts as a sighting; it redraws from the history whenever that changes.
##
## Rows are recycled rather than rebuilt. The history is capped, so the number
## of rows needed has a fixed maximum, and creating and freeing Labels several
## times a second for the length of a ten-minute session is exactly the kind of
## churn the fourth requirement of this task has to rule out.
##
## Placed under the FPV panel on the right, clear of the speed readout at the
## top left and the control hint at the bottom left. It hides itself when the
## window is too short to hold it there, the same way FpvPanel does, rather than
## overlapping something else.

## The DetectionHistory this panel renders.
@export var detection_history_path: NodePath

## Distance from the top-right corner, in pixels. The default clears the FPV
## panel above it, which is 480x270 plus a 2px border at a (20, 16) margin -
## so it ends at y = 16 + 274 = 290 and this panel starts below that.
@export var panel_margin: Vector2i = Vector2i(20, 298):
	set(value):
		panel_margin = value
		_apply_layout()

@export var panel_size: Vector2i = Vector2i(484, 190):
	set(value):
		panel_size = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_layout()

## Width kept clear on the left for the rest of the HUD, matching FpvPanel's own
## reserve so the two hide under the same conditions.
@export_range(0, 2000, 1) var reserved_left_px: int = 340:
	set(value):
		reserved_left_px = value
		_apply_layout()

@export var background_color: Color = Color(0.05, 0.06, 0.08, 0.72)
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.5)
@export var text_color: Color = Color(0.878431, 0.898039, 0.921569, 1.0)
@export var empty_color: Color = Color(0.878431, 0.898039, 0.921569, 0.55)
@export_range(8, 32, 1) var title_font_size: int = 14
@export_range(8, 32, 1) var row_font_size: int = 13

const TITLE_TEXT := "DETECTION HISTORY"
const EMPTY_TEXT := "No detections yet"

var _history: Node = null
var _background: ColorRect = null
var _border: ColorRect = null
var _title: Label = null
var _empty: Label = null
var _rows_box: VBoxContainer = null
var _rows: Array[Label] = []


func _ready() -> void:
	_build_ui()
	_resolve_history()
	get_viewport().size_changed.connect(_apply_layout)
	_apply_layout()
	_refresh()


func _resolve_history() -> void:
	if detection_history_path == NodePath():
		push_warning("DetectionHistoryPanel has no detection_history_path; it stays empty.")
		return
	var candidate := get_node_or_null(detection_history_path)
	if candidate == null or not candidate.has_method("get_entries"):
		push_warning(
			"DetectionHistoryPanel cannot use detection_history_path \"%s\" " % detection_history_path
			+ "(missing, or not a DetectionHistory); it stays empty."
		)
		return
	_history = candidate
	_history.connect("history_changed", _refresh)


## The most recent entries, newest first, as the lines the panel shows. Exposed
## so a test can assert what is on screen without scraping Labels.
func get_visible_lines() -> Array[String]:
	var lines: Array[String] = []
	if _history == null:
		return lines
	var entries: Array = _history.call("get_entries")
	var shown := mini(entries.size(), _max_visible_rows())
	for index in range(shown):
		# Newest first: the latest sighting is the one being looked for.
		var entry = entries[entries.size() - 1 - index]
		lines.append("%s  %s  %d%%" % [
			entry.timestamp_text(), entry.target, entry.confidence_percent(),
		])
	return lines


func _max_visible_rows() -> int:
	var usable := float(panel_size.y) - float(title_font_size) - 18.0
	return maxi(1, int(usable / (float(row_font_size) + 6.0)))


func _styled_label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", font_size)
	return label


func _build_ui() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_border = ColorRect.new()
	_border.color = border_color
	_border.set_anchors_preset(Control.PRESET_FULL_RECT)
	_border.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_border)

	_background = ColorRect.new()
	_background.color = background_color
	_background.set_anchors_preset(Control.PRESET_FULL_RECT)
	_background.offset_left = 1.0
	_background.offset_top = 1.0
	_background.offset_right = -1.0
	_background.offset_bottom = -1.0
	_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_background)

	var column := VBoxContainer.new()
	column.set_anchors_preset(Control.PRESET_FULL_RECT)
	column.offset_left = 10.0
	column.offset_top = 6.0
	column.offset_right = -10.0
	column.offset_bottom = -6.0
	column.add_theme_constant_override("separation", 4)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(column)

	_title = _styled_label(TITLE_TEXT, title_font_size, text_color)
	column.add_child(_title)

	_empty = _styled_label(EMPTY_TEXT, row_font_size, empty_color)
	column.add_child(_empty)

	_rows_box = VBoxContainer.new()
	_rows_box.add_theme_constant_override("separation", 2)
	_rows_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(_rows_box)

	# Allocated once, up to what the panel can show. Recycling these is what
	# keeps a long session from churning Labels.
	for i in range(_max_visible_rows()):
		var row := _styled_label("", row_font_size, text_color)
		row.visible = false
		_rows.append(row)
		_rows_box.add_child(row)


func _apply_layout() -> void:
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 0.0
	# Hidden rather than drawn over the rest of the HUD when there is no room,
	# matching what FpvPanel does above it.
	var screen := get_viewport_rect().size
	var available := screen.x - float(reserved_left_px) - float(panel_margin.x)
	var fits := (
		float(panel_size.x) <= available
		and float(panel_size.y) + float(panel_margin.y) <= screen.y
	)
	visible = fits
	if not fits:
		return
	offset_left = -(float(panel_size.x) + float(panel_margin.x))
	offset_right = -float(panel_margin.x)
	offset_top = float(panel_margin.y)
	offset_bottom = float(panel_margin.y) + float(panel_size.y)


## Redraws from the history. Rows already allocated are reused; only their text
## and visibility change, so nothing is created or freed per update.
func _refresh() -> void:
	var lines := get_visible_lines()
	if _empty != null:
		_empty.visible = lines.is_empty()
	for index in range(_rows.size()):
		var row := _rows[index]
		if index < lines.size():
			row.text = lines[index]
			row.visible = true
		else:
			row.text = ""
			row.visible = false


## Screen rectangle the panel occupies. Exposed so the windowed scenario can
## assert it does not overlap the rest of the HUD.
func get_panel_rect() -> Rect2:
	return Rect2(global_position, size)
