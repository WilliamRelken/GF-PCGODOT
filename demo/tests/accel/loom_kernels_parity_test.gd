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

# --- seed stream, Difference and the samplers --------------------------------------

const DifferenceNode = preload("res://addons/pcgodot/nodes/difference.gd")
const DifferenceSettings = preload("res://addons/pcgodot/nodes/difference_settings.gd")
const SurfaceSamplerNode = preload("res://addons/pcgodot/nodes/surface_sampler.gd")
const SamplePointsNode = preload("res://addons/pcgodot/nodes/sample_points.gd")
const VolumeSamplerNode = preload("res://addons/pcgodot/nodes/volume_sampler.gd")
const VolumeSamplerSettings = preload("res://addons/pcgodot/nodes/volume_sampler_settings.gd")

## Points on a jittered lattice so that boxes of neighbours overlap, touch or
## stay apart. `sizes`: "per_point", "shared", "none", or "awkward" (zero,
## negative, tiny and non-finite sizes mixed in).
func _boxes(count : int, seed_value : int, spread : float, sizes : String, extras : bool = false) -> LoomData.Data:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var positions := PackedVector3Array()
	var rotations := PackedVector3Array()
	var extents := PackedVector3Array()
	for i in count:
		positions.append(Vector3(rng.randf_range(-spread, spread), rng.randf_range(-2.0, 2.0), rng.randf_range(-spread, spread)))
		rotations.append(Vector3(rng.randf_range(-180.0, 180.0), rng.randf_range(-180.0, 180.0), rng.randf_range(-180.0, 180.0)))
		var s := Vector3(rng.randf_range(0.2, 3.0), rng.randf_range(0.2, 3.0), rng.randf_range(0.2, 3.0))
		if sizes == "awkward":
			match i % 9:
				0: s = Vector3.ZERO
				1: s = Vector3(-1.5, 2.0, -0.5)
				2: s = Vector3(0.000005, 0.00002, 1.0)
				3: s = Vector3(NAN, 1.0, 1.0)
				4: s = Vector3(1.0, INF, 1.0)
		extents.append(s)
	var d := LoomData.Data.new()
	d.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
	d.registerStream(LoomData.AttrRotation, rotations, LoomData.DataType.Vector)
	match sizes:
		"shared":
			d.registerStream(LoomData.AttrSize, PackedVector3Array([Vector3(1.5, 1.0, 2.0)]), LoomData.DataType.Vector)
		"none":
			pass
		_:
			d.registerStream(LoomData.AttrSize, extents, LoomData.DataType.Vector)
	if extras:
		var weights := PackedFloat32Array()
		var labels := PackedStringArray()
		for i in count:
			weights.append(rng.randf())
			labels.append("p%d" % i)
		d.registerStream("weight", weights, LoomData.DataType.Float)
		d.registerStream("label", labels, LoomData.DataType.String)
		d.registerStream("shared_value", PackedFloat32Array([4.5]), LoomData.DataType.Float)
	return d

func test_point_seed_stream_matches_the_script_hash() -> void:
	if not _native():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var positions := PackedVector3Array([Vector3.ZERO, Vector3(-0.0, 0.0005, -0.0005), Vector3(1e9, -1e9, 0.0015)])
	for i in 20000:
		positions.append(Vector3(rng.randf_range(-1e4, 1e4), rng.randf_range(-100.0, 100.0), rng.randf_range(-1e4, 1e4)))
	for node_seed in [0, 12345, -7, 2147483647, 1 << 40]:
		LoomAccel.force_script = true
		var scripted := LoomData.point_seed_stream(positions, node_seed)
		LoomAccel.force_script = false
		var native := LoomData.point_seed_stream(positions, node_seed)
		assert_bool(native == scripted).override_failure_message("node_seed %d" % node_seed).is_true()
	assert_int(LoomData.point_seed_stream(PackedVector3Array(), 1).size()).is_equal(0)

