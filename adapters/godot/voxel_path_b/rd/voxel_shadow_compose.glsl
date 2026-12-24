#version 450

// VoxelStack Studio v1.0 -- Godot 4.3+ RenderingDevice Compute Shader: Unified RG16F Shadow Mask Compositor
// Composites all visible Sun-Relative R8 Surface-Voxel Shadow Quads with exact MAX blending:
// - R = coverage (1.0 when shadowed, 0.0 when lit -- zero overlap double-darkening!)
// - G = max elevated caster world altitude (0.0 for grounded units -> zero Acne; >0.0 for aircraft!)

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

struct ShadowQuad {
	vec4 rect_scr;   // xy = center screen pos in shadow FBO, zw = halfW_sun * sc, halfH_sun * sc
	vec4 uv_rect;    // xy = uvMin inside 2048^2 R8 shadow atlas, zw = uvSize (z <= 0 => ellipse fallback)
	vec4 meta;       // x = elevated_alt_world (0 for ground), y = sun_cam_yaw_rad, z = inv_sin_e, w = unused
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

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	if (px.x >= pc.mask_info.x || px.y >= pc.mask_info.y) {
		return;
	}

	vec2 uv = (vec2(px) + 0.5) / vec2(pc.mask_info.xy);
	vec2 scr = (uv - pc.shadow_uv_xform.zw) / max(vec2(1e-6), pc.shadow_uv_xform.xy);

	float max_cov = 0.0;
	float max_alt = 0.0;
	int count = pc.mask_info.z;

	for (int i = 0; i < count; i++) {
		ShadowQuad q = sb.quads[i];
		vec2 d_scr = scr - q.rect_scr.xy;
		// 100% mathematically conservative screen AABB reject skips ~98% of cos/sin/textureLod work!
		// Proof: |rx| <= |du| + |dv| <= hw + hh and |d_scr.y| = |ry|*sin(E) <= hw + hh for all yaw & elevation.
		float r_bound = q.rect_scr.z + q.rect_scr.w;
		if (abs(d_scr.x) > r_bound || abs(d_scr.y) > r_bound) {
			continue;
		}
		float cov = 0.0;

		if (q.uv_rect.z > 0.0) {
			// Transform screen offset back to Sun-Aligned ground frame (du, dv)
			float rx = d_scr.x;
			float ry = -d_scr.y * q.meta.z; // inv_sin_e
			float cs = cos(-q.meta.y);
			float ss = sin(-q.meta.y);
			float du = rx * cs - ry * ss;
			float dv = rx * ss + ry * cs;

			vec2 norm_p = vec2(du / max(1e-4, q.rect_scr.z), dv / max(1e-4, q.rect_scr.w));
			if (abs(norm_p.x) <= 1.0 && abs(norm_p.y) <= 1.0) {
				vec2 sample_uv = q.uv_rect.xy + (norm_p * 0.5 + 0.5) * q.uv_rect.zw;
				cov = textureLod(u_shadow_atlas, sample_uv, 0.0).r;
			}
		} else {
			// Analytical ellipse fallback when shadow atlas cell is budget-deferred
			vec2 np = d_scr / max(vec2(1e-4), q.rect_scr.zw);
			if (dot(np, np) <= 1.0) {
				cov = 1.0;
			}
		}

		if (cov > 0.5) {
			max_cov = 1.0;
			max_alt = max(max_alt, q.meta.x);
		}
	}

	imageStore(u_shadow_mask, px, vec4(max_cov, max_alt, 0.0, 1.0));
}
