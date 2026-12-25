extends SceneTree
## Turns the Poly Haven models (CC0) into the meshes and materials of the
## realistic forest scene. The sources are not part of the project:
##
##   FOREST_REDUCED  folder with the thinned firs, saplings and grass that
##                   tools/reduce_cards.py writes (name.json + name.bin)
##   FOREST_MODELS   folder with the downloaded Poly Haven models, one folder
##                   per model, as tools/fetch_polyhaven.py leaves them
##
##   godot --headless --path demo -s res://forest_realistic/build_assets.gd
##
## See README.md in this folder for the whole pipeline.

const ROOT := "res://forest_realistic/"
const TEX := ROOT + "textures/"

var _materials := {}
var _report : Array[String] = []

func _initialize() -> void:
	var reduced := OS.get_environment("FOREST_REDUCED")
	var models := OS.get_environment("FOREST_MODELS")
	if reduced.is_empty() or models.is_empty():
		push_error("Set FOREST_REDUCED and FOREST_MODELS (see the head of this file).")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT + "meshes"))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT + "materials"))
	_make_materials()
	_build_firs(reduced)
	_build_saplings(reduced)
	_build_pines_and_young_trees(reduced)
	_build_grass(reduced)
	_build_models(models)
	for line in _report:
		print(line)
	print("build_assets: %d meshes" % _report.size())
	quit()

# --- Materials -----------------------------------------------------------------------------

func _foliage(name : String, stem : String, settings : Dictionary) -> void:
	var material := ShaderMaterial.new()
	material.shader = load(ROOT + "shaders/foliage.gdshader")
	material.set_shader_parameter("albedo_map", load(TEX + stem + "_albedo.png"))
	material.set_shader_parameter("normal_map", load(TEX + stem + "_normal.jpg"))
	material.set_shader_parameter("arm_map", load(TEX + stem + "_arm.jpg"))
	for key in settings:
		material.set_shader_parameter(key, settings[key])
	_keep(name, material)

func _solid(name : String, stem : String, triplanar : float = 0.0, uv_scale := Vector3.ONE, uv_offset := Vector3.ZERO) -> void:
	var material := ORMMaterial3D.new()
	material.albedo_texture = load(TEX + stem + "_albedo.jpg")
	material.orm_texture = load(TEX + stem + "_arm.jpg")
	material.normal_enabled = true
	material.normal_texture = load(TEX + stem + "_normal.jpg")
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	if triplanar > 0.0:
		material.uv1_triplanar = true
		material.uv1_scale = Vector3.ONE * triplanar
	else:
		material.uv1_scale = uv_scale
		material.uv1_offset = uv_offset
	_keep(name, material)

func _keep(name : String, material : Material) -> void:
	var path := ROOT + "materials/" + name + ".tres"
	ResourceSaver.save(material, path)
	material.take_over_path(path)
	_materials[name] = material

