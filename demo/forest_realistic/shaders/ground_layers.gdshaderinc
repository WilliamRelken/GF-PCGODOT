// The forest floor as layers lying on top of each other: bare dirt, pine
// needles, leaf litter with moss, grass, gravel and mossy rock. Where each
// layer wants to be comes from large patches of noise and from the slope; which
// one shows at a given spot is then decided by height, texel by texel: the
// highest surface wins, so needles fill the hollows between stones and dirt
// shows through thin grass, instead of the layers fading into each other.
// Used by the ground itself and by everything that stands in it (ground_blend).

// One square per layer (see GROUND_LAYERS in tools/assemble_textures.py).
uniform sampler2DArray ground_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray ground_normal : filter_linear_mipmap_anisotropic, repeat_enable;
// Occlusion, roughness, height.
uniform sampler2DArray ground_arm : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D patch_noise : filter_linear_mipmap, repeat_enable;
// Metres one copy of a map covers.
uniform float ground_tile = 3.0;
uniform float rock_tile = 5.0;
uniform float patch_size = 90.0;
// How deep one layer reaches into the next where they meet; smaller is crisper.
uniform float layer_depth : hint_range(0.02, 1.0) = 0.22;
uniform vec3 ground_tint : source_color = vec3(0.78, 0.76, 0.72);

const int LAYERS = 6;
const int DIRT = 0;
const int NEEDLES = 1;
const int LITTER = 2;
const int GRASS = 3;
const int GRAVEL = 4;
const int ROCK = 5;

struct Ground {
	vec3 albedo;
	vec3 normal_map;
	float occlusion;
	float roughness;
	// Height of the surface within its layer, 0 to 1.
	float height;
};

// The ground at a place: `up` is the Y of its normal (1 on level ground),
// `away` the distance to the eye, `dx` and `dy` the screen steps of `xz`.
Ground ground_at(vec2 xz, float up, float away, vec2 dx, vec2 dy, bool with_normal) {
	float broad = texture(patch_noise, xz / patch_size).r;
	float medium = texture(patch_noise, xz / (patch_size * 0.31) + vec2(0.5)).r;
	float small = texture(patch_noise, xz / 19.0 + vec2(0.21, 0.63)).r;
	float fine = texture(patch_noise, xz / 7.3 + vec2(0.7, 0.1)).r;

	// How much each layer wants to be here.
	float cover[LAYERS];
	cover[ROCK] = smoothstep(0.80, 0.62, up);
	cover[GRAVEL] = max(smoothstep(0.93, 0.83, up) * 0.9, smoothstep(0.60, 0.70, fine) * smoothstep(0.48, 0.60, medium) * 0.7);
	cover[GRASS] = smoothstep(0.54, 0.66, broad) * smoothstep(0.86, 0.95, up);
	cover[LITTER] = smoothstep(0.50, 0.62, medium) * 0.9;
	cover[NEEDLES] = 0.75 * (1.0 - cover[GRASS] * 0.6);
	cover[DIRT] = 0.3 + smoothstep(0.58, 0.70, small) * 0.6;

	// The surface heights decide between them.
	vec2 at = xz / ground_tile;
	vec2 rock_at = xz / rock_tile;
	vec3 arm[LAYERS];
	float level[LAYERS];
	float highest = -1.0;
	for (int i = 0; i < LAYERS; i++) {
		level[i] = -1.0;
		if (cover[i] > 0.01) {
			float scale = i == ROCK ? ground_tile / rock_tile : 1.0;
			arm[i] = textureGrad(ground_arm, vec3(i == ROCK ? rock_at : at, float(i)), dx / ground_tile * scale, dy / ground_tile * scale).rgb;
			level[i] = cover[i] * 1.4 + arm[i].b * 0.6;
			highest = max(highest, level[i]);
		}
	}

	// Far away each map is also read much larger, which hides its repeat.
	float far = smoothstep(18.0, 70.0, away) * 0.75;
	Ground ground = Ground(vec3(0.0), vec3(0.0), 0.0, 0.0, 0.0);
	float total = 0.0;
	for (int i = 0; i < LAYERS; i++) {
		float share = level[i] - (highest - layer_depth);
		if (share > 0.0) {
			float scale = i == ROCK ? ground_tile / rock_tile : 1.0;
			vec3 where = vec3(i == ROCK ? rock_at : at, float(i));
			vec2 gx = dx / ground_tile * scale;
			vec2 gy = dy / ground_tile * scale;
			vec3 colour = textureGrad(ground_albedo, where, gx, gy).rgb;
			if (far > 0.0) {
				colour = mix(colour, textureGrad(ground_albedo, vec3(where.xy * 0.23 + vec2(0.37, 0.11), where.z), gx * 0.23, gy * 0.23).rgb, far);
			}
			ground.albedo += colour * share;
			if (with_normal) {
				ground.normal_map += textureGrad(ground_normal, where, gx, gy).rgb * share;
			}
			ground.occlusion += arm[i].r * share;
			ground.roughness += arm[i].g * share;
			ground.height += arm[i].b * share;
			total += share;
		}
	}
	// Large soft variation in brightness, so the floor is not one even tone.
	float shade = mix(0.82, 1.08, medium);
	ground.albedo = ground.albedo / total * ground_tint * shade;
	ground.normal_map /= total;
	ground.occlusion /= total;
	ground.roughness /= total;
	ground.height /= total;
	return ground;
}
