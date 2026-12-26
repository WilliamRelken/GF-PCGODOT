@tool
extends LoomNodeBase

# Settle On Surface: lowers every point until what stands on it rests on the
# surface, the way a rock, a log or a tree trunk sits in uneven ground. The
# surface is read under the middle and the four ends of the point's footprint.
# The point leans towards the slope found there (follow_slope) and is then
# lowered until none of the five places is above the surface, so no edge is
# left in the air; `sink` pushes it in a little further.

func _init():
	meta_node = {
		"title" : "Settle On Surface",
		"settings" : LoomSettleOnSurfaceNodeSettings,
		"ins" : [{ "label": "In" }, { "label": "Surface" }],
		"outs" : [{ "label" : "Out" }],
		"aliases" : ["Settle", "Rest On Ground", "Snap To Ground"],
		"category" : "Spatial",
		"tooltip" : "Lowers each point until its footprint rests on the surface data, leaning it towards the slope under it.\nKeeps rocks, logs and trunks from floating on uneven ground.",
	}

func execute( ctx : LoomData.EvaluationContext ):
	var in_data : LoomData.Data = require_input( 0, ctx, "Input 'In'" )
	if in_data == null:
		return
	var target = get_optional_input( 1 )
	if not ( target is LoomData.Data ) or target.shape == null or target.shape.get_kind() != LoomData.Kind.Surface:
		setError( "Input 'Surface' needs surface data (wire Get Surface Data)" )
		return
	var surface : LoomSpatial = target.shape
	var out_data : LoomData.Data = in_data.duplicate()
	var n := in_data.size()
	if n == 0:
		set_output( 0, out_data )
		return
	var positions := in_data.getVector3Container( LoomData.AttrPosition )
	if positions.size() != n:
		setError( "Input data is missing the 'position' stream" )
		return
	var rotations := PackedVector3Array()
	if in_data.hasStreamOfType( LoomData.AttrRotation, LoomData.DataType.Vector ):
		rotations = in_data.getVector3Container( LoomData.AttrRotation )
	var scales := PackedVector3Array()
	if in_data.hasStreamOfType( LoomData.AttrSize, LoomData.DataType.Vector ):
		scales = in_data.getVector3Container( LoomData.AttrSize )

	var footprint : Vector2 = getSettingValue( ctx, "footprint", Vector2( 0.5, 0.5 ) )
	var follow := clampf( float( getSettingValue( ctx, "follow_slope", 1.0 ) ), 0.0, 1.0 )
	var steepest := tan( deg_to_rad( clampf( float( getSettingValue( ctx, "max_tilt", 40.0 ) ), 0.0, 89.0 ) ) )
	var sink := float( getSettingValue( ctx, "sink", 0.0 ) )
	var discard : bool = getSettingValue( ctx, "discard_misses", false )

	var settled = _settle_natively( surface, positions, rotations, scales, footprint, follow, steepest, sink, discard )
	if settled != null:
		out_data.registerStream( LoomData.AttrPosition, settled[0], LoomData.DataType.Vector )
		out_data.registerStream( LoomData.AttrRotation, settled[1], LoomData.DataType.Vector )
		if settled[2].size() < n:
			out_data = out_data.filter( settled[2] )
		set_output( 0, out_data )
		return

	var out_pos := PackedVector3Array()
	var out_rot := PackedVector3Array()
	out_pos.resize( n )
	out_rot.resize( n )
	var keep := PackedInt32Array()
	for i in range( n ):
		var p := positions[i]
		var euler := rotations[LoomData.bcast_idx( rotations.size(), i )] if rotations.size() > 0 else Vector3.ZERO
		var size := scales[LoomData.bcast_idx( scales.size(), i )] if scales.size() > 0 else Vector3.ONE
		out_pos[i] = p
		out_rot[i] = euler
		var middle := surface.project_vertical( p.x, p.z )
		if middle.is_empty():
			if not discard:
				keep.append( i )
			continue
		keep.append( i )
		var basis := LoomData.eulerToBasis( euler )
		# Where the footprint points on the ground: the point's X and Z axes laid flat.
		var along := Vector3( basis.x.x, 0.0, basis.x.z )
		along = along.normalized() if along.length_squared() > 1e-8 else Vector3.RIGHT
		var across := Vector3( -along.z, 0.0, along.x )
		var half_x := maxf( absf( footprint.x * size.x ), 0.001 )
		var half_z := maxf( absf( footprint.y * size.z ), 0.001 )
		var centre : float = middle.position.y
		# Heights at +X, -X, +Z, -Z; an end past the surface's edge counts as level with the middle.
		var ends := [ along * half_x, -along * half_x, across * half_z, -across * half_z ]
		var heights := PackedFloat32Array( [ centre, centre, centre, centre ] )
		for e in range( 4 ):
			var hit := surface.project_vertical( p.x + ends[e].x, p.z + ends[e].z )
			if not hit.is_empty():
				heights[e] = hit.position.y
		if follow > 0.0:
			# The slope under the footprint, then the point's up axis leant towards it.
			var rise_x := clampf( ( heights[0] - heights[1] ) / ( 2.0 * half_x ), -steepest, steepest )
			var rise_z := clampf( ( heights[2] - heights[3] ) / ( 2.0 * half_z ), -steepest, steepest )
			var normal := ( Vector3.UP - along * rise_x - across * rise_z ).normalized()
			var up := basis.y.slerp( normal, follow ).normalized() if basis.y.dot( normal ) < 0.99999 else basis.y
			var forward := along - up * along.dot( up )
			forward = forward.normalized() if forward.length_squared() > 1e-8 else basis.x
			basis = Basis( forward, up, forward.cross( up ).normalized() )
			out_rot[i] = LoomData.basisToEuler( basis )
		# The underside is the plane through the point across its up axis. Lower
		# the point until that plane is at or under the surface at all five places.
		var up_axis := basis.y
		var y := centre
		if up_axis.y > 0.05:
			for e in range( 4 ):
				var plane_rise : float = -( up_axis.x * ends[e].x + up_axis.z * ends[e].z ) / up_axis.y
				y = minf( y, heights[e] - plane_rise )
		# Only the height changes, so a point never leaves the cell it was sampled in.
		out_pos[i] = Vector3( p.x, y - sink * absf( size.y ), p.z )

	out_data.registerStream( LoomData.AttrPosition, out_pos, LoomData.DataType.Vector )
	out_data.registerStream( LoomData.AttrRotation, out_rot, LoomData.DataType.Vector )
	if keep.size() < n:
		out_data = out_data.filter( keep )
	set_output( 0, out_data )

## The loop of execute() worked out by LoomKernels over a plain heightfield
## (what Get Surface Data gives for a terrain). Returns [positions, rotations,
## rows kept], or null when the loop has to run.
static func _settle_natively( surface : LoomSpatial, positions : PackedVector3Array, rotations : PackedVector3Array, scales : PackedVector3Array,
		footprint : Vector2, follow : float, steepest : float, sink : float, discard : bool ):
	if not LoomAccel.has_kernels() or surface.get_script() != LoomHeightfieldSurface:
		return null
	return ClassDB.class_call_static( &"LoomKernels", &"settle_on_heightfield", {
		"heights": surface.heights,
		"width": surface.width,
		"depth": surface.depth,
		"cell_size": surface.cell_size,
		"origin": surface.origin,
		"transform": surface.transform,
		"inverse": surface._inv,
		"normal_basis": surface.transform.basis.inverse().transposed(),
		"tolerance": surface.vertical_tolerance,
	}, positions, rotations, scales, footprint, follow, steepest, sink, discard )
