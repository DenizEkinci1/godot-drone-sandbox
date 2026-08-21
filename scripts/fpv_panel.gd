class_name FpvPanel
extends Control
##
## On-screen panel showing the drone's onboard feed.
##
## The panel only draws. It finds the rig through the "fpv_rig" group, asks it
## for the feed texture and lays itself out in the top-right corner clear of the
## speed readout and the control hint. Nothing here captures, encodes or decides
## anything about the feed; that all belongs to the rig.
##
## Every value below is an @export and is applied live, so the layout and the
## effect can be retuned from the inspector without touching this file.

## Size of the feed area in pixels, excluding the border.
@export var panel_size: Vector2i = Vector2i(320, 180):
	set(value):
		panel_size = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_layout()

## Distance from the top-right corner of the screen, in pixels.
@export var panel_margin: Vector2i = Vector2i(20, 16):
	set(value):
		panel_margin = value
		_apply_layout()

## Thickness of the frame drawn around the feed, in pixels.
## Width kept clear on the left for the rest of the HUD. When the window is too
## narrow to host the panel without crossing into it, the panel hides itself
## rather than covering the speed readout.
@export_range(0, 2000, 1) var reserved_left_px: int = 340:
	set(value):
		reserved_left_px = value
		_apply_layout()

@export_range(0.0, 16.0, 0.5) var border_width: float = 2.0:
	set(value):
		border_width = value
		_apply_layout()

## Colour of that frame.
@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.85):
	set(value):
		border_color = value
		_apply_layout()

## Turns the scanline and noise treatment on or off. The feed itself is
## unaffected either way.
@export var effect_enabled: bool = true:
	set(value):
		effect_enabled = value
		_apply_effect()

@export_range(0.0, 1.0, 0.01) var scanline_strength: float = 0.14:
	set(value):
		scanline_strength = value
		_apply_effect()

@export_range(1.0, 1000.0, 1.0) var scanline_density: float = 90.0:
	set(value):
		scanline_density = value
		_apply_effect()

@export_range(0.0, 1.0, 0.01) var noise_strength: float = 0.05:
	set(value):
		noise_strength = value
		_apply_effect()

@onready var _border: ColorRect = $Border
@onready var _feed: TextureRect = $Border/Feed

var _rig: Node = null
var _warned_about_missing_rig: bool = false
var _warned_about_size_mismatch: bool = false


func _ready() -> void:
	_resolve_rig()
	get_viewport().size_changed.connect(_apply_layout)
	_apply_layout()
	_apply_effect()
	_attach_feed()


func _process(_delta: float) -> void:
	# The rig builds its viewport texture when it enters the tree, and may enter
	# after this panel is ready, so the group is re-queried rather than latched
	# at _ready. Polling stops as soon as there is something to draw.
	if _feed == null or _feed.texture != null:
		set_process(false)
		return
	if _rig == null:
		_resolve_rig()
	_attach_feed()
	if _feed.texture != null:
		set_process(false)


func _resolve_rig() -> void:
	_rig = get_tree().get_first_node_in_group("fpv_rig")
	if _rig == null:
		if not _warned_about_missing_rig:
			_warned_about_missing_rig = true
			push_warning("FpvPanel found no node in the \"fpv_rig\" group yet; the panel stays blank until one appears.")
		return
	# Two independent exports describe one picture. They are allowed to differ,
	# but silently scaling the feed is the kind of thing nobody notices.
	var feed_size: Vector2i = _rig.get("fpv_resolution")
	if feed_size != panel_size and not _warned_about_size_mismatch:
		_warned_about_size_mismatch = true
		push_warning(
			"FpvPanel draws a %s panel from a %s feed; the image is scaled. "
			% [panel_size, feed_size]
			+ "Set FpvPanel.panel_size and FpvCameraRig.fpv_resolution to the same value to avoid it."
		)


## The texture currently drawn, or null when the feed has not been attached.
## Exposed so the engine-driven probe can assert what is on screen.
func get_feed_texture() -> Texture2D:
	if _feed == null:
		return null
	return _feed.texture


## Screen rectangle the panel occupies, border included.
func get_panel_rect() -> Rect2:
	if _border == null:
		return Rect2()
	return Rect2(_border.global_position, _border.size)


func _attach_feed() -> void:
	if _rig == null or _feed == null:
		return
	var texture: Texture2D = _rig.call("get_feed_texture")
	if texture != null:
		_feed.texture = texture


func _apply_layout() -> void:
	if _border == null or _feed == null:
		return
	var border := Vector2(border_width, border_width)
	var outer := Vector2(panel_size) + border * 2.0

	# Anchor both horizontal edges to the right of the screen and place the
	# panel with offsets. Control.position is measured from the parent's origin,
	# not from the anchor, so assigning it here would put the panel off-screen
	# to the left of a right-anchored control.
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 0.0
	# Never let the panel leave the screen, and never let it cross into the
	# space reserved for the rest of the HUD.
	var screen := get_viewport_rect().size
	var available := screen.x - float(reserved_left_px) - float(panel_margin.x)
	var fits := outer.x <= available and outer.y + float(panel_margin.y) <= screen.y
	visible = fits
	if not fits:
		return
	offset_left = -(outer.x + float(panel_margin.x))
	offset_right = -float(panel_margin.x)
	offset_top = float(panel_margin.y)
	offset_bottom = float(panel_margin.y) + outer.y

	_border.anchor_left = 0.0
	_border.anchor_top = 0.0
	_border.anchor_right = 0.0
	_border.anchor_bottom = 0.0
	_border.offset_left = 0.0
	_border.offset_top = 0.0
	_border.offset_right = outer.x
	_border.offset_bottom = outer.y
	_border.color = border_color

	_feed.offset_left = border.x
	_feed.offset_top = border.y
	_feed.offset_right = border.x + float(panel_size.x)
	_feed.offset_bottom = border.y + float(panel_size.y)


func _apply_effect() -> void:
	if _feed == null:
		return
	var material := _feed.material as ShaderMaterial
	if material == null:
		return
	# Zeroing the uniforms is how the effect switches off: the shader stays
	# bound, so there is no second code path to keep in step.
	material.set_shader_parameter(
		"scanline_strength", scanline_strength if effect_enabled else 0.0
	)
	material.set_shader_parameter("scanline_density", scanline_density)
	material.set_shader_parameter(
		"noise_strength", noise_strength if effect_enabled else 0.0
	)
