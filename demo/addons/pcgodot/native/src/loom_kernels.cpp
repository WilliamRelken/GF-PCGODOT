// Licensed under the Apache License, Version 2.0.
#include "loom_kernels.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector4_array.hpp>
#include <godot_cpp/variant/quaternion.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector4.hpp>
#include <godot_cpp/templates/hash_map.hpp>
#include <godot_cpp/variant/typed_array.hpp>

#include "loom_box_index.h"

#include <godot_cpp/templates/sort_array.hpp>
#include <godot_cpp/classes/os.hpp>

#include <atomic>
#include <thread>
#include <unordered_map>
#include <unordered_set>

#include <cmath>
#include <limits>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

#ifdef _MSC_VER
#include <intrin.h>
#endif

using namespace godot;

namespace {

// --- Threads ---------------------------------------------------------------------
// The kernels below whose points do not depend on each other split a large
// input into ranges and compute them side by side. Every point is computed by
// the same code from the same inputs whichever range it falls in, so the
// output does not depend on the number of threads.

// 0: decide from the machine; 1: never split; more: split into at most that.
std::atomic<int64_t> thread_limit{ 0 };

const int64_t MIN_POINTS_TO_SPLIT = 16384;
const int64_t MIN_POINTS_PER_THREAD = 8192;
const int64_t MAX_AUTOMATIC_THREADS = 8;

inline int64_t ranges_for(int64_t p_count) {
#ifdef __EMSCRIPTEN__
	return 1;
#else
	const int64_t limit = thread_limit.load();
	if (limit == 1 || p_count < MIN_POINTS_TO_SPLIT) {
		return 1;
	}
	int64_t wanted = limit;
	if (wanted <= 0) {
		// A graph evaluated on a worker thread already shares the machine
		// with other nodes; only the main thread fans out on its own.
		OS *os = OS::get_singleton();
		if (os == nullptr || os->get_thread_caller_id() != os->get_main_thread_id()) {
			return 1;
		}
		wanted = std::min<int64_t>((int64_t)std::thread::hardware_concurrency(), MAX_AUTOMATIC_THREADS);
	}
	return std::max<int64_t>(1, std::min(wanted, p_count / MIN_POINTS_PER_THREAD));
#endif
}

// p_body(first, end) over 0..p_count, in one piece or in ranges on threads.
template <typename Body>
void for_each_range(int64_t p_count, Body p_body) {
	const int64_t ranges = ranges_for(p_count);
	if (ranges <= 1) {
		p_body((int64_t)0, p_count);
		return;
	}
#ifndef __EMSCRIPTEN__
	const int64_t length = (p_count + ranges - 1) / ranges;
	std::vector<std::thread> workers;
	workers.reserve((size_t)ranges - 1);
	for (int64_t r = 1; r < ranges; r++) {
		const int64_t first = r * length;
		const int64_t end = std::min(p_count, first + length);
		if (first < end) {
			workers.emplace_back([&p_body, first, end]() { p_body(first, end); });
		}
	}
	p_body((int64_t)0, std::min(p_count, length));
	for (std::thread &worker : workers) {
		worker.join();
	}
#endif
}

// --- Godot's RandomNumberGenerator (PCG32), reproduced -------------------------
// Same state transitions and the same float construction as the engine's
// RandomPCG, so a generator seeded here draws the values GDScript would.

inline int leading_zeros(uint32_t p_value) {
#ifdef _MSC_VER
	unsigned long index;
	_BitScanReverse(&index, p_value);
	return 31 - (int)index;
#else
	return __builtin_clz(p_value);
#endif
}

// 2^p_exponent for exponents of normal floats, built from its bits.
inline float power_of_two(int p_exponent) {
	const uint32_t bits = (uint32_t)(p_exponent + 127) << 23;
	float value;
	std::memcpy(&value, &bits, sizeof(value));
	return value;
}

struct Pcg32 {
	uint64_t state = 0;
	uint64_t inc = 0;

	static constexpr uint64_t DEFAULT_INC = 1442695040888963407ULL;

	inline uint32_t next() {
		uint64_t old = state;
		state = old * 6364136223846793005ULL + (inc | 1);
		uint32_t xorshifted = (uint32_t)(((old >> 18u) ^ old) >> 27u);
		uint32_t rot = (uint32_t)(old >> 59u);
		return (xorshifted >> rot) | (xorshifted << ((0u - rot) & 31));
	}

	inline void seed(uint64_t p_seed) {
		state = 0;
		inc = (DEFAULT_INC << 1u) | 1u;
		next();
		state += p_seed;
		next();
	}

	inline float randf() {
		uint32_t proto_exp_offset = next();
		if (proto_exp_offset == 0) {
			return 0;
		}
		// ldexp(x, -32 - zeros): x is at least 2^31, so scaling it by that
		// power of two is exact and gives the same float.
		return (float)(next() | 0x80000001) * power_of_two(-32 - leading_zeros(proto_exp_offset));
	}
};

// --- Variant hashing of [int, int, int, int], reproduced -----------------------
// hash([px, py, pz, seed]) in GDScript: every int is hashed on its own, the four
// results are chained with murmur3 starting from the Array type id.

inline uint32_t hash_one_uint64(uint64_t p_int) {
	uint64_t v = p_int;
	v = (~v) + (v << 18);
	v = v ^ (v >> 31);
	v = v * 21;
	v = v ^ (v >> 11);
	v = v + (v << 6);
	v = v ^ (v >> 22);
	return (uint32_t)v;
}

inline uint32_t murmur3_one_32(uint32_t p_in, uint32_t p_seed) {
	p_in *= 0xcc9e2d51;
	p_in = (p_in << 15) | (p_in >> 17);
	p_in *= 0x1b873593;
	p_seed ^= p_in;
	p_seed = (p_seed << 13) | (p_seed >> 19);
	p_seed = p_seed * 5 + 0xe6546b64;
	return p_seed;
}

inline uint32_t fmix32(uint32_t h) {
	h ^= h >> 16;
	h *= 0x85ebca6b;
	h ^= h >> 13;
	h *= 0xc2b2ae35;
	h ^= h >> 16;
	return h;
}

const uint32_t MURMUR3_SEED = 0x7F07C65;
const uint32_t VARIANT_TYPE_ARRAY = 28;

inline int64_t point_seed(const Vector3 &p_position, int64_t p_node_seed) {
	// GDScript reads a Vector3 component as a double before multiplying.
	int64_t px = (int64_t)std::round((double)p_position.x * 1000.0);
	int64_t py = (int64_t)std::round((double)p_position.y * 1000.0);
	int64_t pz = (int64_t)std::round((double)p_position.z * 1000.0);
	uint32_t h = murmur3_one_32(VARIANT_TYPE_ARRAY, MURMUR3_SEED);
	h = murmur3_one_32(hash_one_uint64((uint64_t)px), h);
	h = murmur3_one_32(hash_one_uint64((uint64_t)py), h);
	h = murmur3_one_32(hash_one_uint64((uint64_t)pz), h);
	h = murmur3_one_32(hash_one_uint64((uint64_t)p_node_seed), h);
	return (int64_t)(fmix32(h) & 0x7fffffff);
}

// deg_to_rad() and rad_to_deg() are double functions in GDScript; the result is
// narrowed when it is stored in a Vector3.
const double PI_D = 3.14159265358979323846264338327950288;

inline Vector3 radians_of(const Vector3 &p_degrees) {
	return Vector3(
			(real_t)((double)p_degrees.x * (PI_D / 180.0)),
			(real_t)((double)p_degrees.y * (PI_D / 180.0)),
			(real_t)((double)p_degrees.z * (PI_D / 180.0)));
}

// Basis.get_euler() (YXZ order) as Godot 4.6 to 4.8 compute it. The copy in
// the bundled godot-cpp switches to the gimbal-lock form at a wider angle
// (CMP_EPSILON, about 0.26 degrees from the pole) than the engine does
// (0.00000025, about 0.04 degrees), so it cannot be used here.
inline Vector3 euler_yxz_of(const Basis &p_basis) {
	const real_t epsilon = 0.00000025;
	const Vector3 *rows = p_basis.rows;
	const real_t m12 = rows[1][2];
	if (m12 < (1 - epsilon)) {
		if (m12 > -(1 - epsilon)) {
			if (rows[1][0] == 0 && rows[0][1] == 0 && rows[0][2] == 0 && rows[2][0] == 0 && rows[0][0] == 1) {
				// A pure X rotation.
				return Vector3(std::atan2(-m12, rows[1][1]), 0, 0);
			}
			return Vector3(std::asin(-m12), std::atan2(rows[0][2], rows[2][2]), std::atan2(rows[1][0], rows[1][1]));
		}
		return Vector3((real_t)(PI_D * 0.5), std::atan2(rows[0][1], rows[0][0]), 0);
	}
	return Vector3((real_t)(-PI_D * 0.5), -std::atan2(rows[0][1], rows[0][0]), 0);
}

inline Vector3 degrees_of(const Vector3 &p_radians) {
	return Vector3(
			(real_t)((double)p_radians.x * (180.0 / PI_D)),
			(real_t)((double)p_radians.y * (180.0 / PI_D)),
			(real_t)((double)p_radians.z * (180.0 / PI_D)));
}

// RandomNumberGenerator.randf_range(): 32-bit float arithmetic, as RandomPCG::random(float, float).
inline float randf_range(Pcg32 &p_generator, float p_from, float p_to) {
	return p_generator.randf() * (p_to - p_from) + p_from;
}

// Transform3D(basis, origin) * vector.
inline Vector3 xform(const Basis &p_basis, const Vector3 &p_origin, const Vector3 &p_vector) {
	return Vector3(
			p_basis.rows[0].dot(p_vector) + p_origin.x,
			p_basis.rows[1].dot(p_vector) + p_origin.y,
			p_basis.rows[2].dot(p_vector) + p_origin.z);
}

// --- LoomData.DataType and LoomFilterNodeSettings.eCondition values -----------

enum DataType : int64_t {
	TYPE_BOOL = 0,
	TYPE_INT = 1,
	TYPE_FLOAT = 2,
	TYPE_VECTOR = 3,
	TYPE_COLOR = 8,
	TYPE_DOUBLE = 14,
};

enum Condition : int64_t {
	EQUAL,
	NOT_EQUAL,
	GREATER,
	GREATER_OR_EQUAL,
	LESS,
	LESS_OR_EQUAL,
	ALMOST_EQUAL,
	LOGICAL_AND,
	LOGICAL_OR,
	LOGICAL_XOR,
};

// RandomNumberGenerator.randi_range(0, p_bound - 1) for p_bound of 2 or more:
// RandomPCG::rand(bound), which rejects the draws that would bias the result.
inline uint32_t bounded_rand(Pcg32 &p_generator, uint32_t p_bound) {
	const uint32_t threshold = (0u - p_bound) % p_bound;
	for (;;) {
		const uint32_t drawn = p_generator.next();
		if (drawn >= threshold) {
			return drawn % p_bound;
		}
	}
}

// Basis.scaled(): row r times component r.
inline Basis scaled_basis(Basis p_basis, const Vector3 &p_scale) {
	p_basis.rows[0] *= p_scale.x;
	p_basis.rows[1] *= p_scale.y;
	p_basis.rows[2] *= p_scale.z;
	return p_basis;
}

// TransformsStream.atIndex() without the origin: the rotation of a point,
// from its quaternion when the data has them, scaled by its size.
inline Basis point_basis(const Vector3 *p_eulers, const Vector4 *p_quats, const Vector3 *p_sizes, int64_t p_index) {
	Basis rotation;
	if (p_quats != nullptr) {
		const Vector4 &q = p_quats[p_index];
		rotation = Basis(Quaternion(q.x, q.y, q.z, q.w));
	} else {
		rotation = Basis::from_euler(radians_of(p_eulers[p_index]));
	}
	return scaled_basis(rotation, p_sizes[p_index]);
}

template <typename PackedArray>
Variant repeat_from(const PackedArray &p_source, int64_t p_count, int64_t p_repeats) {
	const int64_t held = p_source.size();
	if (p_count < 0 || p_repeats < 0 || (held != 1 && held < p_count)) {
		return Variant();
	}
	PackedArray repeated;
	repeated.resize(p_count * p_repeats);
	if (p_count * p_repeats == 0) {
		return repeated;
	}
	const auto *from = p_source.ptr();
	auto *to = repeated.ptrw();
	const bool shared = held == 1;
	int64_t at = 0;
	for (int64_t i = 0; i < p_count; i++) {
		const auto &value = from[shared ? 0 : i];
		for (int64_t k = 0; k < p_repeats; k++) {
			to[at++] = value;
		}
	}
	return repeated;
}

template <typename PackedArray>
Variant pick_from(const PackedArray &p_source, const PackedInt32Array &p_picks) {
	const int64_t count = p_picks.size();
	const int64_t held = p_source.size();
	PackedArray picked;
	picked.resize(count);
	if (count == 0) {
		return picked;
	}
	const int32_t *picks = p_picks.ptr();
	const auto *from = p_source.ptr();
	auto *to = picked.ptrw();
	for (int64_t i = 0; i < count; i++) {
		int64_t index = picks[i];
		if (index < 0) {
			index += held;
		}
		ERR_FAIL_COND_V_MSG(index < 0 || index >= held, Variant(),
				"pick: index " + String::num_int64(picks[i]) + " is outside an array of " + String::num_int64(held) + " elements.");
		to[i] = from[index];
	}
	return picked;
}

// One double per point from a numeric container, or false when it cannot be
// read. `p_exact_bool` keeps a Bool byte as its number (Filter); otherwise any
// non-zero byte counts as 1 (Attribute Filter Range).
bool doubles_of(const Variant &p_container, int64_t p_data_type, int64_t p_count, bool p_exact_bool, bool p_allow_shapes, std::vector<double> &r_values) {
	r_values.resize((size_t)p_count);
	double *out = r_values.data();
	// Element `i` of a container of `held` values, or false when it has neither
	// one value nor one per point.
#define LOOM_FILL(m_array_type, m_expression) \
	{ \
		const m_array_type array = p_container; \
		const int64_t held = array.size(); \
		if (held != 1 && held < p_count) { \
			return false; \
		} \
		const auto *c = array.ptr(); \
		const bool shared = held == 1; \
		for (int64_t i = 0; i < p_count; i++) { \
			const auto &value = c[shared ? 0 : i]; \
			out[i] = (m_expression); \
		} \
		return true; \
	}
	switch (p_data_type) {
		case TYPE_FLOAT:
			if (p_container.get_type() != Variant::PACKED_FLOAT32_ARRAY) {
				return false;
			}
			LOOM_FILL(PackedFloat32Array, (double)value)
		case TYPE_INT:
			if (p_container.get_type() != Variant::PACKED_INT32_ARRAY) {
				return false;
			}
			LOOM_FILL(PackedInt32Array, (double)value)
		case TYPE_BOOL:
			if (p_container.get_type() != Variant::PACKED_BYTE_ARRAY) {
				return false;
			}
			if (p_exact_bool) {
				LOOM_FILL(PackedByteArray, (double)value)
			}
			LOOM_FILL(PackedByteArray, value != 0 ? 1.0 : 0.0)
		case TYPE_DOUBLE:
			if (p_allow_shapes || p_container.get_type() != Variant::PACKED_FLOAT64_ARRAY) {
				return false;
			}
			LOOM_FILL(PackedFloat64Array, value)
		case TYPE_VECTOR:
			if (!p_allow_shapes || p_container.get_type() != Variant::PACKED_VECTOR3_ARRAY) {
				return false;
			}
			// length() is a 32-bit float in GDScript too.
			LOOM_FILL(PackedVector3Array, (double)value.length())
		case TYPE_COLOR:
			if (!p_allow_shapes || p_container.get_type() != Variant::PACKED_COLOR_ARRAY) {
				return false;
			}
			// GDScript adds the three channels as doubles.
			LOOM_FILL(PackedColorArray, ((double)value.r + (double)value.g + (double)value.b) / 3.0)
		default:
			return false;
	}
#undef LOOM_FILL
}

// Splits 0..count-1 in two index lists by `p_test(i)`.
template <typename Test>
Array split_indices(int64_t p_count, Test p_test) {
	PackedInt32Array inside;
	PackedInt32Array outside;
	inside.resize(p_count);
	outside.resize(p_count);
	int64_t inside_count = 0;
	int64_t outside_count = 0;
	if (p_count > 0) {
		int32_t *in = inside.ptrw();
		int32_t *out = outside.ptrw();
		for (int64_t i = 0; i < p_count; i++) {
			if (p_test(i)) {
				in[inside_count++] = (int32_t)i;
			} else {
				out[outside_count++] = (int32_t)i;
			}
		}
	}
	inside.resize(inside_count);
	outside.resize(outside_count);
	Array result;
	result.push_back(inside);
	result.push_back(outside);
	return result;
}

} // namespace

