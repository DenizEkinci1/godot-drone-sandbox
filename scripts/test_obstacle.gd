class_name TestObstacle
extends Node3D
## A car-sized box the player can put on the main helipad and take off again
## with the O key, to see the landing-zone check work. It sits off-centre
## because the drone starts in the middle of the pad.

@export var pad_path: NodePath
## Optional. Keys typed into the open menu are ignored.
@export var settings_menu_path: NodePath

## From the pad's centre.
@export var offset_metres: Vector3 = Vector3(3.5, 0.0, 0.0)
## Width, height, length in metres.
@export var size_metres: Vector3 = Vector3(1.8, 1.5, 4.2)
## Top of the pad's collider above its origin.
@export var deck_height_metres: float = 0.2

const ACTION := "test_obstacle"

var _body: StaticBody3D = null


func _unhandled_input(event: InputEvent) -> void:
	if event.is_echo() or not event.is_action_pressed(ACTION):
		return
	if _menu_is_open():
		return
	get_viewport().set_input_as_handled()
	toggle()


## Returns whether the obstacle is on the pad afterwards.
func toggle() -> bool:
	if is_placed():
		remove()
	else:
		place()
	return is_placed()


func place() -> void:
	if is_placed():
		return
	var pad := get_node_or_null(pad_path) as Node3D
	if pad == null:
		push_warning("TestObstacle found no pad at %s; nothing is placed." % str(pad_path))
		return
	var body := StaticBody3D.new()
	body.name = "Obstacle"
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size_metres
	shape.shape = box
	body.add_child(shape)
	var mesh := MeshInstance3D.new()
	var visual := BoxMesh.new()
	visual.size = size_metres
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.16, 0.30, 0.55)
	material.roughness = 0.6
	visual.material = material
	mesh.mesh = visual
	body.add_child(mesh)
	add_child(body)
	body.global_position = pad.global_position + offset_metres \
		+ Vector3(0.0, deck_height_metres + size_metres.y * 0.5, 0.0)
	_body = body


func remove() -> void:
	if not is_placed():
		return
	_body.free()
	_body = null


func is_placed() -> bool:
	return _body != null and is_instance_valid(_body)


func get_obstacle() -> StaticBody3D:
	return _body if is_placed() else null


func _menu_is_open() -> bool:
	if settings_menu_path == NodePath():
		return false
	var menu := get_node_or_null(settings_menu_path)
	return menu != null and menu.has_method("is_open") and bool(menu.call("is_open"))
