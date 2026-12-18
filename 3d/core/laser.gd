@tool

extends Block3D
class_name Laser3D

# A block that shoots a beam out of one side. It's a normal block of its shape
# (pushed, outlined and crushed like any other); the beam is drawn from it in
# its direction until it hits something:
# - blocks (of any shape), locked airlocks, closed laser doors and the player
#   stop it;
# - a portal's back or side walls stop it; going in through a portal's mouth
#   it comes out of the partner's mouth, like a block would;
# - a Receiver3D stops it too, and is lit if its laser_id matches.
# laser_id picks the beam's colour and which receivers it powers. The body
# keeps its shape's colour, like other blocks.

@export var laser_id := 1

# Which way it shoots (in grid terms: Up is -z, Right is +x).
@export_enum("Up", "Right", "Down", "Left") var direction: int = 1

# Longest beam, in cells.
const MAX_BEAM := 64
const BEAM_WIDTH := 0.08

# Bumped by player.gd whenever things move (a move or an undo), so beams
# traced earlier in the same frame are traced again.
static var generation := 0

var _trace: Dictionary = {}
var _trace_frame := -1
var _trace_generation := -1

var _nozzle: MeshInstance3D
var _nozzle_material: StandardMaterial3D
var _beam_material: StandardMaterial3D
var _segments: Array[MeshInstance3D] = []

func _ready() -> void:
	super._ready()
	_nozzle_material = StandardMaterial3D.new()
	_nozzle_material.emission_enabled = true
	_nozzle = MeshInstance3D.new()
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.16
	cylinder.bottom_radius = 0.2
	cylinder.height = 0.3
	_nozzle.mesh = cylinder
	_nozzle.material_override = _nozzle_material
	add_child(_nozzle, false, Node.INTERNAL_MODE_BACK)

	_beam_material = StandardMaterial3D.new()
	_beam_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_beam_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA

# The direction the beam leaves in. A laser that went through a portal on its
# own is turned (Block3D.turns), and so is its beam.
func beam_dir() -> Vector2i:
	var d: Vector2i = Portal3D.MOUTH_DIRS[direction]
	for i in posmod(turns, 4):
		d = Vector2i(-d.y, d.x)
	return d

func _physics_process(delta: float) -> void:
	super(delta)
	var color := _id_color(laser_id)
	if _nozzle != null:
		var d := beam_dir()
		# Lying along d, sticking out of the front face.
		var along := Vector3(d.x, 0, d.y)
		_nozzle.global_transform = Transform3D(Basis(Vector3.UP.cross(along).normalized(), PI / 2), global_position + along * 0.5)
		_nozzle_material.albedo_color = color
		_nozzle_material.emission = color
	_draw_beam(color)

func _id_color(i: int) -> Color:
	return Events.colors[posmod(i, Events.colors.size())]

# Where the beam goes right now: {"segments": [[from, to], ...] as grid
# points (Vector2), "hit": the node that stopped it or null}. Cached per frame.
func trace() -> Dictionary:
	var frame := Engine.get_physics_frames()
	if _trace_frame == frame and _trace_generation == generation:
		return _trace
	_trace_frame = frame
	_trace_generation = generation
	_trace = _compute_trace()
	return _trace

func _compute_trace() -> Dictionary:
	var result := {"segments": [], "hit": null}
	if !is_in_group("blocks"):
		return result  # Destroyed.
	var player = get_tree().get_first_node_in_group("player")
	if player == null:
		return result
	var cell: Vector2i = get_loc()
	var d := beam_dir()
	var start := Vector2(cell) + Vector2(d) * 0.5
	for i in MAX_BEAM:
		# Leaving cell going d. If cell is a portal (we're a block inside it,
		# or the beam came in through its mouth), its walls matter.
		var here: Portal3D = player.portal_at(cell)
		if here != null and d != here.mouth_dir():
			if d != -here.mouth_dir():
				result.segments.append([start, Vector2(cell) + Vector2(d) * 0.42])
				result.hit = here
				return result
			# Into the back: out of the partner's mouth.
			var partner: Portal3D = player.partner_of(here)
			result.segments.append([start, Vector2(cell) + Vector2(d) * 0.5])
			if partner == null:
				result.hit = here
				return result
			cell = partner.get_loc()
			d = partner.mouth_dir()
			start = Vector2(cell) - Vector2(d) * 0.5
			var guest = _blocker(player, cell, partner.get_parent())
			if guest != null:
				result.segments.append([start, start])
				result.hit = guest
				return result
			continue

		var next: Vector2i = cell + d
		var boundary := Vector2(cell) + Vector2(d) * 0.5
		var portal: Portal3D = player.portal_at(next)
		if portal != null and d != -portal.mouth_dir():
			# A portal's back or side wall.
			result.segments.append([start, boundary])
			result.hit = portal
			return result
		var blocker = _blocker(player, next, portal.get_parent() if portal != null else null)
		if blocker != null:
			result.segments.append([start, boundary])
			result.hit = blocker
			return result
		cell = next
	result.segments.append([start, Vector2(cell) + Vector2(d) * 0.5])
	return result

# What in cell stops a beam: a block, locked airlock, closed laser door or the
# player. host: the shape of a portal at cell (what's inside it counts).
func _blocker(player, cell: Vector2i, host) -> Variant:
	var piece = player.occupant_piece_at(cell, host)
	if piece is Portal3D:
		return null  # A portal inside a portal: let it through.
	if piece != null:
		return piece
	if player.get_loc() == cell and !player.dead:
		return player
	return null

func _draw_beam(color: Color) -> void:
	if _beam_material == null:
		return
	var segments: Array = trace().segments
	while _segments.size() < segments.size():
		var seg := MeshInstance3D.new()
		seg.mesh = BoxMesh.new()
		seg.material_override = _beam_material
		seg.top_level = true
		seg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(seg, false, Node.INTERNAL_MODE_BACK)
		_segments.append(seg)
	_beam_material.albedo_color = Color(color, 0.85)
	var y := global_position.y + 0.1
	for i in _segments.size():
		var seg := _segments[i]
		if i >= segments.size():
			seg.visible = false
			continue
		var a: Vector2 = segments[i][0]
		var b: Vector2 = segments[i][1]
		if i == 0:
			# Start from where the laser is drawn while it slides along the beam.
			var along := (b - a).normalized()
			var slide := Vector2(global_position.x, global_position.z) - Vector2(get_loc())
			a += along * slide.dot(along)
		var length := a.distance_to(b)
		seg.visible = length > 0.01
		var mesh: BoxMesh = seg.mesh
		if absf(b.x - a.x) > absf(b.y - a.y):
			mesh.size = Vector3(length, BEAM_WIDTH, BEAM_WIDTH)
		else:
			mesh.size = Vector3(BEAM_WIDTH, BEAM_WIDTH, length)
		var mid := (a + b) / 2
		seg.global_transform = Transform3D(Basis.IDENTITY, Vector3(mid.x, y, mid.y))
