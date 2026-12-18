@tool
extends MeshInstance3D
class_name ShapeOutline

# Off while trying stencil outlines instead (stencil_mode on the block
# materials, coloured per shape in Block3D.set_id). Set true to bring the
# line outlines back; then also set stencil_mode back to Disabled on the
# block, laser and receiver materials.
const ENABLED := false

# Draws a wireframe around the outer boundary of a shape's blocks: the edges
# of the top and bottom faces, plus vertical lines at the corners.
# Borders between neighbouring blocks of the same shape get softer, thinner
# lines (on the top face, and down the sides) so the shape's size in cells
# is easy to count.
# ShapeThreeD and Immovable add one of these as an internal child (not saved
# in the scene). Runs in the editor and in game, and follows the blocks as
# they move.

# Set every frame from the parent shape's id (see _process); a darker shade
# of the id colour so the outline stands out against the blocks.
@export var color := Color.BLACK:
	set(value):
		color = value
		if _material:
			_material.albedo_color = value
@export var darken := 0.4
# How far the soft lines between blocks are darkened from the id colour.
@export var soft_darken := 0.15
@export var width := 0.08:
	set(value):
		width = value
		_cells_key = ""  # Force a rebuild.
@export var soft_width := 0.04:
	set(value):
		soft_width = value
		_cells_key = ""  # Force a rebuild.

const TOP := 0.5 + 0.01  # Just above the top face of a unit box at y=0.
const BOTTOM := -0.5 + 0.01  # Just above the bottom face, clear of the floor.
# Soft lines sit just below the outline so the outline wins where they meet.
const SOFT_TOP := 0.5 + 0.005

var _soft_material: StandardMaterial3D

var _material: StandardMaterial3D
var _cells_key := ""


func _init() -> void:
	_material = StandardMaterial3D.new()
	_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_material.albedo_color = color
	_soft_material = _material.duplicate()
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _process(_delta: float) -> void:
	var shape := get_parent()
	if shape == null:
		return
	var id = shape.get("id")
	if id is int and id >= 0 and id < Events.colors.size():
		var c: Color = Events.colors[id].darkened(darken)
		if c != color:
			color = c
		_soft_material.albedo_color = Events.colors[id].darkened(soft_darken)
	var blocks: Array[Block3D] = []
	for child in shape.get_children():
		# Blocks destroyed by an airlock leave their group (see player.gd).
		if child is Block3D and child.is_in_group("blocks"):
			blocks.append(child)
	if blocks.is_empty():
		mesh = null
		_cells_key = ""
		return

	var cells := {}
	for b in blocks:
		cells[b.loc] = true
	var key := str(cells.keys())
	if key != _cells_key:
		_cells_key = key
		mesh = _build_mesh(cells)

	# Blocks animate towards their cells; follow them using the first block.
	var first := blocks[0]
	global_position = first.global_position - Vector3(first.loc.x, 0, first.loc.y)


func _build_mesh(cells: Dictionary) -> ArrayMesh:
	var verts: Array[Vector3] = []
	var h := 0.5
	var w := width * 0.5
	for c: Vector2i in cells:
		var x := float(c.x)
		var z := float(c.y)
		# Each edge is a strip centred on the cell border, extended by half the
		# width at both ends so corners (inner and outer) join without gaps.
		# Drawn once on the top face and once on the bottom face.
		for y in [TOP, BOTTOM]:
			if not cells.has(c + Vector2i(0, -1)):
				_quad(verts, y, x - h - w, x + h + w, z - h - w, z - h + w)
			if not cells.has(c + Vector2i(0, 1)):
				_quad(verts, y, x - h - w, x + h + w, z + h - w, z + h + w)
			if not cells.has(c + Vector2i(-1, 0)):
				_quad(verts, y, x - h - w, x - h + w, z - h - w, z + h + w)
			if not cells.has(c + Vector2i(1, 0)):
				_quad(verts, y, x + h - w, x + h + w, z - h - w, z + h + w)
	# Vertical edges at the corners of the outer boundary (convex and concave).
	# A grid vertex is a corner unless its four surrounding cells are all the
	# same or form a straight edge (two side-by-side cells filled).
	var vertices := {}
	for c: Vector2i in cells:
		for d in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
			vertices[c + d] = true
	for v: Vector2i in vertices:
		# Cells around vertex v (which sits at the -x,-z corner of cell v).
		var a := cells.has(v + Vector2i(-1, -1))
		var b := cells.has(v + Vector2i(0, -1))
		var c2 := cells.has(v + Vector2i(-1, 0))
		var d := cells.has(v)
		var n := int(a) + int(b) + int(c2) + int(d)
		if n == 0 or n == 4:
			continue
		if n == 2 and a != d:
			continue  # Two side-by-side cells: a straight edge, not a corner.
		_column(verts, float(v.x) - h, float(v.y) - h, w)

	# Soft lines on the top face, along borders shared with a neighbour.
	var soft: Array[Vector3] = []
	var s := soft_width * 0.5
	for c: Vector2i in cells:
		var x := float(c.x)
		var z := float(c.y)
		if cells.has(c + Vector2i(1, 0)):
			_quad(soft, SOFT_TOP, x + h - s, x + h + s, z - h, z + h)
		if cells.has(c + Vector2i(0, 1)):
			_quad(soft, SOFT_TOP, x - h, x + h, z + h - s, z + h + s)
	# Soft vertical lines down the sides where two neighbouring blocks meet on
	# the boundary (the vertices skipped above as straight edges).
	for v: Vector2i in vertices:
		var a := cells.has(v + Vector2i(-1, -1))
		var d := cells.has(v)
		var n := int(a) + int(cells.has(v + Vector2i(0, -1))) \
			+ int(cells.has(v + Vector2i(-1, 0))) + int(d)
		if n == 2 and a != d:
			_column(soft, float(v.x) - h, float(v.y) - h, s)

	var m := ArrayMesh.new()
	_add_surface(m, verts, _material)
	_add_surface(m, soft, _soft_material)
	return m


func _add_surface(m: ArrayMesh, verts: Array[Vector3], material: Material) -> void:
	if verts.is_empty():
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array(verts)
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	m.surface_set_material(m.get_surface_count() - 1, material)


func _quad(verts: Array[Vector3], y: float, x0: float, x1: float, z0: float, z1: float) -> void:
	var a := Vector3(x0, y, z0)
	var b := Vector3(x1, y, z0)
	var c := Vector3(x1, y, z1)
	var d := Vector3(x0, y, z1)
	verts.append(a); verts.append(b); verts.append(c)
	verts.append(a); verts.append(c); verts.append(d)


# A square column of side 2*w centred on (x, z), from the bottom to the top.
func _column(verts: Array[Vector3], x: float, z: float, w: float) -> void:
	var corners := [
		Vector2(x - w, z - w), Vector2(x + w, z - w),
		Vector2(x + w, z + w), Vector2(x - w, z + w),
	]
	for i in 4:
		var p0: Vector2 = corners[i]
		var p1: Vector2 = corners[(i + 1) % 4]
		var a := Vector3(p0.x, BOTTOM, p0.y)
		var b := Vector3(p1.x, BOTTOM, p1.y)
		var c := Vector3(p1.x, TOP, p1.y)
		var d := Vector3(p0.x, TOP, p0.y)
		verts.append(a); verts.append(b); verts.append(c)
		verts.append(a); verts.append(c); verts.append(d)
