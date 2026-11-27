class_name LidarPanel
extends Control
##
## Shows what the LiDAR found, as a list on the HUD.
##
## Rendering only. It holds no detection of its own and decides nothing about
## what counts as an object; it redraws from LidarOverlay whenever that node
## reports a new revolution, so the list and the boxes in the world are always
## the same result.
##
## Rows are recycled rather than rebuilt, the same way DetectionHistoryPanel
## does it: the cluster count is capped, so the number of rows needed has a
## fixed maximum, and creating and freeing Labels every revolution for the
## length of a session is churn with nothing to show for it.
##
## Placed under the detection-history panel on the right. That panel is 484x190
## at a (20, 298) margin, so it ends at y = 488; this one starts at 496 and is
## 160 tall, ending at 656 - clear of the control hint, which occupies
## y = 676..704 on the left. It hides itself when the window is too short or too
## narrow to hold it there, the same way the two panels above it do, rather than
## overlapping something else.
##
## Geometry only, because that is what the detector reports: distance, then the
## three extents. There is no name or class column and there is nothing to put
## in one.

## The LidarOverlay this panel renders.
@export var overlay_path: NodePath

## Distance from the top-right corner, in pixels. The default clears the
## detection-history panel above it, which ends at y = 298 + 190 = 488.
@export var panel_margin: Vector2i = Vector2i(20, 496):
	set(value):
		panel_margin = value
		_apply_layout()

@export var panel_size: Vector2i = Vector2i(484, 160):
	set(value):
		panel_size = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_layout()

## Width kept clear on the left for the rest of the HUD, matching the panels
## above so all three hide under the same conditions.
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

const TITLE_TEXT := "LIDAR NESNELERİ"
const EMPTY_TEXT := "Tarama için L"
const MAX_ROWS := 8

var _overlay: Node = null
var _background: ColorRect = null
var _border: ColorRect = null
var _title: Label = null
var _empty: Label = null
var _rows_box: VBoxContainer = null
var _rows: Array[Label] = []


func _ready() -> void:
	_build_ui()
	_resolve_overlay()
	get_viewport().size_changed.connect(_apply_layout)
	_apply_layout()
	_refresh()


func _resolve_overlay() -> void:
	if overlay_path == NodePath():
		return
	_overlay = get_node_or_null(overlay_path)
	if _overlay != null and _overlay.has_signal("detection_updated"):
		_overlay.connect("detection_updated", _refresh)


## The lines the panel is showing, top row first. Read by the gate so the text
## can be checked without scraping Labels.
func get_visible_lines() -> Array[String]:
	var lines: Array[String] = []
	if _overlay == null:
		return lines
	var clusters: Array = _overlay.call("get_clusters")
	for index in range(mini(clusters.size(), MAX_ROWS)):
		var cluster = clusters[index]
		lines.append("%d. %5.1f m · %.1f × %.1f × %.1f m · %d nokta" % [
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
	column.offset_left = 10.0
	column.offset_top = 6.0
	column.offset_right = -10.0
	column.offset_bottom = -6.0
	add_child(column)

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
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 0.0
	# Hidden rather than drawn over the rest of the HUD when there is no room,
	# matching the two panels above it.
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


## Redraws from the overlay. Rows already allocated are reused; only their text
## and visibility change, so nothing is created or freed per revolution.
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
