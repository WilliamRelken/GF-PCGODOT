extends Node3D
## Forest test scene: one square kilometre of hilly ground, covered at run time
## by graph_forest_test.tres through a LoomWorld3D. Trees are generated per
## 64 m cell, rocks and bushes per 32 m cell, grass per 16 m cell, each within
## its own distance of the camera.
##
## Controls: W A S D to move, Shift to run, hold the right mouse button to look,
## F to switch between walking and flying, Esc to quit.
##
## Benchmark: start the scene with the environment variable FOREST_BENCH set to
## a number of seconds. The camera then follows a fixed route for that long and
## the scene prints frame times, generation times and instance counts, and
## quits. FOREST_SHOT=<file.png> also saves a picture at the end, taken from
## above the trees.

const WORLD_SIZE := 1024
const CHUNK := 64
## Metres between the vertices of the drawn ground.
const GROUND_STEP := 2
const EYE_HEIGHT := 1.8

@export var terrain_seed : int = 7
@export var hill_height : float = 46.0
@export var walk_speed : float = 5.0
@export var run_speed : float = 14.0
## Metres per second along the benchmark route.
@export var route_speed : float = 12.0
@export var route_radius : float = 260.0

@onready var world : LoomWorld3D = $LoomWorld3D
@onready var camera : Camera3D = $Camera3D
@onready var overlay : Label = $Overlay/Label

var _heights := PackedFloat32Array()
var _flying := false
var _yaw := 0.0
var _pitch := 0.0

# Benchmark state.
var _bench_seconds := 0.0
var _bench_started := false
var _route_angle := 0.0
var _frame_ms := PackedFloat32Array()
var _tick_ms := PackedFloat32Array()
var _cells_done := 0
var _last_usec := 0
var _fill_usec := 0
var _start_usec := 0
var _peak := {}
var _overlay_wait := 0.0
var _passes_at_start := 0

func _ready() -> void:
	_bench_seconds = float(OS.get_environment("FOREST_BENCH")) if OS.has_environment("FOREST_BENCH") else 0.0
	var t := Time.get_ticks_usec()
	_build_heights()
	_build_collision()
	_build_ground()
	print("FOREST terrain built in %.0f ms" % ((Time.get_ticks_usec() - t) / 1000.0))
	camera.position = _on_ground(Vector3(route_radius, 0.0, 0.0))
	_yaw = PI
	camera.rotation = Vector3(_pitch, _yaw, 0.0)
	# The world is ticked from here, so the time it takes can be measured.
	world.cell_generated.connect(func(_level, _coord): _cells_done += 1)
	world.generation_mode = LoomWorld3D.GenerationMode.Runtime
	world.set_process(false)
	_start_usec = Time.get_ticks_usec()
	_last_usec = _start_usec

# --- Ground ------------------------------------------------------------------------------

func _build_heights() -> void:
	var hills := FastNoiseLite.new()
	hills.seed = terrain_seed
	hills.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	hills.fractal_type = FastNoiseLite.FRACTAL_FBM
	hills.fractal_octaves = 5
	hills.frequency = 0.0022
	var side := WORLD_SIZE + 1
	_heights.resize(side * side)
	for z in side:
		for x in side:
			var h := hills.get_noise_2d(x, z)
			# Wider valley floors, steeper upper slopes.
			_heights[z * side + x] = hill_height * (h + 0.35 * h * absf(h))

## Ground height at a world position (bilinear, as the collision shape reads it).
func height_at(x : float, z : float) -> float:
	var side := WORLD_SIZE + 1
	var fx := clampf(x + WORLD_SIZE * 0.5, 0.0, WORLD_SIZE - 0.001)
	var fz := clampf(z + WORLD_SIZE * 0.5, 0.0, WORLD_SIZE - 0.001)
	var ix := int(fx)
	var iz := int(fz)
	var tx := fx - ix
	var tz := fz - iz
	var a := lerpf(_heights[iz * side + ix], _heights[iz * side + ix + 1], tx)
	var b := lerpf(_heights[(iz + 1) * side + ix], _heights[(iz + 1) * side + ix + 1], tx)
	return lerpf(a, b, tz)

func _on_ground(p : Vector3) -> Vector3:
	return Vector3(p.x, height_at(p.x, p.z) + EYE_HEIGHT, p.z)

func _build_collision() -> void:
	var shape := HeightMapShape3D.new()
	shape.map_width = WORLD_SIZE + 1
	shape.map_depth = WORLD_SIZE + 1
	shape.map_data = _heights
	var body := StaticBody3D.new()
	body.name = "Ground"
	var collider := CollisionShape3D.new()
	collider.name = "Heights"
	collider.shape = shape
	# The graph's Get Surface Data node reads the ground from this group.
	collider.add_to_group("forest_ground")
	body.add_child(collider)
	add_child(body)
	move_child(body, 0)

