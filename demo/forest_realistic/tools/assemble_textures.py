# Copies the Poly Haven texture maps the forest scene uses into the project,
# merging each leaf colour map with its transparency map into one RGBA image.
# python3 -I assemble_textures.py <polyhaven folder> <project textures folder>
import os, shutil, sys
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
def rgba(asset, colour, alpha, out, size=None):
    c = Image.open(os.path.join(src, asset, "textures", colour)).convert("RGB")
    a = Image.open(os.path.join(src, asset, "textures", alpha)).convert("L")
    if a.size != c.size:
        a = a.resize(c.size, Image.LANCZOS)
    im = Image.merge("RGBA", (*c.split(), a))
    if size:
        im = im.resize((size, size), Image.LANCZOS)
    im.save(os.path.join(dst, out), optimize=True)
def copy(asset, name, out, sub="textures", size=None):
    p = os.path.join(src, asset, sub, name) if sub else os.path.join(src, asset, name)
    if size:
        Image.open(p).convert("RGB").resize((size, size), Image.LANCZOS).save(os.path.join(dst, out), quality=90)
    else:
        shutil.copyfile(p, os.path.join(dst, out))
rgba("fir_tree_01", "fir_tree_01_twig_diff_1k.jpg", "fir_tree_01_twig_alpha_1k.png", "fir_twig_albedo.png")
rgba("fern_02", "fern_02_diff_2k.jpg", "fern_02_alpha_2k.png", "fern_albedo.png", 1024)
rgba("grass_medium_01", "grass_medium_01_diff_2k.jpg", "grass_medium_01_alpha_2k.png", "grass_albedo.png", 1024)
for asset, stem, out, res in [
        ("fir_tree_01", "fir_tree_01_twig", "fir_twig", "1k"), ("fir_tree_01", "fir_tree_01_bark", "fir_bark", "1k"),
        ("fir_sapling", "fir_sapling_branches", "sapling_branch", "1k"),
        ("fern_02", "fern_02", "fern", "2k"), ("grass_medium_01", "grass_medium_01", "grass", "2k"),
        ("rock_moss_set_01", "rock_moss_set_01", "rock_set_1", "2k"), ("rock_moss_set_02", "rock_moss_set_02", "rock_set_2", "2k"),
        ("tree_stump_01", "tree_stump_01", "stump_1", "2k"), ("tree_stump_02", "tree_stump_02", "stump_2", "2k"),
        ("dead_tree_trunk", "dead_tree_trunk", "dead_trunk", "2k"), ("dry_branches_medium_01", "dry_branches_medium_01", "dry_branches", "2k")]:
    small = 1024 if res == "2k" and out in ("fern", "grass", "stump_1", "stump_2", "dead_trunk", "dry_branches") else None
    if out.startswith("rock_set"):
        # The rock sets ship a roughness map only: pack it as occlusion (white), roughness, metal (black).
        r = Image.open(os.path.join(src, asset, "textures", "%s_rough_%s.jpg" % (stem, res))).convert("L")
        Image.merge("RGB", (Image.new("L", r.size, 255), r, Image.new("L", r.size, 0))).save(os.path.join(dst, out + "_arm.jpg"), quality=90)
        for kind in ("nor_gl", "diff"):
            copy(asset, "%s_%s_%s.jpg" % (stem, kind, res), "%s_%s.jpg" % (out, {"nor_gl": "normal", "diff": "albedo"}[kind]))
        continue
    for kind in ("nor_gl", "arm") + (() if out in ("fir_twig", "sapling_twig", "fern", "grass") else ("diff",)):
        copy(asset, "%s_%s_%s.jpg" % (stem, kind, res), "%s_%s.jpg" % (out, {"nor_gl": "normal", "arm": "arm", "diff": "albedo"}[kind]), size=small)
for asset, out in (("forrest_ground_03", "ground_needles"), ("forrest_ground_01", "ground_litter"), ("mossy_rock", "ground_rock")):
    for kind in ("diff", "nor_gl", "arm"):
        copy(asset, "%s_%s_2k.jpg" % (asset, kind), "%s_%s.jpg" % (out, {"nor_gl": "normal", "arm": "arm", "diff": "albedo"}[kind]), sub=None, size=2048)
copy("hdri", "kloofendal_48d_partly_cloudy_puresky_2k.hdr", "sky_partly_cloudy_2k.hdr", sub=None)
print(len(os.listdir(dst)), "files")
