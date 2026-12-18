@tool

extends Node3D

@export var loc = Vector2i.ZERO

var locs: Dictionary[int, Vector2i] = {}

var turn = 0

# Moves made this run (U/D/L/R, undone moves removed). Press P to print (dev).
var move_log := ""

# How quickly the camera catches up to the player. Higher is snappier.
@export var camera_follow_speed: float = 8.0

var camera: Camera3D

# Portal the player is in and pushing sideways during plan_move, or null.
var _riding: Portal3D = null
# New quarter turns for pieces that go through a portal this move (piece ->
# turns), filled in by plan_move. See Block3D.turns.
var _turns: Dictionary = {}
var camera_offset := Vector3.ZERO

# Things an airlock closed on, by the turn key their move was saved under
# (turn - 1, like set_loc): turn -> Array of [node, group]. Destroyed blocks
# and portals are hidden and taken out of their group, so pushes, goals,
# outlines and portal pairing all skip them, but they're kept so undo can
# bring them back.
var destroyed: Dictionary = {}
# The player itself was caught in an airlock: hidden, and only undo or reset
# do anything.
var dead := false
var _mesh = null
# Why the player has lost (LoseOverlay.Reason), shown by _lose_overlay:
# crushed, suffocated or attacked by an enemy; undoing the move that lost clears it.
var lose_reason: LoseOverlay.Reason = LoseOverlay.Reason.NONE
var _lose_overlay: LoseOverlay = null
# Set once every goal is filled: input stops, and after WIN_RETURN_DELAY
# seconds the game goes back to the level select screen.
const WIN_RETURN_DELAY := 1.0
var _won := false

# Holding a direction re-issues that move every MOVE_REPEAT seconds.
const MOVE_REPEAT := 0.25
const DIRECTIONS := {"up": Vector2i.UP, "left": Vector2i.LEFT, "down": Vector2i.DOWN, "right": Vector2i.RIGHT}
const DIRECTION_LOG := {"up": "U", "left": "L", "down": "D", "right": "R"}
# The direction action being held, or "", and seconds until it repeats.
var _held_direction := ""
var _repeat_timer := 0.0

func _ready() -> void:
	locs[0] = loc
	# Portals look the player up through this group to show a preview.
	add_to_group("player")
	if Engine.is_editor_hint():
		return
	_lose_overlay = LoseOverlay.new()
	add_child(_lose_overlay)
	# Detach the child camera so it trails the player instead of being glued on.
	for child in get_children():
		if child is Camera3D:
			camera = child
			break
	if camera:
		camera_offset = camera.position
		camera.top_level = true
		camera.global_position = expand(loc, global_position.y) + camera_offset

# Dev shortcut: P prints the moves made so far, e.g. LLLRRUD.
func _unhandled_input(event: InputEvent) -> void:
	if Engine.is_editor_hint():
		return
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo and key.keycode == KEY_P:
		print("moves: ", move_log)

func _process(delta: float) -> void:
	if camera == null:
		return
	# Exponential smoothing: same feel at any frame rate.
	var weight = 1.0 - exp(-camera_follow_speed * delta)
	camera.global_position = camera.global_position.lerp(global_position + camera_offset, weight)

