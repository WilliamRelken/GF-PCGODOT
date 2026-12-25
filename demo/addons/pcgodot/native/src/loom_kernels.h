// PCGODOT native acceleration: per-point node kernels.
// Licensed under the Apache License, Version 2.0.
#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/variant.hpp>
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

	/// The elements `p_picks` of the packed array `p_source`, in order, as a
	/// new array of the same packed type (flow_data_columns.gd pick). A
	/// negative index counts from the end. Null when `p_source` is not a
	/// packed array or an index is outside it.
	static Variant pick(const Variant &p_source, const PackedInt32Array &p_picks);

	/// The split of the Attribute Filter Range node in numeric mode: the
	/// indices 0..p_count-1 whose value is inside the range, and the rest, as
	/// [inside, outside]. `p_data_type` is a LoomData.DataType (Float, Int,
	/// Bool, Vector or Color); a one-element container is shared by every
	/// point. An empty Array when the container is not the storage of that
	/// type or holds neither one value nor at least `p_count`.
	static Array split_by_range(const Variant &p_container, int64_t p_data_type, int64_t p_count,
			double p_range_min, double p_range_max, bool p_inclusive_min, bool p_inclusive_max, bool p_use_absolute_value);

	/// The split of the Filter node for two numeric operands: the indices
	/// whose pair of values meets `p_condition` (LoomFilterNodeSettings.eCondition),
	/// and the rest, as [passing, failing]. Float, Int, Bool and Double
	/// operands are read as doubles; a one-element operand is shared by every
	/// point. An empty Array when an operand cannot be read that way (the
	/// caller then compares value by value).
	static Array split_by_condition(const Variant &p_values_a, int64_t p_type_a, const Variant &p_values_b, int64_t p_type_b,
			int64_t p_count, int64_t p_condition, double p_threshold);

protected:
	static void _bind_methods();
};

} // namespace godot
