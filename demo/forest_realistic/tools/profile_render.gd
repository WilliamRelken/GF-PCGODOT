extends SceneTree
## Where the GPU time of the forest goes:
##   godot --path demo --resolution 1920x1080 --disable-vsync -s res://forest_realistic/tools/profile_render.gd
## Stands at four places on the benchmark route and measures the frame with one
## thing changed at a time. A job is a name and a list of words:
##   hide:<kind>      do not draw that kind   (near, mid, light, far, young, solids, plants, ground,
##                    casters: the unseen stand-ins that cast the trees' shadows)
##   noshadow:<kind>  that kind casts no shadow
##   sun_off, ssao_off, glow_off, ssao:<quality 0-4>, 4k
##   noblend          no blending between the splits of the sun's shadow
## PROFILE_JOBS="name=word,word;name=word" replaces the built-in list.

var scene : Node
var world
var cam : Camera3D
var vp : RID
var started := 0
var wait := -3
var jobs := []
var job := 0
var spots := [0.0, 1.3, 2.9, 4.4]
var spot := 0
var acc := [0.0, 0.0, 0.0, 0, 0, 0]
var results := {}

func _initialize() -> void:
	scene = load("res://forest_realistic/forest_realistic.tscn").instantiate()
	root.add_child(scene)
	world = scene.get_node("LoomWorld3D")
	cam = scene.get_node("Camera3D")
	vp = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	started = Time.get_ticks_usec()
	var text := OS.get_environment("PROFILE_JOBS")
	if text == "":
		text = "base=;no sun shadow=sun_off;no ssao=ssao_off;no glow=glow_off;no near trees=hide:near;no mid trees=hide:mid;no light trees=hide:light;" + \
			"no far pictures=hide:far;no young trees=hide:young;no solids=hide:solids;no plants=hide:plants;no ground=hide:ground;" + \
			"4k base=4k;4k no sun shadow=4k,sun_off;4k no ssao=4k,ssao_off;4k no near trees=4k,hide:near;4k no mid trees=4k,hide:mid;4k no light trees=4k,hide:light"
	for part in text.split(";", false):
		var pair := part.split("=")
		jobs.append([pair[0].strip_edges(), pair[1].split(",", false) if pair.size() > 1 else PackedStringArray()])

static func kind(node : MultiMeshInstance3D) -> String:
	var mesh : String = node.multimesh.mesh.resource_name
	if node.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
		return "casters"
	if mesh.ends_with("_far"):
		return "far"
	if mesh.begins_with("young"):
		return "young"
	if (mesh.begins_with("fir") or mesh.begins_with("pine")) and not mesh.begins_with("pinesap"):
		return "near" if mesh.ends_with("_A") else ("mid" if mesh.ends_with("_B") else "light")
	for solid in ["rock", "boulder", "stone", "dead_trunk", "log", "stump", "branch", "bark"]:
		if mesh.begins_with(solid):
			return "solids"
	return "plants"

func _apply(words : PackedStringArray) -> void:
	var env : Environment = scene.get_node("WorldEnvironment").environment
	scene.get_node("Sun").shadow_enabled = not "sun_off" in words
	if not has_meta("blend"):
		set_meta("blend", scene.get_node("Sun").directional_shadow_blend_splits)
	scene.get_node("Sun").directional_shadow_blend_splits = get_meta("blend") and not "noblend" in words
	env.ssao_enabled = not "ssao_off" in words
	env.glow_enabled = not "glow_off" in words
	root.scaling_3d_scale = 2.0 if "4k" in words else 1.0
	var quality := int(ProjectSettings.get_setting("rendering/environment/ssao/quality"))
	for word in words:
		if word.begins_with("ssao:"):
			quality = int(word.trim_prefix("ssao:"))
	RenderingServer.environment_set_ssao_quality(quality, ProjectSettings.get_setting("rendering/environment/ssao/half_size"), 0.5, 2, 50.0, 300.0)
	var stack := [scene]
	while not stack.is_empty():
		var node : Node = stack.pop_back()
		stack.append_array(node.get_children())
		if node is MultiMeshInstance3D:
			if not node.has_meta("shadow"):
				node.set_meta("shadow", node.cast_shadow)
			var what := kind(node)
			node.visible = not ("hide:" + what) in words
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if ("noshadow:" + what) in words else node.get_meta("shadow")
		elif node is MeshInstance3D:
			node.visible = not "hide:ground" in words

func _process(delta : float) -> bool:
	if wait == -3:          # the first fill
		if Time.get_ticks_usec() - started > 3000000 and not world.is_busy():
			wait = -1
		return false
	if wait == -1:
		var a : float = spots[spot]
		var r : float = scene.route_radius
		cam.position = scene._on_ground(Vector3(cos(a), 0.0, sin(a)) * r)
		cam.look_at(scene._on_ground(Vector3(cos(a + 0.06), 0.0, sin(a + 0.06)) * r) + Vector3(0.0, 0.4, 0.0))
		wait = -2
		return false
	if wait == -2:          # cells around the new place
		if not world.is_busy():
			_apply(jobs[job][1])
			acc = [0.0, 0.0, 0.0, 0, 0, 0]
			wait = 0
		return false
	wait += 1
	if wait > 25:
		acc[0] += RenderingServer.viewport_get_measured_render_time_gpu(vp)
		acc[1] += RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu()
		acc[2] += delta * 1000.0
		acc[3] = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
		acc[4] = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
		acc[5] += 1
	if wait <= 85:
		return false
	var n : float = acc[5] * spots.size()
	var sum : Array = results.get(jobs[job][0], [0.0, 0.0, 0.0, 0.0, 0.0])
	sum[0] += acc[0] / n
	sum[1] += acc[1] / n
	sum[2] += acc[2] / n
	sum[3] += acc[3] / 1e6 / spots.size()
	sum[4] += float(acc[4]) / spots.size()
	results[jobs[job][0]] = sum
	job += 1
	wait = -2
	if job < jobs.size():
		return false
	job = 0
	spot += 1
	wait = -1
	if spot < spots.size():
		return false
	print("PROFILE mean of %d places:      gpu ms  cpu ms  frame ms  M triangles  draws  gpu against base" % spots.size())
	for entry in jobs:
		var r : Array = results[entry[0]]
		var base : Array = results.get("4k base" if "4k" in entry[1] else "base", r)
		print("PROFILE %-26s %6.2f  %6.2f  %8.2f  %11.2f  %5d  %+6.2f" % [entry[0], r[0], r[1], r[2], r[3], int(r[4]), r[0] - base[0]])
	return true
