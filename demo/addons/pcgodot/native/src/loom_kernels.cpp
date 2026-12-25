// Licensed under the Apache License, Version 2.0.
#include "loom_kernels.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>

#include <cmath>
#include <cstdint>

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

inline Vector3 degrees_of(const Vector3 &p_radians) {
	return Vector3(
			(real_t)((double)p_radians.x * (180.0 / PI_D)),
			(real_t)((double)p_radians.y * (180.0 / PI_D)),
			(real_t)((double)p_radians.z * (180.0 / PI_D)));
}

} // namespace

void LoomKernels::_bind_methods() {
	ClassDB::bind_static_method("LoomKernels", D_METHOD("point_seeds", "positions", "node_seed"), &LoomKernels::point_seeds);
	ClassDB::bind_static_method("LoomKernels",
			D_METHOD("transform_points", "positions", "rotations", "sizes", "point_seeds", "node_seed",
					"offset_low", "offset_high", "turn_low", "turn_high", "scale_low", "scale_high",
					"uniform_scale", "turn_in_point_space"),
			&LoomKernels::transform_points);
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
				rotations[i] = degrees_of(turned.get_euler());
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
