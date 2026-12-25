extends SceneTree
## Bakes the far-away stand-ins of the trees: each tree is photographed from two
## sides under even light, and the two pictures go on two crossed cards.
## Needs a window (it renders):
##
##   godot --path demo -s res://forest_realistic/bake_impostors.gd
##   godot --headless --path demo --import
##
## Run after build_assets.gd; the second command imports the pictures.

const ROOT := "res://forest_realistic/"
const VIEW := Vector2i(256, 512)

var _trees := ["fir_a", "fir_b", "fir_c", "pine_a", "pine_b", "pine_c", "youngpine_a", "youngpine_b", "youngpine_c", "youngfir_a", "youngfir_b", "youngfir_c"]
var _viewport : SubViewport
var _camera : Camera3D
var _holder : MeshInstance3D
var _step := 0
var _shots : Array[Image] = []
var _height := 0.0

func _initialize() -> void:
	_viewport = SubViewport.new()
	_viewport.size = VIEW
	_viewport.transparent_bg = true
	_viewport.own_world_3d = true
	_viewport.msaa_3d = Viewport.MSAA_4X
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_viewport)
	var environment := Environment.new()
	environment.background_mode = Environment.BG_CLEAR_COLOR
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color.WHITE
	environment.ambient_light_energy = 1.0
	environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var world_environment := WorldEnvironment.new()
	world_environment.environment = environment
	_viewport.add_child(world_environment)
	# A little light from above, so the crown is not flat.
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-75.0, 20.0, 0.0)
	light.light_energy = 0.35
	_viewport.add_child(light)
	_holder = MeshInstance3D.new()
	_viewport.add_child(_holder)
	_camera = Camera3D.new()
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.keep_aspect = Camera3D.KEEP_HEIGHT
	_camera.near = 0.1
	_camera.far = 200.0
	_viewport.add_child(_camera)
	_camera.current = true
	_frame_tree()

func _frame_tree() -> void:
	var tree : String = _trees[_step / 2]
	var mesh : Mesh = load(ROOT + "meshes/%s_A.res" % tree)
	_holder.mesh = mesh
	var box := mesh.get_aabb()
	_height = box.end.y * 1.02
	_camera.size = _height
	var from := Vector3(0.0, _height * 0.5, 60.0) if _step % 2 == 0 else Vector3(60.0, _height * 0.5, 0.0)
	_camera.look_at_from_position(from, Vector3(0.0, _height * 0.5, 0.0))

var _wait := 0

func _process(_delta : float) -> bool:
	_wait += 1
	if _wait < 6:
		return false
	_wait = 0
	_shots.append(_viewport.get_texture().get_image())
	_step += 1
	if _step % 2 == 0:
		_save(_trees[_step / 2 - 1])
		_shots.clear()
	if _step >= _trees.size() * 2:
		_note_sun()
		return true
	_frame_tree()
	return false

func _save(tree : String) -> void:
	var atlas := Image.create(VIEW.x * 2, VIEW.y, false, Image.FORMAT_RGBA8)
	for side in 2:
		var shot := _shots[side]
		shot.convert(Image.FORMAT_RGBA8)
		atlas.blit_rect(shot, Rect2i(Vector2i.ZERO, VIEW), Vector2i(VIEW.x * side, 0))
	# The pictures hold light, not paint: back to the colour space the leaf maps are stored in.
	atlas.linear_to_srgb()
	var png := ROOT + "textures/%s_far_albedo.png" % tree
	atlas.save_png(png)
	var settings := ROOT + "textures/%s_far_albedo.png.import" % tree
	if not FileAccess.file_exists(settings):
		var file := FileAccess.open(settings, FileAccess.WRITE)
		file.store_string("[remap]\n\nimporter=\"texture\"\ntype=\"CompressedTexture2D\"\n\n[params]\n\ncompress/mode=2\ncompress/normal_map=2\nmipmaps/generate=true\nmipmaps/preserve_alpha_test_coverage=true\nmipmaps/alpha_test_threshold=0.5\nprocess/fix_alpha_border=true\ndetect_3d/compress_to=0\n")
		file.close()

	# Two crossed cards, as wide as half the height, as the pictures are.
	var half := _height * 0.25
	var positions := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	# The first picture looks along -Z (right is +X), the second along -X (right is -Z).
	for side in 2:
		var right := Vector3.RIGHT if side == 0 else Vector3.FORWARD
		var u0 := 0.5 * side
		var base := positions.size()
		for corner in [[-1.0, 0.0, u0, 1.0], [1.0, 0.0, u0 + 0.5, 1.0], [1.0, 1.0, u0 + 0.5, 0.0], [-1.0, 1.0, u0, 0.0]]:
			positions.append(right * half * corner[0] + Vector3.UP * _height * corner[1])
			# Rounded normals, so the card is lit like a crown and not like a board.
			normals.append((right * corner[0] * 0.7 + Vector3.UP * 0.7).normalized())
			uvs.append(Vector2(corner[2], corner[3]))
		indices.append_array(PackedInt32Array([base, base + 2, base + 1, base, base + 3, base + 2]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = positions
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var tool := SurfaceTool.new()
	tool.create_from_arrays(arrays)
	tool.generate_tangents()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, tool.commit_to_arrays())
	mesh.resource_name = "%s_far" % tree
	# The material is written by hand: its picture is imported only after this run.
	var material_path := ROOT + "materials/%s_far.tres" % tree
	var text := "[gd_resource type=\"ShaderMaterial\" format=3]\n\n"
	text += "[ext_resource type=\"Shader\" path=\"%sshaders/foliage.gdshader\" id=\"1\"]\n" % ROOT
	text += "[ext_resource type=\"Texture2D\" path=\"%s\" id=\"2\"]\n\n" % png
	text += "[resource]\nshader = ExtResource(\"1\")\nshader_parameter/albedo_map = ExtResource(\"2\")\n"
	text += "shader_parameter/flip_back_faces = false\nshader_parameter/normal_strength = 0.0\nshader_parameter/sway = 0.18\nshader_parameter/sway_height = 14.0\nshader_parameter/branch_sway = 0.0\nshader_parameter/flutter = 0.0\n"
	text += "shader_parameter/backlight = Color(0.06, 0.08, 0.03, 1)\nshader_parameter/alpha_cut = 0.4\n"
	var file := FileAccess.open(material_path, FileAccess.WRITE)
	file.store_string(text)
	file.close()
	ResourceSaver.save(mesh, ROOT + "meshes/%s_far.res" % tree)
	print("baked %s_far: %.1f m tall" % [tree, _height])

## Where the sun stands in the sky picture, for the scene's light.
func _note_sun() -> void:
	var sky : Image = load(ROOT + "textures/sky_partly_cloudy_2k.hdr").get_image()
	var best := 0.0
	var at := Vector2i.ZERO
	for y in range(0, sky.get_height() / 2, 2):
		for x in range(0, sky.get_width(), 2):
			var c := sky.get_pixel(x, y)
			var light := c.r + c.g + c.b
			if light > best:
				best = light
				at = Vector2i(x, y)
	var theta := (float(at.x) / sky.get_width() - 0.5) * TAU
	var phi := float(at.y) / sky.get_height() * PI
	var direction := Vector3(sin(theta) * sin(phi), cos(phi), -cos(theta) * sin(phi))
	print("sun in the sky picture: towards %s (elevation %.0f degrees)" % [direction, rad_to_deg(asin(direction.y))])