# Called every frame. 'delta' is the elapsed time since the previous frame.
func _physics_process(delta: float) -> void:
	var target = expand(get_loc(), global_position.y)
	# Portal jumps (and undoing them) snap instead of sliding across the map.
	if global_position.distance_to(target) > 1.5:
		global_position = target
	else:
		global_position = global_position.move_toward(target, 0.25)

	if Engine.is_editor_hint(): 
		return

	if _won:
		return

	var move = Vector2i.ZERO

	if Input.is_action_just_pressed("reset"):
		get_tree().reload_current_scene()
		return

	if Input.is_action_just_pressed("undo"):
		if turn > 0:
			move_log = move_log.substr(0, move_log.length() - 1)
			undo(turn)
			turn = turn - 1
			restore_destroyed(turn)
			for shape in get_tree().get_nodes_in_group("shapes"):
				shape.undo(turn)
			# Blocks and portals that went through a portal on their own.
			for block in get_tree().get_nodes_in_group("blocks"):
				block.undo(turn)
			for portal in get_tree().get_nodes_in_group("portals"):
				portal.undo(turn)
			Laser3D.generation += 1

	if dead:
		pass
	else:
		var action := _direction_input(delta)
		if action != "":
			turn += 1
			move += DIRECTIONS[action]
			move_log += DIRECTION_LOG[action]


	if move != Vector2i.ZERO:
		var step: Variant = player_step(move)
		if step != null:
			var plan: Variant = plan_move(step[0], step[1], step[2], step[3] if step.size() > 3 else null)
			if plan != null:
				for moved in plan:
					if moved is Block3D or moved is Portal3D:
						# A piece of a shape going through a portal on its own.
						moved.move_loc(moved.loc + plan[moved], turn - 1, _turns.get(moved, moved.turns))
					else:
						moved.set_loc(moved.get_loc() + plan[moved], turn - 1)
				set_loc(step[0])
				# Beams may have moved: laser doors re-check before crushing.
				Laser3D.generation += 1
				crush_airlocks(turn - 1)
				suffocate_enemies(turn - 1)
				check_attacked(turn - 1)
				check_suffocation(turn - 1)

	for lava in get_tree().get_nodes_in_group("lava"):
		if lava.get_loc() == loc:
			get_tree().reload_current_scene()

	var all_done = true
	for goal in get_tree().get_nodes_in_group("goals"):

		var any_in_place = false

		for block in get_tree().get_nodes_in_group("blocks"):
			if block.get_loc() == goal.get_loc() and block.get_parent().id == goal.id:
				any_in_place = true

		if !any_in_place:
			all_done = false
	
	if all_done and not _won and not get_tree().get_nodes_in_group("goals").is_empty():
		_won = true
		LevelProgress.get_progress().mark_beaten(get_tree().current_scene.scene_file_path)
		# Pause on the solved board for a second, then go back to level select.
		get_tree().create_timer(WIN_RETURN_DELAY).timeout.connect(_return_to_level_select)


# The direction action to move in this frame, or "". A fresh press moves at
# once; holding it moves again every MOVE_REPEAT seconds. If the held key is
# let go while another direction is still down, that one takes over.
func _direction_input(delta: float) -> String:
	for action in DIRECTIONS:
		if Input.is_action_just_pressed(action):
			_held_direction = action
			_repeat_timer = MOVE_REPEAT
			return action
	if _held_direction == "" or not Input.is_action_pressed(_held_direction):
		_held_direction = ""
		for action in DIRECTIONS:
			if Input.is_action_pressed(action):
				_held_direction = action
				_repeat_timer = MOVE_REPEAT
				break
		return ""
	_repeat_timer -= delta
	if _repeat_timer > 0.0:
		return ""
	_repeat_timer += MOVE_REPEAT
	return _held_direction

func _return_to_level_select() -> void:
	if is_inside_tree():
		get_tree().change_scene_to_file(LevelNav.START_SCENE)

# A portal is a cell walled on its back and sides, with the portal surface on
# its back wall; its mouth side (Portal3D.mouth_dir(), pointing out of the
# mouth) is open. Each portal cell can hold something, like any other cell.
# - From outside, the walls act like blocks of the portal's shape: moving
#   into them pushes that shape (so a portal in an Immovable is a wall).
# - Something in a portal cell pushed against the back goes through: it
#   lands in the partner portal's cell, moving out of the partner's mouth,
#   and pushes whatever was there out of that mouth.
# - Pushed out of the mouth it leaves normally; pushed sideways it pushes the
#   portal (its side wall) along and stays in it.

# Where the player ends up stepping in direction move: [cell, direction it's
# moving when it gets there], or null if it can't move that way.
func player_step(move: Vector2i) -> Variant:
	# In a portal cell, moving sideways pushes the portal along (its side wall)
	# and the player stays in it. Fourth entry: the portal being pushed.
	var here: Portal3D = portal_at(loc)
	if here != null and move != here.mouth_dir() and move != -here.mouth_dir():
		return [loc + move, move, false, here]
	var motion: Variant = piece_motion(loc, move)
	if motion == null:
		return null
	# Third entry: whether the step goes through a portal's back.
	return [loc + motion[0], motion[1], motion[0] != move]

