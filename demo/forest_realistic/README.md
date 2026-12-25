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

## What is scattered

| Layer | Cell | Drawn to | Versions |
|---|---|---|---|
| Firs (3 trees) | 32 m | 320 m | full to 26 m, medium to 80 m, light to 160 m, two crossed pictures beyond |
| Rocks (13), stumps, logs, branches | 32 m | 170 m / 110 m | one, with the engine's own levels of detail |
| Fir saplings (3) | 16 m | 52 m | full to 20 m, light beyond |
| Ferns (4) | 16 m | 52 m | full to 20 m, light beyond |
| Grass clumps (8) | 16 m | 46 m | full to 16 m, light beyond |

The distances are measured to the middle of a cell, because Godot shows or
hides a whole MultiMesh at once. The rules are in `build_forest_realistic.gd`.

## Assets and licence

Everything in `textures/` and `meshes/` is made from assets published by
[Poly Haven](https://polyhaven.com) under CC0 1.0 (public domain, no
attribution required; given here anyway):

| Used for | Poly Haven asset |
|---|---|
| Firs, twig cards | https://polyhaven.com/a/fir_tree_01 |
| Saplings | https://polyhaven.com/a/fir_sapling |
| Ferns | https://polyhaven.com/a/fern_02 |
| Grass | https://polyhaven.com/a/grass_medium_01 |
| Rocks | https://polyhaven.com/a/rock_moss_set_01, https://polyhaven.com/a/rock_moss_set_02 |
| Stumps | https://polyhaven.com/a/tree_stump_01, https://polyhaven.com/a/tree_stump_02 |
| Log | https://polyhaven.com/a/dead_tree_trunk |
| Branches | https://polyhaven.com/a/dry_branches_medium_01 |
| Ground | https://polyhaven.com/a/forrest_ground_03, https://polyhaven.com/a/forrest_ground_01, https://polyhaven.com/a/mossy_rock |
| Sky | https://polyhaven.com/a/kloofendal_48d_partly_cloudy_puresky |

The meshes are not the originals. The firs come as film models of 0.5 to 4
million triangles with every needle modelled; here the needles are grouped
into clusters and each cluster is replaced by a card with a twig picture from
the fir's own leaf map, in three weights, plus a baked picture for the far
distance. Trunks, rocks and wood are simplified, and the trunks use the fir's
repeating bark map.

## Rebuilding the assets

The sources (about 600 MB) are not in the repository.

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
