@tool
@icon("res://addons/pcgodot/icons/loom_world_3d.svg")
class_name LoomWorld3D
extends Node3D

## Hierarchical and runtime generation of one graph over a world (Unreal's
## partitioned UPCGComponent, its grid of partition actors and the runtime
## generation scheduler).
##
## The graph is split into levels at compile time: nodes downstream of a
## grid_size marker run once per cell of that size, nodes with no marker
## upstream once for the whole world (the Unbounded level, level 0). Each
## generated cell is a LoomGraphNode3D child named LoomCell_L<level>_<x>_<z>
## (LoomCell_L0_0_0 for the Unbounded run) that evaluates only its level's
## nodes (LoomGraphNode3D.generate_cell). The outputs of coarser levels a cell
## consumes are handed in whole from the coarser cell that contains it, which is
## generated first and whose results are kept while it is generated. Spawners
## spawn into the cell component, so cleaning a cell up frees exactly its
## content.
##
## Generation modes:
##   Manual   nothing happens on its own; use generate_all(), generate_bounds(),
##            generate_cell(), cleanup_cell(), cleanup_all() (synchronous).
##   OnLoad   when the game starts, every cell of world_bounds is queued and
##            generated over the following frames within frame_budget_ms.
##   Runtime  every frame, cells within each level's generation radius of a
##            generation source are queued and generated time-sliced; cells
##            farther than radius * cleanup_radius_multiplier from every source
##            are cleaned up and their components pooled.
##
## Coordinates: world_bounds, cells and sources are in global space. Keep the
## LoomWorld3D at the identity transform (cells are children at identity, like
## the content of a LoomGraphNode3D).

enum GenerationMode { Manual, OnLoad, Runtime }
## Scheduler state of a cell. NONE: the world has no record of it.
enum CellState { NONE = -1, Queued = 0, Generating = 1, Generated = 2, CleaningUp = 3 }

## Group of the nodes that act as generation sources (see LoomGenerationSource).
const SOURCE_GROUP := &"flow_generation_source"
## The Unbounded level.
const UNBOUNDED := 0
## Generation radius of the Unbounded level when generation_radius has no
## entry for 0 (256 world units, measured to the world bounds footprint).
const DEFAULT_UNBOUNDED_RADIUS := 256.0
## Runtime mode considers at most this many cells per level around each source
## (a square window centred on the source). A generation radius that would
## cover more is clamped to that window, with a warning, so a huge radius
## cannot queue millions of cells.
const MAX_RUNTIME_CELLS_PER_LEVEL := 16384

## A cell finished generating (its component emitted `generated`).
signal cell_generated(level : int, coord : Vector2i)
## A generated (or generating) cell was cleaned up.
signal cell_cleaned_up(level : int, coord : Vector2i)
## generate_all() / generate_bounds() finished, or the scheduler went idle after
## generating.
signal all_generated

@export var graph : LoomGraphResource
## Graph seed, passed unchanged to every cell (position-hashed randomness stays
## continuous across cell edges). 0 keeps every node's own random_seed.
@export var seed : int = 0
## Graph input values, as LoomGraphNode3D.args.
@export var args : Dictionary = {}
## Runtime parameters for every cell (EvaluationContext.runtime_params).
@export var params : Dictionary = {}
## Per-node setting overrides for every cell, as LoomGraphNode3D.overrides.
@export var overrides : Dictionary = {}
## The generated area, global space. Cells cover it on XZ; its Y range is the
## height of every cell.
@export var world_bounds : AABB = AABB(Vector3(-128.0, -64.0, -128.0), Vector3(256.0, 128.0, 256.0))
@export var generation_mode : GenerationMode = GenerationMode.Manual :
	set(value):
		generation_mode = value
		# Switched to Runtime after _ready: start the per-frame scheduler
		# (_ready starts it for the mode the world was loaded with).
		if value == GenerationMode.Runtime and is_node_ready() and is_inside_tree() and not Engine.is_editor_hint() and graph != null:
			set_process(true)

@export_group("Runtime Generation")
## Generation radius per level: grid size (int) -> radius in world units, 0 for
## the Unbounded level (distance to world_bounds). A level without an entry
## uses its grid size (one cell); the Unbounded level
## uses DEFAULT_UNBOUNDED_RADIUS.
@export var generation_radius : Dictionary = {}
## A generated cell is cleaned up once every source is farther than
## generation radius * this (hysteresis against churn at the edge).
@export_range(1.0, 4.0, 0.01, "or_greater") var cleanup_radius_multiplier : float = 1.1
## Wall-clock budget per frame for the scheduler (element granularity: a single
## node is never interrupted, and at least one unit of work runs per frame).
@export var frame_budget_ms : float = 4.0
## Cells generating at the same time (their elements are interleaved).
@export_range(1, 64, 1, "or_greater") var max_concurrent_cells : int = 2
## Extra generation sources besides the members of SOURCE_GROUP.
@export var sources : Array[NodePath] = []
## Cleaned-up cell components kept for reuse instead of being freed.
@export_range(0, 1024, 1, "or_greater") var cell_pool_size : int = 32

@export_group("Execution")
## Synchronous cell generation runs independent pure nodes on worker threads
## (LoomGraphNode3D.threaded). The time-sliced scheduler keeps each cell's
## top level sequential, as generate_async does.
@export var threaded : bool = false
## Reuse the outputs of pure nodes across cells and regenerations
## (LoomGraphNode3D.output_cache).
@export var output_cache : bool = false

