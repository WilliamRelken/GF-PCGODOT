extends SceneTree
## Checks that a tree stays the same tree in every version it is drawn in (full,
## medium, light, far picture): same kind, size and turn at the same place.
##   godot --path demo -s res://forest_realistic/tools/check_versions.gd
var scene : Node
var frames := 0
func _initialize():
	scene = load("res://forest_realistic/forest_realistic.tscn").instantiate()
	root.add_child(scene)
func _process(_d : float) -> bool:
	frames += 1
	var world = scene.get_node("LoomWorld3D")
	if frames < 120 or world.is_busy():
		return false
	var sets := { "_A": {}, "_B": {}, "_C": {}, "_far": {} }
	var stack := [world]
	while not stack.is_empty():
		var n : Node = stack.pop_back()
		stack.append_array(n.get_children())
		if not (n is MultiMeshInstance3D):
			continue
		if n.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue          # an unseen stand-in that only casts the shadow
		var name : String = n.multimesh.mesh.resource_name
		if not (name.begins_with("fir_") or name.begins_with("pine_")):
			continue
		var into : Dictionary = sets[name.substr(name.rfind("_"))]
		for i in n.multimesh.instance_count:
			var t : Transform3D = n.global_transform * n.multimesh.get_instance_transform(i)
			into[Vector3i((t.origin * Vector3(100.0, 0.0, 100.0)).round())] = [name.substr(0, name.rfind("_")), snappedf(t.basis.get_scale().x, 0.001), snappedf(t.basis.get_euler().y, 0.001)]
	for other in ["_A", "_B", "_far"]:
		var same := 0
		var differ := 0
		var missing := 0
		for key in sets["_C"]:
			if not sets[other].has(key):
				missing += 1
			elif sets[other][key] == sets["_C"][key]:
				same += 1
			else:
				differ += 1
		print("TWINS %d trees; version %s: same tree, size and turn %d, different %d, absent %d" % [sets["_C"].size(), other, same, differ, missing])
	return true
