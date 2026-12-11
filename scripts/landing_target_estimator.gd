class_name LandingTargetEstimator
extends Node
## Turns a detection box into a world position by casting a ray from the FPV
## camera through the box centre. A raycast beats guessing distance from box
## size here: the pad has a real collider and is often seen at an angle. Bad
## input is refused with a reason. A flat roof in front of the pad passes the
## tilt check; the autopilot's jump rule catches that case.

## Metres.
@export_range(10.0, 5000.0, 10.0) var max_ray_distance: float = 2000.0

## Steepest surface (angle from straight up) that counts as landable.
@export_range(0.0, 89.0, 1.0) var max_surface_tilt_degrees: float = 35.0

const FPV_RIG_GROUP := &"fpv_rig"

## Why an estimate was refused, so the HUD and autopilot can react differently.
enum Refusal {
	NONE,
	NO_CAMERA,
	BOX_EMPTY,
	BOX_OUTSIDE_FEED,
	NOTHING_HIT,
	SURFACE_TOO_STEEP,
}

## Check usable first; position means nothing otherwise.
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
	# The rig may enter the tree after this node, so keep looking until it does.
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


func is_ready() -> bool:
	return _camera != null and _viewport != null


## The box is in fpv_resolution pixels, the space the camera's ray projection
## uses.
func estimate(box: Rect2i) -> Estimate:
	if not is_ready():
		return Estimate.new(false, Vector3.ZERO, Refusal.NO_CAMERA)

	if box.size.x <= 0 or box.size.y <= 0:
		return Estimate.new(false, Vector3.ZERO, Refusal.BOX_EMPTY)

	var feed_size := Vector2(_viewport.size)
	var centre := Vector2(box.position) + Vector2(box.size) * 0.5
	# A centre outside the feed is refused, not clamped.
	if (
		centre.x < 0.0 or centre.y < 0.0
		or centre.x > feed_size.x or centre.y > feed_size.y
	):
		return Estimate.new(false, Vector3.ZERO, Refusal.BOX_OUTSIDE_FEED)

	var origin := _camera.project_ray_origin(centre)
	var direction := _camera.project_ray_normal(centre)

	# Cast in the same world the picture was rendered from.
	var world := _camera.get_world_3d()
	if world == null:
		return Estimate.new(false, Vector3.ZERO, Refusal.NO_CAMERA)
	var space := world.direct_space_state
	if space == null:
		return Estimate.new(false, Vector3.ZERO, Refusal.NO_CAMERA)
	# The drone isn't excluded: the ray starts inside the hull and points away,
	# and intersect_ray ignores shapes it starts inside. The unit test checks
	# the camera is still inside the hull.
	var query := PhysicsRayQueryParameters3D.create(
		origin, origin + direction * max_ray_distance
	)
	var hit := space.intersect_ray(query)
	if not hit.has("position"):
		return Estimate.new(false, Vector3.ZERO, Refusal.NOTHING_HIT)

	# Walls and tree sides are hits too, but not landable.
	var normal: Vector3 = hit.get("normal", Vector3.UP)
	var tilt := rad_to_deg(normal.angle_to(Vector3.UP))
	if tilt > max_surface_tilt_degrees:
		return Estimate.new(false, Vector3.ZERO, Refusal.SURFACE_TOO_STEEP, tilt)

	return Estimate.new(true, hit["position"], Refusal.NONE, tilt)


func get_feed_size() -> Vector2i:
	if _viewport == null:
		return Vector2i.ZERO
	return _viewport.size


## True when the box touches the edge of the feed. Its centre is then the
## centre of the visible part only. Empty boxes count as clipped.
func is_box_clipped(box: Rect2i) -> bool:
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


func get_camera_position() -> Vector3:
	if _camera == null:
		return Vector3.ZERO
	return _camera.global_position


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
