extends SceneTree
## Writes the graph of the realistic forest scene:
##   godot --headless --path demo -s res://forest_realistic/build_forest_realistic.gd
## The result is committed; run this again after changing the rules below.
## The meshes come from build_assets.gd and bake_impostors.gd (see README.md).

const DIR := "res://forest_realistic/"

## Distances (metres from the camera to the middle of a cell) at which the
## firs change to a lighter version: full, medium, light, two crossed pictures.
const FIR_MEDIUM := 26.0
const FIR_LIGHT := 62.0
const FIR_PICTURE := 150.0
const YOUNG_PICTURE := 70.0
const UNDERGROWTH_DISTANCE := 52.0
const HERB_NEAR := 14.0
const HERB_DISTANCE := 38.0
const GRASS_NEAR := 16.0
const FERN_NEAR := 20.0
const SAPLING_NEAR := 20.0
const ROCK_DISTANCE := 170.0
const DEADWOOD_DISTANCE := 110.0

var _nodes : Array = []
var _links : Array = []
var _areas := {}

func _initialize() -> void:
	_finish_far_firs()
	_node("ground", "get_surface_data", { "group_name": "forest_ground" }, Vector2(0, 900))
	_trees()
	_rocks_and_deadwood()
	_undergrowth()
	var graph := LoomGraphResource.new()
	graph.data = {
		"frames": [],
		"links": _links,
		"min_pos": Vector2.ZERO,
		"nodes": _nodes,
		"type": "flow_graph_nodes",
		"version": 1,
	}
	var err := ResourceSaver.save(graph, DIR + "graph_forest_realistic.tres")
	print("graph saved: ", error_string(err), ", ", _nodes.size(), " nodes, ", _links.size(), " links")
	quit()

func _mesh(mesh_name : String) -> Mesh:
	var mesh : Mesh = load(DIR + "meshes/" + mesh_name + ".res")
	if mesh == null:
		push_error("missing mesh " + mesh_name)
	return mesh

## The baked far trees get their material here, once their pictures are imported.
func _finish_far_firs() -> void:
	for tree in TALL + YOUNG:
		var path := DIR + "meshes/%s_far.res" % tree
		var mesh : ArrayMesh = load(path)
		mesh.surface_set_material(0, load(DIR + "materials/%s_far.tres" % tree))
		ResourceSaver.save(mesh, path, ResourceSaver.FLAG_COMPRESS)

const TALL := ["fir_a", "fir_b", "fir_c", "pine_a", "pine_b", "pine_c"]
const YOUNG := ["youngfir_a", "youngfir_b", "youngfir_c", "youngpine_a", "youngpine_b", "youngpine_c"]

## The meshes named `stem`_a, `stem`_b, ... that exist, with `suffix` after the letter.
func _family(stem : String, suffix : String = "") -> Array:
	var found := []
	for letter in "abcdefghijkl":
		if ResourceLoader.exists(DIR + "meshes/%s_%s%s.res" % [stem, letter, suffix]):
			found.append("%s_%s" % [stem, letter])
	return found

func _even(names : Array, weight : float = 1.0) -> Array:
	var weights := []
	weights.resize(names.size())
	weights.fill(weight)
	return weights

func _node(node_name : String, template : String, settings : Dictionary, at : Vector2) -> StringName:
	_nodes.append({
		"args_port": {},
		"name": StringName(node_name),
		"position": at,
		"settings": settings,
		"show_disconnected_inputs": false,
		"template": template,
	})
	return StringName(node_name)

func _link(from : StringName, to : StringName, to_port : int = 0) -> void:
	_links.append({ "from_node": from, "from_port": 0, "keep_alive": false, "to_node": to, "to_port": to_port })