func _make_materials() -> void:
	_foliage("fir_twig", "fir_twig", { "sway": 0.22, "sway_height": 14.0, "flutter": 0.012, "backlight": Color(0.10, 0.14, 0.05), "flip_back_faces": false, "normal_strength": 0.5, "tint": Color(0.62, 0.78, 0.52) })
	_foliage("sapling_twig", "fir_twig", { "sway": 0.05, "sway_height": 1.2, "flutter": 0.006, "backlight": Color(0.12, 0.17, 0.05), "flip_back_faces": false, "normal_strength": 0.5, "tint": Color(0.8, 0.88, 0.7) })
	_foliage("fern", "fern", { "sway": 0.05, "sway_height": 0.5, "flutter": 0.008, "backlight": Color(0.20, 0.30, 0.08) })
	_foliage("grass", "grass", { "sway": 0.05, "sway_height": 0.3, "flutter": 0.004, "backlight": Color(0.22, 0.30, 0.08), "alpha_cut": 0.35 })
	_solid("fir_bark", "fir_bark", 0.0, Vector3(1.2, 1.2, 1.0), Vector3(0.0, 0.9, 0.0))
	# The trunks' own maps are scans with stretched filling between the patches,
	# which shows once the trunks are simplified (and one trunk has no texture
	# coordinates at all): the repeating bark map is laid on by position instead.
	_solid("fir_trunk", "fir_bark", 0.5)
	_solid("sapling_branch", "sapling_branch")
	_foliage("pine_twig", "pine_twig", { "sway": 0.22, "sway_height": 14.0, "flutter": 0.012, "backlight": Color(0.10, 0.14, 0.05), "flip_back_faces": false, "normal_strength": 0.5, "tint": Color(0.66, 0.8, 0.5) })
	_foliage("young_pine_twig", "pine_twig", { "sway": 0.15, "sway_height": 7.0, "flutter": 0.01, "backlight": Color(0.11, 0.15, 0.05), "flip_back_faces": false, "normal_strength": 0.5, "tint": Color(0.7, 0.84, 0.54) })
	_foliage("young_fir_twig", "fir_twig", { "sway": 0.15, "sway_height": 6.0, "flutter": 0.01, "backlight": Color(0.11, 0.15, 0.05), "flip_back_faces": false, "normal_strength": 0.5, "tint": Color(0.68, 0.84, 0.58) })
	_solid("pine_bark", "pine_bark", 0.0, Vector3(1.2, 1.2, 1.0))
	_solid("pine_trunk", "pine_bark", 0.5)
	_solid("rock_set_1", "rock_set_1")
	_solid("rock_set_2", "rock_set_2")
	_solid("stump_1", "stump_1")
	_solid("stump_2", "stump_2")
	_solid("dead_trunk", "dead_trunk")
	_solid("dry_branches", "dry_branches")
	_foliage("bush", "bush", { "sway": 0.04, "sway_height": 1.5, "flutter": 0.01, "backlight": Color(0.16, 0.24, 0.06) })
	for plant in ["shrub", "nettle", "weed", "periwinkle", "dandelion", "sorrel"]:
		_foliage(plant, plant, { "sway": 0.04, "sway_height": 0.5, "flutter": 0.006, "backlight": Color(0.18, 0.26, 0.07) })
	for solid in ["boulder", "log_2", "bark_debris", "stone_a", "stone_b", "stone_c"]:
		_solid(solid, solid)

# --- Geometry helpers ----------------------------------------------------------------------

## A surface as [positions, normals, uvs, indices], wound for Godot.
func _read_surface(bytes : PackedByteArray, entry : Dictionary) -> Array:
	var verts : int = entry.verts
	var tris : int = entry.tris
	var positions := bytes.slice(entry.pos, entry.pos + verts * 12).to_vector3_array()
	var normals := bytes.slice(entry.nor, entry.nor + verts * 12).to_vector3_array()
	var uvs := bytes.slice(entry.uv, entry.uv + verts * 8).to_vector2_array()
	var indices := bytes.slice(entry.idx, entry.idx + tris * 12).to_int32_array()
	# glTF lists triangles the other way round.
	for t in tris:
		var swap := indices[t * 3 + 1]
		indices[t * 3 + 1] = indices[t * 3 + 2]
		indices[t * 3 + 2] = swap
	return [positions, normals, uvs, indices]

func _arrays(surface : Array, tangents : bool = true) -> Array:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = surface[0]
	arrays[Mesh.ARRAY_NORMAL] = surface[1]
	arrays[Mesh.ARRAY_TEX_UV] = surface[2]
	arrays[Mesh.ARRAY_INDEX] = surface[3]
	if not tangents:
		return arrays
	var tool := SurfaceTool.new()
	tool.create_from_arrays(arrays)
	tool.generate_tangents()
	return tool.commit_to_arrays()

## Joins surfaces into one.
func _joined(surfaces : Array) -> Array:
	var positions := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	for surface in surfaces:
		var base := positions.size()
		positions.append_array(surface[0])
		normals.append_array(surface[1])
		uvs.append_array(surface[2])
		for i in surface[3]:
			indices.append(i + base)
	return [positions, normals, uvs, indices]