void LoomKernels::_bind_methods() {
	ClassDB::bind_static_method("LoomKernels", D_METHOD("point_seeds", "positions", "node_seed"), &LoomKernels::point_seeds);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("transform_points", "positions", "rotations", "sizes", "point_seeds", "node_seed",
					"offset_low", "offset_high", "turn_low", "turn_high", "scale_low", "scale_high",
					"uniform_scale", "turn_in_point_space"),
			&LoomKernels::transform_points);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("point_seed_stream", "positions", "node_seed"), &LoomKernels::point_seed_stream);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("first_non_finite", "positions"), &LoomKernels::first_non_finite);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("safe_sizes", "sizes"), &LoomKernels::safe_sizes);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("strictly_increasing_below", "indices", "limit"), &LoomKernels::strictly_increasing_below);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("scatter_in_boxes", "centers", "sizes", "eulers", "per_box", "seed"), &LoomKernels::scatter_in_boxes);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("sample_sequence", "centers", "eulers", "rooms", "per_region", "shift", "flat", "group_sizes", "rng_state"),
			&LoomKernels::sample_sequence);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("sample_grid", "centers", "eulers", "rooms", "spacing", "cap_x", "cap_y", "cap_z"),
			&LoomKernels::sample_grid);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("sample_noise", "centers", "eulers", "rooms", "table", "tries", "node_seed", "point_scale", "scale_with_region"),
			&LoomKernels::sample_noise);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("pick", "source", "picks"), &LoomKernels::pick);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("repeat_each", "source", "count", "repeats"), &LoomKernels::repeat_each);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("point_offsets", "positions", "eulers", "sizes", "offsets", "turns", "extents",
					"local_space", "combine_rotation", "scale_offsets", "inherit_size"),
			&LoomKernels::point_offsets);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("point_offset_indices", "anchors", "pattern"), &LoomKernels::point_offset_indices);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("tile_strings", "values", "times"), &LoomKernels::tile_strings);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("copy_source_picks", "targets", "sources", "random", "seeds", "use_seeds", "node_seed"),
			&LoomKernels::copy_source_picks);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("place_copies", "source_positions", "source_eulers", "source_sizes", "source_quats",
					"target_positions", "target_eulers", "target_sizes", "target_quats", "picks", "combine",
					"picked_sizes", "inherit_target_scale"),
			&LoomKernels::place_copies);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("offset_copies", "positions", "eulers", "sizes", "quats", "offsets", "turns", "write_eulers", "write_quats"),
			&LoomKernels::offset_copies);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("block_ids", "blocks", "length"), &LoomKernels::block_ids);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("point_transforms", "positions", "eulers", "sizes", "quats", "picks", "all"), &LoomKernels::point_transforms);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("multimesh_transforms", "positions", "eulers", "sizes", "quats", "picks"),
			&LoomKernels::multimesh_transforms);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("eulers_of_quats", "quats"), &LoomKernels::eulers_of_quats);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("spread_vectors", "values", "count"), &LoomKernels::spread_vectors);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("symmetric_bounds", "sizes", "count"), &LoomKernels::symmetric_bounds);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("bounds_boxes", "positions", "min", "max"), &LoomKernels::bounds_boxes);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("first_in_cells", "positions", "cell_size"), &LoomKernels::first_in_cells);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("group_indices", "values"), &LoomKernels::group_indices);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("select_by_seed", "point_seeds", "weights", "keep", "node_seed"), &LoomKernels::select_by_seed);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("relax_points", "positions", "extents", "padding", "strength", "passes", "seed"), &LoomKernels::relax_points);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("grid_fill_cells", "centers", "extents", "default_extent", "cell", "fill_y", "world_anchored", "budget"),
			&LoomKernels::grid_fill_cells);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("attribute_noise", "point_seeds", "positions", "node_seed", "count", "noise_min", "noise_max", "source",
					"default_source", "mode", "invert_source", "clamp_result"),
			&LoomKernels::attribute_noise);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("filter_streams", "streams", "indices", "storage", "canonical"), &LoomKernels::filter_streams);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("share_streams", "streams", "storage", "canonical", "array_types"), &LoomKernels::share_streams);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("rows_touched", "centers_a", "sizes_a", "centers_b", "sizes_b", "return_hit"), &LoomKernels::rows_touched);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("merge_streams", "stream_tables", "storage", "canonical"), &LoomKernels::merge_streams);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("sample_heightfield_grid", "query"), &LoomKernels::sample_heightfield_grid);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("settle_on_heightfield", "surface", "positions", "rotations", "sizes", "footprint", "follow", "steepest", "sink", "discard"),
			&LoomKernels::settle_on_heightfield);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("world_reach_signature", "source", "radius", "level", "world", "x0", "x1", "z0", "z1", "signature"),
			&LoomKernels::world_reach_signature);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("rows_owned", "positions", "min", "max"), &LoomKernels::rows_owned);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("world_cells_near", "source", "radius", "level", "world", "x0", "x1", "z0", "z1", "wanted", "wanted_by", "source_index", "margin"),
			&LoomKernels::world_cells_near);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("pick_weighted_entries", "seeds", "positions", "count", "node_seed", "weights", "total"), &LoomKernels::pick_weighted_entries);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("group_rows", "picks", "group_of_pick"), &LoomKernels::group_rows);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("normal_to_density", "normals", "densities", "count", "compare", "offset", "strength", "mode"), &LoomKernels::normal_to_density);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("set_thread_limit", "limit"), &LoomKernels::set_thread_limit);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("get_thread_limit"), &LoomKernels::get_thread_limit);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("grid_positions", "count_x", "count_y", "count_z", "placement", "spacing"), &LoomKernels::grid_positions);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("descending_order", "ascending", "keys"), &LoomKernels::descending_order);
	ClassDB::bind_static_method("LoomKernels", D_METHOD("index_range", "count"), &LoomKernels::index_range);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("evaluate_expression", "text", "symbols", "values", "first_column", "count", "existing_type"),
			&LoomKernels::evaluate_expression);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("split_by_range", "container", "data_type", "count", "range_min", "range_max",
					"inclusive_min", "inclusive_max", "use_absolute_value"),
			&LoomKernels::split_by_range);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("split_by_condition", "values_a", "type_a", "values_b", "type_b", "count", "condition", "threshold"),
			&LoomKernels::split_by_condition);
}

PackedInt32Array LoomKernels::point_seed_stream(const PackedVector3Array &p_positions, int64_t p_node_seed) {
	PackedInt32Array seeds;
	const int64_t count = p_positions.size();
	seeds.resize(count);
	if (count > 0) {
		const Vector3 *positions = p_positions.ptr();
		int32_t *out = seeds.ptrw();
		for (int64_t i = 0; i < count; i++) {
			out[i] = (int32_t)point_seed(positions[i], p_node_seed);
		}
	}
	return seeds;
}

int64_t LoomKernels::first_non_finite(const PackedVector3Array &p_positions) {
	const int64_t count = p_positions.size();
	const Vector3 *positions = p_positions.ptr();
	for (int64_t i = 0; i < count; i++) {
		const Vector3 &p = positions[i];
		if (!(std::isfinite(p.x) && std::isfinite(p.y) && std::isfinite(p.z))) {
			return i;
		}
	}
	return -1;
}

PackedVector3Array LoomKernels::safe_sizes(const PackedVector3Array &p_sizes) {
	PackedVector3Array sizes = p_sizes;
	const int64_t count = sizes.size();
	if (count == 0) {
		return sizes;
	}
	Vector3 *out = sizes.ptrw();
	for (int64_t i = 0; i < count; i++) {
		Vector3 s = out[i];
		if (!(std::isfinite(s.x) && std::isfinite(s.y) && std::isfinite(s.z))) {
			s = Vector3(1, 1, 1);
		}
		s = Vector3(std::fabs(s.x), std::fabs(s.y), std::fabs(s.z));
		// is_zero_approx() on the component read as a double.
		if ((double)s.x < 0.00001) {
			s.x = (real_t)0.0001;
		}
		if ((double)s.y < 0.00001) {
			s.y = (real_t)0.0001;
		}
		if ((double)s.z < 0.00001) {
			s.z = (real_t)0.0001;
		}
		out[i] = s;
	}
	return sizes;
}

bool LoomKernels::strictly_increasing_below(const PackedInt32Array &p_indices, int64_t p_limit) {
	const int64_t count = p_indices.size();
	const int32_t *indices = p_indices.ptr();
	int64_t previous = -1;
	for (int64_t i = 0; i < count; i++) {
		const int64_t value = indices[i];
		if (value <= previous || value >= p_limit) {
			return false;
		}
		previous = value;
	}
	return true;
}

Array LoomKernels::scatter_in_boxes(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes,
		const PackedVector3Array &p_eulers, int64_t p_per_box, int64_t p_seed) {
	const int64_t boxes = p_centers.size();
	if (p_sizes.size() != boxes || p_eulers.size() != boxes || p_per_box < 0) {
		return Array();
	}
	const int64_t total = boxes * p_per_box;
	PackedVector3Array positions;
	PackedVector3Array rotations;
	positions.resize(total);
	rotations.resize(total);
	if (total > 0) {
		const Vector3 *centers = p_centers.ptr();
		const Vector3 *sizes = p_sizes.ptr();
		const Vector3 *eulers = p_eulers.ptr();
		Vector3 *out_positions = positions.ptrw();
		Vector3 *out_rotations = rotations.ptrw();
		Pcg32 generator;
		generator.seed((uint64_t)p_seed);
		int64_t at = 0;
		for (int64_t box = 0; box < boxes; box++) {
			const Vector3 origin = centers[box];
			const Vector3 euler = eulers[box];
			const Basis orientation = Basis::from_euler(radians_of(euler));
			const Vector3 reach = sizes[box] * (real_t)0.5;
			for (int64_t n = 0; n < p_per_box; n++) {
				const real_t rx = randf_range(generator, -reach.x, reach.x);
				const real_t ry = randf_range(generator, -reach.y, reach.y);
				const real_t rz = randf_range(generator, -reach.z, reach.z);
				out_positions[at] = origin + orientation.xform(Vector3(rx, ry, rz));
				out_rotations[at] = euler;
				at++;
			}
		}
	}
	Array result;
	result.push_back(positions);
	result.push_back(rotations);
	return result;
}

namespace {

// Plastic-number steps of the two-dimensional low-discrepancy sequence.
const double PLASTIC = 1.32471795724474602596;
const double STEP_U = 1.0 / PLASTIC;
const double STEP_V = 1.0 / (PLASTIC * PLASTIC);

// Entry `p_number` of the sequence in the XZ plane of the unit cube. GDScript
// stores the raw value in a Vector2 (32-bit) before taking its fraction.
inline Vector3 sequence_entry(int64_t p_number, double p_shift) {
	const float raw_u = (float)(p_shift + STEP_U * (double)p_number);
	const float raw_v = (float)(p_shift + STEP_V * (double)p_number);
	const float u = (float)((double)raw_u - std::floor((double)raw_u));
	const float v = (float)((double)raw_v - std::floor((double)raw_v));
	return Vector3(u, 0, v);
}

inline bool same_length(const PackedVector3Array &p_a, const PackedVector3Array &p_b, const PackedVector3Array &p_c) {
	return p_a.size() == p_b.size() && p_a.size() == p_c.size();
}

} // namespace

Array LoomKernels::sample_sequence(const PackedVector3Array &p_centers, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_rooms, int64_t p_per_region, double p_shift, bool p_flat,
		const PackedInt64Array &p_group_sizes, int64_t p_rng_state) {
	if (!same_length(p_centers, p_eulers, p_rooms) || p_per_region < 0) {
		return Array();
	}
	const int64_t regions = p_centers.size();
	const int64_t total = regions * p_per_region;
	const bool write_groups = p_group_sizes.size() > 0;

	PackedVector3Array positions;
	PackedVector3Array rotations;
	PackedInt32Array origins;
	PackedInt32Array groups;
	positions.resize(total);
	rotations.resize(total);
	origins.resize(total);
	if (write_groups) {
		groups.resize(total);
	}

	Pcg32 generator;
	generator.state = (uint64_t)p_rng_state;
	generator.inc = (Pcg32::DEFAULT_INC << 1u) | 1u;

	if (total > 0) {
		const Vector3 *centers = p_centers.ptr();
		const Vector3 *eulers = p_eulers.ptr();
		const Vector3 *rooms = p_rooms.ptr();
		const int64_t *group_sizes = p_group_sizes.ptr();
		const int64_t group_count = p_group_sizes.size();
		Vector3 *out_positions = positions.ptrw();
		Vector3 *out_rotations = rotations.ptrw();
		int32_t *out_origins = origins.ptrw();
		int32_t *out_groups = write_groups ? groups.ptrw() : nullptr;

		// The flat sequence is the same for every region.
		std::vector<Vector3> flat_entries;
		if (p_flat) {
			flat_entries.resize((size_t)p_per_region);
			for (int64_t number = 0; number < p_per_region; number++) {
				flat_entries[(size_t)number] = sequence_entry(number, p_shift);
			}
		}

		int64_t cursor = 0;
		for (int64_t region = 0; region < regions; region++) {
			const Vector3 euler = eulers[region];
			const Vector3 room = rooms[region];
			const Basis basis = Basis::from_euler(radians_of(euler));
			const Vector3 origin = centers[region];
			Vector3 corner = -room * (real_t)0.5;
			if (p_flat) {
				corner.y = 0;
			}
			int64_t group = 0;
			int64_t group_end = write_groups ? group_sizes[0] : 0;
			for (int64_t number = 0; number < p_per_region; number++) {
				Vector3 in_cube;
				if (p_flat) {
					in_cube = flat_entries[(size_t)number];
				} else {
					in_cube = sequence_entry(number, p_shift);
					in_cube.y = generator.randf();
				}
				out_positions[cursor] = xform(basis, origin, in_cube * room + corner);
				out_rotations[cursor] = euler;
				out_origins[cursor] = (int32_t)region;
				if (write_groups) {
					while (number >= group_end && group + 1 < group_count) {
						group++;
						group_end += group_sizes[group];
					}
					out_groups[cursor] = (int32_t)group;
				}
				cursor++;
			}
		}
	}

	Array result;
	result.push_back(positions);
	result.push_back(rotations);
	result.push_back(origins);
	result.push_back(groups);
	result.push_back((int64_t)generator.state);
	return result;
}

Array LoomKernels::sample_grid(const PackedVector3Array &p_centers, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_rooms, double p_spacing, int64_t p_cap_x, int64_t p_cap_y, int64_t p_cap_z) {
	if (!same_length(p_centers, p_eulers, p_rooms) || !(p_spacing > 0.0) || p_cap_x < 0 || p_cap_y < 0 || p_cap_z < 0) {
		return Array();
	}
	const int64_t regions = p_centers.size();
	const Vector3 *centers = p_centers.ptr();
	const Vector3 *eulers = p_eulers.ptr();
	const Vector3 *rooms = p_rooms.ptr();
	const Vector3 pitch = Vector3(1, 1, 1) * (real_t)p_spacing;

	// Counts per region first, so the outputs are allocated once.
	std::vector<int64_t> counts((size_t)regions * 3);
	int64_t total = 0;
	for (int64_t region = 0; region < regions; region++) {
		const Vector3 room = rooms[region];
		const int64_t columns = MIN(MAX((int64_t)1, (int64_t)((double)room.x / p_spacing)), p_cap_x);
		const int64_t layers = MIN(MAX((int64_t)1, (int64_t)((double)room.y / p_spacing)), p_cap_y);
		const int64_t rows = MIN(MAX((int64_t)1, (int64_t)((double)room.z / p_spacing)), p_cap_z);
		counts[(size_t)region * 3] = columns;
		counts[(size_t)region * 3 + 1] = layers;
		counts[(size_t)region * 3 + 2] = rows;
		total += columns * layers * rows;
	}

	PackedVector3Array positions;
	PackedVector3Array rotations;
	PackedInt32Array origins;
	positions.resize(total);
	rotations.resize(total);
	origins.resize(total);
	if (total > 0) {
		Vector3 *out_positions = positions.ptrw();
		Vector3 *out_rotations = rotations.ptrw();
		int32_t *out_origins = origins.ptrw();
		int64_t cursor = 0;
		for (int64_t region = 0; region < regions; region++) {
			const int64_t columns = counts[(size_t)region * 3];
			const int64_t layers = counts[(size_t)region * 3 + 1];
			const int64_t rows = counts[(size_t)region * 3 + 2];
			const Vector3 euler = eulers[region];
			const Basis basis = Basis::from_euler(radians_of(euler));
			const Vector3 origin = centers[region];
			// Counting from the middle keeps the grid centred for even counts too.
			const Vector3 middle((real_t)((double)(columns - 1) * 0.5), (real_t)((double)(layers - 1) * 0.5), (real_t)((double)(rows - 1) * 0.5));
			for (int64_t row = 0; row < rows; row++) {
				for (int64_t layer = 0; layer < layers; layer++) {
					for (int64_t column = 0; column < columns; column++) {
						const Vector3 step(
								(real_t)((double)column - (double)middle.x),
								(real_t)((double)layer - (double)middle.y),
								(real_t)((double)row - (double)middle.z));
						out_positions[cursor] = xform(basis, origin, step * pitch);
						out_rotations[cursor] = euler;
						out_origins[cursor] = (int32_t)region;
						cursor++;
					}
				}
			}
		}
	}

	Array result;
	result.push_back(positions);
	result.push_back(rotations);
	result.push_back(origins);
	return result;
}