func _entry(mesh : Mesh, weight : float, begin : float, end : float, shadows : bool = true, margin : float = 12.0, only_shadow : bool = false) -> LoomMeshSpawnEntry:
	var entry := LoomMeshSpawnEntry.new()
	entry.mesh = mesh
	entry.weight = weight
	entry.visibility_range_begin = begin
	entry.visibility_range_end = end
	if begin > 0.0:
		entry.visibility_range_begin_margin = margin
	if end > 0.0:
		entry.visibility_range_end_margin = margin
	entry.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if only_shadow:
		entry.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	entry.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	return entry

func _entries(list : Array) -> Array[LoomMeshSpawnEntry]:
	var typed : Array[LoomMeshSpawnEntry] = []
	typed.assign(list)
	return typed

## How far past its own edges a 32 m cell works out the solid things (trunks,
## rocks, logs, stumps). Points are seeded by where they are, so two neighbour
## cells agree about what stands in the strip they both look at, and nothing
## placed later ends up inside a solid that belongs to the cell next door.
const REACH := 8.0

## Two logs, each in four rolls (see _build_logs in build_assets.gd).
const LOGS := ["dead_trunk", "dead_trunk_r1", "dead_trunk_r2", "dead_trunk_r3", "log_2", "log_2_r1", "log_2_r2", "log_2_r3"]

## Tall trees stand on the low side of their foot (the roots spread 0.7 m), a little into the ground,
## and lean up to 3 degrees off straight.
const TREE_SETTLE := [0.7, 0.7, 0.0, 0.08, 3.0]

## First half of a layer, generated per cell of `cell` metres: sample the
## ground, then weight the points by patches of noise and by the slope. With a
## `reach` the sample runs that far past the cell (see REACH) and is not cut
## back to the cell here; _own_cell does that before spawning. Returns the last
## node; passes that change the density attach to it, then _end.
func _begin(prefix : String, row : float, cell : float, density : float, patch_scale : float, patch_bias : float,
		slope_power : float, layer_seed : int, reach : float = 0.0, on_the_slope : bool = false) -> StringName:
	# One marker per cell size, and one bounds node per reach, for all the layers.
	var shared := "cells_%d_reach_%d" % [int(cell), int(reach)]
	var bounds := StringName(shared + "_bounds")
	if not _areas.has(shared):
		_areas[shared] = true
		var marker := _node(shared, "grid_size", { "cell_size": cell, "label": "%d m cells" % int(cell) }, Vector2(-500, row))
		_node(shared + "_bounds", "get_execution_bounds", { "margin": reach }, Vector2(-280, row))
		_link(marker, bounds)
	var sampler := _node(prefix + "_sampler", "surface_sampler", {
		"points_per_square_meter": density,
		"random_seed": layer_seed,
		"use_bounding_shape": true,
		"align_to_normal": on_the_slope,
	}, Vector2(460, row + 60))
	_link(&"ground", sampler, 0)
	_link(bounds, sampler, 1)
	var last := sampler
	if reach <= 0.0:
		last = _node(prefix + "_cull", "cull_points_outside_bounds", {}, Vector2(700, row + 60))
		_link(sampler, last)
	# Patches: clearings and thickets that run across cell edges, since the
	# noise is read at world positions.
	var patches := _node(prefix + "_patches", "noise", {
		"out_name": "density",
		"in_scale": patch_scale,
		"noise_bias": patch_bias,
		"noise_amplitude": 1.0,
		"sample_space": LoomNoiseNodeSettings.eSampleSpace.XZ2D,
		"noise_type": LoomNoiseNodeSettings.eNoiseType.Simplex,
		"fractal_type": LoomNoiseNodeSettings.eFractalType.FBM,
		"fractal_octaves": 3,
		"random_seed": layer_seed + 100,
	}, Vector2(940, row + 60))
	_link(last, patches)
	var slope := _node(prefix + "_slope", "normal_to_density", {
		"strength": slope_power,
		"density_mode": LoomNormalToDensityNodeSettings.eDensityMode.Multiply,
	}, Vector2(1180, row + 60))
	_link(patches, slope)
	return slope

