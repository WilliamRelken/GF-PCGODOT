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

#include <cmath>
#include <cstdint>
#include <vector>

#ifdef _MSC_VER
#include <intrin.h>
#endif

using namespace godot;

namespace {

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
		return std::ldexp((float)(next() | 0x80000001), -32 - leading_zeros(proto_exp_offset));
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
	ClassDB::bind_static_method("LoomKernels", D_METHOD("pick", "source", "picks"), &LoomKernels::pick);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("split_by_range", "container", "data_type", "count", "range_min", "range_max",
					"inclusive_min", "inclusive_max", "use_absolute_value"),
			&LoomKernels::split_by_range);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("split_by_condition", "values_a", "type_a", "values_b", "type_b", "count", "condition", "threshold"),
			&LoomKernels::split_by_condition);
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

		Pcg32 generator;
		for (int64_t i = 0; i < count; i++) {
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
	}

	result[0] = out_positions;
	result[1] = out_rotations;
	result[2] = out_sizes;
	return result;
}