func test_difference_matches_on_both_backends() -> void:
	if not _native():
		return
	var cases := 0
	for sizes in ["per_point", "shared", "none", "awkward"]:
		var a := _boxes(1500, 21, 40.0, sizes, true)
		var b := _boxes(400, 22, 40.0, sizes)
		for operation in DifferenceSettings.eOperation.values():
			for density_function in DifferenceSettings.eDensityFunction.values():
				for overlap_source in [DifferenceSettings.eOverlapSource.FromA, DifferenceSettings.eOverlapSource.MergeAAndB]:
					var settings = DifferenceSettings.new()
					settings.operation = operation
					settings.density_function = density_function
					settings.intersection_overlap_source = overlap_source
					settings.union_overlap_source = overlap_source
					var outcomes := _both(DifferenceNode, settings, [a, b])
					cases += 1
					assert_bool(outcomes[0] == outcomes[1]) \
						.override_failure_message("sizes=%s op=%d fn=%d source=%d: '%s' vs '%s'" % [sizes, operation, density_function, overlap_source, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_greater(100)
	# A non-finite position is reported with the same index on both backends.
	var broken := _boxes(50, 5, 10.0, "per_point")
	broken.getVector3Container(LoomData.AttrPosition)[37] = Vector3(1.0, NAN, 2.0)
	for inputs in [[broken, _boxes(10, 6, 10.0, "per_point")], [_boxes(10, 6, 10.0, "per_point"), broken]]:
		var outcomes := _both(DifferenceNode, DifferenceSettings.new(), inputs)
		assert_bool(outcomes[0] == outcomes[1]).is_true()
		assert_str(outcomes[1][0]).contains("index 37")

func test_surface_sampler_on_boxes_matches_on_both_backends() -> void:
	if not _native():
		return
	for per_box in [0, 1, 7, 200]:
		for sizes in ["per_point", "awkward"]:
			var settings := LoomSurfaceSamplerNodeSettings.new()
			settings.num_points = per_box
			settings.point_size = Vector3(0.5, 2.0, 1.25)
			settings.random_seed = 4242 + per_box
			var outcomes := _both(SurfaceSamplerNode, settings, [_boxes(300, 31, 25.0, sizes)])
			assert_bool(outcomes[0] == outcomes[1]) \
				.override_failure_message("per_box=%d sizes=%s: '%s' vs '%s'" % [per_box, sizes, outcomes[0][0], outcomes[1][0]]).is_true()
			assert_int(outcomes[1][1].size()).is_equal(1)

func test_sample_points_matches_on_both_backends() -> void:
	if not _native():
		return
	var plain := _boxes(250, 41, 30.0, "per_point", true)
	var bounded := _boxes(250, 42, 30.0, "per_point", true)
	var lows := PackedVector3Array()
	var highs := PackedVector3Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	for i in 250:
		lows.append(Vector3(rng.randf_range(-3.0, 0.0), rng.randf_range(-1.0, 0.0), rng.randf_range(-0.2, 0.0)))
		highs.append(Vector3(rng.randf_range(0.0, 3.0), rng.randf_range(0.0, 1.0), rng.randf_range(0.0, 5.0)))
	bounded.registerStream(LoomData.AttrBoundsMin, lows, LoomData.DataType.Vector)
	bounded.registerStream(LoomData.AttrBoundsMax, highs, LoomData.DataType.Vector)
	var cases := 0
	for source in [plain, bounded, _boxes(40, 43, 30.0, "awkward"), _boxes(0, 44, 1.0, "per_point")]:
		for distribution in LoomSamplePointsNodeSettings.eDistribution.values():
			for variant in 4:
				var settings := LoomSamplePointsNodeSettings.new()
				settings.distribution = distribution
				settings.random_seed = 100 + variant
				settings.inherit_attributes = variant % 2 == 1
				settings.legacy_scale_from_extent = variant >= 2
				settings.phase = [0.0, 0.37, -1.25, 12.5][variant]
				settings.size = [1.0, 0.5, 2.0, 1.0][variant]
				var group_sizes : Array[int] = []
				group_sizes.assign([[32], [5, 0, 3], [1, 2, -4, 6], [16]][variant])
				settings.groups = group_sizes
				settings.out_group_id = ["", "group", "group", ""][variant]
				settings.num_samples = [64, 300, 5, 0][variant]
				settings.sampling_distance = [0.2, 0.5, 1.0, 0.33][variant]
				settings.max_x = [32, 4, 6, 0][variant]
				settings.max_y = [32, 3, 1, 5][variant]
				settings.max_z = [32, 5, 2, 5][variant]
				settings.new_size_factor = [1.0, 0.8, 1.5, 1.0][variant]
				var outcomes := _both(SamplePointsNode, settings, [source])
				cases += 1
				assert_bool(outcomes[0] == outcomes[1]) \
					.override_failure_message("points=%d distribution=%d variant=%d: '%s' vs '%s'" % [source.size(), distribution, variant, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_equal(64)

func test_volume_sampler_on_points_matches_on_both_backends() -> void:
	if not _native():
		return
	var outcomes := _both(VolumeSamplerNode, VolumeSamplerSettings.new(), [_boxes(200, 51, 30.0, "per_point", true)])
	assert_bool(outcomes[0] == outcomes[1]).override_failure_message("'%s' vs '%s'" % [outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(outcomes[1][1].size()).is_equal(1)

## touching_any() must answer what query() answers from the other side: the
## Difference node relies on it to index only the smaller of its two inputs.
## Boxes sit on an integer lattice so that many pairs touch exactly on a face,
## an edge or a corner; a few are huge (the index's "wide" list), flat or empty.
func test_touching_any_mirrors_query() -> void:
	var backends := [true, false] if ClassDB.class_exists(&"LoomBoxIndex") else [true]
	var rng := RandomNumberGenerator.new()
	rng.seed = 808
	var sets := []
	for count in [700, 90]:
		var centers := PackedVector3Array()
		var sizes := PackedVector3Array()
		for i in count:
			centers.append(Vector3(rng.randi_range(-20, 20), rng.randi_range(-2, 2), rng.randi_range(-20, 20)))
			var s := Vector3(rng.randi_range(0, 3), rng.randi_range(0, 3), rng.randi_range(0, 3))
			if i % 53 == 0:
				s = Vector3(4000.0, 1.0, 4000.0)
			elif i % 7 == 0:
				s += Vector3(rng.randf(), rng.randf(), rng.randf())
			sizes.append(s)
		sets.append([centers, sizes])
	var answers := []
	for script in backends:
		LoomAccel.force_script = script
		for pair in [[sets[0], sets[1]], [sets[1], sets[0]]]:
			var stored : Array = pair[0]
			var given : Array = pair[1]
			var index_of_stored = LoomAccel.box_index()
			index_of_stored.insert(stored[0], stored[1])
			var index_of_given = LoomAccel.box_index()
			index_of_given.insert(given[0], given[1])
			for hit in [true, false]:
				# Which of the `given` boxes touch a `stored` one, asked both ways.
				var mirrored : PackedInt32Array = index_of_stored.touching_any(given[0], given[1], hit)
				var direct : PackedInt32Array = index_of_given.query(stored[0], stored[1], hit)
				assert_bool(mirrored == direct).override_failure_message("script=%s hit=%s: %d vs %d indices" % [script, hit, mirrored.size(), direct.size()]).is_true()
				assert_int(mirrored.size()).is_greater(0)
				answers.append(mirrored)
	LoomAccel.force_script = false
	if backends.size() == 2:
		for k in 4:
			assert_bool(answers[k] == answers[k + 4]).override_failure_message("script and native differ in case %d" % k).is_true()
	# Arrays of different lengths give no answer, on both backends.
	for script in backends:
		LoomAccel.force_script = script
		var index = LoomAccel.box_index()
		index.insert(sets[0][0], sets[0][1])
		assert_int(index.touching_any(sets[1][0], PackedVector3Array(), true).size()).is_equal(0)
	LoomAccel.force_script = false

# --- Point Offsets, Copy, Expression ---------------------------------------------

const PointOffsetsNode = preload("res://addons/pcgodot/nodes/point_offsets.gd")
const PointOffsetsSettings = preload("res://addons/pcgodot/nodes/point_offsets_settings.gd")
const CopyNode = preload("res://addons/pcgodot/nodes/copy.gd")
const ExpressionNode = preload("res://addons/pcgodot/nodes/expression.gd")

## `data` with pitches at and around the poles (where Euler angles are read
## back by a different formula) and, when asked, a quaternion rotation stream.
func _with_poles(data : LoomData.Data, quats : bool) -> LoomData.Data:
	var rotations : PackedVector3Array = data.streams[LoomData.AttrRotation].container
	var pitches := [90.0, -90.0, 89.99, -89.99, 89.97, 90.03, 89.7, -89.75, 270.0, 0.0]
	for i in rotations.size():
		if i % 3 == 0:
			rotations[i] = Vector3(pitches[(i / 3) % pitches.size()], rotations[i].y, rotations[i].z if i % 2 == 0 else 0.0)
	data.streams[LoomData.AttrRotation].container = rotations
	if quats:
		var turns := PackedVector4Array()
		for i in rotations.size():
			var q := Quaternion.from_euler(Vector3(deg_to_rad(rotations[i].z), deg_to_rad(rotations[i].x), deg_to_rad(rotations[i].y)))
			turns.append(Vector4(q.x, q.y, q.z, q.w))
		data.registerStream(LoomData.AttrRotationQuat, turns, LoomData.DataType.Quaternion)
	return data

func _vectors(values : Array) -> Array[Vector3]:
	var typed : Array[Vector3] = []
	typed.assign(values)
	return typed

func test_point_offsets_matches_on_both_backends() -> void:
	if not _native():
		return
	var anchors := _with_poles(_boxes(400, 51, 20.0, "per_point", true), false)
	var with_objects := _with_poles(_boxes(60, 52, 20.0, "awkward", true), false)
	var things : Array = []
	for i in 60:
		things.append(null if i % 2 == 0 else BoxMesh.new())
	with_objects.registerStream("thing", Array(things, TYPE_OBJECT, &"Resource", null), LoomData.DataType.Resource)
	var inputs := {
		"plain": anchors,
		"objects": with_objects,
		"quats": _with_poles(_boxes(80, 53, 20.0, "per_point", true), true),
		"shared size": _boxes(40, 54, 20.0, "shared"),
		"one": _boxes(1, 55, 20.0, "per_point", true),
	}
	var patterns := [
		[[Vector3(1, 0, 0)], [], [], []],
		[[Vector3(1, 0, 0), Vector3(-1, 0.5, 0), Vector3(0, 0, 1.25), Vector3(0, -2, -1)], [Vector3(0, 90, 0), Vector3(45, 10, -30)], [Vector3(1, 2, 0.5)], ["a", "b"]],
		[[Vector3.ZERO, Vector3(0.1, 0.2, 0.3), Vector3(3, 3, 3)], [Vector3(90, 0, 0), Vector3(-90, 30, 5), Vector3(89.99, 0, 0)], [Vector3.ONE, Vector3(-1, 0, 2), Vector3(0.5, 0.5, 0.5)], ["x", "y", "z", "unused"]],
		[[], [], [], []],
	]
	var cases := 0
	for input_name in inputs:
		for pattern in patterns:
			for flags in 16:
				for names in [["parent_index", "offset_index", "offset_label"], ["", "", ""], ["p", "", "weight"]]:
					if input_name != "plain" and (flags % 5 != 0 or names[0] == "p"):
						continue
					var settings := PointOffsetsSettings.new()
					settings.offsets = _vectors(pattern[0])
					settings.rotations = _vectors(pattern[1])
					settings.sizes = _vectors(pattern[2])
					var labels : Array[String] = []
					labels.assign(pattern[3])
					settings.labels = labels
					settings.local_space = flags & 1 != 0
					settings.combine_rotation = flags & 2 != 0
					settings.scale_offsets_by_anchor_size = flags & 4 != 0
					settings.inherit_anchor_size = flags & 8 != 0
					settings.parent_index_attribute = names[0]
					settings.offset_index_attribute = names[1]
					settings.label_attribute = names[2]
					var outcomes := _both(PointOffsetsNode, settings, [inputs[input_name]])
					cases += 1
					assert_bool(outcomes[0] == outcomes[1]) \
						.override_failure_message("%s pattern=%d flags=%d names=%s: '%s' vs '%s'" % [input_name, patterns.find(pattern), flags, names, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_greater(200)

func test_copy_to_targets_matches_on_both_backends() -> void:
	if not _native():
		return
	var sources := {
		"plain": _with_poles(_boxes(7, 61, 2.0, "per_point", true), false),
		"quats": _with_poles(_boxes(5, 62, 2.0, "per_point", true), true),
		"one": _boxes(1, 63, 2.0, "per_point", true),
		"awkward": _boxes(9, 64, 2.0, "awkward"),
	}
	var seeded := _with_poles(_boxes(300, 65, 40.0, "per_point", true), false)
	var seeds := PackedInt32Array()
	for i in 300:
		seeds.append((i * 2654435761) & 0x7fffffff if i % 4 != 0 else -i)
	seeded.registerStream(LoomData.AttrSeed, seeds, LoomData.DataType.Int)
	var targets := {
		"plain": _with_poles(_boxes(300, 66, 40.0, "per_point", true), false),
		"seeded": seeded,
		"quats": _with_poles(_boxes(120, 67, 40.0, "awkward", true), true),
		"no size": _boxes(50, 68, 40.0, "none"),
	}
	var cases := 0
	for source_name in sources:
		for target_name in targets:
			for selection in [LoomCopyNodeSettings.eSourceSelection.Cycle, LoomCopyNodeSettings.eSourceSelection.RandomDeterministic]:
				for flags in 4:
					for inheritance in 4:
						if (source_name != "plain" or target_name == "no size") and inheritance != (flags + cases) % 4:
							continue
						var settings := LoomCopyNodeSettings.new()
						settings.mode = LoomCopyNodeSettings.eMode.SourceToTargets
						settings.source_selection = selection
						settings.combine_source_with_target_transform = flags & 1 != 0
						settings.inherit_target_scale = flags & 2 != 0
						settings.attribute_inheritance = inheritance
						settings.generate_copy_id = "copy" if cases % 2 == 0 else ""
						settings.write_target_index_attribute = "target" if cases % 3 == 0 else ""
						settings.random_seed = 900 + cases
						var outcomes := _both(CopyNode, settings, [sources[source_name], targets[target_name]])
						cases += 1
						assert_bool(outcomes[0] == outcomes[1]) \
							.override_failure_message("%s -> %s selection=%d flags=%d inheritance=%d: '%s' vs '%s'" % [source_name, target_name, selection, flags, inheritance, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_greater(150)

func test_linear_copy_matches_on_both_backends() -> void:
	if not _native():
		return
	var inputs := {
		"plain": _with_poles(_boxes(200, 71, 20.0, "per_point", true), false),
		"quats": _with_poles(_boxes(90, 72, 20.0, "awkward", true), true),
		"no size": _boxes(30, 73, 20.0, "none"),
	}
	var steps := [
		[Vector3.ZERO, Vector3.ZERO],
		[Vector3(1.5, 0, 0), Vector3.ZERO],
		[Vector3(0.5, 0.25, -2), Vector3(0, 30, 0)],
		[Vector3(0, 1, 0), Vector3(89.99, 10, 0)],
		[Vector3(-1, 2, 3), Vector3(45, -120, 75)],
	]
	for input_name in inputs:
		for copies in [0, 1, 2, 9]:
			for step in steps:
				var settings := LoomCopyNodeSettings.new()
				settings.mode = LoomCopyNodeSettings.eMode.LinearCopies
				settings.num_copies = copies
				settings.translation = step[0]
				settings.rotation = step[1]
				settings.generate_copy_id = "copy" if copies != 2 else ""
				var outcomes := _both(CopyNode, settings, [inputs[input_name]])
				assert_bool(outcomes[0] == outcomes[1]) \
					.override_failure_message("%s copies=%d step=%s: '%s' vs '%s'" % [input_name, copies, step, outcomes[0][0], outcomes[1][0]]).is_true()

const EXPRESSION_ARGS := { "k": 1.75, "n": 3, "flag": true, "off": false, "vec": Vector3(0.5, -2.0, 4.0), "word": "w" }

## Expressions the native evaluator must compute itself.
const NATIVE_EXPRESSIONS : Array[String] = [
	"f * 0.5 + 0.25", "v.y + f", "Index % 2 == 0", "sin(f) * g + k", "v * 2.0", "v * 2", "2 * v", "0.5 * v", "f * v", "i * v", "v * i",
	"v / 2", "v / f", "v / i", "v / v", "v + v * v - v", "-v", "v == v", "v != Vector3(1, 2, 3)", "Vector3(f, i, 1.5)", "Vector3(f, g, Index).z",
	"Vector3(l, d, 1e40)", "v.x * v.y - v.z", "(v * 0.1).x", "i + 1", "i * i - 3", "i / 2", "i % 3", "-i % 3", "i / -2", "l * l", "l * l * l * 31", "l + i", "-l", "l / 7", "l % 1000",
	"l == l", "l > i", "l - 9007199254740993", "i + f", "f - i", "i * d", "d / i", "f / 0", "f / 0.0", "i / 2.0", "d * d", "l + 0.5", "l * 1.0 == l",
	"f < g", "f <= g", "f > i", "f >= d", "f == g", "f != g", "f == f", "i == 3", "i != f", "b == 1", "b and f", "b or i", "f and g", "f or d", "not b", "!f", "!i",
	"not f > 2", "not (f > 2) or g < 1 and i", "f > 0 && g > 0 || i", "f>0&&g>0", "not not f", "not -f", "-f", "- -f", "-i * -2", "2 * -f", "f - -g", "f--g", "f+-g*-i",
	"true", "false", "true == (f > 0)", "true and false", "(f > 0) != (g > 0)", "flag and f > 0", "off or not flag", "flag == off",
	"1", "2.5", "1e3", "1.5e-2", "1.", ".5 + f", "1.e2", "3.0E+2 * f", "007 + i", "PI * f", "TAU", "PI", "Size - Index", "Index / Size", "Index / (Size * 1.0)", "Index * Index % 7",
	"f * k + n", "n % 3 + Index", "vec + v", "vec.x * f", "vec * k", "vec", "k", "n", "flag", "one * 2", "one + f", "one",
	"abs(f)", "abs(i)", "abs(l)", "sign(f)", "sign(i)", "floor(f)", "floor(i)", "ceil(d)", "ceil(l)", "round(f)", "round(i)", "sqrt(abs(f))", "sqrt(f)",
	"pow(f, 2)", "pow(f, g)", "pow(i, 2)", "atan2(f, g)", "fmod(f, 3)", "fposmod(f, 3.0)", "posmod(i, 3)", "posmod(l, -7)",
	"min(f, g)", "max(f, g, d)", "min(f, g, d, one, k)", "min(i, 3)", "max(i, l, 2)", "clamp(f, -1.0, 1.0)", "clamp(f, g, d)", "clamp(i, -1, 1)", "clampf(f, 0, 1)", "clampi(i, 0, 5)",
	"lerpf(f, g, 0.5)", "inverse_lerp(f, g, d)", "smoothstep(0, 1, f)", "remap(f, 0, 1, 10, 20)", "snappedf(f, 0.5)", "wrapf(f, 0, 1)", "wrapi(i, 0, 3)", "wrapi(i, 2, 2)",
	"floori(f)", "ceili(f)", "roundi(d)", "absi(i)", "signi(i)", "signf(f)", "mini(i, 2)", "maxi(i, l)", "maxf(f, g)", "minf(f, 1)",
	"is_nan(f)", "is_inf(f)", "is_finite(f)", "is_zero_approx(f)", "is_equal_approx(f, g)", "is_nan(f) or is_inf(g)",
	"exp(f)", "log(f)", "sin(i)", "cos(f) + tan(g)", "asin(f)", "acos(f)", "atan(f)", "sinh(f)", "cosh(f)", "tanh(f)", "asinh(f)", "acosh(f)", "atanh(f)",
	"deg_to_rad(f)", "rad_to_deg(f)", "pingpong(f, 2)", "move_toward(f, g, 0.5)", "floorf(f)", "ceilf(f)", "roundf(f)", "absf(f)",
	"sin(f,)", "max(f, g,)", "  f\t+\n g  ", "((((f))))", "sin(cos(tan(f)))", "abs(sign(floor(f * 3.7)))",
]

## Expressions it must decline, leaving them (and their errors) to Expression.
const DECLINED_EXPRESSIONS : Array[String] = [
	"clamp(f, 0, 1)", "min(f, 1)", "max(i, 2.5)", "lerp(f, g, 0.5)", "str(f)", "f ** 2", "i & 3", "i | 3", "i ^ 3", "i << 1", "i >> 1", "~i",
	"s + \"x\"", "c", "v2", "v4.x", "v[0]", "[f, g]", "{}", "f in [1.0]", "INF", "NAN", "-INF * f", "null", "self", "word", "word == \"w\"",
	"f + ", "(f", "f g", "f )", "f 1", "f.5", "7 / i", "i % 0", "i / (i - i)", "Index % (Index - 3)", "posmod(i, 0)", "true + 1", "flag * 2", "v + 1", "1 / v", "1 + v", "v < v", "v % v", "5 % f", "f % 2",
	"flag < off", "f == true", "- not f", "not v", "v and f", "unknown + 1", "f.x", "v.w", "v.length()", "f.abs()", "Vector3(1, 2)", "Vector3(v)", "Vector3(flag, 1, 2)",
	"Color(f, f, f)", "Vector2(f, g)", "0x10 + i", "0b11", "abs(v)", "abs(flag)", "sin(flag)", "absi(f)", "mini(f, 2)", "sign(v)", "floor(v)", "clamp(i, 0.0, 1)", "typeof(f)",
	"f = 1", "f & g", "sin", "Vector3", "1.5.x", "é + 1", "$f",
]

func _expression_outcomes(text : String, out_name : String, data : LoomData.Data) -> Array:
	var settings := LoomExpressionNodeSettings.new()
	settings.expression = text
	settings.out_name = out_name
	settings.args = EXPRESSION_ARGS
	return _both(ExpressionNode, settings, [data])

func test_expression_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(300)
	var cases := 0
	for text in NATIVE_EXPRESSIONS + DECLINED_EXPRESSIONS:
		# The default name, then every kind of stream the result can overwrite.
		for out_name in ["expr", "f", "i", "b", "d", "l", "v", "s"]:
			var outcomes := _expression_outcomes(text, out_name, data)
			cases += 1
			assert_bool(outcomes[0] == outcomes[1]) \
				.override_failure_message("'%s' -> %s: '%s' vs '%s'" % [text, out_name, outcomes[0][0], outcomes[1][0]]).is_true()
	# One point, and a stream shared by every point.
	for count in [1, 2]:
		for text in NATIVE_EXPRESSIONS:
			var outcomes := _expression_outcomes(text, "expr", _attribute_data(count))
			assert_bool(outcomes[0] == outcomes[1]).override_failure_message("'%s' on %d point(s)" % [text, count]).is_true()
	assert_int(cases).is_greater(2000)

## Asks the kernel directly, the way the node does, whether it computes `text`.
func _computed_natively(text : String, data : LoomData.Data) -> bool:
	var names := PackedStringArray(["Index", "Size"])
	var values : Array = [0, data.size()]
	for argument in EXPRESSION_ARGS:
		names.append(argument)
		values.append(EXPRESSION_ARGS[argument])
	var first_column := values.size()
	for stream_name in data.streams:
		names.append(str(stream_name))
		values.append(data.streams[stream_name].container)
	return ClassDB.class_call_static(&"LoomKernels", &"evaluate_expression", text, names, values, first_column, data.size(), -1).size() == 2

func test_expression_subset_is_what_the_kernel_computes() -> void:
	if not _native():
		return
	var data := _attribute_data(50)
	for text in NATIVE_EXPRESSIONS:
		assert_bool(_computed_natively(text, data)).override_failure_message("'%s' was left to the script" % text).is_true()
	for text in DECLINED_EXPRESSIONS:
		assert_bool(_computed_natively(text, data)).override_failure_message("'%s' was computed natively" % text).is_false()

const _FUZZ_ATOMS : Array[String] = [
	"f", "g", "i", "b", "d", "l", "v", "one", "k", "n", "flag", "off", "vec", "Index", "Size", "v.x", "v.z", "vec.y",
	"0", "1", "2", "3", "-1", "0.5", "2.0", "1e2", "0.0", "true", "false", "PI",
]
const _FUZZ_BINARY : Array[String] = [
	"+", "-", "*", "/", "%", "+", "-", "*", "<", "<=", ">", ">=", "==", "!=", "and", "or", "&&", "||", "**", "&", "|",
]
const _FUZZ_CALLS : Array = [
	["sin", 1], ["cos", 1], ["sqrt", 1], ["abs", 1], ["sign", 1], ["floor", 1], ["ceil", 1], ["round", 1], ["absf", 1], ["absi", 1],
	["floori", 1], ["roundi", 1], ["is_nan", 1], ["is_finite", 1], ["exp", 1], ["atan", 1],
	["min", 2], ["max", 2], ["min", 3], ["pow", 2], ["atan2", 2], ["fmod", 2], ["maxf", 2], ["mini", 2], ["snappedf", 2],
	["clamp", 3], ["clampf", 3], ["clampi", 3], ["lerpf", 3], ["lerp", 3], ["smoothstep", 3], ["wrapf", 3],
	["Vector3", 3], ["str", 1],
]

func _fuzz_expression(rng : RandomNumberGenerator, depth : int) -> String:
	var roll := rng.randi_range(0, 9)
	if depth <= 0 or roll < 2:
		return _FUZZ_ATOMS[rng.randi_range(0, _FUZZ_ATOMS.size() - 1)]
	if roll < 6:
		var op := _FUZZ_BINARY[rng.randi_range(0, _FUZZ_BINARY.size() - 1)]
		var text := "%s %s %s" % [_fuzz_expression(rng, depth - 1), op, _fuzz_expression(rng, depth - 1)]
		return "(%s)" % text if rng.randi_range(0, 2) == 0 else text
	if roll < 8:
		return ["-", "not ", "!", "- -", "not -"][rng.randi_range(0, 4)] + _fuzz_expression(rng, depth - 1)
	var call : Array = _FUZZ_CALLS[rng.randi_range(0, _FUZZ_CALLS.size() - 1)]
	var arguments := PackedStringArray()
	for a in call[1]:
		arguments.append(_fuzz_expression(rng, depth - 1))
	return "%s(%s)" % [call[0], ", ".join(arguments)]

## Random expressions, valid or not: whatever Expression makes of each one (a
## value of some type, or an error), the node must give the same with the
## library loaded.
func test_random_expressions_match_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(48)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261224
	var native := 0
	var failing := 0
	var total := 4000
	for round in total:
		var text := _fuzz_expression(rng, rng.randi_range(1, 4))
		var out_name : String = ["expr", "expr", "expr", "f", "i", "l", "d", "b"][round % 8]
		var outcomes := _expression_outcomes(text, out_name, data)
		assert_bool(outcomes[0] == outcomes[1]) \
			.override_failure_message("'%s' -> %s: '%s' vs '%s'" % [text, out_name, outcomes[0][0], outcomes[1][0]]).is_true()
		if outcomes[0][0] != "":
			failing += 1
		elif _computed_natively(text, data):
			native += 1
	# The run must exercise both the native path and the errors it leaves alone.
	assert_int(native).is_greater(total / 5)
	assert_int(failing).is_greater(total / 10)
	print("random expressions: %d computed natively, %d errors, %d left to the script" % [native, failing, total - native - failing])

# --- Transform reads, bounds, Self Pruning, Partition ----------------------------

const SelfPruningNode = preload("res://addons/pcgodot/nodes/self_pruning.gd")
const PartitionNode = preload("res://addons/pcgodot/nodes/partition.gd")

func test_batch_transforms_match_at_index() -> void:
	if not _native():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for quats in [false, true]:
		for sizes in ["per_point", "awkward"]:
			var data := _with_poles(_boxes(500, 81, 30.0, sizes), quats)
			var picks := PackedInt32Array()
			for k in 900:
				picks.append(rng.randi_range(0, 499))
			var answers := []
			for script_only in [true, false]:
				LoomAccel.force_script = script_only
				var trs := data.getTransformsStream()
				assert_bool(trs.use_quats).is_equal(quats)
				var all : Array[Transform3D] = trs.transforms()
				var some : Array[Transform3D] = trs.transformsAt(picks)
				var none : Array[Transform3D] = trs.transformsAt(PackedInt32Array())
				assert_int(all.size()).is_equal(500)
				assert_int(none.size()).is_equal(0)
				assert_bool(all.is_typed() and some.is_typed()).is_true()
				var one_by_one : Array[Transform3D] = []
				for k in picks:
					one_by_one.append(trs.atIndex(k))
				assert_bool(var_to_bytes(some) == var_to_bytes(one_by_one)).override_failure_message("quats=%s sizes=%s script=%s: batch differs from atIndex" % [quats, sizes, script_only]).is_true()
				answers.append([var_to_bytes(all), var_to_bytes(some), var_to_bytes(trs.eulers)])
			LoomAccel.force_script = false
			assert_bool(answers[0] == answers[1]).override_failure_message("quats=%s sizes=%s: backends differ" % [quats, sizes]).is_true()
	# An index outside the data is left to the script, which reports it.
	var short := _boxes(3, 82, 1.0, "per_point")
	assert_that(ClassDB.class_call_static(&"LoomKernels", &"point_transforms",
		short.getVector3Container(LoomData.AttrPosition), short.getVector3Container(LoomData.AttrRotation),
		short.getVector3Container(LoomData.AttrSize), PackedVector4Array(), PackedInt32Array([0, 3]), false)).is_null()

func _with_bounds(data : LoomData.Data, shared : bool) -> LoomData.Data:
	var rng := RandomNumberGenerator.new()
	rng.seed = 91
	var lows := PackedVector3Array()
	var highs := PackedVector3Array()
	for i in (1 if shared else data.size()):
		var a := Vector3(rng.randf_range(-2, 1), rng.randf_range(-2, 1), rng.randf_range(-2, 1))
		var b := a + Vector3(rng.randf_range(-0.5, 3), rng.randf_range(0, 3), rng.randf_range(0, 3))	# sometimes inverted on x
		lows.append(a)
		highs.append(b)
	data.registerStream(LoomData.AttrBoundsMin, lows, LoomData.DataType.Vector)
	data.registerStream(LoomData.AttrBoundsMax, highs, LoomData.DataType.Vector)
	return data

func test_effective_bounds_match_on_both_backends() -> void:
	if not _native():
		return
	var cases := {
		"sizes": _boxes(300, 92, 10.0, "awkward"),
		"shared size": _boxes(300, 93, 10.0, "shared"),
		"no size": _boxes(300, 94, 10.0, "none"),
		"bounds": _with_bounds(_boxes(300, 95, 10.0, "per_point"), false),
		"shared bounds": _with_bounds(_boxes(300, 96, 10.0, "per_point"), true),
		"empty": LoomData.Data.new(),
	}
	for case_name in cases:
		var answers := []
		for script_only in [true, false]:
			LoomAccel.force_script = script_only
			var bounds : Dictionary = cases[case_name].getEffectiveBounds()
			assert_int(bounds.min.size()).is_equal(cases[case_name].size())
			answers.append(var_to_bytes([bounds.min, bounds.max]))
		LoomAccel.force_script = false
		assert_bool(answers[0] == answers[1]).override_failure_message("%s: backends differ" % case_name).is_true()

func test_self_pruning_matches_on_both_backends() -> void:
	if not _native():
		return
	var crowded := _boxes(1500, 101, 12.0, "per_point", true)
	var odd := _boxes(600, 102, 6.0, "awkward", true)
	var strays := _boxes(400, 103, 5.0, "per_point", true)
	var positions : PackedVector3Array = strays.streams[LoomData.AttrPosition].container
	positions[7] = Vector3(NAN, 0, 0)
	positions[90] = Vector3(0, INF, 0)
	positions[200] = Vector3(1e30, -1e30, 3)
	positions[201] = Vector3(-0.0, 0.0, -0.0)
	strays.streams[LoomData.AttrPosition].container = positions
	var inputs := {
		"crowded": crowded,
		"awkward sizes": odd,
		"shared size": _boxes(500, 104, 6.0, "shared"),
		"no size": _boxes(500, 105, 6.0, "none"),
		"bounds": _with_bounds(_boxes(700, 106, 10.0, "per_point", true), false),
		"shared bounds": _with_bounds(_boxes(700, 107, 10.0, "per_point", true), true),
		"strays": strays,
	}
	var cases := 0
	for input_name in inputs:
		for keep in [false, true]:
			for density_function in LoomSelfPruningSettings.eDensityFunction.values():
				var settings := LoomSelfPruningSettings.new()
				settings.keep_self_intersections = keep
				settings.density_function = density_function
				var outcomes := _both(SelfPruningNode, settings, [inputs[input_name]])
				cases += 1
				assert_bool(outcomes[0] == outcomes[1]) \
					.override_failure_message("%s keep=%s density=%d: '%s' vs '%s'" % [input_name, keep, density_function, outcomes[0][0], outcomes[1][0]]).is_true()
		for cell_size in [0.0, 0.01, 0.5, 1.0, 3.7, 1e-30, 1e30]:
			for prefer in [["", ""], ["label", "p3"], ["weight", ""], ["missing", "x"]]:
				var settings := LoomSelfPruningSettings.new()
				settings.mode = LoomSelfPruningSettings.ePruneMode.GridCell
				settings.cell_size = cell_size
				settings.prefer_attribute = prefer[0]
				settings.prefer_value = prefer[1]
				var outcomes := _both(SelfPruningNode, settings, [inputs[input_name]])
				cases += 1
				assert_bool(outcomes[0] == outcomes[1]) \
					.override_failure_message("%s cell=%s prefer=%s: '%s' vs '%s'" % [input_name, cell_size, prefer, outcomes[0][0], outcomes[1][0]]).is_true()
	assert_int(cases).is_greater(200)

func test_partition_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(900)
	var empty_names := PackedStringArray()
	for k in 900:
		empty_names.append(["", " ", "a", "A", "é", "a"][k % 6])
	data.registerStream("names", empty_names, LoomData.DataType.String)
	for attribute in ["i", "l", "b", "s", "names", "f", "d", "v", "c", "one", "@last", "missing", ""]:
		for numbered in ["", "part"]:
			var settings := LoomPartitionNodeSettings.new()
			settings.attribute_name = attribute
			settings.out_partition_attribute = numbered
			var outcomes := _both(PartitionNode, settings, [data])
			assert_bool(outcomes[0] == outcomes[1]) \
				.override_failure_message("by %s numbered=%s: '%s' vs '%s'" % [attribute, numbered, outcomes[0][0], outcomes[1][0]]).is_true()
			if attribute == "b":
				assert_int(outcomes[1][1].size()).is_equal(4)
	var nothing := _both(PartitionNode, LoomPartitionNodeSettings.new(), [LoomData.Data.new()])
	assert_bool(nothing[0] == nothing[1]).is_true()

# --- Grid and Sort ---------------------------------------------------------------

const GridNode = preload("res://addons/pcgodot/nodes/grid.gd")
const SortNode = preload("res://addons/pcgodot/nodes/sort.gd")

func test_grid_matches_on_both_backends() -> void:
	if not _native():
		return
	for counts in [[0, 3, 3], [1, 1, 1], [7, 1, 5], [3, 4, 5], [40, 2, 33], [-2, 1, 1], [1, 1, 300]]:
		for placing in [[Vector3.ZERO, Vector3.ZERO, Vector3.ONE], [Vector3(1.5, -2, 1e6), Vector3(30, 45, 60), Vector3(0.1, 2.5, -0.3)],
				[Vector3(-7, 0.001, 3), Vector3(89.99, 180, -90), Vector3(1e-3, 0, 1e4)]]:
			var settings := LoomGridNodeSettings.new()
			settings.x = counts[0]
			settings.y = counts[1]
			settings.z = counts[2]
			settings.origin = placing[0]
			settings.rotation = placing[1]
			settings.step = placing[2]
			settings.size = 0.75
			settings.random_seed = 11
			var outcomes := _both(GridNode, settings, [])
			assert_bool(outcomes[0] == outcomes[1]) \
				.override_failure_message("grid %s %s: '%s' vs '%s'" % [counts, placing, outcomes[0][0], outcomes[1][0]]).is_true()
			assert_int(outcomes[1][1].size()).is_equal(1)

func test_sort_matches_on_both_backends() -> void:
	if not _native():
		return
	var data := _attribute_data(3000)
	var rng := RandomNumberGenerator.new()
	rng.seed = 12
	var wide := PackedInt32Array()
	var tied := PackedFloat32Array()
	var words := PackedStringArray()
	for k in 3000:
		wide.append([-2147483648, 2147483647, 0, -1, 1][k % 5] if k % 7 == 0 else rng.randi_range(-2147483648, 2147483647))
		tied.append([0.0, -0.0, NAN, -NAN, INF, -INF, 1e-45, -1e-45, 3.4e38, -3.4e38][k % 10] if k % 3 == 0 else float(rng.randi_range(-4, 4)))
		words.append(["b", "a", "", "B", "ab", "é", "a"][k % 7] if k % 2 == 0 else str(rng.randi_range(0, 30)))
	data.registerStream("wide", wide, LoomData.DataType.Int)
	data.registerStream("tied", tied, LoomData.DataType.Float)
	data.registerStream("words", words, LoomData.DataType.String)
	for attribute in ["f", "g", "i", "s", "wide", "tied", "words", "one", "d", "v", "missing"]:
		for descending in [false, true]:
			var settings := LoomSortNodeSettings.new()
			settings.sort_by = attribute
			settings.sort_descending = descending
			var outcomes := _both(SortNode, settings, [data])
			assert_bool(outcomes[0] == outcomes[1]) \
				.override_failure_message("sort by %s descending=%s: '%s' vs '%s'" % [attribute, descending, outcomes[0][0], outcomes[1][0]]).is_true()
	# The native order itself against the script's, on the awkward keys.
	for keys in [tied, wide, PackedFloat32Array(), PackedInt32Array([5])]:
		LoomAccel.force_script = true
		var by_script := LoomAccel.sort_order(keys)
		LoomAccel.force_script = false
		assert_bool(LoomAccel.sort_order(keys) == by_script).is_true()

# --- Threads ---------------------------------------------------------------------

func _set_thread_limit(limit : int) -> void:
	ClassDB.class_call_static(&"LoomKernels", &"set_thread_limit", limit)

## The kernels that split a large input over threads must give the bytes of the
## script loop whatever the number of threads, including counts that do not
## divide evenly and inputs just at the size where splitting starts.
func test_threaded_kernels_match_for_every_thread_count() -> void:
	if not _native():
		return
	for count in [16383, 16384, 16385, 50001]:
		var points := _with_poles(_boxes(count, 121, 60.0, "per_point", true), false)
		var quat_points := _with_poles(_boxes(count, 122, 60.0, "per_point"), true)
		var sources := _with_poles(_boxes(5, 123, 2.0, "per_point", true), false)

		var transform_settings := _settings(false, true, 77)
		var offsets_settings := PointOffsetsSettings.new()
		offsets_settings.offsets = _vectors([Vector3(1, 0, 0), Vector3(0, 0.5, -1), Vector3(-2, 0, 0.25)])
		offsets_settings.rotations = _vectors([Vector3(0, 90, 0), Vector3(30, 0, 60)])
		var copy_settings := LoomCopyNodeSettings.new()
		copy_settings.mode = LoomCopyNodeSettings.eMode.SourceToTargets

		var reference := {}
		for limit in [1, 0, 2, 3, 7, 8, 64]:
			_set_thread_limit(limit)
			var answers := {
				"transform": _both(TransformNode, transform_settings, [points]),
				"point_offsets": _both(PointOffsetsNode, offsets_settings, [points]),
				"copy": _both(CopyNode, copy_settings, [sources, points]),
			}
			LoomAccel.force_script = false
			answers["quat eulers"] = [var_to_bytes(quat_points.getTransformsStream().eulers)]
			LoomAccel.force_script = true
			answers["quat eulers"].append(var_to_bytes(quat_points.getTransformsStream().eulers))
			LoomAccel.force_script = false
			for kernel in answers:
				var outcome : Array = answers[kernel]
				assert_bool(outcome[0] == outcome[1]).override_failure_message("%s, %d points, thread limit %d: differs from the script" % [kernel, count, limit]).is_true()
				if limit == 1:
					reference[kernel] = outcome[1]
				else:
					assert_bool(outcome[1] == reference[kernel]).override_failure_message("%s, %d points: thread limit %d differs from 1" % [kernel, count, limit]).is_true()
	_set_thread_limit(0)
	assert_int(ClassDB.class_call_static(&"LoomKernels", &"get_thread_limit")).is_equal(0)

# --- Select Points, Relax, Grid Fill Bounds, Attribute Noise ----------------------

const SelectPointsNode = preload("res://addons/pcgodot/nodes/select_points.gd")
const RelaxNode = preload("res://addons/pcgodot/nodes/relax.gd")
const GridFillBoundsNode = preload("res://addons/pcgodot/nodes/grid_fill_bounds.gd")
const GridFillBoundsSettings = preload("res://addons/pcgodot/nodes/grid_fill_bounds_settings.gd")
const AttributeNoiseNode = preload("res://addons/pcgodot/nodes/attribute_noise.gd")

func _expect_same(outcomes : Array, what : String) -> void:
	assert_bool(outcomes[0] == outcomes[1]) \
		.override_failure_message("%s: '%s' vs '%s'" % [what, outcomes[0][0], outcomes[1][0]]).is_true()

## Points with a weight column full of awkward values and, on request, a seed
## column in which many points share a seed (so their random keys tie).
func _selectable(count : int, seed_value : int, seeds : String) -> LoomData.Data:
	var data := _boxes(count, seed_value, 40.0, "per_point")
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var weights := PackedFloat32Array()
	var whole := PackedInt32Array()
	var flags := PackedByteArray()
	var point_seeds := PackedInt32Array()
	for k in count:
		weights.append([0.0, -1.0, NAN, INF, 1e-30, 3.0][k % 6] if k % 4 == 0 else rng.randf_range(0.01, 5.0))
		whole.append(rng.randi_range(-2, 6))
		flags.append(k % 3)
		point_seeds.append(rng.randi_range(0, 40) if seeds == "tied" else rng.randi_range(-2147483648, 2147483647))
	data.registerStream("weight", weights, LoomData.DataType.Float)
	data.registerStream("whole", whole, LoomData.DataType.Int)
	data.registerStream("flag", flags, LoomData.DataType.Bool)
	data.registerStream("none", PackedFloat32Array([0.0]), LoomData.DataType.Float)
	data.registerStream("shared", PackedFloat32Array([2.5]), LoomData.DataType.Float)
	if seeds != "none":
		data.registerStream(LoomData.AttrSeed, point_seeds, LoomData.DataType.Int)
	return data

func test_select_points_matches_on_both_backends() -> void:
	if not _native():
		return
	for count in [0, 1, 2, 15, 16, 17, 33, 500, 4097]:
		for seeds in ["tied", "own", "none"]:
			var data := _selectable(count, 300 + count, seeds)
			for weight_name in ["", "weight", "whole", "flag", "none", "shared", "v", "missing"]:
				for ratio in [0.0, 0.2, 0.5, 0.999, 1.0]:
					var settings := LoomSelectPointsNodeSettings.new()
					settings.weight_name = weight_name
					settings.ratio = ratio
					settings.random_seed = 5
					_expect_same(_both(SelectPointsNode, settings, [data]), "select %d points, seeds %s, weight '%s', ratio %s" % [count, seeds, weight_name, ratio])

func test_relax_matches_on_both_backends() -> void:
	if not _native():
		return
	for sizes in ["per_point", "shared", "none", "awkward"]:
		for count in [0, 1, 2, 60, 700]:
			var data := _boxes(count, 400 + count, 6.0, sizes)
			# Some points on top of each other, which draw a random direction.
			var positions := data.getVector3Container(LoomData.AttrPosition)
			for k in range(0, count - 3, 9):
				positions[k + 1] = positions[k]
				positions[k + 2] = positions[k] + Vector3(0.00005, 0, 0)
			data.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
			for tuning in [[10, 0.5, 0.0], [1, 1.0, 0.5], [3, 0.25, -0.2], [0, 0.5, 0.0], [4, 0.0, 1.0], [2, 7.5, 3.0]]:
				var settings := LoomRelaxNodeSettings.new()
				settings.num_iterations = tuning[0]
				settings.strength = tuning[1]
				settings.padding = tuning[2]
				settings.random_seed = 9
				_expect_same(_both(RelaxNode, settings, [data]), "relax %d points, sizes %s, %s" % [count, sizes, tuning])

func test_grid_fill_bounds_matches_on_both_backends() -> void:
	if not _native():
		return
	var inputs := []
	for count in [0, 1, 7, 150]:
		var boxes := _boxes(count, 500 + count, 12.0, "per_point", true)
		var extents := boxes.getVector3Container(LoomData.AttrSize)
		for k in extents.size():
			match k % 11:
				3: extents[k] = Vector3.ZERO
				5: extents[k] = Vector3(-4.0, 2.0, -0.3)
				7: extents[k] = Vector3(6.5, 0.0, 9.25)
		boxes.registerStream(LoomData.AttrSize, extents, LoomData.DataType.Vector)
		boxes.registerStream("one", PackedFloat32Array([4.5]), LoomData.DataType.Float)
		boxes.registerStream("label", PackedStringArray(["only"]), LoomData.DataType.String)
		inputs.append([boxes])
	inputs.append([_boxes(40, 77, 5.0, "shared")])
	inputs.append([_boxes(40, 78, 5.0, "none")])
	inputs.append([_attribute_data(25)])	# no position stream
	inputs.append([])
	for input in inputs:
		for cell_size in [Vector3.ONE, Vector3(0.5, 2.0, 0.75), Vector3(-1.5, 0.0, 3.0), Vector3(0.3, 0.3, 0.3)]:
			for flags in range(16):
				for budget in [100000, 37, 1]:
					if budget != 100000 and flags % 5 != 0:
						continue
					var settings := GridFillBoundsSettings.new()
					settings.cell_size = cell_size
					settings.bounds_center = Vector3(1.25, -3.0, 0.5)
					settings.bounds_size = Vector3(7.0, 2.0, 4.5)
					settings.fill_y_axis = flags & 1 != 0
					settings.world_anchored = flags & 2 != 0
					settings.copy_input_attributes = flags & 4 != 0
					settings.use_input_bounds = flags & 8 == 0
					settings.source_index_attribute = "from" if flags % 3 == 0 else ""
					settings.max_points = budget
					settings.random_seed = 3
					_expect_same(_both(GridFillBoundsNode, settings, input),
						"grid fill, %d boxes, cell %s, flags %d, budget %d" % [input[0].size() if input.size() > 0 else -1, cell_size, flags, budget])

func test_attribute_noise_matches_on_both_backends() -> void:
	if not _native():
		return
	var inputs := []
	for seeds in ["own", "none"]:
		var data := _selectable(900, 600, seeds)
		data.registerStream("f", _attribute_data(900).findStream("f").container, LoomData.DataType.Float)
		var loose := []	# a Float stream held in a plain Array
		for k in 900:
			loose.append([1.5, 2, 3.25][k % 3])
		data.registerStream("loose", loose, LoomData.DataType.Float)
		inputs.append(data)
	inputs.append(_attribute_data(300))	# neither seeds nor positions
	inputs.append(_selectable(0, 601, "own"))
	inputs.append(_selectable(1, 602, "own"))
	for data in inputs:
		for attribute in ["density", "f", "weight", "whole", "flag", "shared", "fresh", "position.y", "v", "s", "loose", " f ", ""]:
			for mode in LoomAttributeNoiseNodeSettings.eMode.values():
				for options in range(4):
					for limits in [[0.0, 1.0], [-2.5, 0.25], [3.0, -3.0], [0.5, 0.5]]:
						if limits != [0.0, 1.0] and options != 1:
							continue
						var settings := LoomAttributeNoiseNodeSettings.new()
						settings.target_attribute = attribute
						settings.mode = mode
						settings.noise_min = limits[0]
						settings.noise_max = limits[1]
						settings.invert_source = options & 1 != 0
						settings.clamp_result = options & 2 != 0
						settings.random_seed = 21
						_expect_same(_both(AttributeNoiseNode, settings, [data]),
							"attribute noise on '%s', %d points, mode %d, options %d, limits %s" % [attribute, data.size(), mode, options, limits])

## The kernels themselves must answer (and not quietly leave the work to the
## script loop) for the inputs the city graph gives them.
func test_city_kernels_answer() -> void:
	if not _native():
		return
	var data := _selectable(200, 700, "own")
	var seeds : PackedInt32Array = data.findStream(LoomData.AttrSeed).container
	var positions := data.getVector3Container(LoomData.AttrPosition)
	var extents := data.getVector3Container(LoomData.AttrSize)
	assert_int(ClassDB.class_call_static(&"LoomKernels", &"select_by_seed", seeds, null, 50, 5).size()).is_equal(50)
	assert_int(ClassDB.class_call_static(&"LoomKernels", &"select_by_seed", seeds, data.findStream("weight").container, 50, 5).size()).is_equal(50)
	assert_int(ClassDB.class_call_static(&"LoomKernels", &"relax_points", positions, extents, 0.0, 0.5, 2, 5).size()).is_equal(200)
	assert_int(ClassDB.class_call_static(&"LoomKernels", &"grid_fill_cells", positions, extents, Vector3.ONE, Vector3.ONE, false, false, 100000).size()).is_equal(2)
	assert_int(ClassDB.class_call_static(&"LoomKernels", &"attribute_noise", seeds, positions, 5, 200, 0.0, 1.0, null, 1.0, 0, false, true).size()).is_equal(200)

# --- Whole Data: filter and stream sharing ----------------------------------------

## Everything about the streams of `data`: keys and entries in order, the type
## of each part, and the raw container bytes.
func _strict_bytes(data : LoomData.Data) -> PackedByteArray:
	var parts := []
	for key in data.streams:
		var stream : Dictionary = data.streams[key]
		parts.append([typeof(key), String(key), stream.keys(), typeof(stream.name), String(stream.name),
			typeof(stream.data_type), int(stream.data_type), typeof(stream.container), var_to_bytes(stream.container)])
	return var_to_bytes([parts, data.last_added_stream_name, Array(data.tags), data.data_attrs, int(data.kind)])

## Data sets from plain to awkward. The awkward ones are built by writing the
## stream table directly, as some nodes do.
func _whole_data_cases() -> Dictionary:
	var cases := {}
	cases["empty"] = LoomData.Data.new()
	cases["plain"] = _attribute_data(40)
	cases["one point"] = _attribute_data(1)
	cases["boxes"] = _boxes(25, 801, 9.0, "per_point", true)
	var broadcast := _boxes(25, 802, 9.0, "shared", true)
	broadcast.registerStream("one", PackedFloat32Array([4.5]), LoomData.DataType.Float)
	cases["broadcast"] = broadcast
	var objects := _boxes(6, 803, 9.0, "per_point")
	var meshes := []
	var typed : Array[Resource] = []
	for k in 6:
		meshes.append(BoxMesh.new() if k % 2 == 0 else null)
		typed.append(SphereMesh.new())
	objects.registerStream("mesh", meshes, LoomData.DataType.Resource)
	objects.registerStream("typed", typed, LoomData.DataType.Resource)
	objects.tags.append("tagged")
	objects.registerStream("@data.theme", PackedStringArray(["stone"]), LoomData.DataType.String)
	cases["objects"] = objects
	var loose := _boxes(6, 804, 9.0, "per_point")
	loose.streams["held_in_array"] = { "container": [1.0, 2.0, 3.0, 4.0, 5.0, 6.0], "name": "held_in_array", "data_type": LoomData.DataType.Float }
	cases["float stream in an Array"] = loose
	var renamed := _boxes(6, 805, 9.0, "per_point")
	renamed.streams["key"] = { "container": PackedInt32Array([1, 2, 3, 4, 5, 6]), "name": "other", "data_type": LoomData.DataType.Int }
	cases["entry named differently"] = renamed
	var named := _boxes(6, 806, 9.0, "per_point")
	named.streams[&"as_string_name"] = { "container": PackedInt32Array([1, 2, 3, 4, 5, 6]), "name": &"as_string_name", "data_type": LoomData.DataType.Int }
	named.streams["extra"] = { "data_type": LoomData.DataType.Int, "name": "extra", "container": PackedInt32Array([6, 5, 4, 3, 2, 1]), "note": 1 }
	cases["odd entries"] = named
	var leading_one := LoomData.Data.new()
	leading_one.registerStream("first", PackedFloat32Array([1.0]), LoomData.DataType.Float)
	leading_one.streams["many"] = { "container": PackedFloat32Array([1.0, 2.0, 3.0]), "name": "many", "data_type": LoomData.DataType.Float }
	cases["single value first"] = leading_one
	return cases

func test_whole_data_filter_matches_on_both_backends() -> void:
	if not _native():
		return
	var cases := _whole_data_cases()
	for label in cases:
		var data : LoomData.Data = cases[label]
		var count : int = data.size()
		var picks := [PackedInt32Array()]
		if count > 0:
			var all := PackedInt32Array(range(count))
			var backwards := all.duplicate()
			backwards.reverse()
			picks.append_array([all, backwards, PackedInt32Array([0]), PackedInt32Array([count - 1, 0, 0, count - 1]),
				PackedInt32Array([-1, -count])])
		for indices in picks:
			LoomAccel.force_script = true
			var by_script := _strict_bytes(data.filter(indices))
			LoomAccel.force_script = false
			assert_bool(_strict_bytes(data.filter(indices)) == by_script) \
				.override_failure_message("filter of '%s' with %s differs" % [label, indices]).is_true()

func test_shared_streams_match_registering_them() -> void:
	if not _native():
		return
	var cases := _whole_data_cases()
	for label in cases:
		var data : LoomData.Data = cases[label]
		var registered := LoomData.Data.new()
		for key in data.streams:
			registered.registerStream(key, data.streams[key].container, data.streams[key].data_type)
		var expected := _strict_bytes(registered)
		for script_only in [true, false]:
			LoomAccel.force_script = script_only
			var shared := LoomData.Data.new()
			shared.shareStreamsOf(data)
			assert_bool(_strict_bytes(shared) == expected) \
				.override_failure_message("sharing the streams of '%s' (script only: %s) differs from registering them" % [label, script_only]).is_true()
			# The containers are shared, not copied.
			for key in data.streams:
				if shared.streams.has(key) and data.streams[key].container is PackedVector3Array and data.streams[key].container.size() > 0:
					assert_bool(is_same(shared.streams[key].container, data.streams[key].container)).is_true()
		LoomAccel.force_script = false
		# Onto a Data that already has streams the kernel is not used.
		var onto := LoomData.Data.new()
		onto.registerStream("already", PackedInt32Array([7]), LoomData.DataType.Int)
		var onto_registered := LoomData.Data.new()
		onto_registered.registerStream("already", PackedInt32Array([7]), LoomData.DataType.Int)
		if data.size() <= 1:
			onto.shareStreamsOf(data)
			for key in data.streams:
				onto_registered.registerStream(key, data.streams[key].container, data.streams[key].data_type)
			assert_bool(_strict_bytes(onto) == _strict_bytes(onto_registered)).is_true()

## The whole-Data kernels answer for plain data and leave the rest to the script.
func test_whole_data_kernels_answer_or_decline() -> void:
	if not _native():
		return
	var storage : Dictionary = LoomData.Data._PACKED_STORAGE
	var fixed : Dictionary = LoomData.CANONICAL_ATTRIBUTE_TYPES
	var arrays : PackedInt32Array = LoomData.Data._ARRAY_STORED_TYPES
	var cases := _whole_data_cases()
	var answers := {}
	for label in cases:
		var streams : Dictionary = cases[label].streams
		var size : int = cases[label].size()
		var filtered = ClassDB.class_call_static(&"LoomKernels", &"filter_streams", streams, PackedInt32Array([0] if size > 0 else []), storage, fixed)
		var shared = ClassDB.class_call_static(&"LoomKernels", &"share_streams", streams, storage, fixed, arrays)
		answers[label] = [filtered != null, shared != null]
	assert_dict(answers).is_equal({
		# "plain" and "boxes" carry a single-value stream, which filter copies whole.
		"empty": [true, true], "plain": [false, true], "one point": [true, true], "boxes": [false, true],
		"broadcast": [false, true], "objects": [false, true], "float stream in an Array": [false, false],
		"entry named differently": [true, true], "odd entries": [true, true], "single value first": [true, false],
	})
	var plain : Dictionary = cases["plain"].streams
	# An index outside the data, a selector name and a fixed type the stream does not have.
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"filter_streams", plain, PackedInt32Array([40]), storage, fixed)).is_null()
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"filter_streams", plain, PackedInt32Array([-41]), storage, fixed)).is_null()
	for bad_name in ["a.b", "@last", "$Seed", "Yaw", ""]:
		var odd := { bad_name: { "container": PackedInt32Array([1]), "name": bad_name, "data_type": LoomData.DataType.Int } }
		assert_object(ClassDB.class_call_static(&"LoomKernels", &"filter_streams", odd, PackedInt32Array([0]), storage, fixed)).is_null()
		assert_object(ClassDB.class_call_static(&"LoomKernels", &"share_streams", odd, storage, fixed, arrays)).is_null()
	var mistyped := { "density": { "container": PackedInt32Array([1]), "name": "density", "data_type": LoomData.DataType.Int } }
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"filter_streams", mistyped, PackedInt32Array([0]), storage, fixed)).is_null()
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"share_streams", mistyped, storage, fixed, arrays)).is_null()

# --- Merge and Substract ----------------------------------------------------------

const MergeNode = preload("res://addons/pcgodot/nodes/merge.gd")
const SubstractNode = preload("res://addons/pcgodot/nodes/substract.gd")
const GridNodeForBulks = preload("res://addons/pcgodot/nodes/grid.gd")

## Runs a Merge node fed `bulks` (one Data per bulk, by an upstream node) on
## both backends: [error text, strict bytes of the output, bulks read] each.
func _merge_both(bulks : Array) -> Array:
	var outcomes := []
	for script_only in [true, false]:
		LoomAccel.force_script = script_only
		var source = GridNodeForBulks.new()
		source.name = "source"
		for data in bulks:
			source.generated_bulks.append([data])
		source.num_generated_bulks = bulks.size()
		var node = MergeNode.new()
		node.name = "merge"
		node.settings = LoomMergeNodeSettings.new()
		node.deps.append({ "from_node": "source", "from_port": 0, "to_node": "merge", "to_port": 0 })
		var ctx = LoomData.EvaluationContext.new()
		ctx.gedit_nodes_by_name = { "source": source, "merge": node }
		node.preExecute(ctx)
		node.run(ctx)
		var outputs := []
		for bulk in node.generated_bulks:
			for data in bulk:
				outputs.append(_strict_bytes(data))
		outcomes.append([String(node.err), outputs, node.input_bulks.size(), node.inputs.size()])
	LoomAccel.force_script = false
	return outcomes

func test_merge_matches_on_both_backends() -> void:
	if not _native():
		return
	var cases := _whole_data_cases()
	var with_sizes := _boxes(9, 901, 4.0, "per_point")
	var without_sizes := _boxes(7, 902, 4.0, "none")
	var other_streams := _selectable(5, 903, "own")
	var no_rows := _boxes(0, 904, 4.0, "per_point")
	# The same name with another type: the first type wins, with a warning.
	var clashing := LoomData.Data.new()
	clashing.registerStream("weight", PackedInt32Array([1, 2, 3]), LoomData.DataType.Int)
	var runs := {
		"nothing": [],
		"one set": [with_sizes],
		"same streams": [with_sizes, with_sizes, _boxes(30, 905, 4.0, "per_point")],
		"a set lacks a stream": [with_sizes, without_sizes, with_sizes],
		"a stream appears later": [without_sizes, with_sizes, other_streams],
		"empty sets between": [LoomData.Data.new(), with_sizes, no_rows, LoomData.Data.new(), without_sizes],
		"only empty": [LoomData.Data.new(), no_rows],
		"every type": [cases["one point"], cases["one point"]],
		"single-value streams": [cases["plain"], cases["boxes"], cases["plain"]],
		"objects and tags": [cases["objects"], cases["objects"], with_sizes],
		"odd entries": [cases["odd entries"], cases["entry named differently"], cases["odd entries"]],
		"two types for a name": [other_streams, clashing],
	}
	for label in runs:
		var outcomes := _merge_both(runs[label])
		assert_bool(outcomes[0] == outcomes[1]).override_failure_message("merge of '%s' differs: '%s' vs '%s'" % [label, outcomes[0][0], outcomes[1][0]]).is_true()
		assert_int(outcomes[1][1].size()).is_equal(1)
	# The kernel itself answers for plain sets and leaves the rest to the node.
	var storage : Dictionary = LoomData.Data._PACKED_STORAGE
	var fixed : Dictionary = LoomData.CANONICAL_ATTRIBUTE_TYPES
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"merge_streams", [with_sizes.streams, without_sizes.streams], storage, fixed)).is_not_null()
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"merge_streams", [other_streams.streams, clashing.streams], storage, fixed)).is_null()
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"merge_streams", [cases["objects"].streams], storage, fixed)).is_null()
	assert_object(ClassDB.class_call_static(&"LoomKernels", &"merge_streams", [cases["boxes"].streams], storage, fixed)).is_null()