## Second half of a layer: keep the points dense enough, vary their transforms
## and give each the box it takes up on the ground (`room` is half its width
## at scale 1; the box grows with the point's scale). With `settle` the points
## are then let down onto the ground: [half width, half depth, how far they
## lean with the slope (0 to 1), how deep they sink, random lean in degrees].
func _end(prefix : String, from : StringName, row : float, keep_above : float, scale_min : float, scale_max : float,
		layer_seed : int, room : float, settle : Array = []) -> StringName:
	var lean : float = settle[4] if settle.size() > 4 else 0.0
	var keep := _node(prefix + "_keep", "density_filter", { "lower_bound": keep_above, "upper_bound": 1000.0 }, Vector2(1900, row + 60))
	_link(from, keep)
	var xform := _node(prefix + "_vary", "transform_points", {
		"rotation_min": Vector3(-lean, 0, -lean),
		"rotation_max": Vector3(lean, 360, lean),
		"scale_min": Vector3.ONE * scale_min,
		"scale_max": Vector3.ONE * scale_max,
		"random_seed": layer_seed + 200,
	}, Vector2(2140, row + 60))
	_link(keep, xform)
	if not settle.is_empty():
		# Nothing is left with an edge in the air: the ground is read under the
		# middle and the ends of the footprint, and the point comes down to it.
		var settled := _node(prefix + "_settle", "settle_on_surface", {
			"footprint": Vector2(settle[0], settle[1]),
			"follow_slope": settle[2],
			"sink": settle[3],
		}, Vector2(2260, row - 40))
		_link(xform, settled, 0)
		_link(&"ground", settled, 1)
		xform = settled
	return _room(prefix, xform, row, room, true)

## The box a point takes up, for the passes that keep things out of each other.
## It is tall so that neighbours up or down a slope still meet.
func _room(prefix : String, from : StringName, row : float, room : float, scaled : bool) -> StringName:
	var box := _node(prefix + "_room", "bounds_modifier", {
		"mode": LoomBoundsModifierNodeSettings.eMode.Set,
		"bounds_min": Vector3(-room, -6.0, -room),
		"bounds_max": Vector3(room, 6.0, room),
	}, Vector2(2380, row + 60))
	_link(from, box)
	if not scaled:
		return box
	var grown := _node(prefix + "_room_scaled", "apply_scale_to_bounds", { "reset_scale": false }, Vector2(2620, row + 60))
	_link(box, grown)
	return grown

## A pass that fits a layer into what is already there: drops the points whose
## box touches a box of `solids`.
func _fit(prefix : String, from : StringName, solids : StringName, row : float, step : int = 0) -> StringName:
	var fit := _node("%s_fit%s" % [prefix, "" if step == 0 else "_%d" % step], "difference", {}, Vector2(2860 + 240 * step, row + 60))
	_link(from, fit, 0)
	_link(solids, fit, 1)
	return fit

## Several sets of points as one.
func _together(node_name : String, sets : Array, row : float) -> StringName:
	var merged := _node(node_name, "merge", {}, Vector2(3400, row))
	for set_name in sets:
		_link(set_name, merged)
	return merged

## A pass that weights a layer by how far each point is from the nearest point
## of `targets`: writes that distance as `attribute` (0 touching, 1 at `reach`
## metres or more) and then sets the density with `formula`.
func _weigh(prefix : String, from : StringName, targets : StringName, row : float, attribute : String, reach : float, formula : String) -> StringName:
	var measure := _node("%s_%s" % [prefix, attribute], "distance", { "out_name": attribute, "max_distance": reach }, Vector2(1420, row + 60))
	_link(from, measure, 0)
	_link(targets, measure, 1)
	var weigh := _node("%s_%s_weight" % [prefix, attribute], "expression", { "expression": formula, "out_name": "density" }, Vector2(1660, row + 60))
	_link(measure, weigh)
	return weigh

