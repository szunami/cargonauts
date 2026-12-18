@tool

extends Node3D
class_name ShapeThreeD

@export var loc = Vector2i.ZERO

@export var id = 0:
	set(value):
		for child in get_children():
			if child is Block3D or child is Floor3D:
				child.set_id(value)
		id = value


var locs: Dictionary[int, Vector2i] = {}

func _ready() -> void:
	# Outline around the shape's blocks. Internal child: not saved in scenes
	# and not returned by get_children().
	if ShapeOutline.ENABLED:
		add_child(ShapeOutline.new(), false, Node.INTERNAL_MODE_BACK)

func get_loc():
	return loc

func set_loc(new_loc: Vector2i, new_turn: int):
	locs[new_turn] = loc
	loc = new_loc

func undo(new_turn):
	if locs.has(new_turn):
		loc = locs[new_turn]
		locs.erase(new_turn)