func test_substract_matches_on_both_backends() -> void:
	if not _native():
		return
	var sets := {
		"few": _boxes(12, 911, 3.0, "per_point", true),
		"awkward": _boxes(40, 912, 4.0, "awkward"),
		"many": _boxes(900, 913, 30.0, "per_point"),
		"crowded": _boxes(300, 914, 2.0, "per_point"),
		"one size": _boxes(50, 915, 5.0, "shared"),
		"no sizes": _boxes(50, 916, 5.0, "none"),
		"none": _boxes(0, 917, 5.0, "per_point"),
		"no positions": _attribute_data(20),
	}
	for a in sets:
		for b in sets:
			for operation in LoomSubtractSettings.eOperation.values():
				var settings := LoomSubtractSettings.new()
				settings.operation = operation
				_expect_same(_both(SubstractNode, settings, [sets[a], sets[b]]), "substract %s - %s, operation %d" % [a, b, operation])
	# Small and large inputs take different routes in the kernel; both must
	# agree with the box index.
	for pair in [["few", "awkward"], ["many", "crowded"], ["awkward", "many"], ["one size", "few"]]:
		var first : LoomData.Data = sets[pair[0]]
		var second : LoomData.Data = sets[pair[1]]
		for keep in [false, true]:
			var index = LoomAccel.box_index()
			index.insert(first.getVector3Container(LoomData.AttrPosition), first.getVector3Container(LoomData.AttrSize))
			var expected : PackedInt32Array = index.query(second.getVector3Container(LoomData.AttrPosition), second.getVector3Container(LoomData.AttrSize), keep)
			var rows : PackedInt32Array = ClassDB.class_call_static(&"LoomKernels", &"rows_touched",
				first.getVector3Container(LoomData.AttrPosition), first.getVector3Container(LoomData.AttrSize),
				second.getVector3Container(LoomData.AttrPosition), second.getVector3Container(LoomData.AttrSize), keep)
			assert_bool(rows == expected).override_failure_message("rows touched, %s against %s, keep %s" % [pair[0], pair[1], keep]).is_true()

