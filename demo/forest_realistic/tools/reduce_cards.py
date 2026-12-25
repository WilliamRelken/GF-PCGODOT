# Cuts the Poly Haven plants down for real-time use.
#
# The firs and the fir saplings are modelled needle by needle (millions of
# triangles). Their needles are grouped into clusters and each cluster becomes
# a card showing a whole twig from the fir's own leaf map (twig_cards). The
# grass clumps are blade cards already: each band keeps a random share of them
# and enlarges the kept ones so the clump covers the same area (reduce_cards).
# Trunks and branches are written whole; build_assets.gd simplifies them.
#
# python3 -I reduce_cards.py <source gltf> <out folder> <prefix> <node[=label]:triangles per band,...> ...
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from gltf_read import Gltf

def components(idx):
    lo = idx.min(1); hi = idx.max(1)
    order = np.argsort(lo, kind="stable")
    hi_run = np.maximum.accumulate(hi[order])
    breaks = np.nonzero(lo[order][1:] > hi_run[:-1])[0] + 1
    comp_of_sorted = np.zeros(len(idx), dtype=np.int64)
    comp_of_sorted[breaks] = 1
    comp_of_sorted = np.cumsum(comp_of_sorted)
    comp_of_tri = np.empty(len(idx), dtype=np.int64)
    comp_of_tri[order] = comp_of_sorted
    return comp_of_tri, int(comp_of_sorted[-1]) + 1

def reduce_cards(pos, nor, uv, idx, budget, max_extent, rng):
    comp_of_tri, count = components(idx)
    comp_of_vertex = np.full(len(pos), -1, dtype=np.int64)
    comp_of_vertex[idx.reshape(-1)] = np.repeat(comp_of_tri, 3)
    used = comp_of_vertex >= 0
    cv = comp_of_vertex[used]
    n = np.bincount(cv, minlength=count).astype(np.float64)
    center = np.stack([np.bincount(cv, weights=pos[used, k], minlength=count) / n for k in range(3)], 1)
    lo = np.full((count, 3), np.inf); hi = np.full((count, 3), -np.inf)
    np.minimum.at(lo, cv, pos[used]); np.maximum.at(hi, cv, pos[used])
    extent = np.linalg.norm(hi - lo, axis=1)
    tris = np.bincount(comp_of_tri, minlength=count)
    order = rng.permutation(count)
    keep_n = int(np.searchsorted(np.cumsum(tris[order]), budget))
    keep_n = max(1, min(count, keep_n))
    kept = np.zeros(count, dtype=bool)
    kept[order[:keep_n]] = True
    share = tris[kept].sum() / tris.sum()
    scale = np.sqrt(1.0 / share)
    per_comp = np.minimum(scale, np.maximum(1.0, max_extent / np.maximum(extent, 1e-6)))
    vmask = used & kept[np.where(used, comp_of_vertex, 0)]
    remap = np.full(len(pos), -1, dtype=np.int64)
    remap[vmask] = np.arange(vmask.sum())
    c = center[comp_of_vertex[vmask]]
    s = per_comp[comp_of_vertex[vmask]][:, None]
    new_pos = (c + (pos[vmask] - c) * s).astype(np.float32)
    new_idx = remap[idx[kept[comp_of_tri]]]
    return new_pos, nor[vmask], uv[vmask], new_idx.astype(np.uint32), share, scale

# Pixel boxes (x0, x1, y0, y1) of the twig pictures in a 1024 px leaf map, tip at the top.
CARDS = {
    "fir_tree_01_twig": [(190, 430, 44, 323), (665, 964, 49, 382), (502, 650, 262, 413), (309, 664, 406, 798), (646, 979, 459, 854)],
}
# The sapling's own leaf map has no twig pictures; it is the same species, so it borrows the fir's.
CARDS["fir_sapling_twigs"] = CARDS["fir_tree_01_twig"]
# The young firs' leaf map is laid out like the grown firs', so they share the pictures (and the texture).
CARDS["fir_sapling_medium_twigs"] = CARDS["fir_tree_01_twig"]
# The pine leaf map has one upright twig; the young pines and the pine saplings use it too.
CARDS["pine_tree_01_twig"] = [(40, 225, 45, 440)]
CARDS["pine_sapling_medium_twig"] = CARDS["pine_tree_01_twig"]
CARDS["pine_sapling_small_twig"] = CARDS["pine_tree_01_twig"]