## What the ground is drawn with; a scene that extends this one may give its own.
func _ground_material() -> Material:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 1.0
	return material

func _build_ground() -> void:
	var material := _ground_material()
	var holder := Node3D.new()
	holder.name = "GroundMeshes"
	add_child(holder)
	var per_side := CHUNK / GROUND_STEP + 1
	var half := WORLD_SIZE * 0.5
	var soil := Color(0.17, 0.2, 0.09)
	var stone := Color(0.36, 0.35, 0.33)
	for cz in WORLD_SIZE / CHUNK:
		for cx in WORLD_SIZE / CHUNK:
			var verts := PackedVector3Array()
			var normals := PackedVector3Array()
			var colors := PackedColorArray()
			var indices := PackedInt32Array()
			verts.resize(per_side * per_side)
			normals.resize(per_side * per_side)
			colors.resize(per_side * per_side)
			for j in per_side:
				for i in per_side:
					var x := float(cx * CHUNK + i * GROUND_STEP) - half
					var z := float(cz * CHUNK + j * GROUND_STEP) - half
					var normal := Vector3(height_at(x - 1.0, z) - height_at(x + 1.0, z), 2.0, height_at(x, z - 1.0) - height_at(x, z + 1.0)).normalized()
					var at := j * per_side + i
					verts[at] = Vector3(x, height_at(x, z), z)
					normals[at] = normal
					colors[at] = soil.lerp(stone, smoothstep(0.86, 0.7, normal.y))
			for j in per_side - 1:
				for i in per_side - 1:
					var a := j * per_side + i
					indices.append_array(PackedInt32Array([a, a + 1, a + per_side, a + 1, a + per_side + 1, a + per_side]))
			var arrays := []
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX] = verts
			arrays[Mesh.ARRAY_NORMAL] = normals
			arrays[Mesh.ARRAY_COLOR] = colors
			arrays[Mesh.ARRAY_INDEX] = indices
			var mesh := ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			mesh.surface_set_material(0, material)
			var instance := MeshInstance3D.new()
			instance.mesh = mesh
			instance.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			holder.add_child(instance)

# --- Every frame ---------------------------------------------------------------------------

func _process(delta : float) -> void:
	var now := Time.get_ticks_usec()
	var frame := (now - _last_usec) / 1000.0
	_last_usec = now
	if _bench_seconds > 0.0:
		_follow_route(delta)
	else:
		_move(delta)
	var before := Time.get_ticks_usec()
	world.tick()
	var tick := (Time.get_ticks_usec() - before) / 1000.0
	if _fill_usec == 0 and not world.is_busy() and _cells_done > 0:
		_fill_usec = Time.get_ticks_usec() - _start_usec
		_note("around the start point", _cells_done)
		_bench_started = true
		_passes_at_start = world.target_updates
	if _bench_started and _bench_seconds > 0.0:
		_frame_ms.append(frame)
		_tick_ms.append(tick)
		for what in [RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME, RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME, RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME]:
			_peak[what] = maxi(_peak.get(what, 0), RenderingServer.get_rendering_info(what))
		_bench_seconds -= delta
		if _bench_seconds <= 0.0:
			_finish()
	_overlay_wait -= delta
	if _overlay_wait <= 0.0:
		_overlay_wait = 0.5
		var counts := _instances()
		overlay.text = "%d fps   %d cells   %d instances in %d multimeshes   generation %.1f ms this frame%s" % [
			Engine.get_frames_per_second(), world.get_cells(LoomWorld3D.CellState.Generated).size(), counts[0], counts[1], tick,
			"   (flying)" if _flying else ""]

func _follow_route(delta : float) -> void:
	if _bench_started:
		_route_angle += route_speed * delta / route_radius
	var at := Vector3(cos(_route_angle), 0.0, sin(_route_angle)) * route_radius
	camera.position = _on_ground(at)
	var ahead := _on_ground(Vector3(cos(_route_angle + 0.06), 0.0, sin(_route_angle + 0.06)) * route_radius)
	camera.look_at(ahead + Vector3(0.0, 0.4, 0.0))

