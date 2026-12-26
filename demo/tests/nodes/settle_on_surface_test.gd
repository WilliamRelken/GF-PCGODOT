# settle_on_surface_test.gd
class_name SettleOnSurfaceTest extends GdUnitTestSuite

const SettleNode = preload("res://addons/pcgodot/nodes/settle_on_surface.gd")
const SettleSettings = preload("res://addons/pcgodot/nodes/settle_on_surface_settings.gd")

## A 21 x 21 m ground from (0,0) to (20,20) whose height is `rise` times x.
func _ramp(rise : float) -> LoomData.Data:
	var heights := PackedFloat32Array()
	for z in range(21):
		for x in range(21):
			heights.append(rise * x)
	var data := LoomData.Data.new()
	data.shape = LoomHeightfieldSurface.new(heights, 21, 21, 1.0)
	return data

func _points(positions : PackedVector3Array, rotations : PackedVector3Array = PackedVector3Array(), sizes : PackedVector3Array = PackedVector3Array()) -> LoomData.Data:
	var data := LoomData.Data.new()
	data.registerStream(LoomData.AttrPosition, positions, LoomData.DataType.Vector)
	if rotations.size() > 0:
		data.registerStream(LoomData.AttrRotation, rotations, LoomData.DataType.Vector)
	if sizes.size() > 0:
		data.registerStream(LoomData.AttrSize, sizes, LoomData.DataType.Vector)
	return data

func _run(points, surface, footprint : Vector2, follow : float, sink : float = 0.0, discard : bool = false):
	var node = SettleNode.new()
	node.name = "settle"
	var settings = SettleSettings.new()
	settings.footprint = footprint
	settings.follow_slope = follow
	settings.sink = sink
	settings.discard_misses = discard
	node.settings = settings
	node.inputs = [points, surface]
	var ctx := LoomData.EvaluationContext.new()
	node.preExecute(ctx)
	node.execute(ctx)
	return node

func _out(node) -> LoomData.Data:
	return node.generated_bulks[0][0] if not node.generated_bulks.is_empty() and not node.generated_bulks[0].is_empty() else null

func test_upright_point_drops_to_the_low_side_of_its_footprint() -> void:
	# On a 0.5 slope a 1 m wide foot standing at x = 10 has its low side at x = 9.
	var out := _out(_run(_points(PackedVector3Array([Vector3(10, 30, 10)])), _ramp(0.5), Vector2(1.0, 1.0), 0.0))
	assert_float(out.getVector3Container(LoomData.AttrPosition)[0].y).is_equal_approx(4.5, 0.001)
	assert_vector(out.getVector3Container(LoomData.AttrRotation)[0]).is_equal_approx(Vector3.ZERO, Vector3.ONE * 0.001)

func test_following_point_lies_on_the_slope() -> void:
	var out := _out(_run(_points(PackedVector3Array([Vector3(10, 0, 10)])), _ramp(0.5), Vector2(2.0, 0.5), 1.0))
	assert_float(out.getVector3Container(LoomData.AttrPosition)[0].y).is_equal_approx(5.0, 0.001)
	var up := LoomData.eulerToBasis(out.getVector3Container(LoomData.AttrRotation)[0]).y
	assert_vector(up).is_equal_approx(Vector3(-0.5, 1.0, 0.0).normalized(), Vector3.ONE * 0.001)

func test_heading_is_kept_and_scale_stretches_the_footprint() -> void:
	# Turned a quarter, the long side of the foot runs across the slope: no drop
	# from it, only from the short side (0.25 x scale 2 = 0.5 m down the slope).
	var points := _points(PackedVector3Array([Vector3(10, 0, 10)]), PackedVector3Array([Vector3(0, 90, 0)]), PackedVector3Array([Vector3.ONE * 2.0]))
	var out := _out(_run(points, _ramp(0.5), Vector2(3.0, 0.25), 0.0))
	assert_float(out.getVector3Container(LoomData.AttrPosition)[0].y).is_equal_approx(4.75, 0.001)
	assert_vector(out.getVector3Container(LoomData.AttrRotation)[0]).is_equal_approx(Vector3(0, 90, 0), Vector3.ONE * 0.001)

func test_sink_lowers_by_the_scaled_amount_and_keeps_x_and_z() -> void:
	var points := _points(PackedVector3Array([Vector3(10, 0, 10)]), PackedVector3Array(), PackedVector3Array([Vector3.ONE * 2.0]))
	var out := _out(_run(points, _ramp(0.0), Vector2(1.0, 1.0), 1.0, 0.25))
	assert_float(out.getVector3Container(LoomData.AttrPosition)[0].y).is_equal_approx(-0.5, 0.001)
	var on_slope := _out(_run(points, _ramp(0.5), Vector2(1.0, 1.0), 1.0, 0.25)).getVector3Container(LoomData.AttrPosition)[0]
	assert_vector(on_slope).is_equal_approx(Vector3(10, 4.5, 10), Vector3.ONE * 0.001)

