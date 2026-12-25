extends SceneTree
## Writes the graph of the realistic forest scene:
##   godot --headless --path demo -s res://forest_realistic/build_forest_realistic.gd
## The result is committed; run this again after changing the rules below.
## The meshes come from build_assets.gd and bake_impostors.gd (see README.md).

const DIR := "res://forest_realistic/"

## Distances (metres from the camera to the middle of a cell) at which the
## firs change to a lighter version: full, medium, light, two crossed pictures.
const FIR_MEDIUM := 26.0
const FIR_LIGHT := 80.0
const FIR_PICTURE := 160.0
const UNDERGROWTH_DISTANCE := 52.0
const GRASS_NEAR := 16.0
const FERN_NEAR := 20.0
const SAPLING_NEAR := 20.0
const ROCK_DISTANCE := 170.0
const DEADWOOD_DISTANCE := 110.0

var _nodes : Array = []
var _links : Array = []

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

## The baked far firs get their material here, once their pictures are imported.
func _finish_far_firs() -> void:
	for tree in ["a", "b", "c"]:
		var path := DIR + "meshes/fir_%s_far.res" % tree
		var mesh : ArrayMesh = load(path)
		mesh.surface_set_material(0, load(DIR + "materials/fir_%s_far.tres" % tree))
		ResourceSaver.save(mesh, path, ResourceSaver.FLAG_COMPRESS)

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

func _entry(mesh : Mesh, weight : float, begin : float, end : float, shadows : bool = true, margin : float = 12.0) -> LoomMeshSpawnEntry:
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
	entry.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	return entry

func _entries(list : Array) -> Array[LoomMeshSpawnEntry]:
	var typed : Array[LoomMeshSpawnEntry] = []
	typed.assign(list)
	return typed

## One layer of the forest, generated per cell of `cell` metres: sample the
## ground inside the cell, thin it out in patches and on slopes, vary the
## transforms. Returns the name of the last node; spawners attach to it.
func _layer(prefix : String, row : float, cell : float, density : float, extents : float, patch_scale : float, patch_bias : float,
		slope_power : float, keep_above : float, scale_min : float, scale_max : float, layer_seed : int) -> StringName:
	var marker := _node(prefix + "_cells", "grid_size", { "cell_size": cell, "label": "%s %d m" % [prefix.capitalize(), int(cell)] }, Vector2(0, row))
	var bounds := _node(prefix + "_bounds", "get_execution_bounds", {}, Vector2(220, row))
	_link(marker, bounds)
	var sampler := _node(prefix + "_sampler", "surface_sampler", {
		"points_per_square_meter": density,
		"point_extents": Vector3.ONE * extents,
		"random_seed": layer_seed,
		"use_bounding_shape": true,
	}, Vector2(460, row + 60))
	_link(&"ground", sampler, 0)
	_link(bounds, sampler, 1)
	var cull := _node(prefix + "_cull", "cull_points_outside_bounds", {}, Vector2(700, row + 60))
	_link(sampler, cull)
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
	_link(cull, patches)
	var slope := _node(prefix + "_slope", "normal_to_density", {
		"strength": slope_power,
		"density_mode": LoomNormalToDensityNodeSettings.eDensityMode.Multiply,
	}, Vector2(1180, row + 60))
	_link(patches, slope)
	var keep := _node(prefix + "_keep", "density_filter", { "lower_bound": keep_above, "upper_bound": 1000.0 }, Vector2(1420, row + 60))
	_link(slope, keep)
	var xform := _node(prefix + "_vary", "transform_points", {
		"rotation_max": Vector3(0, 360, 0),
		"scale_min": Vector3.ONE * scale_min,
		"scale_max": Vector3.ONE * scale_max,
		"random_seed": layer_seed + 200,
	}, Vector2(1660, row + 60))
	_link(keep, xform)
	return xform

func _spawn(prefix : String, from : StringName, row : float, column : float, entries : Array) -> void:
	var spawner := _node(prefix + "_spawn", "spawn_meshes", {
		"mesh_entries": _entries(entries),
		"use_vertex_colors": false,
	}, Vector2(column, row))
	_link(from, spawner)
	var out := _node(prefix + "_out", "output", { "name": prefix }, Vector2(column + 240, row))
	_link(spawner, out)


## One spawner per version of a set of meshes. Every spawner lists the same
## weights in the same order, so a point picks the same plant in each version.
func _banded(prefix : String, from : StringName, row : float, names : Array, weights : Array, bands : Array) -> void:
	for b in bands.size():
		var band : Dictionary = bands[b]
		var entries := []
		for i in names.size():
			entries.append(_entry(_mesh(names[i] + band.suffix), weights[i], band.begin, band.end, band.shadows, band.get("margin", 8.0)))
		_spawn("%s_%s" % [prefix, band.name], from, row + 150.0 * b, 1900.0, entries)