Array LoomKernels::sample_noise(const PackedVector3Array &p_centers, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_rooms, const PackedFloat64Array &p_table, int64_t p_tries, int64_t p_node_seed,
		const Vector3 &p_point_scale, bool p_scale_with_region) {
	const int64_t entry_count = p_table.size() / 2;
	if (!same_length(p_centers, p_eulers, p_rooms) || entry_count <= 0) {
		return Array();
	}
	const int64_t regions = p_centers.size();
	const int64_t tries = MAX((int64_t)0, p_tries);
	const Vector3 *centers = p_centers.ptr();
	const Vector3 *eulers = p_eulers.ptr();
	const Vector3 *rooms = p_rooms.ptr();
	const double *table = p_table.ptr();

	std::vector<Vector3> positions;
	std::vector<Vector3> rotations;
	std::vector<Vector3> scales;
	std::vector<int32_t> origins;
	for (int64_t region = 0; region < regions; region++) {
		const Vector3 euler = eulers[region];
		const Vector3 room = rooms[region];
		const Basis basis = Basis::from_euler(radians_of(euler));
		const Vector3 origin = centers[region];
		// The square pattern is stretched over the longer side of the region and
		// whatever falls outside the shorter side is dropped.
		const double side = MAX((double)room.x, (double)room.z);
		const Vector3 stretch((real_t)side, 1, (real_t)side);
		const double reach_x = MIN((double)room.x, side) * 0.5;
		const double reach_z = MIN((double)room.z, side) * 0.5;
		const Vector3 region_scale = p_scale_with_region ? p_point_scale * room : p_point_scale;
		// posmod( node_seed + region * 256, entry_count )
		int64_t first_entry = (p_node_seed + region * 256) % entry_count;
		if (first_entry < 0) {
			first_entry += entry_count;
		}
		for (int64_t number = 0; number < tries; number++) {
			const int64_t entry = (number + first_entry) % entry_count;
			const Vector3 spot = Vector3((real_t)(table[entry * 2] - 0.5), 0, (real_t)(table[entry * 2 + 1] - 0.5)) * stretch;
			if (std::fabs((double)spot.x) > reach_x || std::fabs((double)spot.z) > reach_z) {
				continue;
			}
			positions.push_back(xform(basis, origin, spot));
			rotations.push_back(euler);
			scales.push_back(region_scale);
			origins.push_back((int32_t)region);
		}
	}

	const int64_t total = (int64_t)positions.size();
	PackedVector3Array out_positions;
	PackedVector3Array out_rotations;
	PackedVector3Array out_scales;
	PackedInt32Array out_origins;
	out_positions.resize(total);
	out_rotations.resize(total);
	out_scales.resize(total);
	out_origins.resize(total);
	if (total > 0) {
		std::copy(positions.begin(), positions.end(), out_positions.ptrw());
		std::copy(rotations.begin(), rotations.end(), out_rotations.ptrw());
		std::copy(scales.begin(), scales.end(), out_scales.ptrw());
		std::copy(origins.begin(), origins.end(), out_origins.ptrw());
	}
	Array result;
	result.push_back(out_positions);
	result.push_back(out_rotations);
	result.push_back(out_scales);
	result.push_back(out_origins);
	return result;
}

Variant LoomKernels::pick(const Variant &p_source, const PackedInt32Array &p_picks) {
	switch (p_source.get_type()) {
		case Variant::PACKED_VECTOR3_ARRAY:
			return pick_from<PackedVector3Array>(p_source, p_picks);
		case Variant::PACKED_FLOAT32_ARRAY:
			return pick_from<PackedFloat32Array>(p_source, p_picks);
		case Variant::PACKED_INT32_ARRAY:
			return pick_from<PackedInt32Array>(p_source, p_picks);
		case Variant::PACKED_COLOR_ARRAY:
			return pick_from<PackedColorArray>(p_source, p_picks);
		case Variant::PACKED_STRING_ARRAY:
			return pick_from<PackedStringArray>(p_source, p_picks);
		case Variant::PACKED_BYTE_ARRAY:
			return pick_from<PackedByteArray>(p_source, p_picks);
		case Variant::PACKED_VECTOR4_ARRAY:
			return pick_from<PackedVector4Array>(p_source, p_picks);
		case Variant::PACKED_VECTOR2_ARRAY:
			return pick_from<PackedVector2Array>(p_source, p_picks);
		case Variant::PACKED_INT64_ARRAY:
			return pick_from<PackedInt64Array>(p_source, p_picks);
		case Variant::PACKED_FLOAT64_ARRAY:
			return pick_from<PackedFloat64Array>(p_source, p_picks);
		default:
			return Variant();
	}
}

Array LoomKernels::split_by_range(const Variant &p_container, int64_t p_data_type, int64_t p_count,
		double p_range_min, double p_range_max, bool p_inclusive_min, bool p_inclusive_max, bool p_use_absolute_value) {
	std::vector<double> values;
	if (p_count < 0 || !doubles_of(p_container, p_data_type, p_count, false, true, values)) {
		return Array();
	}
	const double *v = values.data();
	return split_indices(p_count, [=](int64_t i) {
		const double value = p_use_absolute_value ? std::fabs(v[i]) : v[i];
		if (!(p_inclusive_min ? value >= p_range_min : value > p_range_min)) {
			return false;
		}
		return p_inclusive_max ? value <= p_range_max : value < p_range_max;
	});
}

Array LoomKernels::split_by_condition(const Variant &p_values_a, int64_t p_type_a, const Variant &p_values_b, int64_t p_type_b,
		int64_t p_count, int64_t p_condition, double p_threshold) {
	std::vector<double> values_a;
	std::vector<double> values_b;
	if (p_count < 0 || !doubles_of(p_values_a, p_type_a, p_count, true, false, values_a) ||
			!doubles_of(p_values_b, p_type_b, p_count, true, false, values_b)) {
		return Array();
	}
	const double *a = values_a.data();
	const double *b = values_b.data();
	switch (p_condition) {
		case EQUAL:
			return split_indices(p_count, [=](int64_t i) { return a[i] == b[i]; });
		case NOT_EQUAL:
			return split_indices(p_count, [=](int64_t i) { return a[i] != b[i]; });
		case GREATER:
			return split_indices(p_count, [=](int64_t i) { return a[i] > b[i]; });
		case GREATER_OR_EQUAL:
			return split_indices(p_count, [=](int64_t i) { return a[i] >= b[i]; });
		case LESS:
			return split_indices(p_count, [=](int64_t i) { return a[i] < b[i]; });
		case LESS_OR_EQUAL:
			return split_indices(p_count, [=](int64_t i) { return a[i] <= b[i]; });
		case ALMOST_EQUAL:
			return split_indices(p_count, [=](int64_t i) { return std::fabs(a[i] - b[i]) < p_threshold; });
		case LOGICAL_AND:
			return split_indices(p_count, [=](int64_t i) { return a[i] != 0.0 && b[i] != 0.0; });
		case LOGICAL_OR:
			return split_indices(p_count, [=](int64_t i) { return a[i] != 0.0 || b[i] != 0.0; });
		case LOGICAL_XOR:
			return split_indices(p_count, [=](int64_t i) { return (a[i] != 0.0) != (b[i] != 0.0); });
		default:
			return split_indices(p_count, [](int64_t) { return false; });
	}
}

PackedInt64Array LoomKernels::point_seeds(const PackedVector3Array &p_positions, int64_t p_node_seed) {
	PackedInt64Array seeds;
	const int64_t count = p_positions.size();
	seeds.resize(count);
	const Vector3 *positions = p_positions.ptr();
	int64_t *out = seeds.ptrw();
	for (int64_t i = 0; i < count; i++) {
		out[i] = point_seed(positions[i], p_node_seed);
	}
	return seeds;
}

Array LoomKernels::transform_points(
		const PackedVector3Array &p_positions,
		const PackedVector3Array &p_rotations,
		const PackedVector3Array &p_sizes,
		const PackedInt32Array &p_point_seeds,
		int64_t p_node_seed,
		const Vector3 &p_offset_low, const Vector3 &p_offset_high,
		const Vector3 &p_turn_low, const Vector3 &p_turn_high,
		const Vector3 &p_scale_low, const Vector3 &p_scale_high,
		bool p_uniform_scale, bool p_turn_in_point_space) {
	PackedVector3Array out_positions = p_positions;
	PackedVector3Array out_rotations = p_rotations;
	PackedVector3Array out_sizes = p_sizes;
	Array result;
	result.resize(3);

	const int64_t count = out_positions.size();
	ERR_FAIL_COND_V_MSG(out_rotations.size() != count || out_sizes.size() != count, result,
			"transform_points: positions, rotations and sizes must have the same length.");

	if (count > 0) {
		Vector3 *positions = out_positions.ptrw();
		Vector3 *rotations = out_rotations.ptrw();
		Vector3 *sizes = out_sizes.ptrw();

		const int64_t held = p_point_seeds.size();
		const int32_t *point_seeds = p_point_seeds.ptr();

		const Vector3 offset_span = p_offset_high - p_offset_low;
		const Vector3 turn_span = p_turn_high - p_turn_low;
		const Vector3 scale_span = p_scale_high - p_scale_low;
		// Uniform scale reads the X range only, and GDScript keeps both numbers
		// as doubles.
		const double uniform_low = (double)p_scale_low.x;
		const double uniform_span = (double)p_scale_high.x - (double)p_scale_low.x;

		for_each_range(count, [&](int64_t p_first, int64_t p_end) {
		Pcg32 generator;
		for (int64_t i = p_first; i < p_end; i++) {
			int64_t seed;
			if (held == count) {
				seed = (int64_t)point_seeds[i] ^ p_node_seed;
			} else if (held == 1) {
				seed = (int64_t)point_seeds[0] ^ p_node_seed;
			} else {
				seed = point_seed(positions[i], p_node_seed);
			}
			generator.seed((uint64_t)seed);

			// Fixed draw order: three for the offset, three for the rotation,
			// then one or three for the scale.
			const real_t tx = generator.randf();
			const real_t ty = generator.randf();
			const real_t tz = generator.randf();
			const real_t rx = generator.randf();
			const real_t ry = generator.randf();
			const real_t rz = generator.randf();

			const Basis frame = Basis::from_euler(radians_of(rotations[i]));
			positions[i] += frame.xform(p_offset_low + offset_span * Vector3(tx, ty, tz));

			const Vector3 turn = p_turn_low + turn_span * Vector3(rx, ry, rz);
			if (p_turn_in_point_space) {
				const Basis turned = frame * Basis::from_euler(radians_of(turn));
				rotations[i] = degrees_of(euler_yxz_of(turned));
			} else {
				rotations[i] += turn;
			}

			if (p_uniform_scale) {
				sizes[i] *= (real_t)(uniform_low + uniform_span * (double)generator.randf());
			} else {
				const real_t sx = generator.randf();
				const real_t sy = generator.randf();
				const real_t sz = generator.randf();
				sizes[i] *= p_scale_low + scale_span * Vector3(sx, sy, sz);
			}
		}
		});
	}

	result[0] = out_positions;
	result[1] = out_rotations;
	result[2] = out_sizes;
	return result;
}

// --- Point Offsets ---------------------------------------------------------------

Variant LoomKernels::repeat_each(const Variant &p_source, int64_t p_count, int64_t p_repeats) {
	switch (p_source.get_type()) {
		case Variant::PACKED_VECTOR3_ARRAY:
			return repeat_from<PackedVector3Array>(p_source, p_count, p_repeats);
		case Variant::PACKED_FLOAT32_ARRAY:
			return repeat_from<PackedFloat32Array>(p_source, p_count, p_repeats);
		case Variant::PACKED_INT32_ARRAY:
			return repeat_from<PackedInt32Array>(p_source, p_count, p_repeats);
		case Variant::PACKED_COLOR_ARRAY:
			return repeat_from<PackedColorArray>(p_source, p_count, p_repeats);
		case Variant::PACKED_STRING_ARRAY:
			return repeat_from<PackedStringArray>(p_source, p_count, p_repeats);
		case Variant::PACKED_BYTE_ARRAY:
			return repeat_from<PackedByteArray>(p_source, p_count, p_repeats);
		case Variant::PACKED_VECTOR4_ARRAY:
			return repeat_from<PackedVector4Array>(p_source, p_count, p_repeats);
		case Variant::PACKED_VECTOR2_ARRAY:
			return repeat_from<PackedVector2Array>(p_source, p_count, p_repeats);
		case Variant::PACKED_INT64_ARRAY:
			return repeat_from<PackedInt64Array>(p_source, p_count, p_repeats);
		case Variant::PACKED_FLOAT64_ARRAY:
			return repeat_from<PackedFloat64Array>(p_source, p_count, p_repeats);
		default:
			return Variant();
	}
}

Array LoomKernels::point_offsets(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_sizes, const PackedVector3Array &p_offsets, const PackedVector3Array &p_turns,
		const PackedVector3Array &p_extents, bool p_local_space, bool p_combine_rotation, bool p_scale_offsets,
		bool p_inherit_size) {
	const int64_t anchors = p_positions.size();
	const int64_t pattern = p_offsets.size();
	if (p_eulers.size() != anchors || p_sizes.size() != anchors || p_turns.size() != pattern || p_extents.size() != pattern) {
		return Array();
	}
	PackedVector3Array out_positions;
	PackedVector3Array out_rotations;
	PackedVector3Array out_sizes;
	out_positions.resize(anchors * pattern);
	out_rotations.resize(anchors * pattern);
	out_sizes.resize(anchors * pattern);
	if (anchors * pattern > 0) {
		const Vector3 *positions = p_positions.ptr();
		const Vector3 *eulers = p_eulers.ptr();
		const Vector3 *sizes = p_sizes.ptr();
		const Vector3 *offsets = p_offsets.ptr();
		const Vector3 *turns = p_turns.ptr();
		const Vector3 *extents = p_extents.ptr();
		Vector3 *to_positions = out_positions.ptrw();
		Vector3 *to_rotations = out_rotations.ptrw();
		Vector3 *to_sizes = out_sizes.ptrw();

		std::vector<Basis> turn_bases((size_t)pattern);
		for (int64_t k = 0; k < pattern; k++) {
			turn_bases[(size_t)k] = Basis::from_euler(radians_of(turns[k]));
		}
		for_each_range(anchors, [&](int64_t p_first, int64_t p_end) {
		int64_t child = p_first * pattern;
		for (int64_t a = p_first; a < p_end; a++) {
			const Basis frame = Basis::from_euler(radians_of(eulers[a]));
			const Vector3 size = sizes[a];
			for (int64_t k = 0; k < pattern; k++, child++) {
				const Vector3 reach = p_scale_offsets ? offsets[k] * size : offsets[k];
				to_positions[child] = positions[a] + (p_local_space ? frame.xform(reach) : reach);
				if (p_combine_rotation) {
					to_rotations[child] = degrees_of(euler_yxz_of(frame * turn_bases[(size_t)k]));
				} else {
					to_rotations[child] = eulers[a] + turns[k];
				}
				to_sizes[child] = p_inherit_size ? size * extents[k] : extents[k];
			}
		}
		});
	}
	Array result;
	result.push_back(out_positions);
	result.push_back(out_rotations);
	result.push_back(out_sizes);
	return result;
}

Array LoomKernels::point_offset_indices(int64_t p_anchors, int64_t p_pattern) {
	PackedInt32Array parents;
	PackedInt32Array slots;
	const int64_t total = (p_anchors > 0 && p_pattern > 0) ? p_anchors * p_pattern : 0;
	parents.resize(total);
	slots.resize(total);
	if (total > 0) {
		int32_t *to_parents = parents.ptrw();
		int32_t *to_slots = slots.ptrw();
		int64_t child = 0;
		for (int64_t a = 0; a < p_anchors; a++) {
			for (int64_t k = 0; k < p_pattern; k++, child++) {
				to_parents[child] = (int32_t)a;
				to_slots[child] = (int32_t)k;
			}
		}
	}
	Array result;
	result.push_back(parents);
	result.push_back(slots);
	return result;
}

PackedStringArray LoomKernels::tile_strings(const PackedStringArray &p_values, int64_t p_times) {
	PackedStringArray tiled;
	const int64_t held = p_values.size();
	const int64_t total = (p_times > 0) ? held * p_times : 0;
	tiled.resize(total);
	if (total > 0) {
		const String *from = p_values.ptr();
		String *to = tiled.ptrw();
		int64_t at = 0;
		for (int64_t n = 0; n < p_times; n++) {
			for (int64_t k = 0; k < held; k++) {
				to[at++] = from[k];
			}
		}
	}
	return tiled;
}

// --- Copy ------------------------------------------------------------------------

