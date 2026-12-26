// What stands in the ground takes on the ground's own surface where it meets
// it: the lowest centimetres of a trunk, a rock or a log are drawn as the
// forest floor beside them, with a broken edge, so there is no hard line
// where one goes into the other.

#include "ground_layers.gdshaderinc"

// The height of the ground over the whole terrain, and how a world position
// maps onto it: (x, z of its corner, 1 / its width, 1 / its depth). The scene
// sets both when it starts; without them nothing is blended.
uniform sampler2D terrain_heights : filter_linear, repeat_disable;
uniform vec4 terrain_rect = vec4(0.0);
// Metres above the ground over which the ground fades out.
uniform float ground_blend_height = 0.2;

// How much of the ground shows at `world` (0 to 1), and the ground there.
// `normal` is the surface's own, in world space.
float blend_into_ground(vec3 world, vec3 normal, float away, out Ground ground) {
	if (terrain_rect.z <= 0.0) {
		return 0.0;
	}
	float above = world.y - texture(terrain_heights, (world.xz - terrain_rect.xy) * terrain_rect.zw).r;
	// The edge wanders up and down with fine noise.
	float reach = ground_blend_height * (0.35 + 1.3 * texture(patch_noise, world.xz / 1.7 + vec2(world.y * 0.31)).r);
	float amount = smoothstep(reach, reach * 0.3, above);
	if (amount > 0.0) {
		// On an upright face the ground is unrolled up it: going up the face
		// reads the ground further out, as if the floor were folded up against
		// it. (Read straight down, a wall would show one line of the ground
		// drawn out into streaks.)
		vec2 outward = normal.xz * (1.0 - abs(normal.y));
		vec2 at = world.xz + outward * max(above, 0.0) * 1.5;
		ground = ground_at(at, 0.97, away, dFdx(at), dFdy(at), false);
	}
	return amount;
}
