class_name TestObstacle
extends Node3D
##
## A car-sized trial obstacle the player puts on the main helipad and takes off
## again with one key, so the landing-zone check can be seen working in the
## game: with it on the pad an automatic landing there stops with
## "Pistte engel var"; without it the landing goes through.
##
## It stands offset_metres from the pad's centre, not on it. The drone starts at
## the centre and the reset key puts it back there, so an obstacle on the
## centre would be inside the drone; 3.5 m out it is still well inside the
## zone the monitor watches (8 m) and is caught from 30 m back (Faz 2, record
## 96). It is a plain solid box - a collider the LiDAR's rays strike and a mesh
## the camera draws - and nothing else in the game treats it specially.
##
## The key is the player's only while the settings menu is closed: a key
## pressed into the open menu is the menu's, as for the scan key.

## The pad the obstacle is put on.
@export var pad_path: NodePath
## The settings menu, so a key typed into it is left alone. Optional.
@export var settings_menu_path: NodePath

## Where it stands, from the pad's centre, along the ground.
@export var offset_metres: Vector3 = Vector3(3.5, 0.0, 0.0)
## A car: 1.8 m wide, 1.5 m tall, 4.2 m long.
@export var size_metres: Vector3 = Vector3(1.8, 1.5, 4.2)
## Height of the pad's deck above its origin - the top of its collider.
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


## Puts the obstacle on the pad, or takes it off if it is there. Returns
## whether it is on the pad afterwards.
func toggle() -> bool:
	if is_placed():
		remove()
	else:
		place()
	return is_placed()


## Puts the obstacle on the pad. Does nothing if it is already there or there
## is no pad.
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


## Takes the obstacle off the pad, if it is there.
func remove() -> void:
	if not is_placed():
		return
	_body.free()
	_body = null


func is_placed() -> bool:
	return _body != null and is_instance_valid(_body)


## The obstacle's body while it is on the pad, otherwise null.
func get_obstacle() -> StaticBody3D:
	return _body if is_placed() else null


## True while the settings menu is covering the screen.
func _menu_is_open() -> bool:
	if settings_menu_path == NodePath():
		return false
	var menu := get_node_or_null(settings_menu_path)
	return menu != null and menu.has_method("is_open") and bool(menu.call("is_open"))
