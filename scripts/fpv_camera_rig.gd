class_name FpvCameraRig
extends Node3D
##
## Onboard FPV camera and frame capture buffer.
##
## The rig owns a SubViewport with its own Camera3D. That viewport shares the
## main World3D, so the camera sees the same scene the chase camera does, but it
## draws into its own texture instead of the screen. The panel in the HUD reads
## that texture; nothing here ever touches the root viewport's camera.
##
## Two details are easy to get wrong and are handled deliberately:
##
##   * A Camera3D inside a SubViewport has no Node3D ancestor, so it does not
##     inherit this node's transform. The pose is copied across every frame in
##     _process, which runs after _physics_process has settled the pivot lean.
##   * Reading a viewport texture is a GPU-to-CPU transfer that only works when
##     a rendering device exists. Headless has none: get_image() returns null
##     and awaiting a drawn frame would block forever. Capture therefore never
##     awaits anything and returns an empty buffer instead.
##
## Captured frames stay in memory in a fixed-size ring. Nothing is written to
## disk and nothing is transmitted; that is a later phase.

## Resolution of the onboard feed, in pixels. Also the size of every captured
## PNG, since the capture reads this viewport directly.
@export var fpv_resolution: Vector2i = Vector2i(320, 180):
	set(value):
		fpv_resolution = Vector2i(maxi(1, value.x), maxi(1, value.y))
		_apply_viewport_settings()

## Field of view of the onboard camera in degrees. Wider than the chase camera
## because that is how an FPV lens reads.
@export_range(30.0, 130.0, 1.0) var fpv_fov: float = 95.0:
	set(value):
		fpv_fov = value
		_apply_camera_settings()

## Downward tilt of the onboard camera relative to the drone, in degrees.
## Negative points the lens down, which is where a real drone camera looks.
@export_range(-60.0, 30.0, 0.5) var fpv_pitch_degrees: float = -12.0

## When false the rig stops capturing entirely. The feed still renders, so the
## panel keeps working; only the PNG buffer goes idle.
@export var capture_enabled: bool = true

## Automatic capture rate. Values outside the supported band are clamped, so
## the cadence can never run faster than five frames per second.
@export_range(2.0, 5.0, 0.5) var captures_per_second: float = 4.0

## How many encoded frames the ring holds. The oldest frame is dropped first.
@export_range(1, 64, 1) var buffer_frame_count: int = 8:
	set(value):
		buffer_frame_count = maxi(1, value)
		_trim_buffer()

const MIN_CAPTURES_PER_SECOND: float = 2.0
const MAX_CAPTURES_PER_SECOND: float = 5.0

@onready var _viewport: SubViewport = $FpvViewport
@onready var _camera: Camera3D = $FpvViewport/FpvCamera

var _frames: Array[PackedByteArray] = []
var _seconds_since_capture: float = 0.0
var _capture_count: int = 0
var _skipped_capture_count: int = 0


func _ready() -> void:
	_apply_viewport_settings()
	_apply_camera_settings()
	_sync_camera_pose()


func _process(delta: float) -> void:
	_sync_camera_pose()
	if not capture_enabled:
		return
	_seconds_since_capture += delta
	if _seconds_since_capture < get_capture_interval():
		return
	# Reset rather than subtract: after a long frame hitch this drops the missed
	# captures instead of firing a burst that would exceed the declared rate.
	_seconds_since_capture = 0.0
	capture_now()


## Effective capture rate after clamping, in frames per second.
func get_effective_captures_per_second() -> float:
	return clampf(captures_per_second, MIN_CAPTURES_PER_SECOND, MAX_CAPTURES_PER_SECOND)


## Seconds between two automatic captures at the effective rate.
func get_capture_interval() -> float:
	return 1.0 / get_effective_captures_per_second()


## Encodes the current feed to PNG and stores it in the ring buffer.
##
## Returns the encoded bytes, or an empty buffer when no image can be produced,
## which is the case whenever there is no rendering device. An empty result is
## never stored, so the buffer only ever holds real frames.
func capture_now() -> PackedByteArray:
	var image := _grab_feed_image()
	if image == null or image.is_empty():
		_skipped_capture_count += 1
		push_warning(
			"FpvCameraRig: the FPV viewport produced no image, so the capture was skipped. "
			+ "This is expected without a rendering device."
		)
		return PackedByteArray()
	var buffer := image.save_png_to_buffer()
	if buffer.is_empty():
		_skipped_capture_count += 1
		push_warning("FpvCameraRig: PNG encoding produced no bytes, so the capture was skipped.")
		return PackedByteArray()
	_frames.append(buffer)
	_capture_count += 1
	_trim_buffer()
	return buffer


## The most recently captured frame, or an empty buffer when nothing has been
## captured yet.
func get_latest_frame() -> PackedByteArray:
	if _frames.is_empty():
		return PackedByteArray()
	return _frames[_frames.size() - 1]


## How many encoded frames the ring currently holds.
func get_buffered_frame_count() -> int:
	return _frames.size()


## One buffered frame by index, oldest first. An out-of-range index returns an
## empty buffer rather than failing, so callers can probe the ring safely.
func get_buffered_frame(index: int) -> PackedByteArray:
	if index < 0 or index >= _frames.size():
		return PackedByteArray()
	return _frames[index]


## Total bytes currently held by the ring buffer.
func get_buffered_byte_count() -> int:
	var total := 0
	for frame in _frames:
		total += frame.size()
	return total


## Drops every buffered frame.
func clear_buffer() -> void:
	_frames.clear()


## Captures that produced a frame, and captures that could not, since startup.
func get_capture_count() -> int:
	return _capture_count


func get_skipped_capture_count() -> int:
	return _skipped_capture_count


## The texture the HUD panel draws. Exposed as a method so the panel does not
## need a scene path into the drone.
func get_feed_texture() -> Texture2D:
	if _viewport == null:
		return null
	return _viewport.get_texture()


## True when the engine can actually produce an image for this feed.
func has_rendering_device() -> bool:
	return RenderingServer.get_rendering_device() != null


func _apply_viewport_settings() -> void:
	if _viewport == null:
		return
	_viewport.size = fpv_resolution
	# The feed must be live every frame, otherwise the panel freezes on the
	# first drawn frame and the capture keeps re-encoding the same image.
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	# Sharing the main world is the whole point: the onboard camera must see the
	# same helipad, blocks and trees the chase camera sees.
	_viewport.own_world_3d = false


func _apply_camera_settings() -> void:
	if _camera == null:
		return
	_camera.fov = fpv_fov


## Copies this node's pose onto the onboard camera, applying the exported tilt.
## The camera cannot inherit it: its parent is a SubViewport, not a Node3D.
func _sync_camera_pose() -> void:
	if _camera == null:
		return
	var pose := global_transform.orthonormalized()
	pose.basis = pose.basis * Basis(Vector3.RIGHT, deg_to_rad(fpv_pitch_degrees))
	_camera.global_transform = pose


func _grab_feed_image() -> Image:
	if _viewport == null or not has_rendering_device():
		return null
	var texture := _viewport.get_texture()
	if texture == null:
		return null
	return texture.get_image()


func _trim_buffer() -> void:
	while _frames.size() > buffer_frame_count:
		_frames.remove_at(0)
