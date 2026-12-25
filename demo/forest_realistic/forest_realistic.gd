extends "res://forest_test/forest_test.gd"
## Realistic forest scene: the same square kilometre of hills and the same
## controls and benchmark as the forest test scene (see forest_test.gd), with
## scanned vegetation, rocks and ground from Poly Haven (CC0, see README.md)
## scattered by graph_forest_realistic.tres.

const TEXTURES := "res://forest_realistic/textures/"

func _ground_material() -> Material:
	var material := ShaderMaterial.new()
	material.shader = load("res://forest_realistic/shaders/ground.gdshader")
	for layer in ["needles", "litter", "rock"]:
		for map in ["albedo", "normal", "arm"]:
			material.set_shader_parameter("%s_%s" % [layer, map], load("%sground_%s_%s.jpg" % [TEXTURES, layer, map]))
	var noise := FastNoiseLite.new()
	noise.seed = terrain_seed + 5
	noise.frequency = 0.012
	noise.fractal_octaves = 4
	var patches := NoiseTexture2D.new()
	patches.width = 512
	patches.height = 512
	patches.seamless = true
	patches.noise = noise
	material.set_shader_parameter("patch_noise", patches)
	material.set_shader_parameter("tint", Color(0.78, 0.76, 0.72))
	return material

func _ready() -> void:
	super()
	# The light comes from where the sun stands in the sky picture.
	$Sun.look_at_from_position(Vector3(0.376517, 0.740951, -0.556081) * 100.0, Vector3.ZERO)
