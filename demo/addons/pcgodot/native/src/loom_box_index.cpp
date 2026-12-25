// Copyright 2026 Framedworld. Licensed under the Apache License, Version 2.0.
#include "loom_box_index.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>

using namespace godot;

void LoomBoxIndex::_bind_methods() {
	ClassDB::bind_method(D_METHOD("clear"), &LoomBoxIndex::clear);
	ClassDB::bind_method(D_METHOD("size"), &LoomBoxIndex::size);
	ClassDB::bind_method(D_METHOD("insert", "centers", "sizes"), &LoomBoxIndex::insert);
	ClassDB::bind_method(D_METHOD("query", "centers", "sizes", "return_hit"), &LoomBoxIndex::query);
	ClassDB::bind_method(D_METHOD("touching_any", "centers", "sizes", "return_hit"), &LoomBoxIndex::touching_any);
	ClassDB::bind_method(D_METHOD("greedy_insert", "centers", "sizes", "return_rejected"), &LoomBoxIndex::greedy_insert);
}

void LoomBoxIndex::clear() {
	boxes.clear();
	wide.clear();
	cells.clear();
	links.clear();
	cells_used = 0;
	cell_size = 0;
}

int LoomBoxIndex::size() const {
	return static_cast<int>(boxes.size());
}

LoomBoxIndex::Box LoomBoxIndex::make_box(const Vector3 &p_center, const Vector3 &p_size) {
	const real_t half = static_cast<real_t>(0.5);
	Box box;
	for (int a = 0; a < 3; ++a) {
		box.lo[a] = p_center[a] - p_size[a] * half;
		box.hi[a] = p_center[a] + p_size[a] * half;
	}
	return box;
}

// Separated only when one box starts strictly after the other ends on some
// axis, so boxes sharing a face, an edge or a corner are touching.
bool LoomBoxIndex::touching(const Box &p_a, const Box &p_b) {
	for (int a = 0; a < 3; ++a) {
		if (p_a.lo[a] > p_b.hi[a] || p_b.lo[a] > p_a.hi[a]) {
			return false;
		}
	}
	return true;
}

uint64_t LoomBoxIndex::cell_key(int64_t p_x, int64_t p_y, int64_t p_z) {
	uint64_t h = static_cast<uint64_t>(p_x) * 0x9E3779B97F4A7C15ull;
	h ^= static_cast<uint64_t>(p_y) * 0xC2B2AE3D27D4EB4Full + (h << 6) + (h >> 2);
	h ^= static_cast<uint64_t>(p_z) * 0x165667B19E3779F9ull + (h << 6) + (h >> 2);
	return h;
}

size_t LoomBoxIndex::slot_of(uint64_t p_key, size_t p_mask) {
	return (size_t)((p_key ^ (p_key >> 29)) * 0x9E3779B97F4A7C15ull >> 20) & p_mask;
}

const LoomBoxIndex::Cell *LoomBoxIndex::find_cell(uint64_t p_key) const {
	if (cells.empty()) {
		return nullptr;
	}
	const size_t mask = cells.size() - 1;
	for (size_t slot = slot_of(p_key, mask);; slot = (slot + 1) & mask) {
		const Cell &cell = cells[slot];
		if (cell.head == -1) {
			return nullptr;
		}
		if (cell.key == p_key) {
			return &cell;
		}
	}
}

// The table is kept at most half full, so a probe always ends at a free slot.
void LoomBoxIndex::grow_cells() {
	std::vector<Cell> old;
	old.swap(cells);
	cells.resize(old.empty() ? 1024 : old.size() * 2);
	const size_t mask = cells.size() - 1;
	for (const Cell &cell : old) {
		if (cell.head == -1) {
			continue;
		}
		size_t slot = slot_of(cell.key, mask);
		while (cells[slot].head != -1) {
			slot = (slot + 1) & mask;
		}
		cells[slot] = cell;
	}
}

void LoomBoxIndex::add_to_cell(uint64_t p_key, int32_t p_id) {
	if ((cells_used + 1) * 2 > cells.size()) {
		grow_cells();
	}
	const int32_t link = static_cast<int32_t>(links.size());
	links.push_back({ p_id, -1 });
	const size_t mask = cells.size() - 1;
	for (size_t slot = slot_of(p_key, mask);; slot = (slot + 1) & mask) {
		Cell &cell = cells[slot];
		if (cell.head == -1) {
			cell.key = p_key;
			cell.head = link;
			cell.tail = link;
			++cells_used;
			return;
		}
		if (cell.key == p_key) {
			links[cell.tail].next = link;
			cell.tail = link;
			return;
		}
	}
}