PackedInt32Array LoomKernels::copy_source_picks(int64_t p_targets, int64_t p_sources, bool p_random,
		const PackedInt32Array &p_seeds, bool p_use_seeds, int64_t p_node_seed) {
	PackedInt32Array picks;
	if (p_targets <= 0 || p_sources <= 0 || p_sources > 0x7fffffff || (p_random && p_use_seeds && p_seeds.size() < p_targets)) {
		return picks;
	}
	picks.resize(p_targets);
	int32_t *to = picks.ptrw();
	if (!p_random) {
		for (int64_t i = 0; i < p_targets; i++) {
			to[i] = (int32_t)(i % p_sources);
		}
		return picks;
	}
	const int32_t *seeds = p_seeds.ptr();
	Pcg32 generator;
	for (int64_t i = 0; i < p_targets; i++) {
		// The generator is seeded for every target, as in the script, though a
		// single source needs no draw.
		const uint64_t seed = p_use_seeds
				? (uint64_t)((int64_t)seeds[i] ^ p_node_seed)
				: (uint64_t)p_node_seed + (uint64_t)i * 7919u;
		if (p_sources == 1) {
			to[i] = 0;
			continue;
		}
		generator.seed(seed);
		to[i] = (int32_t)bounded_rand(generator, (uint32_t)p_sources);
	}
	return picks;
}

Array LoomKernels::place_copies(const PackedVector3Array &p_source_positions, const PackedVector3Array &p_source_eulers,
		const PackedVector3Array &p_source_sizes, const PackedVector4Array &p_source_quats,
		const PackedVector3Array &p_target_positions, const PackedVector3Array &p_target_eulers,
		const PackedVector3Array &p_target_sizes, const PackedVector4Array &p_target_quats,
		const PackedInt32Array &p_picks, bool p_combine, const PackedVector3Array &p_picked_sizes,
		bool p_inherit_target_scale) {
	const int64_t sources = p_source_positions.size();
	const int64_t targets = p_picks.size();
	const bool source_quats = !p_source_quats.is_empty();
	const bool target_quats = !p_target_quats.is_empty();
	if (p_source_sizes.size() != sources || (source_quats ? p_source_quats.size() : p_source_eulers.size()) != sources) {
		return Array();
	}
	if (p_target_positions.size() != targets || p_target_sizes.size() != targets || p_picked_sizes.size() != targets ||
			(target_quats ? p_target_quats.size() : p_target_eulers.size()) != targets) {
		return Array();
	}
	const int32_t *picks = p_picks.ptr();
	for (int64_t i = 0; i < targets; i++) {
		if (picks[i] < 0 || picks[i] >= sources) {
			return Array();
		}
	}
	PackedVector3Array out_positions;
	PackedVector3Array out_rotations;
	PackedVector3Array out_sizes = p_inherit_target_scale ? p_target_sizes : p_picked_sizes;
	out_positions.resize(targets);
	out_rotations.resize(targets);
	if (targets > 0) {
		const Vector3 *source_positions = p_source_positions.ptr();
		const Vector3 *source_eulers = p_source_eulers.ptr();
		const Vector3 *source_sizes = p_source_sizes.ptr();
		const Vector4 *source_q = source_quats ? p_source_quats.ptr() : nullptr;
		const Vector3 *target_positions = p_target_positions.ptr();
		const Vector3 *target_eulers = p_target_eulers.ptr();
		const Vector3 *target_sizes = p_target_sizes.ptr();
		const Vector4 *target_q = target_quats ? p_target_quats.ptr() : nullptr;
		Vector3 *to_positions = out_positions.ptrw();
		Vector3 *to_rotations = out_rotations.ptrw();
		for_each_range(targets, [&](int64_t p_first, int64_t p_end) {
		for (int64_t i = p_first; i < p_end; i++) {
			const Basis target_basis = point_basis(target_eulers, target_q, target_sizes, i);
			if (p_combine) {
				const int64_t s = picks[i];
				const Basis source_basis = point_basis(source_eulers, source_q, source_sizes, s);
				to_positions[i] = xform(target_basis, target_positions[i], source_positions[s]);
				to_rotations[i] = degrees_of(euler_yxz_of(target_basis * source_basis));
			} else {
				to_positions[i] = target_positions[i];
				to_rotations[i] = degrees_of(euler_yxz_of(target_basis));
			}
		}
		});
	}
	Array result;
	result.push_back(out_positions);
	result.push_back(out_rotations);
	result.push_back(out_sizes);
	return result;
}

Array LoomKernels::offset_copies(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_sizes, const PackedVector4Array &p_quats, const Array &p_offsets,
		const PackedVector4Array &p_turns, bool p_write_eulers, bool p_write_quats) {
	const int64_t per_copy = p_positions.size();
	const int64_t copies = p_offsets.size();
	const bool use_quats = !p_quats.is_empty();
	if (p_sizes.size() != per_copy || (use_quats ? p_quats.size() : p_eulers.size()) != per_copy) {
		return Array();
	}
	if (p_write_quats && (!use_quats || p_turns.size() != copies)) {
		return Array();
	}
	std::vector<Transform3D> offsets((size_t)copies);
	for (int64_t n = 0; n < copies; n++) {
		const Variant offset = p_offsets[n];
		if (offset.get_type() != Variant::TRANSFORM3D) {
			return Array();
		}
		offsets[(size_t)n] = offset;
	}
	PackedVector3Array out_positions;
	PackedVector3Array out_eulers;
	PackedVector4Array out_quats;
	out_positions.resize(per_copy * copies);
	if (p_write_eulers) {
		out_eulers.resize(per_copy * copies);
	}
	if (p_write_quats) {
		out_quats.resize(per_copy * copies);
	}
	if (per_copy * copies > 0) {
		const Vector3 *positions = p_positions.ptr();
		const Vector3 *eulers = p_eulers.ptr();
		const Vector3 *sizes = p_sizes.ptr();
		const Vector4 *quats = use_quats ? p_quats.ptr() : nullptr;
		const Vector4 *turns = p_write_quats ? p_turns.ptr() : nullptr;
		Vector3 *to_positions = out_positions.ptrw();
		Vector3 *to_eulers = p_write_eulers ? out_eulers.ptrw() : nullptr;
		Vector4 *to_quats = p_write_quats ? out_quats.ptrw() : nullptr;
		for (int64_t j = 0; j < per_copy; j++) {
			const Basis placed = point_basis(eulers, quats, sizes, j);
			Quaternion facing;
			if (p_write_quats) {
				facing = Quaternion(quats[j].x, quats[j].y, quats[j].z, quats[j].w);
			}
			int64_t at = j;
			for (int64_t n = 0; n < copies; n++, at += per_copy) {
				const Transform3D &offset = offsets[(size_t)n];
				to_positions[at] = xform(placed, positions[j], offset.origin);
				if (p_write_eulers) {
					to_eulers[at] = degrees_of(euler_yxz_of(placed * offset.basis));
				}
				if (p_write_quats) {
					const Quaternion turned = facing * Quaternion(turns[n].x, turns[n].y, turns[n].z, turns[n].w);
					to_quats[at] = Vector4(turned.x, turned.y, turned.z, turned.w);
				}
			}
		}
	}
	Array result;
	result.push_back(out_positions);
	result.push_back(out_eulers);
	result.push_back(out_quats);
	return result;
}

PackedInt32Array LoomKernels::block_ids(int64_t p_blocks, int64_t p_length) {
	PackedInt32Array ids;
	const int64_t total = (p_blocks > 0 && p_length > 0) ? p_blocks * p_length : 0;
	ids.resize(total);
	if (total > 0) {
		int32_t *to = ids.ptrw();
		int64_t at = 0;
		for (int64_t n = 0; n < p_blocks; n++) {
			for (int64_t k = 0; k < p_length; k++) {
				to[at++] = (int32_t)n;
			}
		}
	}
	return ids;
}

PackedInt32Array LoomKernels::index_range(int64_t p_count) {
	PackedInt32Array indices;
	if (p_count > 0) {
		indices.resize(p_count);
		int32_t *to = indices.ptrw();
		for (int64_t i = 0; i < p_count; i++) {
			to[i] = (int32_t)i;
		}
	}
	return indices;
}

// --- Transform reads -------------------------------------------------------------

Variant LoomKernels::point_transforms(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_sizes, const PackedVector4Array &p_quats, const PackedInt32Array &p_picks, bool p_all) {
	const int64_t held = p_positions.size();
	const bool use_quats = !p_quats.is_empty();
	if (p_sizes.size() != held || (use_quats ? p_quats.size() : p_eulers.size()) != held) {
		return Variant();
	}
	const int64_t count = p_all ? held : p_picks.size();
	const int32_t *picks = p_picks.ptr();
	if (!p_all) {
		for (int64_t k = 0; k < count; k++) {
			if (picks[k] < 0 || picks[k] >= held) {
				return Variant();
			}
		}
	}
	TypedArray<Transform3D> transforms;
	transforms.resize(count);
	const Vector3 *positions = p_positions.ptr();
	const Vector3 *eulers = p_eulers.ptr();
	const Vector3 *sizes = p_sizes.ptr();
	const Vector4 *quats = use_quats ? p_quats.ptr() : nullptr;
	for (int64_t k = 0; k < count; k++) {
		const int64_t point = p_all ? k : picks[k];
		transforms[k] = Transform3D(point_basis(eulers, quats, sizes, point), positions[point]);
	}
	return transforms;
}

Variant LoomKernels::multimesh_transforms(const PackedVector3Array &p_positions, const PackedVector3Array &p_eulers,
		const PackedVector3Array &p_sizes, const PackedVector4Array &p_quats, const PackedInt32Array &p_picks) {
	const int64_t held = p_positions.size();
	const bool use_quats = !p_quats.is_empty();
	if (p_sizes.size() != held || (use_quats ? p_quats.size() : p_eulers.size()) != held) {
		return Variant();
	}
	const int64_t count = p_picks.size();
	const int32_t *picks = p_picks.ptr();
	for (int64_t k = 0; k < count; k++) {
		if (picks[k] < 0 || picks[k] >= held) {
			return Variant();
		}
	}
	PackedFloat32Array buffer;
	buffer.resize(count * 12);
	float *to = buffer.ptrw();
	const Vector3 *positions = p_positions.ptr();
	const Vector3 *eulers = p_eulers.ptr();
	const Vector3 *sizes = p_sizes.ptr();
	const Vector4 *quats = use_quats ? p_quats.ptr() : nullptr;
	for (int64_t k = 0; k < count; k++) {
		const int64_t point = picks[k];
		const Basis basis = point_basis(eulers, quats, sizes, point);
		const Vector3 &origin = positions[point];
		float *row = to + k * 12;
		for (int axis = 0; axis < 3; axis++) {
			row[axis * 4 + 0] = (float)basis.rows[axis][0];
			row[axis * 4 + 1] = (float)basis.rows[axis][1];
			row[axis * 4 + 2] = (float)basis.rows[axis][2];
			row[axis * 4 + 3] = (float)origin[axis];
		}
	}
	return buffer;
}

PackedVector3Array LoomKernels::eulers_of_quats(const PackedVector4Array &p_quats) {
	PackedVector3Array eulers;
	const int64_t count = p_quats.size();
	eulers.resize(count);
	if (count > 0) {
		const Vector4 *quats = p_quats.ptr();
		Vector3 *to = eulers.ptrw();
		for_each_range(count, [&](int64_t p_first, int64_t p_end) {
			for (int64_t i = p_first; i < p_end; i++) {
				const Vector4 &q = quats[i];
				to[i] = degrees_of(euler_yxz_of(Basis(Quaternion(q.x, q.y, q.z, q.w))));
			}
		});
	}
	return eulers;
}

// --- Bounds ----------------------------------------------------------------------

PackedVector3Array LoomKernels::spread_vectors(const PackedVector3Array &p_values, int64_t p_count) {
	PackedVector3Array spread;
	const int64_t held = p_values.size();
	if (p_count <= 0 || held < 1 || (held > 1 && held < p_count)) {
		return spread;
	}
	if (held > 1) {
		spread = p_values;
		spread.resize(p_count);
		return spread;
	}
	spread.resize(p_count);
	spread.fill(p_values[0]);
	return spread;
}

Array LoomKernels::symmetric_bounds(const PackedVector3Array &p_sizes, int64_t p_count) {
	const int64_t held = p_sizes.size();
	if (p_count < 0 || (held > 1 && held < p_count)) {
		return Array();
	}
	PackedVector3Array lows;
	PackedVector3Array highs;
	lows.resize(p_count);
	highs.resize(p_count);
	if (p_count > 0) {
		const Vector3 *sizes = p_sizes.ptr();
		Vector3 *to_lows = lows.ptrw();
		Vector3 *to_highs = highs.ptrw();
		const real_t half = (real_t)0.5;
		for (int64_t i = 0; i < p_count; i++) {
			const Vector3 size = held >= 1 ? sizes[held > 1 ? i : 0] : Vector3(1, 1, 1);
			const Vector3 reach(size.x * half, size.y * half, size.z * half);
			to_lows[i] = Vector3(-reach.x, -reach.y, -reach.z);
			to_highs[i] = reach;
		}
	}
	Array result;
	result.push_back(lows);
	result.push_back(highs);
	return result;
}

Array LoomKernels::bounds_boxes(const PackedVector3Array &p_positions, const PackedVector3Array &p_min, const PackedVector3Array &p_max) {
	const int64_t count = p_positions.size();
	const int64_t held = p_min.size();
	if (held < 1 || p_max.size() < std::min(held, std::max<int64_t>(count, 1))) {
		return Array();
	}
	PackedVector3Array centers;
	PackedVector3Array sizes;
	centers.resize(count);
	sizes.resize(count);
	if (count > 0) {
		const Vector3 *positions = p_positions.ptr();
		const Vector3 *lows = p_min.ptr();
		const Vector3 *highs = p_max.ptr();
		Vector3 *to_centers = centers.ptrw();
		Vector3 *to_sizes = sizes.ptrw();
		const real_t half = (real_t)0.5;
		for (int64_t i = 0; i < count; i++) {
			const int64_t at = i < held ? i : 0;
			const Vector3 &low = lows[at];
			const Vector3 &high = highs[at];
			to_centers[i] = Vector3(
					positions[i].x + (low.x + high.x) * half,
					positions[i].y + (low.y + high.y) * half,
					positions[i].z + (low.z + high.z) * half);
			to_sizes[i] = Vector3(std::fabs(high.x - low.x), std::fabs(high.y - low.y), std::fabs(high.z - low.z));
		}
	}
	Array result;
	result.push_back(centers);
	result.push_back(sizes);
	return result;
}

// --- Self Pruning, grid mode -----------------------------------------------------

namespace {

struct CellKey {
	int32_t x, y, z;
	bool operator==(const CellKey &p_other) const { return x == p_other.x && y == p_other.y && z == p_other.z; }
};

struct CellKeyHash {
	size_t operator()(const CellKey &p_key) const {
		uint64_t h = (uint64_t)(uint32_t)p_key.x * 0x9E3779B97F4A7C15ull;
		h ^= ((uint64_t)(uint32_t)p_key.y + 0x7F4A7C15u) * 0xC2B2AE3D27D4EB4Full + (h << 6) + (h >> 2);
		h ^= ((uint64_t)(uint32_t)p_key.z + 0x165667B1u) * 0x165667B19E3779F9ull + (h << 6) + (h >> 2);
		return (size_t)(h ^ (h >> 31));
	}
};

// int(round(value / cell)) as a Vector3i component: the 64-bit integer cut to
// 32 bits. False when the quotient has no 64-bit integer.
inline bool cell_coordinate(real_t p_value, double p_cell_size, int32_t &r_cell) {
	const double rounded = std::round((double)p_value / p_cell_size);
	if (!(rounded > -9.2e18 && rounded < 9.2e18)) {
		return false;
	}
	r_cell = (int32_t)(uint32_t)(uint64_t)(int64_t)rounded;
	return true;
}

template <typename PackedArray, typename Key>
Variant groups_of_numbers(const PackedArray &p_values) {
	std::unordered_map<Key, int32_t> group_of;
	std::vector<std::vector<int32_t>> members;
	const int64_t count = p_values.size();
	const auto *values = p_values.ptr();
	for (int64_t i = 0; i < count; i++) {
		const auto found = group_of.find((Key)values[i]);
		if (found == group_of.end()) {
			group_of.emplace((Key)values[i], (int32_t)members.size());
			members.emplace_back(1, (int32_t)i);
		} else {
			members[(size_t)found->second].push_back((int32_t)i);
		}
	}
	Array groups;
	for (const std::vector<int32_t> &group : members) {
		PackedInt32Array packed;
		packed.resize((int64_t)group.size());
		std::copy(group.begin(), group.end(), packed.ptrw());
		groups.push_back(packed);
	}
	return groups;
}

} // namespace

