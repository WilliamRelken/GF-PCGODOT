# The twig pictures the needle cards show, shared by reduce_cards.py and assemble_textures.py.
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
