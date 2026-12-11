class_name FpvCameraRig
extends Node3D
## Onboard FPV camera and a small in-memory ring of PNG frames. The camera has
## its own SubViewport sharing the main world; its pose is copied over every
## frame. Headless runs can't read the feed back, so capture returns empty.

## Feed size in pixels, and the size of every captured PNG.
@export var fpv_resolution: Vector2i = Vector2i(320, 180):
	set(value):
		fpv_resolution = Vector2i(
			clampi(value.x, MIN_FEED_SIDE, MAX_FEED_SIDE),
			clampi(value.y, MIN_FEED_SIDE, MAX_FEED_SIDE),
		)
		# Captures before the viewport redraws at the new size would be blank.
		_frames_until_feed_is_drawn = FRAMES_AFTER_RESIZE
		_apply_viewport_settings()

@export_range(30.0, 130.0, 1.0) var fpv_fov: float = 95.0:
	set(value):
		fpv_fov = value
		_apply_camera_settings()

## Negative looks down. The arrow keys change it in flight.
@export_range(-89.0, 30.0, 0.5) var fpv_pitch_degrees: float = -12.0:
	set(value):
		# Keep in sync with the export range above by hand.
		fpv_pitch_degrees = clampf(value, MIN_PITCH_DEGREES, MAX_PITCH_DEGREES)

## Degrees per second while an arrow key is held.
@export_range(5.0, 180.0, 1.0) var pitch_adjust_speed_degrees: float = 40.0

## Off during an automatic landing: the target estimate is cast from this
## camera. Change it through set_pitch_input_enabled().
var _pitch_input_enabled: bool = true

## Turns off the PNG buffer only; the feed keeps rendering.
@export var capture_enabled: bool = true

## Clamped to 2-5 frames per second.
@export_range(2.0, 5.0, 0.5) var captures_per_second: float = 4.0

@export_range(1, 64, 1) var buffer_frame_count: int = 8:
	set(value):
		buffer_frame_count = clampi(value, MIN_BUFFER_FRAMES, MAX_BUFFER_FRAMES)
		_trim_buffer()

const MIN_CAPTURES_PER_SECOND: float = 2.0
const MAX_CAPTURES_PER_SECOND: float = 5.0
const MIN_BUFFER_FRAMES: int = 1
const MAX_BUFFER_FRAMES: int = 64
const MIN_FEED_SIDE: int = 16
const MAX_FEED_SIDE: int = 1920
## One degree short of straight down, so the view never lines up with the up
## axis.
const MIN_PITCH_DEGREES: float = -89.0
const MAX_PITCH_DEGREES: float = 30.0
const FRAMES_AFTER_RESIZE: int = 2

## Found out by trying a readback: no engine flag tells you, and the rendering
## device is null on the Compatibility backend even though readback works.
enum FeedCapability { UNKNOWN, AVAILABLE, UNAVAILABLE }

@onready var _viewport: SubViewport = $FpvViewport
@onready var _camera: Camera3D = $FpvViewport/FpvCamera

var _frames: Array[PackedByteArray] = []
var _seconds_since_capture: float = 0.0
var _capture_count: int = 0
var _skipped_capture_count: int = 0
var _capability: FeedCapability = FeedCapability.UNKNOWN
var _encode_mutex: Mutex = Mutex.new()
var _encoded_queue: Array[PackedByteArray] = []
var _encode_task_id: int = -1
var _warned_about_missing_feed: bool = false
var _frames_until_feed_is_drawn: int = FRAMES_AFTER_RESIZE


func _ready() -> void:
	_apply_viewport_settings()
	_apply_camera_settings()
	_sync_camera_pose()


func _process(delta: float) -> void:
	_apply_pitch_input(delta)
	_sync_camera_pose()
	_drain_encoded_frames()
	if _frames_until_feed_is_drawn > 0:
		_frames_until_feed_is_drawn -= 1
	if not capture_enabled:
		return
	# Stop the cadence once readback is known not to work. capture_now() still
	# retries.
	if _capability == FeedCapability.UNAVAILABLE:
		return
	_seconds_since_capture += delta
	if _seconds_since_capture < get_capture_interval():
		return
	# Reset instead of subtracting, so a long hitch doesn't cause a burst.
	_seconds_since_capture = 0.0
	_capture_in_background()


## Up/Down arrows tilt the camera. Runs even when capture is off.
func _apply_pitch_input(delta: float) -> void:
	if not _pitch_input_enabled:
		return
	var direction := Input.get_axis("fpv_pitch_down", "fpv_pitch_up")
	if is_zero_approx(direction):
		return
	fpv_pitch_degrees += direction * pitch_adjust_speed_degrees * delta


func set_pitch_input_enabled(enabled: bool) -> void:
	_pitch_input_enabled = enabled


func is_pitch_input_enabled() -> bool:
	return _pitch_input_enabled


func get_effective_captures_per_second() -> float:
	return clampf(captures_per_second, MIN_CAPTURES_PER_SECOND, MAX_CAPTURES_PER_SECOND)


func get_capture_interval() -> float:
	return 1.0 / get_effective_captures_per_second()


