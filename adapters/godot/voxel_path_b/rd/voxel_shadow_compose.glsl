#version 450

// VoxelStack Studio v1.5 -- Godot 4.3+ RenderingDevice Compute Shader:
// 16x16 Shared-Memory Tile-Binned Unified RG16F SHAC Shadow & Contact AO Compositor
// - R = (has_sun ? 1.0 : 0.0) + max_ao (max_ao in 0.0..0.48, decoupled from sun & shadow_strength!)
// - G = max occluder Z_occ world altitude (-1024.0 on miss!)
// - Cooperative 256-thread tile culling into s_quads[1024] (4 KB shared mem) with lossless overflow fallback.

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

struct ShadowQuad {
	vec4 rect_scr;   // xy = center screen pos in shadow FBO, zw = halfW * sc, halfH * sc
	vec4 uv_rect;    // xy = uvMin in 2048^2 R8 shadow atlas, zw = uvSize (z<-0.5 Contact AO, z>0 R8 SHAC)
	vec4 meta;       // x = wp.z, y = sun_cam_yaw_rad, z = inv_sin_e, w = contact_ao_strength or sc_s
};

layout(set = 0, binding = 0) uniform sampler2D u_shadow_atlas;
layout(set = 0, binding = 1, rg16f) uniform writeonly image2D u_shadow_mask;
layout(set = 0, binding = 2, std430) readonly buffer ShadowQuadBuf {
	ShadowQuad quads[];
} sb;

layout(push_constant, std430) uniform ComposeParams {
	ivec4 mask_info;     // xy = shadowW, shadowH, z = quad_count, w = unused
	vec4 shadow_uv_xform;// xy = scale, zw = bias (inverse maps pixel -> screen pos)
} pc;

shared uint s_count;
shared uint s_quads[1024];

void main() {
	ivec2 tile_px0 = ivec2(gl_WorkGroupID.xy) * 16;
	ivec2 tile_px1 = min(tile_px0 + ivec2(15), max(ivec2(0), pc.mask_info.xy - ivec2(1)));
	vec2 inv_sz = 1.0 / max(vec2(1.0), vec2(pc.mask_info.xy));
	vec2 inv_sx = 1.0 / max(vec2(1e-6), pc.shadow_uv_xform.xy);
	vec2 tile_s0 = (((vec2(tile_px0) + 0.5) * inv_sz) - pc.shadow_uv_xform.zw) * inv_sx;
	vec2 tile_s1 = (((vec2(tile_px1) + 0.5) * inv_sz) - pc.shadow_uv_xform.zw) * inv_sx;
	vec2 tile_min = min(tile_s0, tile_s1);
	vec2 tile_max = max(tile_s0, tile_s1);
	vec2 tile_c = 0.5 * (tile_min + tile_max);
	vec2 tile_h = 0.5 * (tile_max - tile_min) + vec2(1.0);

	uint tid = gl_LocalInvocationIndex;
	if (tid == 0u) {
		s_count = 0u;
	}
	barrier();

	int count = pc.mask_info.z;
	for (int i = int(tid); i < count; i += 256) {
		ShadowQuad q = sb.quads[i];
		vec2 q_half = (q.uv_rect.z < -0.5) ? q.rect_scr.zw : vec2(q.rect_scr.z + q.rect_scr.w);
		vec2 d_tile = abs(tile_c - q.rect_scr.xy);
		if (d_tile.x <= tile_h.x + q_half.x && d_tile.y <= tile_h.y + q_half.y) {
			uint dst = atomicAdd(s_count, 1u);
			if (dst < 1024u) {
				s_quads[dst] = uint(i);
			}
		}
	}
	barrier();

	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.mask_info.x || px.y >= pc.mask_info.y) {
		return;
	}

	vec2 uv = (vec2(px) + 0.5) * inv_sz;
	vec2 scr = (uv - pc.shadow_uv_xform.zw) * inv_sx;

	bool has_sun = false;
	float max_ao = 0.0;
	float max_alt = -1024.0;

	bool overflow = (s_count > 1024u);
	int loop_n = overflow ? count : int(s_count);

	for (int k = 0; k < loop_n; k++) {
		int qi = overflow ? k : int(s_quads[k]);
		ShadowQuad q = sb.quads[qi];
		vec2 d_scr = scr - q.rect_scr.xy;

		if (q.uv_rect.z < -0.5) {
			// Unrotated Hill-Locked Ground Contact AO quad (never touches has_sun or max_alt!)
			if (abs(d_scr.x) <= q.rect_scr.z && abs(d_scr.y) <= q.rect_scr.w) {
				vec2 np = d_scr / max(vec2(1e-4), q.rect_scr.zw);
				float r2 = dot(np, np);
				if (r2 <= 1.0) {
					float fall = 1.0 - r2;
					max_ao = max(max_ao, clamp(q.meta.w * fall * fall, 0.0, 0.48));
				}
			}
			continue;
		}
		if (q.uv_rect.z <= 0.0) {
			continue;
		}

		float r_bound = q.rect_scr.z + q.rect_scr.w;
		if (abs(d_scr.x) > r_bound || abs(d_scr.y) > r_bound) {
			continue;
		}

		float rx = d_scr.x;
		float ry = -d_scr.y * q.meta.z;
		float cs = cos(-q.meta.y);
		float ss = sin(-q.meta.y);
		float du = rx * cs - ry * ss;
		float dv = rx * ss + ry * cs;

		vec2 norm_p = vec2(du / max(1e-4, q.rect_scr.z), dv / max(1e-4, q.rect_scr.w));
		if (abs(norm_p.x) <= 1.0 && abs(norm_p.y) <= 1.0) {
			vec2 sample_uv = q.uv_rect.xy + (norm_p * 0.5 + 0.5) * q.uv_rect.zw;
			float cov = textureLod(u_shadow_atlas, sample_uv, 0.0).r;
			int h8 = int(round(cov * 255.0));
			if (h8 > 0) {
				has_sun = true;
				float z_local = 0.5 * float(h8 - 1) - 16.0;
				float z_occ = q.meta.x + z_local * max(0.01, q.meta.w);
				max_alt = max(max_alt, z_occ);
			}
		}
	}

	float out_r = (has_sun ? 1.0 : 0.0) + max_ao;
	imageStore(u_shadow_mask, px, vec4(out_r, has_sun ? max_alt : -1024.0, 0.0, 1.0));
}
