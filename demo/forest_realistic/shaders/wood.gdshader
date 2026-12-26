// Trunks and branches: bark that moves in the wind exactly as the needles do.
shader_type spatial;
// Both sides are drawn: the foot of a trunk is open underneath, and on a slope
// one can look in between the roots.
render_mode diffuse_burley, cull_disabled;

#include "wind.gdshaderinc"
#include "ground_blend.gdshaderinc"

uniform sampler2D albedo_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D arm_map : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
// Above 0 the bark is laid on by position (copies per metre) instead of by the mesh's own coordinates.
uniform float triplanar = 0.0;
uniform vec2 uv_scale = vec2(1.0);
uniform vec2 uv_offset = vec2(0.0);

varying vec3 local_position;
varying vec3 local_normal;
varying vec3 world_position;
varying vec3 world_normal;

void vertex() {
	local_position = VERTEX;
	local_normal = NORMAL;
	if (triplanar > 0.0) {
		// Around the stem and up it, which is how the bark map runs.
		vec3 around = cross(vec3(0.0, 1.0, 0.0), NORMAL);
		TANGENT = length(around) > 0.01 ? normalize(around) : vec3(1.0, 0.0, 0.0);
		BINORMAL = normalize(cross(NORMAL, TANGENT));
	}
	VERTEX += wind_offset_local(MODEL_MATRIX, VERTEX, TIME, 0.0);
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec3 albedo;
	vec3 normal;
	vec3 arm;
	if (triplanar > 0.0) {
		vec3 weight = pow(abs(normalize(local_normal)), vec3(4.0));
		weight /= weight.x + weight.y + weight.z;
		vec3 p = local_position * triplanar;
		albedo = texture(albedo_map, p.zy).rgb * weight.x + texture(albedo_map, p.xz).rgb * weight.y + texture(albedo_map, p.xy).rgb * weight.z;
		normal = texture(normal_map, p.zy).rgb * weight.x + texture(normal_map, p.xz).rgb * weight.y + texture(normal_map, p.xy).rgb * weight.z;
		arm = texture(arm_map, p.zy).rgb * weight.x + texture(arm_map, p.xz).rgb * weight.y + texture(arm_map, p.xy).rgb * weight.z;
	} else {
		vec2 at = UV * uv_scale + uv_offset;
		albedo = texture(albedo_map, at).rgb;
		normal = texture(normal_map, at).rgb;
		arm = texture(arm_map, at).rgb;
	}
	ALBEDO = albedo;
	NORMAL_MAP = normal;
	AO = arm.r;
	ROUGHNESS = arm.g;
	METALLIC = 0.0;
	SPECULAR = 0.3;
	if (!FRONT_FACING) {
		NORMAL = -NORMAL;
		AO *= 0.35;
	}
	// The foot of the stem goes over into the forest floor.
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
		NORMAL = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz, amount * 0.75));
	}
}