## The surface cut down to about `target` triangles, with only the vertices it still uses.
func _simplified(surface : Array, target : int) -> Array:
	if surface[3].size() / 3 <= target:
		return surface
	var importer := ImporterMesh.new()
	importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, _arrays(surface, false))
	importer.generate_lods(60.0, 25.0, [])
	var best : PackedInt32Array = surface[3]
	for lod in importer.get_surface_lod_count(0):
		var indices := importer.get_surface_lod_indices(0, lod)
		if indices.size() < best.size() and (indices.size() / 3 >= target or best.size() / 3 > target):
			best = indices
		if best.size() / 3 <= target:
			break
	var remap := {}
	var out := [PackedVector3Array(), PackedVector3Array(), PackedVector2Array(), PackedInt32Array()]
	for i in best:
		if not remap.has(i):
			remap[i] = out[0].size()
			out[0].append(surface[0][i])
			out[1].append(surface[1][i])
			out[2].append(surface[2][i] if i < surface[2].size() else Vector2.ZERO)
		out[3].append(remap[i])
	return out

## A leafy plant cut down to about `target` triangles for the distance: leaves
## are separate pieces, so the stems are kept and a share of the leaves, each
## whole and in its place. (Simplifying such a plant shrivels it.)
func _thinned(surface : Array, target : int) -> Array:
	var indices : PackedInt32Array = surface[3]
	var positions : PackedVector3Array = surface[0]
	var triangles := indices.size() / 3
	if triangles <= target:
		return surface
	# Pieces: vertices joined by triangles, and vertices at the same place.
	var parent := PackedInt32Array()
	parent.resize(positions.size())
	for i in parent.size():
		parent[i] = i
	var find := func(i : int) -> int:
		while parent[i] != i:
			parent[i] = parent[parent[i]]
			i = parent[i]
		return i
	var at := {}
	for i in positions.size():
		var key := Vector3i((positions[i] * 20000.0).round())
		if at.has(key):
			parent[find.call(i)] = find.call(at[key])
		else:
			at[key] = i
	for t in triangles:
		var a : int = find.call(indices[t * 3])
		parent[find.call(indices[t * 3 + 1])] = a
		parent[find.call(indices[t * 3 + 2])] = a
	var pieces := {}
	for t in triangles:
		var root : int = find.call(indices[t * 3])
		if not pieces.has(root):
			pieces[root] = PackedInt32Array()
		pieces[root].append(t)
	if pieces.size() < 6:
		return _simplified(surface, target)
	# Stems are the big pieces and go first, simplified; leaves follow in a
	# shuffled order until the budget is spent.
	var order := pieces.keys()
	order.sort()
	var rng := RandomNumberGenerator.new()
	rng.seed = 4321
	for i in range(order.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var swap = order[i]
		order[i] = order[j]
		order[j] = swap
	var largest := 0
	for root in order:
		largest = maxi(largest, pieces[root].size())
	var stems := []
	var leaves := []
	for root in order:
		if pieces[root].size() * 5 >= largest and pieces[root].size() > 60:
			stems.append(root)
		else:
			leaves.append(root)
	if not stems.is_empty() and not leaves.is_empty():
		var stem_indices := PackedInt32Array()
		var leaf_indices := PackedInt32Array()
		for root in stems:
			for t in pieces[root]:
				stem_indices.append_array(indices.slice(t * 3, t * 3 + 3))
		for root in leaves:
			for t in pieces[root]:
				leaf_indices.append_array(indices.slice(t * 3, t * 3 + 3))
		var stem := _simplified([surface[0], surface[1], surface[2], stem_indices], maxi(target / 4, 40))
		var rest := _thinned([surface[0], surface[1], surface[2], leaf_indices], maxi(target - stem[3].size() / 3, target / 2))
		return _joined([stem, rest])
	var grow := 1.0
	var out := [PackedVector3Array(), PackedVector3Array(), PackedVector2Array(), PackedInt32Array()]
	var kept := 0
	for root in order:
		var piece : PackedInt32Array = pieces[root]
		if kept > 0 and kept + piece.size() > target * 1.15:
			continue
		kept += piece.size()
		var middle := Vector3.ZERO
		for t in piece:
			middle += positions[indices[t * 3]]
		middle /= piece.size()
		var remap := {}
		for t in piece:
			for corner in 3:
				var i := indices[t * 3 + corner]
				if not remap.has(i):
					remap[i] = out[0].size()
					# Grown about a point on the ground below the piece, so it stays planted.
					var from := Vector3(middle.x, minf(middle.y, 0.0), middle.z)
					out[0].append(from + (positions[i] - from) * Vector3(grow, 1.0 + (grow - 1.0) * 0.35, grow))
					out[1].append(surface[1][i])
					out[2].append(surface[2][i] if i < surface[2].size() else Vector2.ZERO)
				out[3].append(remap[i])
		if kept >= target:
			break
	return out

## The trunks are modelled with a patch of soil around the foot; the scene has
## its own ground, so the triangles that reach out along it are left out.
func _without_ground(surface : Array, foot : float = 0.42, up_to : float = 0.3) -> Array:
	var positions : PackedVector3Array = surface[0]
	var kept := PackedInt32Array()
	var indices : PackedInt32Array = surface[3]
	for t in indices.size() / 3:
		var out := false
		for corner in 3:
			var p := positions[indices[t * 3 + corner]]
			if p.y < up_to and Vector2(p.x, p.z).length() > foot + p.y * 0.3:
				out = true
		if not out:
			kept.append_array(indices.slice(t * 3, t * 3 + 3))
	return [surface[0], surface[1], surface[2], kept]

## Levels of detail the engine may switch to on its own, for a solid surface.
func _lods(surface : Array) -> Dictionary:
	var lods := {}
	if surface[3].size() / 3 < 600:
		return lods
	var importer := ImporterMesh.new()
	importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, _arrays(surface))
	importer.generate_lods(60.0, 25.0, [])
	for lod in importer.get_surface_lod_count(0):
		lods[importer.get_surface_lod_size(0, lod)] = importer.get_surface_lod_indices(0, lod)
	return lods