func _move(delta : float) -> void:
	var input := Vector3(
		float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)), 0.0,
		float(Input.is_key_pressed(KEY_S)) - float(Input.is_key_pressed(KEY_W)))
	var speed := run_speed if Input.is_key_pressed(KEY_SHIFT) else walk_speed
	if _flying:
		speed *= 4.0
		camera.position += camera.global_basis * input * speed * delta
		camera.position.y = maxf(camera.position.y, height_at(camera.position.x, camera.position.z) + 0.5)
	else:
		var step := Basis(Vector3.UP, _yaw) * input * speed * delta
		camera.position = _on_ground(camera.position + step)
	var limit := WORLD_SIZE * 0.5 - 2.0
	camera.position.x = clampf(camera.position.x, -limit, limit)
	camera.position.z = clampf(camera.position.z, -limit, limit)

func _unhandled_input(event : InputEvent) -> void:
	if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
		_yaw -= event.relative.x * 0.004
		_pitch = clampf(_pitch - event.relative.y * 0.004, -1.4, 1.4)
		camera.rotation = Vector3(_pitch, _yaw, 0.0)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_F:
			_flying = not _flying
		elif event.keycode == KEY_ESCAPE:
			get_tree().quit()

# --- Numbers -------------------------------------------------------------------------------

## [instances, multimeshes, triangles if every instance drew its full mesh].
func _instances() -> Array:
	var instances := 0
	var count := 0
	var triangles := 0
	for node in world.find_children("*", "MultiMeshInstance3D", true, false):
		var multimesh : MultiMesh = node.multimesh
		if multimesh == null or multimesh.mesh == null:
			continue
		count += 1
		instances += multimesh.instance_count
		triangles += multimesh.instance_count * (multimesh.mesh.surface_get_array_index_len(0) / 3)
	return [instances, count, triangles]

func _note(label : String, cells : int) -> void:
	var counts := _instances()
	print("FOREST %s: %d cells in %.0f ms, %d instances in %d multimeshes, %.1f million triangles before LOD and culling" % [
		label, cells, _fill_usec / 1000.0, counts[0], counts[1], counts[2] / 1e6])

static func _percentile(sorted : PackedFloat32Array, fraction : float) -> float:
	if sorted.is_empty():
		return 0.0
	return sorted[mini(sorted.size() - 1, int(sorted.size() * fraction))]

func _finish() -> void:
	var frames := _frame_ms.duplicate()
	frames.sort()
	var ticks := _tick_ms.duplicate()
	ticks.sort()
	var total := 0.0
	for ms in frames:
		total += ms
	var tick_total := 0.0
	for ms in ticks:
		tick_total += ms
	var counts := _instances()
	var by_level := {}
	for key in world.get_cells(LoomWorld3D.CellState.Generated):
		by_level[key.x] = by_level.get(key.x, 0) + 1
	print("FOREST route: %d frames in %.1f s, %.1f fps average" % [frames.size(), total / 1000.0, frames.size() * 1000.0 / maxf(total, 1.0)])
	print("FOREST frame ms: median %.2f, 95%% %.2f, 99%% %.2f, worst %.2f" % [_percentile(frames, 0.5), _percentile(frames, 0.95), _percentile(frames, 0.99), frames[frames.size() - 1]])
	print("FOREST generation ms per frame: median %.2f, 95%% %.2f, worst %.2f, %.1f%% of all frame time" % [_percentile(ticks, 0.5), _percentile(ticks, 0.95), ticks[ticks.size() - 1], 100.0 * tick_total / maxf(total, 1.0)])
	print("FOREST scheduler: %d full passes over the wanted cells in %d frames" % [world.target_updates - _passes_at_start, frames.size()])
	print("FOREST cells generated in all: %d, alive now by cell size: %s" % [_cells_done, by_level])
	print("FOREST alive now: %d instances in %d multimeshes" % [counts[0], counts[1]])
	print("FOREST peak per frame: %.2f million triangles drawn, %d draw calls, %d objects" % [
		_peak.get(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME, 0) / 1e6,
		_peak.get(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME, 0),
		_peak.get(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME, 0)])
	print("FOREST graph errors: %d" % _error_count())
	if OS.has_environment("FOREST_SHOT"):
		# From above the canopy, so the picture shows the forest and not one trunk.
		set_process(false)
		# FOREST_SHOT_LIFT=0 keeps the picture at eye height.
		var lift := float(OS.get_environment("FOREST_SHOT_LIFT")) if OS.has_environment("FOREST_SHOT_LIFT") else 16.0
		camera.position.y += lift
		if lift > 0.0:
			camera.rotation.x = -0.22
		for i in 3:
			await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(OS.get_environment("FOREST_SHOT"))
	get_tree().quit()

func _error_count() -> int:
	var errors := 0
	for key in world.get_cells(LoomWorld3D.CellState.Generated):
		errors += world.get_cell_errors(key.x, Vector2i(key.y, key.z)).size()
	return errors
