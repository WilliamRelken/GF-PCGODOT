#!/bin/sh
# Downloads the Poly Haven sources of the realistic forest scene (about 2 GB)
# and prepares what build_assets.gd reads. Needs python3 with numpy, scipy and
# Pillow. Usage: prepare_sources.sh <work folder>
set -e
here=$(cd "$(dirname "$0")" && pwd)
work=${1:?give a work folder outside the project}
models=$work/polyhaven
reduced=$work/reduced
mkdir -p "$models" "$reduced" "$models/hdri"
python3 -I "$here/fetch_polyhaven.py" "$models" gltf 2k fern_02 grass_medium_01 rock_moss_set_01 rock_moss_set_02 tree_stump_01 tree_stump_02 dead_tree_trunk dry_branches_medium_01 \
	shrub_02 shrub_03 nettle_plant weed_plant_02 periwinkle_plant dandelion_01 shrub_sorrel_01 boulder_01 rock_07 rock_09 stone_01 \
	dead_tree_trunk_02 bark_debris_01 pine_sapling_small
python3 -I "$here/fetch_polyhaven.py" "$models" gltf 1k fir_sapling fir_tree_01 fir_sapling_medium pine_sapling_medium pine_tree_01
python3 -I "$here/fetch_polyhaven.py" "$models" tex 2k forrest_ground_03 forrest_ground_01 mossy_rock brown_mud_02 forest_leaves_02 forest_ground_04
base=https://dl.polyhaven.org/file/ph-assets
fetch() { [ -s "$2" ] || curl -sS -A "asset-fetch/1.0" -o "$2" "$1"; }
fetch $base/Models/png/1k/fir_tree_01/fir_tree_01_twig_alpha_1k.png "$models/fir_tree_01/textures/fir_tree_01_twig_alpha_1k.png"
fetch $base/Models/png/2k/fern_02/fern_02_alpha_2k.png "$models/fern_02/textures/fern_02_alpha_2k.png"
fetch $base/Models/png/2k/grass_medium_01/grass_medium_01_alpha_2k.png "$models/grass_medium_01/textures/grass_medium_01_alpha_2k.png"
fetch $base/HDRIs/hdr/2k/kloofendal_48d_partly_cloudy_puresky_2k.hdr "$models/hdri/kloofendal_48d_partly_cloudy_puresky_2k.hdr"
fetch $base/Models/png/1k/pine_tree_01/pine_tree_01_twig_alpha_1k.png "$models/pine_tree_01/textures/pine_tree_01_twig_alpha_1k.png"
for plant in shrub_02 shrub_03 nettle_plant weed_plant_02 dandelion_01 shrub_sorrel_01; do
	fetch $base/Models/png/1k/$plant/${plant}_alpha_1k.png "$models/$plant/textures/${plant}_alpha_1k.png"
done
fetch $base/Models/png/1k/periwinkle_plant/periwinkle_plant_opacity_1k.png "$models/periwinkle_plant/textures/periwinkle_plant_alpha_1k.png"
# Triangles of needle cards per fir and band (full, medium, light).
python3 -I "$here/reduce_cards.py" "$models/fir_tree_01/fir_tree_01_1k.gltf" "$reduced" fir \
	fir_tree_01_c_LOD0:16000,3000,500 fir_tree_01_b_LOD0:22000,4000,650 fir_tree_01_a_LOD0:30000,5500,900
python3 -I "$here/reduce_cards.py" "$models/fir_sapling/fir_sapling_1k.gltf" "$reduced" sapling \
	fir_sapling_a:1600,400,100 fir_sapling_b:1600,400,100 fir_sapling_c:1200,320,100
python3 -I "$here/reduce_cards.py" "$models/pine_tree_01/pine_tree_01_1k.gltf" "$reduced" pine \
	pine_tree_01_a_LOD0:28000,5000,850 pine_tree_01_b_LOD0:20000,3800,650 pine_tree_01_c_LOD0:25000,4500,750
python3 -I "$here/reduce_cards.py" "$models/fir_sapling_medium/fir_sapling_medium_1k.gltf" "$reduced" youngfir \
	fir_sapling_medium_a_LOD0:9000,1800,400 fir_sapling_medium_b_LOD0:7000,1500,350 fir_sapling_medium_c_LOD0:6000,1300,300
python3 -I "$here/reduce_cards.py" "$models/pine_sapling_medium/pine_sapling_medium_1k.gltf" "$reduced" youngpine \
	pine_sapling_medium_a_LOD0:10000,2000,450 pine_sapling_medium_b_LOD0:8000,1700,400 pine_sapling_medium_c_LOD0:6500,1400,320
python3 -I "$here/reduce_cards.py" "$models/pine_sapling_small/pine_sapling_small_2k.gltf" "$reduced" pinesap \
	pine_sapling_small_a:1400,360 pine_sapling_small_b:1200,320 pine_sapling_small_c:1200,320
g=grass_medium_01
python3 -I "$here/reduce_cards.py" "$models/$g/${g}_2k.gltf" "$reduced" grass \
	${g}_small_a_LOD0=small_a:220,60 ${g}_small_b_LOD0=small_b:200,60 ${g}_mid_b_LOD0=mid_b:260,70 ${g}_mid_c_LOD0=mid_c:260,70 \
	${g}_tall_a_LOD0=tall_a:160,50 ${g}_tall_b_LOD0=tall_b:160,50 ${g}_tall_c_LOD0=tall_c:160,50 ${g}_large_b_LOD0=large_b:320,80
python3 -I "$here/assemble_textures.py" "$models" "$here/../textures"
echo "Sources ready. Now, from the demo folder:"
echo "  FOREST_REDUCED=$reduced FOREST_MODELS=$models godot --headless --path . -s res://forest_realistic/build_assets.gd"
