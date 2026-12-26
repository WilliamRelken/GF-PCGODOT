// Forest floor: layers of dirt, needles, litter, grass, gravel and rock (see
// ground_layers.gdshaderinc). The maps are laid over the ground by world
// position, so chunks meet without seams.
shader_type spatial;
render_mode diffuse_burley;

#include "ground_layers.gdshaderinc"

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

void fragment() {
	float away = length(VERTEX);
	Ground ground = ground_at(world_position.xz, world_normal.y, away, dFdx(world_position.xz), dFdy(world_position.xz), true);
	float steep = smoothstep(0.80, 0.62, world_normal.y);
	float clumps = texture(patch_noise, world_position.xz / 19.0 + vec2(0.21, 0.63)).r;
	float cover = smoothstep(undergrowth_from, undergrowth_full, away) * smoothstep(0.34, 0.58, clumps) * (1.0 - steep) * undergrowth_cover;
	ALBEDO = mix(ground.albedo, undergrowth_colour * mix(0.7, 1.35, ground.roughness), cover);
	NORMAL_MAP = ground.normal_map;
	AO = ground.occlusion;
	ROUGHNESS = mix(ground.roughness, 0.75, cover);
	METALLIC = 0.0;
	SPECULAR = 0.25;
}
