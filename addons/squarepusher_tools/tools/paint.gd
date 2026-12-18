@tool
extends "res://addons/squarepusher_tools/editor_tool.gd"

# Paint pieces into a shape. With a shape selected (or any node inside one),
# press a brush key over a 3D viewport to add that piece to the shape at the
# grid cell under the mouse (y=0 plane). Hold the key and move the mouse to
# paint every cell you pass over; releasing it ends the stroke. Each stroke is
# one undo step. Cells that already hold a block or airlock are skipped for
# block/airlock/portal brushes; the goal and floor brushes only skip cells
# that hold a goal or floor tile respectively (both sit on the floor, under
# where a block ends up).
# When a stroke ends, the pieces it added are selected.
#
# To add a brush, add an entry to BRUSHES.

const BLOCK_SCENE := preload("res://3d/core/block.tscn")
const AIRLOCK_SCENE := preload("res://3d/core/airlock.tscn")
const GOAL_SCENE := preload("res://3d/core/goal.tscn")
const PORTAL_SCENE := preload("res://3d/core/portal.tscn")
const LASER_SCENE := preload("res://3d/core/laser.tscn")
const RECEIVER_SCENE := preload("res://3d/core/receiver.tscn")
const LASER_DOOR_SCENE := preload("res://3d/core/laser_door.tscn")
const FLOOR_SCENE := preload("res://3d/core/floor.tscn")
const ENEMY_SCENE := preload("res://3d/core/enemy.tscn")

# key, shift held, scene, node name, y rotation in degrees, y position.
const BRUSHES := [
	{"key": KEY_B, "shift": false, "scene": BLOCK_SCENE, "name": "Box", "rotation": 0.0, "y": 0.0},
	{"key": KEY_A, "shift": false, "scene": AIRLOCK_SCENE, "name": "Airlock", "rotation": 0.0, "y": 0.0},
	{"key": KEY_A, "shift": true, "scene": AIRLOCK_SCENE, "name": "Airlock", "rotation": 90.0, "y": 0.0},
	# Goals sit on the floor, like the hand-placed ones in existing levels.
	{"key": KEY_G, "shift": false, "scene": GOAL_SCENE, "name": "Goal", "rotation": 0.0, "y": -0.5},
	# Floor tiles take the shape's colour. Just under goals so a goal painted
	# on a floor tile doesn't z-fight with it.
	{"key": KEY_F, "shift": false, "scene": FLOOR_SCENE, "name": "Floor", "rotation": 0.0, "y": -0.51},
	# Portals pair up by id (left at scene default; set it in the inspector).
	{"key": KEY_P, "shift": false, "scene": PORTAL_SCENE, "name": "Portal", "rotation": 0.0, "y": -0.45},
	# Lasers, receivers and laser doors: ids (and laser direction) left at
	# scene default; set them in the inspector.
	{"key": KEY_L, "shift": false, "scene": LASER_SCENE, "name": "Laser", "rotation": 0.0, "y": 0.0},
	{"key": KEY_O, "shift": false, "scene": RECEIVER_SCENE, "name": "Receiver", "rotation": 0.0, "y": 0.0},
	{"key": KEY_D, "shift": false, "scene": LASER_DOOR_SCENE, "name": "LaserDoor", "rotation": 0.0, "y": 0.0},
	{"key": KEY_E, "shift": false, "scene": ENEMY_SCENE, "name": "Enemy", "rotation": 0.0, "y": 0.0},
]

var _shape: Node = null          # Shape being painted into, null when not painting.
var _brush: Dictionary = {}      # Brush of the current stroke.
var _added: Array[Node3D] = []   # Pieces added during the current stroke.
var _last_cell: Variant = null   # Last cell painted, for filling gaps on fast drags.


func _exit() -> void:
	_finish_stroke()


# Handles one node, or a multi-selection that all belongs to one shape
# (e.g. the pieces left selected after a stroke).
func _handles(object: Object) -> bool:
	var nodes := nodes_for(object)
	if nodes.is_empty():
		return false
	var shape = _find_shape(nodes[0])
	if shape == null:
		return false
	for node in nodes:
		if _find_shape(node) != shape:
			return false
	return true


func _process(_delta: float) -> void:
	# Safety net in case the release happens outside the viewport.
	if _shape != null and not Input.is_key_pressed(_brush.key) and not Input.is_physical_key_pressed(_brush.key):
		_finish_stroke()