# How a piece at cell moves when pushed in direction dir: [offset, direction
# it's moving afterwards], or null if it can't. Only differs from [dir, dir]
# for a piece in a portal cell.
# exclude: the piece's own shape (its own portals don't count).
# moving: shapes already moving this turn; their portals carry the piece along.
func piece_motion(cell: Vector2i, dir: Vector2i, exclude = null, moving: Dictionary = {}) -> Variant:
	var portal: Portal3D = portal_at(cell, exclude, moving)
	if portal == null or dir == portal.mouth_dir():
		return [dir, dir]
	if dir == -portal.mouth_dir():
		var partner: Portal3D = partner_of(portal)
		if partner == null:
			return null
		return [partner.get_loc() - cell, partner.mouth_dir()]
	return null

# Works out the player moving into cell dest going direction dir. Returns
# shape -> offset for every shape that moves, or null if the push is blocked.
# riding: a portal the player is in and pushing sideways (it moves with them).
func plan_move(dest: Vector2i, dir: Vector2i, through_portal: bool = false, riding: Portal3D = null) -> Variant:
	# Each entry is [cell, direction, direct, through]: something is moving into
	# cell going that direction. The first is the player's own step, so whatever
	# it hits is pushed directly by the player; everything after is indirect.
	# through (optional) marks something arriving through a portal's back.
	var queue = [[dest, dir, true, through_portal]]
	var offsets = {}
	_riding = riding
	_turns = {}
	if riding != null:
		if !push_shape(riding.get_parent(), dir, true, dest, offsets, queue, riding):
			return null
	var i = 0
	while i < queue.size():
		var cell: Vector2i = queue[i][0]
		var d: Vector2i = queue[i][1]
		var direct: bool = queue[i][2]
		var through: bool = queue[i].size() > 3 and queue[i][3]
		i += 1

		var portal: Portal3D = portal_at(cell)
		var host = null
		if portal != null and !offsets.has(portal.get_parent()):
			if !through and d != -portal.mouth_dir():
				# Back or side wall from outside: a block of the portal's shape.
				if !push_shape(portal.get_parent(), d, direct, dest, offsets, queue, portal):
					return null
				continue
			# Through the mouth (or the back, from the partner): whatever is in
			# the cell gets pushed.
			host = portal.get_parent()

		var hit: Variant = occupant_piece_at(cell, host)
		# A piece with an entry of its own is already leaving (through a
		# portal), so it isn't in the way.
		if hit == null or offsets.has(hit.get_parent()) or offsets.has(hit):
			continue
		if !push_shape(hit.get_parent(), d, direct, dest, offsets, queue, hit):
			return null
	return offsets

# Pushes shape and queues pushes for where its pieces land. hit is the piece
# that was pushed, going direction d; every other piece moves the way
# piece_dirs works out. A piece pushed into a portal's back comes out of the
# partner's mouth on its own. Pieces moving other than d get an entry of their
# own in offsets (their extra offset on top of the shape's, which is d).
# Returns false if that blocks the whole move.
func push_shape(shape, d: Vector2i, direct: bool, dest: Vector2i, offsets: Dictionary, queue: Array, hit = null) -> bool:
	if !(shape is ShapeThreeD):
		print('hit immovable!')
		return false
	if shape is PlayerOnlyShape and !direct:
		print('hit player-only shape indirectly!')
		return false
	offsets[shape] = d
	var dirs: Dictionary = piece_dirs(shape, d, hit)
	for piece in pieces(shape):
		var pd: Vector2i = dirs[piece]
		if piece is Portal3D:
			# A portal can itself be inside another portal pair.
			var through: Variant = piece_motion(piece.get_loc(), pd, shape, offsets)
			if through == null:
				return false
			if through[0] == pd:
				if pd != d:
					offsets[piece] = pd - d
				if !carry_portal(piece, pd, dest, offsets, queue):
					return false
			else:
				offsets[piece] = through[0] - d
				_turns[piece] = (piece.turns + turns_between(pd, through[1])) % 4
				var exit_cell: Vector2i = piece.get_loc() + through[0]
				if exit_cell == dest:
					return false
				queue.push_back([exit_cell, through[1], false, true])
			continue
		var motion: Variant = piece_motion(piece.get_loc(), pd, shape, offsets)
		if motion == null:
			# Pushed sideways in a portal cell: it pushes the portal along.
			var host: Portal3D = portal_at(piece.get_loc(), shape, offsets)
			if host == null or pd == host.mouth_dir() or pd == -host.mouth_dir():
				return false
			if !push_shape(host.get_parent(), pd, false, dest, offsets, queue, host):
				return false
			motion = [pd, pd]
		if motion[0] != d or motion[1] != pd:
			if !(piece is Block3D):
				return false
			offsets[piece] = motion[0] - d
			if motion[1] != pd:
				# Only lasers care which way a block faces.
				_turns[piece] = (piece.turns + turns_between(pd, motion[1])) % 4
		var target: Vector2i = piece.get_loc() + motion[0]
		if target == dest:
			return false  # Would land where the player is stepping.
		queue.push_back([target, motion[1], false, motion[0] != pd])
	return true

