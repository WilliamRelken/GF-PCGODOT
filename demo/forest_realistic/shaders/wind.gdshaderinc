// Wind shared by the needles and the wood, so that a crown stays on its branches.
// Gusts roll through the forest downwind; every plant leans with the gust, swings
// at its own pace, and its branches bob the further they reach from the stem.

// Lean in metres at `sway_height` metres above the root of the plant.
uniform float sway = 0.18;
uniform float sway_height = 14.0;
// Bob in metres of a branch 2 m out from the stem.
uniform float branch_sway = 0.05;
uniform vec2 wind_direction = vec2(0.8, 0.6);
uniform float wind_speed = 1.0;
// Scales all of it; 0 is still air.
uniform float wind_strength = 1.0;

// How far the wind moves the point `world` of a plant rooted at `root`, in world space.
vec3 wind_offset(vec3 root, vec3 world, float time, float flutter_amount) {
	vec2 dir = normalize(wind_direction);
	vec2 side = vec2(-dir.y, dir.x);
	float t = time * wind_speed;
	float own = fract(sin(dot(root.xz, vec2(12.9898, 78.233))) * 43758.5453) * 6.2832;
	float roll = dot(root.xz, dir) * 0.045 - t * 0.9 + sin(dot(root.xz, side) * 0.021 + t * 0.11) * 1.8;
	float gust = 0.5 + 0.35 * sin(roll) + 0.15 * sin(roll * 2.7 + 1.3);
	float lively = 0.4 + gust;

	float height = max(world.y - root.y, 0.0);
	float k = height / sway_height;
	// A stem is stiff low down: next to nothing moves in its lower third, and
	// the lean gathers towards the top.
	// Above `sway_height` it grows evenly, so a very tall tree does not whip.
	float bend = k < 1.0 ? k * k * (0.3 + 0.7 * k) : 1.0 + (k - 1.0) * 1.2;
	vec2 lean = dir * (gust * 0.8 + sin(t * 1.9 + own) * 0.2 * lively) + side * cos(t * 1.3 + own * 1.7) * 0.18 * lively;
	vec3 push = vec3(lean.x, 0.0, lean.y) * sway * bend;

	// Only what reaches out past the stem and its roots bobs, and not near the ground.
	float reach = clamp((length(world.xz - root.xz) - 0.15 * sway_height * 0.3) * 0.5, 0.0, 2.0) * min(height / (sway_height * 0.15), 1.0);
	float bob = sin(t * 2.6 + own + reach * 2.2 + world.y * 0.35);
	push.y += bob * branch_sway * reach * lively;
	push.xz += dir * (bob * 0.5 + 0.5) * branch_sway * reach * gust * 0.8;

	float quick = t * 7.0 + dot(world, vec3(3.1, 4.7, 2.3));
	push += vec3(sin(quick), cos(quick * 1.3), sin(quick * 0.7)) * flutter_amount * lively * min(height * 2.0, 1.0);
	return push * wind_strength;
}

// The same offset in the model's own space (instances are turned and evenly scaled).
vec3 wind_offset_local(mat4 model, vec3 vertex, float time, float flutter_amount) {
	vec3 push = wind_offset(model[3].xyz, (model * vec4(vertex, 1.0)).xyz, time, flutter_amount);
	mat3 turn = mat3(model);
	return (transpose(turn) * push) / max(dot(turn[0], turn[0]), 1e-6);
}