func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> bool:
	var key := event as InputEventKey
	if key != null:
		if _shape != null and key.keycode == _brush.key:
			if not key.pressed:
				_finish_stroke()
			return true  # Swallow repeats and the release of the stroke key.
		if key.pressed and not key.echo and not (key.ctrl_pressed or key.meta_pressed or key.alt_pressed) \
				and not is_freelook_active():
			for brush in BRUSHES:
				if brush.key == key.keycode and brush.shift == key.shift_pressed:
					return _start_stroke(camera, brush)
		return false

	if _shape != null and event is InputEventMouseMotion:
		_paint_at_mouse(camera)
	return false


func _start_stroke(camera: Camera3D, brush: Dictionary) -> bool:
	var selected := EditorInterface.get_selection().get_selected_nodes()
	if selected.is_empty():
		return false
	var shape = _find_shape(selected[0])
	if shape == null:
		return false
	_finish_stroke()
	_shape = shape
	_brush = brush
	_added.clear()
	_last_cell = null
	_paint_at_mouse(camera)
	return true


func _paint_at_mouse(camera: Camera3D) -> void:
	var hit = mouse_to_plane(camera.get_viewport(), camera, 0.0)
	if hit == null:
		return
	var p: Vector3 = hit
	var cell := Vector2i(roundi(p.x), roundi(p.z))
	if _last_cell == null:
		_add_piece(cell)
	elif cell != _last_cell:
		# Walk from the last cell so a quick drag doesn't leave gaps.
		var from: Vector2i = _last_cell
		var steps := maxi(absi(cell.x - from.x), absi(cell.y - from.y))
		for i in range(1, steps + 1):
			var t := float(i) / steps
			_add_piece(Vector2i(roundi(lerpf(from.x, cell.x, t)), roundi(lerpf(from.y, cell.y, t))))
	_last_cell = cell


# Adds a piece right away so it shows while painting; undo is recorded at the end.
func _add_piece(cell: Vector2i) -> void:
	# A piece's loc is relative to its shape's loc.
	var local_loc: Vector2i = cell - _shape.loc
	var is_goal: bool = _brush.scene == GOAL_SCENE
	var is_floor: bool = _brush.scene == FLOOR_SCENE
	for child in _shape.get_children():
		var blocks_cell: bool
		if is_goal:
			blocks_cell = child is Goal3D
		elif is_floor:
			blocks_cell = child is Floor3D
		else:
			# Portals take up a cell like blocks and airlocks do.
			blocks_cell = child is Block3D or child is Airlock3D or child is Portal3D or child is LaserDoor3D
		if blocks_cell and child.loc == local_loc:
			return

	var piece = _brush.scene.instantiate()
	piece.name = _brush.name
	piece.loc = local_loc
	piece.position = Vector3(cell.x, _brush.y, cell.y) - _shape.global_position
	piece.rotation.y = deg_to_rad(_brush.rotation)
	_shape.add_child(piece, true)
	piece.owner = EditorInterface.get_edited_scene_root()
	if piece is Block3D or piece is Floor3D:
		piece.set_id(_shape.id)
	_added.append(piece)


# Records the whole stroke as one undo action (already applied, so not re-run).
func _finish_stroke() -> void:
	if _shape == null:
		return
	var shape = _shape
	var pieces := _added.duplicate()
	var piece_name: String = _brush.name
	_shape = null
	_added.clear()
	_last_cell = null
	if pieces.is_empty() or plugin == null:
		return

	var root := EditorInterface.get_edited_scene_root()
	var ur := plugin.get_undo_redo()
	ur.create_action("Paint %d %s into %s" % [pieces.size(), piece_name, shape.name],
			UndoRedo.MERGE_DISABLE, root)
	for piece in pieces:
		ur.add_do_method(shape, "add_child", piece, true)
		ur.add_do_method(piece, "set_owner", root)
		if piece is Block3D or piece is Floor3D:
			ur.add_do_method(piece, "set_id", shape.id)
		ur.add_do_reference(piece)
		ur.add_undo_method(shape, "remove_child", piece)
	ur.commit_action(false)

	# Leave the new pieces selected. Painting again still works, since the
	# shape is found by walking up from the selection.
	var selection := EditorInterface.get_selection()
	selection.clear()
	for piece in pieces:
		selection.add_node(piece)


# The shape a node belongs to: itself, or its nearest ShapeThreeD/Immovable ancestor.
func _find_shape(node: Node) -> Node:
	var root := EditorInterface.get_edited_scene_root()
	while node != null:
		if node is ShapeThreeD or node is Immovable:
			return node
		if node == root:
			break
		node = node.get_parent()
	return null
