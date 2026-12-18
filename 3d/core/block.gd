@tool

extends MeshInstance3D
class_name Block3D


@export var move_by_amount = Vector2i.ZERO:
	set(value):
		loc += value

@export var loc = Vector2i.ZERO

# Called every frame. 'delta' is the elapsed time since the previous frame.
func _physics_process(delta: float) -> void:
	var target = expand(get_loc(), global_position.y)
	# Jumps (portals, and undoing them) snap instead of sliding across the map.
	if global_position.distance_to(target) > 1.5:
		global_position = target
	else:
		global_position = global_position.move_toward(target, 0.25)

func get_loc():
	if get_parent() != null and (get_parent() is ShapeThreeD or get_parent() is Immovable):
		return get_parent().loc + loc
	else:
		return loc

func set_loc(new_loc: Vector2i):
	loc = new_loc

# loc before each turn this block moved on its own (through a portal without
# the rest of its shape), for undo.
var locs: Dictionary = {}

# Quarter turns (clockwise) from its shape's direction to its own. Going
# through a portal on its own can turn it (two portals with the same mouth
# turn it around): when its shape then moves by d, it moves by d turned this
# much, so the shape keeps moving as one piece through the portal. See
# player.gd push_shape.
var turns := 0
var turns_log: Dictionary = {}

func move_loc(new_loc: Vector2i, turn: int, new_turns: int = turns):
	locs[turn] = loc
	turns_log[turn] = turns
	loc = new_loc
	turns = new_turns

func undo(turn: int):
	if locs.has(turn):
		loc = locs[turn]
		locs.erase(turn)
	if turns_log.has(turn):
		turns = turns_log[turn]
		turns_log.erase(turn)

func expand(v: Vector2i, y: float) -> Vector3:
	return Vector3(v.x, y, v.y)

func set_id(id: int):
	get_surface_override_material(0).albedo_color = Events.colors[id]
	_update_stencil_outline()


# Outlines drawn with the stencil buffer (experiment, replacing the line
# outlines of ShapeOutline, which is switched off by ShapeOutline.ENABLED).
# The block's own material writes its shape's reference value into the
# stencil buffer; a second pass draws a slightly bigger box in the outline
# colour, which leaves a rim around the outside of the shape.
# Where two shapes meet, the nearer shape (to the camera) wins: an outline
# only draws where the stencil holds a lower reference (empty space is 0), so
# each touching shape must have a higher reference than the farther shapes it
# touches. References are kept as few as possible (shapes that don't touch
# can share one), because each reference value is a separate shader to
# compile, which stalls a frame (badly on the web build).
# Applied in code rather than in block.tscn because the levels save their own
# copy of each block's material. This flag wins over whatever a level saved.
const STENCIL_OUTLINES := true
# How much darker than the block's colour the outline is (as ShapeOutline).
const OUTLINE_DARKEN := 0.4
# How far each face of the outline box sits outside the block.
const OUTLINE_THICKNESS := 0.06
# How much nearer (world units, per reference step) a shape must get before
# it takes over the outline from a touching shape that was in front.
const OUTLINE_HYSTERESIS := 0.75
# Prints to Output whenever any shape's stencil reference changes (each
# change swaps materials on that shape's blocks). For tracking down stutter.
const DEBUG_STENCIL_REFS := true

# Godot's built-in Outline stencil mode grows the mesh along its normals,
# which splits a box apart at its edges (BoxMesh has one normal per face).
# This pass grows the box from its centre instead, so the outline is a clean
# bigger box. The stencil reference has to be a constant in the shader, so
# there is one shader per reference (REF is replaced).
const OUTLINE_SHADER := """shader_type spatial;
render_mode unshaded, cull_back, shadows_disabled, depth_draw_never;
stencil_mode read, compare_greater, REF;
uniform vec4 color : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float thickness = 0.06;
void vertex() { VERTEX += sign(VERTEX) * thickness; }
void fragment() { ALBEDO = color.rgb; }
"""

# Shared outline shaders by reference, and materials by reference and colour.
static var _outline_shaders := {}
static var _outline_materials := {}
# Stencil reference of each shape (or lone block). Worked out once per
# frame, by whichever block gets there first.
static var _refs := {}
static var _ranked_frame := -1
# Copies of block materials set up for each reference, from warm_up_stencil.
# Each reference is a separate shader, compiled the first time it's drawn
# (about 100 ms in the depth prepass), and Godot frees it once no material
# uses it. These keep them alive so they're only compiled once, up front.
static var _keep_alive: Array[Material] = []
# Material setups (see _material_key) already warmed up.
static var _warmed := {}
# The scene warm_up_stencil last ran for in game.
static var _warmed_scene: Node = null
# References warmed up in advance. Levels so far need 1 to 3.
const WARM_REFS := 4

# The reference and colour this block's material was last set up with.
var _applied_ref := -1
var _applied_color := Color(0, 0, 0, 0)


static func _outline_material(ref: int, color: Color) -> ShaderMaterial:
	var key := "%d %s" % [ref, color.to_html()]
	if not _outline_materials.has(key):
		if not _outline_shaders.has(ref):
			var shader := Shader.new()
			shader.code = OUTLINE_SHADER.replace("REF", str(ref))
			_outline_shaders[ref] = shader
		var m := ShaderMaterial.new()
		m.shader = _outline_shaders[ref]
		m.set_shader_parameter("color", color)
		m.set_shader_parameter("thickness", OUTLINE_THICKNESS)
		_outline_materials[key] = m
	return _outline_materials[key]


# The node that owns this block's outline: its shape, or itself if alone.
func _outline_owner() -> Node:
	var p := get_parent()
	if p is ShapeThreeD or p is Immovable:
		return p
	return self


const _NEIGHBOURS: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1),
]


