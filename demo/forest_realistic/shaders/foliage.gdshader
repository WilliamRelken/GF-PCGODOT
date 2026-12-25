// Needles, fern fronds and grass: cut-out cards, lit from both sides, swaying in the wind.
shader_type spatial;
render_mode cull_disabled, depth_draw_opaque, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D arm_map : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform vec3 tint : source_color = vec3(1.0);
uniform float alpha_cut : hint_range(0.0, 1.0) = 0.45;
uniform float normal_strength : hint_range(0.0, 2.0) = 1.0;
uniform vec3 backlight : source_color = vec3(0.18, 0.24, 0.08);
// Off for cards that carry rounded normals of the whole crown.
uniform bool flip_back_faces = true;
// Small fast flutter of the single cards.
uniform float flutter = 0.01;

#include "wind.gdshaderinc"

void vertex() {
	VERTEX += wind_offset_local(MODEL_MATRIX, VERTEX, TIME, flutter);
}

void fragment() {
	vec4 colour = texture(albedo_map, UV);
	ALBEDO = colour.rgb * tint;
	ALPHA = colour.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	vec3 arm = texture(arm_map, UV).rgb;
	AO = arm.r;
	ROUGHNESS = arm.g;
	METALLIC = 0.0;
	SPECULAR = 0.3;
	NORMAL_MAP = texture(normal_map, UV).rgb;
	NORMAL_MAP_DEPTH = normal_strength;
	BACKLIGHT = backlight;
	if (flip_back_faces && !FRONT_FACING) {
		NORMAL = -NORMAL;
	}
}