Variant LoomKernels::first_in_cells(const PackedVector3Array &p_positions, double p_cell_size) {
	const int64_t count = p_positions.size();
	const Vector3 *positions = p_positions.ptr();
	std::unordered_map<CellKey, int32_t, CellKeyHash> taken;
	taken.reserve((size_t)count);
	std::vector<int32_t> firsts;
	for (int64_t i = 0; i < count; i++) {
		CellKey key;
		if (!cell_coordinate(positions[i].x, p_cell_size, key.x) || !cell_coordinate(positions[i].y, p_cell_size, key.y) ||
				!cell_coordinate(positions[i].z, p_cell_size, key.z)) {
			return Variant();
		}
		if (taken.emplace(key, (int32_t)i).second) {
			firsts.push_back((int32_t)i);
		}
	}
	PackedInt32Array kept;
	kept.resize((int64_t)firsts.size());
	if (!firsts.empty()) {
		std::copy(firsts.begin(), firsts.end(), kept.ptrw());
	}
	return kept;
}

// --- Partition -------------------------------------------------------------------

Variant LoomKernels::group_indices(const Variant &p_values) {
	switch (p_values.get_type()) {
		case Variant::PACKED_INT32_ARRAY:
			return groups_of_numbers<PackedInt32Array, int64_t>(p_values);
		case Variant::PACKED_INT64_ARRAY:
			return groups_of_numbers<PackedInt64Array, int64_t>(p_values);
		case Variant::PACKED_BYTE_ARRAY:
			return groups_of_numbers<PackedByteArray, int64_t>(p_values);
		case Variant::PACKED_STRING_ARRAY: {
			const PackedStringArray values = p_values;
			HashMap<String, int32_t> group_of;
			std::vector<std::vector<int32_t>> members;
			const int64_t count = values.size();
			const String *texts = values.ptr();
			for (int64_t i = 0; i < count; i++) {
				const HashMap<String, int32_t>::Iterator found = group_of.find(texts[i]);
				if (found == group_of.end()) {
					group_of.insert(texts[i], (int32_t)members.size());
					members.emplace_back(1, (int32_t)i);
				} else {
					members[(size_t)found->value].push_back((int32_t)i);
				}
			}
			Array groups;
			for (const std::vector<int32_t> &group : members) {
				PackedInt32Array packed;
				packed.resize((int64_t)group.size());
				std::copy(group.begin(), group.end(), packed.ptrw());
				groups.push_back(packed);
			}
			return groups;
		}
		default:
			return Variant();
	}
}

// --- Grid ------------------------------------------------------------------------

PackedVector3Array LoomKernels::grid_positions(int64_t p_count_x, int64_t p_count_y, int64_t p_count_z,
		const Transform3D &p_placement, const Vector3 &p_spacing) {
	PackedVector3Array positions;
	if (p_count_x <= 0 || p_count_y <= 0 || p_count_z <= 0) {
		return positions;
	}
	positions.resize(p_count_x * p_count_y * p_count_z);
	Vector3 *to = positions.ptrw();
	int64_t at = 0;
	for (int64_t z = 0; z < p_count_z; z++) {
		// A cell index becomes a Vector3 component through a double.
		const real_t cell_z = (real_t)(double)z * p_spacing.z;
		for (int64_t y = 0; y < p_count_y; y++) {
			const real_t cell_y = (real_t)(double)y * p_spacing.y;
			for (int64_t x = 0; x < p_count_x; x++) {
				const Vector3 cell((real_t)(double)x * p_spacing.x, cell_y, cell_z);
				to[at++] = xform(p_placement.basis, p_placement.origin, cell);
			}
		}
	}
	return positions;
}

// --- Sort ------------------------------------------------------------------------

namespace {

template <typename PackedArray, typename Same>
Variant descending_from(const PackedInt32Array &p_ascending, const PackedArray &p_keys, Same p_same) {
	const int64_t count = p_ascending.size();
	const int64_t held = p_keys.size();
	const int32_t *ascending = p_ascending.ptr();
	const auto *keys = p_keys.ptr();
	for (int64_t i = 0; i < count; i++) {
		if (ascending[i] < 0 || ascending[i] >= held) {
			return Variant();
		}
	}
	PackedInt32Array result;
	result.resize(count);
	int32_t *to = count > 0 ? result.ptrw() : nullptr;
	int64_t at = 0;
	int64_t group_end = count;
	while (group_end > 0) {
		int64_t group_start = group_end - 1;
		while (group_start > 0 && p_same(keys[ascending[group_start - 1]], keys[ascending[group_start]])) {
			group_start--;
		}
		for (int64_t i = group_start; i < group_end; i++) {
			to[at++] = ascending[i];
		}
		group_end = group_start;
	}
	return result;
}

} // namespace

Variant LoomKernels::descending_order(const PackedInt32Array &p_ascending, const Variant &p_keys) {
	switch (p_keys.get_type()) {
		case Variant::PACKED_FLOAT32_ARRAY:
			return descending_from<PackedFloat32Array>(p_ascending, p_keys, [](float p_a, float p_b) {
				return (std::isnan(p_a) && std::isnan(p_b)) || p_a == p_b;
			});
		case Variant::PACKED_INT32_ARRAY:
			return descending_from<PackedInt32Array>(p_ascending, p_keys, [](int32_t p_a, int32_t p_b) { return p_a == p_b; });
		case Variant::PACKED_STRING_ARRAY:
			return descending_from<PackedStringArray>(p_ascending, p_keys, [](const String &p_a, const String &p_b) { return p_a == p_b; });
		default:
			return Variant();
	}
}

// --- Threads ---------------------------------------------------------------------

void LoomKernels::set_thread_limit(int64_t p_limit) {
	thread_limit.store(std::max<int64_t>(0, std::min<int64_t>(p_limit, 64)));
}

int64_t LoomKernels::get_thread_limit() {
	return thread_limit.load();
}

// --- Select Points ---------------------------------------------------------------

namespace {

struct KeyLess {
	const float *keys = nullptr;
	bool operator()(int32_t p_a, int32_t p_b) const { return keys[p_a] < keys[p_b]; }
};

} // namespace

Variant LoomKernels::select_by_seed(const PackedInt32Array &p_point_seeds, const Variant &p_weights, int64_t p_keep, int64_t p_node_seed) {
	const int64_t count = p_point_seeds.size();
	const bool weighted = p_weights.get_type() == Variant::PACKED_FLOAT32_ARRAY;
	if (!weighted && p_weights.get_type() != Variant::NIL) {
		return Variant();
	}
	const PackedFloat32Array weight_array = weighted ? (PackedFloat32Array)p_weights : PackedFloat32Array();
	if (weighted && weight_array.size() != count) {
		return Variant();
	}
	const int64_t keep = std::max<int64_t>(0, std::min(p_keep, count));
	PackedInt32Array chosen;
	if (keep == 0) {
		return chosen;
	}
	const int32_t *seeds = p_point_seeds.ptr();
	const float *weights = weighted ? weight_array.ptr() : nullptr;
	std::vector<float> draws((size_t)count);
	std::vector<float> keys((size_t)count);
	bool any_weighted = false;
	Pcg32 generator;
	for (int64_t i = 0; i < count; i++) {
		generator.seed((uint64_t)((int64_t)seeds[i] ^ p_node_seed));
		const float draw = randf_range(generator, (float)1e-6, 1.0f);
		draws[(size_t)i] = draw;
		if (weights == nullptr) {
			continue;
		}
		const double weight = weights[i];
		if (weight > 0.0) {
			any_weighted = true;
			keys[(size_t)i] = (float)(-std::log((double)draw) / weight);
		} else {
			keys[(size_t)i] = (float)(1e6 + (double)draw);
		}
	}
	// The engine's own sort, so equal keys land where Array.sort_custom puts them.
	std::vector<int32_t> order((size_t)count);
	for (int64_t i = 0; i < count; i++) {
		order[(size_t)i] = (int32_t)i;
	}
	SortArray<int32_t, KeyLess> sorter;
	sorter.compare.keys = any_weighted ? keys.data() : draws.data();
	sorter.sort(order.data(), (int)count);
	chosen.resize(keep);
	std::copy(order.begin(), order.begin() + keep, chosen.ptrw());
	return chosen;
}

// --- Relax -----------------------------------------------------------------------

Variant LoomKernels::relax_points(const PackedVector3Array &p_positions, const PackedVector3Array &p_extents,
		double p_padding, double p_strength, int64_t p_passes, int64_t p_seed) {
	const int64_t count = p_positions.size();
	if (p_extents.size() != count) {
		return Variant();
	}
	PackedVector3Array positions = p_positions;
	if (count == 0 || p_passes <= 0) {
		return positions;
	}
	const Vector3 *extents = p_extents.ptr();
	const real_t margin = (real_t)p_padding;
	Pcg32 tie_breaker;
	tie_breaker.seed((uint64_t)p_seed);
	Ref<LoomBoxIndex> boxes;
	boxes.instantiate();
	std::vector<Vector3> pushes((size_t)count);
	std::vector<int32_t> nearby;
	for (int64_t pass = 0; pass < p_passes; pass++) {
		std::fill(pushes.begin(), pushes.end(), Vector3());
		boxes->clear();
		boxes->insert(positions, p_extents);
		Vector3 *at = positions.ptrw();
		int64_t pairs = 0;
		for (int64_t i = 0; i < count; i++) {
			const Vector3 here = at[i];
			const Vector3 reach((extents[i].x + margin) * 2.0f, (extents[i].y + margin) * 2.0f, (extents[i].z + margin) * 2.0f);
			boxes->touching_ids(here, reach, nearby);
			for (const int32_t j : nearby) {
				if (j <= i) {
					continue;
				}
				const Vector3 gap(at[j].x - here.x, at[j].y - here.y, at[j].z - here.z);
				const real_t gap_length = std::sqrt(gap.x * gap.x + gap.y * gap.y + gap.z * gap.z);
				const double distance = gap_length;
				Vector3 away;
				if (distance > 0.0001) {
					away = Vector3(gap.x / gap_length, gap.y / gap_length, gap.z / gap_length);
				} else {
					const real_t rx = tie_breaker.randf();
					const real_t ry = tie_breaker.randf();
					const real_t rz = tie_breaker.randf();
					real_t length = rx * rx + ry * ry + rz * rz;
					if (length != 0) {
						length = std::sqrt(length);
						away = Vector3(rx / length, ry / length, rz / length);
					}
				}
				const Vector3 both(extents[i].x + extents[j].x, extents[i].y + extents[j].y, extents[i].z + extents[j].z);
				const real_t both_length = std::sqrt(both.x * both.x + both.y * both.y + both.z * both.z);
				const double allowed = (double)both_length * 0.5 + p_padding;
				if (distance >= allowed) {
					continue;
				}
				const double push = (1.0 - distance / allowed) * 0.5 * p_strength;
				if (push < 0.01) {
					continue;
				}
				const real_t amount = (real_t)push;
				const Vector3 moved(away.x * amount, away.y * amount, away.z * amount);
				Vector3 &mine = pushes[(size_t)i];
				Vector3 &theirs = pushes[(size_t)j];
				mine = Vector3(mine.x - moved.x, mine.y - moved.y, mine.z - moved.z);
				theirs = Vector3(theirs.x + moved.x, theirs.y + moved.y, theirs.z + moved.z);
				pairs++;
			}
		}
		if (pairs == 0) {
			break;
		}
		for (int64_t i = 0; i < count; i++) {
			const Vector3 &push = pushes[(size_t)i];
			at[i] = Vector3(at[i].x + push.x, at[i].y + push.y, at[i].z + push.z);
		}
	}
	return positions;
}

// --- Grid Fill Bounds ------------------------------------------------------------

namespace {

const int64_t MAX_AXIS_SAMPLES = 16777216;

// Cell centres along one axis of a box; false when they cannot be listed.
bool axis_samples(double p_center, double p_extent, double p_step, bool p_world_anchored, std::vector<float> &r_samples) {
	r_samples.clear();
	if (p_world_anchored) {
		const double reach = std::fabs(p_extent) * 0.5;
		const double slack = p_step * 1e-4;
		const double lowest = std::ceil((p_center - reach - slack) / p_step);
		const double highest = std::floor((p_center + reach + slack) / p_step);
		if (!std::isfinite(lowest) || !std::isfinite(highest) || std::fabs(lowest) > 1e15 || std::fabs(highest) > 1e15) {
			return false;
		}
		const int64_t first = (int64_t)lowest;
		const int64_t last = (int64_t)highest;
		if (last - first >= MAX_AXIS_SAMPLES) {
			return false;
		}
		for (int64_t multiple = first; multiple <= last; multiple++) {
			r_samples.push_back((float)((double)multiple * p_step));
		}
		return true;
	}
	const double rounded = std::round(std::fabs(p_extent) / p_step);
	if (!std::isfinite(rounded) || rounded >= (double)MAX_AXIS_SAMPLES || !std::isfinite(p_center)) {
		return false;
	}
	const int64_t fitting = std::max<int64_t>(1, (int64_t)rounded);
	const double start = p_center - ((double)(fitting - 1) * p_step * 0.5);
	r_samples.resize((size_t)fitting);
	for (int64_t i = 0; i < fitting; i++) {
		r_samples[(size_t)i] = (float)(start + (double)i * p_step);
	}
	return true;
}

// roundi(p_value / p_step) as a Vector3i component; false when out of reach.
inline bool slot_coordinate(double p_value, double p_step, int32_t &r_slot) {
	const double rounded = std::round(p_value / p_step);
	if (!(std::fabs(rounded) < 9.0e18)) {
		return false;
	}
	r_slot = (int32_t)(int64_t)rounded;
	return true;
}

struct Slot {
	int32_t x, y, z;
	bool operator==(const Slot &p_other) const { return x == p_other.x && y == p_other.y && z == p_other.z; }
};

struct SlotHash {
	size_t operator()(const Slot &p_slot) const {
		uint64_t h = (uint64_t)(uint32_t)p_slot.x * 0x9E3779B97F4A7C15ull;
		h ^= ((uint64_t)(uint32_t)p_slot.y + 0x7F4A7C15ull) * 0xC2B2AE3D27D4EB4Full + (h << 6) + (h >> 2);
		h ^= ((uint64_t)(uint32_t)p_slot.z + 0x165667B1ull) * 0x165667B19E3779F9ull + (h << 6) + (h >> 2);
		return (size_t)(h ^ (h >> 29));
	}
};

} // namespace

Array LoomKernels::grid_fill_cells(const PackedVector3Array &p_centers, const PackedVector3Array &p_extents,
		const Vector3 &p_default_extent, const Vector3 &p_cell, bool p_fill_y, bool p_world_anchored, int64_t p_budget) {
	const int64_t box_count = p_centers.size();
	const int64_t held = p_extents.size();
	const Vector3 *centers = p_centers.ptr();
	const Vector3 *extents = p_extents.ptr();
	const double step_x = p_cell.x;
	const double step_y = p_cell.y;
	const double step_z = p_cell.z;
	if (!(step_x > 0) || !(step_y > 0) || !(step_z > 0)) {
		return Array();
	}
	std::vector<Vector3> cells;
	std::vector<int32_t> owners;
	std::unordered_set<Slot, SlotHash> taken;
	std::vector<float> xs, ys, zs;
	std::vector<int32_t> slots_y, slots_z;
	for (int64_t box = 0; box < box_count && (int64_t)cells.size() < p_budget; box++) {
		const Vector3 center = centers[box];
		const Vector3 extent = held == box_count ? extents[box] : (held == 1 ? extents[0] : p_default_extent);
		if (!axis_samples(center.x, extent.x, step_x, p_world_anchored, xs) || !axis_samples(center.z, extent.z, step_z, p_world_anchored, zs)) {
			return Array();
		}
		if (p_fill_y) {
			if (!axis_samples(center.y, extent.y, step_y, p_world_anchored, ys)) {
				return Array();
			}
		} else {
			ys.assign(1, center.y);
		}
		slots_y.resize(ys.size());
		slots_z.resize(zs.size());
		for (size_t k = 0; k < ys.size(); k++) {
			if (!slot_coordinate(ys[k], step_y, slots_y[k])) {
				return Array();
			}
		}
		for (size_t k = 0; k < zs.size(); k++) {
			if (!slot_coordinate(zs[k], step_z, slots_z[k])) {
				return Array();
			}
		}
		bool full = false;
		for (size_t ix = 0; ix < xs.size() && !full; ix++) {
			Slot slot;
			if (!slot_coordinate(xs[ix], step_x, slot.x)) {
				return Array();
			}
			for (size_t iy = 0; iy < ys.size() && !full; iy++) {
				slot.y = slots_y[iy];
				for (size_t iz = 0; iz < zs.size(); iz++) {
					if ((int64_t)cells.size() >= p_budget) {
						full = true;
						break;
					}
					slot.z = slots_z[iz];
					if (!taken.insert(slot).second) {
						continue;
					}
					cells.push_back(Vector3(xs[ix], ys[iy], zs[iz]));
					owners.push_back((int32_t)box);
				}
			}
		}
	}
	PackedVector3Array out_cells;
	PackedInt32Array out_owners;
	out_cells.resize((int64_t)cells.size());
	out_owners.resize((int64_t)owners.size());
	if (!cells.empty()) {
		std::copy(cells.begin(), cells.end(), out_cells.ptrw());
		std::copy(owners.begin(), owners.end(), out_owners.ptrw());
	}
	Array result;
	result.push_back(out_cells);
	result.push_back(out_owners);
	return result;
}

// --- Attribute Noise -------------------------------------------------------------