## Trees grow straight up whatever the slope; wood, ferns and grass lie on it.
func _on_the_slope(prefix : String) -> void:
	for node in _nodes:
		if node.name == StringName(prefix + "_sampler"):
			node.settings["align_to_normal"] = true

func _trees() -> void:
	var trees := _layer("trees", 0.0, 32.0, 0.035, 1.2, 0.006, 0.42, 7.0, 0.5, 0.85, 1.3, 11)
	_banded("firs", trees, 0.0, ["fir_a", "fir_b", "fir_c"], [3.0, 4.0, 4.0], [
		{ "name": "full", "suffix": "_A", "begin": 0.0, "end": FIR_MEDIUM, "shadows": true, "margin": 5.0 },
		{ "name": "medium", "suffix": "_B", "begin": FIR_MEDIUM, "end": FIR_LIGHT, "shadows": true },
		{ "name": "light", "suffix": "_C", "begin": FIR_LIGHT, "end": FIR_PICTURE, "shadows": false, "margin": 12.0 },
		{ "name": "picture", "suffix": "_far", "begin": FIR_PICTURE, "end": 0.0, "shadows": false, "margin": 12.0 },
	])

func _rocks_and_deadwood() -> void:
	var rocks := _layer("rocks", 1100.0, 32.0, 0.007, 0.8, 0.02, 0.05, 0.0, 0.5, 0.35, 1.5, 29)
	var names := []
	var weights := []
	for i in range(1, 14):
		names.append("rock_%02d" % i)
		weights.append(1.0)
	_banded("rocks", rocks, 1100.0, names, weights, [{ "name": "all", "suffix": "", "begin": 0.0, "end": ROCK_DISTANCE, "shadows": true, "margin": 15.0 }])
	var wood := _layer("deadwood", 1500.0, 32.0, 0.012, 0.6, 0.03, 0.1, 3.0, 0.45, 0.8, 1.4, 53)
	_on_the_slope("deadwood")
	_banded("deadwood", wood, 1500.0, ["stump_1", "stump_2", "dead_trunk", "branch_a", "branch_b", "branch_c"], [1.0, 1.0, 2.5, 3.0, 3.0, 3.0],
		[{ "name": "all", "suffix": "", "begin": 0.0, "end": DEADWOOD_DISTANCE, "shadows": true, "margin": 10.0 }])

func _undergrowth() -> void:
	var saplings := _layer("saplings", 1900.0, 16.0, 0.05, 0.5, 0.02, 0.2, 4.0, 0.5, 0.8, 1.9, 67)
	_banded("saplings", saplings, 1900.0, ["sapling_a", "sapling_b", "sapling_c"], [1.0, 1.0, 1.0], [
		{ "name": "full", "suffix": "_A", "begin": 0.0, "end": SAPLING_NEAR, "shadows": true, "margin": 4.0 },
		{ "name": "light", "suffix": "_B", "begin": SAPLING_NEAR, "end": UNDERGROWTH_DISTANCE, "shadows": false, "margin": 4.0 },
	])
	var ferns := _layer("ferns", 2400.0, 16.0, 0.45, 0.4, 0.025, 0.22, 4.0, 0.5, 0.8, 1.6, 83)
	_on_the_slope("ferns")
	_banded("ferns", ferns, 2400.0, ["fern_a", "fern_b", "fern_c", "fern_d"], [2.0, 1.0, 1.0, 2.0],
		[{ "name": "full", "suffix": "_A", "begin": 0.0, "end": FERN_NEAR, "shadows": false, "margin": 4.0 },
		{ "name": "light", "suffix": "_B", "begin": FERN_NEAR, "end": UNDERGROWTH_DISTANCE, "shadows": false, "margin": 4.0 }])
	var grass := _layer("grass", 2800.0, 16.0, 7.0, 0.2, 0.035, 0.3, 5.0, 0.45, 0.9, 1.7, 97)
	_on_the_slope("grass")
	_banded("grass", grass, 2800.0, ["grass_small_a", "grass_small_b", "grass_mid_b", "grass_mid_c", "grass_tall_a", "grass_tall_b", "grass_tall_c", "grass_large_b"],
		[2.0, 2.0, 2.0, 2.0, 1.0, 1.0, 1.0, 1.0], [
		{ "name": "full", "suffix": "_A", "begin": 0.0, "end": GRASS_NEAR, "shadows": false, "margin": 3.0 },
		{ "name": "light", "suffix": "_B", "begin": GRASS_NEAR, "end": UNDERGROWTH_DISTANCE - 6.0, "shadows": false, "margin": 3.0 },
	])
