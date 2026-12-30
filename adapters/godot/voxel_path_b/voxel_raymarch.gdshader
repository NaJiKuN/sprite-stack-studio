shader_type spatial;
render_mode unshaded, depth_draw_always, cull_front;

// VoxelStack Studio v1.0 — Godot 4.3+ Path B Instanced OBB Strict Single-Axis 3D DDA Ray-March Shader
// Implements Gates 1.2, 2.1, 2.2 (Strict Single-Axis DDA + Integer L∞ Jump), 2.3 (Interior v==0),
// 3.2 (VoxelStack Z-up <-> Godot Y-up + Reversed-Z aware DEPTH), 3.3 (RG16F Unified Shadow Mask),
// and 20-float packed MultiMesh buffers (per-instance Team Color, Cutaway Z, Re-stack, Debug Ease).

uniform sampler3D grid_tex3d : filter_nearest;
uniform sampler2D skin_tex0 : filter_nearest;
uniform sampler2D skin_tex1 : filter_nearest;
uniform sampler2D shadow_mask_tex : filter_nearest;
uniform int grid_mode = 0; // 0 = RG8, 1 = RGBA8
uniform ivec3 grid_dims = ivec3(32, 32, 32);
uniform vec3 pivot_grid = vec3(16.0, 16.0, 0.0);
uniform vec3 box_center_offset_gd = vec3(0.0, 16.0, 0.0);
uniform float canonical_dz = 1.0;
uniform vec3 interior_rgb = vec3(0.28, 0.30, 0.33);

uniform vec3 cam_center_vs = vec3(0.0);
uniform vec3 cam_to_cam_vs = vec3(0.0, 0.7337, 0.6794);
uniform float cam_yaw_rad = 0.0;
uniform float elev_rad = 0.747;
uniform vec2 depth_range = vec2(-1024.0, 1024.0);
uniform bool u_reversed_z = true;

uniform vec3 sun_dir_vr = vec3(0.4056, 0.4056, 0.8192);
uniform vec3 sun_color = vec3(1.0, 0.96, 0.88);
uniform vec3 ambient_color = vec3(0.35, 0.39, 0.46);
uniform float shadow_strength = 0.58;
uniform vec2 k_throw_world = vec2(-0.55, -0.55);
uniform vec4 shadow_uv_xform = vec4(0.002, 0.003, 0.5, 0.5);
uniform vec4 material_lut[16];
uniform int debug_tint_mode = 0; // 1 = Cyan RM / Yellow Handback Slew
uniform int tread_mat_id = 5;    // Verified in engine/materials.py: 5 = Rubber / Treads
uniform bool u_reflection_pass = false;
uniform float u_water_clip_z = -999.0;
uniform float u_rotor_sweep_radius = 0.0;
uniform vec3 frame_c_loc[64];
uniform int shading_bands = 0;   // 0 = smooth (v1.2.1 default), >1 = AO-safe quantized lightfield
uniform float hue_shift_strength = 0.0; // 0 = v1.3.0 compat, 0.35-0.45 = Linear Oklab ΔL=0 pixel-art ramp!
uniform int point_light_count = 0;
uniform int hero_shadow_count = 0;
uniform bool has_hero_blocker = false;
uniform sampler2D hero_blocker_tex : filter_nearest;
uniform vec4 hero_blocker_params = vec4(-384.0, -384.0, 0.33333333, 256.0);
uniform vec4 point_lights_pos_r[32]; // xyz = world_vs, w = radius_vs
uniform vec4 point_lights_col_i[32]; // rgb = color, a = intensity
// 1024x2 RGBA8 Linear Gameplay FX LUT (STRICTLY NO source_color! Shared with Impostor & 8/9 Water Reflections!)
uniform sampler2D entity_fx_tex : filter_nearest;
uniform bool has_entity_fx_tex = false;
uniform float fx_time_sec = 0.0;
uniform float water_level_z = -999.0;
uniform float hdr_emissive_gain = 0.85;

varying vec3 v_world_g;
varying vec3 v_rot_c0;
varying vec3 v_rot_c1;
varying vec3 v_rot_c2;
varying vec3 v_inv_c0;
varying vec3 v_inv_c1;
varying vec3 v_inv_c2;
varying vec3 v_part_origin_vs;
varying vec4 v_team_rgba;   // rgb = team_rgb, a = use_team
varying vec4 v_inst_custom; // x = code11_raw, y = cutaway_z, z = restack_spacing, w = (code9|frame6<<9)*4 + hb_ease
varying flat int v_frame_idx;
varying flat int v_frame_z_offset;

float bayer4x4(ivec2 px) {
	int x = px.x & 3;
	int y = px.y & 3;
	int idx = (y << 2) | x;
	const int M[16] = int[16](
		0, 8, 2, 10,
		12, 4, 14, 6,
		3, 11, 1, 9,
		15, 7, 13, 5
	);
	return (float(M[idx]) + 0.5) / 16.0;
}

float quantize_light_scalar(float v, int bands, float dither) {
	if (bands <= 1) {
		return v;
	}
	float bf = float(bands);
	return clamp(floor(clamp(v, 0.0, 1.5) * bf + (dither - 0.5) * 0.45) / bf, 0.0, 1.5);
}