# Which way each piece of shape moves when hit is pushed going direction d
# (piece -> direction). Portals change the grid's topology: the back of a
# portal's cell leads into its partner's cell, coming out of the partner's
# mouth. Worked out fresh for every push from where the pieces are now
# (nothing is remembered from earlier pushes), spreading out from hit
# through the shape:
# - pieces side by side move the same way, unless a portal wall is between;
# - from a piece in a portal's cell to a piece in the partner's cell, a push
#   going straight into or out of the portal turns to match the partner (so
#   a shape streams through the pair); a push across the mouth doesn't turn
#   (Sam, 2026-12-11);
# - pieces not joined to hit at all (a shape that has come apart through a
#   portal) move the way hit does (Sam, 2026-12-12).
func piece_dirs(shape, d: Vector2i, hit) -> Dictionary:
	var all: Array = pieces(shape)
	var dirs := {}
	var todo := []
	if hit != null and all.has(hit):
		dirs[hit] = d
		todo.push_back(hit)
	while !todo.is_empty():
		var p = todo.pop_front()
		var cell: Vector2i = p.get_loc()
		var portal: Portal3D = portal_at(cell, shape)
		var partner: Portal3D = partner_of(portal) if portal != null else null
		for q in all:
			if dirs.has(q):
				continue
			var qcell: Vector2i = q.get_loc()
			var step: Vector2i = qcell - cell
			if abs(step.x) + abs(step.y) == 1 and !walled(cell, qcell, shape):
				dirs[q] = dirs[p]
			elif partner != null and partner.get_loc() == qcell:
				var pd: Vector2i = dirs[p]
				var n: Vector2i = portal.mouth_dir()
				if pd == n or pd == -n:
					pd = turned(pd, turns_between(-n, partner.mouth_dir()))
				dirs[q] = pd
			else:
				continue
			todo.push_back(q)
	for q in all:
		if !dirs.has(q):
			dirs[q] = d
	return dirs

# Whether a portal wall (of a portal not in shape) stands between the
# neighbouring cells a and b: a portal's cell is only open on its mouth side.
func walled(a: Vector2i, b: Vector2i, shape) -> bool:
	var pa: Portal3D = portal_at(a, shape)
	if pa != null and b - a != pa.mouth_dir():
		return true
	var pb: Portal3D = portal_at(b, shape)
	return pb != null and a - b != pb.mouth_dir()