def twig_cards(pos, idx, budget, crossed, boxes, rng, grow=1.0):
    """Needles modelled one by one are grouped into clusters, and each cluster
    becomes a card (two crossed cards when `crossed`) showing a whole twig,
    laid along the cluster and pointing away from the trunk."""
    from scipy.spatial import cKDTree
    comp_of_tri, count = components(idx)
    comp_of_vertex = np.full(len(pos), -1, dtype=np.int64)
    comp_of_vertex[idx.reshape(-1)] = np.repeat(comp_of_tri, 3)
    used = comp_of_vertex >= 0
    cv = comp_of_vertex[used]
    n = np.bincount(cv, minlength=count).astype(np.float64)
    pts = np.stack([np.bincount(cv, weights=pos[used, k], minlength=count) / n for k in range(3)], 1)
    k = max(1, min(count // 4, budget // (4 if crossed else 2)))
    seeds = pts[rng.choice(count, k, replace=False)]
    for _ in range(3):
        _, owner = cKDTree(seeds).query(pts)
        members = np.bincount(owner, minlength=k).astype(np.float64)
        keep = members > 0
        seeds = np.stack([np.bincount(owner, weights=pts[:, a], minlength=k) for a in range(3)], 1)[keep] / members[keep][:, None]
        k = len(seeds)
    _, owner = cKDTree(seeds).query(pts)
    members = np.bincount(owner, minlength=k).astype(np.float64)
    center = np.stack([np.bincount(owner, weights=pts[:, a], minlength=k) for a in range(3)], 1) / np.maximum(members, 1)[:, None]
    d = pts - center[owner]
    cov = np.zeros((k, 3, 3))
    for a in range(3):
        for b2 in range(a, 3):
            cov[:, a, b2] = cov[:, b2, a] = np.bincount(owner, weights=d[:, a] * d[:, b2], minlength=k) / np.maximum(members, 1)
    values, vectors = np.linalg.eigh(cov)
    d1 = vectors[:, :, 2]; d2 = vectors[:, :, 1]; d3 = vectors[:, :, 0]
    radial = center * np.array([1.0, 0.0, 1.0])
    radial /= np.maximum(np.linalg.norm(radial, axis=1), 1e-6)[:, None]
    flip = np.sign((d1 * (radial + np.array([0.0, 0.25, 0.0]))).sum(1)); flip[flip == 0] = 1
    d1 = d1 * flip[:, None]
    up = np.sign(d3[:, 1]); up[up == 0] = 1
    d3 = d3 * up[:, None]
    good = members >= 3
    half_len = (1.9 * np.sqrt(np.maximum(values[:, 2], 0)) + 0.04) * grow
    choice = rng.integers(0, len(boxes), k)
    box = np.array(boxes, dtype=np.float64)[choice]
    aspect = (box[:, 1] - box[:, 0]) / (box[:, 3] - box[:, 2])
    half_wid = np.maximum(half_len * aspect, (1.9 * np.sqrt(np.maximum(values[:, 1], 0)) + 0.03) * grow)
    normal = radial * 0.55 + np.array([0.0, 0.55, 0.0]) + d3 * 0.3
    normal /= np.linalg.norm(normal, axis=1)[:, None]
    u0 = box[:, 0] / 1024; u1 = box[:, 1] / 1024; v0 = box[:, 2] / 1024; v1 = box[:, 3] / 1024
    out_pos = []; out_nor = []; out_uv = []; out_idx = []
    base = 0
    sel = np.nonzero(good)[0]
    for side in ([d2, d3] if crossed else [d2]):
        w = side[sel] * half_wid[sel][:, None] if side is d2 else side[sel] * (half_wid[sel] * 0.8)[:, None]
        l = d1[sel] * half_len[sel][:, None]
        c = center[sel]
        quad = np.stack([c - l - w, c - l + w, c + l + w, c + l - w], 1).reshape(-1, 3)
        uv = np.stack([np.stack([u0[sel], v1[sel]], 1), np.stack([u1[sel], v1[sel]], 1), np.stack([u1[sel], v0[sel]], 1), np.stack([u0[sel], v0[sel]], 1)], 1).reshape(-1, 2)
        nor = np.repeat(normal[sel], 4, axis=0)
        q = np.arange(len(sel)) * 4 + base
        tri = np.stack([q, q + 1, q + 2, q, q + 2, q + 3], 1).reshape(-1, 3)
        out_pos.append(quad); out_nor.append(nor); out_uv.append(uv); out_idx.append(tri)
        base += len(sel) * 4
    return (np.concatenate(out_pos).astype(np.float32), np.concatenate(out_nor).astype(np.float32), np.concatenate(out_uv).astype(np.float32),
            np.concatenate(out_idx).astype(np.uint32), len(sel), float(np.median(half_len[sel]) * 2))

def main():
    src, out, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
    g = Gltf(src)
    wanted = {}
    labels = {}
    for spec in sys.argv[4:]:
        node, budgets = spec.split(":")
        if "=" in node:
            node, label = node.split("=")
            labels[node] = label
        wanted[node] = [int(b) for b in budgets.split(",")]
    for node_name, budgets in wanted.items():
        parts = {}
        for node, mat, p in g.primitives():
            if node["name"] != node_name:
                continue
            a = p["attributes"]
            pos = np.asarray(g.accessor(a["POSITION"]), dtype=np.float32)
            nor = np.asarray(g.accessor(a["NORMAL"]), dtype=np.float32)
            uv = np.asarray(g.accessor(a["TEXCOORD_0"]), dtype=np.float32) if "TEXCOORD_0" in a else np.zeros((len(pos), 2), np.float32)
            idx = np.asarray(g.accessor(p["indices"])).reshape(-1, 3).astype(np.int64)
            parts[mat] = (pos, nor, uv, idx)
        for band, budget in zip("ABC", budgets):
            label = labels.get(node_name, node_name.split("_")[-2] if node_name.endswith("LOD0") else node_name.split("_")[-1])
            name = "%s_%s_%s" % (prefix, label, band)
            surfaces = []
            blob = bytearray()
            for mat, (pos, nor, uv, idx) in parts.items():
                if mat in CARDS:
                    rng = np.random.default_rng(1234)
                    pos2, nor2, uv2, idx2, cards, length = twig_cards(pos, idx, budget, band != "C", CARDS[mat], rng, {"A": 1.5, "B": 1.6, "C": 1.8}[band])
                    note = "%d twig cards, typically %.2f m long" % (cards, length)
                elif "twig" in mat or "grass" in mat:
                    rng = np.random.default_rng(1234)
                    max_extent = {"A": 0.9, "B": 1.6, "C": 3.0}[band]
                    pos2, nor2, uv2, idx2, share, scale = reduce_cards(pos, nor, uv, idx, budget, max_extent, rng)
                    note = "kept %.2f%% of the cards, enlarged %.1fx" % (share * 100, scale)
                else:
                    pos2, nor2, uv2, idx2, note = pos, nor, uv, idx.astype(np.uint32), "whole"
                entry = {"material": mat, "verts": int(len(pos2)), "tris": int(len(idx2)), "note": note}
                for key, arr in (("pos", pos2), ("nor", nor2), ("uv", uv2), ("idx", idx2)):
                    entry[key] = len(blob)
                    blob += np.ascontiguousarray(arr).tobytes()
                surfaces.append(entry)
            json.dump({"name": name, "surfaces": surfaces}, open(os.path.join(out, name + ".json"), "w"), indent=1)
            open(os.path.join(out, name + ".bin"), "wb").write(blob)
            print(name, [(s["material"].split("_")[-1] if "trunk" not in s["material"] else "trunk", s["tris"], s["note"]) for s in surfaces], flush=True)

main()