# --- Surface sampling over a heightfield ------------------------------------------------

func _height_grid(side : int, grid_seed : int, cell : float, xform : Transform3D, holes : bool = false, tolerance : float = -1.0) -> LoomHeightfieldSurface:
	var noise := FastNoiseLite.new()
	noise.seed = grid_seed
	noise.frequency = 0.07
	var heights := PackedFloat32Array()
	heights.resize(side * side)
	for j in side:
		for i in side:
			heights[j * side + i] = noise.get_noise_2d(i, j) * 9.0 + (0.0 if (i + j) % 7 else 0.33)
	if holes:
		for k in 12:
			heights[(k * 37 + 5) % heights.size()] = NAN
	var origin := Vector3(-(side - 1) * 0.5 * cell, 1.25, -(side - 1) * 0.5 * cell)
	return LoomHeightfieldSurface.new(heights, side, side, cell, origin, xform, tolerance)

func _box(center : Vector3, size : Vector3, steepness : float = 1.0, turn : float = 0.0) -> LoomBoxVolume:
	return LoomBoxVolume.new(Transform3D(Basis(Vector3.UP, turn), center), size * 0.5, steepness)

func _inside(surface : LoomSpatial, volume : LoomSpatial) -> LoomSpatial:
	return LoomCompositeShape.new(LoomSpatial.Op.Intersection, surface, volume, LoomSpatial.DENSITY_BINARY)

