@tool

extends Block3D
class_name Receiver3D

# A block that lights up while a laser with the same id shines on it (from any
# side). It's a normal block of its shape otherwise. Laser doors open when
# every receiver with their receiver_id is lit. See Laser3D and LaserDoor3D.

@export var laser_id := 1

var _lens: MeshInstance3D
var _lens_material: StandardMaterial3D

func _ready() -> void:
	super._ready()
	_lens_material = StandardMaterial3D.new()
	_lens_material.emission_enabled = true
	_lens = MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.18
	torus.outer_radius = 0.34
	_lens.mesh = torus
	_lens.material_override = _lens_material
	_lens.position = Vector3(0, 0.52, 0)
	add_child(_lens, false, Node.INTERNAL_MODE_BACK)

# Whether a laser with this receiver's id is hitting it right now.
func receiving() -> bool:
	if !is_in_group("blocks"):
		return false  # Destroyed.
	for laser in get_tree().get_nodes_in_group("lasers"):
		if laser.laser_id == laser_id and laser.trace().hit == self:
			return true
	return false

func _physics_process(delta: float) -> void:
	super(delta)
	if _lens_material == null:
		return
	var color: Color = Events.colors[posmod(laser_id, Events.colors.size())]
	var lit := receiving()
	_lens_material.albedo_color = color if lit else color.darkened(0.6)
	_lens_material.emission = color
	_lens_material.emission_energy_multiplier = 2.0 if lit else 0.0
