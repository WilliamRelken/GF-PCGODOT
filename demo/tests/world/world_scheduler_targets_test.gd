# world_scheduler_targets_test.gd
# The runtime scheduler works out its wanted cells in full only when they can
# have changed. These tests drive two worlds over the same route, one of them
# forced to the full pass on every tick, and expect the same cells in the same
# states with the same priorities after every tick, and the same order of
# generated and cleaned-up cells.
class_name WorldSchedulerTargetsTest extends GdUnitTestSuite

const TestGraph = preload("res://tests/evaluator/support/test_graph.gd")

const WB := AABB(Vector3(-128.0, -8.0, -128.0), Vector3(256.0, 16.0, 256.0))

class Driven:
	var world : LoomWorld3D
	var sources : Array = []
	var now : int = 0
	var step_us : int = 300
	var events : Array = []
	func clock() -> int:
		now += step_us
		return now
	func provide() -> Array:
		return sources

func _graph() -> LoomGraphResource:
	var b = TestGraph.new()
	b.node("grid", "grid", {"x": 1, "y": 1, "z": 1})
	b.node("m64", "grid_size", {"cell_size": 64.0}).node("c64", "add_tags").node("o64", "output", {"name": "coarse"})
	b.node("m16", "grid_size", {"cell_size": 16.0}).node("f16", "add_tags").node("o16", "output", {"name": "fine"})
	b.node("o0", "output", {"name": "unbounded"})
	b.link("grid", 0, "o0", 0).link("grid", 0, "m64", 0).link("m64", 0, "c64", 0).link("c64", 0, "o64", 0)
	b.link("c64", 0, "m16", 0).link("m16", 0, "f16", 0).link("f16", 0, "o16", 0)
	return b.build()

func _driven(graph : LoomGraphResource) -> Driven:
	var driven := Driven.new()
	var world := LoomWorld3D.new()
	world.graph = graph
	world.world_bounds = WB
	world.generation_mode = LoomWorld3D.GenerationMode.Runtime
	world.generation_radius = {0: 1000.0, 64: 70.0, 16: 26.0}
	world.cleanup_radius_multiplier = 1.2
	world.clock = driven.clock
	world.source_provider = driven.provide
	world.frame_budget_ms = 1.0
	world.cell_generated.connect(func(level, coord): driven.events.append(["generated", level, coord]))
	world.cell_cleaned_up.connect(func(level, coord): driven.events.append(["cleaned", level, coord]))
	add_child(world)
	world.set_process(false)
	driven.world = auto_free(world)
	return driven

func _snapshot(world : LoomWorld3D) -> Dictionary:
	var cells := {}
	for key in world._cells:
		var record = world._cells[key]
		# The priority only orders queued cells; it is kept current for those.
		var priority : float = record.distance if record.state == LoomWorld3D.CellState.Queued else 0.0
		cells[key] = [record.state, priority, record.manual, record.complete]
	return cells

# A queued cell with every parent generated, in a world that has a free slot
# and has marked its queue idle: the cell the world would be failing to start.
func _startable_while_idle(world : LoomWorld3D) -> String:
	if not world._queue_idle or world._active.size() >= maxi(1, world.max_concurrent_cells):
		return ""
	var levels := world.get_levels()
	for key in world._cells:
		var record = world._cells[key]
		if record.state != LoomWorld3D.CellState.Queued:
			continue
		var ready := true
		for parent_key in world._parent_keys(levels, record.level, record.coord):
			var parent = world._cells.get(parent_key)
			if parent == null or parent.state != LoomWorld3D.CellState.Generated:
				ready = false
		if ready:
			return str(key)
	return ""

func _first_difference(a : Dictionary, b : Dictionary) -> String:
	for key in a:
		if not b.has(key):
			return "%s only in the tested world: %s" % [key, a[key]]
		if a[key] != b[key]:
			return "%s is %s, in full %s" % [key, a[key], b[key]]
	for key in b:
		if not a.has(key):
			return "%s only in the full world: %s" % [key, b[key]]
	return ""