static func _rank_shapes(tree: SceneTree, camera: Camera3D) -> void:
	var frame := Engine.get_process_frames()
	if frame == _ranked_frame:
		return
	_ranked_frame = frame
	# Each shape's distance (its block nearest the camera) and its cells.
	var dist := {}
	var cell_owner := {}
	for b in tree.get_nodes_in_group("blocks"):
		if not b is Block3D:
			continue
		var o: Node = b._outline_owner()
		var d := 0.0
		if camera != null:
			d = camera.global_position.distance_to(b.global_position)
			# Hysteresis: a shape that was in front stays in front until the
			# other is clearly nearer, so the outline between two shapes at
			# about the same distance doesn't flip back and forth.
			d -= _refs.get(o, 0) * OUTLINE_HYSTERESIS
		if not dist.has(o) or d < dist[o]:
			dist[o] = d
		# The block's grid cell, not where it is mid-slide, so which shapes
		# touch doesn't flicker while blocks animate between cells.
		cell_owner[b.get_loc()] = o
	# Which shapes touch (diagonals too: outlines meet at the corners).
	var touching := {}
	for cell in cell_owner:
		var o: Node = cell_owner[cell]
		for n in _NEIGHBOURS:
			var other = cell_owner.get(cell + n)
			if other != null and other != o:
				if not touching.has(o):
					touching[o] = {}
				touching[o][other] = true
	var owners := dist.keys()
	# Farthest first. Ties go by instance id so the order doesn't flicker.
	owners.sort_custom(func(x, y):
		if dist[x] != dist[y]:
			return dist[x] > dist[y]
		return x.get_instance_id() < y.get_instance_id())
	# One more than the highest reference among the farther shapes it touches.
	var refs := {}
	for o in owners:
		var ref := 1
		for other in touching.get(o, {}):
			if refs.has(other):
				ref = maxi(ref, refs[other] + 1)
		refs[o] = mini(ref, 255)
	if DEBUG_STENCIL_REFS and refs != _refs:
		var changes := []
		for o in refs:
			if _refs.get(o, -1) != refs[o]:
				changes.append("%s %d->%d" % [o.name, _refs.get(o, -1), refs[o]])
		print("[stencil] frame %d: %s" % [frame, ", ".join(changes)])
	_refs = refs


func _ready() -> void:
	if STENCIL_OUTLINES and is_inside_tree():
		_rank_shapes(get_tree(), get_viewport().get_camera_3d())
		var scene := get_tree().current_scene
		if not Engine.is_editor_hint() and scene != null and scene != _warmed_scene:
			_warmed_scene = scene
			# Deferred: the rest of the level's blocks aren't ready yet.
			warm_up_stencil.call_deferred(scene)
	_update_stencil_outline()


func _process(_delta: float) -> void:
	if STENCIL_OUTLINES and is_inside_tree():
		_rank_shapes(get_tree(), get_viewport().get_camera_3d())
		_update_stencil_outline()


func _update_stencil_outline() -> void:
	var m := get_surface_override_material(0) as BaseMaterial3D
	if m == null:
		return
	if not STENCIL_OUTLINES:
		m.stencil_mode = BaseMaterial3D.STENCIL_MODE_DISABLED
		m.next_pass = null
		return
	var ref: int = _refs.get(_outline_owner(), 255)
	var color := m.albedo_color.darkened(OUTLINE_DARKEN)
	if ref == _applied_ref and color == _applied_color \
			and m.stencil_mode == BaseMaterial3D.STENCIL_MODE_CUSTOM:
		return
	_applied_ref = ref
	_applied_color = color
	_apply_stencil(m, ref, color)


static func _apply_stencil(m: BaseMaterial3D, ref: int, color: Color) -> void:
	m.stencil_mode = BaseMaterial3D.STENCIL_MODE_CUSTOM
	m.stencil_flags = BaseMaterial3D.STENCIL_FLAG_WRITE
	m.stencil_compare = BaseMaterial3D.STENCIL_COMPARE_ALWAYS
	m.stencil_reference = ref
	m.next_pass = _outline_material(ref, color)


# The material settings that pick a different shader (colours and numbers are
# shader parameters and don't). Covers what block materials in levels use.
static func _material_key(m: BaseMaterial3D) -> String:
	return str([m.normal_enabled, m.normal_texture, m.albedo_texture,
		m.transparency, m.shading_mode, m.roughness_texture, m.metallic_texture,
		m.emission_enabled, m.uv1_triplanar, m.cull_mode])


# Compiles the stencil shaders for every block material setup under root, for
# references 1..WARM_REFS, so none compile mid-game. Draws a tiny copy of a
# block with each one for a moment (drawing is what compiles a shader).
# Called by the ShaderWarmup autoload and once per level in game.
static func warm_up_stencil(root: Node) -> void:
	if not STENCIL_OUTLINES or root == null or not root.is_inside_tree():
		return
	var tree := root.get_tree()
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		if not mi.is_in_group("blocks"):
			continue
		var m := mi.get_surface_override_material(0) as BaseMaterial3D
		if m == null:
			continue
		var key := _material_key(m)
		if _warmed.has(key):
			continue
		_warmed[key] = true
		for ref in range(1, WARM_REFS + 1):
			var copy := m.duplicate() as BaseMaterial3D
			copy.resource_local_to_scene = false
			_apply_stencil(copy, ref, copy.albedo_color.darkened(OUTLINE_DARKEN))
			_keep_alive.append(copy)
			var w := MeshInstance3D.new()
			w.mesh = mi.mesh
			w.material_override = copy
			mi.add_sibling(w, false)
			w.global_transform = mi.global_transform.scaled_local(Vector3.ONE * 0.001)
			tree.create_timer(0.3).timeout.connect(w.queue_free)
