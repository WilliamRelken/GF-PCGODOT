@tool
extends RefCounted
## Stand-in meshes for the forest test scene, built from code so the test needs
## no downloaded assets: two conifers, a broadleaf tree, a rock, a bush, a
## grass tuft and a far-away tree shape. Each is one indexed surface with
## vertex colours and, where it pays, generated LODs. The triangle counts are
## in the range of game foliage, which is what the test is meant to load the
## renderer with; they are not meant to look like scanned assets.

const BARK := Color(0.23, 0.16, 0.11)
const NEEDLES := Color(0.09, 0.22, 0.10)
const LEAVES := Color(0.20, 0.36, 0.11)
const ROCK := Color(0.42, 0.41, 0.39)
const GRASS := Color(0.26, 0.42, 0.14)

## Collects triangles with positions and colours; normals are computed at the end.
class Builder:
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()

	func vertex(p : Vector3, c : Color) -> int:
		verts.append(p)
		colors.append(c)
		return verts.size() - 1

	## The shapes below list their corners anticlockwise as seen from outside;
	## the engine draws the clockwise side, so the order is turned here.
	func tri(a : int, b : int, c : int) -> void:
		indices.append(a)
		indices.append(c)
		indices.append(b)

	func quad(a : int, b : int, c : int, d : int) -> void:
		tri(a, b, c)
		tri(a, c, d)

	## A ring of `sides` vertices around `center`, in the XZ plane.
	func ring(center : Vector3, radius : float, sides : int, color : Color, wobble : float = 0.0, rng : RandomNumberGenerator = null, phase : float = 0.0) -> PackedInt32Array:
		var out := PackedInt32Array()
		for s in sides:
			var angle := TAU * (float(s) / sides) + phase
			var r := radius
			if rng != null and wobble > 0.0:
				r *= 1.0 + rng.randf_range(-wobble, wobble)
			out.append(vertex(center + Vector3(cos(angle) * r, 0.0, sin(angle) * r), color))
		return out

	## Side wall between two rings of the same size, facing outwards.
	func bridge(lower : PackedInt32Array, upper : PackedInt32Array) -> void:
		var n := lower.size()
		for s in n:
			var t := (s + 1) % n
			quad(lower[s], upper[s], upper[t], lower[t])

	## Closes a ring onto one point.
	func fan(ring_ids : PackedInt32Array, tip : int, upwards : bool) -> void:
		var n := ring_ids.size()
		for s in n:
			var t := (s + 1) % n
			if upwards:
				tri(ring_ids[s], tip, ring_ids[t])
			else:
				tri(ring_ids[t], tip, ring_ids[s])

	func build(material : Material, lods : bool, mesh_name : String) -> ArrayMesh:
		var tool := SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		for i in verts.size():
			tool.set_color(colors[i])
			tool.add_vertex(verts[i])
		for i in indices:
			tool.add_index(i)
		tool.generate_normals()
		var arrays := tool.commit_to_arrays()
		var mesh : ArrayMesh
		if lods:
			var importer := ImporterMesh.new()
			importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, material, mesh_name)
			importer.generate_lods(60.0, 25.0, [])
			mesh = importer.get_mesh()
		else:
			mesh = ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			mesh.surface_set_material(0, material)
		mesh.resource_name = mesh_name
		return mesh