## Saves a mesh made of [surface, material name, with engine LODs] parts.
func _save(name : String, parts : Array) -> void:
	var mesh := ArrayMesh.new()
	var triangles := 0
	for part in parts:
		var surface : Array = part[0]
		if surface[3].is_empty():
			continue
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays(surface), [], _lods(surface) if part[2] else {})
		mesh.surface_set_material(mesh.get_surface_count() - 1, _materials[part[1]])
		triangles += surface[3].size() / 3
	mesh.resource_name = name
	ResourceSaver.save(mesh, ROOT + "meshes/" + name + ".res", ResourceSaver.FLAG_COMPRESS)
	var size := mesh.get_aabb().size
	_report.append("  %-18s %6d triangles in %d surfaces, %.1f x %.1f x %.1f m" % [name, triangles, mesh.get_surface_count(), size.x, size.y, size.z])

func _load_reduced(folder : String, name : String) -> Dictionary:
	var info : Dictionary = JSON.parse_string(FileAccess.get_file_as_string(folder.path_join(name + ".json")))
	var bytes := FileAccess.get_file_as_bytes(folder.path_join(name + ".bin"))
	var by_material := {}
	for entry in info.surfaces:
		by_material[entry.material] = _read_surface(bytes, entry)
	return by_material

# --- Firs, saplings, grass -----------------------------------------------------------------

func _build_firs(folder : String) -> void:
	# Triangles left of the trunk, the branches and the dead branches, per band.
	# Thin branches do not survive simplifying, so the near band keeps them whole.
	var wood := { "A": [3000, 6000, 1000000], "B": [400, 1200, 0], "C": [120, 0, 0] }
	for tree in ["a", "b", "c"]:
		for band in ["A", "B", "C"]:
			var parts := _load_reduced(folder, "fir_%s_%s" % [tree, band])
			var trunk : Array = _simplified(_without_ground(parts["fir_tree_01_trunk_" + tree]), wood[band][0])
			var branches : Array = [PackedVector3Array(), PackedVector3Array(), PackedVector2Array(), PackedInt32Array()]
			if wood[band][1] > 0:
				branches = _simplified(parts["fir_tree_01_bark"], wood[band][1])
			if wood[band][2] > 0:
				branches = _joined([branches, _simplified(parts["fir_tree_01_dead_branches"], wood[band][2])])
			_save("fir_%s_%s" % [tree, band], [
				[parts["fir_tree_01_twig"], "fir_twig", false],
				[trunk, "fir_trunk", false],
				[branches, "fir_bark", false]])