// v1.4.3 True 2D Amanatides-Woo DDA over L2-hot 256x256 R16F blocker (max_steps=32, 3.3-vox norm bias, step>0)
float trace_hero_point_shadow(vec3 hit_world, vec3 n_world, vec3 light_pos) {
	float n_xy_len = length(n_world.xy);
	vec2 bias_xy = (n_xy_len > 0.15) ? (n_world.xy / n_xy_len) * 3.3 : vec2(0.0);
	vec3 p0 = vec3(hit_world.xy + bias_xy, hit_world.z + 1.5);
	vec3 seg = light_pos - p0;
	float inv_cell = hero_blocker_params.z;
	int grid_n = int(round(hero_blocker_params.w));
	vec2 g0 = (p0.xy - hero_blocker_params.xy) * inv_cell;
	vec2 g1 = (light_pos.xy - hero_blocker_params.xy) * inv_cell;
	vec2 dg = g1 - g0;
	if (dot(dg, dg) < 0.25) {
		return 1.0;
	}
	ivec2 cell = ivec2(floor(g0));
	ivec2 end_cell = ivec2(floor(g1));
	ivec2 step_dir = ivec2(dg.x >= 0.0 ? 1 : -1, dg.y >= 0.0 ? 1 : -1);
	vec2 inv_dg = vec2(abs(dg.x) > 1e-6 ? 1.0 / dg.x : 1e20, abs(dg.y) > 1e-6 ? 1.0 / dg.y : 1e20);
	vec2 next_b = vec2(step_dir.x > 0 ? float(cell.x + 1) : float(cell.x), step_dir.y > 0 ? float(cell.y + 1) : float(cell.y));
	vec2 t_max = vec2(abs(dg.x) > 1e-6 ? (next_b.x - g0.x) * inv_dg.x : 1e20, abs(dg.y) > 1e-6 ? (next_b.y - g0.y) * inv_dg.y : 1e20);
	vec2 t_delta = vec2(abs(dg.x) > 1e-6 ? abs(inv_dg.x) : 1e20, abs(dg.y) > 1e-6 ? abs(inv_dg.y) : 1e20);
	float t_cur = 0.0;
	for (int step_i = 0; step_i < 32; step_i++) {
		if (t_max.x < t_max.y) {
			t_cur = t_max.x; t_max.x += t_delta.x; cell.x += step_dir.x;
		} else {
			t_cur = t_max.y; t_max.y += t_delta.y; cell.y += step_dir.y;
		}
		if (t_cur >= 0.999 || cell == end_cell || cell.x < 0 || cell.x >= grid_n || cell.y < 0 || cell.y >= grid_n) {
			break;
		}
		float t_mid = 0.5 * (t_cur + min(1.0, min(t_max.x, t_max.y)));
		float ray_z = p0.z + seg.z * t_mid;
		float blk_h = texelFetch(hero_blocker_tex, cell, 0).r;
		if (blk_h > ray_z + 0.5) {
			return 0.0;
		}
	}
	return 1.0;
}

vec3 decode_octahedral(vec2 enc) {
	vec2 f = enc * 2.0 - 1.0;
	float z = 1.0 - abs(f.x) - abs(f.y);
	if (z < 0.0) {
		vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
		f += (-z) * (-s);
	}
	return normalize(vec3(f, z));
}

// Forward+ Linear-RGB Oklab Hue-Shifted Ramp (Delta_L == 0.0000, strict max(0.0) Vulkan NaN guards!)
vec3 linear_rgb_to_oklab(vec3 c) {
	vec3 cl = max(vec3(0.0), c);
	float l_c = 0.4122214708 * cl.r + 0.5363325363 * cl.g + 0.0514459929 * cl.b;
	float m_c = 0.2119034982 * cl.r + 0.6806995451 * cl.g + 0.1073969566 * cl.b;
	float s_c = 0.0883024619 * cl.r + 0.2817188376 * cl.g + 0.6299787005 * cl.b;
	float l_ = pow(max(0.0, l_c), 0.3333333333);
	float m_ = pow(max(0.0, m_c), 0.3333333333);
	float s_ = pow(max(0.0, s_c), 0.3333333333);
	return vec3(
		0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
		1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
		0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
	);
}

vec3 oklab_to_linear_rgb(vec3 ok) {
	float l_ = ok.x + 0.3963377774 * ok.y + 0.2158037573 * ok.z;
	float m_ = ok.x - 0.1055613458 * ok.y - 0.0638541728 * ok.z;
	float s_ = ok.x - 0.0894841775 * ok.y - 1.2914855480 * ok.z;
	float l = l_ * l_ * l_;
	float m = m_ * m_ * m_;
	float s = s_ * s_ * s_;
	return max(vec3(0.0), vec3(
		+4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
	));
}

vec3 apply_oklab_hue_shift_linear(vec3 lin_rgb, float l_eff, float strength) {
	if (strength <= 0.001) {
		return lin_rgb;
	}
	vec3 ok = linear_rgb_to_oklab(lin_rgb);
	float L = clamp(ok.x, 0.0, 1.0);
	float env = 4.0 * L * (1.0 - L);
	float s = clamp(strength, 0.0, 1.0);
	float le = clamp(l_eff, 0.0, 1.0);
	float sh_w = pow(max(0.0, 1.0 - le), 1.4);
	float hi_w = smoothstep(0.55, 1.0, le);
	ok.y += (s * env) * (0.012 * hi_w - 0.008 * sh_w);
	ok.z += (s * env) * (0.032 * hi_w - 0.036 * sh_w);
	ok.yz *= (1.0 + 0.12 * s * (4.0 * le * (1.0 - le)));
	return clamp(oklab_to_linear_rgb(ok), 0.0, 1.0);
}

