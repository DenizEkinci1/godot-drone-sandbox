class_name FpvPanel
extends Control
## Shows the onboard FPV feed in the top-right corner, with a light scanline
## effect and signal-loss noise driven by FpvSignalLink. It finds the camera
## through the "fpv_rig" group. Hides when the window is too small.

## Feed area in pixels, without the border.
@export var panel_size: Vector2i = Vector2i(480, 270):
	set(value):
		panel_size = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_layout()

## From the top-right corner.
@export var panel_margin: Vector2i = Vector2i(20, 16):
	set(value):
		panel_margin = value
		_apply_layout()

## Width kept free on the left for the rest of the HUD.
@export_range(0, 2000, 1) var reserved_left_px: int = 340:
	set(value):
		reserved_left_px = value
		_apply_layout()

@export_range(0.0, 16.0, 0.5) var border_width: float = 2.0:
	set(value):
		border_width = value
		_apply_layout()

@export var border_color: Color = Color(0.878431, 0.898039, 0.921569, 0.85):
	set(value):
		border_color = value
		_apply_layout()

## Scanlines and noise only; the feed itself is unaffected.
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

## Optional. Without a link the feed is always drawn at full quality.
@export var signal_link_path: NodePath

## How the feed looks at zero signal. Scaled by the loss in the shader.
@export_range(0.0, 1.0, 0.01) var loss_noise_strength: float = 0.55:
	set(value):
		loss_noise_strength = value
		_apply_effect()

@export_range(0.0, 0.5, 0.005) var loss_tear_strength: float = 0.06:
	set(value):
		loss_tear_strength = value
		_apply_effect()

@export_range(0.0, 10.0, 0.1) var loss_tear_speed: float = 1.7:
	set(value):
		loss_tear_speed = value
		_apply_effect()

@export_range(0.001, 1.0, 0.001) var loss_tear_width: float = 0.09:
	set(value):
		loss_tear_width = value
		_apply_effect()

@export_range(0.0, 1.0, 0.01) var loss_desaturation: float = 0.8:
	set(value):
		loss_desaturation = value
		_apply_effect()

@export_range(0.0, 1.0, 0.01) var loss_dim: float = 0.25:
	set(value):
		loss_dim = value
		_apply_effect()

@onready var _border: ColorRect = $Border
@onready var _feed: TextureRect = $Border/Feed

var _rig: Node = null
var _link: Node = null
var _signal_quality: float = 1.0
var _warned_about_missing_rig: bool = false
var _warned_about_size_mismatch: bool = false


func _ready() -> void:
	_resolve_rig()
	_resolve_link()
	get_viewport().size_changed.connect(_apply_layout)
	_apply_layout()
	_apply_effect()
	_attach_feed()


func _process(_delta: float) -> void:
	# The rig may enter the tree after this panel, so keep looking until it
	# does.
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
	# The feed resolution is a setting and the panel keeps its size, so these
	# can differ. The texture is scaled to fit; log it once anyway.
	var feed_size: Vector2i = _rig.get("fpv_resolution")
	if feed_size != panel_size and not _warned_about_size_mismatch:
		_warned_about_size_mismatch = true
		print(
			"FpvPanel draws a %s panel from a %s feed; the image is scaled to fit. "
			% [panel_size, feed_size]
			+ "This is expected whenever the feed resolution is not the panel size."
		)


func _resolve_link() -> void:
	if signal_link_path == NodePath():
		return
	var candidate := get_node_or_null(signal_link_path)
	if candidate == null or not candidate.has_method("get_link_quality"):
		push_warning(
			"FpvPanel cannot use signal_link_path \"%s\" " % signal_link_path
			+ "(missing, or not an FpvSignalLink); the feed stays at full signal quality."
		)
		return
	_link = candidate
	_link.connect("link_quality_changed", _on_link_quality_changed)
	_signal_quality = _link.call("get_link_quality")


func _on_link_quality_changed(quality: float) -> void:
	_signal_quality = quality
	_apply_effect()


func get_signal_quality() -> float:
	return _signal_quality


func get_feed_texture() -> Texture2D:
	if _feed == null:
		return null
	return _feed.texture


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

	# Right-anchored and placed with offsets. position would be measured from
	# the parent origin and put the panel off-screen.
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.0
	anchor_bottom = 0.0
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
	# Switching off means zeroing the uniforms; the shader stays bound.
	material.set_shader_parameter(
		"scanline_strength", scanline_strength if effect_enabled else 0.0
	)
	material.set_shader_parameter("scanline_density", scanline_density)
	material.set_shader_parameter(
		"noise_strength", noise_strength if effect_enabled else 0.0
	)
	# effect_enabled doesn't hide signal loss: detection reads the same link, so
	# the feed must never look fine while detection is down.
	material.set_shader_parameter("signal_quality", _signal_quality)
	material.set_shader_parameter("loss_noise_strength", loss_noise_strength)
	material.set_shader_parameter("loss_tear_strength", loss_tear_strength)
	material.set_shader_parameter("loss_tear_speed", loss_tear_speed)
	material.set_shader_parameter("loss_tear_width", loss_tear_width)
	material.set_shader_parameter("loss_desaturation", loss_desaturation)
	material.set_shader_parameter("loss_dim", loss_dim)
