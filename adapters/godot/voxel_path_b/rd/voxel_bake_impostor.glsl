#version 450

// VoxelStack Studio v1.0 -- Godot 4.3+ RenderingDevice Compute Shader: 2xRGBA8 Impostor Baker
// Writes bit-exact raw RGBA8_UNORM directly into Texture2DRD (zero sRGB / Tonemap corruption!).
// Uses exact Strict Single-Axis 3D DDA + Integer Chebyshev L-inf Slab Jump (Gates 1.1, 2.1, 2.2).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

const float HEIGHT_QUANT_STEP = 0.125;

layout(set = 0, binding = 0) uniform sampler3D u_grid3d;
layout(set = 0, binding = 1) uniform sampler2D u_skin0;
layout(set = 0, binding = 2) uniform sampler2D u_skin1;
layout(set = 0, binding = 3, rgba8) uniform writeonly image2D u_atlas_tex0;
layout(set = 0, binding = 4, rgba8) uniform writeonly image2D u_atlas_tex1;

layout(push_constant, std430) uniform BakeParams {
	ivec4 slot_rect;     // xy = slot pixel origin inside 2048^2 page, zw = cellW, cellH
	ivec4 grid_info;     // xyz = W, D, Z, w = grid_mode (bit 0) | (frame_z_offset << 1)
	vec4 pivot_dz;       // xyz = pivot_bake_grid, w = canonical_dz
	vec4 cell_center_z;  // xy = cell_center_px, z = z_min_local, w = elev_rad
	vec4 angle_pad;      // x = rel_yaw_rad, yzw = interior_rgb (v1.4.3 carved interior shading!)
} pc;

vec3 decode_octahedral(vec2 enc) {
	vec2 f = enc * 2.0 - 1.0;
	float z = 1.0 - abs(f.x) - abs(f.y);
	if (z < 0.0) {
		vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
		f += (-z) * (-s);
	}
	return normalize(vec3(f, z));
}

vec2 encode_octahedral(vec3 n) {
	float s = abs(n.x) + abs(n.y) + abs(n.z);
	vec2 p = n.xy / max(1e-6, s);
	if (n.z < 0.0) {
		vec2 sg = vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
		p = (1.0 - abs(p.yx)) * sg;
	}
	return clamp(p * 0.5 + 0.5, 0.0, 1.0);
}

ivec2 decode_grid_cell(ivec3 c, int grid_mode, int frame_z_offset) {
	vec4 g = texelFetch(u_grid3d, ivec3(c.x, c.y, c.z + frame_z_offset), 0);
	int r = int(round(g.r * 255.0));
	if (grid_mode == 0) {
		int g8 = int(round(g.g * 255.0));
		int v16 = r | (g8 << 8);
		if (v16 == 0) return ivec2(0, 0);
		if (v16 <= 255) return ivec2(1, v16);
		return ivec2(2, v16 - 256);
	}
	if (r == 0) return ivec2(0, 0);
	if (r < 255) return ivec2(1, r);
	int idx = int(round(g.g * 255.0)) | (int(round(g.b * 255.0)) << 8) | (int(round(g.a * 255.0)) << 16);
	return ivec2(2, idx);
}