## Injectable clock for the scheduler budget: () -> int microseconds. Defaults
## to Time.get_ticks_usec.
var clock : Callable = Callable()
## Injectable source provider: () -> Array of Vector3, Node3D or
## { "position": Vector3, "radius_scale": float }. Defaults to the members of
## SOURCE_GROUP plus `sources`.
var source_provider : Callable = Callable()

## Statistics: cell components created and reused from the pool, elements
## stepped and cells started by the last tick().
var components_created : int = 0
var components_reused : int = 0
var last_tick_elements : int = 0
var last_tick_started : int = 0
var last_tick_cleaned : int = 0

class CellRecord:
	extends RefCounted
	var level : int = 0
	var coord : Vector2i = Vector2i.ZERO
	var key : Vector3i = Vector3i.ZERO
	var state : int = 0
	var component : LoomGraphNode3D = null
	var run : LoomCellRun = null
	var outputs : Dictionary = {}
	var captured : Dictionary = {}
	var variables : Dictionary = {}
	var errors : Array = []
	## Priority distance (XZ distance from the nearest source to the cell centre).
	## Kept current while the cell is queued, which is when it is read.
	var distance : float = 0.0
	## Requested through the manual API or OnLoad: never cleaned up by the
	## runtime scheduler.
	var manual : bool = false
	## The last run of this cell finished: outputs, captured and variables are
	## valid. False while it is queued or generating, and after a cancelled run.
	var complete : bool = false
	## The coarser cells that contain this one (see _parent_keys), for the
	## levels in parent_levels; worked out once per set of levels.
	var parents : Array[Vector3i] = []
	var parent_levels : PackedInt32Array = PackedInt32Array()
	## Centre of the cell's execution bounds, in the world of _centre_bounds.
	var centre : Vector3 = Vector3.ZERO
	var has_centre : bool = false
	var has_parents : bool = false

var _cells : Dictionary = {}		# Vector3i key -> CellRecord
var _active : Array = []			# records in Generating, time-sliced
var _pool : Array = []				# pooled LoomGraphNode3D components (out of the tree)
var _rr : int = 0
var _was_busy : bool = false
var _cap_warned : Dictionary = {}	# level -> true once the radius cap warned

# Runtime targets are worked out in full only when they can have changed (see
# _update_runtime_targets). What the last full pass saw:
var _targets_dirty : bool = true		# cells were touched outside that pass
var _targets_settings : Array = []		# levels, radii, bounds, graph, source scales
var _targets_positions : PackedVector3Array = PackedVector3Array()
var _targets_wanted : Dictionary = {}	# wanted key -> the sources (by index) that want it
# How far (XZ) a source may move before some cell changes sides of a
# generation or cleanup radius. Gathered while the pass tests distances.
var _targets_margin : float = 0.0
var _targets_signature = null
var _tick_compiled : LoomCompiledGraph = null
# Where the sources were when the queued cells last took their priority, and
# the world the cells' centres were worked out in.
var _priority_positions := PackedVector3Array()
var _centre_bounds := AABB()
# No queued cell could be started when _fill_active last looked, and nothing
# that could change that has happened since.
var _queue_idle : bool = false
## Full passes over the runtime targets so far (statistics, tests).
var target_updates : int = 0

# --- Inspector buttons ------------------------------------------------------------------

# Typed return: Godot 4.7 logs an error for an untyped Array here.
func _get_property_list() -> Array[Dictionary]:
	var props : Array[Dictionary] = [
		{ "name": "generate_all_cells", "type": TYPE_CALLABLE, "hint": PROPERTY_HINT_TOOL_BUTTON, "hint_string": "Generate All", "usage": PROPERTY_USAGE_EDITOR },
		{ "name": "cleanup_all_cells", "type": TYPE_CALLABLE, "hint": PROPERTY_HINT_TOOL_BUTTON, "hint_string": "Cleanup All", "usage": PROPERTY_USAGE_EDITOR },
	]
	return props

func _get(property : StringName):
	match property:
		"generate_all_cells":
			return generate_all
		"cleanup_all_cells":
			return cleanup_all
	return null

# --- Lifecycle ----------------------------------------------------------------------------

func _ready() -> void:
	set_process(false)
	if Engine.is_editor_hint() or graph == null:
		return
	match generation_mode:
		GenerationMode.OnLoad:
			queue_all()
			set_process(true)
		GenerationMode.Runtime:
			set_process(true)

func _process(_delta : float) -> void:
	tick()
	if generation_mode != GenerationMode.Runtime and not is_busy():
		set_process(false)