Variant LoomKernels::attribute_noise(const Variant &p_point_seeds, const PackedVector3Array &p_positions, int64_t p_node_seed,
		int64_t p_count, double p_noise_min, double p_noise_max, const Variant &p_source, double p_default_source,
		int64_t p_mode, bool p_invert_source, bool p_clamp_result) {
	if (p_count < 0) {
		return Variant();
	}
	// A one-element array applies to every point.
	PackedInt32Array seed_array;
	if (p_point_seeds.get_type() == Variant::PACKED_INT32_ARRAY) {
		seed_array = p_point_seeds;
	} else if (p_point_seeds.get_type() != Variant::NIL) {
		return Variant();
	}
	const int64_t seeds_held = seed_array.size();
	const int64_t positions_held = p_positions.size();
	if ((seeds_held > 1 && seeds_held < p_count) || (seeds_held == 0 && positions_held > 1 && positions_held < p_count)) {
		return Variant();
	}
	PackedFloat32Array floats;
	PackedInt32Array ints;
	PackedByteArray bytes;
	int64_t source_held = 0;
	const Variant::Type source_type = p_source.get_type();
	switch (source_type) {
		case Variant::NIL:
			break;
		case Variant::PACKED_FLOAT32_ARRAY:
			floats = p_source;
			source_held = floats.size();
			break;
		case Variant::PACKED_INT32_ARRAY:
			ints = p_source;
			source_held = ints.size();
			break;
		case Variant::PACKED_BYTE_ARRAY:
			bytes = p_source;
			source_held = bytes.size();
			break;
		default:
			return Variant();
	}
	if (source_type != Variant::NIL && (source_held == 0 || (source_held > 1 && source_held < p_count))) {
		return Variant();
	}
	const int32_t *seeds = seed_array.ptr();
	const Vector3 *positions = p_positions.ptr();
	const float *float_values = floats.ptr();
	const int32_t *int_values = ints.ptr();
	const uint8_t *byte_values = bytes.ptr();
	const float low = (float)p_noise_min;
	const float high = (float)p_noise_max;

	PackedFloat32Array results;
	results.resize(p_count);
	float *to = p_count > 0 ? results.ptrw() : nullptr;
	Pcg32 generator;
	for (int64_t i = 0; i < p_count; i++) {
		int64_t seed;
		if (seeds_held > 0) {
			seed = (int64_t)seeds[seeds_held > 1 ? i : 0] ^ p_node_seed;
		} else if (positions_held > 0) {
			seed = point_seed(positions[positions_held > 1 ? i : 0], p_node_seed);
		} else {
			seed = p_node_seed + i * 256;
		}
		generator.seed((uint64_t)seed);
		const double noise = randf_range(generator, low, high);

		double source = p_default_source;
		const int64_t read = source_held > 1 ? i : 0;
		switch (source_type) {
			case Variant::PACKED_FLOAT32_ARRAY:
				source = float_values[read];
				break;
			case Variant::PACKED_INT32_ARRAY:
				source = (double)int_values[read];
				break;
			case Variant::PACKED_BYTE_ARRAY:
				source = byte_values[read] != 0 ? 1.0 : 0.0;
				break;
			default:
				break;
		}
		if (p_invert_source) {
			source = 1.0 - source;
		}
		double result;
		switch (p_mode) {
			case 1: // Minimum
				result = source < noise ? source : noise;
				break;
			case 2: // Maximum
				result = source > noise ? source : noise;
				break;
			case 3: // Add
				result = source + noise;
				break;
			case 4: // Multiply
				result = source * noise;
				break;
			default: // Set
				result = noise;
				break;
		}
		if (p_clamp_result) {
			result = result < 0.0 ? 0.0 : (result > 1.0 ? 1.0 : result);
		}
		to[i] = (float)result;
	}
	return results;
}

// --- Whole Data ------------------------------------------------------------------

namespace {

// Elements of a packed array, or -1 for any other value.
int64_t packed_size(const Variant &p_container) {
	switch (p_container.get_type()) {
		case Variant::PACKED_VECTOR3_ARRAY:
			return ((PackedVector3Array)p_container).size();
		case Variant::PACKED_FLOAT32_ARRAY:
			return ((PackedFloat32Array)p_container).size();
		case Variant::PACKED_INT32_ARRAY:
			return ((PackedInt32Array)p_container).size();
		case Variant::PACKED_COLOR_ARRAY:
			return ((PackedColorArray)p_container).size();
		case Variant::PACKED_STRING_ARRAY:
			return ((PackedStringArray)p_container).size();
		case Variant::PACKED_BYTE_ARRAY:
			return ((PackedByteArray)p_container).size();
		case Variant::PACKED_VECTOR4_ARRAY:
			return ((PackedVector4Array)p_container).size();
		case Variant::PACKED_VECTOR2_ARRAY:
			return ((PackedVector2Array)p_container).size();
		case Variant::PACKED_INT64_ARRAY:
			return ((PackedInt64Array)p_container).size();
		case Variant::PACKED_FLOAT64_ARRAY:
			return ((PackedFloat64Array)p_container).size();
		default:
			return -1;
	}
}

// As LoomData.Data._isPlainStreamName.
bool plain_stream_name(const String &p_name) {
	if (p_name.is_empty() || p_name.contains(".")) {
		return false;
	}
	const char32_t lead = p_name[0];
	if (lead == U'@' || lead == U'$') {
		return false;
	}
	const int64_t length = p_name.length();
	if (length < 3 || length > 5) {
		return true;
	}
	return p_name != "Yaw" && p_name != "Pitch" && p_name != "Roll";
}

} // namespace

Variant LoomKernels::filter_streams(const Dictionary &p_streams, const PackedInt32Array &p_indices,
		const Dictionary &p_storage, const Dictionary &p_canonical) {
	static const String CONTAINER = "container";
	static const String NAME = "name";
	static const String DATA_TYPE = "data_type";
	const int64_t wanted = p_indices.size();
	// The reach of the indices, to check each stream holds them all.
	int64_t lowest = 0;
	int64_t highest = -1;
	const int32_t *indices = p_indices.ptr();
	for (int64_t i = 0; i < wanted; i++) {
		lowest = std::min<int64_t>(lowest, indices[i]);
		highest = std::max<int64_t>(highest, indices[i]);
	}
	const Array keys = p_streams.keys();
	const int64_t stream_count = keys.size();
	int64_t point_count = 0;
	Dictionary kept;
	String last_name;
	for (int64_t s = 0; s < stream_count; s++) {
		const Variant entry = p_streams[keys[s]];
		if (entry.get_type() != Variant::DICTIONARY) {
			return Variant();
		}
		const Dictionary stream = entry;
		const Variant source = stream.get(CONTAINER, Variant());
		const Variant data_type = stream.get(DATA_TYPE, Variant());
		const Variant name = stream.get(NAME, Variant());
		if (data_type.get_type() != Variant::INT || (name.get_type() != Variant::STRING && name.get_type() != Variant::STRING_NAME)) {
			return Variant();
		}
		const int64_t held = packed_size(source);
		const Variant storage = p_storage.get(data_type, Variant());
		if (held < 0 || storage.get_type() != Variant::INT || (int64_t)storage != (int64_t)source.get_type()) {
			return Variant();
		}
		if (s == 0) {
			point_count = held;
		}
		// A one-element stream of a Data with more points is a broadcast.
		if ((point_count > 1 && held == 1) || highest >= held || lowest < -held) {
			return Variant();
		}
		const String key = name;
		if (!plain_stream_name(key) || kept.has(key)) {
			return Variant();
		}
		const Variant fixed_type = p_canonical.get(key, Variant());
		if (fixed_type.get_type() != Variant::NIL && (fixed_type.get_type() != Variant::INT || (int64_t)fixed_type != (int64_t)data_type)) {
			return Variant();
		}
		const Variant picked = pick(source, p_indices);
		if (picked.get_type() != source.get_type()) {
			return Variant();
		}
		Dictionary column;
		column[CONTAINER] = picked;
		column[NAME] = key;
		column[DATA_TYPE] = (int64_t)data_type;
		kept[key] = column;
		last_name = key;
	}
	Array result;
	result.push_back(kept);
	result.push_back(last_name);
	return result;
}

Variant LoomKernels::share_streams(const Dictionary &p_streams, const Dictionary &p_storage, const Dictionary &p_canonical,
		const PackedInt32Array &p_array_types) {
	static const String CONTAINER = "container";
	static const String NAME = "name";
	static const String DATA_TYPE = "data_type";
	const Array keys = p_streams.keys();
	const int64_t stream_count = keys.size();
	int64_t point_count = 0;
	Dictionary shared;
	String last_name;
	for (int64_t s = 0; s < stream_count; s++) {
		const Variant &stored_as = keys[s];
		if (stored_as.get_type() != Variant::STRING && stored_as.get_type() != Variant::STRING_NAME) {
			return Variant();
		}
		const Variant entry = p_streams[stored_as];
		if (entry.get_type() != Variant::DICTIONARY) {
			return Variant();
		}
		const Dictionary stream = entry;
		const Variant source = stream.get(CONTAINER, Variant());
		const Variant data_type = stream.get(DATA_TYPE, Variant());
		if (data_type.get_type() != Variant::INT) {
			return Variant();
		}
		int64_t held;
		if (source.get_type() == Variant::ARRAY) {
			// Object streams live in an Array, typed or not.
			if (!p_array_types.has((int64_t)data_type)) {
				return Variant();
			}
			held = ((Array)source).size();
		} else {
			held = packed_size(source);
			const Variant storage = p_storage.get(data_type, Variant());
			if (held < 0 || storage.get_type() != Variant::INT || (int64_t)storage != (int64_t)source.get_type()) {
				return Variant();
			}
		}
		// A longer stream must be as long as the points (the first stream).
		if (s > 0 && held > 1 && point_count > 0 && held != point_count) {
			return Variant();
		}
		if (s == 0) {
			point_count = held;
		}
		const String key = stored_as;
		if (!plain_stream_name(key)) {
			return Variant();
		}
		const Variant fixed_type = p_canonical.get(key, Variant());
		if (fixed_type.get_type() != Variant::NIL && (fixed_type.get_type() != Variant::INT || (int64_t)fixed_type != (int64_t)data_type)) {
			return Variant();
		}
		Dictionary column;
		column[CONTAINER] = source;
		column[NAME] = key;
		column[DATA_TYPE] = (int64_t)data_type;
		shared[key] = column;
		last_name = key;
	}
	Array result;
	result.push_back(shared);
	result.push_back(last_name);
	return result;
}

// --- Substract and Merge ---------------------------------------------------------

PackedInt32Array LoomKernels::rows_touched(const PackedVector3Array &p_centers_a, const PackedVector3Array &p_sizes_a,
		const PackedVector3Array &p_centers_b, const PackedVector3Array &p_sizes_b, bool p_return_hit) {
	return LoomBoxIndex::rows_touched(p_centers_a, p_sizes_a, p_centers_b, p_sizes_b, p_return_hit);
}

namespace {

// One stream of the merged result: where each set's values come from.
struct MergedColumn {
	String name;
	int64_t data_type = 0;
	Variant::Type storage = Variant::NIL;
	std::vector<Variant> parts; // per set: its container, or nil when it has none
};

// `p_total` elements: each part at its offset, default values elsewhere.
template <typename PackedArray>
Variant joined(const MergedColumn &p_column, const std::vector<int64_t> &p_offsets, int64_t p_total) {
	PackedArray whole;
	whole.resize(p_total);
	if (p_total == 0) {
		return whole;
	}
	auto *to = whole.ptrw();
	for (size_t s = 0; s < p_column.parts.size(); s++) {
		if (p_column.parts[s].get_type() == Variant::NIL) {
			continue;
		}
		const PackedArray part = p_column.parts[s];
		const int64_t held = part.size();
		if (held > 0) {
			const auto *from = part.ptr();
			std::copy(from, from + held, to + p_offsets[s]);
		}
	}
	return whole;
}

Variant joined_column(const MergedColumn &p_column, const std::vector<int64_t> &p_offsets, int64_t p_total) {
	switch (p_column.storage) {
		case Variant::PACKED_VECTOR3_ARRAY:
			return joined<PackedVector3Array>(p_column, p_offsets, p_total);
		case Variant::PACKED_FLOAT32_ARRAY:
			return joined<PackedFloat32Array>(p_column, p_offsets, p_total);
		case Variant::PACKED_INT32_ARRAY:
			return joined<PackedInt32Array>(p_column, p_offsets, p_total);
		case Variant::PACKED_COLOR_ARRAY:
			return joined<PackedColorArray>(p_column, p_offsets, p_total);
		case Variant::PACKED_STRING_ARRAY:
			return joined<PackedStringArray>(p_column, p_offsets, p_total);
		case Variant::PACKED_BYTE_ARRAY:
			return joined<PackedByteArray>(p_column, p_offsets, p_total);
		case Variant::PACKED_VECTOR4_ARRAY:
			return joined<PackedVector4Array>(p_column, p_offsets, p_total);
		case Variant::PACKED_VECTOR2_ARRAY:
			return joined<PackedVector2Array>(p_column, p_offsets, p_total);
		case Variant::PACKED_INT64_ARRAY:
			return joined<PackedInt64Array>(p_column, p_offsets, p_total);
		case Variant::PACKED_FLOAT64_ARRAY:
			return joined<PackedFloat64Array>(p_column, p_offsets, p_total);
		default:
			return Variant();
	}
}

} // namespace

Variant LoomKernels::merge_streams(const Array &p_stream_tables, const Dictionary &p_storage, const Dictionary &p_canonical) {
	static const String CONTAINER = "container";
	static const String DATA_TYPE = "data_type";
	static const String NAME = "name";
	const size_t set_count = (size_t)p_stream_tables.size();
	std::vector<MergedColumn> columns;
	Dictionary column_of; // stream name -> position in `columns`
	std::vector<int64_t> offsets(set_count, 0);
	int64_t total = 0;
	for (size_t s = 0; s < set_count; s++) {
		const Variant table = p_stream_tables[(int64_t)s];
		if (table.get_type() != Variant::DICTIONARY) {
			return Variant();
		}
		const Dictionary streams = table;
		const Array keys = streams.keys();
		const Array entries = streams.values();
		const int64_t stream_count = keys.size();
		int64_t rows = 0;
		offsets[s] = total;
		for (int64_t k = 0; k < stream_count; k++) {
			const Variant &stored_as = keys[k];
			const Variant &entry = entries[k];
			if ((stored_as.get_type() != Variant::STRING && stored_as.get_type() != Variant::STRING_NAME) || entry.get_type() != Variant::DICTIONARY) {
				return Variant();
			}
			const Dictionary stream = entry;
			const Variant source = stream.get(CONTAINER, Variant());
			const Variant data_type = stream.get(DATA_TYPE, Variant());
			if (data_type.get_type() != Variant::INT) {
				return Variant();
			}
			const int64_t held = packed_size(source);
			const Variant storage = p_storage.get(data_type, Variant());
			if (held < 0 || storage.get_type() != Variant::INT || (int64_t)storage != (int64_t)source.get_type()) {
				return Variant();
			}
			// Every stream of a set must have the set's number of rows.
			if (k == 0) {
				rows = held;
			} else if (held != rows) {
				return Variant();
			}
			const Variant known = column_of.get(stored_as, Variant());
			if (known.get_type() == Variant::NIL) {
				const String key = stored_as;
				if (!plain_stream_name(key)) {
					return Variant();
				}
				const Variant fixed_type = p_canonical.get(key, Variant());
				if (fixed_type.get_type() != Variant::NIL && (fixed_type.get_type() != Variant::INT || (int64_t)fixed_type != (int64_t)data_type)) {
					return Variant();
				}
				MergedColumn column;
				column.name = key;
				column.data_type = data_type;
				column.storage = source.get_type();
				column.parts.resize(set_count);
				column.parts[s] = source;
				column_of[key] = (int64_t)columns.size();
				columns.push_back(column);
			} else {
				MergedColumn &column = columns[(size_t)(int64_t)known];
				if (column.data_type != (int64_t)data_type) {
					return Variant();
				}
				column.parts[s] = source;
			}
		}
		total += rows;
	}
	Dictionary merged;
	String last_name;
	for (const MergedColumn &column : columns) {
		Dictionary stored;
		stored[CONTAINER] = joined_column(column, offsets, total);
		stored[NAME] = column.name;
		stored[DATA_TYPE] = column.data_type;
		merged[column.name] = stored;
		last_name = column.name;
	}
	Array result;
	result.push_back(merged);
	result.push_back(last_name);
	return result;
}

namespace {

// LoomHeightfieldSurface, as far as projecting onto it goes. GDScript keeps
// its floats as doubles and narrows them when they enter a Vector3; the
// arithmetic below narrows at the same places.
struct HeightGrid {
	const float *heights = nullptr;
	int64_t width = 0;
	int64_t depth = 0;
	double cell_size = 1.0;
	Vector3 origin;
	Basis basis;
	Vector3 translation;
	Basis inverse_basis;
	Vector3 inverse_translation;
	Basis normal_basis;
	double tolerance = -1.0;
	bool odd = false; // a coordinate that is not a number was met

