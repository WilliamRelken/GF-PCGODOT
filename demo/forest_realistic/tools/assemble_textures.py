# Copies the Poly Haven texture maps the forest scene uses into the project,
# merging each leaf colour map with its transparency map into one RGBA image.
# python3 -I assemble_textures.py <polyhaven folder> <project textures folder>
import os, shutil, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from twig_boxes import CARDS
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
def grey(path):
    im = Image.open(path)
    if im.mode.startswith("I"):
        # 16-bit maps: PIL would clip them instead of scaling.
        im = im.point(lambda v: v / 257.0).convert("L")
    return im.convert("L")
def settings(out, normal=False, cutout=False):
    """Import settings for a new texture; Godot completes the file on import."""
    path = os.path.join(dst, out + ".import")
    if os.path.exists(path):
        return
    open(path, "w").write("""[remap]

importer="texture"
type="CompressedTexture2D"

[deps]

source_file="res://forest_realistic/textures/%s"

[params]

compress/mode=2
compress/normal_map=%d
mipmaps/generate=true
mipmaps/preserve_alpha_test_coverage=%s
""" % (out, 1 if normal else 2, "true" if cutout else "false"))
def rgba(asset, colour, alpha, out, size=None):
    settings(out, cutout=True)
    c = Image.open(os.path.join(src, asset, "textures", colour)).convert("RGB")
    a = grey(os.path.join(src, asset, "textures", alpha))
    if a.size != c.size:
        a = a.resize(c.size, Image.LANCZOS)
    im = Image.merge("RGBA", (*c.split(), a))
    if size:
        im = im.resize((size, size), Image.LANCZOS)
    im.save(os.path.join(dst, out), optimize=True)
def only_the_twigs(out, boxes):
    """A card shows one box of the leaf map. Whatever else of the map reaches
    into a box (a neighbouring twig, a branch, the filling around the patches)
    would show as a loose speck at the card's corner: inside each box only the
    twig itself, the largest connected shape, stays opaque."""
    import numpy as np
    from scipy import ndimage
    path = os.path.join(dst, out)
    image = Image.open(path)
    pixels = np.array(image)
    scale = pixels.shape[0] / 1024.0
    for x0, x1, y0, y1 in boxes:
        x0, x1, y0, y1 = (int(round(v * scale)) for v in (x0, x1, y0, y1))
        alpha = pixels[y0:y1, x0:x1, 3]
        labels, count = ndimage.label(alpha > 40, structure=np.ones((3, 3)))
        if count < 2:
            continue
        spans = [(s[0].stop - s[0].start) * (s[1].stop - s[1].start) for s in ndimage.find_objects(labels)]
        alpha[labels != 1 + int(np.argmax(spans))] = 0
    Image.fromarray(pixels).save(path)

def copy(asset, name, out, sub="textures", size=None):
    if not out.endswith(".hdr"):
        settings(out, normal=out.endswith("_normal.jpg"))
    p = os.path.join(src, asset, sub, name) if sub else os.path.join(src, asset, name)
    if size:
        Image.open(p).convert("RGB").resize((size, size), Image.LANCZOS).save(os.path.join(dst, out), quality=90)
    else:
        shutil.copyfile(p, os.path.join(dst, out))
rgba("fir_tree_01", "fir_tree_01_twig_diff_1k.jpg", "fir_tree_01_twig_alpha_1k.png", "fir_twig_albedo.png")
only_the_twigs("fir_twig_albedo.png", CARDS["fir_tree_01_twig"])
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
rgba("pine_tree_01", "pine_tree_01_twig_diff_1k.jpg", "pine_tree_01_twig_alpha_1k.png", "pine_twig_albedo.png")
only_the_twigs("pine_twig_albedo.png", CARDS["pine_tree_01_twig"])
for stem, out, kinds in (("pine_tree_01_twig", "pine_twig", ("nor_gl", "arm")), ("pine_tree_01_bark", "pine_bark", ("diff", "nor_gl", "arm"))):
    for kind in kinds:
        copy("pine_tree_01", "%s_%s_1k.jpg" % (stem, kind), "%s_%s.jpg" % (out, {"nor_gl": "normal", "arm": "arm", "diff": "albedo"}[kind]))