func _surface_sampling_cases() -> Array:
	var plain := Transform3D.IDENTITY
	var moved := Transform3D(Basis(Vector3.UP, 0.7).scaled(Vector3(1.3, 0.8, 1.1)), Vector3(31.7, -4.2, -12.9))
	var tilted := Transform3D(Basis(Vector3(1, 0, 0.3).normalized(), 0.35), Vector3(3.0, 2.0, 1.0))
	var dense := { "points_per_square_meter": 6.0, "point_extents": Vector3(0.3, 0.3, 0.3), "seed": 71 }
	var sparse := { "points_per_square_meter": 0.045, "point_extents": Vector3(1.2, 1.2, 1.2), "seed": 11, "looseness": 0.6 }
	var grid := _height_grid(65, 3, 1.0, plain)
	var cases := [
		["heightfield alone", grid, { "points_per_square_meter": 0.9, "seed": 5 }],
		["cell box, dense", _inside(grid, _box(Vector3(8.0, 0.0, -8.0), Vector3(16.0, 400.0, 16.0))), dense],
		["cell box at the edge of the grid", _inside(grid, _box(Vector3(24.0, 0.0, 24.0), Vector3(16.0, 400.0, 16.0))), dense],
		["cell box beyond the grid", _inside(grid, _box(Vector3(120.0, 0.0, 24.0), Vector3(16.0, 400.0, 16.0))), dense],
		["cell box, sparse", _inside(grid, _box(Vector3(0.0, 0.0, 0.0), Vector3(64.0, 400.0, 64.0))), sparse],
		["box that misses the heights", _inside(grid, _box(Vector3(0.0, 300.0, 0.0), Vector3(30.0, 4.0, 30.0))), dense],
		["thin box through the heights", _inside(grid, _box(Vector3(0.0, 1.5, 0.0), Vector3(40.0, 3.0, 40.0))), { "points_per_square_meter": 2.0, "seed": 9 }],
		["turned box", _inside(grid, _box(Vector3(4.0, 0.0, 2.0), Vector3(22.0, 400.0, 9.0), 1.0, 0.6)), dense],
		["soft box", _inside(grid, _box(Vector3(4.0, 0.0, 2.0), Vector3(22.0, 400.0, 9.0), 0.4)), dense],
		["flat box", _inside(grid, _box(Vector3(4.0, 0.0, 2.0), Vector3(22.0, 0.0, 9.0))), dense],
		["zero density kept", _inside(grid, _box(Vector3(4.0, 300.0, 2.0), Vector3(22.0, 4.0, 9.0))), { "points_per_square_meter": 1.5, "seed": 2, "keep_zero_density": true }],
		["density not applied", _inside(grid, _box(Vector3(4.0, 300.0, 2.0), Vector3(22.0, 4.0, 9.0))), { "points_per_square_meter": 1.5, "seed": 2, "keep_zero_density": true, "apply_density": false }],
		["aligned to the normal", _inside(grid, _box(Vector3(-9.0, 0.0, 5.0), Vector3(12.0, 400.0, 12.0))), { "points_per_square_meter": 3.0, "seed": 4, "align_to_normal": true, "point_steepness": 0.8, "point_size": Vector3(2, 3, 4) }],
		["regular grid", grid, { "points_per_square_meter": 0.5, "seed": 5, "looseness": 0.0 }],
		["extra bounds", grid, { "points_per_square_meter": 1.1, "seed": 8, "bounds": AABB(Vector3(-10.5, -50, -3.25), Vector3(17.75, 100, 12.5)) }],
		["holes", _inside(_height_grid(40, 9, 1.0, plain, true), _box(Vector3(2.0, 0.0, 2.0), Vector3(30.0, 400.0, 30.0))), dense],
		["coarse cells", _inside(_height_grid(20, 6, 3.5, plain), _box(Vector3(2.0, 0.0, 2.0), Vector3(40.0, 400.0, 40.0))), dense],
		["moved, turned and scaled", _inside(_height_grid(50, 4, 1.0, moved), _box(Vector3(30.0, 0.0, -12.0), Vector3(28.0, 400.0, 28.0))), dense],
		["tilted", _inside(_height_grid(50, 4, 1.0, tilted), _box(Vector3(3.0, 0.0, 1.0), Vector3(28.0, 400.0, 28.0))), dense],
		["vertical tolerance", _inside(_height_grid(50, 4, 1.0, tilted, false, 0.5), _box(Vector3(3.0, 0.0, 1.0), Vector3(28.0, 400.0, 28.0))), dense],
		["two samples wide", _inside(_height_grid(2, 4, 8.0, plain), _box(Vector3(0.0, 0.0, 0.0), Vector3(28.0, 400.0, 28.0))), dense],
	]
	return cases

