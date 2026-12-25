// PCGODOT native acceleration: axis-aligned box overlap queries.
// Copyright 2026 Framedworld. Licensed under the Apache License, Version 2.0.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

/// A growing set of axis-aligned boxes, each given as a centre and a full
/// size, held in a hashed uniform grid. Boxes that touch count as overlapping.
/// Stored boxes are numbered in insertion order, starting at 0.
class LoomBoxIndex : public RefCounted {
	GDCLASS(LoomBoxIndex, RefCounted)

public:
	void clear();
	int size() const;
	bool insert(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes);
	PackedInt32Array query(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes, bool p_return_hit) const;
	/// Positions (in the given arrays) of the boxes that touch at least one
	/// stored box (p_return_hit) or none (!p_return_hit), ascending. The
	/// mirror image of query(): it stops at the first stored box found.
	PackedInt32Array touching_any(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes, bool p_return_hit) const;
	/// For native callers: what insert(A) followed by query(B, p_return_hit)
	/// answers on a fresh index, without building one when A and B are small.
	static PackedInt32Array rows_touched(const PackedVector3Array &p_centers_a, const PackedVector3Array &p_sizes_a,
			const PackedVector3Array &p_centers_b, const PackedVector3Array &p_sizes_b, bool p_return_hit);
	/// For native callers: the stored boxes touching the given box, ascending.
	void touching_ids(const Vector3 &p_center, const Vector3 &p_size, std::vector<int32_t> &r_ids) const;
	PackedInt32Array greedy_insert(const PackedVector3Array &p_centers, const PackedVector3Array &p_sizes, bool p_return_rejected);

protected:
	static void _bind_methods();

private:
	struct Box {
		real_t lo[3];
		real_t hi[3];
	};

	struct CellRange {
		int64_t lo[3];
		int64_t hi[3];
		bool usable = false; // false: not finite, or covers too many cells
		int64_t cell_count = 0;
	};

	// A stored box covering more cells than this goes to the `wide` list.
	static const int64_t MAX_CELLS_PER_STORED_BOX = 512;
	// A query covering more cells than this scans every stored box instead.
	static const int64_t MAX_CELLS_PER_QUERY = 4096;

	std::vector<Box> boxes;
	std::vector<int32_t> wide;
	// The grid: an open-addressing table from cell key to the list of the
	// boxes stored in that cell, oldest first. Lists are chains in `links`.
	struct Cell {
		uint64_t key = 0;
		int32_t head = -1; // -1: free slot
		int32_t tail = -1;
	};
	struct Link {
		int32_t id;
		int32_t next;
	};
	std::vector<Cell> cells;
	std::vector<Link> links;
	size_t cells_used = 0;

	static size_t slot_of(uint64_t p_key, size_t p_mask);
	const Cell *find_cell(uint64_t p_key) const;
	void add_to_cell(uint64_t p_key, int32_t p_id);
	void grow_cells();
	real_t cell_size = 0; // 0 until the first box is stored

	static Box make_box(const Vector3 &p_center, const Vector3 &p_size);
	static bool touching(const Box &p_a, const Box &p_b);
	static uint64_t cell_key(int64_t p_x, int64_t p_y, int64_t p_z);

	void choose_cell_size(const Vector3 *p_sizes, int64_t p_count);
	CellRange cell_range(const Box &p_box, int64_t p_limit) const;
	void store(const Box &p_box);

	template <typename Visitor>
	void visit_touching(const Box &p_box, Visitor &&p_visit) const;
};

} // namespace godot
