class_name LidarPanel
extends Control
##
## Shows what the LiDAR found, as a list on the HUD.
##
## Rendering only. It holds no detection of its own and decides nothing about
## what counts as an object; it redraws from LidarOverlay whenever that node
## reports a new scan, so the list and the boxes in the world are always
## the same result.
##
## Rows are recycled rather than rebuilt, the same way DetectionHistoryPanel
## does it: the cluster count is capped, so the number of rows needed has a
## fixed maximum, and creating and freeing Labels every scan for the
## length of a session is churn with nothing to show for it.
##
## Placed top left, under the speed and altitude readout, which ends at y = 90:
## at a (20, 98) margin, 402x208, so x = 20..422, y = 98..306 in 1280x720.
##
## 402 wide so it stays clear of the settings menu, which opens centred - 420
## wide, x = 430..850 at 1280x720. At 484 it reached x = 504 and the open menu
## sat on its corner (74 x 51 px); the project's own rule, held by
## final_polish_scenario, is that nothing meets the open menu at the design
## size unless the user accepted it by name, and the user chose to narrow this
## panel rather than accept it or hide it. The widest row measured is 276 px,
## inside a 382 px column.
##
## Not at the bottom right, where it first was. The bottom band of the screen
## belongs to two things already: the control hint on the left, and the
## automatic-landing offer in the middle - "Helipad tespit edildi - inecek
## pisti secin: [1] [2] [3]", 64 px up, about 44 tall, and as wide as its text,
## which grows with the number of pads on offer. A list at the bottom right
## sat on the offer's pad keys at 1280x720 and could not be made to miss a line
## whose width it does not control (review finding R2-01). The user chose this
## place over shrinking the list to four rows or hiding it while an offer shows.
##
## It hides itself rather than overlap: when the window is too narrow to keep
## it clear of the right-hand column (484-wide panels at a 20 px margin), or too
## short to keep it above that bottom band - shown from 934 x 424.
##
## Its height is MEASURED, not chosen: the title and all MAX_ROWS rows, laid out
## at their real font sizes, plus the column's padding - 208 px today. The
## first version fixed it at 160 px, which holds about six of the eight rows;
## the last two were drawn below the box, straight onto the sky, and no gate
## noticed because the gates read the rows' text, not where it landed (review
## finding R3-01). The exported height is now a floor only.
##
## Rows are listed nearest first, in the detector's own order: the nearest
## object is the one a pilot has to act on.
##
## Geometry only, because that is what the detector reports: distance, then the
## three extents. There is no name or class column and there is nothing to put
## in one.

## The LidarOverlay this panel renders.
@export var overlay_path: NodePath

## Distance from the top-left corner, in pixels. The default clears the
## speed and altitude readout above it (y = 16..90) by the same 8 px gap the
## right-hand panels keep between themselves.
@export var panel_margin: Vector2i = Vector2i(20, 98):
	set(value):
		panel_margin = value
		_apply_layout()

## Width, and a floor on the height: the panel is drawn at least as tall as
## its content measures (_measure_full_height), whatever this says.
@export var panel_size: Vector2i = Vector2i(402, 160):
	set(value):
		panel_size = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_layout()

## Height kept clear along the bottom edge: the landing offer's box, whose
## top sits 110 px above it (AutoLandingHud: bottom_margin 64, a 44 px line and
## a 2 px border), plus an 8 px gap. The control hint is lower, inside it.
@export_range(0, 600, 1) var reserved_bottom_px: int = 118:
	set(value):
		reserved_bottom_px = value
		_apply_layout()

## Width kept clear on the right for the right-hand column - the FPV feed and
## the detection history, 484 wide at a 20 px margin - plus an 8 px gap.
@export_range(0, 2000, 1) var reserved_right_px: int = 512:
	set(value):
		reserved_right_px = value
		_apply_layout()

@export var background_color: Color = Color(0.05, 0.06, 0.08, 0.72)
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.5)
@export var text_color: Color = Color(0.878431, 0.898039, 0.921569, 1.0)
## The empty-state line ("Tarama için L"). 80% of the text colour: measured in
## a real window against the panel's rendered background over the sky that
## is 5.19:1, and 4.61:1 against a pure white sky - both above the 4.5:1 small
## text needs. The 55% inherited from the history panel's pattern measured
## 3.36:1. The measured colours are in docs/design/DESIGN.md, not here: raw
## colour values belong to the design document and the export defaults only.
@export var empty_color: Color = Color(0.878431, 0.898039, 0.921569, 0.80)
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
var _column: VBoxContainer = null
var _full_height: float = 0.0

## Inner padding between the panel's edge and its column of text.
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


## The lines the panel is showing, top row first. Read by the gate so the text
## can be checked without scraping Labels.
func get_visible_lines() -> Array[String]:
	var lines: Array[String] = []
	if not is_instance_valid(_overlay):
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
	# Hidden rather than drawn over the rest of the HUD when there is no room,
	# the same way the right-hand panels hide.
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


## The height the panel is drawn at: tall enough for every row it can show.
func _panel_height() -> float:
	return maxf(float(panel_size.y), _full_height)


## The column's height with the title and every row showing, plus padding.
## Measured by filling the rows for a moment, so it follows the fonts actually
## in use rather than a figure that matched them once.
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


## Redraws from the overlay. Rows already allocated are reused; only their text
## and visibility change, so nothing is created or freed per scan.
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
