extends SceneTree
## Checks that nothing solid floats: generates the forest around the start point
## and measures, for every tree, rock, log and stump, the gap between the ground
## and the underside of the thing at the four ends of its footprint.
##   godot --path demo -s res://forest_realistic/tools/check_settled.gd
var scene : Node
var frames := 0
const FEET := { "fir": Vector2(0.4, 0.4), "pine": Vector2(0.4, 0.4), "young": Vector2(0.18, 0.18), "boulder": Vector2(0.45, 0.7),
	"rock": Vector2(0.7, 0.8), "dead_trunk": Vector2(1.4, 0.1), "log": Vector2(1.4, 0.15), "stump": Vector2(0.5, 0.5) }
func _initialize():
	scene = load("res://forest_realistic/forest_realistic.tscn").instantiate()
	root.add_child(scene)
func _process(_d : float) -> bool:
	frames += 1
	var world = scene.get_node("LoomWorld3D")
	if frames < 120 or world.is_busy():
		return false
	var space := root.get_world_3d().direct_space_state
	var stats := {}
	var stack := [world]
	while not stack.is_empty():
		var n : Node = stack.pop_back()
		stack.append_array(n.get_children())
		if not (n is MultiMeshInstance3D):
			continue
		if n.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue          # an unseen stand-in that only casts the shadow
		var name : String = n.multimesh.mesh.resource_name
		if name.ends_with("_B") or name.ends_with("_C") or name.ends_with("_far") or name.begins_with("pinesap"):
			continue
		var kind := ""
		for k in FEET:
			if name.begins_with(k):
				kind = k
		if kind == "":
			continue
		if not stats.has(kind):
			stats[kind] = [0, 0, 0.0, 0.0, 0.0]
		for i in n.multimesh.instance_count:
			var t : Transform3D = n.global_transform * n.multimesh.get_instance_transform(i)
			var s := t.basis.get_scale()
			var worst := -INF
			for end in [Vector3(FEET[kind].x, 0, 0), Vector3(-FEET[kind].x, 0, 0), Vector3(0, 0, FEET[kind].y), Vector3(0, 0, -FEET[kind].y)]:
				var at : Vector3 = t * end
				var q := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 50.0, at - Vector3.UP * 50.0)
				var hit := space.intersect_ray(q)
				if not hit.is_empty():
					worst = maxf(worst, at.y - hit.position.y)
			if worst == -INF:
				continue
			stats[kind][0] += 1
			if worst > 0.03:
				stats[kind][1] += 1
			stats[kind][2] = maxf(stats[kind][2], worst)
			stats[kind][3] += worst
			stats[kind][4] = maxf(stats[kind][4], rad_to_deg(t.basis.y.normalized().angle_to(Vector3.UP)))
	for kind in stats:
		var v : Array = stats[kind]
		print("SETTLED %-10s: %5d checked, %4d with an end more than 3 cm in the air, highest %+.2f m, average %+.2f m, steepest lean %.1f deg" % [kind, v[0], v[1], v[2], v[3] / maxf(v[0], 1), v[4]])
	return true