# A portal moving by d with its shape. Seen from the portal, everything else
# moves the other way, so:
# - Mouth first: whatever is just ahead ends up in the portal cell (it stays
#   put). Whatever was already in the cell meets the back and goes through
#   into the partner's cell, pushing what's there out of the partner's mouth.
# - Back first: it pushes what's ahead, and whatever was in the cell stays
#   put, left in front of the mouth.
# - Side first: it pushes what's ahead and carries whatever is inside along,
#   pushing the whole shape that belongs to.
# A block inside that moves without its shape gets its own entry in offsets.
# Returns false if that blocks the whole move.
func carry_portal(portal: Portal3D, d: Vector2i, dest: Vector2i, offsets: Dictionary, queue: Array) -> bool:
	var cell: Vector2i = portal.get_loc()
	var ahead: Vector2i = cell + d
	if ahead == dest and portal != _riding:
		return false  # Would land where the player is stepping.
	var n: Vector2i = portal.mouth_dir()
	var inside: Block3D = block_at(cell)
	if inside != null and (offsets.has(inside.get_parent()) or offsets.has(inside)):
		inside = null  # Already moving, with its own shape or on its own.
	var partner: Portal3D = partner_of(portal)

	if d == n:
		var ahead_shape: Variant = occupant_at(ahead)
		var swallow: bool = ahead_shape != null and !offsets.has(ahead_shape)
		if swallow and !(ahead_shape is ShapeThreeD):
			return false
		if inside != null:
			if partner == null:
				return false
			# Into the partner's cell (where the partner will be after this move).
			var pmove: Variant = portal_motion(partner, offsets)
			var partner_cell: Vector2i = partner.get_loc()
			if pmove != null:
				partner_cell += pmove
			if partner_cell == dest:
				return false
			offsets[inside] = partner_cell - inside.get_loc()
			_turns[inside] = (inside.turns + turns_between(-n, partner.mouth_dir())) % 4
			if pmove == null:
				queue.push_back([partner_cell, partner.mouth_dir(), false, true])
			elif !push_out(inside.get_parent(), partner, pmove, dest, offsets, queue):
				return false
		if !swallow:
			queue.push_back([ahead, d, false])
	elif d == -n:
		queue.push_back([ahead, d, false])
	else:
		queue.push_back([ahead, d, false])
		if inside != null and partner != null and portal_motion(partner, offsets) == partner.mouth_dir():
			var other: Block3D = block_at(partner.get_loc())
			if other != null and other.get_parent() == inside.get_parent():
				# The partner is moving onto the rest of this shape, which
				# streams through it (see push_out): left to the partner.
				inside = null
		if inside != null:
			# Carried along: the whole shape the block belongs to moves too.
			if !push_shape(inside.get_parent(), d, false, dest, offsets, queue, inside):
				return false
	return true

# Where portal moves this turn (its shape's offset plus its own), or null if
# it stays put.
func portal_motion(portal: Portal3D, offsets: Dictionary) -> Variant:
	if !offsets.has(portal.get_parent()):
		return null
	return offsets[portal.get_parent()] + offsets.get(portal, Vector2i.ZERO)

# The portal pair moves together (partner by pmove) and a block of shape went
# into the other portal's mouth. Seen from the pair, which stands still, the
# shape streams in by one cell: the part of it already in partner's cell (and
# anything of it joined on beyond the mouth) comes one step out of partner's
# mouth, besides moving with partner (Sam 2026-12-13, level 9
# RRRRRLDDDDRUUUU).
func push_out(shape, partner: Portal3D, pmove: Vector2i, dest: Vector2i, offsets: Dictionary, queue: Array) -> bool:
	var out := []
	for piece in pieces(shape):
		if piece.get_loc() == partner.get_loc() and !offsets.has(piece):
			out.push_back(piece)
	var i := 0
	while i < out.size():
		var cell: Vector2i = out[i].get_loc()
		i += 1
		for piece in pieces(shape):
			if out.has(piece) or offsets.has(piece):
				continue
			var step: Vector2i = piece.get_loc() - cell
			if abs(step.x) + abs(step.y) == 1 and !walled(cell, piece.get_loc(), shape):
				out.push_back(piece)
	var m: Vector2i = partner.mouth_dir()
	for piece in out:
		if !(piece is Block3D):
			return false
		var target: Vector2i = piece.get_loc() + pmove + m
		if target == dest:
			return false
		offsets[piece] = pmove + m
		queue.push_back([target, m, false])
	return true

# Airlocks (and laser doors) that this move closed destroy whatever is in their
# cell: blocks and portals of other shapes, and the player. airlock.locked still
# holds the state from before the move (they update it in their own
# _physics_process).
func crush_airlocks(key: int) -> void:
	for airlock in get_tree().get_nodes_in_group("airlocks") + get_tree().get_nodes_in_group("laser_doors"):
		if airlock.locked or !airlock.would_lock():
			continue
		var cell: Vector2i = airlock.get_loc()
		for group in ["blocks", "portals"]:
			for node in get_tree().get_nodes_in_group(group):
				if node.get_loc() == cell and node.get_parent() != airlock.get_parent():
					destroy(node, group, key)
		if loc == cell and !dead:
			destroy(self, "player", key)

# "Outer space" for suffocation: if the player has an open path to this cell,
# the air is gone and they die.
const OUTER_SPACE := Vector2i(1000, 1000)