## Cuts a layer that was worked out past its cell back to the cell.
func _own_cell(prefix : String, from : StringName, row : float) -> StringName:
	var cull := _node(prefix + "_own", "cull_points_outside_bounds", {}, Vector2(3640, row + 60))
	_link(from, cull)
	return cull

func _spawn(prefix : String, from : StringName, row : float, column : float, entries : Array) -> void:
	var spawner := _node(prefix + "_spawn", "spawn_meshes", {
		"mesh_entries": _entries(entries),
		# Without a seed of its own every spawner is given a different one, and a
		# tree would turn into another tree when it changes version.
		"random_seed": 4242,
		"use_vertex_colors": false,
	}, Vector2(column, row))
	_link(from, spawner)


## One spawner per version of a set of meshes. Every spawner lists the same
## weights in the same order and has the same seed, so a point picks the same
## plant in each version.
func _banded(prefix : String, from : StringName, row : float, names : Array, weights : Array, bands : Array) -> void:
	for b in bands.size():
		var band : Dictionary = bands[b]
		var entries := []
		for i in names.size():
			entries.append(_entry(_mesh(names[i] + band.suffix), weights[i], band.begin, band.end, band.shadows, band.get("margin", 8.0)))
		_spawn("%s_%s" % [prefix, band.name], from, row + 150.0 * b, 1900.0, entries)
		# A band with "shadow" is not drawn into the shadow maps itself: the
		# lighter version named there is, in its place and unseen. A shadow does
		# not show the detail of what casts it.
		if band.has("shadow"):
			var casters := []
			for i in names.size():
				casters.append(_entry(_mesh(names[i] + band.shadow), weights[i], band.begin, band.end, true, band.get("margin", 8.0), true))
			_spawn("%s_%s_shadow" % [prefix, band.name], from, row + 150.0 * b + 70.0, 2200.0, casters)

var _trunks : StringName
var _solids : StringName

## Pass 1: the tall firs and pines. Everything else has to fit around their trunks.
func _trees() -> void:
	var trees := _end("trees", _begin("trees", 0.0, 32.0, 0.04, 0.006, 0.46, 7.0, 11, REACH), 0.0, 0.5, 0.85, 1.3, 11, 0.5, TREE_SETTLE)
	_trunks = trees
	_banded("trees", _own_cell("trees", trees, 0.0), 0.0, TALL, [3.0, 4.0, 4.0, 2.0, 2.5, 2.5], [
		{ "name": "full", "suffix": "_A", "begin": 0.0, "end": FIR_MEDIUM, "shadows": false, "shadow": "_B", "margin": 5.0 },
		{ "name": "medium", "suffix": "_B", "begin": FIR_MEDIUM, "end": FIR_LIGHT, "shadows": false, "shadow": "_C" },
		{ "name": "light", "suffix": "_C", "begin": FIR_LIGHT, "end": FIR_PICTURE, "shadows": false, "margin": 12.0 },
	])
	# Beyond that the trees are pictures, placed per 64 m cell so that the far
	# cells hold nothing else. The same rules and seeds give the same trees; the
	# pictures start a little early because a 64 m cell is judged by its own
	# middle, up to 23 m away from the middle of the 32 m cell a tree is in.
	var far := _end("far_trees", _begin("far_trees", 300.0, 64.0, 0.04, 0.006, 0.46, 7.0, 11), 300.0, 0.5, 0.85, 1.3, 11, 0.5, TREE_SETTLE)
	_banded("far_trees", _own_cell("far_trees", far, 300.0), 300.0, TALL, [3.0, 4.0, 4.0, 2.0, 2.5, 2.5], [
		{ "name": "picture", "suffix": "_far", "begin": FIR_PICTURE - 24.0, "end": 0.0, "shadows": false, "margin": 6.0 },
	])