## Captures the current feed as PNG and stores it. Returns an empty buffer when
## there is no image (headless); empty results are never stored.
func capture_now() -> PackedByteArray:
	# A background frame from earlier must land first to keep the ring in order.
	_flush_pending_encode()
	var image := _grab_feed_image()
	if image == null or image.is_empty():
		_skipped_capture_count += 1
		_warn_once_about_missing_feed()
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


## Readback has to happen on the main thread, but the PNG encode takes several
## milliseconds, so the cadence encodes on a worker and collects the bytes
## later. capture_now() stays synchronous.
func _capture_in_background() -> void:
	if _encode_task_id != -1 and not WorkerThreadPool.is_task_completed(_encode_task_id):
		# Previous encode still running: skip this tick.
		_skipped_capture_count += 1
		return
	var image := _grab_feed_image()
	if image == null or image.is_empty():
		_skipped_capture_count += 1
		_warn_once_about_missing_feed()
		return
	_encode_task_id = WorkerThreadPool.add_task(_encode_on_worker.bind(image))


func _flush_pending_encode() -> void:
	if _encode_task_id != -1:
		WorkerThreadPool.wait_for_task_completion(_encode_task_id)
		_encode_task_id = -1
	_drain_encoded_frames()


func _encode_on_worker(image: Image) -> void:
	var buffer := image.save_png_to_buffer()
	_encode_mutex.lock()
	_encoded_queue.append(buffer)
	_encode_mutex.unlock()


func _drain_encoded_frames() -> void:
	# Wait on finished tasks: WorkerThreadPool keeps the task (and its Image)
	# alive until then.
	if _encode_task_id != -1 and WorkerThreadPool.is_task_completed(_encode_task_id):
		WorkerThreadPool.wait_for_task_completion(_encode_task_id)
		_encode_task_id = -1
	_encode_mutex.lock()
	var pending := _encoded_queue.duplicate()
	_encoded_queue.clear()
	_encode_mutex.unlock()
	if pending.is_empty():
		return
	for buffer in pending:
		if buffer.is_empty():
			_skipped_capture_count += 1
			continue
		_frames.append(buffer)
		_capture_count += 1
	_trim_buffer()


func _warn_once_about_missing_feed() -> void:
	if _warned_about_missing_feed:
		return
	_warned_about_missing_feed = true
	push_warning(
		"FpvCameraRig: the FPV viewport produced no image, so the capture was skipped "
		+ "and the automatic cadence is paused. This is expected without a rendering "
		+ "device. Reported once per rig."
	)


func get_latest_frame() -> PackedByteArray:
	if _frames.is_empty():
		return PackedByteArray()
	return _frames[_frames.size() - 1].duplicate()


func get_buffered_frame_count() -> int:
	return _frames.size()


## Oldest first. Out of range returns an empty buffer.
func get_buffered_frame(index: int) -> PackedByteArray:
	if index < 0 or index >= _frames.size():
		return PackedByteArray()
	return _frames[index].duplicate()


func get_buffered_byte_count() -> int:
	var total := 0
	for frame in _frames:
		total += frame.size()
	return total


func clear_buffer() -> void:
	_frames.clear()


func get_capture_count() -> int:
	return _capture_count


func get_skipped_capture_count() -> int:
	return _skipped_capture_count


func get_feed_texture() -> Texture2D:
	if _viewport == null:
		return null
	return _viewport.get_texture()


func is_encode_in_flight() -> bool:
	return _encode_task_id != -1 and not WorkerThreadPool.is_task_completed(_encode_task_id)


func get_feed_capability() -> FeedCapability:
	return _capability


func feed_is_capturable() -> bool:
	return _capability == FeedCapability.AVAILABLE


func _exit_tree() -> void:
	# Don't leave a task (and its Image) behind.
	_flush_pending_encode()


func _apply_viewport_settings() -> void:
	if _viewport == null:
		return
	_viewport.size = fpv_resolution
	# Otherwise the feed freezes on its first frame.
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.own_world_3d = false


func _apply_camera_settings() -> void:
	if _camera == null:
		return
	_camera.fov = fpv_fov


## Camera pose in world space (looking down -Z). The LiDAR scans from this too,
## so the two always agree on what the camera sees.
func get_view_transform() -> Transform3D:
	var pose := global_transform.orthonormalized()
	pose.basis = pose.basis * Basis(Vector3.RIGHT, deg_to_rad(fpv_pitch_degrees))
	return pose


func _sync_camera_pose() -> void:
	if _camera == null:
		return
	_camera.global_transform = get_view_transform()


func _grab_feed_image() -> Image:
	if _viewport == null:
		return null
	if _frames_until_feed_is_drawn > 0:
		return null
	# Asking a headless server logs an error every time, so don't.
	if DisplayServer.get_name() == "headless":
		_capability = FeedCapability.UNAVAILABLE
		return null
	var texture := _viewport.get_texture()
	if texture == null:
		_capability = FeedCapability.UNAVAILABLE
		return null
	var image := texture.get_image()
	if image == null or image.is_empty():
		_capability = FeedCapability.UNAVAILABLE
		return null
	if image.get_size() != _viewport.size:
		# Still the pre-resize texture.
		return null
	_capability = FeedCapability.AVAILABLE
	return image


func _trim_buffer() -> void:
	while _frames.size() > buffer_frame_count:
		_frames.remove_at(0)
