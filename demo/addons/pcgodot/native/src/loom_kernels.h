// PCGODOT native acceleration: per-point node kernels.
// Licensed under the Apache License, Version 2.0.
#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector4_array.hpp>
#include <godot_cpp/variant/transform3d.hpp>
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

	/// LoomData.point_seed_stream(): point_seeds() as a 32-bit seed stream.
	static PackedInt32Array point_seed_stream(const PackedVector3Array &p_positions, int64_t p_node_seed);

	// --- Difference node -------------------------------------------------------

	/// Index of the first position with a NaN or infinite component, or -1.
	static int64_t first_non_finite(const PackedVector3Array &p_positions);

	/// The sizes the Difference node uses for its boxes: a non-finite size
	/// becomes (1, 1, 1), every component is made positive and a component
	/// close to zero becomes 0.0001.
	static PackedVector3Array safe_sizes(const PackedVector3Array &p_sizes);

	/// True when `p_indices` is strictly increasing and every index is in
	/// 0..p_limit-1.
	static bool strictly_increasing_below(const PackedInt32Array &p_indices, int64_t p_limit);

	// --- Samplers --------------------------------------------------------------

	/// Surface Sampler on point boxes: `p_per_box` uniform points inside every
	/// oriented box, from one generator seeded with `p_seed` (x, y, z draws per
	/// point, box after box). Returns [positions, rotations], or an empty
	/// Array when the three inputs differ in length.
	static Array scatter_in_boxes(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes,
			const PackedVector3Array &p_eulers, int64_t p_per_box, int64_t p_seed);

	/// Sample Points, low-discrepancy layout: `p_per_region` points in every
	/// region (a point with its Euler rotation and the size of its box).
	/// `p_flat` keeps them on the XZ plane; otherwise each point draws its
	/// height from the generator whose state is `p_rng_state`. Returns
	/// [positions, rotations, origins, groups, rng state]; `groups` is empty
	/// when `p_group_sizes` is.
	static Array sample_sequence(const PackedVector3Array &p_centers, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_rooms, int64_t p_per_region, double p_shift, bool p_flat,
			const PackedInt64Array &p_group_sizes, int64_t p_rng_state);

	/// Sample Points, regular grid layout: a centred grid of `p_spacing` in
	/// every region, at most the caps per axis. Returns
	/// [positions, rotations, origins].
	static Array sample_grid(const PackedVector3Array &p_centers, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_rooms, double p_spacing, int64_t p_cap_x, int64_t p_cap_y, int64_t p_cap_z);

	/// Sample Points, blue-noise layout: up to `p_tries` entries of the noise
	/// table (u, v pairs) per region, keeping those inside it. Returns
	/// [positions, rotations, scales, origins].
	static Array sample_noise(const PackedVector3Array &p_centers, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_rooms, const PackedFloat64Array &p_table, int64_t p_tries, int64_t p_node_seed,
			const Vector3 &p_point_scale, bool p_scale_with_region);

	// --- Point Offsets and Copy -------------------------------------------------

	/// Every element of the packed array `p_source` `p_repeats` times in a
	/// row, for the first `p_count` elements; a one-element array is spread
	/// over all of them. Null when `p_source` is not a packed array or holds
	/// neither one element nor at least `p_count`.
	static Variant repeat_each(const Variant &p_source, int64_t p_count, int64_t p_repeats);

	/// The children of the Point Offsets node, anchor after anchor in pattern
	/// order. The three pattern arrays hold one entry per offset. Returns
	/// [positions, rotations, sizes], or an empty Array when the anchor arrays
	/// or the pattern arrays differ in length.
	static Array point_offsets(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_sizes, const PackedVector3Array &p_offsets, const PackedVector3Array &p_turns,
			const PackedVector3Array &p_extents, bool p_local_space, bool p_combine_rotation, bool p_scale_offsets,
			bool p_inherit_size);

	/// [parent of every child, pattern slot of every child] for `p_anchors`
	/// anchors with `p_pattern` children each.
	static Array point_offset_indices(int64_t p_anchors, int64_t p_pattern);

	/// `p_values` repeated as a whole `p_times` times.
	static PackedStringArray tile_strings(const PackedStringArray &p_values, int64_t p_times);

	/// Copy node, SourceToTargets: the source point picked for every target.
	/// Cycles through the sources, or (`p_random`) draws one from a generator
	/// seeded per target: from the target's seed xor `p_node_seed` when
	/// `p_use_seeds`, else from `p_node_seed` + index * 7919.
	static PackedInt32Array copy_source_picks(int64_t p_targets, int64_t p_sources, bool p_random,
			const PackedInt32Array &p_seeds, bool p_use_seeds, int64_t p_node_seed);

	/// Copy node, SourceToTargets: the transform of every copy, target after
	/// target. A quaternion array that is not empty replaces the Euler array
	/// of its side. `p_picked_sizes` are the sizes the copies already have.
	/// Returns [positions, rotations, sizes], or an empty Array when the
	/// arrays do not fit together.
	static Array place_copies(const PackedVector3Array &p_source_positions, const PackedVector3Array &p_source_eulers,
			const PackedVector3Array &p_source_sizes, const PackedVector4Array &p_source_quats,
			const PackedVector3Array &p_target_positions, const PackedVector3Array &p_target_eulers,
			const PackedVector3Array &p_target_sizes, const PackedVector4Array &p_target_quats,
			const PackedInt32Array &p_picks, bool p_combine, const PackedVector3Array &p_picked_sizes,
			bool p_inherit_target_scale);

	/// Copy node, LinearCopies: every point moved by each of `p_offsets`
	/// (Transform3D per copy) in its own frame, copy after copy. `p_turns` is
	/// the rotation of each offset as a quaternion. Returns
	/// [positions, rotations, quaternions]; the last two are empty unless
	/// asked for. An empty Array when the arrays do not fit together.
	static Array offset_copies(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_sizes, const PackedVector4Array &p_quats, const Array &p_offsets,
			const PackedVector4Array &p_turns, bool p_write_eulers, bool p_write_quats);

	/// `p_blocks` runs of `p_length` equal numbers: 0, 1, 2 ...
	static PackedInt32Array block_ids(int64_t p_blocks, int64_t p_length);

	/// 0, 1, 2 ... p_count - 1.
	static PackedInt32Array index_range(int64_t p_count);

	// --- Transform reads, bounds, Self Pruning, Partition -------------------------

	/// TransformsStream.atIndex() for the points `p_picks` (or for every point
	/// with `p_all`), as an Array[Transform3D]. A quaternion array that is not
	/// empty replaces the Euler array. Null when the arrays do not fit
	/// together or a pick is outside them.
	static Variant point_transforms(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_sizes, const PackedVector4Array &p_quats, const PackedInt32Array &p_picks, bool p_all);

	/// The transforms point_transforms() gives for `p_picks`, as the buffer of
	/// a MultiMesh with 3D transforms and neither colours nor custom data
	/// (12 numbers a point: the three rows of the basis, each followed by its
	/// part of the origin). Null as for point_transforms().
	static Variant multimesh_transforms(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
			const PackedVector3Array &p_sizes, const PackedVector4Array &p_quats, const PackedInt32Array &p_picks);

	/// The Euler angles in degrees of quaternions stored as (x, y, z, w).
	static PackedVector3Array eulers_of_quats(const PackedVector4Array &p_quats);

	/// `p_count` vectors read from a stream of that many values or of one
	/// shared value. Empty (for a count above zero) when the stream is empty
	/// or too short.
	static PackedVector3Array spread_vectors(const PackedVector3Array &p_values, int64_t p_count);

	/// [min, max]: boxes centred on each point, half a size either way. One
	/// size is shared by every point; no size means (1, 1, 1). An empty Array
	/// when there are several sizes but fewer than `p_count`.
	static Array symmetric_bounds(const PackedVector3Array &p_sizes, int64_t p_count);

	/// Self Pruning with bounds streams: [centres, sizes] of the world boxes
	/// of points with local bounds `p_min`..`p_max` (one shared entry when
	/// shorter than the positions). An empty Array when a bounds array is empty.
	static Array bounds_boxes(const PackedVector3Array &p_positions, const PackedVector3Array &p_min, const PackedVector3Array &p_max);

	/// Self Pruning, grid mode: the first point of every cell of
	/// `p_cell_size`, in point order. Null when a position cannot be placed in
	/// a cell (not finite, or too far out).
	static Variant first_in_cells(const PackedVector3Array &p_positions, double p_cell_size);

	/// Partition: the indices of the points holding each distinct value of an
	/// integer, byte or string array, as PackedInt32Arrays, groups and indices
	/// in first-seen order. Null for any other container.
	static Variant group_indices(const Variant &p_values);

	// --- Select Points, Relax, Grid Fill Bounds, Attribute Noise -------------------

	/// Select Points with per-point seeds: the `p_keep` points with the
	/// smallest random keys, smallest first. `p_weights` is a float array with
	/// one weight per point, or null. Ties fall as Array.sort_custom leaves
	/// them. Null when the arrays do not fit together.
	static Variant select_by_seed(const PackedInt32Array &p_point_seeds, const Variant &p_weights, int64_t p_keep, int64_t p_node_seed);

	/// Relax: `p_positions` after up to `p_passes` passes of pushing apart the
	/// points whose boxes (`p_extents`, grown by the padding) touch. Null when
	/// the arrays differ in length.
	static Variant relax_points(const PackedVector3Array &p_positions, const PackedVector3Array &p_extents,
			double p_padding, double p_strength, int64_t p_passes, int64_t p_seed);

	/// Grid Fill Bounds: [cell centres, index of the box each came from] for
	/// the boxes at `p_centers`. A box takes its extent from `p_extents` (one
	/// per box, or one for all) or else `p_default_extent`. At most `p_budget`
	/// cells; a cell reached by several boxes belongs to the first. An empty
	/// array when a box is not finite or has too many cells to list.
	static Array grid_fill_cells(const PackedVector3Array &p_centers, const PackedVector3Array &p_extents,
			const Vector3 &p_default_extent, const Vector3 &p_cell, bool p_fill_y, bool p_world_anchored, int64_t p_budget);

	/// Attribute Noise: a random value in [p_noise_min, p_noise_max] per point
	/// combined with the point's source value (`p_source`: a float, int or
	/// byte array, or null for `p_default_source`). `p_point_seeds` is an int
	/// array or null, then positions seed the points, then the index. Modes
	/// as LoomAttributeNoiseNodeSettings.eMode. Null when an array is too
	/// short or of another type.
	static Variant attribute_noise(const Variant &p_point_seeds, const PackedVector3Array &p_positions, int64_t p_node_seed,
			int64_t p_count, double p_noise_min, double p_noise_max, const Variant &p_source, double p_default_source,
			int64_t p_mode, bool p_invert_source, bool p_clamp_result);

	// --- Whole Data ----------------------------------------------------------------

	/// Data.filter for a Data whose streams are all per-point packed arrays
	/// in the storage of their type (`p_storage`: data type -> Variant type)
	/// under plain names: [streams of the picked points, name of the last
	/// stream]. `p_canonical` maps the attribute names with a fixed type to
	/// it. Null when a stream needs the general path: a broadcast, another
	/// container, a selector name, a type the name does not allow, or an
	/// index outside it.
	static Variant filter_streams(const Dictionary &p_streams, const PackedInt32Array &p_indices,
			const Dictionary &p_storage, const Dictionary &p_canonical);

	/// Substract node: the rows of A whose box touches a box of B
	/// (`p_return_hit`) or none. As LoomBoxIndex insert(A) then query(B).
	static PackedInt32Array rows_touched(const PackedVector3Array &p_centers_a, const PackedVector3Array &p_sizes_a,
			const PackedVector3Array &p_centers_b, const PackedVector3Array &p_sizes_b, bool p_return_hit);

	/// Merge node: the streams of the Data sets in `p_stream_tables` (their
	/// stream dictionaries, in order) one after the other: [streams, name of
	/// the stream added last]. A stream a set lacks holds default values
	/// for that set's rows. Null when the general path is needed: a stream
	/// that is not a packed array in the storage of its type, a selector
	/// name, a type the name does not allow, streams of one set that differ
	/// in length, or one name with two types.
	static Variant merge_streams(const Array &p_stream_tables, const Dictionary &p_storage, const Dictionary &p_canonical);

	/// A fresh Data taking over every stream of another, containers shared:
	/// [streams, name of the last stream], as registerStream() would store
	/// them one by one under their keys. Null when a stream needs
	/// registerStream's checks: not a packed array in the storage of its
	/// type, a selector name, a type the name does not allow, or a length
	/// that is neither the point count nor one.
	/// `p_array_types` lists the data types kept in a plain Array (objects).
	static Variant share_streams(const Dictionary &p_streams, const Dictionary &p_storage, const Dictionary &p_canonical,
			const PackedInt32Array &p_array_types);

	// --- World cells and slopes --------------------------------------------------

	/// Cull Points Outside Bounds: the rows whose position the box owns
	/// (LoomWorldGrid.owns: min <= p < max on X and Z, min <= p <= max on Y).
	static PackedInt32Array rows_owned(const PackedVector3Array &p_positions, const Vector3 &p_min, const Vector3 &p_max);

	/// Normal To Density: clamp(dot(normal, compare) + offset, 0, 1) ^ strength
	/// for each of `p_count` points, combined with the density the point has
	/// (`p_densities`; empty counts as 1) by `p_mode`: 0 set, 1 minimum,
	/// 2 maximum, 3 add, 4 multiply. Normals and densities of one entry are
	/// shared by every point. An empty result means the node's own loop is
	/// needed (a mode or a length it does not know).
	static PackedFloat32Array normal_to_density(const PackedVector3Array &p_normals, const PackedFloat32Array &p_densities, int64_t p_count,
			const Vector3 &p_compare, double p_offset, double p_strength, int64_t p_mode);

	// --- World scheduler ---------------------------------------------------------

	/// LoomWorld3D's search for the cells of one level a source wants: every
	/// cell of the window x0..x1, z0..z1 whose footprint (its box clipped to
	/// the world) is within `p_radius` of `p_source` on XZ. For each, the key
	/// Vector3i(level, x, z) takes in `p_wanted` the smaller of what it holds
	/// and the distance from the source to the cell's centre, and gains
	/// `p_source_index` in `p_wanted_by`. Returns `p_margin` lowered to the
	/// smallest gap between a cell's distance and the radius.
	static double world_cells_near(const Vector3 &p_source, double p_radius, int64_t p_level, const AABB &p_world, int64_t p_x0, int64_t p_x1,
			int64_t p_z0, int64_t p_z1, Dictionary p_wanted, Dictionary p_wanted_by, int64_t p_source_index, double p_margin);

	/// Which cells of the window are within `p_radius` of `p_source`, as a
	/// number: `p_signature` mixed with the window and with every cell that
	/// world_cells_near() would file. Two calls give the same number when
	/// they would file the same cells (and, but for a chance in 2^64, only
	/// then), so the world can tell that a source has not moved across the
	/// reach of any cell without working the cells out again.
	static int64_t world_reach_signature(const Vector3 &p_source, double p_radius, int64_t p_level, const AABB &p_world, int64_t p_x0, int64_t p_x1,
			int64_t p_z0, int64_t p_z1, int64_t p_signature);

	// --- Spawning ----------------------------------------------------------------

	/// The entry each point picks at random by weight (LoomSpawnUtil's
	/// Weighted selection): a generator seeded per point from its seed
	/// (`p_seeds`, a PackedInt32Array of `p_count` values or one), else from
	/// its position (`p_positions`, likewise), else from its index, draws one
	/// number along the weights. Null when a stream has another type or
	/// length.
	static Variant pick_weighted_entries(const Variant &p_seeds, const Variant &p_positions, int64_t p_count, int64_t p_node_seed,
			const PackedFloat32Array &p_weights, double p_total);

	/// Rows gathered by group: `p_picks[row]` indexes `p_group_of_pick`, whose
	/// value is the row's group (negative, or a pick outside the list: the
	/// row is left out). Returns [groups in order of first appearance, the
	/// rows of each group by group number].
	static Array group_rows(const PackedInt32Array &p_picks, const PackedInt32Array &p_group_of_pick);

	// --- Surface sampling --------------------------------------------------------

	/// Surface Sampler over a heightfield, optionally inside a box volume
	/// (the cell of a world): the jittered world grid of
	/// LoomSpatial.sample_surface, each candidate projected onto the
	/// heightfield. `p_query` holds the heightfield (heights, width, depth,
	/// cell_size, origin, transform, inverse, normal_basis, tolerance), the
	/// box when there is one (has_box, box_inverse, box_half_extents,
	/// box_steepness), the bounds to stay in (bounds_min, bounds_max), the
	/// grid (x0, x1, z0, z1, cell, jitter_x, jitter_z, seed) and keep_zero,
	/// apply_density. Returns [positions, normals, densities], or null when
	/// the script has to do it (a missing or odd entry, a height count that
	/// does not match, a coordinate that is not a number).
	static Variant sample_heightfield_grid(const Dictionary &p_query);

	/// Settle On Surface over a heightfield (`p_surface`: heights, width,
	/// depth, cell_size, origin, transform, inverse, normal_basis, tolerance,
	/// as for sample_heightfield_grid). Returns [positions, rotations, rows
	/// kept], or null when the script has to do it.
	static Variant settle_on_heightfield(const Dictionary &p_surface, const PackedVector3Array &p_positions, const PackedVector3Array &p_rotations,
			const PackedVector3Array &p_sizes, const Vector2 &p_footprint, double p_follow, double p_steepest, double p_sink, bool p_discard);

	// --- Threads -----------------------------------------------------------------

	/// How many threads the kernels with independent points (Transform,
	/// Point Offsets, Copy to targets, quaternion to Euler) may split a large
	/// input over. 0 (the default) decides from the machine: up to 8 on the
	/// main thread, 1 on any other thread. 1 never splits. The output is the
	/// same for every value.
	static void set_thread_limit(int64_t p_limit);
	static int64_t get_thread_limit();

	// --- Grid and Sort -----------------------------------------------------------

	/// Grid node: the lattice of p_count_x * p_count_y * p_count_z cells (X
	/// fastest, then Y, then Z), each scaled by `p_spacing` and moved by
	/// `p_placement`.
	static PackedVector3Array grid_positions(int64_t p_count_x, int64_t p_count_y, int64_t p_count_z,
			const Transform3D &p_placement, const Vector3 &p_spacing);

	/// Sort node, descending: the groups of equal keys of the ascending
	/// order `p_ascending` from the last to the first, each in its own order.
	/// All NaN form one group. Keys are a float, int or string array; null
	/// for anything else or for an index outside the keys.
	static Variant descending_order(const PackedInt32Array &p_ascending, const Variant &p_keys);

	// --- Expression -------------------------------------------------------------

	/// The Expression node for the arithmetic subset described in
	/// loom_expression.cpp, computed a column at a time with the values and
	/// the rounding Godot's Expression class gives. `p_symbols` are the input
	/// names in the order Expression.parse() received them and `p_values`
	/// their values: anything for Index, the point count, the arguments, then
	/// from `p_first_column` on the stream containers. `p_existing_type` is
	/// the LoomData.DataType of a numeric stream the result overwrites, or -1.
	/// Call it only for a text Expression.parse() accepted. Returns
	/// [LoomData.DataType, container], or an empty Array when the text, a
	/// value or the result is outside the subset or a point fails; the caller
	/// then runs Expression itself.
	static Array evaluate_expression(const String &p_text, const PackedStringArray &p_symbols, const Array &p_values,
			int64_t p_first_column, int64_t p_count, int64_t p_existing_type);

protected:
	static void _bind_methods();
};

} // namespace godot
