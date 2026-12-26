# Realistic forest scene

`forest_realistic.tscn` is the forest test scene (`../forest_test`) with scanned
plants, rocks and ground instead of stand-in shapes: the same square kilometre of
hills, the same controls and the same benchmark, scattered at run time by
`graph_forest_realistic.tres` through a `LoomWorld3D`.

    godot --path demo res://forest_realistic/forest_realistic.tscn

W A S D to move, Shift to run, hold the right mouse button to look, F to fly,
Esc to quit. `FOREST_BENCH=<seconds>` flies a fixed route and prints frame
times; `FOREST_SHOT=<file.png>` saves a picture at the end (`FOREST_SHOT_LIFT=0`
keeps it at eye height).

## What is scattered, and in what order

The graph works in passes. Each pass places one kind of thing and fits it into
what the earlier passes left: a point is dropped when the box it takes up on
the ground touches the box of something already there (Difference), or it is
made more or less likely by how far it is from the nearest tree or solid
(Distance, then an Expression on the density).

| Pass | Cells | What | Fitted to |
|---|---|---|---|
| 1 | 32 m | Tall firs and pines (6 trees) | the slope and large patches of noise |
| 2 | 32 m | Young firs and pines, 4 to 11 m (6 trees) | the gaps between tall trees, clear of their trunks |
| 3 | 32 m | Boulders, then mossy rocks (13) | clear of trunks and young trees (rocks also of boulders) |
| 4 | 32 m | Logs (2, each in four rolls) | room to lie between trees and rocks |
| 5 | 32 m | Stumps (2) | clear of trees, rocks and logs |
| 6 | 32 m | Fallen branches and bark | mostly within a few metres of a trunk, off the solids |
| 7 | 16 m | Bushes, fir and pine saplings | the gaps between trees, off the solids |
| 8 | 16 m | Ferns; nettles, shrubs, periwinkle | more at the foot of a rock, log or trunk, off the solids |
| 9 | 16 m | Weeds, dandelions, sorrel; stones; grass | the gaps between trees, off the solids |
| far | 64 m | Baked pictures of the tall trees | the same rules and seeds as pass 1 |

"The solids" are the trunks, young stems, boulders, rocks, logs (as a row of
boxes along the log) and stumps. A 32 m cell works them out 8 m past its own
edges (`margin` of Get Execution Bounds): points are seeded by where they are,
so two neighbouring cells agree about the strip they both look at, and nothing
grows through a solid that belongs to the cell next door.

Trees, rocks, logs and stumps are then let down onto the ground (Settle On
Surface): the ground is read under the middle and the four ends of each
footprint, rocks and logs lean over to lie on the slope they find, and
everything comes down until no end is in the air, plus a few centimetres.
Trees stay upright apart from a random lean of up to 3 degrees (4 for young
trees) and stand on the low side of their foot.

Tall trees are drawn in full to 26 m, medium to 80 m, light to 150 m and as two
crossed pictures beyond; young trees in full to 26 m, medium to 70 m, pictures
beyond; rocks to 170 m; the undergrowth to 38-64 m, lighter past 14-22 m. The
distances are measured to the middle of a cell, because Godot shows or hides a
whole MultiMesh at once. All versions of a layer share one spawner seed, so a
tree stays the same tree when it changes version. The rules are in
`build_forest_realistic.gd`.

Three checks generate the forest and test this (each needs a window):

    godot --path demo -s res://forest_realistic/tools/check_fit.gd        # nothing stands inside a solid
    godot --path demo -s res://forest_realistic/tools/check_versions.gd   # every version of a tree is the same tree
    godot --path demo -s res://forest_realistic/tools/check_settled.gd    # no tree, rock, log or stump floats

## The ground

The floor is drawn in six layers that lie on top of each other
(`shaders/ground_layers.gdshaderinc`): bare soil, pine needles, leaf litter
with moss, grass, gravel, and mossy rock. Large patches of noise and the slope
say where each layer wants to be (grass in broad flat patches, gravel and rock
as the ground steepens, litter and bare soil in smaller patches, needles
everywhere else). Which one shows at a given spot is then decided by height,
texel by texel: every layer carries the height of its surface, and the highest
wins, so needles fill the hollows between stones and soil shows through thin
grass instead of the layers fading into each other. The maps of all layers are
packed as texture arrays (`textures/ground_layers_*.jpg`, 3 x 2 squares each;
the blue channel of the third holds the height).

Trunks, rocks, logs and stumps use the same layers at their foot
(`shaders/ground_blend.gdshaderinc`): the lowest centimetres of each are drawn
as the forest floor beside them and lit like the ground. Where the two meet
they interlock like the ground's own layers: the ground fills the cracks of
the surface first and leaves its ridges showing, and above that line the
surface is soiled by the ground, less and less over three times the height. For this the
scene hands their materials the height of the ground as a texture when it
starts (`_tell_materials_about_the_ground` in `forest_realistic.gd`).

## What the picture costs