## The pines are built like the firs. The young trees (5 to 11 m) and the pine
## saplings have trunk and branches in one piece.
func _build_pines_and_young_trees(folder : String) -> void:
	var wood := { "A": [3000, 6000, 1000000], "B": [400, 1200, 0], "C": [120, 0, 0] }
	var none := [PackedVector3Array(), PackedVector3Array(), PackedVector2Array(), PackedInt32Array()]
	for tree in ["a", "b", "c"]:
		for band in ["A", "B", "C"]:
			var parts := _load_reduced(folder, "pine_%s_%s" % [tree, band])
			var branches : Array = none
			if wood[band][1] > 0:
				branches = _simplified(parts["pine_tree_01_bark"], wood[band][1])
			if wood[band][2] > 0:
				branches = _joined([branches, _simplified(parts["pine_tree_01_dead_branches"], wood[band][2])])
			_save("pine_%s_%s" % [tree, band], [
				[parts["pine_tree_01_twig"], "pine_twig", false],
				[_simplified(_without_ground(parts["pine_tree_01_trunk_" + tree], 0.3, 0.6), wood[band][0]), "pine_trunk", false],
				[branches, "pine_bark", false]])
	var young := { "A": [5000, 1000000], "B": [1000, 0], "C": [200, 0] }
	for kind in [["youngpine", "pine_sapling_medium_twig", "pine_sapling_medium_bark", "pine_sapling_medium_dead_branches", "young_pine_twig", "pine_trunk"],
			["youngfir", "fir_sapling_medium_twigs", "fir_sapling_medium_branches", "fir_sapling_medium_branches_dead", "young_fir_twig", "fir_trunk"]]:
		for tree in ["a", "b", "c"]:
			for band in ["A", "B"]:
				var parts := _load_reduced(folder, "%s_%s_%s" % [kind[0], tree, band])
				var wooden : Array = _simplified(parts[kind[2]], young[band][0])
				if young[band][1] > 0:
					wooden = _joined([wooden, parts[kind[3]]])
				_save("%s_%s_%s" % [kind[0], tree, band], [[parts[kind[1]], kind[4], false], [wooden, kind[5], false]])
	for tree in ["a", "b", "c"]:
		for band in ["A", "B"]:
			var parts := _load_reduced(folder, "pinesap_%s_%s" % [tree, band])
			_save("pinesap_%s_%s" % [tree, band], [
				[parts["pine_sapling_small_twig"], "young_pine_twig", false],
				[_simplified(parts["pine_sapling_small_bark"], 300 if band == "A" else 80), "pine_trunk", false]])

func _build_saplings(folder : String) -> void:
	for tree in ["a", "b", "c"]:
		for band in ["A", "B"]:
			var parts := _load_reduced(folder, "sapling_%s_%s" % [tree, band])
			_save("sapling_%s_%s" % [tree, band], [
				[parts["fir_sapling_twigs"], "sapling_twig", false],
				[_simplified(parts["fir_sapling_branches"], 300 if band == "A" else 80), "sapling_branch", false]])

func _build_grass(folder : String) -> void:
	for clump in ["small_a", "small_b", "mid_b", "mid_c", "tall_a", "tall_b", "tall_c", "large_b"]:
		for band in ["A", "B"]:
			var parts := _load_reduced(folder, "grass_%s_%s" % [clump, band])
			_save("grass_%s_%s" % [clump, band], [[parts["grass_medium_01"], "grass", false]])

# --- Whole models --------------------------------------------------------------------------

## The meshes of a glTF file by node name, as surfaces with the node's scale applied.
func _gltf_surfaces(path : String, grow : float = 1.0) -> Dictionary:
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	var found := {}
	if document.append_from_file(path, state) != OK:
		push_error("cannot read " + path)
		return found
	var scene := document.generate_scene(state)
	var stack : Array = [scene]
	while not stack.is_empty():
		var node : Node = stack.pop_back()
		stack.append_array(node.get_children())
		var mesh : Mesh = null
		if node is MeshInstance3D:
			mesh = node.mesh
		elif node is ImporterMeshInstance3D:
			mesh = node.mesh.get_mesh()
		if mesh == null or mesh.get_surface_count() == 0:
			continue
		var arrays := mesh.surface_get_arrays(0)
		var positions : PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var scale : Vector3 = node.scale
		if not scale.is_equal_approx(Vector3.ONE):
			for i in positions.size():
				positions[i] *= scale
		if not is_equal_approx(grow, 1.0):
			for i in positions.size():
				positions[i] *= grow
		var uvs = arrays[Mesh.ARRAY_TEX_UV]
		found[String(node.name)] = [positions, arrays[Mesh.ARRAY_NORMAL], uvs if uvs != null else PackedVector2Array(), arrays[Mesh.ARRAY_INDEX]]
	scene.free()
	return found