# Kills the player (undoably, like being crushed) if they have a path to
# OUTER_SPACE after this move.
func check_suffocation(key: int) -> void:
	if !dead and has_path_to_space():
		destroy(self, "player", key, LoseOverlay.Reason.SUFFOCATED)

# Active enemies with a path to OUTER_SPACE after this move suffocate: they're
# destroyed just like a crushed block (Sam, 2026-12-18), so undo brings them
# back.
func suffocate_enemies(key: int) -> void:
	for enemy in get_tree().get_nodes_in_group("enemies"):
		if enemy.active() and has_path_to_space(enemy.get_loc()):
			print("suffocated ", enemy.name)
			destroy(enemy, "blocks", key)

# Kills the player ("Attacked") if they're side by side with an active enemy
# after this move. A portal wall between them keeps the player safe.
func check_attacked(key: int) -> void:
	if dead:
		return
	for enemy in get_tree().get_nodes_in_group("enemies"):
		if !enemy.active():
			continue
		var cell: Vector2i = enemy.get_loc()
		var step: Vector2i = cell - loc
		if abs(step.x) + abs(step.y) == 1 and !walled(loc, cell, null):
			destroy(self, "player", key, LoseOverlay.Reason.ATTACKED)
			return

# Whether air can get from cell from (the player's by default) to OUTER_SPACE, moving between
# side-by-side cells. Blocks, closed airlocks and closed laser doors fill
# their cell; portal cells are walled on all but their mouth side (walled()).
# Air doesn't go through portals. Airlocks and laser doors are read through
# would_lock(), as they haven't updated `locked` for this move yet.
#
# A* runs on the bounding box of everything on the board plus a one-cell
# empty border. Nothing is outside that box, so reaching the border is the
# same as reaching OUTER_SPACE: the target is the border cell nearest it.
func has_path_to_space(from: Vector2i = loc) -> bool:
	var solid := {}
	var cells: Array[Vector2i] = [from, loc, OUTER_SPACE]
	for block in get_tree().get_nodes_in_group("blocks"):
		solid[block.get_loc()] = true
	for door in get_tree().get_nodes_in_group("airlocks") + get_tree().get_nodes_in_group("laser_doors"):
		if door.would_lock():
			solid[door.get_loc()] = true
		cells.push_back(door.get_loc())
	var portal_cells := {}
	for portal in get_tree().get_nodes_in_group("portals"):
		portal_cells[portal.get_loc()] = true
		cells.push_back(portal.get_loc())
	cells.append_array(solid.keys())
	# Bounding box without OUTER_SPACE, then grown by the border.
	var rect := Rect2i(from, Vector2i.ONE)
	for cell in cells:
		if cell != OUTER_SPACE:
			rect = rect.expand(cell)
	rect = rect.grow(1)
	rect.size += Vector2i.ONE
	var target := Vector2i(
		clampi(OUTER_SPACE.x, rect.position.x, rect.end.x - 1),
		clampi(OUTER_SPACE.y, rect.position.y, rect.end.y - 1))

	# Portal walls block the edge between two cells rather than a cell, which
	# AStarGrid2D can't express, so give each cell a 2x2 block of nodes: node
	# (2x, 2y) is the cell, (2x+1, 2y) / (2x, 2y+1) the edge to its right /
	# below one, and (2x+1, 2y+1) is always solid.
	var astar := AStarGrid2D.new()
	astar.region = Rect2i(rect.position * 2, rect.size * 2)
	astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	astar.update()
	for x in range(rect.position.x, rect.end.x):
		for y in range(rect.position.y, rect.end.y):
			var cell := Vector2i(x, y)
			var node := cell * 2
			astar.set_point_solid(node + Vector2i.ONE)
			if solid.has(cell) and cell != from:
				astar.set_point_solid(node)
			for dir in [Vector2i.RIGHT, Vector2i.DOWN]:
				var next: Vector2i = cell + dir
				if !rect.has_point(next) or (portal_cells.has(cell) or portal_cells.has(next)) and walled(cell, next, null):
					astar.set_point_solid(node + dir)
	return !astar.get_id_path(from * 2, target * 2).is_empty()

func destroy(node: Node3D, group: String, key: int, reason := LoseOverlay.Reason.CRUSHED) -> void:
	print("destroyed ", node.name)
	if !destroyed.has(key):
		destroyed[key] = []
	destroyed[key].push_back([node, group])
	if node == self:
		# Hide the mesh only: hiding the node would hide the camera too.
		dead = true
		set_lose_reason(reason)
		_mesh = get("mesh")
		set("mesh", null)
		return
	node.visible = false
	node.remove_from_group(group)

