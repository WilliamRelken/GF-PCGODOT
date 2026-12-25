# Downloads Poly Haven assets (CC0) by id: python3 -I fetch_polyhaven.py <dest> <kind> <res> <id>...
# kind: gltf (a model with its textures) or tex (the texture maps of a material, jpg).
import json, os, sys, urllib.request
dest, kind, res = sys.argv[1], sys.argv[2], sys.argv[3]
def get(url, path):
    if os.path.exists(path) and os.path.getsize(path) > 0:
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    req = urllib.request.Request(url, headers={"User-Agent": "asset-fetch/1.0"})
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=90) as r, open(path + ".part", "wb") as f:
                while True:
                    chunk = r.read(1 << 20)
                    if not chunk:
                        break
                    f.write(chunk)
            os.rename(path + ".part", path)
            return
        except OSError as error:
            print("retrying", os.path.basename(path), error, flush=True)
    raise SystemExit("could not download " + url)
for asset in sys.argv[4:]:
    req = urllib.request.Request("https://api.polyhaven.com/files/" + asset, headers={"User-Agent": "asset-fetch/1.0"})
    files = json.load(urllib.request.urlopen(req, timeout=60))
    folder = os.path.join(dest, asset)
    total = 0
    if kind == "gltf":
        entry = files["gltf"][res]["gltf"]
        get(entry["url"], os.path.join(folder, os.path.basename(entry["url"])))
        for rel, inc in entry.get("include", {}).items():
            get(inc["url"], os.path.join(folder, rel))
            total += inc["size"]
    else:
        for name in ("Diffuse", "nor_gl", "arm", "Displacement"):
            if name in files and res in files[name] and "jpg" in files[name][res]:
                e = files[name][res]["jpg"]
                get(e["url"], os.path.join(folder, os.path.basename(e["url"])))
                total += e["size"]
    print(asset, "ok", round(total / 1e6, 1), "MB", flush=True)
