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

## Pitches within half a degree of straight up or down, where the conversion
## back to Euler angles switches to its gimbal-lock form. The engine and the
## math bundled with godot-cpp do not switch at the same angle, so the kernel
## carries the engine's own conversion; this is the case that tells them apart.
func test_transform_matches_near_gimbal_lock() -> void:
	if not _native():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 2024
	var count := 20000
	var positions := PackedVector3Array()
	var rotations := PackedVector3Array()
	var sizes := PackedVector3Array()
	positions.resize(count)
	rotations.resize(count)
	sizes.resize(count)
	for i in count:
		positions[i] = Vector3(i, 0.0, -i)
		var pitch := rng.randf_range(89.5, 90.5) * (1.0 if i % 2 == 0 else -1.0)
		rotations[i] = Vector3(pitch, rng.randf_range(-180.0, 180.0), rng.randf_range(-180.0, 180.0))
		sizes[i] = Vector3.ONE
	var data := LoomData.Data.new()
	data.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
	data.registerStream(LoomData.AttrRotation, rotations, LoomData.DataType.Vector)
	data.registerStream(LoomData.AttrSize, sizes, LoomData.DataType.Vector)
	for turn_range in [0.0, 0.2, 45.0]:
		var settings := _settings(true, true, 31)
		settings.rotation_min = Vector3(-turn_range, -turn_range, -turn_range)
		settings.rotation_max = Vector3(turn_range, turn_range, turn_range)
		var scripted := _run(data, settings, true)
		var native := _run(data, settings, false)
		assert_bool(_bytes(native, LoomData.AttrRotation) == _bytes(scripted, LoomData.AttrRotation)) \
			.override_failure_message("rotation differs near gimbal lock (turn range %s)" % turn_range).is_true()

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

# --- gather (pick) and the filter nodes ------------------------------------------

const RangeNode = preload("res://addons/pcgodot/nodes/attribute_filter_range.gd")
const RangeSettings = preload("res://addons/pcgodot/nodes/attribute_filter_range_settings.gd")
const DensityNode = preload("res://addons/pcgodot/nodes/density_filter.gd")
const FilterNode = preload("res://addons/pcgodot/nodes/filter.gd")
const Columns = preload("res://addons/pcgodot/flow_data_columns.gd")

const SPECIALS := [0.0, -0.0, 1.0, -1.0, 0.5, NAN, INF, -INF, 0.25, 0.75, 2.0, 6.0, 1e-9]

## Every numeric storage the filters read, with NaN, infinities and values that
## sit exactly on the range bounds used below.
func _attribute_data(count : int) -> LoomData.Data:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var f := PackedFloat32Array(); var g := PackedFloat32Array(); var i32 := PackedInt32Array()
	var b := PackedByteArray(); var dbl := PackedFloat64Array(); var i64 := PackedInt64Array()
	var v := PackedVector3Array(); var col := PackedColorArray(); var names := PackedStringArray()
	var v2 := PackedVector2Array(); var v4 := PackedVector4Array()
	for k in count:
		var x : float = SPECIALS[k] if k < SPECIALS.size() else snappedf(rng.randf_range(-8.0, 8.0), 0.125)
		var y : float = SPECIALS[(k + 5) % SPECIALS.size()] if k < SPECIALS.size() else snappedf(rng.randf_range(-8.0, 8.0), 0.125)
		f.append(x)
		g.append(y)
		i32.append(int(x) if is_finite(x) else -3)
		b.append([0, 1, 2, 255][k % 4])
		dbl.append(x / 3.0 if is_finite(x) else x)
		i64.append((1 << 53) + k)
		v.append(Vector3(x, y if is_finite(y) else 1.0, rng.randf()))
		col.append(Color(rng.randf(), rng.randf() * 3.0, absf(x) if is_finite(x) else 0.5, rng.randf()))
		names.append("n%d" % (k % 7))
		v2.append(Vector2(k, -k))
		v4.append(Vector4(k, x if is_finite(x) else 0.0, 2, 3))
	var d := LoomData.Data.new()
	d.registerStream("f", f, LoomData.DataType.Float)
	d.registerStream("g", g, LoomData.DataType.Float)
	d.registerStream("i", i32, LoomData.DataType.Int)
	d.registerStream("b", b, LoomData.DataType.Bool)
	d.registerStream("d", dbl, LoomData.DataType.Double)
	d.registerStream("l", i64, LoomData.DataType.Int64)
	d.registerStream("v", v, LoomData.DataType.Vector)
	d.registerStream("c", col, LoomData.DataType.Color)
	d.registerStream("s", names, LoomData.DataType.String)
	d.registerStream("v2", v2, LoomData.DataType.Vector2)
	d.registerStream("v4", v4, LoomData.DataType.Vector4)
	d.registerStream("one", PackedFloat32Array([0.5]), LoomData.DataType.Float)
	return d

## Everything a Data carries, as bytes: stream order, names, types and the raw
## contents of every container.
func _data_bytes(data) -> PackedByteArray:
	if data == null:
		return var_to_bytes("null")
	var parts := []
	for stream_name in data.streams:
		var stream : Dictionary = data.streams[stream_name]
		parts.append([String(stream_name), int(stream.data_type), typeof(stream.container), var_to_bytes(stream.container)])
	return var_to_bytes([parts, Array(data.tags), data.last_added_stream_name])