func test_surface_sampling_matches_on_both_backends() -> void:
	if not LoomAccel.has_kernels():
		return
	var points := 0
	for case in _surface_sampling_cases():
		LoomAccel.force_script = true
		var script_errors := []
		var scripted := LoomSpatial.sample_surface(case[1], case[2], script_errors)
		LoomAccel.force_script = false
		var native_errors := []
		var native := LoomSpatial.sample_surface(case[1], case[2], native_errors)
		assert_bool(_strict_bytes(native) == _strict_bytes(scripted)).override_failure_message("surface sampling, %s: %d points against %d" % [case[0], native.size(), scripted.size()]).is_true()
		assert_bool(native_errors == script_errors).override_failure_message("surface sampling, %s: errors differ" % case[0]).is_true()
		points += scripted.size()
	assert_int(points).override_failure_message("the surface sampling cases gave few points").is_greater(5000)

func test_surface_sampling_kernel_answers_or_declines() -> void:
	if not LoomAccel.has_kernels():
		return
	var grid := _height_grid(33, 3, 1.0, Transform3D.IDENTITY)
	var cell := _box(Vector3(0.0, 0.0, 0.0), Vector3(16.0, 400.0, 16.0))
	var bounds := AABB(Vector3(-8, -50, -8), Vector3(16, 100, 16))
	var ask := func(shape : LoomSpatial):
		return LoomSpatial._sample_grid_natively(shape, bounds, -8, 8, -8, 8, 1.0, 0.2, 0.2, 5, false, true)
	var answered = ask.call(_inside(grid, cell))
	assert_bool(answered is Array and answered.size() == 3 and answered[0].size() > 100).override_failure_message("a heightfield in a cell box is sampled natively").is_true()
	assert_bool(ask.call(grid) is Array).override_failure_message("a heightfield alone is sampled natively").is_true()
	var declined := {
		"a box in a heightfield": _inside(cell, grid),
		"a difference": LoomCompositeShape.new(LoomSpatial.Op.Difference, grid, cell, LoomSpatial.DENSITY_BINARY),
		"another density function": LoomCompositeShape.new(LoomSpatial.Op.Intersection, grid, cell, LoomSpatial.DENSITY_MINIMUM),
		"a heightfield in a sphere": _inside(grid, LoomSphereVolume.new()),
		"a box alone": cell,
	}
	for label in declined:
		assert_bool(ask.call(declined[label]) == null).override_failure_message("%s goes to the script" % label).is_true()