// The grid cell is the average largest side of the first boxes stored.
void LoomBoxIndex::choose_cell_size(const Vector3 *p_sizes, int64_t p_count) {
	double total = 0;
	int64_t used = 0;
	for (int64_t i = 0; i < p_count; ++i) {
		const double side = std::max({ std::fabs(double(p_sizes[i].x)), std::fabs(double(p_sizes[i].y)), std::fabs(double(p_sizes[i].z)) });
		if (std::isfinite(side) && side > 0) {
			total += side;
			++used;
		}
	}
	const double average = used > 0 ? total / double(used) : 1.0;
	cell_size = static_cast<real_t>(std::min(std::max(average, 1e-4), 1e12));
}

LoomBoxIndex::CellRange LoomBoxIndex::cell_range(const Box &p_box, int64_t p_limit) const {
	CellRange range;
	if (!(cell_size > 0)) {
		return range;
	}
	const double bound = 1073741824.0; // 2^30 cells either way; the mapping stays monotonic
	int64_t total = 1;
	for (int a = 0; a < 3; ++a) {
		const double lo = std::min(double(p_box.lo[a]), double(p_box.hi[a]));
		const double hi = std::max(double(p_box.lo[a]), double(p_box.hi[a]));
		if (!std::isfinite(lo) || !std::isfinite(hi)) {
			return range;
		}
		range.lo[a] = static_cast<int64_t>(std::min(std::max(std::floor(lo / double(cell_size)), -bound), bound));
		range.hi[a] = static_cast<int64_t>(std::min(std::max(std::floor(hi / double(cell_size)), -bound), bound));
		const int64_t span = range.hi[a] - range.lo[a] + 1;
		if (span > p_limit) {
			return range;
		}
		total *= span;
		if (total > p_limit) {
			return range;
		}
	}
	range.cell_count = total;
	range.usable = true;
	return range;
}

void LoomBoxIndex::store(const Box &p_box) {
	const int32_t id = static_cast<int32_t>(boxes.size());
	boxes.push_back(p_box);
	const CellRange range = cell_range(p_box, MAX_CELLS_PER_STORED_BOX);
	if (!range.usable) {
		wide.push_back(id);
		return;
	}
	for (int64_t x = range.lo[0]; x <= range.hi[0]; ++x) {
		for (int64_t y = range.lo[1]; y <= range.hi[1]; ++y) {
			for (int64_t z = range.lo[2]; z <= range.hi[2]; ++z) {
				add_to_cell(cell_key(x, y, z), id);
			}
		}
	}
}

// Calls p_visit(id) for stored boxes touching p_box, possibly more than once
// per box. The visitor returns false to stop early.
template <typename Visitor>
void LoomBoxIndex::visit_touching(const Box &p_box, Visitor &&p_visit) const {
	const CellRange range = cell_range(p_box, MAX_CELLS_PER_QUERY);
	if (!range.usable) {
		for (int32_t id = 0; id < static_cast<int32_t>(boxes.size()); ++id) {
			if (touching(p_box, boxes[id]) && !p_visit(id)) {
				return;
			}
		}
		return;
	}
	for (int32_t id : wide) {
		if (touching(p_box, boxes[id]) && !p_visit(id)) {
			return;
		}
	}
	for (int64_t x = range.lo[0]; x <= range.hi[0]; ++x) {
		for (int64_t y = range.lo[1]; y <= range.hi[1]; ++y) {
			for (int64_t z = range.lo[2]; z <= range.hi[2]; ++z) {
				const Cell *cell = find_cell(cell_key(x, y, z));
				if (cell == nullptr) {
					continue;
				}
				for (int32_t link = cell->head; link != -1; link = links[link].next) {
					const int32_t id = links[link].id;
					if (touching(p_box, boxes[id]) && !p_visit(id)) {
						return;
					}
				}
			}
		}
	}
}

bool LoomBoxIndex::insert(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes) {
	if (p_centers.size() != p_sizes.size()) {
		return false;
	}
	const int64_t count = p_centers.size();
	const Vector3 *centers = p_centers.ptr();
	const Vector3 *sizes = p_sizes.ptr();
	if (!(cell_size > 0) && count > 0) {
		choose_cell_size(sizes, count);
	}
	boxes.reserve(boxes.size() + static_cast<size_t>(count));
	for (int64_t i = 0; i < count; ++i) {
		store(make_box(centers[i], sizes[i]));
	}
	return true;
}

// The positions whose flag is set (p_wanted) or clear (!p_wanted), ascending.
static PackedInt32Array chosen_ids(const std::vector<uint8_t> &p_flags, bool p_wanted) {
	PackedInt32Array chosen;
	chosen.resize(static_cast<int64_t>(p_flags.size()));
	int64_t kept = 0;
	if (!p_flags.empty()) {
		int32_t *out = chosen.ptrw();
		for (size_t id = 0; id < p_flags.size(); ++id) {
			if ((p_flags[id] != 0) == p_wanted) {
				out[kept++] = static_cast<int32_t>(id);
			}
		}
	}
	chosen.resize(kept);
	return chosen;
}

