# Minimal glTF reader for the Poly Haven models: primitives as numpy arrays.
import json, os
import numpy as np
CT = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
NC = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}
class Gltf:
    def __init__(self, path):
        self.path = path
        self.j = json.load(open(path))
        self.bufs = [np.memmap(os.path.join(os.path.dirname(path), b["uri"]), dtype=np.uint8, mode="r") for b in self.j["buffers"]]
    def accessor(self, i):
        a = self.j["accessors"][i]
        v = self.j["bufferViews"][a["bufferView"]]
        dt = np.dtype(CT[a["componentType"]])
        n = NC[a["type"]]
        start = v.get("byteOffset", 0) + a.get("byteOffset", 0)
        stride = v.get("byteStride", 0)
        buf = self.bufs[v["buffer"]]
        if stride and stride != dt.itemsize * n:
            raw = np.lib.stride_tricks.as_strided(buf[start:], shape=(a["count"], dt.itemsize * n), strides=(stride, 1))
            arr = np.ascontiguousarray(raw).view(dt).reshape(a["count"], n)
        else:
            arr = np.frombuffer(buf, dtype=dt, count=a["count"] * n, offset=start).reshape(a["count"], n)
        if a.get("normalized"):
            arr = arr.astype(np.float32) / np.iinfo(dt).max
        return arr
    def primitives(self):
        for ni, node in enumerate(self.j["nodes"]):
            if "mesh" not in node:
                continue
            mesh = self.j["meshes"][node["mesh"]]
            for p in mesh["primitives"]:
                yield node, self.j["materials"][p["material"]]["name"], p
