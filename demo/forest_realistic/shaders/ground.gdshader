// Forest floor: needle litter and leaf litter in large patches, mossy rock on steep slopes.
// The maps are laid over the ground by world position, so chunks meet without seams.
shader_type spatial;
render_mode diffuse_burley;

uniform sampler2D needles_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D needles_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D needles_arm : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D litter_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D litter_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D litter_arm : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_arm : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D patch_noise : filter_linear_mipmap, repeat_enable;
// Metres one copy of a map covers.
uniform float tile = 3.0;
uniform float rock_tile = 5.0;
uniform float patch_size = 90.0;
uniform float rock_from = 0.80;
uniform float rock_full = 0.62;
uniform vec3 tint : source_color = vec3(1.0);
// Past the distance where the undergrowth is drawn, the floor takes on its
// colour in patches, so the far ground does not look bare.
uniform vec3 undergrowth_colour : source_color = vec3(0.13, 0.19, 0.07);
uniform float undergrowth_from = 30.0;
uniform float undergrowth_full = 56.0;
uniform float undergrowth_cover = 0.8;

varying vec3 world_position;
varying vec3 world_normal;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	// The maps run along world X and Z.
	TANGENT = normalize(cross(NORMAL, vec3(0.0, 0.0, 1.0)));
	BINORMAL = normalize(cross(NORMAL, TANGENT));
}

// One map sampled at two sizes and mixed by distance, which hides the repeat far away.
vec4 spread(sampler2D map, vec2 at, float far) {
	return mix(texture(map, at), texture(map, at * 0.23 + vec2(0.37, 0.11)), far);
}

void fragment() {
	vec2 at = world_position.xz / tile;
	float far = smoothstep(18.0, 70.0, length(VERTEX)) * 0.75;
	float patches = texture(patch_noise, world_position.xz / patch_size).r;
	float litter = smoothstep(0.48, 0.62, patches + (texture(needles_arm, at * 0.5).g - 0.5) * 0.15);
	float rock = smoothstep(rock_from, rock_full, world_normal.y);
	vec2 rock_at = world_position.xz / rock_tile;

	vec3 albedo = mix(spread(needles_albedo, at, far).rgb, spread(litter_albedo, at, far).rgb, litter);
	vec3 normal = mix(spread(needles_normal, at, far).rgb, spread(litter_normal, at, far).rgb, litter);
	vec3 arm = mix(spread(needles_arm, at, far).rgb, spread(litter_arm, at, far).rgb, litter);
	albedo = mix(albedo, spread(rock_albedo, rock_at, far).rgb, rock);
	normal = mix(normal, spread(rock_normal, rock_at, far).rgb, rock);
	arm = mix(arm, spread(rock_arm, rock_at, far).rgb, rock);

	// Large soft variation in brightness, so the floor is not one even tone.
	float shade = mix(0.82, 1.08, texture(patch_noise, world_position.xz / (patch_size * 0.31) + vec2(0.5)).r);
	float clumps = texture(patch_noise, world_position.xz / 19.0 + vec2(0.21, 0.63)).r;
	float cover = smoothstep(undergrowth_from, undergrowth_full, length(VERTEX)) * smoothstep(0.34, 0.58, clumps) * (1.0 - rock) * undergrowth_cover;
	albedo = mix(albedo * tint * shade, undergrowth_colour * mix(0.7, 1.35, texture(needles_arm, at * 0.23).g), cover);
	ALBEDO = albedo;
	NORMAL_MAP = normal;
	AO = arm.r;
	ROUGHNESS = mix(arm.g, 0.75, cover);
	METALLIC = 0.0;
	SPECULAR = 0.25;
}