	// _local_hit(): false for a miss, else the local position and normal.
	inline bool local_hit(double p_lx, double p_lz, Vector3 &r_position, Vector3 &r_normal) {
		if (width < 2 || depth < 2) {
			return false;
		}
		const double fx = (p_lx - (double)origin.x) / cell_size;
		const double fz = (p_lz - (double)origin.z) / cell_size;
		if (std::isnan(fx) || std::isnan(fz)) {
			odd = true;
			return false;
		}
		if (fx < -1e-6 || fz < -1e-6 || fx > (double)(width - 1) + 1e-6 || fz > (double)(depth - 1) + 1e-6) {
			return false;
		}
		int64_t i = (int64_t)std::floor(fx);
		int64_t j = (int64_t)std::floor(fz);
		i = i < 0 ? 0 : (i > width - 2 ? width - 2 : i);
		j = j < 0 ? 0 : (j > depth - 2 ? depth - 2 : j);
		double u = fx - (double)i;
		u = u < 0.0 ? 0.0 : (u > 1.0 ? 1.0 : u);
		double v = fz - (double)j;
		v = v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);
		const double h00 = heights[j * width + i];
		const double h10 = heights[j * width + i + 1];
		const double h01 = heights[(j + 1) * width + i];
		const double h11 = heights[(j + 1) * width + i + 1];
		if (std::isnan(h00) || std::isnan(h10) || std::isnan(h01) || std::isnan(h11)) {
			return false;
		}
		const double low = h00 + (h10 - h00) * u;
		const double high = h01 + (h11 - h01) * u;
		const double h = low + (high - low) * v;
		const double dhdx = ((h10 + (h11 - h10) * v) - (h00 + (h01 - h00) * v)) / cell_size;
		const double dhdz = ((h01 + (h11 - h01) * u) - (h00 + (h10 - h00) * u)) / cell_size;
		r_position = Vector3((real_t)p_lx, (real_t)((double)origin.y + h), (real_t)p_lz);
		r_normal = unit_of(Vector3((real_t)(-dhdx), (real_t)1.0, (real_t)(-dhdz)));
		return true;
	}

	// Vector3.normalized() as Godot 4.8 gives it: a vector whose squared
	// length is zero, infinite or not a number becomes the zero vector.
	static inline Vector3 unit_of(const Vector3 &p_vector) {
		const real_t length_squared = p_vector.x * p_vector.x + p_vector.y * p_vector.y + p_vector.z * p_vector.z;
		if (length_squared == 0 || !std::isfinite(length_squared)) {
			return Vector3();
		}
		const real_t length = std::sqrt(length_squared);
		return Vector3(p_vector.x / length, p_vector.y / length, p_vector.z / length);
	}

	// project_vertical(): the world hit above or below (x, z).
	inline bool project_vertical(double p_x, double p_z, Vector3 &r_position, Vector3 &r_normal) {
		const Vector3 local = xform(inverse_basis, inverse_translation, Vector3((real_t)p_x, translation.y, (real_t)p_z));
		Vector3 position;
		Vector3 normal;
		if (!local_hit(local.x, local.z, position, normal)) {
			return false;
		}
		r_position = xform(basis, translation, position);
		// LoomSpatial.transform_normal().
		const Vector3 turned = xform(normal_basis, Vector3(), normal);
		const real_t length_squared = turned.x * turned.x + turned.y * turned.y + turned.z * turned.z;
		r_normal = (double)length_squared < 1e-20 ? Vector3(0, 1, 0) : unit_of(turned);
		return true;
	}

	// sample_density().
	inline double density_at(const Vector3 &p_world) {
		const Vector3 local = xform(inverse_basis, inverse_translation, p_world);
		Vector3 position;
		Vector3 normal;
		if (!local_hit(local.x, local.z, position, normal)) {
			return 0.0;
		}
		if (tolerance > 0.0) {
			const Vector3 world = xform(basis, translation, position);
			const Vector3 gap = Vector3(world.x - p_world.x, world.y - p_world.y, world.z - p_world.z);
			const real_t distance = std::sqrt(gap.x * gap.x + gap.y * gap.y + gap.z * gap.z);
			return (double)distance <= tolerance ? 1.0 : 0.0;
		}
		return 1.0;
	}
};

// LoomBoxVolume.sample_density().
inline double box_density(const Basis &p_inverse_basis, const Vector3 &p_inverse_translation, const Vector3 &p_half, double p_steepness, const Vector3 &p_world) {
	const Vector3 local = xform(p_inverse_basis, p_inverse_translation, p_world);
	double t = 0.0;
	for (int axis = 0; axis < 3; axis++) {
		const double h = p_half[axis];
		const double reach = std::fabs((double)local[axis]);
		if (h <= 0.0) {
			if (reach > 1e-6) {
				return 0.0;
			}
			continue;
		}
		const double ratio = reach / h;
		t = t > ratio ? t : ratio; // maxf
		if (std::isnan(ratio)) {
			t = ratio;
		}
	}
	// LoomSpatial.falloff().
	if (t > 1.0 || std::isnan(t)) {
		return 0.0;
	}
	const double s = p_steepness < 0.0 ? 0.0 : (p_steepness > 1.0 ? 1.0 : p_steepness);
	if (s >= 1.0 || t <= s) {
		return 1.0;
	}
	const double ramp = (1.0 - t) / (1.0 - s);
	return ramp < 0.0 ? 0.0 : (ramp > 1.0 ? 1.0 : ramp);
}

// LoomSpatial.cell_seed(): hash([seed, cx, cz]) & 0x7fffffff.
inline uint64_t grid_cell_seed(int64_t p_seed, int64_t p_cx, int64_t p_cz) {
	uint32_t h = murmur3_one_32(VARIANT_TYPE_ARRAY, MURMUR3_SEED);
	h = murmur3_one_32(hash_one_uint64((uint64_t)p_seed), h);
	h = murmur3_one_32(hash_one_uint64((uint64_t)p_cx), h);
	h = murmur3_one_32(hash_one_uint64((uint64_t)p_cz), h);
	return (uint64_t)(fmix32(h) & 0x7fffffff);
}

inline bool entry_of(const Dictionary &p_query, const char *p_key, Variant::Type p_type, Variant &r_value) {
	r_value = p_query.get(String(p_key), Variant());
	return r_value.get_type() == p_type;
}

} // namespace

Variant LoomKernels::sample_heightfield_grid(const Dictionary &p_query) {
	Variant heights_v, width_v, depth_v, cell_size_v, origin_v, transform_v, inverse_v, normal_basis_v, tolerance_v;
	Variant has_box_v, bounds_min_v, bounds_max_v, x0_v, x1_v, z0_v, z1_v, cell_v, jitter_x_v, jitter_z_v, seed_v, keep_zero_v, apply_density_v;
	if (!entry_of(p_query, "heights", Variant::PACKED_FLOAT32_ARRAY, heights_v) || !entry_of(p_query, "width", Variant::INT, width_v) ||
			!entry_of(p_query, "depth", Variant::INT, depth_v) || !entry_of(p_query, "cell_size", Variant::FLOAT, cell_size_v) ||
			!entry_of(p_query, "origin", Variant::VECTOR3, origin_v) || !entry_of(p_query, "transform", Variant::TRANSFORM3D, transform_v) ||
			!entry_of(p_query, "inverse", Variant::TRANSFORM3D, inverse_v) || !entry_of(p_query, "normal_basis", Variant::BASIS, normal_basis_v) ||
			!entry_of(p_query, "tolerance", Variant::FLOAT, tolerance_v) || !entry_of(p_query, "has_box", Variant::BOOL, has_box_v) ||
			!entry_of(p_query, "bounds_min", Variant::VECTOR3, bounds_min_v) || !entry_of(p_query, "bounds_max", Variant::VECTOR3, bounds_max_v) ||
			!entry_of(p_query, "x0", Variant::INT, x0_v) || !entry_of(p_query, "x1", Variant::INT, x1_v) ||
			!entry_of(p_query, "z0", Variant::INT, z0_v) || !entry_of(p_query, "z1", Variant::INT, z1_v) ||
			!entry_of(p_query, "cell", Variant::FLOAT, cell_v) || !entry_of(p_query, "jitter_x", Variant::FLOAT, jitter_x_v) ||
			!entry_of(p_query, "jitter_z", Variant::FLOAT, jitter_z_v) || !entry_of(p_query, "seed", Variant::INT, seed_v) ||
			!entry_of(p_query, "keep_zero", Variant::BOOL, keep_zero_v) || !entry_of(p_query, "apply_density", Variant::BOOL, apply_density_v)) {
		return Variant();
	}
	const PackedFloat32Array heights = heights_v;
	HeightGrid grid;
	grid.width = width_v;
	grid.depth = depth_v;
	if (grid.width < 0 || grid.depth < 0 || grid.width > 65536 || grid.depth > 65536 || heights.size() != grid.width * grid.depth) {
		return Variant();
	}
	grid.heights = heights.ptr();
	grid.cell_size = cell_size_v;
	grid.origin = origin_v;
	const Transform3D transform = transform_v;
	const Transform3D inverse = inverse_v;
	grid.basis = transform.basis;
	grid.translation = transform.origin;
	grid.inverse_basis = inverse.basis;
	grid.inverse_translation = inverse.origin;
	grid.normal_basis = normal_basis_v;
	grid.tolerance = tolerance_v;

	const bool has_box = has_box_v;
	Basis box_inverse_basis;
	Vector3 box_inverse_translation;
	Vector3 box_half;
	double box_steepness = 1.0;
	if (has_box) {
		Variant box_inverse_v, box_half_v, box_steepness_v;
		if (!entry_of(p_query, "box_inverse", Variant::TRANSFORM3D, box_inverse_v) || !entry_of(p_query, "box_half_extents", Variant::VECTOR3, box_half_v) ||
				!entry_of(p_query, "box_steepness", Variant::FLOAT, box_steepness_v)) {
			return Variant();
		}
		const Transform3D box_inverse = box_inverse_v;
		box_inverse_basis = box_inverse.basis;
		box_inverse_translation = box_inverse.origin;
		box_half = box_half_v;
		box_steepness = box_steepness_v;
	}

	const Vector3 bounds_min = bounds_min_v;
	const Vector3 bounds_max = bounds_max_v;
	const int64_t x0 = x0_v;
	const int64_t x1 = x1_v;
	const int64_t z0 = z0_v;
	const int64_t z1 = z1_v;
	const double cell = cell_v;
	const float jitter_x = (float)(double)jitter_x_v;
	const float jitter_z = (float)(double)jitter_z_v;
	const int64_t seed = seed_v;
	const bool keep_zero = keep_zero_v;
	const bool apply_density = apply_density_v;
	if (x1 < x0 || z1 < z0) {
		Array empty;
		empty.push_back(PackedVector3Array());
		empty.push_back(PackedVector3Array());
		empty.push_back(PackedFloat32Array());
		return empty;
	}
	if ((double)(x1 - x0 + 1) * (double)(z1 - z0 + 1) > 16777216.0) {
		return Variant();
	}

	std::vector<Vector3> positions;
	std::vector<Vector3> normals;
	std::vector<float> densities;
	Pcg32 generator;
	for (int64_t cz = z0; cz <= z1; cz++) {
		for (int64_t cx = x0; cx <= x1; cx++) {
			generator.seed(grid_cell_seed(seed, cx, cz));
			const double x = ((double)cx + 0.5) * cell + (double)randf_range(generator, -jitter_x, jitter_x);
			const double z = ((double)cz + 0.5) * cell + (double)randf_range(generator, -jitter_z, jitter_z);
			if (x < (double)bounds_min.x || x > (double)bounds_max.x || z < (double)bounds_min.z || z > (double)bounds_max.z) {
				continue;
			}
			Vector3 position;
			Vector3 normal;
			if (!grid.project_vertical(x, z, position, normal)) {
				continue;
			}
			double density = 1.0;
			if (has_box) {
				// The composite's density at the hit: inside the surface, then
				// inside the box (binary).
				density = grid.density_at(position);
				if (density > 0.0) {
					density = box_density(box_inverse_basis, box_inverse_translation, box_half, box_steepness, position) > 0.0 ? 1.0 : 0.0;
				} else {
					density = 0.0;
				}
			}
			if (density <= 0.0 && !keep_zero) {
				continue;
			}
			positions.push_back(position);
			normals.push_back(normal);
			densities.push_back(apply_density ? (float)density : 1.0f);
		}
	}
	if (grid.odd) {
		return Variant();
	}

	const int64_t count = (int64_t)positions.size();
	PackedVector3Array out_positions;
	PackedVector3Array out_normals;
	PackedFloat32Array out_densities;
	out_positions.resize(count);
	out_normals.resize(count);
	out_densities.resize(count);
	if (count > 0) {
		std::memcpy(out_positions.ptrw(), positions.data(), count * sizeof(Vector3));
		std::memcpy(out_normals.ptrw(), normals.data(), count * sizeof(Vector3));
		std::memcpy(out_densities.ptrw(), densities.data(), count * sizeof(float));
	}
	Array result;
	result.push_back(out_positions);
	result.push_back(out_normals);
	result.push_back(out_densities);
	return result;
}

namespace {

// Vector3.normalized().
inline Vector3 normalized_of(const Vector3 &p_vector) {
	const real_t length_squared = p_vector.x * p_vector.x + p_vector.y * p_vector.y + p_vector.z * p_vector.z;
	if (length_squared == 0) {
		return Vector3();
	}
	const real_t length = std::sqrt(length_squared);
	return Vector3(p_vector.x / length, p_vector.y / length, p_vector.z / length);
}

inline real_t length_squared_of(const Vector3 &p_vector) {
	return p_vector.x * p_vector.x + p_vector.y * p_vector.y + p_vector.z * p_vector.z;
}

// clampf() of the script.
inline double clamp_d(double p_value, double p_low, double p_high) {
	return p_value < p_low ? p_low : (p_value > p_high ? p_high : p_value);
}

} // namespace