func restore_destroyed(key: int) -> void:
	if !destroyed.has(key):
		return
	for entry in destroyed[key]:
		var node: Node3D = entry[0]
		if node == self:
			dead = false
			set_lose_reason(LoseOverlay.Reason.NONE)
			set("mesh", _mesh)
			continue
		node.visible = true
		node.add_to_group(entry[1])
	destroyed.erase(key)

func set_lose_reason(reason: LoseOverlay.Reason) -> void:
	lose_reason = reason
	if _lose_overlay:
		_lose_overlay.show_reason(reason)

# v turned clockwise by k quarter turns (Up -> Right -> Down -> Left).
func turned(v: Vector2i, k: int) -> Vector2i:
	for i in posmod(k, 4):
		v = Vector2i(-v.y, v.x)
	return v

# Quarter turns that take direction a to direction b (both unit directions).
func turns_between(a: Vector2i, b: Vector2i) -> int:
	return posmod(Portal3D.MOUTH_DIRS.find(b) - Portal3D.MOUTH_DIRS.find(a), 4)

# The block in cell, or null.
func block_at(cell: Vector2i) -> Block3D:
	for block in get_tree().get_nodes_in_group("blocks"):
		if block.get_loc() == cell:
			return block
	return null

# The pieces of a shape that take up a cell.
func pieces(shape) -> Array:
	var result = []
	for piece in shape.get_children():
		if piece is Block3D or piece is Portal3D:
			# Destroyed pieces have left their group.
			if piece.is_in_group("blocks") or piece.is_in_group("portals"):
				result.push_back(piece)
		elif (piece is Airlock3D or piece is LaserDoor3D) and piece.locked:
			result.push_back(piece)
	return result

# The shape owning the block or locked airlock in cell, or null. With host
# (the shape of a portal at cell), portals of other shapes count too: what's
# inside that portal. Otherwise portals are ignored.
func occupant_at(cell: Vector2i, host = null) -> Variant:
	var piece: Variant = occupant_piece_at(cell, host)
	if piece == null:
		return null
	return piece.get_parent()

# Like occupant_at, but the piece itself (block, locked airlock, closed laser
# door or portal).
func occupant_piece_at(cell: Vector2i, host = null) -> Variant:
	for block in get_tree().get_nodes_in_group("blocks"):
		if block.get_loc() == cell:
			return block
	for airlock in get_tree().get_nodes_in_group("airlocks"):
		if airlock.locked and airlock.get_loc() == cell:
			return airlock
	for door in get_tree().get_nodes_in_group("laser_doors"):
		if door.locked and door.get_loc() == cell:
			return door
	if host != null:
		for portal in get_tree().get_nodes_in_group("portals"):
			if portal.get_loc() == cell and portal.get_parent() != host:
				return portal
	return null

# The portal at cell, or null, ignoring portals of exclude and of shapes in moving. If a portal is
# inside another one there are two; the one whose shape has more pieces is
# taken to be the outer one.
func portal_at(cell: Vector2i, exclude = null, moving: Dictionary = {}) -> Portal3D:
	var found: Portal3D = null
	var found_size := -1
	for portal in get_tree().get_nodes_in_group("portals"):
		if portal.get_loc() == cell and portal.get_parent() != exclude and !moving.has(portal.get_parent()):
			var size: int = portal.get_parent().get_child_count()
			if size > found_size:
				found = portal
				found_size = size
	return found

# The portal paired with portal (same id), or null.
func partner_of(portal: Portal3D) -> Portal3D:
	var partners: Array = portal.partners()
	if partners.is_empty():
		return null
	return partners[0]

func get_loc():
	return loc

func set_loc(new_loc: Vector2i):
	print("setting ", turn, " to ", new_loc)
	locs[turn] = loc
	loc = new_loc

func undo(new_turn):
	print("undoing ", new_turn)
	if locs.has(new_turn):
		loc = locs[new_turn]
		locs.erase(new_turn)

func expand(v: Vector2i, y: float) -> Vector3:
	return Vector3(v.x, y, v.y)
