class_name LandingTargetEstimator
extends Node
##
## Turns a detected box into a world position, and is the only place that
## answers where the pad is.
##
## The method is a raycast, chosen by measurement rather than argument. A ray
## is projected from the FPV camera through the centre of the detected box and
## intersected against the physics world; wherever it lands is the target.
##
## Measured in the real scene by tests/auto_landing_unit_test.gd, from five
## poses 12 to 45 metres up with the camera pitched between -25 and -70
## degrees, the estimate falls 0.22, 0.23, 1.32, 1.60 and 1.66 metres from the
## pad's true centre - every one inside half the pad's seven-metre radius,
## which is the bound the gate actually enforces. Those numbers are the gate's
## own output; if this comment and the gate ever disagree, the gate is right.
##
## Three properties of this project make that the reliable choice:
##
##   * The FPV camera is a real Camera3D sharing the main World3D, and Godot's
##     ray projection takes its screen point in that camera's own viewport
##     rectangle - which IS the fpv_resolution pixel space the detection box is
##     already expressed in. No coordinate conversion is invented.
##   * The helipad is a StaticBody3D with a real collider, so the ray strikes
##     the pad surface itself and the hit carries the touchdown height as well
##     as the horizontal position.
##   * The alternative - inferring distance from the box's size against a known
##     real pad size - has no stable reference here. The detector's box comes
##     from a colour-region algorithm bounded by ring_search_multiple which
##     falls back to the red core when the surrounding region reaches too far,
##     so the box-to-metres mapping shifts with whatever is painted around the
##     pad. Since the detector now works out to 60 degrees off axis, the box is
##     usually the bounding rectangle of a foreshortened ellipse, where width
##     and height no longer mean the same thing.
##
## Every degenerate input is refused rather than guessed. A target computed
## from a box with no area, a ray that hit nothing, or a ray that hit a wall
## would fly the drone at something that is not the pad, so each of those
## returns "not usable" with a reason instead of a plausible-looking vector.
##
## One limit is worth stating plainly, because it is measured rather than
## theoretical: the tilt rule separates ground from walls, but it cannot
## separate ground from a flat roof. Viewed from (-38, 26, 20) the ray toward
## the pad clears Building4's vertical face and lands on its roof, which is
## level, so the estimate comes back usable 28 m from the pad. A vertical
## occluder is refused; a flat-topped one is not. What catches this downstream
## is the autopilot's target-jump rule, since a roof and the pad are far apart,
## and the player's own approval, since the prompt only appears while the pad is
## in shot.

## How far the ray is allowed to travel, in metres. Past this the pad is too
## far away for a landing to be a sensible thing to start.
@export_range(10.0, 5000.0, 10.0) var max_ray_distance: float = 2000.0

## How flat a surface has to be to count as landable, as the smallest angle
## between its normal and straight up, in degrees. A wall or a roof edge is a
## hit like any other; this is what tells them apart from ground.
@export_range(0.0, 89.0, 1.0) var max_surface_tilt_degrees: float = 35.0

const FPV_RIG_GROUP := &"fpv_rig"

## Why an estimate was refused. Reported rather than folded into a single
## failure, because "the pad left the frame" and "the ray hit a wall" call for
## different words on the HUD and different decisions by the autopilot.
enum Refusal {
	NONE,
	NO_CAMERA,
	BOX_EMPTY,
	BOX_OUTSIDE_FEED,
	NOTHING_HIT,
	SURFACE_TOO_STEEP,
}

## One estimate. `usable` is the only thing a caller should branch on; the
## position is meaningless unless it is true.
class Estimate:
	var usable: bool
	var position: Vector3
	var refusal: int
	var surface_tilt_degrees: float

	func _init(
		is_usable: bool,
		world_position: Vector3 = Vector3.ZERO,
		why: int = Refusal.NONE,
		tilt_degrees: float = 0.0,
	) -> void:
		usable = is_usable
		position = world_position
		refusal = why
		surface_tilt_degrees = tilt_degrees


var _rig: Node = null
var _camera: Camera3D = null
var _viewport: SubViewport = null
var _warned_about_missing_rig: bool = false


func _ready() -> void:
	_resolve_sources()


func _process(_delta: float) -> void:
	# The rig builds its viewport when it enters the tree and may enter after
	# this node, so the group is re-queried until it resolves rather than
	# latched once at ready. Polling stops the moment there is a camera.
	if _camera != null:
		set_process(false)
		return
	_resolve_sources()


func _resolve_sources() -> void:
	if _rig == null:
		_rig = get_tree().get_first_node_in_group(FPV_RIG_GROUP)
	if _rig != null:
		_camera = _rig.get_node_or_null("FpvViewport/FpvCamera") as Camera3D
		_viewport = _rig.get_node_or_null("FpvViewport") as SubViewport
	if _camera == null and not _warned_about_missing_rig:
		_warned_about_missing_rig = true
		push_warning(
			"LandingTargetEstimator found no FPV camera in the \"%s\" group yet; " % FPV_RIG_GROUP
			+ "estimates are refused until one appears."
		)


## True once there is a camera to project from.
func is_ready() -> bool:
	return _camera != null and _viewport != null