Variant LoomKernels::settle_on_heightfield(const Dictionary &p_surface, const PackedVector3Array &p_positions, const PackedVector3Array &p_rotations,
		const PackedVector3Array &p_sizes, const Vector2 &p_footprint, double p_follow, double p_steepest, double p_sink, bool p_discard) {
	Variant heights_v, width_v, depth_v, cell_size_v, origin_v, transform_v, inverse_v, normal_basis_v, tolerance_v;
	if (!entry_of(p_surface, "heights", Variant::PACKED_FLOAT32_ARRAY, heights_v) || !entry_of(p_surface, "width", Variant::INT, width_v) ||
			!entry_of(p_surface, "depth", Variant::INT, depth_v) || !entry_of(p_surface, "cell_size", Variant::FLOAT, cell_size_v) ||
			!entry_of(p_surface, "origin", Variant::VECTOR3, origin_v) || !entry_of(p_surface, "transform", Variant::TRANSFORM3D, transform_v) ||
			!entry_of(p_surface, "inverse", Variant::TRANSFORM3D, inverse_v) || !entry_of(p_surface, "normal_basis", Variant::BASIS, normal_basis_v) ||
			!entry_of(p_surface, "tolerance", Variant::FLOAT, tolerance_v)) {
		return Variant();
	}
	const PackedFloat32Array heights = heights_v;
	HeightGrid grid;
	grid.width = width_v;
	grid.depth = depth_v;
	if (grid.width < 0 || grid.depth < 0 || grid.width > 65536 || grid.depth > 65536 || heights.size() != grid.width * grid.depth) {
		return Variant();
	}
	grid.heights = heights.ptr();
	grid.cell_size = cell_size_v;
	grid.origin = origin_v;
	const Transform3D transform = transform_v;
	const Transform3D inverse = inverse_v;
	grid.basis = transform.basis;
	grid.translation = transform.origin;
	grid.inverse_basis = inverse.basis;
	grid.inverse_translation = inverse.origin;
	grid.normal_basis = normal_basis_v;
	grid.tolerance = tolerance_v;

	const int64_t count = p_positions.size();
	const int64_t rotation_count = p_rotations.size();
	const int64_t size_count = p_sizes.size();
	if ((rotation_count > 1 && rotation_count != count) || (size_count > 1 && size_count != count)) {
		return Variant();
	}
	PackedVector3Array out_positions;
	PackedVector3Array out_rotations;
	out_positions.resize(count);
	out_rotations.resize(count);
	std::vector<int32_t> keep;
	keep.reserve((size_t)count);
	const Vector3 *positions = p_positions.ptr();
	const Vector3 *rotations = p_rotations.ptr();
	const Vector3 *sizes = p_sizes.ptr();
	Vector3 *positions_out = out_positions.ptrw();
	Vector3 *rotations_out = out_rotations.ptrw();
	const double footprint_x = (double)p_footprint.x;
	const double footprint_y = (double)p_footprint.y;
	for (int64_t i = 0; i < count; i++) {
		const Vector3 p = positions[i];
		const Vector3 euler = rotation_count > 0 ? rotations[rotation_count > 1 ? i : 0] : Vector3();
		const Vector3 size = size_count > 0 ? sizes[size_count > 1 ? i : 0] : Vector3(1, 1, 1);
		positions_out[i] = p;
		rotations_out[i] = euler;
		Vector3 middle;
		Vector3 unused;
		if (!grid.project_vertical((double)p.x, (double)p.z, middle, unused)) {
			if (!p_discard) {
				keep.push_back((int32_t)i);
			}
			continue;
		}
		keep.push_back((int32_t)i);
		Basis basis = Basis::from_euler(radians_of(euler));
		const Vector3 axis_x = Vector3(basis.rows[0][0], basis.rows[1][0], basis.rows[2][0]);
		Vector3 along = Vector3(axis_x.x, 0, axis_x.z);
		along = (double)length_squared_of(along) > 1e-8 ? normalized_of(along) : Vector3(1, 0, 0);
		const Vector3 across = Vector3(-along.z, 0, along.x);
		const double wide_x = std::fabs(footprint_x * (double)size.x);
		const double wide_z = std::fabs(footprint_y * (double)size.z);
		const double half_x = wide_x > 0.001 ? wide_x : 0.001;
		const double half_z = wide_z > 0.001 ? wide_z : 0.001;
		const double centre = (double)middle.y;
		const real_t reach_x = (real_t)half_x;
		const real_t reach_z = (real_t)half_z;
		const Vector3 ends[4] = {
			Vector3(along.x * reach_x, along.y * reach_x, along.z * reach_x),
			Vector3(-along.x * reach_x, -along.y * reach_x, -along.z * reach_x),
			Vector3(across.x * reach_z, across.y * reach_z, across.z * reach_z),
			Vector3(-across.x * reach_z, -across.y * reach_z, -across.z * reach_z),
		};
		float found[4] = { middle.y, middle.y, middle.y, middle.y };
		for (int e = 0; e < 4; e++) {
			Vector3 hit;
			if (grid.project_vertical((double)p.x + (double)ends[e].x, (double)p.z + (double)ends[e].z, hit, unused)) {
				found[e] = hit.y;
			}
		}
		if (p_follow > 0.0) {
			const double rise_x = clamp_d(((double)found[0] - (double)found[1]) / (2.0 * half_x), -p_steepest, p_steepest);
			const double rise_z = clamp_d(((double)found[2] - (double)found[3]) / (2.0 * half_z), -p_steepest, p_steepest);
			const real_t rx = (real_t)rise_x;
			const real_t rz = (real_t)rise_z;
			// Vector3.UP - along * rise_x - across * rise_z, one operation after the other.
			Vector3 normal = Vector3((real_t)0 - along.x * rx, (real_t)1 - along.y * rx, (real_t)0 - along.z * rx);
			normal = Vector3(normal.x - across.x * rz, normal.y - across.y * rz, normal.z - across.z * rz);
			normal = normalized_of(normal);
			const Vector3 axis_y = Vector3(basis.rows[0][1], basis.rows[1][1], basis.rows[2][1]);
			const Vector3 up = (double)axis_y.dot(normal) < 0.99999 ? normalized_of(axis_y.slerp(normal, (real_t)p_follow)) : axis_y;
			const real_t lean = along.dot(up);
			Vector3 forward = Vector3(along.x - up.x * lean, along.y - up.y * lean, along.z - up.z * lean);
			forward = (double)length_squared_of(forward) > 1e-8 ? normalized_of(forward) : axis_x;
			const Vector3 side = normalized_of(forward.cross(up));
			basis = Basis(forward, up, side);
			rotations_out[i] = degrees_of(euler_yxz_of(basis));
		}
		const Vector3 up_axis = Vector3(basis.rows[0][1], basis.rows[1][1], basis.rows[2][1]);
		double y = centre;
		if ((double)up_axis.y > 0.05) {
			for (int e = 0; e < 4; e++) {
				const double plane_rise = -((double)up_axis.x * (double)ends[e].x + (double)up_axis.z * (double)ends[e].z) / (double)up_axis.y;
				const double candidate = (double)found[e] - plane_rise;
				y = y < candidate ? y : candidate;
			}
		}
		positions_out[i] = Vector3(p.x, (real_t)(y - p_sink * std::fabs((double)size.y)), p.z);
	}
	if (grid.odd) {
		return Variant();
	}
	PackedInt32Array out_keep;
	out_keep.resize((int64_t)keep.size());
	if (!keep.empty()) {
		std::memcpy(out_keep.ptrw(), keep.data(), keep.size() * sizeof(int32_t));
	}
	Array result;
	result.push_back(out_positions);
	result.push_back(out_rotations);
	result.push_back(out_keep);
	return result;
}

PackedInt32Array LoomKernels::rows_owned(const PackedVector3Array &p_positions, const Vector3 &p_min, const Vector3 &p_max) {
	const int64_t count = p_positions.size();
	const Vector3 *positions = p_positions.ptr();
	std::vector<int32_t> kept;
	kept.reserve(count);
	for (int64_t i = 0; i < count; i++) {
		const Vector3 &p = positions[i];
		if (p.x >= p_min.x && p.x < p_max.x && p.z >= p_min.z && p.z < p_max.z && p.y >= p_min.y && p.y <= p_max.y) {
			kept.push_back((int32_t)i);
		}
	}
	PackedInt32Array result;
	result.resize((int64_t)kept.size());
	if (!kept.empty()) {
		std::memcpy(result.ptrw(), kept.data(), kept.size() * sizeof(int32_t));
	}
	return result;
}

PackedFloat32Array LoomKernels::normal_to_density(const PackedVector3Array &p_normals, const PackedFloat32Array &p_densities, int64_t p_count,
		const Vector3 &p_compare, double p_offset, double p_strength, int64_t p_mode) {
	PackedFloat32Array result;
	const int64_t normal_count = p_normals.size();
	const int64_t density_count = p_densities.size();
	if (p_count <= 0 || p_mode < 0 || p_mode > 4 || (normal_count != 1 && normal_count != p_count) ||
			(density_count != 0 && density_count != 1 && density_count != p_count)) {
		return result;
	}
	result.resize(p_count);
	float *out = result.ptrw();
	const Vector3 *normals = p_normals.ptr();
	const float *densities = p_densities.ptr();
	for (int64_t i = 0; i < p_count; i++) {
		const Vector3 normal = HeightGrid::unit_of(normals[normal_count > 1 ? i : 0]);
		const real_t dot = normal.x * p_compare.x + normal.y * p_compare.y + normal.z * p_compare.z;
		double aligned = (double)dot + p_offset;
		aligned = aligned < 0.0 ? 0.0 : (aligned > 1.0 ? 1.0 : aligned);
		const double value = std::pow(aligned, p_strength);
		const double current = density_count == 0 ? 1.0 : (double)densities[density_count > 1 ? i : 0];
		double combined;
		switch (p_mode) {
			case 1:
				combined = current < value ? current : value;
				break;
			case 2:
				combined = current > value ? current : value;
				break;
			case 3:
				combined = current + value;
				break;
			case 4:
				combined = current * value;
				break;
			default:
				combined = value;
		}
		out[i] = (float)(combined < 0.0 ? 0.0 : (combined > 1.0 ? 1.0 : combined));
	}
	return result;
}

Variant LoomKernels::pick_weighted_entries(const Variant &p_seeds, const Variant &p_positions, int64_t p_count, int64_t p_node_seed,
		const PackedFloat32Array &p_weights, double p_total) {
	if (p_count < 0) {
		return Variant();
	}
	// LoomData.resolve_seed(): the seed stream when it has values, else the
	// positions when they have values, else the index.
	PackedInt32Array seed_array;
	PackedVector3Array position_array;
	int64_t seed_count = 0;
	int64_t position_count = 0;
	if (p_seeds.get_type() == Variant::PACKED_INT32_ARRAY) {
		seed_array = p_seeds;
		seed_count = seed_array.size();
		if (seed_count != p_count && seed_count > 1) {
			return Variant();
		}
	} else if (p_seeds.get_type() != Variant::NIL) {
		return Variant();
	}
	if (p_positions.get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		position_array = p_positions;
		position_count = position_array.size();
		if (seed_count == 0 && position_count != p_count && position_count > 1) {
			return Variant();
		}
	} else if (p_positions.get_type() != Variant::NIL) {
		return Variant();
	}
	const int32_t *seeds = seed_array.ptr();
	const Vector3 *positions = position_array.ptr();
	const int64_t weight_count = p_weights.size();
	const float *weights = p_weights.ptr();

	PackedInt32Array picks;
	picks.resize(p_count);
	int32_t *out = picks.ptrw();
	Pcg32 generator;
	for (int64_t i = 0; i < p_count; i++) {
		int64_t seed;
		if (seed_count > 0) {
			seed = (int64_t)seeds[seed_count > 1 ? i : 0] ^ p_node_seed;
		} else if (position_count > 0) {
			seed = point_seed(positions[position_count > 1 ? i : 0], p_node_seed);
		} else {
			seed = (int64_t)((uint64_t)p_node_seed + (uint64_t)i * 256u);
		}
		generator.seed((uint64_t)seed);
		const double draw = generator.randf();
		// LoomSpawnUtil._pick_weighted().
		int64_t pick = weight_count - 1;
		if (p_total <= 0.0) {
			pick = 0;
		} else {
			const double mark = draw * p_total;
			double running = 0.0;
			bool found = false;
			for (int64_t w = 0; w < weight_count; w++) {
				running += (double)weights[w];
				if (mark <= running && weights[w] > 0.0f) {
					pick = w;
					found = true;
					break;
				}
			}
			if (!found) {
				for (int64_t w = weight_count - 1; w >= 0; w--) {
					if (weights[w] > 0.0f) {
						pick = w;
						break;
					}
				}
			}
		}
		out[i] = (int32_t)pick;
	}
	return picks;
}

Array LoomKernels::group_rows(const PackedInt32Array &p_picks, const PackedInt32Array &p_group_of_pick) {
	const int64_t count = p_picks.size();
	const int64_t pick_count = p_group_of_pick.size();
	const int32_t *picks = p_picks.ptr();
	const int32_t *group_of_pick = p_group_of_pick.ptr();
	int32_t group_count = 0;
	for (int64_t i = 0; i < pick_count; i++) {
		group_count = std::max(group_count, group_of_pick[i] + 1);
	}
	std::vector<std::vector<int32_t>> members((size_t)group_count);
	std::vector<int32_t> order;
	for (int64_t row = 0; row < count; row++) {
		const int32_t pick = picks[row];
		if (pick < 0 || pick >= pick_count) {
			continue;
		}
		const int32_t group = group_of_pick[pick];
		if (group < 0) {
			continue;
		}
		if (members[(size_t)group].empty()) {
			order.push_back(group);
		}
		members[(size_t)group].push_back((int32_t)row);
	}
	PackedInt32Array out_order;
	out_order.resize((int64_t)order.size());
	if (!order.empty()) {
		std::memcpy(out_order.ptrw(), order.data(), order.size() * sizeof(int32_t));
	}
	Array out_members;
	for (const std::vector<int32_t> &rows : members) {
		PackedInt32Array packed;
		packed.resize((int64_t)rows.size());
		if (!rows.empty()) {
			std::memcpy(packed.ptrw(), rows.data(), rows.size() * sizeof(int32_t));
		}
		out_members.push_back(packed);
	}
	Array result;
	result.push_back(out_order);
	result.push_back(out_members);
	return result;
}

// LoomWorldGrid.distance_to_footprint() along one axis: the offset from the
// coordinate to the nearest point of [low, low + size], in the script's
// precision (a double difference stored in a Vector2).
static inline float footprint_offset(float p_coordinate, float p_low, float p_size) {
	const double low = (double)p_low;
	const double high = (double)(float)(p_low + p_size);
	const double at = (double)p_coordinate;
	const double nearest = at < low ? low : (at > high ? high : at);
	return (float)(at - nearest);
}

static inline float length_2d(float p_x, float p_y) {
	const float xx = p_x * p_x;
	const float yy = p_y * p_y;
	return std::sqrt((float)(xx + yy));
}

int64_t LoomKernels::world_reach_signature(const Vector3 &p_source, double p_radius, int64_t p_level, const AABB &p_world, int64_t p_x0, int64_t p_x1,
		int64_t p_z0, int64_t p_z1, int64_t p_signature) {
	uint64_t h = (uint64_t)p_signature;
	const auto mix = [&h](uint64_t p_value) {
		h ^= p_value + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		h *= 0xff51afd7ed558ccdULL;
		h ^= h >> 33;
	};
	mix((uint64_t)p_level);
	mix((uint64_t)p_x0);
	mix((uint64_t)p_x1);
	mix((uint64_t)p_z0);
	mix((uint64_t)p_z1);
	const float world_low_x = p_world.position.x;
	const float world_low_z = p_world.position.z;
	const float world_high_x = (float)(p_world.position.x + p_world.size.x);
	const float world_high_z = (float)(p_world.position.z + p_world.size.z);
	const float side = (float)p_level;
	for (int64_t cz = p_z0; cz <= p_z1; cz++) {
		const float box_low_z = (float)(cz * p_level);
		const float box_high_z = (float)(box_low_z + side);
		const float low_z = box_low_z > world_low_z ? box_low_z : world_low_z;
		float high_z = box_high_z < world_high_z ? box_high_z : world_high_z;
		high_z = high_z > low_z ? high_z : low_z;
		const float size_z = (float)(high_z - low_z);
		if (size_z <= 0.0f) {
			continue;
		}
		const float offset_z = footprint_offset(p_source.z, low_z, size_z);
		for (int64_t cx = p_x0; cx <= p_x1; cx++) {
			const float box_low_x = (float)(cx * p_level);
			const float box_high_x = (float)(box_low_x + side);
			const float low_x = box_low_x > world_low_x ? box_low_x : world_low_x;
			float high_x = box_high_x < world_high_x ? box_high_x : world_high_x;
			high_x = high_x > low_x ? high_x : low_x;
			const float size_x = (float)(high_x - low_x);
			if (size_x <= 0.0f) {
				continue;
			}
			const double distance = (double)length_2d(footprint_offset(p_source.x, low_x, size_x), offset_z);
			if (distance <= p_radius) {
				mix((uint64_t)cx * 0x100000001b3ULL + (uint64_t)cz);
			}
		}
	}
	return (int64_t)h;
}

double LoomKernels::world_cells_near(const Vector3 &p_source, double p_radius, int64_t p_level, const AABB &p_world, int64_t p_x0, int64_t p_x1,
		int64_t p_z0, int64_t p_z1, Dictionary p_wanted, Dictionary p_wanted_by, int64_t p_source_index, double p_margin) {
	double margin = p_margin;
	const float world_low_x = p_world.position.x;
	const float world_low_z = p_world.position.z;
	const float world_high_x = (float)(p_world.position.x + p_world.size.x);
	const float world_high_z = (float)(p_world.position.z + p_world.size.z);
	const float side = (float)p_level;
	for (int64_t cz = p_z0; cz <= p_z1; cz++) {
		// LoomWorldGrid.execution_bounds(): the cell's box clipped to the world.
		const float box_low_z = (float)(cz * p_level);
		const float box_high_z = (float)(box_low_z + side);
		const float low_z = box_low_z > world_low_z ? box_low_z : world_low_z;
		float high_z = box_high_z < world_high_z ? box_high_z : world_high_z;
		high_z = high_z > low_z ? high_z : low_z;
		const float size_z = (float)(high_z - low_z);
		if (size_z <= 0.0f) {
			continue;
		}
		const float offset_z = footprint_offset(p_source.z, low_z, size_z);
		const float center_z = (float)(low_z + (float)(size_z * 0.5f));
		const float to_center_z = (float)((double)p_source.z - (double)center_z);
		for (int64_t cx = p_x0; cx <= p_x1; cx++) {
			const float box_low_x = (float)(cx * p_level);
			const float box_high_x = (float)(box_low_x + side);
			const float low_x = box_low_x > world_low_x ? box_low_x : world_low_x;
			float high_x = box_high_x < world_high_x ? box_high_x : world_high_x;
			high_x = high_x > low_x ? high_x : low_x;
			const float size_x = (float)(high_x - low_x);
			if (size_x <= 0.0f) {
				continue;
			}
			const double distance = (double)length_2d(footprint_offset(p_source.x, low_x, size_x), offset_z);
			const double gap = std::fabs(distance - p_radius);
			margin = margin < gap ? margin : gap;
			if (!(distance <= p_radius)) {
				continue;
			}
			const float center_x = (float)(low_x + (float)(size_x * 0.5f));
			const double to_center = (double)length_2d((float)((double)p_source.x - (double)center_x), to_center_z);
			const Variant key = Vector3i((int32_t)p_level, (int32_t)cx, (int32_t)cz);
			const double before = p_wanted.has(key) ? (double)p_wanted[key] : std::numeric_limits<double>::infinity();
			p_wanted[key] = before < to_center ? before : to_center;
			PackedInt32Array indices;
			if (p_wanted_by.has(key)) {
				indices = p_wanted_by[key];
			}
			indices.push_back((int32_t)p_source_index);
			p_wanted_by[key] = indices;
		}
	}
	return margin;
}