# Small plants (colour and transparency into one image) and more solid things.
for asset, out in (("shrub_02", "bush"), ("shrub_03", "shrub"), ("nettle_plant", "nettle"), ("weed_plant_02", "weed"),
        ("periwinkle_plant", "periwinkle"), ("dandelion_01", "dandelion"), ("shrub_sorrel_01", "sorrel")):
    rgba(asset, asset + "_diff_2k.jpg", asset + "_alpha_1k.png", out + "_albedo.png", 1024)
    for kind in ("nor_gl", "arm"):
        copy(asset, "%s_%s_2k.jpg" % (asset, kind), "%s_%s.jpg" % (out, {"nor_gl": "normal", "arm": "arm"}[kind]), size=512)
    # Some of these come with an empty occlusion channel, which would turn the plant black in the shade.
    arm = Image.open(os.path.join(dst, out + "_arm.jpg"))
    r, g, b = arm.split()
    if sum(r.resize((32, 32)).tobytes()) / 1024.0 < 40:
        Image.merge("RGB", (Image.new("L", arm.size, 255), g, b)).save(os.path.join(dst, out + "_arm.jpg"), quality=90)
for asset, out, size in (("boulder_01", "boulder", 1024), ("dead_tree_trunk_02", "log_2", 1024), ("bark_debris_01", "bark_debris", 512),
        ("rock_07", "stone_a", 512), ("rock_09", "stone_b", 512), ("stone_01", "stone_c", 512)):
    for kind in ("diff", "nor_gl", "arm"):
        copy(asset, "%s_%s_2k.jpg" % (asset, kind), "%s_%s.jpg" % (out, {"nor_gl": "normal", "arm": "arm", "diff": "albedo"}[kind]), size=size)
# The ground is drawn in layers that lie on top of each other (see
# shaders/ground_layers.gdshaderinc). Each kind of map is one picture of 3 x 2
# squares that Godot imports as a texture array, in this order:
GROUND_LAYERS = ("brown_mud_02", "forrest_ground_03", "forest_leaves_02", "forrest_ground_01", "forest_ground_04", "mossy_rock")
def ground_layers(size=2048):
    import glob
    sheets = {kind: Image.new("RGB", (size * 3, size * 2)) for kind in ("albedo", "normal", "arm")}
    for at, asset in enumerate(GROUND_LAYERS):
        def read(kind):
            return Image.open(glob.glob(os.path.join(src, asset, "%s_%s*_2k.jpg" % (asset, kind)))[0])
        where = ((at % 3) * size, (at // 3) * size)
        sheets["albedo"].paste(read("diff").convert("RGB").resize((size, size), Image.LANCZOS), where)
        sheets["normal"].paste(read("nor_gl").convert("RGB").resize((size, size), Image.LANCZOS), where)
        # Occlusion, roughness, and in place of the unused metal channel the
        # height of the surface, stretched to the full range: the layers are
        # blended by it, so that one fills the hollows of another.
        occlusion, roughness, _ = read("arm").convert("RGB").resize((size, size), Image.LANCZOS).split()
        height = grey(glob.glob(os.path.join(src, asset, "%s_disp*_2k.*" % asset))[0]).resize((size, size), Image.LANCZOS)
        low, high = height.getextrema()
        height = height.point(lambda v: (v - low) * 255.0 / max(high - low, 1))
        sheets["arm"].paste(Image.merge("RGB", (occlusion, roughness, height)), where)
    for kind, sheet in sheets.items():
        out = "ground_layers_%s.jpg" % kind
        sheet.save(os.path.join(dst, out), quality=88)
        path = os.path.join(dst, out + ".import")
        if not os.path.exists(path):
            open(path, "w").write("""[remap]

importer="2d_array_texture"
type="CompressedTexture2DArray"

[deps]

source_file="res://forest_realistic/textures/%s"

[params]

compress/mode=2
compress/channel_pack=0
mipmaps/generate=true
slices/horizontal=3
slices/vertical=2
""" % out)
ground_layers()
copy("hdri", "kloofendal_48d_partly_cloudy_puresky_2k.hdr", "sky_partly_cloudy_2k.hdr", sub=None)
print(len(os.listdir(dst)), "files")
