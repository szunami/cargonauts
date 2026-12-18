extends Node
## Autoload: compiles the levels' shaders once, behind the start screen, and keeps
## them alive so that loading a level doesn't compile them again.
##
## The web build (Compatibility renderer, WebGL) compiles a shader the first time
## something that uses it is drawn, and throws it away once nothing uses it.
## Every scene change frees the old level, so without this each level load pays
## again for the same shaders (starfield, planet, sky, block materials, shadows).
## On slow GPUs and on Windows browsers (which translate WebGL through ANGLE)
## that can take several seconds.

const LEVELS_DIR := "res://3d/levels/1_playtest"

## How many frames the hidden copies of the levels are drawn for.
const WARMUP_FRAMES := 3

## The loaded level scenes. Holding them keeps their materials and shaders, and
## so the compiled GPU programs, alive across scene changes.
var _scenes: Array[PackedScene] = []


func _ready() -> void:
	# The main scene isn't in the tree yet when autoloads are ready.
	await get_tree().process_frame
	var current := get_tree().current_scene
	# Only from the start screen, so running a single level from the editor stays quick.
	if current == null or current.scene_file_path != LevelNav.START_SCENE:
		return
	# Let the start screen draw before the page blocks on loading and compiling.
	await get_tree().process_frame
	await get_tree().process_frame
	await _warm_up()


func _warm_up() -> void:
	# An offscreen viewport with its own world: nothing here shows on screen or
	# touches the real scene, but it is still rendered, which compiles the shaders.
	var viewport := SubViewport.new()
	viewport.size = Vector2i(320, 180)
	viewport.own_world_3d = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)

	var have_environment := false
	for file in ResourceLoader.list_directory(LEVELS_DIR):
		if not file.ends_with(".tscn"):
			continue
		var scene := load(LEVELS_DIR.path_join(file)) as PackedScene
		if scene == null:
			continue
		_scenes.append(scene)
		var level := scene.instantiate()
		# Draw-only copy: no gameplay code, so nothing reacts to input or
		# marks levels beaten (groups are left below, after the warm-up).
		_strip_scripts(level)
		# One WorldEnvironment per world is enough (they're all the same setup).
		for env in level.find_children("*", "WorldEnvironment", true, false):
			if have_environment:
				env.free()
			have_environment = true
		level.process_mode = Node.PROCESS_MODE_DISABLED
		viewport.add_child(level)
		# The copy has no scripts, so blocks don't set up their stencil
		# outlines: warm those shaders up separately.
		Block3D.warm_up_stencil(level)
		# Stripping scripts doesn't take nodes out of the groups saved in the
		# scene ("blocks", "goals", ...). This copy is in the same SceneTree,
		# so the real level's get_nodes_in_group() would find these script-less
		# nodes (e.g. Player calling get_loc() on a bare MeshInstance3D).
		# Done after warm_up_stencil, which finds the blocks by their group.
		_leave_groups(level)

	for i in WARMUP_FRAMES:
		await get_tree().process_frame
	viewport.queue_free()


func _strip_scripts(node: Node) -> void:
	node.set_script(null)
	for child in node.get_children(true):
		_strip_scripts(child)


func _leave_groups(node: Node) -> void:
	for group in node.get_groups():
		# Skip Godot's internal groups (viewports, cameras, ...).
		if not String(group).begins_with("_"):
			node.remove_from_group(group)
	for child in node.get_children(true):
		_leave_groups(child)
