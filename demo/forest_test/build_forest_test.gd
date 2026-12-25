extends SceneTree
## Writes the forest test's meshes and graph:
##   godot --headless --path demo -s res://forest_test/build_forest_test.gd
## The results are committed; run this again after changing forest_assets.gd or
## the rules below.

const Assets = preload("res://forest_test/forest_assets.gd")
const DIR := "res://forest_test/"

## Trees closer than this are drawn in full, farther ones as a simple shape.
const TREE_SWAP_DISTANCE := 150.0
const GRASS_DISTANCE := 44.0
const UNDERSTORY_DISTANCE := 130.0

var _nodes : Array = []
var _links : Array = []

func _initialize() -> void:
	var meshes := _save_meshes()
	_trees(meshes)
	_understory(meshes)
	_grass(meshes)
	var graph := LoomGraphResource.new()
	graph.data = {
		"frames": [],
		"links": _links,
		"min_pos": Vector2.ZERO,
		"nodes": _nodes,
		"type": "flow_graph_nodes",
		"version": 1,
	}
	var err := ResourceSaver.save(graph, DIR + "graph_forest_test.tres")
	print("graph saved: ", error_string(err), ", ", _nodes.size(), " nodes, ", _links.size(), " links")
	quit()

func _save(resource : Resource, file : String) -> Resource:
	var path := DIR + file
	var err := ResourceSaver.save(resource, path)
	if err != OK:
		push_error("could not save %s: %s" % [path, error_string(err)])
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)

func _save_meshes() -> Dictionary:
	var solid : Material = _save(Assets.material(0.9), "meshes/foliage_material.tres")
	var stone : Material = _save(Assets.material(0.8), "meshes/rock_material.tres")
	var blades : Material = _save(Assets.material(0.7, true), "meshes/grass_material.tres")
	var built := {
		"conifer_a": Assets.conifer(11, 17.0, 26, 22, solid),
		"conifer_b": Assets.conifer(23, 13.0, 21, 20, solid),
		"broadleaf": Assets.broadleaf(37, 11.0, 9, solid),
		"far_conifer_a": Assets.far_tree(17.0, 0.16, 4.0, true, Assets.NEEDLES, solid, "far_conifer_a"),
		"far_conifer_b": Assets.far_tree(13.0, 0.16, 3.1, true, Assets.NEEDLES, solid, "far_conifer_b"),
		"far_broadleaf": Assets.far_tree(11.0, 0.5, 3.6, false, Assets.LEAVES, solid, "far_broadleaf"),
		"rock_a": Assets.rock(5, stone),
		"rock_b": Assets.rock(9, stone),
		"bush": Assets.bush(3, solid),
		"grass_a": Assets.grass_tuft(1, 14, blades),
		"grass_b": Assets.grass_tuft(2, 9, blades),
	}
	var saved := {}
	for key in built:
		var mesh : ArrayMesh = built[key]
		var triangles := mesh.surface_get_array_index_len(0) / 3
		saved[key] = _save(mesh, "meshes/%s.res" % key)
		print("%-14s %6d triangles" % [key, triangles])
	return saved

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

func _trees(meshes : Dictionary) -> void:
	_node("ground", "get_surface_data", { "group_name": "forest_ground" }, Vector2(0, 520))
	var trees := _layer("trees", 0.0, 64.0, 0.04, 1.2, 0.006, 0.42, 7.0, 0.5, 0.75, 1.35, 11)
	# The same weights in the same order: a point picks the same kind of tree
	# near and far.
	_spawn("trees_near", trees, 0.0, 1900.0, [
		_entry(meshes["conifer_a"], 5.0, 0.0, TREE_SWAP_DISTANCE),
		_entry(meshes["conifer_b"], 4.0, 0.0, TREE_SWAP_DISTANCE),
		_entry(meshes["broadleaf"], 2.0, 0.0, TREE_SWAP_DISTANCE),
	])
	_spawn("trees_far", trees, 160.0, 1900.0, [
		_entry(meshes["far_conifer_a"], 5.0, TREE_SWAP_DISTANCE, 0.0, false),
		_entry(meshes["far_conifer_b"], 4.0, TREE_SWAP_DISTANCE, 0.0, false),
		_entry(meshes["far_broadleaf"], 2.0, TREE_SWAP_DISTANCE, 0.0, false),
	])

func _understory(meshes : Dictionary) -> void:
	var rocks := _layer("rocks", 700.0, 32.0, 0.012, 0.8, 0.02, 0.0, 0.0, 0.5, 0.3, 1.2, 29)
	_spawn("rocks", rocks, 700.0, 1900.0, [
		_entry(meshes["rock_a"], 1.0, 0.0, UNDERSTORY_DISTANCE),
		_entry(meshes["rock_b"], 1.0, 0.0, UNDERSTORY_DISTANCE),
	])
	var bushes := _layer("bushes", 1100.0, 32.0, 0.1, 0.6, 0.015, 0.1, 4.0, 0.45, 0.7, 1.6, 47)
	_spawn("bushes", bushes, 1100.0, 1900.0, [
		_entry(meshes["bush"], 1.0, 0.0, UNDERSTORY_DISTANCE, false),
	])

func _grass(meshes : Dictionary) -> void:
	var grass := _layer("grass", 1500.0, 16.0, 6.0, 0.3, 0.03, 0.35, 5.0, 0.4, 0.45, 0.95, 71)
	_spawn("grass", grass, 1500.0, 1900.0, [
		_entry(meshes["grass_a"], 2.0, 0.0, GRASS_DISTANCE, false, 6.0),
		_entry(meshes["grass_b"], 1.0, 0.0, GRASS_DISTANCE, false, 6.0),
	])