# --- Normal To Density and Cull Points Outside Bounds -----------------------------------

const NormalToDensityNode = preload("res://addons/pcgodot/nodes/normal_to_density.gd")
const CullOutsideNode = preload("res://addons/pcgodot/nodes/cull_points_outside_bounds.gd")

func _sloped_points(count : int, points_seed : int, normals_mode : String, density_mode : String) -> LoomData.Data:
	var rng := RandomNumberGenerator.new()
	rng.seed = points_seed
	var data := LoomData.Data.new()
	data.addCommonStreams(count)
	var positions := data.getVector3Container(LoomData.AttrPosition)
	var normals := PackedVector3Array()
	var densities := PackedFloat32Array()
	for i in count:
		positions[i] = Vector3(rng.randf_range(-40, 40), rng.randf_range(-5, 5), rng.randf_range(-40, 40))
		var normal := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.2, 1), rng.randf_range(-1, 1))
		normals.append(normal if i % 9 else normal * rng.randf_range(0.0, 30.0))
		densities.append(SPECIALS[i % SPECIALS.size()] if i % 4 == 0 else rng.randf_range(-0.2, 1.4))
	normals[0] = Vector3.ZERO
	normals[1] = Vector3(NAN, 1, 0)
	normals[2] = Vector3.UP
	normals[3] = Vector3.DOWN
	normals[4] = Vector3(INF, 1, 0)
	normals[5] = Vector3(1e30, 1, 0)
	normals[6] = Vector3(1e-22, 1e-22, 0)
	normals[7] = Vector3(1e19, -1e19, 3)
	match normals_mode:
		"shared":
			data.registerStream(LoomData.AttrNormal, PackedVector3Array([Vector3(0.3, 0.9, -0.2)]), LoomData.DataType.Vector)
		"per_point":
			data.registerStream(LoomData.AttrNormal, normals, LoomData.DataType.Vector)
	match density_mode:
		"shared":
			data.registerStream(LoomData.AttrDensity, PackedFloat32Array([0.6]), LoomData.DataType.Float)
		"per_point":
			data.registerStream(LoomData.AttrDensity, densities, LoomData.DataType.Float)
		"none":
			data.streams.erase(LoomData.AttrDensity)
	return data

func _run_plain(node, data : LoomData.Data, settings, script_only : bool, bounds = null) -> Array:
	LoomAccel.force_script = script_only
	node.name = "parity_node"
	node.settings = settings
	node.inputs = [data]
	var ctx = LoomData.EvaluationContext.new()
	if bounds != null:
		ctx.bounds = bounds
		ctx.has_bounds = true
	node.preExecute(ctx)
	node.execute(ctx)
	LoomAccel.force_script = false
	var out := []
	for bulk in node.generated_bulks:
		for entry in bulk:
			out.append(_strict_bytes(entry))
	return [String(node.err), out]

func test_normal_to_density_matches_on_both_backends() -> void:
	if not LoomAccel.has_kernels():
		return
	var modes := LoomNormalToDensityNodeSettings.eDensityMode
	var checked := 0
	for normals_mode in ["per_point", "shared"]:
		for density_mode in ["per_point", "shared", "none"]:
			var data := _sloped_points(700, 41, normals_mode, density_mode)
			for mode in [modes.Set, modes.Minimum, modes.Maximum, modes.Add, modes.Multiply]:
				for tuning in [[Vector3.UP, 0.0, 1.0], [Vector3.UP, 0.0, 7.0], [Vector3(0.3, 0.8, -0.4), 0.15, 2.5], [Vector3.ZERO, -0.3, 0.5], [Vector3.DOWN, 0.6, 0.0], [Vector3.UP, 0.0, -1.5]]:
					var settings := LoomNormalToDensityNodeSettings.new()
					settings.density_mode = mode
					settings.normal_to_compare = tuning[0]
					settings.offset = tuning[1]
					settings.strength = tuning[2]
					var scripted := _run_plain(NormalToDensityNode.new(), data, settings, true)
					var native := _run_plain(NormalToDensityNode.new(), data, settings, false)
					assert_bool(native == scripted).override_failure_message("normal to density, normals %s, density %s, mode %d, %s" % [normals_mode, density_mode, mode, tuning]).is_true()
					assert_int(scripted[1].size()).is_equal(1)
					checked += 1
	assert_int(checked).is_equal(180)
	var answer : PackedFloat32Array = ClassDB.class_call_static(&"LoomKernels", &"normal_to_density", PackedVector3Array([Vector3.UP, Vector3.RIGHT]), PackedFloat32Array(), 2, Vector3.UP, 0.0, 1.0, 0)
	assert_bool(answer == PackedFloat32Array([1.0, 0.0])).is_true()
	var declined : PackedFloat32Array = ClassDB.class_call_static(&"LoomKernels", &"normal_to_density", PackedVector3Array([Vector3.UP, Vector3.RIGHT]), PackedFloat32Array(), 3, Vector3.UP, 0.0, 1.0, 0)
	assert_int(declined.size()).override_failure_message("normals of another length go to the script").is_equal(0)

