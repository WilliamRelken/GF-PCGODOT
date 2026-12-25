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
// Sway in metres at `sway_height` metres above the root of the plant.
uniform float sway = 0.12;
uniform float sway_height = 10.0;
// Small fast flutter of the single cards.
uniform float flutter = 0.01;
uniform vec2 wind_direction = vec2(0.8, 0.6);
uniform float wind_speed = 1.0;

void vertex() {
	vec3 root = MODEL_MATRIX[3].xyz;
	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float height = max(world.y - root.y, 0.0) / sway_height;
	float bend = height * height;
	float phase = dot(root.xz, wind_direction) * 0.07 + TIME * wind_speed;
	float gust = sin(phase) * 0.6 + sin(phase * 2.3 + 1.7) * 0.3 + 0.35;
	vec3 push = vec3(wind_direction.x, 0.0, wind_direction.y) * gust * sway * bend;
	float quick = TIME * wind_speed * 6.0 + dot(world, vec3(3.1, 4.7, 2.3));
	push += vec3(sin(quick), cos(quick * 1.3), sin(quick * 0.7)) * flutter * min(height * 4.0, 1.0);
	VERTEX += (inverse(MODEL_MATRIX) * vec4(push, 0.0)).xyz;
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
