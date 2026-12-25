// PCGODOT native acceleration: per-point node kernels.
// Licensed under the Apache License, Version 2.0.
#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

/// The per-point loops of node bodies. Each function reproduces the GDScript
/// loop of the node it is named after bit for bit, including the places where
/// GDScript computes in double precision before storing a 32-bit float, so a
/// graph gives the same output with or without the library.
class LoomKernels : public Object {
	GDCLASS(LoomKernels, Object)

public:
	/// LoomData.point_seed() for every position: a hash of the position rounded
	/// to the millimetre and the node seed, masked to 31 bits.
	static PackedInt64Array point_seeds(const PackedVector3Array &p_positions, int64_t p_node_seed);

	/// The loop of the Transform node (nodes/transform.gd). `p_point_seeds` is
	/// the seed attribute: one value per point, one shared value, or anything
	/// else to hash the seed from each input position. Returns
	/// [positions, rotations, sizes] as new arrays.
	static Array transform_points(
			const PackedVector3Array &p_positions,
			const PackedVector3Array &p_rotations,
			const PackedVector3Array &p_sizes,
			const PackedInt32Array &p_point_seeds,
			int64_t p_node_seed,
			const Vector3 &p_offset_low, const Vector3 &p_offset_high,
			const Vector3 &p_turn_low, const Vector3 &p_turn_high,
			const Vector3 &p_scale_low, const Vector3 &p_scale_high,
			bool p_uniform_scale, bool p_turn_in_point_space);

protected:
	static void _bind_methods();
};

} // namespace godot
