// Copyright 2026 Framedworld. Licensed under the Apache License, Version 2.0.
#include "loom_sort.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>
#include <numeric>

using namespace godot;

namespace {

template <typename Less>
PackedInt32Array stable_order(int64_t p_count, Less p_less) {
	PackedInt32Array order;
	order.resize(p_count);
	int32_t *slots = order.ptrw();
	std::iota(slots, slots + p_count, 0);
	std::stable_sort(slots, slots + p_count, p_less);
	return order;
}

// The order of 32-bit keys, ascending, equal keys in input order: a
// least-significant-digit radix sort in three stable passes.
PackedInt32Array radix_order(const std::vector<uint32_t> &p_keys) {
	const size_t count = p_keys.size();
	PackedInt32Array order;
	order.resize(static_cast<int64_t>(count));
	if (count == 0) {
		return order;
	}
	std::vector<int32_t> a(count);
	std::vector<int32_t> b(count);
	std::iota(a.begin(), a.end(), 0);
	static const int SHIFTS[3] = { 0, 11, 22 };
	static const uint32_t MASKS[3] = { 0x7FF, 0x7FF, 0x3FF };
	for (int pass = 0; pass < 3; ++pass) {
		const int shift = SHIFTS[pass];
		const uint32_t mask = MASKS[pass];
		size_t starts[2049] = { 0 };
		for (size_t i = 0; i < count; ++i) {
			++starts[((p_keys[i] >> shift) & mask) + 1];
		}
		for (size_t digit = 0; digit < 2048; ++digit) {
			starts[digit + 1] += starts[digit];
		}
		for (size_t i = 0; i < count; ++i) {
			const int32_t index = a[i];
			b[starts[(p_keys[static_cast<size_t>(index)] >> shift) & mask]++] = index;
		}
		a.swap(b);
	}
	std::copy(a.begin(), a.end(), order.ptrw());
	return order;
}

} // namespace

void LoomSort::_bind_methods() {
	ClassDB::bind_static_method("LoomSort", D_METHOD("order_floats", "values"), &LoomSort::order_floats);
	ClassDB::bind_static_method("LoomSort", D_METHOD("order_ints", "values"), &LoomSort::order_ints);
	ClassDB::bind_static_method("LoomSort", D_METHOD("order_strings", "values"), &LoomSort::order_strings);
}

PackedInt32Array LoomSort::order_floats(const PackedFloat32Array &p_values) {
	// A number sorts before NaN, all NaN compare equal, and so do -0 and 0.
	// Each value becomes an unsigned key with that order.
	const float *v = p_values.ptr();
	std::vector<uint32_t> keys(static_cast<size_t>(p_values.size()));
	for (size_t i = 0; i < keys.size(); ++i) {
		const float value = v[i];
		uint32_t bits = 0; // the key of both zeros
		if (std::isnan(value)) {
			keys[i] = 0xFFFFFFFFu;
			continue;
		}
		if (value != 0) {
			std::memcpy(&bits, &value, sizeof(bits));
		}
		keys[i] = (bits & 0x80000000u) ? ~bits : (bits | 0x80000000u);
	}
	return radix_order(keys);
}

PackedInt32Array LoomSort::order_ints(const PackedInt32Array &p_values) {
	const int32_t *v = p_values.ptr();
	std::vector<uint32_t> keys(static_cast<size_t>(p_values.size()));
	for (size_t i = 0; i < keys.size(); ++i) {
		keys[i] = static_cast<uint32_t>(v[i]) ^ 0x80000000u;
	}
	return radix_order(keys);
}

PackedInt32Array LoomSort::order_strings(const PackedStringArray &p_values) {
	const String *v = p_values.ptr();
	return stable_order(p_values.size(), [v](int32_t p_a, int32_t p_b) {
		return v[p_a] < v[p_b];
	});
}
