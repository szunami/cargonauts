@tool
extends Node3D
## Planet-style atmosphere glow for a Label3D. Add this node as a child of the
## Label3D. Label3D can't take a custom material, so this renders a copy of the
## label into a SubViewport and draws the glow (label_atmosphere.gdshader) on a
## quad over the label. Nothing it builds is saved into the scene.

const SHADER := preload("res://3d/core/label_atmosphere.gdshader")
const OWN_WORLD_Z := 10.0

@export var glow_color := Color(0.45, 0.65, 1.0, 1.0):
	set(v): glow_color = v; _push_params()
@export_range(0.0, 4.0, 0.01) var glow_strength := 0.35:
	set(v): glow_strength = v; _push_params()
## Glow width, in the label's local units (same as the label's size).
@export_range(0.01, 20.0, 0.01) var atmosphere_width := 1.5:
	set(v): atmosphere_width = v; _queue_rebuild()
@export_range(0.1, 8.0, 0.01) var falloff := 2.0:
	set(v): falloff = v; _push_params()
## How much haze shows over the letters themselves.
@export_range(0.0, 1.0, 0.01) var text_haze := 0.4:
	set(v): text_haze = v; _push_params()
## Width in pixels of the offscreen render of the label.
@export_range(128, 4096, 1) var resolution := 1024:
	set(v): resolution = v; _queue_rebuild()
## Draw the glow on top of everything (e.g. in front of the planet), like
## Label3D's own "No Depth Test" flag. Also draws it after other see-through
## things such as the planet's atmosphere.
@export var no_depth_test := false:
	set(v): no_depth_test = v; _apply_depth_mode()

var _viewport: SubViewport
var _copy: Label3D
var _camera: Camera3D
var _quad: MeshInstance3D
var _material: ShaderMaterial
var _radius_uv := Vector2(0.05, 0.2)
var _signature := ""
var _rebuild_queued := false

func _ready() -> void:
	_viewport = SubViewport.new()
	_viewport.own_world_3d = true
	_viewport.transparent_bg = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_viewport, false, Node.INTERNAL_MODE_FRONT)
	_copy = Label3D.new()
	_viewport.add_child(_copy)
	_camera = Camera3D.new()
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.keep_aspect = Camera3D.KEEP_HEIGHT
	_viewport.add_child(_camera)

	_quad = MeshInstance3D.new()
	_quad.mesh = QuadMesh.new()
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_quad, false, Node.INTERNAL_MODE_FRONT)
	_apply_depth_mode()
	_queue_rebuild()

func _process(_delta: float) -> void:
	# Follow edits to the label (text, font, size...) live in the editor.
	var label := get_parent() as Label3D
	if label and _label_signature(label) != _signature:
		_queue_rebuild()

func _label_signature(l: Label3D) -> String:
	return str([l.text, l.font, l.font_size, l.pixel_size, l.offset, l.outline_size,
		l.horizontal_alignment, l.vertical_alignment, l.line_spacing, l.width,
		l.autowrap_mode, l.uppercase, l.get_aabb()])

func _queue_rebuild() -> void:
	if _rebuild_queued or _viewport == null:
		return
	_rebuild_queued = true
	_rebuild.call_deferred()

func _rebuild() -> void:
	_rebuild_queued = false
	var label := get_parent() as Label3D
	if label == null:
		push_warning("LabelAtmosphere must be a child of a Label3D")
		return
	_signature = _label_signature(label)

	# Copy only the properties that shape the text; render it plain white.
	for p in ["text", "font", "font_size", "pixel_size", "offset", "outline_size",
			"horizontal_alignment", "vertical_alignment", "line_spacing", "width",
			"autowrap_mode", "uppercase"]:
		_copy.set(p, label.get(p))
	_copy.modulate = Color.WHITE
	_copy.outline_modulate = Color.WHITE
	_copy.double_sided = true

	var box := label.get_aabb()
	var size := Vector2(box.size.x, box.size.y) + Vector2.ONE * atmosphere_width * 2.0
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var centre := Vector2(box.position.x + box.size.x * 0.5, box.position.y + box.size.y * 0.5)

	_viewport.size = Vector2i(resolution, maxi(1, roundi(resolution * size.y / size.x)))
	_camera.size = size.y
	_camera.position = Vector3(centre.x, centre.y, OWN_WORLD_Z)
	_camera.far = OWN_WORLD_Z * 2.0

	(_quad.mesh as QuadMesh).size = size
	_quad.position = Vector3(centre.x, centre.y, 0.0)
	_radius_uv = Vector2(atmosphere_width / size.x, atmosphere_width / size.y)
	_material.set_shader_parameter("radius_uv", _radius_uv)

func _push_params() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("glow_color", glow_color)
	_material.set_shader_parameter("glow_strength", glow_strength)
	_material.set_shader_parameter("falloff", falloff)
	_material.set_shader_parameter("text_haze", text_haze)

static var _no_depth_shader: Shader

func _apply_depth_mode() -> void:
	if _quad == null:
		return
	# Swapping the shader on a material that's already in use doesn't move it
	# out of the depth-tested pass, so build a fresh material each time.
	_material = ShaderMaterial.new()
	if no_depth_test:
		if _no_depth_shader == null:
			_no_depth_shader = Shader.new()
			_no_depth_shader.code = SHADER.code.replace("render_mode blend_add,", "render_mode blend_add, depth_test_disabled,")
		_material.shader = _no_depth_shader
		# Planet atmosphere uses render_priority 1; draw after it.
		_material.render_priority = 2
	else:
		_material.shader = SHADER
	_material.set_shader_parameter("text_tex", _viewport.get_texture())
	_material.set_shader_parameter("radius_uv", _radius_uv)
	_quad.material_override = _material
	_push_params()
