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
		fpv_resolution = Vector2i(
			clampi(value.x, MIN_FEED_SIDE, MAX_FEED_SIDE),
			clampi(value.y, MIN_FEED_SIDE, MAX_FEED_SIDE),
		)
		# The viewport needs a drawn frame at the new size before its texture
		# means anything; capturing before then yields a blank image.
		_frames_until_feed_is_drawn = FRAMES_AFTER_RESIZE
		_apply_viewport_settings()

## Field of view of the onboard camera in degrees. Wider than the chase camera
## because that is how an FPV lens reads.
@export_range(30.0, 130.0, 1.0) var fpv_fov: float = 95.0:
	set(value):
		fpv_fov = value
		_apply_camera_settings()

## Downward tilt of the onboard camera relative to the drone, in degrees.
## Negative points the lens down, which is where a real drone camera looks.
## Adjustable in flight with the Up/Down arrow keys; the clamp here is what
## actually bounds the runtime adjustment, not just the editor slider.
@export_range(-89.0, 30.0, 0.5) var fpv_pitch_degrees: float = -12.0:
	set(value):
		# MIN/MAX_PITCH_DEGREES below are the actual runtime bound; kept in sync
		# with the range above by hand, since export_range needs a literal.
		fpv_pitch_degrees = clampf(value, MIN_PITCH_DEGREES, MAX_PITCH_DEGREES)

## How fast the Up/Down arrow keys move fpv_pitch_degrees, in degrees per
## second. Held rather than stepped, so the player can sweep smoothly from
## level to straight down.
@export_range(5.0, 180.0, 1.0) var pitch_adjust_speed_degrees: float = 40.0

## Whether the arrow keys may aim the camera. Cleared while an automatic
## landing is running, because this camera is what the landing's target
## estimate is measured from: sweeping it mid-approach drags the target across
## the ground or pushes the pad out of frame entirely. Set through
## set_pitch_input_enabled() so there is one place that owns the lock.
var _pitch_input_enabled: bool = true

## When false the rig stops capturing entirely. The feed still renders, so the
## panel keeps working; only the PNG buffer goes idle.
@export var capture_enabled: bool = true

## Automatic capture rate. Values outside the supported band are clamped, so
## the cadence can never run faster than five frames per second.
@export_range(2.0, 5.0, 0.5) var captures_per_second: float = 4.0

## How many encoded frames the ring holds. The oldest frame is dropped first.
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
## Kept a degree short of the poles rather than -90/90: a single-axis rotation
## has no gimbal lock there, but floating point drift right at the pole is an
## easy way to end up with a camera basis that is not quite orthonormal.
const MIN_PITCH_DEGREES: float = -89.0
const MAX_PITCH_DEGREES: float = 30.0
## Frames to let the viewport redraw after a resize before its texture is read.
const FRAMES_AFTER_RESIZE: int = 2

## Whether this engine can actually hand back a feed image. Probed by trying,
## because no engine flag answers it: the rendering device is null on the
## Compatibility backend even though readback works there.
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
	# Once a probe has shown this engine cannot hand back an image, the cadence
	# stops rather than failing several times a second for the rest of the run.
	# An explicit capture_now() still retries and clears the latch on success.
	if _capability == FeedCapability.UNAVAILABLE:
		return
	_seconds_since_capture += delta
	if _seconds_since_capture < get_capture_interval():
		return
	# Reset rather than subtract: after a long frame hitch this drops the missed
	# captures instead of firing a burst that would exceed the declared rate.
	_seconds_since_capture = 0.0
	_capture_in_background()


## Reads the Up/Down arrow keys and sweeps fpv_pitch_degrees while either is
## held. Up looks up (less downward tilt), Down looks down (more downward
## tilt) - Down is what gets a helipad directly below the drone into frame.
## Runs every frame, including headless and while capture is disabled, so the
## angle is always live; only the capture itself is gated on capture_enabled.
func _apply_pitch_input(delta: float) -> void:
	if not _pitch_input_enabled:
		return
	var direction := Input.get_axis("fpv_pitch_down", "fpv_pitch_up")
	if is_zero_approx(direction):
		return
	fpv_pitch_degrees += direction * pitch_adjust_speed_degrees * delta


## Allows or forbids the player aiming this camera with the arrow keys.
func set_pitch_input_enabled(enabled: bool) -> void:
	_pitch_input_enabled = enabled


