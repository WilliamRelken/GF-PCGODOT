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
	_solid("rock_set_1", "rock_set_1")
	_solid("rock_set_2", "rock_set_2")
	_solid("stump_1", "stump_1")
	_solid("stump_2", "stump_2")
	_solid("dead_trunk", "dead_trunk")
	_solid("dry_branches", "dry_branches")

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

## The trunks are modelled with a patch of soil around the foot; the scene has
## its own ground, so the triangles that reach out along it are left out.
func _without_ground(surface : Array) -> Array:
	var positions : PackedVector3Array = surface[0]
	var kept := PackedInt32Array()
	var indices : PackedInt32Array = surface[3]
	for t in indices.size() / 3:
		var out := false
		for corner in 3:
			var p := positions[indices[t * 3 + corner]]
			if p.y < 0.3 and Vector2(p.x, p.z).length() > 0.42 + p.y * 0.3:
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
func _gltf_surfaces(path : String) -> Dictionary:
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
