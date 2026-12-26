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
// `normal` is the surface's own, in world space. `relief` says how far the
// surface stands out at this spot (0 in a crack, 1 on a ridge; its occlusion
// map will do): the ground fills the cracks first and leaves the ridges
// showing, so the two interlock the way the ground's own layers do. `stain`
// is how much the surface above the ground line is soiled by it (0 to 1): it
// fades out over three times the blend height.
float blend_into_ground(vec3 world, vec3 normal, float away, float relief, out Ground ground, out float stain) {
	stain = 0.0;
	if (terrain_rect.z <= 0.0 || ground_blend_height <= 0.0) {
		return 0.0;
	}
	float above = world.y - texture(terrain_heights, (world.xz - terrain_rect.xy) * terrain_rect.zw).r;
	// The line wanders up and down in broad waves.
	float reach = ground_blend_height * (0.55 + 0.9 * texture(patch_noise, world.xz / 1.7 + vec2(world.y * 0.31)).r);
	if (above > reach * 3.0) {
		return 0.0;
	}
	// On an upright face the ground is unrolled up it: going up the face
	// reads the ground further out, as if the floor were folded up against
	// it. (Read straight down, a wall would show one line of the ground
	// drawn out into streaks.)
	vec2 outward = normal.xz * (1.0 - abs(normal.y));
	vec2 at = world.xz + outward * max(above, 0.0) * 1.5;
	ground = ground_at(at, 0.97, away, dFdx(at), dFdy(at), false);
	// 1 at the ground, 0 at the top of the reach; the heights of the two
	// surfaces and a fine grain then decide spot by spot.
	float low = 1.0 - above / reach;
	float grain = texture(patch_noise, at / 0.37 + vec2(0.13, 0.57)).r - 0.5;
	stain = pow(clamp(1.0 - above / (reach * 3.0), 0.0, 1.0), 2.0);
	return smoothstep(0.3, 0.7, low + (ground.height - relief) * 0.45 + grain * 0.5);
}
