extends "res://forest_test/forest_test.gd"
## Realistic forest scene: the same square kilometre of hills and the same
## controls and benchmark as the forest test scene (see forest_test.gd), with
## scanned vegetation, rocks and ground from Poly Haven (CC0, see README.md)
## scattered by graph_forest_realistic.tres.

const TEXTURES := "res://forest_realistic/textures/"

const MATERIALS := "res://forest_realistic/materials/"

var _patches : NoiseTexture2D

func _ground_material() -> Material:
	var material := ShaderMaterial.new()
	material.shader = load("res://forest_realistic/shaders/ground.gdshader")
	for map in ["albedo", "normal", "arm"]:
		material.set_shader_parameter("ground_" + map, load("%sground_layers_%s.jpg" % [TEXTURES, map]))
	var noise := FastNoiseLite.new()
	noise.seed = terrain_seed + 5
	noise.frequency = 0.012
	noise.fractal_octaves = 4
	_patches = NoiseTexture2D.new()
	_patches.width = 512
	_patches.height = 512
	_patches.seamless = true
	_patches.noise = noise
	material.set_shader_parameter("patch_noise", _patches)
	return material

## Trunks, rocks and logs go over into the forest floor at their foot. For that
## their materials need what the ground itself has: where its patches lie, and
## how high it is at every place (the height of the ground mesh, one value per
## corner of its 2 m squares).
func _tell_materials_about_the_ground() -> void:
	var side := WORLD_SIZE / GROUND_STEP + 1
	var half := WORLD_SIZE * 0.5
	var values := PackedFloat32Array()
	values.resize(side * side)
	for j in side:
		for i in side:
			values[j * side + i] = height_at(i * GROUND_STEP - half, j * GROUND_STEP - half)
	var heights := ImageTexture.create_from_image(Image.create_from_data(side, side, false, Image.FORMAT_RF, values.to_byte_array()))
	# A value sits in the middle of its texel.
	var span := float(side * GROUND_STEP)
	var rect := Vector4(-half - GROUND_STEP * 0.5, -half - GROUND_STEP * 0.5, 1.0 / span, 1.0 / span)
	for file in DirAccess.get_files_at(MATERIALS):
		if not file.trim_suffix(".remap").ends_with(".tres"):
			continue
		var material := load(MATERIALS + file.trim_suffix(".remap")) as ShaderMaterial
		if material == null or material.shader == null:
			continue
		for uniform in material.shader.get_shader_uniform_list():
			if uniform.name == "terrain_heights":
				material.set_shader_parameter("terrain_heights", heights)
				material.set_shader_parameter("terrain_rect", rect)
				material.set_shader_parameter("patch_noise", _patches)

func _ready() -> void:
	super()
	_tell_materials_about_the_ground()
	# The light comes from where the sun stands in the sky picture.
	$Sun.look_at_from_position(Vector3(0.376517, 0.740951, -0.556081) * 100.0, Vector3.ZERO)