## Whether the arrow keys currently aim this camera.
func is_pitch_input_enabled() -> bool:
	return _pitch_input_enabled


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
	# A cadence frame read back on an earlier frame may still be encoding. It is
	# older than this one, so it has to land first or the ring stops being in
	# capture order.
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


## Automatic-cadence capture. The readback has to happen on the main thread, but
## the PNG encode does not, and encoding a 320x180 frame costs several
## milliseconds - enough to push a 60 Hz frame over its budget. So the cadence
## hands the image to a worker and collects the bytes on a later frame, while
## capture_now() stays synchronous because its caller asked for bytes now.
func _capture_in_background() -> void:
	if _encode_task_id != -1 and not WorkerThreadPool.is_task_completed(_encode_task_id):
		# The previous encode is still running; skip this tick rather than
		# queueing work faster than it drains.
		_skipped_capture_count += 1
		return
	var image := _grab_feed_image()
	if image == null or image.is_empty():
		_skipped_capture_count += 1
		_warn_once_about_missing_feed()
		return
	_encode_task_id = WorkerThreadPool.add_task(_encode_on_worker.bind(image))


## Waits out any encode still in flight and folds its result into the ring, so
## the caller can append after it without reordering the buffer.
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
	# Reap the finished task first. WorkerThreadPool holds the task record - and
	# with it the Callable and the Image bound into it - until the task is
	# waited on, so skipping this retains every captured frame's raw pixels for
	# the life of the run.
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


## The most recently captured frame, or an empty buffer when nothing has been
## captured yet. The caller receives a copy: writing into it cannot corrupt the
## stored frame.
func get_latest_frame() -> PackedByteArray:
	if _frames.is_empty():
		return PackedByteArray()
	return _frames[_frames.size() - 1].duplicate()


## How many encoded frames the ring currently holds.
func get_buffered_frame_count() -> int:
	return _frames.size()


## One buffered frame by index, oldest first, as a copy. An out-of-range index
## returns an empty buffer rather than failing, so callers can probe the ring
## safely.
func get_buffered_frame(index: int) -> PackedByteArray:
	if index < 0 or index >= _frames.size():
		return PackedByteArray()
	return _frames[index].duplicate()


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


## True while a cadence frame is still being encoded on a worker. Exposed so a
## caller - or a test that depends on the race existing - can tell rather than
## assume.
func is_encode_in_flight() -> bool:
	return _encode_task_id != -1 and not WorkerThreadPool.is_task_completed(_encode_task_id)


## What the last capture attempt learned about this engine's ability to hand
## back a feed image. UNKNOWN until something has tried.
func get_feed_capability() -> FeedCapability:
	return _capability


## True once a capture attempt has actually produced an image.
func feed_is_capturable() -> bool:
	return _capability == FeedCapability.AVAILABLE


func _exit_tree() -> void:
	# Leaving the tree with a task in flight would strand its record and the
	# image bound into it.
	_flush_pending_encode()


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


## Where the onboard camera is and where it looks, in world space: this node's
## pose with the exported tilt applied. Camera space looks down -Z.
##
## This is the one place the formula lives. The camera is posed from it, and
## the LiDAR scans from it, so the two cannot disagree about what "the camera's
## view" means.
func get_view_transform() -> Transform3D:
	var pose := global_transform.orthonormalized()
	pose.basis = pose.basis * Basis(Vector3.RIGHT, deg_to_rad(fpv_pitch_degrees))
	return pose


## Copies the view pose onto the onboard camera. The camera cannot inherit it:
## its parent is a SubViewport, not a Node3D.
func _sync_camera_pose() -> void:
	if _camera == null:
		return
	_camera.global_transform = get_view_transform()


## Attempts the readback and records what it learned. Returns null when the
## engine cannot produce an image, which is the headless case, and when the
## viewport has not yet redrawn at a freshly changed size.
func _grab_feed_image() -> Image:
	if _viewport == null:
		return null
	if _frames_until_feed_is_drawn > 0:
		return null
	# A headless display server cannot hand back an image, and asking anyway
	# makes the engine log an error with a backtrace on every attempt. This is a
	# negative test only: a real display server is not a promise that readback
	# works, so the attempt below still decides capability.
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
		# The texture is still the pre-resize one; treat it as not ready rather
		# than storing a frame that does not match the configured resolution.
		return null
	_capability = FeedCapability.AVAILABLE
	return image


func _trim_buffer() -> void:
	while _frames.size() > buffer_frame_count:
		_frames.remove_at(0)
