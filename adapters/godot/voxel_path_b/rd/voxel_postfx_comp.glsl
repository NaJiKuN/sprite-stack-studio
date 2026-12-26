#version 450

// VoxelStack Studio v1.5.0-s3 -- Godot 4.3+ POST_TRANSPARENT Bilateral Bloom Pass 2 (Upsample & Composite)
// - 3 bindings: u_color_img (0, rgba16f), u_bloom_tex (1, LINEAR sampler), u_depth_tex (2, NEAREST sampler)
// - 32 B std430 Push Constants
// - Exact odd-viewport UV: base_uv = (vec2(px) + 0.5) / vec2(half_sz * 2)
// - 9-tap circular LINEAR .rgb + textureGather(u_bloom_tex, tap_uv, 3) min depth occlusion
// - Screen Blend + gentle hot-core desaturation -> writes back on bloom_added || cur.a < 0.99, ALWAYS cur.a = 1.0

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba16f) uniform image2D u_color_img;
layout(set = 0, binding = 1) uniform sampler2D u_bloom_tex;
layout(set = 0, binding = 2) uniform sampler2D u_depth_tex;

layout(push_constant, std430) uniform PostFXParams {
	ivec4 dims_flags; // x=sz.x, y=sz.y, z=half_sz.x, w=half_sz.y
	vec4 params;      // x=bloom_eff, y=depth_span, z=is_rev_z (>0.5), w=hdr_thresh
} pc;

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = pc.dims_flags.xy;
	ivec2 half_sz = pc.dims_flags.zw;
	if (px.x >= sz.x || px.y >= sz.y) {
		return;
	}

	float bloom_eff = pc.params.x;
	float depth_span = max(1.0, pc.params.y);
	bool rev_z = (pc.params.z > 0.5);

	vec4 cur = imageLoad(u_color_img, px);
	float d_0 = texelFetch(u_depth_tex, px, 0).r;
	float u_0 = rev_z ? (1.0 - d_0) : d_0;

	// Exact odd-viewport alignment: half_sz * 2 matches 2x2 downsample blocks with 0.0000 shift!
	vec2 base_uv = (vec2(px) + 0.5) / vec2(half_sz * 2);
	vec2 inv_half = 1.0 / vec2(half_sz);
	vec2 uv_min = 0.5 * inv_half;
	vec2 uv_max = (vec2(half_sz) - 0.5) * inv_half;

	const vec2 offs[9] = vec2[9](
		vec2(0.0, 0.0),
		vec2(1.2, 0.0), vec2(-1.2, 0.0), vec2(0.0, 1.2), vec2(0.0, -1.2),
		vec2(1.5, 1.5), vec2(-1.5, 1.5), vec2(1.5, -1.5), vec2(-1.5, -1.5)
	);
	const float weights[9] = float[9](
		0.24,
		0.12, 0.12, 0.12, 0.12,
		0.07, 0.07, 0.07, 0.07
	);

	vec3 bloom_sum = vec3(0.0);
	for (int i = 0; i < 9; i++) {
		vec2 tap_uv = clamp(base_uv + offs[i] * inv_half, uv_min, uv_max);
		vec3 b_rgb = textureLod(u_bloom_tex, tap_uv, 0.0).rgb;
		vec4 ga = textureGather(u_bloom_tex, tap_uv, 3);
		float tag_a = min(min(ga.x, ga.y), min(ga.z, ga.w));
		float w_atm = (tag_a < 0.0) ? 1.0 : mix(0.28, 1.0, smoothstep(-12.0, -2.0, (u_0 - tag_a) * depth_span));
		bloom_sum += b_rgb * (weights[i] * w_atm);
	}

	vec3 bloom_col = bloom_sum * bloom_eff;
	bool bloom_added = max(bloom_col.r, max(bloom_col.g, bloom_col.b)) > 1e-4;
	if (bloom_added || cur.a < 0.99) {
		if (bloom_added) {
			float b_max = max(bloom_col.r, max(bloom_col.g, bloom_col.b));
			float b_lum = dot(bloom_col, vec3(0.2126, 0.7152, 0.0722));
			vec3 b_desat = mix(bloom_col, vec3(b_lum), smoothstep(0.45, 1.6, b_max) * 0.28);
			cur.rgb += b_desat * clamp(vec3(1.0) - cur.rgb, vec3(0.0), vec3(1.0));
		}
		cur.a = 1.0;
		imageStore(u_color_img, px, cur);
	}
}