void compute_mdf_hcr(
	ivec3 c,
	vec3 n_loc,
	vec3 face_n,
	ivec3 dims,
	int grid_mode,
	int frame_z_offset,
	float can_dz,
	bool is_interior,
	vec3 base_int,
	out float ao_out,
	out vec3 bounce_out,
	out vec3 em_bleed_out
) {
	const float COS_28 = 0.88294759;
	const float SIN_28 = 0.46947156;
	const float SQRT3_HALF = 0.86602540;
	float inv_dz = 1.0 / max(1e-4, can_dz);

	vec3 rays[5];
	float weights[5];
	int ray_count = 4;
	vec3 q_ext = vec3(0.0);

	if (is_interior) {
		ray_count = 5;
		ivec3 fn_i = ivec3(round(face_n));
		ivec3 t1 = (abs(face_n.x) > 0.5) ? ivec3(0, 1, 0) : ivec3(1, 0, 0);
		ivec3 t2 = (abs(face_n.z) > 0.5) ? ivec3(0, 1, 0) : ivec3(0, 0, 1);
		vec3 fn_v = vec3(fn_i);
		vec3 t1_v = vec3(t1);
		vec3 t2_v = vec3(t2);
		rays[0] = fn_v;
		rays[1] = normalize(fn_v + t1_v);
		rays[2] = normalize(fn_v - t1_v);
		rays[3] = normalize(fn_v + t2_v);
		rays[4] = normalize(fn_v - t2_v);
		weights[0] = 0.36;
		weights[1] = 0.16;
		weights[2] = 0.16;
		weights[3] = 0.16;
		weights[4] = 0.16;
	} else {
		ray_count = 4;
		vec3 up_ref = (abs(n_loc.z) < 0.9) ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
		vec3 t1_e = normalize(cross(up_ref, n_loc));
		vec3 t2_e = cross(n_loc, t1_e);
		rays[0] = n_loc;
		rays[1] = normalize(COS_28 * n_loc + SIN_28 * t1_e);
		rays[2] = normalize(COS_28 * n_loc + SIN_28 * (-0.5 * t1_e + SQRT3_HALF * t2_e));
		rays[3] = normalize(COS_28 * n_loc + SIN_28 * (-0.5 * t1_e - SQRT3_HALF * t2_e));
		weights[0] = 0.34;
		weights[1] = 0.22;
		weights[2] = 0.22;
		weights[3] = 0.22;

		vec3 n_g = vec3(n_loc.x, n_loc.y, n_loc.z * inv_dz);
		vec3 n_inf = n_g / max(1e-4, max(abs(n_g.x), max(abs(n_g.y), abs(n_g.z))));
		q_ext = vec3(c) + 0.5 + 1.25 * n_inf;
	}

	float vis_sum = 0.0;
	vec3 bounce_acc = vec3(0.0);
	vec3 em_bleed = vec3(0.0);

	for (int j = 0; j < ray_count; j++) {
		vec3 d_j = rays[j];
		float w_j = weights[j];
		vec3 d_g_raw = vec3(d_j.x, d_j.y, d_j.z * inv_dz);
		vec3 d_g = normalize(d_g_raw);
		float d_g_inf = max(1e-4, max(abs(d_g.x), max(abs(d_g.y), abs(d_g.z))));

		vec3 q;
		if (is_interior) {
			vec3 d_inf_j = d_g_raw / max(1e-4, max(abs(d_g_raw.x), max(abs(d_g_raw.y), abs(d_g_raw.z))));
			q = vec3(c) + 0.5 + 1.0 * d_inf_j;
		} else {
			q = q_ext;
		}

		float v_j = 1.0;
		bool has_diff_hit = false;
		vec3 hit_occ_rgb = vec3(0.0);

		for (int s = 0; s < 4; s++) {
			ivec3 qi = ivec3(floor(q));
			if (qi.x < 0 || qi.x >= dims.x || qi.y < 0 || qi.y >= dims.y || qi.z < 0 || qi.z >= dims.z) {
				break;
			}
			ivec3 dq = qi - c;
			float t_phys = length(vec3(float(dq.x), float(dq.y), float(dq.z) * can_dz));
			if (t_phys > 12.0) {
				break;
			}
			ivec2 cell = decode_grid_cell(qi, grid_mode, frame_z_offset);
			if (cell.x != 1) {
				if (cell.x == 0) {
					v_j = min(v_j, clamp(t_phys / 12.0, 0.0, 1.0));
					hit_occ_rgb = base_int;
					has_diff_hit = true;
				} else {
					ivec2 occ_st = ivec2(cell.y & 1023, cell.y >> 10);
					vec4 occ_s0 = texelFetch(u_skin0, occ_st, 0);
					vec4 occ_s1 = texelFetch(u_skin1, occ_st, 0);
					int occ_mb = int(round(occ_s1.b * 255.0));
					float occ_team_w = float((occ_mb >> 4) & 15) / 15.0;
					float occ_em = float(occ_mb & 15) / 15.0;
					if (occ_em > 0.25) {
						v_j = 1.0;
						float att = 1.0 / (1.0 + 0.04 * t_phys * t_phys);
						em_bleed += w_j * occ_s0.rgb * occ_em * att;
					} else {
						v_j = min(v_j, clamp(t_phys / 12.0, 0.0, 1.0));
						float occ_lum = dot(occ_s0.rgb, vec3(0.299, 0.587, 0.114));
						hit_occ_rgb = mix(occ_s0.rgb, vec3(occ_lum), step(0.25, occ_team_w));
						has_diff_hit = true;
					}
				}
				break;
			}
			int df = max(1, cell.y);
			if (!is_interior && j == 0) {
				float dq_inf = max(1.0, float(max(abs(dq.x), max(abs(dq.y), abs(dq.z)))));
				v_j = min(v_j, clamp(float(df) / dq_inf, 0.0, 1.0));
			}
			float ds_g = float(df) / d_g_inf;
			q += d_g * ds_g;
		}

		if (has_diff_hit) {
			bounce_acc += w_j * (1.0 - v_j) * hit_occ_rgb * 0.22;
		}
		vis_sum += w_j * v_j;
	}

	em_bleed_out = clamp(em_bleed * 0.95, 0.0, 0.45);
	float ao_raw = is_interior ? (0.44 + 0.56 * vis_sum) : (0.62 + 0.38 * vis_sum);
	float em_max = max(em_bleed_out.r, max(em_bleed_out.g, em_bleed_out.b));
	ao_out = mix(ao_raw, 1.0, clamp(em_max * 2.2, 0.0, 1.0));
	bounce_out = bounce_acc;
}

