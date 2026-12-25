# loom_kernels_parity_test.gd
# LoomKernels (native per-point node loops) against the GDScript loops they
# replace. Every comparison is on the raw bytes of the output arrays, so one
# differing bit in one float fails the test. Skipped without the native library.
class_name LoomKernelsParityTest extends GdUnitTestSuite

const TransformNode = preload("res://addons/pcgodot/nodes/transform.gd")
const TransformSettings = preload("res://addons/pcgodot/nodes/transform_settings.gd")

const POINTS := 20000

func after_test() -> void:
	LoomAccel.force_script = false

func _native() -> bool:
	return ClassDB.class_exists(&"LoomKernels")

## Random points with awkward values mixed in: zero and negative coordinates,
## rotations past a full turn, gimbal-lock pitches, zero and negative sizes.
func _points(count : int, seed_value : int, seed_mode : String) -> LoomData.Data:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var positions := PackedVector3Array()
	var rotations := PackedVector3Array()
	var sizes := PackedVector3Array()
	positions.resize(count)
	rotations.resize(count)
	sizes.resize(count)
	var pitches := [90.0, -90.0, 0.0, 180.0, 89.9999, -89.9999]
	for i in count:
		positions[i] = Vector3(rng.randf_range(-5000.0, 5000.0), rng.randf_range(-50.0, 50.0), rng.randf_range(-5000.0, 5000.0))
		rotations[i] = Vector3(rng.randf_range(-400.0, 400.0), rng.randf_range(-400.0, 400.0), rng.randf_range(-400.0, 400.0))
		sizes[i] = Vector3(rng.randf_range(-2.0, 4.0), rng.randf_range(0.0, 4.0), rng.randf_range(0.01, 4.0))
		if i % 97 == 0:
			positions[i] = Vector3(0.0, -0.0, 0.0005)
			rotations[i].x = pitches[(i / 97) % pitches.size()]
		if i % 211 == 0:
			sizes[i] = Vector3.ZERO
	var data := LoomData.Data.new()
	data.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
	data.registerStream(LoomData.AttrRotation, rotations, LoomData.DataType.Vector)
	data.registerStream(LoomData.AttrSize, sizes, LoomData.DataType.Vector)
	match seed_mode:
		"per_point":
			var seeds := PackedInt32Array()
			seeds.resize(count)
			for i in count:
				seeds[i] = rng.randi_range(-2147483648, 2147483647)
			data.registerStream(LoomData.AttrSeed, seeds, LoomData.DataType.Int)
		"shared":
			data.registerStream(LoomData.AttrSeed, PackedInt32Array([987654321]), LoomData.DataType.Int)
		"mismatched":
			data.registerStream(LoomData.AttrSeed, PackedInt32Array([1, 2, 3]), LoomData.DataType.Int)
	return data

func _settings(uniform : bool, local : bool, node_seed : int) -> LoomTransformNodeSettings:
	var s = TransformSettings.new()
	s.random_seed = node_seed
	s.offset_min = Vector3(-1.5, -0.25, -3.0)
	s.offset_max = Vector3(2.5, 0.75, 1.0)
	s.rotation_min = Vector3(-35.0, -180.0, -12.5)
	s.rotation_max = Vector3(20.0, 180.0, 47.0)
	s.scale_min = Vector3(0.3, 0.6, 0.9)
	s.scale_max = Vector3(1.7, 1.1, 2.3)
	s.uniform_scale = uniform
	s.rotation_local_space = local
	return s

func _run(data : LoomData.Data, settings, script_only : bool) -> LoomData.Data:
	LoomAccel.force_script = script_only
	var node = TransformNode.new()
	node.name = "parity_node"
	node.settings = settings
	node.inputs = [data]
	var ctx = LoomData.EvaluationContext.new()
	var dummy = LoomGraphNode3D.new()
	ctx.owner = dummy
	node.preExecute(ctx)
	node.execute(ctx)
	dummy.free()
	LoomAccel.force_script = false
	return node.generated_bulks[0][0]

func _bytes(data : LoomData.Data, stream : StringName) -> PackedByteArray:
	var container : PackedVector3Array = data.streams[stream].container
	return container.to_byte_array()

func test_transform_matches_the_script_loop_bit_for_bit() -> void:
	if not _native():
		return
	var case_index := 0
	for seed_mode in ["none", "per_point", "shared", "mismatched"]:
		for uniform in [true, false]:
			for local in [true, false]:
				case_index += 1
				var data := _points(POINTS, 1000 + case_index, seed_mode)
				var settings := _settings(uniform, local, 12345 + case_index * 7919)
				var scripted := _run(data, settings, true)
				var native := _run(data, settings, false)
				var label := "seed=%s uniform=%s local=%s" % [seed_mode, uniform, local]
				for stream in [LoomData.AttrPosition, LoomData.AttrRotation, LoomData.AttrSize]:
					assert_bool(_bytes(native, stream) == _bytes(scripted, stream)) \
						.override_failure_message("%s differs (%s)" % [stream, label]).is_true()
				assert_int(native.streams.size()).is_equal(scripted.streams.size())

func test_transform_leaves_its_input_untouched() -> void:
	if not _native():
		return
	var data := _points(500, 7, "per_point")
	var before := [_bytes(data, LoomData.AttrPosition), _bytes(data, LoomData.AttrRotation), _bytes(data, LoomData.AttrSize)]
	_run(data, _settings(false, true, 99), false)
	assert_bool(before[0] == _bytes(data, LoomData.AttrPosition)).is_true()
	assert_bool(before[1] == _bytes(data, LoomData.AttrRotation)).is_true()
	assert_bool(before[2] == _bytes(data, LoomData.AttrSize)).is_true()

func test_transform_of_no_points() -> void:
	if not _native():
		return
	var out := _run(_points(0, 1, "none"), _settings(true, false, 1), false)
	assert_int(out.size()).is_equal(0)

func test_point_seeds_match_the_script_hash() -> void:
	if not _native():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var positions := PackedVector3Array()
	for i in 20000:
		positions.append(Vector3(rng.randf_range(-1e5, 1e5), rng.randf_range(-1e3, 1e3), rng.randf_range(-1e5, 1e5)))
	# Values that sit on a rounding boundary or are not ordinary numbers.
	positions.append_array(PackedVector3Array([
		Vector3.ZERO, Vector3(-0.0, 0.0005, -0.0005), Vector3(0.0015, -0.0015, 2.5),
		Vector3(1e9, -1e9, 123456.789), Vector3(0.0004999, 0.0005001, -0.0004999),
	]))
	for node_seed in [0, 1, -1, 12345, 2147483647, -2147483648, 9007199254740993, -1234567890123]:
		var native : PackedInt64Array = ClassDB.class_call_static(&"LoomKernels", &"point_seeds", positions, node_seed)
		var mismatches := 0
		for i in positions.size():
			if native[i] != LoomData.point_seed(positions[i], node_seed):
				mismatches += 1
		assert_int(mismatches).override_failure_message("node_seed %d: %d of %d seeds differ" % [node_seed, mismatches, positions.size()]).is_equal(0)