`tools/profile_render.gd` stands at four places on the benchmark route and
measures the GPU time of a frame with one thing switched off at a time (a kind
of mesh, the sun's shadow, the ambient occlusion), at the window's size and at
four times the pixels:

    godot --path demo --resolution 1920x1080 --disable-vsync -s res://forest_realistic/tools/profile_render.gd

Three things it found shape the scene:

- Needle cards are drawn many layers deep, and with ambient occlusion on each
  layer is shaded twice. The tree crowns therefore read no normal map and no
  roughness map (`normal_strength = 0`, `fixed_roughness` in
  `foliage.gdshader`); this alone was a quarter of the frame.
- A tree near the camera does not cast its own shadow: an unseen copy of its
  next lighter version does (`"shadow"` in the bands of
  `build_forest_realistic.gd`).
- The sun's shadow is not blended between its splits, and the tall trees go
  to their lightest version at 62 m.

## Wind

Needles, leaves and grass (`shaders/foliage.gdshader`) and the wood of the
trees (`shaders/wood.gdshader`) move by the same rule, `shaders/wind.gdshaderinc`:
gusts roll through the forest downwind, each plant leans with the gust and
swings at its own pace, branches bob the further they reach from the stem, and
single cards flutter. The lean depends only on the height above the root, and
all tree materials share one setting (`TREE_WIND` in `build_assets.gd`), so a
crown stays on its branches and the far pictures lean like the trees they
stand for. `wind_strength`, `wind_speed` and `wind_direction` are material
parameters.

## Assets and licence

Everything in `textures/` and `meshes/` is made from assets published by
[Poly Haven](https://polyhaven.com) under CC0 1.0 (public domain, no
attribution required; given here anyway):

| Used for | Poly Haven asset |
|---|---|
| Firs, twig cards | https://polyhaven.com/a/fir_tree_01 |
| Pines, pine twig cards | https://polyhaven.com/a/pine_tree_01 |
| Young firs | https://polyhaven.com/a/fir_sapling_medium |
| Young pines | https://polyhaven.com/a/pine_sapling_medium |
| Saplings | https://polyhaven.com/a/fir_sapling, https://polyhaven.com/a/pine_sapling_small |
| Bushes, shrubs | https://polyhaven.com/a/shrub_02, https://polyhaven.com/a/shrub_03 |
| Ferns | https://polyhaven.com/a/fern_02 |
| Small plants | https://polyhaven.com/a/nettle_plant, https://polyhaven.com/a/periwinkle_plant, https://polyhaven.com/a/weed_plant_02, https://polyhaven.com/a/dandelion_01, https://polyhaven.com/a/shrub_sorrel_01 |
| Grass | https://polyhaven.com/a/grass_medium_01 |
| Rocks | https://polyhaven.com/a/rock_moss_set_01, https://polyhaven.com/a/rock_moss_set_02 |
| Boulder, stones | https://polyhaven.com/a/boulder_01, https://polyhaven.com/a/rock_07, https://polyhaven.com/a/rock_09, https://polyhaven.com/a/stone_01 |
| Stumps | https://polyhaven.com/a/tree_stump_01, https://polyhaven.com/a/tree_stump_02 |
| Logs | https://polyhaven.com/a/dead_tree_trunk, https://polyhaven.com/a/dead_tree_trunk_02 |
| Branches, bark | https://polyhaven.com/a/dry_branches_medium_01, https://polyhaven.com/a/bark_debris_01 |
| Ground | https://polyhaven.com/a/forrest_ground_03, https://polyhaven.com/a/forrest_ground_01, https://polyhaven.com/a/brown_mud_02, https://polyhaven.com/a/forest_leaves_02, https://polyhaven.com/a/forest_ground_04, https://polyhaven.com/a/mossy_rock |
| Sky | https://polyhaven.com/a/kloofendal_48d_partly_cloudy_puresky |

The meshes are not the originals. The trees come as film models of 0.4 to 7
million triangles with every needle modelled; here the needles are grouped
into clusters and each cluster is replaced by a card with a twig picture from
the tree's own leaf map, in up to three weights, plus a baked picture for the
far distance. Every branch, and the trunk in the lighter versions, is rebuilt
as a plain tube through the original (simplifying thin tubes tears them into
loose shards); rocks and dead wood are simplified, and the trunks use a
repeating bark map. Small plants keep their stems and a share of their leaves
in the far version; some are scans of young plants and are scaled up.

## Rebuilding the assets

The sources (about 2 GB) are not in the repository.

    demo/forest_realistic/tools/prepare_sources.sh <work folder>
    cd demo
    godot --headless --path . --import
    FOREST_REDUCED=<work folder>/reduced FOREST_MODELS=<work folder>/polyhaven \
        godot --headless --path . -s res://forest_realistic/build_assets.gd
    godot --path . -s res://forest_realistic/bake_impostors.gd      # needs a window
    godot --headless --path . --import
    godot --headless --path . -s res://forest_realistic/build_forest_realistic.gd

`prepare_sources.sh` needs python3 with numpy, scipy and Pillow. Only the last
command is needed after changing the scattering rules.
