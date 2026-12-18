@tool

extends Block3D
class_name Enemy3D

# A block that kills the player ("Attacked") if the player ends a move next to
# it (side by side, not across a portal wall). Otherwise it's a normal block of
# its shape: pushed, crushed by airlocks and laser doors, and it fills its cell
# for air.
# An enemy with an open path to outer space after a move suffocates (same rule
# as the player, see player.gd has_path_to_space) and is destroyed like a
# crushed block (undo brings it back).

const EYE_COLOR := Color(1.0, 0.1, 0.05)

var _eye_material: StandardMaterial3D

func _ready() -> void:
	super._ready()
	_eye_material = StandardMaterial3D.new()
	_eye_material.albedo_color = EYE_COLOR
	_eye_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	for x in [-0.2, 0.2]:
		var eye := MeshInstance3D.new()
		var sphere := SphereMesh.new()
		sphere.radius = 0.12
		sphere.height = 0.12
		eye.mesh = sphere
		eye.material_override = _eye_material
		eye.position = Vector3(x, 0.5, 0.1)
		add_child(eye, false, Node.INTERNAL_MODE_BACK)

# Whether it can attack: not destroyed (crushed or suffocated).
func active() -> bool:
	return is_in_group("blocks") and is_in_group("enemies")