func test_no_end_of_the_footprint_is_left_in_the_air() -> void:
	# A dip: the ground is lower in the middle than at the ends of the foot.
	var heights := PackedFloat32Array()
	for z in range(21):
		for x in range(21):
			heights.append(absf(x - 10.0) * 0.3)
	var ground := LoomData.Data.new()
	ground.shape = LoomHeightfieldSurface.new(heights, 21, 21, 1.0)
	var out := _out(_run(_points(PackedVector3Array([Vector3(11, 9, 10)])), ground, Vector2(2.0, 0.5), 1.0))
	var p := out.getVector3Container(LoomData.AttrPosition)[0]
	var basis := LoomData.eulerToBasis(out.getVector3Container(LoomData.AttrRotation)[0])
	for end in [Vector3(-2, 0, 0), Vector3(2, 0, 0), Vector3.ZERO]:
		# The underside over this place on the ground, against the ground there.
		var flat := Vector3(p.x + end.x, 0.0, p.z)
		var under : float = p.y - (basis.y.x * (flat.x - p.x)) / basis.y.y
		assert_float(under).is_less_equal(absf(flat.x - 10.0) * 0.3 + 0.001)

func test_misses_pass_or_are_dropped() -> void:
	var points := _points(PackedVector3Array([Vector3(10, 3, 10), Vector3(500, 3, 500)]))
	var kept := _out(_run(points, _ramp(0.0), Vector2(1, 1), 1.0))
	assert_int(kept.size()).is_equal(2)
	assert_float(kept.getVector3Container(LoomData.AttrPosition)[1].y).is_equal_approx(3.0, 0.001)
	assert_int(_out(_run(points, _ramp(0.0), Vector2(1, 1), 1.0, 0.0, true)).size()).is_equal(1)

func test_needs_surface_data() -> void:
	var node = _run(_points(PackedVector3Array([Vector3.ZERO])), _points(PackedVector3Array([Vector3.ZERO])), Vector2(1, 1), 1.0)
	assert_object(_out(node)).is_null()

## The library and the script give the same bytes, over rough ground, with
## turned, tilted and scaled points, points off the edge, and every setting.
func test_library_and_script_agree_exactly() -> void:
	if not LoomAccel.has_kernels():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261
	var heights := PackedFloat32Array()
	for z in range(33):
		for x in range(33):
			heights.append(sin(x * 0.7) * 2.0 + cos(z * 0.45) * 3.0 + rng.randf_range(-0.4, 0.4))
	for surface_transform in [Transform3D.IDENTITY, Transform3D(Basis(Vector3.UP, 0.6), Vector3(3.5, -2.0, 7.25))]:
		var surface := LoomData.Data.new()
		surface.shape = LoomHeightfieldSurface.new(heights, 33, 33, 1.5, Vector3(-4.0, 1.0, -6.0), surface_transform)
		var positions := PackedVector3Array()
		var rotations := PackedVector3Array()
		var sizes := PackedVector3Array()
		for i in range(600):
			positions.append(Vector3(rng.randf_range(-12.0, 52.0), rng.randf_range(-5.0, 30.0), rng.randf_range(-14.0, 50.0)))
			rotations.append(Vector3(rng.randf_range(-35.0, 35.0), rng.randf_range(-180.0, 180.0), rng.randf_range(-35.0, 35.0)) if i % 7 != 0 else Vector3(0, 90, 0))
			sizes.append(Vector3(rng.randf_range(0.3, 3.0), rng.randf_range(0.3, 3.0), rng.randf_range(0.3, 3.0)))
		for case in [[Vector2(1.5, 0.2), 1.0, 0.05, false, true, true], [Vector2(0.7, 0.7), 0.0, 0.08, true, true, true],
				[Vector2(0.5, 0.75), 0.7, 0.15, false, false, true], [Vector2(0.6, 0.6), 0.5, 0.0, true, true, false], [Vector2(0.0, 2.0), 0.3, -0.1, false, false, false]]:
			var points := _points(positions, rotations if case[4] else PackedVector3Array(), sizes if case[5] else PackedVector3Array())
			var native := _out(_run(points, surface, case[0], case[1], case[2], case[3]))
			LoomAccel.force_script = true
			var script := _out(_run(points, surface, case[0], case[1], case[2], case[3]))
			LoomAccel.force_script = false
			assert_int(native.size()).is_equal(script.size())
			assert_bool(native.size() > 100).is_true()
			assert_bool(native.getVector3Container(LoomData.AttrPosition).to_byte_array() == script.getVector3Container(LoomData.AttrPosition).to_byte_array()).is_true()
			assert_bool(native.getVector3Container(LoomData.AttrRotation).to_byte_array() == script.getVector3Container(LoomData.AttrRotation).to_byte_array()).is_true()