func test_cull_outside_bounds_matches_on_both_backends() -> void:
	if not LoomAccel.has_kernels():
		return
	var bounds := AABB(Vector3(-16, -8, 0), Vector3(16, 16, 16))
	var data := _sloped_points(900, 77, "per_point", "per_point")
	var positions := data.getVector3Container(LoomData.AttrPosition)
	# On the faces and corners of the box, where ownership is decided.
	var edges := [Vector3(-16, 0, 0), Vector3(0, 0, 0), Vector3(0, 0, 16), Vector3(-16, -8, 16), Vector3(-16, 8, 0), Vector3(-8, 8.0001, 4),
		Vector3(-8, -8, 4), Vector3(-16.000002, 0, 4), Vector3(-0.000001, 0, 15.999999), Vector3(NAN, 0, 4), Vector3(-4, INF, 4)]
	for i in edges.size():
		positions[i] = edges[i]
	data.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
	var kept := 0
	for margin in [0.0, 2.5, -3.0]:
		var settings = CullOutsideNode.new().meta_node["settings"].new()
		settings.margin = margin
		var scripted := _run_plain(CullOutsideNode.new(), data, settings, true, bounds)
		var native := _run_plain(CullOutsideNode.new(), data, settings, false, bounds)
		assert_bool(native == scripted).override_failure_message("cull outside bounds, margin %s" % margin).is_true()
		kept += scripted[1][0].size()
	var grown := LoomWorldGrid.grow(bounds, 0.0)
	var rows : PackedInt32Array = ClassDB.class_call_static(&"LoomKernels", &"rows_owned", positions, grown.position, grown.end)
	assert_bool(rows.size() > 20 and rows.size() < 880).override_failure_message("the box keeps %d of 900 points" % rows.size()).is_true()
	assert_bool(rows.has(0) and rows.has(1) == false and rows.has(4)).override_failure_message("ownership at the faces: %s" % [rows.slice(0, 8)]).is_true()

# --- Spawn Meshes: entry picks and batches ----------------------------------------------

const SpawnSupport = preload("res://tests/spawn/spawn_test_support.gd")
const SpawnMeshesNode = preload("res://addons/pcgodot/nodes/spawn_meshes.gd")
const SpawnMeshesSettings = preload("res://addons/pcgodot/nodes/spawn_meshes_settings.gd")

func _spawn_entry(mesh : Mesh, weight : float, distance : float = 0.0) -> LoomMeshSpawnEntry:
	var entry := LoomMeshSpawnEntry.new()
	entry.mesh = mesh
	entry.weight = weight
	entry.visibility_range_end = distance
	return entry

func test_weighted_entry_picks_match_on_both_backends() -> void:
	if not LoomAccel.has_kernels():
		return
	var meshes := [BoxMesh.new(), SphereMesh.new(), CylinderMesh.new()]
	var entry_lists := {
		"three weights": [_spawn_entry(meshes[0], 3.0), _spawn_entry(meshes[1], 1.0), _spawn_entry(meshes[2], 0.25)],
		"a zero and a gap": [_spawn_entry(meshes[0], 0.0), null, _spawn_entry(meshes[1], 2.0), _spawn_entry(meshes[2], 0.0)],
		"no weight at all": [_spawn_entry(meshes[0], 0.0), _spawn_entry(meshes[1], -4.0)],
		"one": [_spawn_entry(meshes[0], 0.1)],
		"awkward weights": [_spawn_entry(meshes[0], 0.1), _spawn_entry(meshes[1], 0.2), _spawn_entry(meshes[2], 1e-9), _spawn_entry(meshes[0], 0.7)],
	}
	var datas := {}
	datas["seeds and positions"] = _boxes(600, 901, 30.0, "per_point", true)
	var no_seed := _boxes(600, 902, 30.0, "per_point")
	no_seed.streams.erase(LoomData.AttrSeed)
	datas["positions only"] = no_seed
	var shared_seed := _boxes(300, 903, 30.0, "per_point")
	shared_seed.registerStream(LoomData.AttrSeed, PackedInt32Array([424242]), LoomData.DataType.Int)
	datas["one seed for all"] = shared_seed
	var bare := LoomData.Data.new()
	bare.registerStream("tag", PackedInt32Array(range(250)), LoomData.DataType.Int)
	datas["neither seeds nor positions"] = bare
	var odd_seeds := _boxes(200, 904, 30.0, "per_point")
	odd_seeds.streams[LoomData.AttrSeed] = { "name": LoomData.AttrSeed, "data_type": LoomData.DataType.Int, "container": PackedInt32Array([1, 2, 3]) }
	datas["a seed stream of another length"] = odd_seeds
	datas["empty"] = LoomData.Data.new()
	var node = auto_free(SpawnMeshesNode.new())
	for data_label in datas:
		for list_label in entry_lists:
			for node_seed in [0, 777, -5, 1 << 40]:
				var data : LoomData.Data = datas[data_label]
				LoomAccel.force_script = true
				var scripted = LoomSpawnUtil.select_entries(node, data, entry_lists[list_label], LoomSpawnUtil.eEntrySelection.Weighted, "", node_seed)
				LoomAccel.force_script = false
				var native = LoomSpawnUtil.select_entries(node, data, entry_lists[list_label], LoomSpawnUtil.eEntrySelection.Weighted, "", node_seed)
				assert_bool(var_to_bytes(native) == var_to_bytes(scripted)).override_failure_message("weighted picks, %s, %s, seed %d" % [data_label, list_label, node_seed]).is_true()

func test_rows_are_grouped_as_the_spawner_batches_them() -> void:
	if not LoomAccel.has_kernels():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 31
	for round in 60:
		var pick_count := rng.randi_range(0, 7)
		var group_of_pick := PackedInt32Array()
		for k in pick_count:
			group_of_pick.append(rng.randi_range(-1, 3))
		var picks := PackedInt32Array()
		for k in rng.randi_range(0, 300):
			picks.append(rng.randi_range(-2, pick_count + 1))
		var order := PackedInt32Array()
		var members := {}
		for row in picks.size():
			var pick := picks[row]
			if pick < 0 or pick >= pick_count or group_of_pick[pick] < 0:
				continue
			var group := group_of_pick[pick]
			if not members.has(group):
				members[group] = PackedInt32Array()
				order.append(group)
			members[group].append(row)
		var grouped : Array = ClassDB.class_call_static(&"LoomKernels", &"group_rows", picks, group_of_pick)
		assert_bool(grouped[0] == order).override_failure_message("group order, round %d" % round).is_true()
		for group in order:
			assert_bool(grouped[1][group] == members[group]).override_failure_message("group members, round %d" % round).is_true()

func test_spawn_meshes_batches_match_on_both_backends() -> void:
	if not LoomAccel.has_kernels():
		return
	var meshes := [BoxMesh.new(), SphereMesh.new(), CylinderMesh.new()]
	# Entries 0 and 3 share every setting, so they share a batch; entry 2 has no mesh.
	var entries := [_spawn_entry(meshes[0], 1.0), _spawn_entry(meshes[1], 2.0, 40.0), _spawn_entry(null, 1.0), _spawn_entry(meshes[0], 1.0), _spawn_entry(meshes[2], 0.5)]
	var seen := []
	for script_only in [true, false]:
		var graph_owner : LoomGraphNode3D = auto_free(LoomGraphNode3D.new())
		add_child(graph_owner)
		var settings = SpawnMeshesSettings.new()
		var typed : Array[LoomMeshSpawnEntry] = []
		for entry in entries:
			typed.append(entry)
		settings.mesh_entries = typed
		var node = auto_free(SpawnMeshesNode.new())
		node.name = "spawner"
		node.settings = settings
		LoomAccel.force_script = script_only
		SpawnSupport.run(node, _boxes(500, 905, 30.0, "per_point", true), graph_owner)
		LoomAccel.force_script = false
		assert_str(node.err).is_empty()
		var batches := []
		for instance in SpawnSupport.spawned(graph_owner, MultiMeshInstance3D):
			batches.append([meshes.find(instance.multimesh.mesh), instance.multimesh.instance_count, instance.visibility_range_end, instance.get_index()])
		seen.append(batches)
	assert_int(seen[0].size()).is_equal(3)
	assert_array(seen[1]).is_equal(seen[0])

## The buffer the library hands a MultiMesh holds, point by point, the
## transforms of the script's TransformsStream.atIndex(), with Euler angles
## and with quaternions.
func test_multimesh_buffer_matches_the_point_transforms() -> void:
	if not LoomAccel.has_kernels():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 77123
	var positions := PackedVector3Array()
	var eulers := PackedVector3Array()
	var sizes := PackedVector3Array()
	var quats := PackedVector4Array()
	for i in range(500):
		positions.append(Vector3(rng.randf_range(-500, 500), rng.randf_range(-50, 50), rng.randf_range(-500, 500)))
		eulers.append(Vector3(rng.randf_range(-180, 180), rng.randf_range(-180, 180), rng.randf_range(-180, 180)))
		sizes.append(Vector3(rng.randf_range(0.1, 4), rng.randf_range(0.1, 4), rng.randf_range(-2, 4)))
		var q := Quaternion.from_euler(Vector3(rng.randf_range(-3, 3), rng.randf_range(-3, 3), rng.randf_range(-3, 3)))
		quats.append(Vector4(q.x, q.y, q.z, q.w))
	var picks := PackedInt32Array()
	for i in range(300):
		picks.append(rng.randi_range(0, 499))
	for with_quats in [false, true]:
		var buffer = ClassDB.class_call_static(&"LoomKernels", &"multimesh_transforms", positions, eulers, sizes, quats if with_quats else PackedVector4Array(), picks)
		LoomAccel.force_script = true
		var data := LoomData.Data.new()
		data.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
		data.registerStream(LoomData.AttrSize, sizes, LoomData.DataType.Vector)
		if with_quats:
			data.registerStream(LoomData.AttrRotationQuat, quats, LoomData.DataType.Quaternion)
		else:
			data.registerStream(LoomData.AttrRotation, eulers, LoomData.DataType.Vector)
		var placed : Array[Transform3D] = data.getTransformsStream().transformsAt(picks)
		LoomAccel.force_script = false
		var expected := PackedFloat32Array()
		for t in placed:
			for axis in 3:
				var row := Vector3(t.basis.x[axis], t.basis.y[axis], t.basis.z[axis])
				expected.append_array([row.x, row.y, row.z, t.origin[axis]])
		assert_int(buffer.size()).is_equal(picks.size() * 12)
		assert_bool(buffer.to_byte_array() == expected.to_byte_array()).override_failure_message("quaternions %s: the buffers differ" % with_quats).is_true()
	assert_that(ClassDB.class_call_static(&"LoomKernels", &"multimesh_transforms", positions, eulers, sizes, PackedVector4Array(), PackedInt32Array([500]))).is_null()