## Runs `node_script` on both backends and returns the two outcomes, each
## [error text, bytes of every output].
func _both(node_script, settings, inputs : Array) -> Array:
	var outcomes := []
	for script_only in [true, false]:
		LoomAccel.force_script = script_only
		var node = node_script.new()
		node.name = "parity_node"
		node.settings = settings
		node.inputs = inputs
		var ctx = LoomData.EvaluationContext.new()
		var dummy = LoomGraphNode3D.new()
		ctx.owner = dummy
		node.preExecute(ctx)
		node.execute(ctx)
		dummy.free()
		var outputs := []
		for bulk in node.generated_bulks:
			for data in bulk:
				outputs.append(_data_bytes(data))
		outcomes.append([String(node.err), outputs])
	LoomAccel.force_script = false
	return outcomes

func test_pick_matches_the_script_gather() -> void:
	if not _native():
		return
	var data := _attribute_data(3000)
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var picks := PackedInt32Array()
	for k in 5000:
		picks.append(rng.randi_range(-3000, 2999))	# repeats and negative indices
	for picks_case in [picks, PackedInt32Array(), PackedInt32Array([0]), PackedInt32Array([2999, -1, -3000, 0])]:
		for stream_name in ["f", "i", "b", "d", "l", "v", "c", "s", "v2", "v4"]:
			var source = data.streams[stream_name].container
			LoomAccel.force_script = true
			var scripted = Columns.pick(source, picks_case)
			LoomAccel.force_script = false
			var native = Columns.pick(source, picks_case)
			assert_int(typeof(native)).override_failure_message("type of %s" % stream_name).is_equal(typeof(scripted))
			assert_bool(var_to_bytes(native) == var_to_bytes(scripted)).override_failure_message("values of %s" % stream_name).is_true()
	# Not a packed array: both answer null.
	assert_that(ClassDB.class_call_static(&"LoomKernels", &"pick", [1, 2, 3], PackedInt32Array([0]))).is_null()

func test_data_filter_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(2000)
	data.tags = PackedStringArray(["a", "b"])
	var every_third := PackedInt32Array()
	for k in range(0, 2000, 3):
		every_third.append(k)
	for picks in [every_third, PackedInt32Array(), PackedInt32Array([1999, 0, 0, 5])]:
		LoomAccel.force_script = true
		var scripted := _data_bytes(data.filter(picks))
		LoomAccel.force_script = false
		assert_bool(_data_bytes(data.filter(picks)) == scripted).is_true()

func test_attribute_filter_range_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(4000)
	var cases := 0
	for attribute in ["f", "i", "b", "v", "c", "one", "s", "d", "l", "f.x", "v.y", "missing"]:
		for bounds in [[0.25, 0.75], [2.0, 6.0], [6.0, -1.0], [0.0, 0.0]]:
			for flags in [[true, true, false], [false, false, false], [true, false, true], [false, true, true]]:
				var settings = RangeSettings.new()
				settings.attribute_name = attribute
				settings.min_value = bounds[0]
				settings.max_value = bounds[1]
				settings.inclusive_min = flags[0]
				settings.inclusive_max = flags[1]
				settings.use_absolute_value = flags[2]
				var outcomes := _both(RangeNode, settings, [data])
				cases += 1
				assert_bool(outcomes[0] == outcomes[1]) \
					.override_failure_message("attribute=%s bounds=%s flags=%s: %s vs %s" % [attribute, bounds, flags, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_equal(192)

func test_density_filter_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(4000)
	data.registerStream(LoomData.AttrDensity, data.streams["f"].container, LoomData.DataType.Float)
	for invert in [false, true]:
		var settings = LoomDensityFilterNodeSettings.new()
		settings.lower_bound = 0.25
		settings.upper_bound = 0.75
		settings.invert_filter = invert
		var outcomes := _both(DensityNode, settings, [data])
		assert_bool(outcomes[0] == outcomes[1]).is_true()
		assert_str(outcomes[1][0]).is_empty()

func test_filter_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(4000)
	var one_point := data.filter(PackedInt32Array([4]))
	var cases := 0
	for condition in LoomFilterNodeSettings.eCondition.values():
		for names in [["f", "g"], ["f", "0.5"], ["i", "f"], ["b", "i"], ["d", "f"], ["b", "true"], ["l", "i"], ["l", "l"],
				["one", "f"], ["f", "one"], ["v", "f"], ["s", "f"], ["f", "nope"], ["f.x", "g"]]:
			for second in [data, one_point, null]:
				var settings := LoomFilterNodeSettings.new()
				settings.in_nameA = names[0]
				settings.in_nameB = names[1]
				settings.condition = condition
				settings.threshold = 0.3
				var outcomes := _both(FilterNode, settings, [data, second])
				cases += 1
				assert_bool(outcomes[0] == outcomes[1]) \
					.override_failure_message("condition=%d A=%s B=%s second=%s: '%s' vs '%s'" % [condition, names[0], names[1], second != null, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_equal(11 * 14 * 3)
