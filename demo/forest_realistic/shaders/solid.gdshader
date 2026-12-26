// Rocks, stumps, logs and other things that lie still: their own maps, and the
// forest floor where they go into the ground (ground_blend.gdshaderinc).
shader_type spatial;
render_mode diffuse_burley;

#include "ground_blend.gdshaderinc"

uniform sampler2D albedo_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D arm_map : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;

varying vec3 world_position;
varying vec3 world_normal;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec3 arm = texture(arm_map, UV).rgb;
	ALBEDO = texture(albedo_map, UV).rgb;
	NORMAL_MAP = texture(normal_map, UV).rgb;
	AO = arm.r;
	ROUGHNESS = arm.g;
	METALLIC = 0.0;
	SPECULAR = 0.3;
	Ground ground;
	float stain;
	float amount = blend_into_ground(world_position, normalize(world_normal), length(VERTEX), arm.r, ground, stain);
	if (stain > 0.0) {
		// Soiled by the ground it stands in, more so the nearer to it.
		ALBEDO = mix(ALBEDO, mix(ALBEDO, ground.albedo, 0.6) * 0.85, stain * 0.6);
		ROUGHNESS = mix(ROUGHNESS, max(ROUGHNESS, ground.roughness), stain);
	}
	if (amount > 0.0) {
		ALBEDO = mix(ALBEDO, ground.albedo, amount);
		AO = mix(AO, ground.occlusion, amount);
		ROUGHNESS = mix(ROUGHNESS, ground.roughness, amount);
		NORMAL_MAP_DEPTH = 1.0 - amount * 0.7;
		// Lit like the ground it turns into.
		NORMAL = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz, amount * 0.75));
	}
}