## Pass 2: young trees, 4 to 11 m, come up where the tall ones leave a gap and
## stand clear of their trunks.
func _young_trees() -> StringName:
	var young := _begin("young", 500.0, 32.0, 0.03, 0.012, 0.4, 6.0, 17, REACH)
	young = _weigh("young", young, _trunks, 500.0, "tree_gap", 5.0, "density * (0.25 + 1.15 * tree_gap)")
	young = _fit("young", _end("young", young, 500.0, 0.5, 0.6, 1.1, 17, 0.9, [0.2, 0.2, 0.0, 0.04, 4.0]), _trunks, 500.0)
	_banded("young", _own_cell("young", young, 500.0), 500.0, YOUNG, _even(YOUNG), [
		{ "name": "full", "suffix": "_A", "begin": 0.0, "end": FIR_MEDIUM, "shadows": false, "shadow": "_B", "margin": 5.0 },
		{ "name": "medium", "suffix": "_B", "begin": FIR_MEDIUM, "end": YOUNG_PICTURE, "shadows": true },
		{ "name": "picture", "suffix": "_far", "begin": YOUNG_PICTURE, "end": 0.0, "shadows": false, "margin": 10.0 },
	])
	# Later passes only have to keep off the stem, not the whole crown.
	return _room("young_stems", young, 650.0, 0.2, false)

## Passes 3 to 6: boulders and rocks keep clear of the trees, logs need room to
## lie between them, stumps and litter take what is left. Trunks, stems, rocks,
## logs and stumps together are the solids the undergrowth grows around.
func _rocks_and_deadwood() -> void:
	var standing := _together("standing_trees", [_trunks, _young_trees()], 900.0)
	var boulders := _end("boulders", _begin("boulders", 1000.0, 32.0, 0.0018, 0.015, 0.2, 0.0, 23, REACH), 1000.0, 0.5, 1.5, 3.0, 23, 0.85, [0.5, 0.75, 0.7, 0.15])
	boulders = _fit("boulders", boulders, standing, 1000.0)
	_banded("boulders", _own_cell("boulders", boulders, 1000.0), 1000.0, ["boulder"], [1.0],
		[{ "name": "all", "suffix": "", "begin": 0.0, "end": ROCK_DISTANCE * 1.4, "shadows": true, "margin": 15.0 }])
	var rocks := _end("rocks", _begin("rocks", 1300.0, 32.0, 0.009, 0.02, 0.1, 0.0, 29, REACH), 1300.0, 0.5, 0.35, 1.5, 29, 0.85, [0.8, 0.9, 0.8, 0.05])
	rocks = _fit("rocks", rocks, _together("trees_and_boulders", [standing, boulders], 1200.0), 1300.0)
	var names := []
	for i in range(1, 14):
		names.append("rock_%02d" % i)
	_banded("rocks", _own_cell("rocks", rocks, 1300.0), 1300.0, names, _even(names), [{ "name": "all", "suffix": "", "begin": 0.0, "end": ROCK_DISTANCE, "shadows": true, "margin": 15.0 }])
	standing = _together("trees_and_rocks", [standing, boulders, rocks], 1500.0)

	# A log is tested as a square nearly as wide as the log is long, so that it
	# has room whichever way it lies.
	var logs := _end("logs", _begin("logs", 1700.0, 32.0, 0.007, 0.03, 0.15, 3.0, 53, REACH, true), 1700.0, 0.45, 0.8, 1.3, 53, 1.4, [1.5, 0.2, 1.0, 0.05])
	logs = _fit("logs", logs, standing, 1700.0)
	_banded("logs", _own_cell("logs", logs, 1700.0), 1700.0, LOGS, [3.0, 3.0, 3.0, 3.0, 2.0, 2.0, 2.0, 2.0],
		[{ "name": "all", "suffix": "", "begin": 0.0, "end": DEADWOOD_DISTANCE, "shadows": true, "margin": 10.0 }])
	# What grows later is kept off the log itself: boxes along its length.
	var lengths : Array[Vector3] = []
	for x in [-1.5, -1.0, -0.5, 0.0, 0.5, 1.0, 1.5]:
		lengths.append(Vector3(x, 0.0, 0.0))
	var parts := _node("log_parts", "point_offsets", { "offsets": lengths, "scale_offsets_by_anchor_size": true }, Vector2(3400, 1760.0))
	_link(logs, parts)
	var log_boxes := _room("log_parts", parts, 1850.0, 0.3, false)

	var stumps := _end("stumps", _begin("stumps", 2100.0, 32.0, 0.004, 0.03, 0.15, 3.0, 59, REACH), 2100.0, 0.45, 0.8, 1.4, 59, 0.7, [0.6, 0.6, 0.5, 0.04])
	stumps = _fit("stumps", stumps, _together("standing_and_logs", [standing, log_boxes], 2000.0), 2100.0)
	_banded("stumps", _own_cell("stumps", stumps, 2100.0), 2100.0, ["stump_1", "stump_2"], [1.0, 1.0],
		[{ "name": "all", "suffix": "", "begin": 0.0, "end": DEADWOOD_DISTANCE, "shadows": true, "margin": 10.0 }])
	_solids = _together("solids", [standing, log_boxes, stumps], 2300.0)

	# Fallen branches and bark lie where they fell: mostly within a few metres of a trunk.
	var litter := _begin("litter", 2500.0, 32.0, 0.06, 0.03, 0.35, 3.0, 61, 0.0, true)
	litter = _weigh("litter", litter, _trunks, 2500.0, "from_trunk", 7.0, "density * (1.5 - 1.3 * from_trunk)")
	litter = _fit("litter", _end("litter", litter, 2500.0, 0.45, 0.8, 1.6, 61, 0.2), _solids, 2500.0)
	var bark := _family("bark")
	_banded("litter", litter, 2500.0, ["branch_a", "branch_b", "branch_c"] + bark, [1.0, 1.0, 1.0] + _even(bark, 0.6),
		[{ "name": "all", "suffix": "", "begin": 0.0, "end": DEADWOOD_DISTANCE * 0.5, "shadows": false, "margin": 8.0 }])

