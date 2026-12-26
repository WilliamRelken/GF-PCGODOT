extends SceneTree
## Checks the placement passes of the realistic forest: generates the forest around
## the start point and counts the things that stand inside a trunk, a young
## tree, a rock, a boulder, a log or a stump (there should be none).
##   godot --path demo -s res://forest_realistic/tools/check_fit.gd
var scene : Node
var frames := 0
func _initialize():
	scene = load("res://forest_realistic/forest_realistic.tscn").instantiate()
	root.add_child(scene)
func _kind(mesh_name : String) -> String:
	for k in ["pinesap", "fir", "pine", "young", "rock", "boulder", "dead_trunk", "log", "stump", "branch", "sapling", "fern", "grass", "shrub", "flower", "stone", "moss", "root", "debris"]:
		if mesh_name.begins_with(k):
			return k
	return mesh_name
func _process(_d : float) -> bool:
	frames += 1
	var world = scene.get_node("LoomWorld3D")
	if frames < 120 or world.is_busy():
		return false
	var at := {}      # kind -> Array of [Vector3 position, float scale]
	var stack := [world]
	while not stack.is_empty():
		var n : Node = stack.pop_back()
		stack.append_array(n.get_children())
		if not (n is MultiMeshInstance3D):
			continue
		if n.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue          # an unseen stand-in that only casts the shadow
		if n.visibility_range_begin > 0.0:
			continue          # one version of each thing is enough
		var mm : MultiMesh = n.multimesh
		var kind := _kind(mm.mesh.resource_name)
		if not at.has(kind):
			at[kind] = []
		for i in mm.instance_count:
			var t : Transform3D = n.global_transform * mm.get_instance_transform(i)
			at[kind].append([t.origin, t.basis.get_scale().x, t.basis.x.normalized()])
	var counts := []
	for k in at:
		counts.append("%s %d" % [k, at[k].size()])
	counts.sort()
	print("FIT things: ", ", ".join(counts))
	# Solids as circles on the ground (logs as five circles along their length).
	var solids := {}
	for k in at:
		var radius := 0.0
		match k:
			"fir", "pine": radius = 0.40
			"young": radius = 0.12
			"rock": radius = 0.6
			"boulder": radius = 0.7
			"stump": radius = 0.45
		if radius > 0.0:
			solids[k] = []
			for e in at[k]:
				solids[k].append([Vector2(e[0].x, e[0].z), radius * e[1]])
		if k == "dead_trunk" or k == "log":
			solids[k] = []
			for e in at[k]:
				for x in [-1.2, -0.6, 0.0, 0.6, 1.2]:
					var p : Vector3 = e[0] + e[2] * (x * e[1])
					solids[k].append([Vector2(p.x, p.z), 0.16 * e[1]])
	for solid in solids:
		var cells := {}
		for s in solids[solid]:
			var c := Vector2i((s[0] / 4.0).floor())
			if not cells.has(c):
				cells[c] = []
			cells[c].append(s)
		var line := "FIT inside a %-10s:" % solid
		for k in at:
			if k == solid:
				continue
			var inside := 0
			for e in at[k]:
				var p := Vector2(e[0].x, e[0].z)
				var c := Vector2i((p / 4.0).floor())
				var hit := false
				for dx in [-1, 0, 1]:
					for dz in [-1, 0, 1]:
						for s in cells.get(c + Vector2i(dx, dz), []):
							if p.distance_to(s[0]) < s[1]:
								hit = true
				if hit:
					inside += 1
			if inside > 0:
				line += "  %s %d of %d" % [k, inside, at[k].size()]
		print(line)
	return true