# One step of the route: the sources of this tick and what else happens on it.
func _route(route_seed : int, ticks : int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = route_seed
	var at := [Vector3(8.3, 0.0, 8.1), Vector3(-60.2, 0.0, 40.7)]
	var heading := [rng.randf() * TAU, rng.randf() * TAU]
	var steps := []
	for tick in ticks:
		var step := { "sources": [], "action": "" }
		for i in 2:
			var roll := rng.randf()
			if roll < 0.3:
				pass	# stands still
			elif roll < 0.97:
				heading[i] += rng.randf_range(-0.3, 0.3)
				var length := rng.randf_range(0.01, 0.8) if rng.randf() < 0.8 else rng.randf_range(1.0, 9.0)
				at[i] += Vector3(cos(heading[i]), 0.0, sin(heading[i])) * length
			else:
				at[i] = Vector3(rng.randf_range(-150.0, 150.0), rng.randf_range(-5.0, 5.0), rng.randf_range(-150.0, 150.0))
		step.sources.append(at[0])
		# The second source comes and goes, sometimes with its own radius scale.
		var phase := (tick / 90) % 4
		if phase == 1:
			step.sources.append(at[1])
		elif phase == 2:
			step.sources.append({ "position": at[1], "radius_scale": 1.5 })
		if tick % 157 == 80:
			step.action = "radius"
		elif tick % 211 == 120:
			step.action = "generate"
			step.coord = Vector2i(rng.randi_range(-8, 7), rng.randi_range(-8, 7))
		elif tick % 263 == 200:
			step.action = "cleanup"
			step.coord = Vector2i(rng.randi_range(-8, 7), rng.randi_range(-8, 7))
		elif tick % 331 == 300:
			step.action = "multiplier"
		steps.append(step)
	return steps

func _apply(driven : Driven, step : Dictionary, tick : int) -> void:
	driven.sources = step.sources
	var world := driven.world
	match step.action:
		"radius":
			world.generation_radius[16] = 26.0 if int(world.generation_radius[16]) != 26 else 34.0
		"generate":
			world.generate_cell(16, step.coord)
		"cleanup":
			world.cleanup_cell(16, step.coord)
		"multiplier":
			world.cleanup_radius_multiplier = 1.2 if world.cleanup_radius_multiplier > 1.3 else 1.45

func test_skipped_passes_change_nothing() -> void:
	var graph := _graph()
	for route_seed in [1, 2, 3, 4, 5]:
		var tested := _driven(graph)
		var full := _driven(graph)
		var route := _route(route_seed, 1500)
		for tick in route.size():
			_apply(tested, route[tick], tick)
			_apply(full, route[tick], tick)
			full.world._targets_dirty = true
			# The full world also looks through its queue whenever it may start a cell.
			full.world._queue_idle = false
			tested.world.tick()
			full.world.tick()
			var waiting := _startable_while_idle(tested.world)
			if not waiting.is_empty():
				assert_str(waiting).override_failure_message("route %d, tick %d: %s could start but the queue is marked idle" % [route_seed, tick, waiting]).is_empty()
				return
			var difference := _first_difference(_snapshot(tested.world), _snapshot(full.world))
			if not difference.is_empty() or tested.events != full.events:
				assert_str(difference).override_failure_message("route %d, tick %d: %s; events %d against %d" % [route_seed, tick, difference, tested.events.size(), full.events.size()]).is_empty()
				assert_bool(tested.events == full.events).override_failure_message("route %d, tick %d: generated and cleaned-up cells differ" % [route_seed, tick]).is_true()
				return
		assert_int(full.world.target_updates).is_equal(route.size())
		assert_int(tested.world.target_updates).override_failure_message("route %d: %d full passes in %d ticks, expected fewer" % [route_seed, tested.world.target_updates, route.size()]).is_less(route.size() * 3 / 4)
		assert_int(tested.events.size()).override_failure_message("route %d generated nothing" % route_seed).is_greater(50)

func test_a_source_standing_still_takes_one_pass() -> void:
	var driven := _driven(_graph())
	driven.sources = [Vector3(8.3, 0.0, 8.1)]
	for tick in 400:
		driven.world.tick()
	assert_bool(driven.world.is_busy()).is_false()
	var passes := driven.world.target_updates
	for tick in 50:
		driven.world.tick()
	assert_int(driven.world.target_updates).is_equal(passes)
	# A step across a cell edge is seen at once.
	driven.sources = [Vector3(40.0, 0.0, 8.1)]
	driven.world.tick()
	assert_int(driven.world.target_updates).is_equal(passes + 1)
	assert_bool(driven.world.is_busy()).is_true()

# The library works out the cells a source wants; the script does when the
# library is absent. Both have to agree on every cell, priority and margin.
func test_library_and_script_find_the_same_cells() -> void:
	if not LoomAccel.has_kernels():
		return
	var graph := _graph()
	var worlds := [WB, AABB(Vector3(-100.5, -8.0, -77.25), Vector3(190.3, 16.0, 201.7)), AABB(Vector3(3.1, 0.0, -40.0), Vector3(20.0, 4.0, 300.0))]
	for case in worlds.size():
		var native := _driven(graph)
		var scripted := _driven(graph)
		native.world.world_bounds = worlds[case]
		scripted.world.world_bounds = worlds[case]
		var route := _route(20 + case, 700)
		for tick in route.size():
			_apply(native, route[tick], tick)
			_apply(scripted, route[tick], tick)
			native.world.tick()
			LoomAccel.force_script = true
			scripted.world.tick()
			LoomAccel.force_script = false
			var difference := _first_difference(_snapshot(native.world), _snapshot(scripted.world))
			# With the library a world skips the passes that would change nothing
			# (LoomKernels.world_reach_signature), so its margin, which a pass
			# leaves behind, is only compared when both have run as many.
			var same_margin : bool = native.world.target_updates != scripted.world.target_updates \
					or var_to_bytes(native.world._targets_margin) == var_to_bytes(scripted.world._targets_margin)
			var same_wanted : bool = var_to_bytes(native.world._targets_wanted) == var_to_bytes(scripted.world._targets_wanted)
			if not difference.is_empty() or not same_margin or not same_wanted or native.events != scripted.events:
				assert_str(difference).override_failure_message("world %d, tick %d: %s" % [case, tick, difference]).is_empty()
				assert_bool(same_margin).override_failure_message("world %d, tick %d: margin %s against %s" % [case, tick, native.world._targets_margin, scripted.world._targets_margin]).is_true()
				assert_bool(same_wanted).override_failure_message("world %d, tick %d: the wanted cells differ" % [case, tick]).is_true()
				assert_bool(native.events == scripted.events).override_failure_message("world %d, tick %d: generated and cleaned-up cells differ" % [case, tick]).is_true()
				return
		assert_int(native.world.target_updates).is_less_equal(scripted.world.target_updates)
		assert_int(native.world.target_updates).override_failure_message("world %d: the library skipped no pass" % case).is_less(scripted.world.target_updates)
		assert_int(native.events.size()).override_failure_message("world %d generated nothing" % case).is_greater(20)