## The last passes, per 16 m cell: bushes, saplings, flowers and grass come up
## where the trees leave light; ferns and nettles like the foot of a rock, a log
## or a trunk; and none of them grows through a solid.
func _undergrowth() -> void:
	var near_far := func(near : float, far : float, shadows : bool = false) -> Array:
		return [{ "name": "full", "suffix": "_A", "begin": 0.0, "end": near, "shadows": shadows, "margin": 4.0 },
			{ "name": "light", "suffix": "_B", "begin": near, "end": far, "shadows": false, "margin": 4.0 }]
	var bushes := _begin("bushes", 2900.0, 16.0, 0.05, 0.02, 0.3, 4.0, 63)
	bushes = _weigh("bushes", bushes, _trunks, 2900.0, "tree_gap", 5.0, "density * (0.5 + 0.9 * tree_gap)")
	bushes = _fit("bushes", _end("bushes", bushes, 2900.0, 0.5, 0.8, 1.5, 63, 0.4), _solids, 2900.0)
	_banded("bushes", bushes, 2900.0, _family("bush", "_A"), _even(_family("bush", "_A")), near_far.call(22.0, UNDERGROWTH_DISTANCE + 12.0, true))

	var saplings := _begin("saplings", 3300.0, 16.0, 0.07, 0.02, 0.25, 4.0, 67)
	saplings = _weigh("saplings", saplings, _trunks, 3300.0, "tree_gap", 6.0, "density * (0.55 + 0.9 * tree_gap)")
	saplings = _fit("saplings", _end("saplings", saplings, 3300.0, 0.5, 0.8, 1.9, 67, 0.25), _solids, 3300.0)
	_banded("saplings", saplings, 3300.0, ["sapling_a", "sapling_b", "sapling_c", "pinesap_a", "pinesap_b", "pinesap_c"], _even(range(6)),
		near_far.call(SAPLING_NEAR, UNDERGROWTH_DISTANCE, true))

	var ferns := _begin("ferns", 3700.0, 16.0, 0.6, 0.025, 0.25, 4.0, 83, 0.0, true)
	ferns = _weigh("ferns", ferns, _solids, 3700.0, "from_solid", 3.0, "density * (1.45 - 0.6 * from_solid)")
	ferns = _fit("ferns", _end("ferns", ferns, 3700.0, 0.5, 0.8, 1.6, 83, 0.22), _solids, 3700.0)
	_banded("ferns", ferns, 3700.0, ["fern_a", "fern_b", "fern_c", "fern_d"], [2.0, 1.0, 1.0, 2.0], near_far.call(FERN_NEAR, UNDERGROWTH_DISTANCE))

	# Plants of the shade, in colonies at the foot of the solids.
	var shade := _family("nettle", "_A") + _family("shrub", "_A") + _family("periwinkle", "_A")
	var shady := _begin("shade_plants", 4100.0, 16.0, 0.9, 0.05, 0.12, 4.0, 89, 0.0, true)
	shady = _weigh("shade_plants", shady, _solids, 4100.0, "from_solid", 4.0, "density * (1.5 - 0.8 * from_solid)")
	shady = _fit("shade_plants", _end("shade_plants", shady, 4100.0, 0.5, 0.8, 1.5, 89, 0.15), _solids, 4100.0)
	_banded("shade_plants", shady, 4100.0, shade, _even(shade), near_far.call(HERB_NEAR, HERB_DISTANCE))

	# Plants of the light, in the gaps between the trees.
	var light := _family("weed", "_A") + _family("dandelion", "_A") + _family("sorrel", "_A")
	var sunny := _begin("light_plants", 4500.0, 16.0, 1.2, 0.05, 0.1, 4.0, 91, 0.0, true)
	sunny = _weigh("light_plants", sunny, _trunks, 4500.0, "tree_gap", 5.0, "density * (0.4 + 1.2 * tree_gap)")
	sunny = _fit("light_plants", _end("light_plants", sunny, 4500.0, 0.5, 0.8, 1.5, 91, 0.12), _solids, 4500.0)
	_banded("light_plants", sunny, 4500.0, light, _even(light), near_far.call(HERB_NEAR, HERB_DISTANCE))

	var stones := _begin("stones", 4900.0, 16.0, 0.2, 0.06, 0.0, 0.0, 93, 0.0, true)
	stones = _fit("stones", _end("stones", stones, 4900.0, 0.5, 0.35, 0.9, 93, 0.12), _solids, 4900.0)
	_banded("stones", stones, 4900.0, ["stone_a", "stone_b", "stone_c"], [1.0, 1.0, 1.0],
		[{ "name": "all", "suffix": "", "begin": 0.0, "end": HERB_DISTANCE, "shadows": false, "margin": 4.0 }])

	var grass := _begin("grass", 5300.0, 16.0, 7.0, 0.035, 0.3, 5.0, 97, 0.0, true)
	grass = _weigh("grass", grass, _trunks, 5300.0, "tree_gap", 5.0, "density * (0.7 + 0.6 * tree_gap)")
	grass = _fit("grass", _end("grass", grass, 5300.0, 0.45, 0.9, 1.7, 97, 0.1), _solids, 5300.0)
	_banded("grass", grass, 5300.0, ["grass_small_a", "grass_small_b", "grass_mid_b", "grass_mid_c", "grass_tall_a", "grass_tall_b", "grass_tall_c", "grass_large_b"],
		[2.0, 2.0, 2.0, 2.0, 1.0, 1.0, 1.0, 1.0], near_far.call(GRASS_NEAR, UNDERGROWTH_DISTANCE - 6.0))
