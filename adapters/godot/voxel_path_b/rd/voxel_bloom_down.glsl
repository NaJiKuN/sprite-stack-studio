#version 450

// VoxelStack Studio v1.5.0-s3 -- Godot 4.3+ POST_TRANSPARENT Bilateral Bloom Pass 1 (Downsample)
// - 3 bindings: u_color_tex (0), u_depth_tex (1), u_bloom_out (2, RGBA16F at half_sz = (sz+1)/2)
// - 32 B std430 Push Constants
// - Skips out-of-bounds odd edges (`qx >= sz.x || qy >= sz.y`) & divides by n_valid in {1, 2, 4}
// - Preserves chroma on HDR excess > hdr_thresh (1.02)
// - Tags .a: opaque HDR (c.a < 0) -> avg u_depth in [0, 1]; transparent VFX (c.a >= 0) -> -1.0; empty -> +2.0

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D u_color_tex;
layout(set = 0, binding = 1) uniform sampler2D u_depth_tex;
layout(set = 0, binding = 2, rgba16f) uniform writeonly image2D u_bloom_out;

layout(push_constant, std430) uniform PostFXParams {
	ivec4 dims_flags; // x=sz.x, y=sz.y, z=half_sz.x, w=half_sz.y
	vec4 params;      // x=bloom_eff, y=depth_span, z=is_rev_z (>0.5), w=hdr_thresh (1.02)
} pc;

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = pc.dims_flags.xy;
	ivec2 half_sz = pc.dims_flags.zw;
	if (px.x >= half_sz.x || px.y >= half_sz.y) {
		return;
	}

	bool rev_z = (pc.params.z > 0.5);
	float thresh = pc.params.w;

	vec3 sum_rgb = vec3(0.0);
	int n_valid = 0;
	float u_op_sum = 0.0;
	int n_op = 0;
	bool has_vfx = false;

	for (int oy = 0; oy < 2; oy++) {
		int qy = px.y * 2 + oy;
		if (qy >= sz.y) {
			continue;
		}
		for (int ox = 0; ox < 2; ox++) {
			int qx = px.x * 2 + ox;
			if (qx >= sz.x) {
				continue;
			}
			n_valid += 1;
			vec4 c = texelFetch(u_color_tex, ivec2(qx, qy), 0);
			float pk = max(c.r, max(c.g, c.b));
			if (pk > thresh) {
				float excess = pk - thresh;
				sum_rgb += c.rgb * (excess / pk);
				if (c.a < 0.0) {
					float d = texelFetch(u_depth_tex, ivec2(qx, qy), 0).r;
					float u_d = rev_z ? (1.0 - d) : d;
					u_op_sum += u_d;
					n_op += 1;
				} else {
					has_vfx = true;
				}
			}
		}
	}

	vec3 avg_rgb = (n_valid > 0) ? (sum_rgb / float(n_valid)) : vec3(0.0);
	float tag_a = 2.0;
	if (has_vfx) {
		tag_a = -1.0;
	} else if (n_op > 0) {
		tag_a = clamp(u_op_sum / float(n_op), 0.0, 1.0);
	}
	imageStore(u_bloom_out, px, vec4(avg_rgb, tag_a));
}