float hash31_dmg(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

void apply_volumetric_damage(vec3 hit_loc_phys, int damage_q, inout vec3 rgb, inout vec3 n_vr, inout float em_w) {
	if (damage_q <= 0) {
		return;
	}
	vec3 c2 = floor(hit_loc_phys * 0.5);
	vec3 c4 = floor(hit_loc_phys * 0.25);
	float h_macro = hash31_dmg(c4 + vec3(11.0, 7.0, 3.0));
	float h_micro = hash31_dmg(c2 + vec3(3.0, 17.0, 29.0));
	float field = 0.62 * h_macro + 0.38 * h_micro;
	float dmg_u = float(damage_q) / 3.0;
	float scorch_thr = mix(0.28, 0.68, dmg_u);
	if (field < scorch_thr) {
		float cavity_thr = (damage_q >= 2) ? mix(0.16, 0.38, (dmg_u - 0.5) * 2.0) : 0.0;
		if (damage_q >= 2 && field < cavity_thr) {
			rgb = mix(rgb * 0.22, vec3(0.08, 0.07, 0.065), 0.78);
			vec3 dent_n = normalize(vec3(h_micro - 0.5, h_macro - 0.5, -0.35));
			n_vr = normalize(mix(n_vr, dent_n, 0.55));
			if (h_micro > ((damage_q == 3) ? 0.56 : 0.74)) {
				rgb = vec3(1.0, 0.42, 0.10);
				em_w = max(em_w, (damage_q == 3) ? 0.92 : 0.78);
			}
		} else {
			float ch_w = clamp((scorch_thr - field) / max(0.08, scorch_thr), 0.0, 1.0);
			vec3 soot = (damage_q == 1) ? vec3(0.20, 0.21, 0.23) : vec3(0.14, 0.12, 0.11);
			rgb = mix(rgb, soot, ch_w * mix(0.42, 0.82, dmg_u));
		}
	}
	if (damage_q == 3 && em_w < 0.25) {
		rgb *= 0.76;
	}
}

ivec2 decode_grid_cell(ivec3 c) {
	vec4 g = texelFetch(grid_tex3d, ivec3(c.x, c.y, c.z + v_frame_z_offset), 0);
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
	ivec3 c, vec3 n_loc, vec3 face_n, ivec3 dims,
	float can_dz, bool is_interior, vec3 base_int,
	out float ao_out, out vec3 bounce_out, out vec3 em_bleed_out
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
		weights[0] = 0.36; weights[1] = 0.16; weights[2] = 0.16; weights[3] = 0.16; weights[4] = 0.16;
	} else {
		ray_count = 4;
		vec3 up_ref = (abs(n_loc.z) < 0.9) ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
		vec3 t1_e = normalize(cross(up_ref, n_loc));
		vec3 t2_e = cross(n_loc, t1_e);
		rays[0] = n_loc;
		rays[1] = normalize(COS_28 * n_loc + SIN_28 * t1_e);
		rays[2] = normalize(COS_28 * n_loc + SIN_28 * (-0.5 * t1_e + SQRT3_HALF * t2_e));
		rays[3] = normalize(COS_28 * n_loc + SIN_28 * (-0.5 * t1_e - SQRT3_HALF * t2_e));
		weights[0] = 0.34; weights[1] = 0.22; weights[2] = 0.22; weights[3] = 0.22;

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
			if (qi.x < 0 || qi.x >= dims.x || qi.y < 0 || qi.y >= dims.y || qi.z < 0 || qi.z >= dims.z) break;
			ivec3 dq = qi - c;
			float t_phys = length(vec3(float(dq.x), float(dq.y), float(dq.z) * can_dz));
			if (t_phys > 12.0) break;
			ivec2 cell = decode_grid_cell(qi);
			if (cell.x != 1) {
				if (cell.x == 0) {
					v_j = min(v_j, clamp(t_phys / 12.0, 0.0, 1.0));
					hit_occ_rgb = base_int;
					has_diff_hit = true;
				} else {
					ivec2 occ_st = ivec2(cell.y & 1023, cell.y >> 10);
					vec4 occ_s0 = texelFetch(skin_tex0, occ_st, 0);
					vec4 occ_s1 = texelFetch(skin_tex1, occ_st, 0);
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
		if (has_diff_hit) bounce_acc += w_j * (1.0 - v_j) * hit_occ_rgb * 0.22;
		vis_sum += w_j * v_j;
	}

	em_bleed_out = clamp(em_bleed * 0.95, 0.0, 0.45);
	float ao_raw = is_interior ? (0.44 + 0.56 * vis_sum) : (0.62 + 0.38 * vis_sum);
	float em_max = max(em_bleed_out.r, max(em_bleed_out.g, em_bleed_out.b));
	ao_out = mix(ao_raw, 1.0, clamp(em_max * 2.2, 0.0, 1.0));
	bounce_out = bounce_acc;
}

void vertex() {
	VERTEX += box_center_offset_gd;
	v_world_g = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 g_orig = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	v_part_origin_vs = vec3(g_orig.x, g_orig.z, g_orig.y);
	mat3 m3 = mat3(MODEL_MATRIX);
	mat3 sw = mat3(vec3(1.0, 0.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0));
	mat3 rot_vs = sw * m3 * sw;
	mat3 inv_rot_vs = inverse(rot_vs);
	v_rot_c0 = rot_vs[0]; v_rot_c1 = rot_vs[1]; v_rot_c2 = rot_vs[2];
	v_inv_c0 = inv_rot_vs[0]; v_inv_c1 = inv_rot_vs[1]; v_inv_c2 = inv_rot_vs[2];
	v_team_rgba = COLOR;
	v_inst_custom = INSTANCE_CUSTOM;
	int micro15_v = max(0, int(floor(INSTANCE_CUSTOM.w * 0.25 + 1e-4)));
	v_frame_idx = (micro15_v >> 9) & 63;
	v_frame_z_offset = v_frame_idx * grid_dims.z;
}

void fragment() {
	float c_cam = cos(cam_yaw_rad);
	float s_cam = sin(cam_yaw_rad);
	float texel_world = max(0.25, abs(dFdx(dot(v_world_g, vec3(c_cam, 0.0, -s_cam)))));
	mat3 rot_vs = mat3(v_rot_c0, v_rot_c1, v_rot_c2);
	mat3 inv_rot_vs = mat3(v_inv_c0, v_inv_c1, v_inv_c2);

	int micro15 = max(0, int(floor(v_inst_custom.w * 0.25 + 1e-4)));
	float hb_ease = clamp(v_inst_custom.w - float(micro15) * 4.0, 0.0, 1.0);
	// 15-bit layout: aux_mode(0) | aux_payload(1..6) | damage_q(7..8) | frame_idx6(9..14)
	int micro_code = micro15 & 511;
	int aux_mode = micro_code & 1;
	int aux_pay = (micro_code >> 1) & 63;
	int damage_q = (micro_code >> 7) & 3;
	int tread_en = (aux_mode == 0) ? (aux_pay & 1) : 0;
	int tread_ph = (aux_mode == 0) ? ((aux_pay >> 1) & 3) : 0;
	int mid_z_bin = (aux_mode == 0) ? ((aux_pay >> 3) & 7) : 0;
	int rotor_b = (aux_mode == 1) ? (aux_pay & 15) : 0;
	float tread_mid_z = -10.0 + float(mid_z_bin) * 3.0;

	vec3 hit_back_vs = vec3(v_world_g.x, v_world_g.z, v_world_g.y);
	vec3 ray_dir_w = normalize(-cam_to_cam_vs);
	vec3 ray_orig_w = hit_back_vs - ray_dir_w * 256.0;

	float eff_dz = canonical_dz * clamp(v_inst_custom.z > 0.01 ? v_inst_custom.z : 1.0, 0.05, 1.0);
	float inv_dz = 1.0 / max(1e-4, eff_dz);
	vec3 o_loc = inv_rot_vs * (ray_orig_w - v_part_origin_vs);
	vec3 d_loc = inv_rot_vs * ray_dir_w;
	vec3 o_g = vec3(o_loc.x, o_loc.y, o_loc.z * inv_dz) + pivot_grid;
	vec3 d = normalize(vec3(d_loc.x, d_loc.y, d_loc.z * inv_dz));

	int cut_z = (v_inst_custom.y > 0.5) ? int(round(v_inst_custom.y)) : -1;
	int z_lim = (cut_z > 0) ? min(cut_z, grid_dims.z) : grid_dims.z;
	ivec3 dims = ivec3(grid_dims.x, grid_dims.y, z_lim);
	vec3 inv_d = vec3(
		abs(d.x) > 1e-7 ? 1.0 / d.x : 1e20,
		abs(d.y) > 1e-7 ? 1.0 / d.y : 1e20,
		abs(d.z) > 1e-7 ? 1.0 / d.z : 1e20
	);

	// Replace early AABB discard with `aabb_hit` so rays missing thin rotor blades still test the tilted rotor disc!
	bool aabb_hit = true;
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
			if (oa < 0.0 || oa >= bm) { aabb_hit = false; break; }
		} else {
			float t0 = (0.0 - oa) * id;
			float t1 = (bm - oa) * id;
			if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
			if (t0 > t_enter) { t_enter = t0; enter_axis = a; }
			if (t1 < t_exit) { t_exit = t1; }
		}
	}
	if (t_exit < max(0.0, t_enter)) aabb_hit = false;

	bool hit = false;
	bool is_interior = false;
	int skin_idx = -1;
	vec3 face_n = vec3(0.0, 0.0, 1.0);
	ivec3 hit_cell = ivec3(0);
	float t = max(0.0, t_enter);

	// Phase 5C Pre-DDA Half-Space Waterline Clip (clips ray entry at z_world >= u_water_clip_z
	// with `enter_axis = -1` so submerged amphibious tracks NEVER occlude above-water reflections!)
	if (aabb_hit && u_reflection_pass) {
		vec3 o_phys = vec3(o_g.x - pivot_grid.x, o_g.y - pivot_grid.y, (o_g.z - pivot_grid.z) * eff_dz);
		vec3 d_phys = vec3(d.x, d.y, d.z * eff_dz);
		vec3 rot_row2 = vec3(rot_vs[0].z, rot_vs[1].z, rot_vs[2].z);
		float zw0 = v_part_origin_vs.z + dot(rot_row2, o_phys);
		float zws = dot(rot_row2, d_phys);
		if (zws > 1e-6) {
			float t_clip = (u_water_clip_z - zw0) / zws;
			if (t_clip > t_enter) {
				t_enter = t_clip;
				enter_axis = -1;
				face_n = normalize(inv_rot_vs * vec3(0.0, 0.0, -1.0));
			}
		} else if (zw0 < u_water_clip_z) {
			aabb_hit = false;
		}
		if (t_exit < max(0.0, t_enter)) aabb_hit = false;
		t = max(0.0, t_enter);
	}

	if (aabb_hit) {
		ivec3 step_dir = ivec3(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1, d.z >= 0.0 ? 1 : -1);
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

		for (int iter = 0; iter < 384; iter++) {
			if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || c.z < 0 || c.z >= dims.z) break;
			ivec2 cell = decode_grid_cell(c);
			if (cell.x == 2) { hit = true; skin_idx = cell.y; hit_cell = c; break; }
			if (cell.x == 0) { hit = true; is_interior = true; hit_cell = c; break; }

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
	}

	float dither_px = bayer4x4(ivec2(FRAGCOORD.xy));

	if (!hit) {
		// Full 6-DOF Tilted Rotor Motion-Blur Disc on local plane z_loc == 0.0 (D_sweep BoxMesh)
		if (rotor_b <= 0 || u_rotor_sweep_radius <= 0.5 || abs(d.z) <= 1e-5) {
			discard;
		}
		float t_disc = (pivot_grid.z - o_g.z) * inv_d.z;
		if (t_disc < 0.0) {
			discard;
		}
		vec3 p_disc_g = o_g + t_disc * d;
		vec3 p_disc_loc = vec3(p_disc_g.x - pivot_grid.x, p_disc_g.y - pivot_grid.y, 0.0);
		float r_d = length(p_disc_loc.xy);
		if (r_d > u_rotor_sweep_radius || r_d < 1.5) {
			discard;
		}
		vec3 hit_world_disc = v_part_origin_vs + rot_vs * p_disc_loc;
		if (u_reflection_pass && hit_world_disc.z < u_water_clip_z) {
			discard;
		}
		float blur_u = float(rotor_b) / 15.0;
		float ang = atan(p_disc_loc.y, p_disc_loc.x);
		float streak = 0.35 + 0.65 * abs(sin(2.0 * ang));
		float r_fade = 1.0 - smoothstep(u_rotor_sweep_radius * 0.72, u_rotor_sweep_radius, r_d);
		float dens = blur_u * (0.18 + 0.34 * streak) * r_fade;
		float dither_disc = bayer4x4(ivec2(floor(p_disc_loc.xy)));
		if (dither_disc >= dens) {
			discard;
		}
		float d_cam_disc = dot(hit_world_disc - cam_center_vs, cam_to_cam_vs);
		float u_depth_disc = clamp((depth_range.y - d_cam_disc) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth_disc) : u_depth_disc;
		vec3 disc_rgb = mix(vec3(0.16, 0.19, 0.23), vec3(0.42, 0.46, 0.52), streak) * (ambient_color + sun_color * 0.65);
		ALBEDO = clamp(disc_rgb, 0.0, 1.0);
	} else {
		vec3 pos_g = o_g + t * d;
		vec3 hit_loc_phys = vec3(pos_g.x - pivot_grid.x, pos_g.y - pivot_grid.y, (pos_g.z - pivot_grid.z) * eff_dz);
		vec3 hit_world_vs = v_part_origin_vs + rot_vs * hit_loc_phys;
		if (u_reflection_pass && hit_world_vs.z < u_water_clip_z - 0.15) {
			discard;
		}
		float d_cam = dot(hit_world_vs - cam_center_vs, cam_to_cam_vs);
		float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

		vec3 rgb = interior_rgb;
		vec3 n_loc = face_n;
		float team_w = 0.0;
		float em_w = 0.0;
		int mat_id = 0;

		if (is_interior) {
			float h_sc = fract(sin(dot(vec3(hit_cell), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
			float scorch = 0.78 + 0.28 * h_sc;
			rgb = clamp(interior_rgb * scorch, 0.0, 1.0);
			n_loc = face_n;
			team_w = 0.0;
			em_w = 0.0;
			mat_id = 6;
		} else {
			ivec2 st = ivec2(skin_idx & 1023, skin_idx >> 10);
			vec4 s0 = texelFetch(skin_tex0, st, 0);
			vec4 s1 = texelFetch(skin_tex1, st, 0);
			rgb = s0.rgb;
			n_loc = decode_octahedral(s1.rg);
			int mb = int(round(s1.b * 255.0));
			int ma = int(round(s1.a * 255.0));
			team_w = float((mb >> 4) & 15) / 15.0;
			em_w = float(mb & 15) / 15.0;
			mat_id = (ma >> 4) & 15;
		}

		// Grid-Space 4-Step MDF-HCR strictly BEFORE v_team_rgba (exact parity with rd/voxel_bake_impostor.glsl!)
		float ao_hcr = 1.0;
		vec3 bounce_hcr = vec3(0.0);
		vec3 em_hcr = vec3(0.0);
		compute_mdf_hcr(hit_cell, n_loc, face_n, dims, eff_dz, is_interior, interior_rgb, ao_hcr, bounce_hcr, em_hcr);
		rgb = clamp(rgb * mix(ao_hcr, 1.0, em_w) + (rgb * bounce_hcr + em_hcr) * (1.0 - em_w) * (1.0 - team_w), 0.0, 1.0);

		if (v_team_rgba.a > 0.5 && team_w > 0.02) {
			float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
			float shade = 0.22 + 1.28 * lum;
			float hi = (lum > 0.78) ? ((lum - 0.78) * 0.55) : 0.0;
			rgb = mix(rgb, clamp(v_team_rgba.rgb * shade + vec3(hi), 0.0, 1.0), team_w);
		}

		// Unified centered part-local coordinates matching Impostor bit-for-bit across all 64 frames!
		vec3 hit_loc_c = hit_loc_phys - frame_c_loc[clamp(v_frame_idx, 0, 63)];

		// Phase 5A: Closed-loop 4-phase tread lug shading matching Impostor bit-for-bit on mat_id == 5!
		if (tread_en != 0 && mat_id == tread_mat_id) {
			float dir_sign = (hit_loc_c.z > tread_mid_z) ? 1.0 : -1.0;
			int lug = int(floor(hit_loc_c.y - dir_sign * float(tread_ph))) & 3;
			float lug_mul = (lug == 0) ? 0.84 : ((lug == 2) ? 1.14 : 1.0);
			rgb = clamp(rgb * lug_mul, 0.0, 1.0);
		}

		vec3 n_world = normalize(transpose(inv_rot_vs) * n_loc);
		vec3 n_vr = normalize(vec3(c_cam * n_world.x - s_cam * n_world.y, s_cam * n_world.x + c_cam * n_world.y, n_world.z));

		// Unified Convex-Only GW-MBG on intact normals BEFORE apply_volumetric_damage()
		vec4 mat_p = material_lut[clamp(mat_id, 0, 15)];
		float zoom_fade = smoothstep(1.45, 1.05, texel_world);
		float w_conv = 0.0;
		bool is_conv[4] = bool[4](false, false, false, false);
		vec3 conv_n[4] = vec3[4](vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0));
		int conv_cnt = 0;
		if (!u_reflection_pass && !is_interior && texel_world <= 1.45 && mat_p.x <= 0.72 && em_w <= 0.5) {
			ivec3 fn_i = ivec3(round(face_n));
			ivec3 t1 = (abs(fn_i.x) > 0) ? ivec3(0, 1, 0) : ivec3(1, 0, 0);
			ivec3 t2 = (abs(fn_i.z) > 0) ? ivec3(0, 1, 0) : ivec3(0, 0, 1);
			ivec3 deltas[4] = ivec3[4](t1, -t1, t2, -t2);
			bool n_ok[4] = bool[4](false, false, false, false);
			vec3 n_dP[4];
			vec3 n_nk[4];
			for (int k = 0; k < 4; k++) {
				ivec3 dlt = deltas[k];
				ivec3 nb = hit_cell + dlt;
				vec3 dPk = vec3(float(dlt.x), float(dlt.y), float(dlt.z) * eff_dz);
				int sk_k = -1;
				if (nb.x >= 0 && nb.x < dims.x && nb.y >= 0 && nb.y < dims.y && nb.z >= 0 && nb.z < dims.z) {
					ivec2 c1 = decode_grid_cell(nb);
					if (c1.x == 2) sk_k = c1.y;
				}
				if (sk_k < 0) {
					ivec3 nb2 = hit_cell + dlt - fn_i;
					if (nb2.x >= 0 && nb2.x < dims.x && nb2.y >= 0 && nb2.y < dims.y && nb2.z >= 0 && nb2.z < dims.z) {
						ivec2 c2 = decode_grid_cell(nb2);
						if (c2.x == 2) {
							sk_k = c2.y;
							dPk = vec3(float(dlt.x - fn_i.x), float(dlt.y - fn_i.y), float(dlt.z - fn_i.z) * eff_dz);
						}
					}
				}
				if (sk_k < 0) {
					ivec3 nb3 = hit_cell - fn_i;
					if (nb3.x >= 0 && nb3.x < dims.x && nb3.y >= 0 && nb3.y < dims.y && nb3.z >= 0 && nb3.z < dims.z) {
						ivec2 c3 = decode_grid_cell(nb3);
						if (c3.x == 2) {
							sk_k = c3.y;
							dPk = vec3(float(dlt.x - fn_i.x), float(dlt.y - fn_i.y), float(dlt.z - fn_i.z) * eff_dz);
						}
					}
				}
				if (sk_k < 0) continue;
				vec4 s1_k = texelFetch(skin_tex1, ivec2(sk_k & 1023, sk_k >> 10), 0);
				vec3 nk_loc = decode_octahedral(s1_k.rg);
				if (abs(dot(dPk, n_loc)) < 1.35 && dot(dPk, dPk) < 12.25 && dot(nk_loc, n_loc) > -0.15) {
					n_ok[k] = true;
					n_dP[k] = dPk;
					n_nk[k] = nk_loc;
					if (dot(nk_loc - n_loc, normalize(dPk)) > 0.05) {
						is_conv[k] = true;
						vec3 nkw = normalize(transpose(inv_rot_vs) * nk_loc);
						conv_n[k] = normalize(vec3(c_cam * nkw.x - s_cam * nkw.y, s_cam * nkw.x + c_cam * nkw.y, nkw.z));
						conv_cnt += 1;
					}
				}
			}
			if ((n_ok[0] || n_ok[1]) && (n_ok[2] || n_ok[3]) && conv_cnt > 0) {
				vec3 Pu = (n_ok[0] && n_ok[1]) ? (0.5 * (n_dP[0] - n_dP[1])) : (n_ok[0] ? n_dP[0] : -n_dP[1]);
				vec3 nu = (n_ok[0] && n_ok[1]) ? (0.5 * (n_nk[0] - n_nk[1])) : (n_ok[0] ? (n_nk[0] - n_loc) : (n_loc - n_nk[1]));
				vec3 Pv = (n_ok[2] && n_ok[3]) ? (0.5 * (n_dP[2] - n_dP[3])) : (n_ok[2] ? n_dP[2] : -n_dP[3]);
				vec3 nv = (n_ok[2] && n_ok[3]) ? (0.5 * (n_nk[2] - n_nk[3])) : (n_ok[2] ? (n_nk[2] - n_loc) : (n_loc - n_nk[3]));
				float ff_e = dot(Pu, Pu);
				float ff_f = dot(Pu, Pv);
				float ff_g = dot(Pv, Pv);
				float sf_l = dot(nu, Pu);
				float sf_m = 0.5 * (dot(nu, Pv) + dot(nv, Pu));
				float sf_n = dot(nv, Pv);
				float denom = 2.0 * (ff_e * ff_g - ff_f * ff_f);
				float H_curv = (denom > 1e-4) ? ((ff_e * sf_n - 2.0 * ff_f * sf_m + ff_g * sf_l) / denom) : 0.0;
				w_conv = smoothstep(0.11, 0.24, H_curv) * (1.0 - mat_p.x) * (0.25 + 0.75 * max(mat_p.y, mat_p.z)) * (1.0 - em_w) * (1.0 - 0.25 * float(damage_q)) * zoom_fade;
			}
		}

		// Unified 3D Volumetric Damage (matches voxel_impostor.gdshader bit-for-bit incl. 8/9 Water Reflections!)
		apply_volumetric_damage(hit_loc_c, damage_q, rgb, n_vr, em_w);

		// Hoisted object-space Bayer 4x4 & early Gameplay FX LUT (stealth_dither / holo / Wet Lower-Z flag)
		float dither_obj = bayer4x4(ivec2(floor(hit_loc_c.xy + vec2(hit_loc_c.z, 0.0))));
		int slot10_fx = clamp(int(round(v_inst_custom.x)), 0, 2047) & 1023;
		vec4 fx0 = vec4(0.0);
		vec4 fx1 = vec4(0.0);
		int fx_flags = 0;
		if (has_entity_fx_tex && slot10_fx > 0) {
			fx0 = texelFetch(entity_fx_tex, ivec2(slot10_fx, 0), 0);
			fx1 = texelFetch(entity_fx_tex, ivec2(slot10_fx, 1), 0);
			if (fx0.g > 0.02 && dither_obj < fx0.g) {
				discard;
			}
			fx_flags = int(round(fx0.a * 255.0));
			if (slot10_fx >= 1022 || (fx_flags & 1) != 0) {
				int scan_bit = int(floor(hit_loc_c.z * 1.5 + fx_time_sec * 5.0)) & 1;
				if (scan_bit == 0 && dither_obj < 0.62) {
					discard;
				}
			}
		}

		// Wet Lower-Z (only non-static units flooded by water_level_z, incl. 8/9 Water Reflections!)
		float wet_w = 0.0;
		if (((fx_flags & 2) != 0) && (water_level_z > -900.0) && (hit_world_vs.z < water_level_z + 2.2)) {
			wet_w = smoothstep(water_level_z + 2.2, water_level_z - 0.3, hit_world_vs.z);
			rgb *= mix(1.0, 0.56, wet_w);
		}
		float rough = mix(mat_p.x, min(mat_p.x, 0.18), wet_w);
		float spec_str = mix(mat_p.y, max(mat_p.y, 0.72), wet_w);
		float metallic = mat_p.z;
		float fres_str = mix(mat_p.w, max(mat_p.w, 0.42), wet_w);

		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		float sin_e = max(0.15, sin(elev_rad));
		// Exact view vector in reflection pass flips Z -> -sin(E) so underside speculars match mirror ray!
		vec3 view_vr = normalize(vec3(0.0, cos(elev_rad), u_reflection_pass ? -sin_e : sin_e));
		vec3 h_raw = sun_dir_vr + view_vr;
		vec3 half_v = (dot(h_raw, h_raw) > 1e-6) ? normalize(h_raw) : vec3(0.0, 0.0, 1.0);
		float spec = pow(max(0.0, dot(n_vr, half_v)), mix(64.0, 6.0, rough)) * spec_str * step(0.01, ndotl);

		// SHAC + STAM (Unified RG16F Shadow Mask, Receiver Normal-Offset + tan(sun_el) bias + scale-aware OBB tilt drop + STAM)
		float shadow_mul = 1.0;
		float stam_t = 0.0;
		if (!u_reflection_pass && shadow_strength > 0.001) {
			float sin_sun = max(0.15, sun_dir_vr.z);
			float cos_sun = length(sun_dir_vr.xy);
			float tan_sun = sin_sun / max(0.15, cos_sun);
			float z_bias = clamp(0.85 + 0.55 * tan_sun, 1.05, 4.0);
			float tilt_drop = max(0.0, (v_part_origin_vs.z + hit_loc_phys.z * length(rot_vs[0])) - hit_world_vs.z);
			vec3 p_shd = hit_world_vs + vec3(n_world.xy * 2.4 * (1.0 - abs(n_world.z)) * smoothstep(0.0, 0.20, ndotl), 0.0);
			vec2 g_proj = p_shd.xy + p_shd.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				bool sh_has_sun = (sh.r >= 0.75);
				float sh_z_occ = sh.g;
				if (sh_has_sun && (hit_world_vs.z + tilt_drop + z_bias < sh_z_occ)) {
					shadow_mul = 1.0 - shadow_strength * (1.0 - em_w);
				}
				if (mat_id == 8 && sh_has_sun && sh_z_occ > hit_world_vs.z + 0.25) {
					float d_sun = (sh_z_occ - hit_world_vs.z) / max(0.25, sin_sun);
					float t_s = clamp(1.0 - d_sun * 0.11, 0.0, 1.0);
					stam_t = t_s * t_s * smoothstep(0.35, 0.0, ndotl);
				}
			}
		}

		// Convex-Only GW-MBG Bevel Specular + n_bevel
		float bevel_exp = mix(20.0, 6.0, mat_p.x);
		float delta_spec_bevel = 0.0;
		vec3 n_bevel = n_vr;
		if (w_conv > 0.001 && conv_cnt > 0) {
			float h0 = dot(n_vr, half_v);
			float max_mu = max(0.0, h0);
			vec3 n_sum = n_vr;
			for (int k = 0; k < 4; k++) {
				if (!is_conv[k]) continue;
				vec3 nk_v = conv_n[k];
				n_sum += nk_v;
				float c = clamp(dot(n_vr, nk_v), -1.0, 1.0);
				float s = sqrt(max(0.0, 1.0 - c * c));
				float h1 = dot(nk_v, half_v);
				if (c < 0.995 && h1 >= 0.0 && h0 * s >= h1 * c) {
					float p2 = (h1 - c * h0) / max(1e-4, s);
					max_mu = max(max_mu, sqrt(h0 * h0 + p2 * p2));
				}
			}
			n_bevel = normalize(n_sum);
			float base_b = pow(max(0.0, h0), mix(64.0, 6.0, mat_p.x));
			float arc_b = pow(clamp(max_mu, 0.0, 1.0), bevel_exp);
			delta_spec_bevel = max(0.0, arc_b - base_b) * w_conv * 1.60;
		}

		float ndotl_q = quantize_light_scalar(ndotl, shading_bands, dither_obj);
		float spec_q = (shading_bands > 1) ? quantize_light_scalar(spec, max(2, shading_bands - 1), dither_obj) : spec;

		// Dynamic Battle Point Lights (<=32) + 2D Amanatides-Woo DDA Hero PointLights (<=8 scene, <=4/px!)
		vec3 pt_light = vec3(0.0);
		vec3 pt_spec = vec3(0.0);
		vec3 n_pl = (w_conv > 0.001) ? normalize(mix(n_vr, n_bevel, w_conv)) : n_vr;
		int plc = clamp(point_light_count, 0, 32);
		int hsc = clamp(hero_shadow_count, 0, plc);
		int hero_dda_used = 0;
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - hit_world_vs;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float dist = sqrt(dist2);
				vec3 d_vr = vec3(c_cam * d_w.x - s_cam * d_w.y, s_cam * d_w.x + c_cam * d_w.y, d_w.z);
				vec3 l_dir = d_vr / max(1e-4, dist);
				float l_dot_blk = max(0.0, dot(n_vr, l_dir));
				float l_dot = max(0.0, dot(n_pl, l_dir));
				float h_vis = 1.0;
				if (!u_reflection_pass && li < hsc && has_hero_blocker) {
					if (l_dot_blk <= 0.01) {
						h_vis = 0.0;
					} else if (hero_dda_used < 4) {
						h_vis = trace_hero_point_shadow(hit_world_vs, n_world, pl_pr.xyz);
						hero_dda_used += 1;
					}
				}
				if (h_vis > 0.01) {
					float att = clamp(1.0 - dist / rad, 0.0, 1.0);
					att = att * att;
					float p_term = quantize_light_scalar(att * (0.25 + 0.75 * l_dot) * h_vis, shading_bands, dither_obj);
					vec4 pl_ci = point_lights_col_i[li];
					pt_light += pl_ci.rgb * (pl_ci.a * p_term);
					if (w_conv > 0.001) {
						vec3 lh_raw = l_dir + view_vr;
						vec3 l_half = (dot(lh_raw, lh_raw) > 1e-6) ? normalize(lh_raw) : n_bevel;
						pt_spec += pl_ci.rgb * (pl_ci.a * att * h_vis * pow(max(0.0, dot(n_bevel, l_half)), bevel_exp) * w_conv * 0.35);
					}
				}
			}
		}

		// #1 Metallic/Fresnel (u_reflection_pass-aware!) + STAM + GW-MBG
		float diff_mul = mix(1.0, 0.58, metallic);
		vec3 spec_col = mix(sun_color, sun_color * rgb, metallic);
		float ndotv = clamp(dot(n_vr, view_vr), 0.0, 1.0);
		float fres_raw = fres_str * pow(1.0 - ndotv, 2.5);
		float fres_q = (shading_bands > 1) ? quantize_light_scalar(fres_raw, max(2, shading_bands - 1), dither_obj) : fres_raw;
		vec3 refl_v = reflect(-view_vr, n_vr);
		float sky_band = step(0.02, refl_v.z + (dither_obj - 0.5) * 0.08);
		vec3 horiz_col = mix(ambient_color * 0.45, mix(ambient_color * 1.10, sun_color * 0.85, 0.45), sky_band);
		vec3 metal_refl = mix(vec3(0.75, 0.82, 0.92), rgb, metallic) * horiz_col * (fres_q * 0.40 + metallic * (1.0 - rough * 0.65) * 0.35) * (0.35 + 0.65 * shadow_mul);
		vec3 stam_glow = rgb * sun_color * (0.65 * stam_t);

		vec3 refl_bounce = u_reflection_pass ? (max(0.0, -n_world.z) * vec3(0.28, 0.38, 0.46) + vec3(0.08, 0.12, 0.16)) : vec3(0.0);
		vec3 lit = rgb * (ambient_color + refl_bounce + sun_color * (0.38 + 0.82 * ndotl_q) * shadow_mul + pt_light) * diff_mul
			+ spec_col * ((spec_q * 0.45 + delta_spec_bevel) * shadow_mul) + pt_spec + metal_refl + stam_glow;
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp(ndotl_q * shadow_mul + pt_lum * 0.85, 0.0, 1.0);
		lit = apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength);
		vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
		if (has_entity_fx_tex && slot10_fx > 0) {
			int fx_b = int(round(fx0.b * 255.0));
			int fx_mode = fx_b & 15;
			float fx_int = float((fx_b >> 4) & 15) / 15.0;
			if (slot10_fx >= 1022 || (fx_flags & 1) != 0) {
				float rim_l = 0.45 + 0.55 * clamp(1.0 - abs(n_vr.z), 0.0, 1.0);
				final_rgb = clamp(fx1.rgb * (0.65 + 0.50 * rim_l), 0.0, 1.0);
			} else if (fx_mode > 0 && fx_int > 0.01) {
				float pat_w = fx_int * 0.52;
				if (fx_mode == 5) {
					float gl_s = step(0.5, fract(hit_loc_c.z * 0.35 + fx_time_sec * 7.0));
					pat_w *= (0.55 + 0.45 * gl_s);
				}
				final_rgb = clamp(mix(final_rgb, fx1.rgb * (0.55 + 0.55 * l_eff) + fx1.rgb * 0.22, pat_w), 0.0, 1.0);
			}
			if (fx0.g > 0.02) {
				final_rgb = clamp(mix(final_rgb, vec3(0.42, 0.76, 0.96), fx0.g * 0.32), 0.0, 1.0);
			}
			if (fx0.r > 0.02) {
				final_rgb = clamp(mix(final_rgb, vec3(1.0, 0.96, 0.88), fx0.r * 0.88), 0.0, 1.0);
			}
		}
		// Post-FX HDR Emissives strictly AFTER status_tint/hit_flash clamps (!u_reflection_pass, skip blueprints & cloaked!)
		bool is_bp_or_holo = (slot10_fx >= 1022) || (has_entity_fx_tex && slot10_fx > 0 && (fx_flags & 1) != 0);
		bool is_cloaked = has_entity_fx_tex && slot10_fx > 0 && (fx0.g > 0.02);
		if (!u_reflection_pass && !is_bp_or_holo && !is_cloaked && em_w > 0.01 && hdr_emissive_gain > 0.001) {
			float pk = max(0.25, max(rgb.r, max(rgb.g, rgb.b)));
			vec3 em_hdr = (rgb / pk) * (em_w * hdr_emissive_gain);
			final_rgb += em_hdr;
		}
		if (debug_tint_mode > 0 && !u_reflection_pass) {
			// Cyan = Live 3D Ray-March (ease == 1), Yellow = 0.15s Handback Slew (0 < ease < 1)
			vec3 tint = (hb_ease > 0.99) ? vec3(0.22, 0.91, 1.0) : vec3(0.98, 0.85, 0.20);
			final_rgb = mix(final_rgb, tint, 0.34);
		}
		ALBEDO = final_rgb;
	}
}
