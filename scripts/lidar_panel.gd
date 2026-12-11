class_name LidarPanel
extends Control
## Lists the LiDAR objects, nearest first, top left under the speed readout. It
## is 402 px wide to stay clear of the settings menu, keeps off the bottom of
## the screen, and hides when the window is too small. Its height is measured
## from the real fonts.

@export var overlay_path: NodePath

## From the top-left corner; y = 98 is 8 px below the speed readout.
@export var panel_margin: Vector2i = Vector2i(20, 98):
	set(value):
		panel_margin = value
		_apply_layout()

## Width, and a minimum height. The real height comes from
## _measure_full_height().
@export var panel_size: Vector2i = Vector2i(402, 160):
	set(value):
		panel_size = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_layout()

## Kept free at the bottom for the landing prompt (110 px) plus an 8 px gap.
@export_range(0, 600, 1) var reserved_bottom_px: int = 118:
	set(value):
		reserved_bottom_px = value
		_apply_layout()

## Kept free on the right for the FPV and history panels plus an 8 px gap.
@export_range(0, 2000, 1) var reserved_right_px: int = 512:
	set(value):
		reserved_right_px = value
		_apply_layout()

@export var background_color: Color = Color(0.05, 0.06, 0.08, 0.72)
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.5)
@export var text_color: Color = Color(0.878431, 0.898039, 0.921569, 1.0)
## 80% opacity keeps the empty-state line above 4.5:1 contrast, even over a
## white sky. See docs/design/DESIGN.md.
@export var empty_color: Color = Color(0.878431, 0.898039, 0.921569, 0.80)
@export_range(8, 32, 1) var title_font_size: int = 14
@export_range(8, 32, 1) var row_font_size: int = 13

const TITLE_TEXT := "LIDAR OBJECTS"
const EMPTY_TEXT := "Press L to scan"
const MAX_ROWS := 8

var _overlay: Node = null
var _background: ColorRect = null
var _border: ColorRect = null
var _title: Label = null
var _empty: Label = null
var _rows_box: VBoxContainer = null
var _rows: Array[Label] = []
var _column: VBoxContainer = null
var _full_height: float = 0.0

const COLUMN_PADDING := Vector2(10.0, 6.0)


func _ready() -> void:
	_build_ui()
	_full_height = _measure_full_height()
	_resolve_overlay()
	get_viewport().size_changed.connect(_apply_layout)
	_apply_layout()
	_refresh()


func _resolve_overlay() -> void:
	if overlay_path == NodePath():
		return
	_overlay = get_node_or_null(overlay_path)
	if is_instance_valid(_overlay) and _overlay.has_signal("detection_updated"):
		_overlay.connect("detection_updated", _refresh)


## Top row first. Used by the tests.
func get_visible_lines() -> Array[String]:
	var lines: Array[String] = []
	if not is_instance_valid(_overlay):
		return lines
	var clusters: Array = _overlay.call("get_clusters")
	for index in range(mini(clusters.size(), MAX_ROWS)):
		var cluster = clusters[index]
		lines.append("%d. %5.1f m · %.1f × %.1f × %.1f m · %d pts" % [
			index + 1, cluster.distance,
			cluster.size.x, cluster.size.y, cluster.size.z,
			cluster.point_count,
		])
	return lines


func _build_ui() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_border = ColorRect.new()
	_border.name = "Border"
	_border.color = border_color
	_border.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_border.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_border)

	_background = ColorRect.new()
	_background.name = "Background"
	_background.color = background_color
	_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_background.set_anchors_preset(Control.PRESET_FULL_RECT)
	_background.offset_left = 1.0
	_background.offset_top = 1.0
	_background.offset_right = -1.0
	_background.offset_bottom = -1.0
	add_child(_background)

	var column := VBoxContainer.new()
	column.name = "Column"
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.set_anchors_preset(Control.PRESET_FULL_RECT)
	column.offset_left = COLUMN_PADDING.x
	column.offset_top = COLUMN_PADDING.y
	column.offset_right = -COLUMN_PADDING.x
	column.offset_bottom = -COLUMN_PADDING.y
	add_child(column)
	_column = column

	_title = Label.new()
	_title.name = "Title"
	_title.text = TITLE_TEXT
	_title.add_theme_font_size_override("font_size", title_font_size)
	_title.add_theme_color_override("font_color", text_color)
	column.add_child(_title)

	_empty = Label.new()
	_empty.name = "Empty"
	_empty.text = EMPTY_TEXT
	_empty.add_theme_font_size_override("font_size", row_font_size)
	_empty.add_theme_color_override("font_color", empty_color)
	column.add_child(_empty)

	_rows_box = VBoxContainer.new()
	_rows_box.name = "Rows"
	_rows_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(_rows_box)
	for _index in range(MAX_ROWS):
		var row := Label.new()
		row.add_theme_font_size_override("font_size", row_font_size)
		row.add_theme_color_override("font_color", text_color)
		row.visible = false
		_rows.append(row)
		_rows_box.add_child(row)


func _apply_layout() -> void:
	anchor_left = 0.0
	anchor_right = 0.0
	anchor_top = 0.0
	anchor_bottom = 0.0
	var screen := get_viewport_rect().size
	var fits := (
		float(panel_margin.x) + float(panel_size.x) + float(reserved_right_px) <= screen.x
		and float(panel_margin.y) + _panel_height() + float(reserved_bottom_px)
			<= screen.y
	)
	visible = fits
	if not fits:
		return
	offset_left = float(panel_margin.x)
	offset_right = float(panel_margin.x) + float(panel_size.x)
	offset_top = float(panel_margin.y)
	offset_bottom = float(panel_margin.y) + _panel_height()


func _panel_height() -> float:
	return maxf(float(panel_size.y), _full_height)


## Height with the title and every row filled in, measured with the real fonts.
func _measure_full_height() -> float:
	if _column == null:
		return 0.0
	var empty_was := _empty.visible
	_empty.visible = false
	for row in _rows:
		row.text = "0"
		row.visible = true
	var height := _column.get_combined_minimum_size().y + COLUMN_PADDING.y * 2.0
	for row in _rows:
		row.text = ""
		row.visible = false
	_empty.visible = empty_was
	return height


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