func _build_models(folder : String) -> void:
	var ferns := _gltf_surfaces(folder.path_join("fern_02/fern_02_2k.gltf"))
	for name in ferns:
		_save(name.replace("fern_02", "fern") + "_A", [[ferns[name], "fern", false]])
		_save(name.replace("fern_02", "fern") + "_B", [[_simplified(ferns[name], ferns[name][3].size() / 3 / 4), "fern", false]])
	var number := 0
	for rock_set in [1, 2]:
		var rocks := _gltf_surfaces(folder.path_join("rock_moss_set_0%d/rock_moss_set_0%d_2k.gltf" % [rock_set, rock_set]))
		var names := rocks.keys()
		names.sort()
		for name in names:
			number += 1
			_save("rock_%02d" % number, [[_simplified(rocks[name], 5000), "rock_set_%d" % rock_set, true]])
	for stump in [1, 2]:
		var stumps := _gltf_surfaces(folder.path_join("tree_stump_0%d/tree_stump_0%d_2k.gltf" % [stump, stump]))
		_save("stump_%d" % stump, [[_simplified(stumps.values()[0], 5000), "stump_%d" % stump, true]])
	var trunk := _gltf_surfaces(folder.path_join("dead_tree_trunk/dead_tree_trunk_2k.gltf"))
	_save("dead_trunk", [[_simplified(trunk.values()[0], 6000), "dead_trunk", true]])
	var branches := _gltf_surfaces(folder.path_join("dry_branches_medium_01/dry_branches_medium_01_2k.gltf"))
	for name in branches:
		_save(name.replace("dry_branches_medium_01", "branch"), [[_simplified(branches[name], 1200), "dry_branches", false]])
	# Small plants: a node of a file is one plant, saved in a near and a far
	# weight. Some are scans of young plants and are grown to their usual size.
	for plant in [["shrub_02", "bush", 1.0, 5000, 2000, "abcd"], ["shrub_03", "shrub", 1.6, 1200, 500, "ab"], ["nettle_plant", "nettle", 3.0, 1500, 500, "aef"],
			["weed_plant_02", "weed", 1.6, 1200, 450, "ab"], ["periwinkle_plant", "periwinkle", 1.2, 1500, 500, "ab"],
			["dandelion_01", "dandelion", 1.4, 1200, 450, "ce"], ["shrub_sorrel_01", "sorrel", 3.0, 500, 200, "ab"]]:
		var found := _gltf_surfaces(folder.path_join("%s/%s_2k.gltf" % [plant[0], plant[0]]), plant[2])
		var names := found.keys()
		names.sort()
		var letter := 0
		for name in names:
			var triangles : int = found[name][3].size() / 3
			if triangles < 140:
				continue          # a single leaf or stalk
			var label := "%s_%s" % [plant[1], char(97 + letter)]
			letter += 1
			# Each plant kept is one more draw per cell: a few of every kind are enough.
			if not label.right(1) in plant[5]:
				continue
			_save(label + "_A", [[_simplified(found[name], plant[3]), plant[1], false]])
			_save(label + "_B", [[_thinned(found[name], plant[4]), plant[1], false]])
	# More solid things.
	for solid in [["boulder_01", "boulder", "boulder", 1.0, 6000], ["dead_tree_trunk_02", "log_2", "log_2", 1.0, 6000],
			["rock_07", "stone_a", "stone_a", 1.6, 700], ["rock_09", "stone_b", "stone_b", 2.5, 500], ["stone_01", "stone_c", "stone_c", 2.0, 600],
			["bark_debris_01", "bark", "bark_debris", 1.0, 260]]:
		var found := _gltf_surfaces(folder.path_join("%s/%s_2k.gltf" % [solid[0], solid[0]]), solid[3])
		var names := found.keys()
		names.sort()
		for i in names.size():
			var label : String = solid[1] if names.size() == 1 else "%s_%s" % [solid[1], char(97 + i)]
			_save(label, [[_simplified(found[names[i]], solid[4]), solid[2], solid[4] >= 2000]])