static func material(roughness : float = 0.9, two_sided : bool = false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = roughness
	if two_sided:
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m

static func _shade(c : Color, rng : RandomNumberGenerator, amount : float) -> Color:
	var k := 1.0 + rng.randf_range(-amount, amount)
	return Color(c.r * k, c.g * k, c.b * k)

static func _trunk(b : Builder, height : float, base_radius : float, top_radius : float, sides : int, segments : int, rng : RandomNumberGenerator) -> void:
	var previous := PackedInt32Array()
	for s in segments + 1:
		var t := float(s) / segments
		# A flare at the foot, then an even taper.
		var radius := lerpf(base_radius, top_radius, t) * (1.0 + 0.6 * pow(1.0 - t, 6.0))
		var ring_ids := b.ring(Vector3(0.0, height * t, 0.0), radius, sides, _shade(BARK, rng, 0.12), 0.06, rng)
		if s > 0:
			b.bridge(previous, ring_ids)
		previous = ring_ids
	b.fan(previous, b.vertex(Vector3(0.0, height + top_radius, 0.0), BARK), true)

## A spruce-like tree: a trunk and tiers of drooping branch skirts.
static func conifer(tree_seed : int, height : float, tiers : int, sides : int, mat : Material) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = tree_seed
	var b := Builder.new()
	_trunk(b, height * 0.96, height * 0.022, height * 0.004, 10, 8, rng)
	var crown_start := height * 0.16
	for tier in tiers:
		var t := float(tier) / (tiers - 1)
		var y := lerpf(crown_start, height * 0.93, t)
		var reach := lerpf(height * 0.24, height * 0.035, pow(t, 0.85)) * rng.randf_range(0.9, 1.1)
		var drop := reach * 0.55
		var thickness := reach * 0.5
		var phase := rng.randf() * TAU
		var color := _shade(NEEDLES, rng, 0.18)
		var inner_top := b.ring(Vector3(0.0, y + thickness, 0.0), reach * 0.12, sides, color.lightened(0.08), 0.0, null, phase)
		var mid := b.ring(Vector3(0.0, y + thickness * 0.35, 0.0), reach * 0.62, sides, color, 0.22, rng, phase)
		var rim := b.ring(Vector3(0.0, y - drop, 0.0), reach, sides, color.darkened(0.15), 0.3, rng, phase)
		var under := b.ring(Vector3(0.0, y - drop * 0.2, 0.0), reach * 0.3, sides, color.darkened(0.45), 0.0, null, phase)
		b.bridge(rim, mid)
		b.bridge(mid, inner_top)
		b.bridge(under, rim)
	return b.build(mat, true, "conifer_%d" % tree_seed)

static func _blob(b : Builder, center : Vector3, radius : Vector3, rings : int, sides : int, color : Color, rng : RandomNumberGenerator, wobble : float) -> void:
	var noise := FastNoiseLite.new()
	noise.seed = rng.randi()
	noise.frequency = 0.9 / maxf(radius.x, 0.01)
	var rows : Array = []
	for r in range(1, rings):
		var phi := PI * float(r) / rings
		var row := PackedInt32Array()
		for s in sides:
			var theta := TAU * float(s) / sides
			var dir := Vector3(sin(phi) * cos(theta), cos(phi), sin(phi) * sin(theta))
			var p := center + dir * radius
			p += dir * radius.x * wobble * noise.get_noise_3dv(p)
			row.append(b.vertex(p, color.lightened(0.12 * dir.y) if dir.y > 0.0 else color.darkened(-0.3 * dir.y)))
		rows.append(row)
	for r in rows.size() - 1:
		b.bridge(rows[r + 1], rows[r])
	b.fan(rows[0], b.vertex(center + Vector3(0.0, radius.y, 0.0), color.lightened(0.12)), true)
	b.fan(rows[rows.size() - 1], b.vertex(center - Vector3(0.0, radius.y, 0.0), color.darkened(0.3)), false)

## A broadleaf tree: a trunk, a few limbs and a crown of leaf clumps.
static func broadleaf(tree_seed : int, height : float, clumps : int, mat : Material) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = tree_seed
	var b := Builder.new()
	_trunk(b, height * 0.62, height * 0.035, height * 0.016, 10, 6, rng)
	for c in clumps:
		var angle := TAU * float(c) / clumps + rng.randf_range(-0.4, 0.4)
		var out := rng.randf_range(0.05, 0.3) * height * (0.4 if c == 0 else 1.0)
		var center := Vector3(cos(angle) * out, height * rng.randf_range(0.55, 0.88), sin(angle) * out)
		var size := height * rng.randf_range(0.13, 0.2)
		_blob(b, center, Vector3(size, size * rng.randf_range(0.65, 0.85), size), 9, 14, _shade(LEAVES, rng, 0.2), rng, 0.45)
	return b.build(mat, true, "broadleaf_%d" % tree_seed)

static func rock(rock_seed : int, mat : Material) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = rock_seed
	var b := Builder.new()
	_blob(b, Vector3(0.0, 0.25, 0.0), Vector3(1.0, rng.randf_range(0.5, 0.75), rng.randf_range(0.7, 1.0)), 14, 22, _shade(ROCK, rng, 0.1), rng, 0.55)
	return b.build(mat, true, "rock_%d" % rock_seed)

static func bush(bush_seed : int, mat : Material) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = bush_seed
	var b := Builder.new()
	for c in 5:
		var angle := TAU * float(c) / 5.0 + rng.randf()
		var out := 0.0 if c == 0 else rng.randf_range(0.3, 0.55)
		var size := rng.randf_range(0.35, 0.55)
		_blob(b, Vector3(cos(angle) * out, size * 0.8, sin(angle) * out), Vector3(size, size * 0.8, size), 6, 9, _shade(LEAVES.darkened(0.15), rng, 0.2), rng, 0.4)
	return b.build(mat, true, "bush_%d" % bush_seed)

## Blades fanned out from one foot; drawn two-sided.
static func grass_tuft(tuft_seed : int, blades : int, mat : Material) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = tuft_seed
	var b := Builder.new()
	for blade in blades:
		var angle := rng.randf() * TAU
		var side := Vector3(cos(angle), 0.0, sin(angle))
		var lean := Vector3(-side.z, 0.0, side.x) * rng.randf_range(0.05, 0.3)
		var foot := Vector3(rng.randf_range(-0.25, 0.25), 0.0, rng.randf_range(-0.25, 0.25))
		var height := rng.randf_range(0.35, 0.75)
		var width := rng.randf_range(0.03, 0.05)
		var dark := _shade(GRASS.darkened(0.45), rng, 0.1)
		var light := _shade(GRASS, rng, 0.2)
		var a := b.vertex(foot - side * width, dark)
		var c := b.vertex(foot + side * width, dark)
		var d := b.vertex(foot + lean * 0.5 + Vector3(0.0, height * 0.55, 0.0) + side * width * 0.7, light.darkened(0.15))
		var e := b.vertex(foot + lean * 0.5 + Vector3(0.0, height * 0.55, 0.0) - side * width * 0.7, light.darkened(0.15))
		var tip := b.vertex(foot + lean + Vector3(0.0, height, 0.0), light)
		b.quad(a, e, d, c)
		b.tri(e, tip, d)
	return b.build(mat, false, "grass_%d" % tuft_seed)

## What a tree is replaced with far away: a trunk stub and a six-sided crown.
static func far_tree(height : float, crown_from : float, crown_radius : float, pointed : bool, crown : Color, mat : Material, mesh_name : String) -> ArrayMesh:
	var b := Builder.new()
	var foot := b.ring(Vector3.ZERO, height * 0.02, 4, BARK)
	var neck := b.ring(Vector3(0.0, height * crown_from, 0.0), height * 0.015, 4, BARK)
	b.bridge(foot, neck)
	var low := b.ring(Vector3(0.0, height * crown_from, 0.0), crown_radius * (1.0 if pointed else 0.6), 6, crown.darkened(0.3))
	if pointed:
		b.fan(low, b.vertex(Vector3(0.0, height, 0.0), crown.lightened(0.05)), true)
	else:
		var mid := b.ring(Vector3(0.0, height * lerpf(crown_from, 1.0, 0.5), 0.0), crown_radius, 6, crown)
		b.bridge(low, mid)
		b.fan(mid, b.vertex(Vector3(0.0, height, 0.0), crown.lightened(0.1)), true)
	return b.build(mat, false, mesh_name)