void main() {
	ivec2 lp = ivec2(gl_GlobalInvocationID.xy);
	// Clear 1px gutter border as well as cell interior: invocation covers [0..cellW+1, 0..cellH+1]
	ivec2 dst_px = pc.slot_rect.xy - ivec2(1) + lp;
	if (lp.x > pc.slot_rect.z + 1 || lp.y > pc.slot_rect.w + 1) {
		return;
	}
	if (lp.x == 0 || lp.y == 0 || lp.x > pc.slot_rect.z || lp.y > pc.slot_rect.w) {
		imageStore(u_atlas_tex0, dst_px, vec4(0.0));
		imageStore(u_atlas_tex1, dst_px, vec4(0.0));
		return;
	}

	vec2 cell_px = vec2(float(lp.x - 1) + 0.5, float(lp.y - 1) + 0.5);
	float sx = cell_px.x - pc.cell_center_z.x;
	float sy_up = cell_px.y - pc.cell_center_z.y;

	float elev = pc.cell_center_z.w;
	float sin_e = sin(elev);
	float cos_e = cos(elev);
	vec3 ray_orig_vr = vec3(sx, -sy_up * sin_e, sy_up * cos_e) + 256.0 * vec3(0.0, cos_e, sin_e);
	vec3 ray_dir_vr = vec3(0.0, -cos_e, -sin_e);

	float rel_yaw = pc.angle_pad.x;
	float cy = cos(-rel_yaw);
	float sy = sin(-rel_yaw);
	vec3 o_loc = vec3(cy * ray_orig_vr.x - sy * ray_orig_vr.y, sy * ray_orig_vr.x + cy * ray_orig_vr.y, ray_orig_vr.z);
	vec3 d_loc = vec3(cy * ray_dir_vr.x - sy * ray_dir_vr.y, sy * ray_dir_vr.x + cy * ray_dir_vr.y, ray_dir_vr.z);

	float can_dz = max(1e-4, pc.pivot_dz.w);
	float inv_dz = 1.0 / can_dz;
	vec3 o_g = vec3(o_loc.x, o_loc.y, o_loc.z * inv_dz) + pc.pivot_dz.xyz;
	vec3 d = normalize(vec3(d_loc.x, d_loc.y, d_loc.z * inv_dz));
	ivec3 dims = pc.grid_info.xyz;
	int grid_mode = pc.grid_info.w & 1;
	int frame_z_offset = pc.grid_info.w >> 1;

	vec3 inv_d = vec3(
		abs(d.x) > 1e-7 ? 1.0 / d.x : 1e20,
		abs(d.y) > 1e-7 ? 1.0 / d.y : 1e20,
		abs(d.z) > 1e-7 ? 1.0 / d.z : 1e20
	);

	float t_enter = -1e20;
	float t_exit = 1e20;
	int enter_axis = -1;
	vec3 b_max = vec3(dims);
	for (int a = 0; a < 3; a++) {
		float da = (a == 0) ? d.x : ((a == 1) ? d.y : d.z);
		float oa = (a == 0) ? o_g.x : ((a == 1) ? o_g.y : o_g.z);
		float bm = (a == 0) ? b_max.x : ((a == 1) ? b_max.y : b_max.z);
		float id = (a == 0) ? inv_d.x : ((a == 1) ? inv_d.y : inv_d.z);
		if (abs(da) <= 1e-7) {
			if (oa < 0.0 || oa >= bm) {
				imageStore(u_atlas_tex0, dst_px, vec4(0.0));
				imageStore(u_atlas_tex1, dst_px, vec4(0.0));
				return;
			}
		} else {
			float t0 = (0.0 - oa) * id;
			float t1 = (bm - oa) * id;
			if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
			if (t0 > t_enter) { t_enter = t0; enter_axis = a; }
			if (t1 < t_exit) { t_exit = t1; }
		}
	}
	if (t_exit < max(0.0, t_enter)) {
		imageStore(u_atlas_tex0, dst_px, vec4(0.0));
		imageStore(u_atlas_tex1, dst_px, vec4(0.0));
		return;
	}

	float t = max(0.0, t_enter);
	ivec3 step_dir = ivec3(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1, d.z >= 0.0 ? 1 : -1);
	vec3 face_n = vec3(0.0, 0.0, 1.0);
	ivec3 c = clamp(ivec3(floor(o_g + t * d)), ivec3(0), dims - ivec3(1));
	if (t_enter > 0.0 && enter_axis >= 0) {
		if (enter_axis == 0) { c.x = (step_dir.x > 0) ? 0 : (dims.x - 1); face_n = vec3(-float(step_dir.x), 0.0, 0.0); }
		else if (enter_axis == 1) { c.y = (step_dir.y > 0) ? 0 : (dims.y - 1); face_n = vec3(0.0, -float(step_dir.y), 0.0); }
		else if (enter_axis == 2) { c.z = (step_dir.z > 0) ? 0 : (dims.z - 1); face_n = vec3(0.0, 0.0, -float(step_dir.z)); }
	}

	vec3 next_b = vec3(
		step_dir.x > 0 ? float(c.x + 1) : float(c.x),
		step_dir.y > 0 ? float(c.y + 1) : float(c.y),
		step_dir.z > 0 ? float(c.z + 1) : float(c.z)
	);
	vec3 t_max = vec3(
		abs(d.x) > 1e-7 ? (next_b.x - o_g.x) * inv_d.x : 1e20,
		abs(d.y) > 1e-7 ? (next_b.y - o_g.y) * inv_d.y : 1e20,
		abs(d.z) > 1e-7 ? (next_b.z - o_g.z) * inv_d.z : 1e20
	);
	vec3 t_delta = vec3(
		abs(d.x) > 1e-7 ? abs(inv_d.x) : 1e20,
		abs(d.y) > 1e-7 ? abs(inv_d.y) : 1e20,
		abs(d.z) > 1e-7 ? abs(inv_d.z) : 1e20
	);

	bool hit = false;
	bool is_interior = false;
	int skin_idx = -1;
	for (int iter = 0; iter < 384; iter++) {
		if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || c.z < 0 || c.z >= dims.z) break;
		ivec2 cell = decode_grid_cell(c, grid_mode, frame_z_offset);
		if (cell.x == 2) { hit = true; skin_idx = cell.y; break; }
		if (cell.x == 0) { hit = true; is_interior = true; break; }

		int dist = cell.y;
		if (dist >= 2) {
			ivec3 b_far = ivec3(
				step_dir.x > 0 ? (c.x + dist) : (c.x - dist + 1),
				step_dir.y > 0 ? (c.y + dist) : (c.y - dist + 1),
				step_dir.z > 0 ? (c.z + dist) : (c.z - dist + 1)
			);
			float tx = abs(d.x) > 1e-7 ? (float(b_far.x) - o_g.x) * inv_d.x : 1e20;
			float ty = abs(d.y) > 1e-7 ? (float(b_far.y) - o_g.y) * inv_d.y : 1e20;
			float tz = abs(d.z) > 1e-7 ? (float(b_far.z) - o_g.z) * inv_d.z : 1e20;
			int win = 0;
			float tj = tx;
			if (ty < tj) { tj = ty; win = 1; }
			if (tz < tj) { tj = tz; win = 2; }
			t = max(t, tj);
			ivec3 lo = c - ivec3(dist - 1);
			ivec3 hi = c + ivec3(dist - 1);
			ivec3 cn = clamp(ivec3(floor(o_g + t * d)), lo, hi);
			if (win == 0) { cn.x = (step_dir.x > 0) ? b_far.x : (b_far.x - 1); face_n = vec3(-float(step_dir.x), 0.0, 0.0); }
			else if (win == 1) { cn.y = (step_dir.y > 0) ? b_far.y : (b_far.y - 1); face_n = vec3(0.0, -float(step_dir.y), 0.0); }
			else { cn.z = (step_dir.z > 0) ? b_far.z : (b_far.z - 1); face_n = vec3(0.0, 0.0, -float(step_dir.z)); }
			c = cn;
			next_b = vec3(
				step_dir.x > 0 ? float(c.x + 1) : float(c.x),
				step_dir.y > 0 ? float(c.y + 1) : float(c.y),
				step_dir.z > 0 ? float(c.z + 1) : float(c.z)
			);
			t_max = vec3(
				abs(d.x) > 1e-7 ? (next_b.x - o_g.x) * inv_d.x : 1e20,
				abs(d.y) > 1e-7 ? (next_b.y - o_g.y) * inv_d.y : 1e20,
				abs(d.z) > 1e-7 ? (next_b.z - o_g.z) * inv_d.z : 1e20
			);
		} else {
			if (t_max.x <= t_max.y && t_max.x <= t_max.z) {
				t = max(t, t_max.x); c.x += step_dir.x; t_max.x += t_delta.x; face_n = vec3(-float(step_dir.x), 0.0, 0.0);
			} else if (t_max.y <= t_max.z) {
				t = max(t, t_max.y); c.y += step_dir.y; t_max.y += t_delta.y; face_n = vec3(0.0, -float(step_dir.y), 0.0);
			} else {
				t = max(t, t_max.z); c.z += step_dir.z; t_max.z += t_delta.z; face_n = vec3(0.0, 0.0, -float(step_dir.z));
			}
		}
	}

	if (!hit || (!is_interior && skin_idx < 0)) {
		imageStore(u_atlas_tex0, dst_px, vec4(0.0));
		imageStore(u_atlas_tex1, dst_px, vec4(0.0));
		return;
	}

	vec3 base_int = (dot(pc.angle_pad.yzw, pc.angle_pad.yzw) > 0.001) ? pc.angle_pad.yzw : vec3(0.28, 0.30, 0.33);
	vec3 albedo_out;
	vec3 n_loc;
	float s1_b_out;
	int mat_byte;
	float team_w = 0.0;
	float em_w = 0.0;
	if (is_interior) {
		float h_sc = fract(sin(dot(vec3(c), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float scorch = 0.78 + 0.28 * h_sc;
		albedo_out = clamp(base_int * scorch, 0.0, 1.0);
		n_loc = face_n;
		s1_b_out = 0.0;
		mat_byte = 6 << 4; // Concrete / exposed rubble matte
	} else {
		ivec2 st = ivec2(skin_idx & 1023, skin_idx >> 10);
		vec4 s0 = texelFetch(u_skin0, st, 0);
		vec4 s1 = texelFetch(u_skin1, st, 0);
		albedo_out = s0.rgb;
		n_loc = decode_octahedral(s1.rg);
		s1_b_out = s1.b;
		mat_byte = int(round(s1.a * 255.0)) & 0xF0;
		int mb = int(round(s1_b_out * 255.0));
		team_w = float((mb >> 4) & 15) / 15.0;
		em_w = float(mb & 15) / 15.0;
	}

	float ao_hcr = 1.0;
	vec3 bounce_hcr = vec3(0.0);
	vec3 em_hcr = vec3(0.0);
	compute_mdf_hcr(c, n_loc, face_n, dims, grid_mode, frame_z_offset, can_dz, is_interior, base_int, ao_hcr, bounce_hcr, em_hcr);
	albedo_out = clamp(albedo_out * mix(ao_hcr, 1.0, em_w) + (albedo_out * bounce_hcr + em_hcr) * (1.0 - em_w) * (1.0 - team_w), 0.0, 1.0);

	// Rotate Part-Local physical normal into View-Relative space by R_z(+rel_yaw)
	float cp = cos(rel_yaw);
	float sp = sin(rel_yaw);
	vec3 n_vr = normalize(vec3(cp * n_loc.x - sp * n_loc.y, sp * n_loc.x + cp * n_loc.y, n_loc.z));
	vec2 oct_vr = encode_octahedral(n_vr);

	vec3 pos_g = o_g + t * d;
	float local_z_phys = (pos_g.z - pc.pivot_dz.z) * can_dz;
	int h12 = clamp(int(round((local_z_phys - pc.cell_center_z.z) / HEIGHT_QUANT_STEP)) + 1, 1, 4095);
	int h_lo = h12 & 255;
	int h_hi = (h12 >> 8) & 15;

	imageStore(u_atlas_tex0, dst_px, vec4(albedo_out, float(h_lo) / 255.0));
	imageStore(u_atlas_tex1, dst_px, vec4(oct_vr, s1_b_out, float(mat_byte | h_hi) / 255.0));
}