## Estimates the world position the given box points at.
##
## The box is in the rig's fpv_resolution pixel space, which is the same space
## the detection client publishes it in and the same space the camera's own ray
## projection expects - see the class docstring.
func estimate(box: Rect2i) -> Estimate:
	if not is_ready():
		return Estimate.new(false, Vector3.ZERO, Refusal.NO_CAMERA)

	# A box with no area is not a detection of anything. Its "centre" is just
	# its corner, which lands somewhere plausible inside the feed and would come
	# back as a confident estimate of whatever happened to be under that pixel.
	if box.size.x <= 0 or box.size.y <= 0:
		return Estimate.new(false, Vector3.ZERO, Refusal.BOX_EMPTY)

	var feed_size := Vector2(_viewport.size)
	var centre := Vector2(box.position) + Vector2(box.size) * 0.5
	# A box centre outside the feed cannot have come from this feed. Rather
	# than clamping it onto the edge - which would produce a confident estimate
	# of a point the detector never saw - it is refused.
	if (
		centre.x < 0.0 or centre.y < 0.0
		or centre.x > feed_size.x or centre.y > feed_size.y
	):
		return Estimate.new(false, Vector3.ZERO, Refusal.BOX_OUTSIDE_FEED)

	var origin := _camera.project_ray_origin(centre)
	var direction := _camera.project_ray_normal(centre)

	# The world comes from the camera, not from this node: a plain Node has no
	# get_world_3d, and taking it from the camera also guarantees the ray is
	# cast in the same world the picture was rendered from.
	var world := _camera.get_world_3d()
	if world == null:
		return Estimate.new(false, Vector3.ZERO, Refusal.NO_CAMERA)
	var space := world.direct_space_state
	if space == null:
		return Estimate.new(false, Vector3.ZERO, Refusal.NO_CAMERA)
	# No exclusion for the drone's own body, because it cannot be hit. The FPV
	# camera is mounted 0.52 m forward of a hull of radius 0.85 m, so the ray
	# origin is inside the hull, and intersect_ray only reports a shape it starts
	# inside when hit_from_inside is set - which it is not. The autopilot's
	# ground probe DOES exclude the drone, and the difference is the mounting:
	# that ray starts at the hull centre and goes straight down through the
	# body, where a collider left stale by a transform written outside the
	# physics step can be struck; this one starts forward of centre and travels
	# away from the hull. The gate drives one settled pose rather than a sweep,
	# so this is the mounting argument plus that one case, not a measured
	# survey: that the camera sits inside the hull is what the unit gate pins,
	# so remounting the camera outside the hull fails a check instead of
	# silently letting the estimator answer "the pad is at the drone".
	var query := PhysicsRayQueryParameters3D.create(
		origin, origin + direction * max_ray_distance
	)
	var hit := space.intersect_ray(query)
	if not hit.has("position"):
		return Estimate.new(false, Vector3.ZERO, Refusal.NOTHING_HIT)

	# A hit is not automatically a landing site. The pad and the ground are
	# level; a building wall is not, and neither is the side of a tree.
	var normal: Vector3 = hit.get("normal", Vector3.UP)
	var tilt := rad_to_deg(normal.angle_to(Vector3.UP))
	if tilt > max_surface_tilt_degrees:
		return Estimate.new(false, Vector3.ZERO, Refusal.SURFACE_TOO_STEEP, tilt)

	return Estimate.new(true, hit["position"], Refusal.NONE, tilt)


## The size of the feed boxes are expressed in, in pixels, or a zero vector
## when there is no feed yet. Exposed so a caller can tell a box that fits
## inside the picture from one the picture cut off, which is not something the
## box alone can answer.
func get_feed_size() -> Vector2i:
	if _viewport == null:
		return Vector2i.ZERO
	return _viewport.size


## True when the box runs up against an edge of the feed, meaning the detector
## saw only part of whatever it found. The centre of such a box is the centre of
## the visible fragment, not of the object, so it must not be used to say where
## something is.
func is_box_clipped(box: Rect2i) -> bool:
	# A box with no area is not a whole view of anything, so it answers the same
	# way an edge-touching box does. Without this the helper would call a
	# degenerate box "fully inside the picture" and disagree with estimate().
	if box.size.x <= 0 or box.size.y <= 0:
		return true
	var feed := get_feed_size()
	if feed == Vector2i.ZERO:
		return true
	return (
		box.position.x <= 0
		or box.position.y <= 0
		or box.position.x + box.size.x >= feed.x
		or box.position.y + box.size.y >= feed.y
	)


## The world position of the FPV camera, exposed so a caller can reason about
## the geometry an estimate came from without reaching into the rig.
func get_camera_position() -> Vector3:
	if _camera == null:
		return Vector3.ZERO
	return _camera.global_position


## Human-readable form of a refusal, for the HUD and for test output.
static func refusal_text(refusal: int) -> String:
	match refusal:
		Refusal.NONE:
			return "none"
		Refusal.NO_CAMERA:
			return "no camera"
		Refusal.BOX_OUTSIDE_FEED:
			return "box outside the feed"
		Refusal.BOX_EMPTY:
			return "detection box has no area"
		Refusal.NOTHING_HIT:
			return "ray hit nothing"
		Refusal.SURFACE_TOO_STEEP:
			return "surface too steep to land on"
	return "unknown"