// Indices of the stored boxes that at least one of the given boxes touches
// (p_return_hit) or that none of them touches (!p_return_hit), ascending.
PackedInt32Array LoomBoxIndex::query(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes, bool p_return_hit) const {
	std::vector<uint8_t> hit(boxes.size(), 0);
	if (p_centers.size() == p_sizes.size()) {
		const int64_t count = p_centers.size();
		const Vector3 *centers = p_centers.ptr();
		const Vector3 *sizes = p_sizes.ptr();
		for (int64_t i = 0; i < count; ++i) {
			visit_touching(make_box(centers[i], sizes[i]), [&hit](int32_t p_id) {
				hit[p_id] = 1;
				return true;
			});
		}
	}
	return chosen_ids(hit, p_return_hit);
}

PackedInt32Array LoomBoxIndex::rows_touched(const PackedVector3Array &p_centers_a, const PackedVector3Array &p_sizes_a,
		const PackedVector3Array &p_centers_b, const PackedVector3Array &p_sizes_b, bool p_return_hit) {
	// Boxes whose arrays differ in length are not stored (A) or not asked about (B).
	const int64_t count_a = p_centers_a.size() == p_sizes_a.size() ? p_centers_a.size() : 0;
	const int64_t count_b = p_centers_b.size() == p_sizes_b.size() ? p_centers_b.size() : 0;
	if (count_a * count_b > 16384) {
		Ref<LoomBoxIndex> index;
		index.instantiate();
		index->insert(p_centers_a, p_sizes_a);
		return index->query(p_centers_b, p_sizes_b, p_return_hit);
	}
	// Few enough pairs to test each: the answer only depends on touching().
	std::vector<Box> stored(static_cast<size_t>(count_a));
	std::vector<uint8_t> hit(static_cast<size_t>(count_a), 0);
	for (int64_t i = 0; i < count_a; ++i) {
		stored[static_cast<size_t>(i)] = make_box(p_centers_a[i], p_sizes_a[i]);
	}
	for (int64_t j = 0; j < count_b; ++j) {
		const Box asked = make_box(p_centers_b[j], p_sizes_b[j]);
		for (size_t i = 0; i < stored.size(); ++i) {
			if (!hit[i] && touching(asked, stored[i])) {
				hit[i] = 1;
			}
		}
	}
	return chosen_ids(hit, p_return_hit);
}

void LoomBoxIndex::touching_ids(const Vector3 &p_center, const Vector3 &p_size, std::vector<int32_t> &r_ids) const {
	r_ids.clear();
	visit_touching(make_box(p_center, p_size), [&r_ids](int32_t p_id) {
		r_ids.push_back(p_id);
		return true;
	});
	// A box stored in several cells is visited once per cell.
	std::sort(r_ids.begin(), r_ids.end());
	r_ids.erase(std::unique(r_ids.begin(), r_ids.end()), r_ids.end());
}

PackedInt32Array LoomBoxIndex::touching_any(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes, bool p_return_hit) const {
	if (p_centers.size() != p_sizes.size()) {
		return PackedInt32Array();
	}
	const int64_t count = p_centers.size();
	std::vector<uint8_t> hit(static_cast<size_t>(count), 0);
	const Vector3 *centers = p_centers.ptr();
	const Vector3 *sizes = p_sizes.ptr();
	for (int64_t i = 0; i < count; ++i) {
		uint8_t &flag = hit[static_cast<size_t>(i)];
		visit_touching(make_box(centers[i], sizes[i]), [&flag](int32_t) {
			flag = 1;
			return false;
		});
	}
	return chosen_ids(hit, p_return_hit);
}

// Takes the boxes in order. A box that touches any stored box is rejected;
// otherwise it is stored and later boxes are tested against it too. Returns
// the positions (in the given arrays) of the rejected boxes, or of the stored
// ones when p_return_rejected is false.
PackedInt32Array LoomBoxIndex::greedy_insert(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes, bool p_return_rejected) {
	const int64_t count = p_centers.size();
	std::vector<uint8_t> rejected(static_cast<size_t>(count), 0);
	if (p_centers.size() == p_sizes.size()) {
		const Vector3 *centers = p_centers.ptr();
		const Vector3 *sizes = p_sizes.ptr();
		if (!(cell_size > 0) && count > 0) {
			choose_cell_size(sizes, count);
		}
		for (int64_t i = 0; i < count; ++i) {
			const Box box = make_box(centers[i], sizes[i]);
			bool blocked = false;
			visit_touching(box, [&blocked](int32_t) {
				blocked = true;
				return false;
			});
			if (blocked) {
				rejected[i] = 1;
			} else {
				store(box);
			}
		}
	}
	PackedInt32Array chosen;
	for (int64_t i = 0; i < count; ++i) {
		if ((rejected[i] != 0) == p_return_rejected) {
			chosen.push_back(static_cast<int32_t>(i));
		}
	}
	return chosen;
}