func _notification(what : int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for record in _active:
			if record.run != null:
				record.run.cancel()
		_active.clear()
		for comp in _pool:
			if is_instance_valid(comp):
				comp.free()
		_pool.clear()

# --- Levels and cells ---------------------------------------------------------------------

## Levels of the graph, coarsest first: 0 (Unbounded) when some node has no
## grid_size marker upstream, then the grid sizes, largest first.
func get_levels() -> PackedInt32Array:
	var compiled := _compiled()
	return compiled.levels() if compiled != null else PackedInt32Array()

## Execution bounds of a cell (cell box intersected with world_bounds).
func get_cell_bounds(level : int, coord : Vector2i) -> AABB:
	return LoomWorldGrid.execution_bounds(coord, level, world_bounds)

## Cell of `level` that owns `world_pos` (half-open).
func get_cell_at(world_pos : Vector3, level : int) -> Vector2i:
	return LoomWorldGrid.coord_of(world_pos, level)

## Keys Vector3i(level, x, z) of the coarser cells (every coarser level of the
## graph, Unbounded included) that contain cell (level, coord), coarsest first.
func get_parent_cells(level : int, coord : Vector2i) -> Array[Vector3i]:
	return _parent_keys(get_levels(), level, coord)

# get_parent_cells with the levels already looked up: a lookup of the compiled
# graph hashes the whole graph data, so per-cell loops pass them in.
static func _parent_keys(levels : PackedInt32Array, level : int, coord : Vector2i) -> Array[Vector3i]:
	var result : Array[Vector3i] = []
	for parent_level in levels:
		if LoomWorldGrid.is_coarser(parent_level, level):
			result.append(LoomWorldCell.key_of(parent_level, LoomWorldGrid.parent_coord(coord, level, parent_level)))
	return result

## CellState of a cell (CellState.NONE when the world has no record of it).
func get_cell_state(level : int, coord : Vector2i) -> int:
	var record : CellRecord = _cells.get(_key(level, coord))
	return record.state if record != null else CellState.NONE

## Outputs of a generated cell (output name -> LoomData.Data), {} otherwise.
func get_cell_outputs(level : int, coord : Vector2i) -> Dictionary:
	var record : CellRecord = _cells.get(_key(level, coord))
	return record.outputs if record != null else {}

## Node errors of the cell's last generation.
func get_cell_errors(level : int, coord : Vector2i) -> Array:
	var record : CellRecord = _cells.get(_key(level, coord))
	return record.errors if record != null else []

## The LoomGraphNode3D of a cell (null when it has none).
func get_cell_component(level : int, coord : Vector2i) -> LoomGraphNode3D:
	var record : CellRecord = _cells.get(_key(level, coord))
	return record.component if record != null else null

## Keys Vector3i(level, x, z) of every cell the world knows, optionally only
## those in `state`.
func get_cells(state : int = CellState.NONE) -> Array[Vector3i]:
	var result : Array[Vector3i] = []
	for key in _cells:
		if state == CellState.NONE or _cells[key].state == state:
			result.append(key)
	return result

## Pooled (cleaned up, reusable) cell components.
func get_pool_size() -> int:
	return _pool.size()

## True while cells are queued, generating or waiting for cleanup.
func is_busy() -> bool:
	for key in _cells:
		if _cells[key].state != CellState.Generated:
			return true
	return false

# --- Manual API (synchronous) --------------------------------------------------------------

## Generates every cell of world_bounds on every level, coarse levels first.
func generate_all() -> void:
	generate_bounds(world_bounds)

## Generates the cells of every level that overlap `aabb` (clipped to
## world_bounds), coarse levels first, then emits all_generated.
func generate_bounds(aabb : AABB) -> void:
	if graph == null:
		return
	for level in get_levels():
		if level == UNBOUNDED:
			if _overlaps_world(aabb):
				generate_cell(UNBOUNDED, Vector2i.ZERO)
			continue
		for coord in LoomWorldGrid.cells_in(aabb, level, world_bounds):
			generate_cell(level, coord)
	all_generated.emit()

## Generates one cell synchronously (its coarser cells first, when they are not
## generated yet) and returns its outputs. A generated cell is returned as is
## unless `force`. A cell the scheduler is generating is finished now.
func generate_cell(level : int, coord : Vector2i, force : bool = false) -> Dictionary:
	if graph == null:
		return {}
	if not get_levels().has(level):
		push_error("LoomWorld3D: the graph has no level %d (levels: %s)" % [level, get_levels()])
		return {}
	if level != UNBOUNDED:
		var bounds := get_cell_bounds(level, coord)
		if bounds.size.x <= 0.0 or bounds.size.z <= 0.0:
			push_error("LoomWorld3D: cell %s is outside world_bounds" % LoomWorldGrid.cell_name(level, coord))
			return {}
	else:
		coord = Vector2i.ZERO
	_targets_dirty = true
	var record : CellRecord = _cells.get(_key(level, coord))
	if record != null:
		record.manual = true
		if record.state == CellState.CleaningUp:
			_revive(record)
		if record.state == CellState.Generating:
			_active.erase(record)
			record.run.run()
			_complete(record)
		if record.state == CellState.Generated and not force:
			return record.outputs
	for parent_key in get_parent_cells(level, coord):
		generate_cell(parent_key.x, Vector2i(parent_key.y, parent_key.z))
	if record == null:
		record = _new_record(level, coord)
		record.manual = true
	_start(record, false)
	record.run.run()
	_complete(record)
	return record.outputs

## Cleans up one cell now: cancels its run, frees its spawned content and pools
## its component. Finer cells generated from it keep their content.
func cleanup_cell(level : int, coord : Vector2i) -> void:
	_targets_dirty = true
	var record : CellRecord = _cells.get(_key(level, coord if level != UNBOUNDED else Vector2i.ZERO))
	if record != null:
		_cleanup(record)

## Cleans up every cell, finest level first, and clears the queue.
func cleanup_all() -> void:
	_targets_dirty = true
	var records : Array = _cells.values()
	records.sort_custom(func(a, b): return LoomWorldGrid.is_coarser(b.level, a.level))
	for record in records:
		_cleanup(record)
	_active.clear()
	_was_busy = false

## Queues every cell of world_bounds for the scheduler (what OnLoad does).
func queue_all() -> void:
	queue_bounds(world_bounds)

## Queues the cells of every level overlapping `aabb` for the scheduler; tick()
## (every frame in OnLoad and Runtime mode) generates them.
func queue_bounds(aabb : AABB) -> void:
	_targets_dirty = true
	var center := aabb.get_center()
	for level in get_levels():
		var coords : Array[Vector2i] = []
		if level != UNBOUNDED:
			coords = LoomWorldGrid.cells_in(aabb, level, world_bounds)
		elif _overlaps_world(aabb):
			coords.append(Vector2i.ZERO)
		for coord in coords:
			var key := _key(level, coord)
			var record : CellRecord = _cells.get(key)
			if record == null:
				record = _new_record(level, coord)
				record.distance = _center_distance(center, level, coord)
			elif record.state == CellState.CleaningUp:
				_revive(record)
			record.manual = true
	# OnLoad stops processing once idle: resume the per-frame driver.
	if generation_mode != GenerationMode.Manual and is_inside_tree() and not Engine.is_editor_hint():
		set_process(true)

# --- Scheduler -------------------------------------------------------------------------------

## One scheduler frame: in Runtime mode, updates the wanted cells from the
## generation sources (queue new ones, clean up far ones); then cleans up,
## starts and steps cells until frame_budget_ms is spent on `clock`.
## Called from _process in OnLoad and Runtime mode; tests call it directly.
func tick() -> void:
	# Asking for the compiled graph checks that the graph is still the one it
	# was compiled from, which reads all of it: once per tick is enough.
	_tick_compiled = LoomCompiledGraph.for_graph(graph) if graph != null else null
	LoomCompiledGraph.hold(_tick_compiled)
	_tick()
	LoomCompiledGraph.release()
	_tick_compiled = null

func _tick() -> void:
	last_tick_elements = 0
	last_tick_started = 0
	last_tick_cleaned = 0
	if graph == null:
		return
	if generation_mode == GenerationMode.Runtime:
		_update_runtime_targets()
	# Work queued this frame counts, even when it also finishes this frame.
	_was_busy = _was_busy or is_busy()
	var start := _now()
	var budget_us := int(maxf(frame_budget_ms, 0.0) * 1000.0)
	var worked := false
	# 1. Pending cleanups, finest level first.
	var doomed : Array = []
	for key in _cells:
		if _cells[key].state == CellState.CleaningUp:
			doomed.append(_cells[key])
	doomed.sort_custom(func(a, b): return LoomWorldGrid.is_coarser(b.level, a.level))
	for record in doomed:
		if worked and _now() - start >= budget_us:
			break
		_cleanup(record)
		last_tick_cleaned += 1
		worked = true
	# 2. Start runnable cells and step the active ones, one element at a time.
	while true:
		if worked and _now() - start >= budget_us:
			break
		_fill_active()
		if _active.is_empty():
			break
		_rr = _rr % _active.size()
		var record : CellRecord = _active[_rr]
		var finished := record.run.step(0.0)
		last_tick_elements += 1
		worked = true
		if finished:
			_active.remove_at(_rr)
			_complete(record)
		else:
			_rr += 1
	var busy := is_busy()
	if _was_busy and not busy:
		all_generated.emit()
	_was_busy = busy

## The generation sources this frame: [{ "position": Vector3, "radius_scale": float }].
func get_generation_sources() -> Array:
	var raw : Array = source_provider.call() if source_provider.is_valid() else _collect_sources()
	var result : Array = []
	for entry in raw:
		# Test objects for validity first: `is` on a freed instance is a
		# script error (a provider may hand out a node freed since).
		if typeof(entry) == TYPE_OBJECT:
			if is_instance_valid(entry) and entry is Node3D:
				result.append(_source_entry(entry))
		elif entry is Vector3:
			result.append({ "position": entry, "radius_scale": 1.0 })
		elif entry is Dictionary:
			result.append({ "position": entry.get("position", Vector3.ZERO), "radius_scale": float(entry.get("radius_scale", 1.0)) })
	return result

## Generation radius of a level (see generation_radius).
func get_generation_radius(level : int) -> float:
	if generation_radius.has(level):
		return float(generation_radius[level])
	if generation_radius.has(str(level)):
		return float(generation_radius[str(level)])
	return DEFAULT_UNBOUNDED_RADIUS if level == UNBOUNDED else float(level)

# --- Internals: records ----------------------------------------------------------------------

func _compiled() -> LoomCompiledGraph:
	if _tick_compiled != null:
		return _tick_compiled
	return LoomCompiledGraph.for_graph(graph) if graph != null else null

# The Unbounded level has a single cell, (0, 0), whatever coordinate is asked.
static func _key(level : int, coord : Vector2i) -> Vector3i:
	return LoomWorldCell.key_of(level, coord if level != UNBOUNDED else Vector2i.ZERO)

func _new_record(level : int, coord : Vector2i) -> CellRecord:
	var record := CellRecord.new()
	record.level = level
	record.coord = coord
	record.key = _key(level, coord)
	record.state = CellState.Queued
	_cells[record.key] = record
	_targets_dirty = true
	_queue_idle = false
	return record

func _overlaps_world(aabb : AABB) -> bool:
	return aabb.position.x < world_bounds.end.x and aabb.end.x > world_bounds.position.x \
		and aabb.position.z < world_bounds.end.z and aabb.end.z > world_bounds.position.z

func _center_distance(p : Vector3, level : int, coord : Vector2i) -> float:
	var c := get_cell_bounds(level, coord).get_center()
	return Vector2(p.x - c.x, p.z - c.z).length()

func _now() -> int:
	return int(clock.call()) if clock.is_valid() else Time.get_ticks_usec()

# Starts the evaluation of `record` on a (pooled or new) component.
func _start(record : CellRecord, time_sliced : bool) -> void:
	var cell := LoomWorldCell.for_graph(graph, record.level, record.coord, world_bounds)
	var preseeded := {}
	var variables := {}
	var compiled := _compiled()
	for parent_key in get_parent_cells(record.level, record.coord):
		var parent : CellRecord = _cells.get(parent_key)
		if parent == null:
			continue
		for variable_name in parent.variables:
			variables[variable_name] = parent.variables[variable_name]
	for node_name in compiled.level_plan(record.level)["preseed"]:
		var src_level := compiled.level_of(node_name)
		var parent_key := _key(src_level, LoomWorldGrid.parent_coord(record.coord, record.level, src_level))
		var parent : CellRecord = _cells.get(parent_key)
		if parent != null and parent.captured.has(node_name):
			preseeded[node_name] = parent.captured[node_name]
	cell.variables = variables
	if record.component == null:
		record.component = _acquire_component(record)
	else:
		# Forced or resumed regeneration: the world settings may have changed.
		_configure_component(record.component)
	record.run = record.component.begin_cell(cell, preseeded, time_sliced)
	record.state = CellState.Generating
	record.complete = false

func _complete(record : CellRecord) -> void:
	var run := record.run
	record.run = null
	if run != null:
		record.outputs = run.outputs
		record.captured = run.captured
		record.variables = run.variables
		record.errors = run.errors
	record.state = CellState.Generated
	record.complete = true
	_queue_idle = false
	cell_generated.emit(record.level, record.coord)

# A cell waiting for cleanup is wanted again: it stays Generated when its last
# run finished; a cell whose run was cancelled goes back to the queue (its
# component, with any partial content, is reused by the next run).
func _revive(record : CellRecord) -> void:
	_targets_dirty = true
	_queue_idle = false
	record.state = CellState.Generated if record.complete else CellState.Queued

func _cleanup(record : CellRecord) -> void:
	_queue_idle = false
	_active.erase(record)
	if record.run != null:
		record.run.cancel()
		record.run = null
	var had_content := record.component != null
	if record.component != null:
		_release_component(record.component)
		record.component = null
	_cells.erase(record.key)
	record.state = CellState.NONE
	if had_content:
		cell_cleaned_up.emit(record.level, record.coord)

func _acquire_component(record : CellRecord) -> LoomGraphNode3D:
	var comp : LoomGraphNode3D = null
	while comp == null and not _pool.is_empty():
		var pooled = _pool.pop_back()
		if is_instance_valid(pooled):
			comp = pooled
	if comp != null:
		components_reused += 1
	else:
		comp = LoomGraphNode3D.new()
		components_created += 1
	_configure_component(comp)
	comp.name = LoomWorldGrid.cell_name(record.level, record.coord)
	comp.set_meta(&"flow_cell", record.key)
	comp.transform = Transform3D.IDENTITY
	if comp.get_parent() == null:
		add_child(comp)
	return comp

# Copies the world's generation settings onto a cell component.
func _configure_component(comp : LoomGraphNode3D) -> void:
	comp.generate_on_ready = false
	comp.transient_output = true
	comp.async_generation = false
	comp.graph = graph
	comp.seed = seed
	comp.args = args
	comp.params = params
	comp.overrides = overrides
	comp.threaded = threaded
	comp.output_cache = output_cache

func _release_component(comp : LoomGraphNode3D) -> void:
	if not is_instance_valid(comp):
		return
	comp.cleanup()
	if comp.get_parent() != null:
		comp.get_parent().remove_child(comp)
	comp.remove_meta(&"flow_cell")
	if _pool.size() < cell_pool_size:
		_pool.append(comp)
	else:
		comp.free()

# Fills the active set with the best runnable queued cells: coarser levels
# first, then nearest, then key order. A queued cell whose coarser cell is
# missing queues that cell (it is then kept alive by its queued child).
func _fill_active() -> void:
	var limit := maxi(1, max_concurrent_cells)
	if _queue_idle or _active.size() >= limit:
		return
	var levels := get_levels()
	while _active.size() < limit:
		# Stays set when the scan starts nothing and adds or revives no cell
		# (a parent it asks for is a new cell, which the next scan may start).
		# After that only a new, revived, finished or removed cell, or a full
		# pass over the targets, can make a cell startable.
		_queue_idle = true
		var best : CellRecord = null
		for key in _cells.keys():
			var record : CellRecord = _cells.get(key)
			if record == null or record.state != CellState.Queued:
				continue
			if not _parents_ready(record, levels):
				continue
			if best == null or _before(record, best):
				best = record
		if best == null:
			return
		_queue_idle = false
		_start(best, true)
		_active.append(best)
		last_tick_started += 1

func _parents_ready(record : CellRecord, levels : PackedInt32Array) -> bool:
	var ready := true
	if not record.has_parents or record.parent_levels != levels:
		record.parents = _parent_keys(levels, record.level, record.coord)
		record.parent_levels = levels
		record.has_parents = true
	for parent_key in record.parents:
		var parent : CellRecord = _cells.get(parent_key)
		if parent == null:
			parent = _new_record(parent_key.x, Vector2i(parent_key.y, parent_key.z))
			parent.distance = record.distance
			parent.manual = record.manual
			ready = false
		elif parent.state == CellState.CleaningUp:
			_revive(parent)
			if parent.state != CellState.Generated:
				ready = false
		elif parent.state != CellState.Generated:
			ready = false
	return ready

static func _before(a : CellRecord, b : CellRecord) -> bool:
	if a.level != b.level:
		return LoomWorldGrid.is_coarser(a.level, b.level)
	if a.distance != b.distance:
		return a.distance < b.distance
	if a.coord.y != b.coord.y:
		return a.coord.y < b.coord.y
	return a.coord.x < b.coord.x

# --- Internals: runtime targets ----------------------------------------------------------------

func _collect_sources() -> Array:
	var result : Array = []
	if not is_inside_tree():
		return result
	var seen := {}
	var candidates : Array = get_tree().get_nodes_in_group(SOURCE_GROUP)
	for path in sources:
		var node := get_node_or_null(path)
		if node != null:
			candidates.append(node)
	for node in candidates:
		if not (node is Node3D) or not node.is_inside_tree() or seen.has(node.get_instance_id()):
			continue
		seen[node.get_instance_id()] = true
		if node.get("enabled") == false:
			continue
		result.append(node)
	return result

static func _source_entry(node : Node3D) -> Dictionary:
	var scale = node.get("radius_scale")
	return { "position": node.global_position, "radius_scale": float(scale) if scale != null else 1.0 }

# Cells of `level` inside the world whose footprint is within `r` of `p`
# (distance <= r, so a cell exactly r away is included).
# `centers`, when given, receives the XZ distance from `p` to the centre of each
# returned cell (what _center_distance gives), in the same order.
func _cells_near(p : Vector3, r : float, level : int, centers = null, into = null) -> Array[Vector2i]:
	var result : Array[Vector2i] = []
	if level <= 0 or r < 0.0 or is_inf(r):
		return result if not is_inf(r) else LoomWorldGrid.cells_in(world_bounds, level, world_bounds)
	# Clamp to the world's cell range before converting to int: (p -/+ r) / level
	# can be far outside the int64 range for a huge finite radius.
	var x0 := int(maxf(ceilf((p.x - r) / level) - 1.0, floorf(world_bounds.position.x / level)))
	var x1 := int(minf(floorf((p.x + r) / level), ceilf(world_bounds.end.x / level) - 1.0))
	var z0 := int(maxf(ceilf((p.z - r) / level) - 1.0, floorf(world_bounds.position.z / level)))
	var z1 := int(minf(floorf((p.z + r) / level), ceilf(world_bounds.end.z / level) - 1.0))
	# The cells left out on each side, when the world has any there, are
	# farther than r by at least the gap to the first of them.
	var low_x := ceilf((p.x - r) / level) - 1.0
	if low_x >= floorf(world_bounds.position.x / level):
		_targets_margin = minf(_targets_margin, (p.x - r) - low_x * level)
	var high_x := floorf((p.x + r) / level)
	if high_x <= ceilf(world_bounds.end.x / level) - 1.0:
		_targets_margin = minf(_targets_margin, (high_x + 1.0) * level - (p.x + r))
	var low_z := ceilf((p.z - r) / level) - 1.0
	if low_z >= floorf(world_bounds.position.z / level):
		_targets_margin = minf(_targets_margin, (p.z - r) - low_z * level)
	var high_z := floorf((p.z + r) / level)
	if high_z <= ceilf(world_bounds.end.z / level) - 1.0:
		_targets_margin = minf(_targets_margin, (high_z + 1.0) * level - (p.z + r))
	if float(x1 - x0 + 1) * float(z1 - z0 + 1) > float(MAX_RUNTIME_CELLS_PER_LEVEL):
		# Keep the window of cells nearest the source (clamped into the world).
		var half := (int(sqrt(float(MAX_RUNTIME_CELLS_PER_LEVEL))) - 1) / 2
		var cx := int(minf(maxf(floorf(p.x / level), float(x0)), float(x1)))
		var cz := int(minf(maxf(floorf(p.z / level), float(z0)), float(z1)))
		x0 = maxi(x0, cx - half)
		x1 = mini(x1, cx + half)
		z0 = maxi(z0, cz - half)
		z1 = mini(z1, cz + half)
		# The window follows the source: every move can change it.
		_targets_margin = 0.0
		if not _cap_warned.has(level):
			_cap_warned[level] = true
			push_warning("LoomWorld3D: generation radius %s at grid size %d covers more than %d cells around a source; only the %d x %d cells nearest each source are generated (MAX_RUNTIME_CELLS_PER_LEVEL)." % [r, level, MAX_RUNTIME_CELLS_PER_LEVEL, 2 * half + 1, 2 * half + 1])
	if into != null:
		# The target pass, with the library: it tests the cells of the window
		# and files the ones in reach, as the loop below and the pass would.
		_targets_margin = ClassDB.class_call_static(&"LoomKernels", &"world_cells_near", p, r, level, world_bounds, x0, x1, z0, z1,
			into[0], into[1], into[2], _targets_margin)
		return result
	for cz in range(z0, z1 + 1):
		for cx in range(x0, x1 + 1):
			var bounds := get_cell_bounds(level, Vector2i(cx, cz))
			if bounds.size.x <= 0.0 or bounds.size.z <= 0.0:
				continue
			var distance := LoomWorldGrid.distance_to_footprint(p, bounds)
			_targets_margin = minf(_targets_margin, absf(distance - r))
			if distance <= r:
				result.append(Vector2i(cx, cz))
				if centers != null:
					var c := bounds.get_center()
					centers.append(Vector2(p.x - c.x, p.z - c.z).length())
	return result

# Queues the cells the sources want, revives cells waiting for cleanup that are
# wanted again, and marks for cleanup the cells no source keeps (finest level
# first, so a cell still needed by a finer cell is kept).
#
# Which cells are wanted and which are dropped only changes when a source
# crosses a generation or cleanup radius of some cell, or when the settings
# or the cells themselves change. The full pass notes how far the sources are
# from the nearest such crossing (_targets_margin); until one of them has
# moved that far, a frame only refreshes the priority of the queued cells.
func _update_runtime_targets() -> void:
	var srcs := get_generation_sources()
	var levels := get_levels()
	var settings : Array = [levels, generation_radius.duplicate(), cleanup_radius_multiplier, world_bounds, graph, _compiled()]
	var positions := PackedVector3Array()
	for src in srcs:
		positions.append(src.position)
		settings.append(float(src.radius_scale))
	if not _targets_dirty and settings == _targets_settings and positions.size() == _targets_positions.size():
		var moved := 0.0
		for i in positions.size():
			var from := _targets_positions[i]
			moved = maxf(moved, Vector2(positions[i].x - from.x, positions[i].z - from.z).length())
		# Short of the margin by a little, for the rounding of the distances.
		if moved < _targets_margin * 0.98 - 0.01:
			_refresh_queued_priorities(positions)
			return
		# Past the margin a source may still not have crossed the reach of any
		# cell (among hundreds of cells one edge is always near): the pass
		# would find what the last one found.
		var signature = _reach_signature(srcs, levels)
		if signature != null and signature == _targets_signature:
			_refresh_queued_priorities(positions)
			return
	_targets_settings = settings
	_targets_positions = positions
	_priority_positions = positions
	_targets_margin = INF
	_targets_signature = _reach_signature(srcs, levels)
	target_updates += 1
	var wanted := {}	# key -> priority distance
	var wanted_by := {}	# key -> indices of the sources that want it
	for level in levels:
		var base_radius := get_generation_radius(level)
		for source_index in srcs.size():
			var src : Dictionary = srcs[source_index]
			var p : Vector3 = src.position
			var r : float = base_radius * float(src.radius_scale)
			if level == UNBOUNDED:
				var reach := LoomWorldGrid.distance_to_footprint(p, world_bounds)
				_targets_margin = minf(_targets_margin, absf(reach - r))
				if reach <= r:
					var k0 := _key(UNBOUNDED, Vector2i.ZERO)
					wanted[k0] = minf(wanted.get(k0, INF), _center_distance(p, UNBOUNDED, Vector2i.ZERO))
					_note_wanted_by(wanted_by, k0, source_index)
				continue
			if is_inf(r):
				# Every cell of the world, without a distance test.
				for coord in _cells_near(p, r, level):
					var k := _key(level, coord)
					wanted[k] = minf(wanted.get(k, INF), _center_distance(p, level, coord))
					_note_wanted_by(wanted_by, k, source_index)
				continue
			if LoomAccel.has_kernels() and r >= 0.0 and level > 0 and level < 1048576 and source_index < 1048576:
				_cells_near(p, r, level, null, [wanted, wanted_by, source_index])
				continue
			var centers : Array = []
			var near := _cells_near(p, r, level, centers)
			for i in near.size():
				var k := _key(level, near[i])
				wanted[k] = minf(wanted.get(k, INF), centers[i])
				_note_wanted_by(wanted_by, k, source_index)
	for key in wanted:
		var record : CellRecord = _cells.get(key)
		if record == null:
			record = _new_record(key.x, Vector2i(key.y, key.z))
		elif record.state == CellState.CleaningUp:
			_revive(record)
		record.distance = wanted[key]
	# Cells of a level the graph no longer has (the graph was edited) are
	# dropped like cells no source wants; the per-level pass below never
	# visits them. Manual cells are kept, as on every level.
	var keys_by_level := {}	# level -> keys of its cells, in the order the world holds them
	for key in _cells.keys():
		var record : CellRecord = _cells.get(key)
		if record == null:
			continue
		if levels.has(record.level):
			if keys_by_level.has(record.level):
				keys_by_level[record.level].append(key)
			else:
				keys_by_level[record.level] = [key]
			continue
		if record.manual or record.state == CellState.CleaningUp:
			continue
		if record.state == CellState.Queued:
			_cells.erase(key)
			continue
		if record.run != null:
			_active.erase(record)
			record.run.cancel()
			record.run = null
			record.complete = false
		record.state = CellState.CleaningUp
	# Cleanup, finest level first.
	var pinned := {}
	var ordered_levels := Array(levels)
	ordered_levels.reverse()
	for level in ordered_levels:
		var cleanup_radius := get_generation_radius(level) * cleanup_radius_multiplier
		for key in keys_by_level.get(level, []):
			var record : CellRecord = _cells.get(key)
			if record == null or record.state == CellState.CleaningUp:
				continue
			var keep : bool = record.manual or wanted.has(key) or pinned.has(key)
			if not keep and record.state != CellState.Queued:
				var bounds := get_cell_bounds(record.level, record.coord) if level != UNBOUNDED else world_bounds
				for src in srcs:
					var limit := cleanup_radius * float(src.radius_scale)
					var distance := LoomWorldGrid.distance_to_footprint(src.position, bounds)
					_targets_margin = minf(_targets_margin, absf(distance - limit))
					if distance <= limit:
						keep = true
						break
			if keep:
				if not record.has_parents or record.parent_levels != levels:
					record.parents = _parent_keys(levels, record.level, record.coord)
					record.parent_levels = levels
					record.has_parents = true
				for parent_key in record.parents:
					pinned[parent_key] = true
				continue
			if record.state == CellState.Queued:
				_cells.erase(key)
			else:
				if record.run != null:
					_active.erase(record)
					record.run.cancel()
					record.run = null
					record.complete = false
				record.state = CellState.CleaningUp
	_targets_wanted = wanted_by
	_queue_idle = false
	# A margin that is not a number (a radius that is) never lets a frame skip.
	if is_nan(_targets_margin):
		_targets_margin = 0.0
	_targets_dirty = false

# Which cells are within the generation radius and which within the cleanup
# radius of each source, on every level, as one number (see
# LoomKernels.world_reach_signature). The full pass decides from these two
# sets and from the cells the world holds, so while the number and the cells
# stay the same its outcome does too. Null when it cannot be told this way
# (no library, a window cut down to MAX_RUNTIME_CELLS_PER_LEVEL, a position
# that is not a number): the pass then runs as before.
func _reach_signature(srcs : Array, levels : PackedInt32Array):
	if not LoomAccel.has_kernels():
		return null
	var signature := 0
	for level in levels:
		var base_radius := get_generation_radius(level)
		var cleanup_radius := base_radius * cleanup_radius_multiplier
		for source_index in srcs.size():
			var src : Dictionary = srcs[source_index]
			var p : Vector3 = src.position
			if is_nan(p.x) or is_nan(p.z) or is_inf(p.x) or is_inf(p.z):
				return null
			for r in [base_radius * float(src.radius_scale), cleanup_radius * float(src.radius_scale)]:
				if is_nan(r):
					return null
				if level == UNBOUNDED:
					signature = signature * 31 + (1 if LoomWorldGrid.distance_to_footprint(p, world_bounds) <= r else 2)
					continue
				if is_inf(r) or r < 0.0:
					signature = signature * 31 + (3 if r > 0.0 else 4)
					continue
				if level <= 0 or level >= 1048576:
					return null
				var x0 := int(maxf(ceilf((p.x - r) / level) - 1.0, floorf(world_bounds.position.x / level)))
				var x1 := int(minf(floorf((p.x + r) / level), ceilf(world_bounds.end.x / level) - 1.0))
				var z0 := int(maxf(ceilf((p.z - r) / level) - 1.0, floorf(world_bounds.position.z / level)))
				var z1 := int(minf(floorf((p.z + r) / level), ceilf(world_bounds.end.z / level) - 1.0))
				if float(x1 - x0 + 1) * float(z1 - z0 + 1) > float(MAX_RUNTIME_CELLS_PER_LEVEL):
					return null
				signature = ClassDB.class_call_static(&"LoomKernels", &"world_reach_signature", p, r, level, world_bounds, x0, x1, z0, z1, signature)
	return signature

# Between full passes: the queued cells the sources want take their priority
# from where the sources that want them are now, as the full pass would give
# them.
func _refresh_queued_priorities(positions : PackedVector3Array) -> void:
	# Sources that have not moved give the priorities the cells already have.
	if positions == _priority_positions:
		return
	_priority_positions = positions
	var same_world := world_bounds == _centre_bounds
	_centre_bounds = world_bounds
	for key in _cells:
		var record : CellRecord = _cells[key]
		if record.state != CellState.Queued or not _targets_wanted.has(key):
			continue
		if not record.has_centre or not same_world:
			record.centre = get_cell_bounds(record.level, record.coord).get_center()
			record.has_centre = true
		var c := record.centre
		var nearest := INF
		for source_index in _targets_wanted[key]:
			var p := positions[source_index]
			nearest = minf(nearest, Vector2(p.x - c.x, p.z - c.z).length())
		record.distance = nearest

static func _note_wanted_by(wanted_by : Dictionary, key : Vector3i, source_index : int) -> void:
	if wanted_by.has(key):
		wanted_by[key].append(source_index)
	else:
		wanted_by[key] = PackedInt32Array([source_index])
