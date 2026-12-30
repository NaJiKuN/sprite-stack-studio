shader_type spatial;
render_mode unshaded, depth_draw_always, cull_disabled;

// VoxelStack Studio v1.0 — Godot 4.3+ Path B Instanced 2×RGBA8 Impostor Shader
// Implements Gates 1.1, 3.1, 3.2 (Reversed-Z aware DEPTH), 3.3 (RG16F Unified Shadow Mask +Z_w*k_throw),
// and 4.3 (View-Relative Octahedral Normal + 16-entry MaterialLUT + Per-Instance Team Color).

const float HEIGHT_QUANT_STEP = 0.125;
const float Z_LOCAL_BIAS = -128.0;

uniform sampler2D atlas_tex0 : filter_nearest;
uniform sampler2D atlas_tex1 : filter_nearest;
uniform sampler2D shadow_mask_tex : filter_nearest; // Unified RG16F Shadow Mask (R=cov, G=elevated alt world)

uniform vec3 cam_center_vs = vec3(0.0);
uniform vec3 cam_right_vs = vec3(1.0, 0.0, 0.0);
uniform vec3 cam_to_cam_vs = vec3(0.0, 0.7337, 0.6794);
uniform float cam_yaw_rad = 0.0;
uniform float elev_rad = 0.747; // 42.8 deg
uniform vec2 depth_range = vec2(-1024.0, 1024.0);
uniform bool u_reversed_z = true;

uniform vec3 sun_dir_vr = vec3(0.4056, 0.4056, 0.8192);
uniform vec3 sun_color = vec3(1.0, 0.96, 0.88);
uniform vec3 ambient_color = vec3(0.35, 0.39, 0.46);
uniform float shadow_strength = 0.58;
uniform vec2 k_throw_world = vec2(-0.55, -0.55);
uniform vec4 shadow_uv_xform = vec4(0.002, 0.003, 0.5, 0.5);
uniform vec4 material_lut[16];
uniform int debug_tint_mode = 0; // 1 = Tiberian Worlds Amber Impostor tint
uniform int tread_mat_id = 5;    // Verified in engine/materials.py: 5 = Rubber / Treads
uniform int shading_bands = 0;   // 0 = smooth (v1.2.1 default), >1 = AO-safe quantized lightfield
uniform float hue_shift_strength = 0.0; // 0 = v1.3.0 compat, 0.35-0.45 = Linear Oklab ΔL=0 pixel-art ramp!
uniform int point_light_count = 0;
uniform int hero_shadow_count = 0;
uniform bool has_hero_blocker = false;
uniform sampler2D hero_blocker_tex : filter_nearest;
uniform vec4 hero_blocker_params = vec4(-384.0, -384.0, 0.33333333, 256.0);
uniform vec4 point_lights_pos_r[32]; // xyz = world_vs, w = radius_vs
uniform vec4 point_lights_col_i[32]; // rgb = color, a = intensity
// 1024x2 RGBA8 Linear Gameplay FX LUT (STRICTLY NO source_color! 0 extra DCs, 0 LRU pollution!)
uniform sampler2D entity_fx_tex : filter_nearest;
uniform bool has_entity_fx_tex = false;
uniform float fx_time_sec = 0.0;
uniform float water_level_z = -999.0;
uniform float hdr_emissive_gain = 0.85;
uniform sampler2D env_surf_tex : filter_nearest;
uniform bool env_surf_enabled = false;
uniform vec4 env_window_params = vec4(-512.0, -512.0, 0.0, 0.0);

varying vec4 v_uv_delta;      // xy = v_uv, zw = v_delta_screen
varying vec4 v_pivot_z;
varying vec4 v_team_rgba;     // rgb = team color, a = use_team (0..1)
varying vec4 v_meta_f;        // x = v_pivot_depth, y = v_scale, zw = v_quad_size
varying flat ivec4 v_codes;   // x = v_micro_code, y = v_slot10, z = v_tilt12, w = v_flex_q
varying flat vec4 v_cdsd_cc;  // xy = v_cd_sd, zw = v_cell_center_px
varying flat ivec4 v_cell_px_bounds;
varying flat vec4 v_rvr_c0_z; // xyz = R_vr[0], w = z_half
varying flat vec4 v_rvr_c1_px;// xyz = R_vr[1], w = v_par.x
varying flat vec4 v_rvr_c2_py;// xyz = R_vr[2], w = v_par.y
varying flat vec4 v_minv;     // xy = M_aff_inv[0], zw = M_aff_inv[1]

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

// Unified 3D object-space progressive volumetric damage (2x2x2 local blocks, 0 discard, 0 DEPTH edit -> 0 Handback Pop!)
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

vec3 rodrigues_xy(vec3 v, vec2 k_xy, float c_t, float s_t) {
	vec3 k = vec3(k_xy, 0.0);
	return v * c_t + cross(k, v) * s_t + k * (dot(k, v) * (1.0 - c_t));
}

void vertex() {
	// 20-float packed MultiMesh layout (v1.5.0):
	// - MODEL_MATRIX[2] = cam_fwd_gd * (1.0 + float(micro_code_18bit)) [100% orthogonal, det > 0, 0 NaN!]
	// - INSTANCE_CUSTOM = (cns_k + uv_min_x, tilt12 + uv_min_y, ±uv_w (sign encodes use_team!), uv_h)
	// - COLOR           = (team_r, team_g, team_b, entity_id_norm)
	float use_team_f = (INSTANCE_CUSTOM.z >= 0.0) ? 1.0 : 0.0;
	int cns_k = int(floor(INSTANCE_CUSTOM.x));
	float uv_min_x = fract(INSTANCE_CUSTOM.x);
	int tilt12 = int(floor(INSTANCE_CUSTOM.y));
	float uv_min_y = fract(INSTANCE_CUSTOM.y);
	float d_yaw = (cns_k > 0) ? float(cns_k - 32) * (6.28318530718 / 1024.0) : 0.0;
	vec2 cd_sd = vec2(cos(d_yaw), sin(d_yaw));

	float q_w = length(MODEL_MATRIX[0].xyz);
	float q_h = length(MODEL_MATRIX[1].xyz);
	float cell_w_px = max(1e-4, abs(INSTANCE_CUSTOM.z) * 2048.0);
	float cell_h_px = max(1e-4, INSTANCE_CUSTOM.w * 2048.0);
	float v_sc = max(1e-4, q_w / cell_w_px);
	int x0_px = int(round(uv_min_x * 2048.0));
	int y0_px = int(round(uv_min_y * 2048.0));
	v_cell_px_bounds = ivec4(x0_px, y0_px, x0_px + max(1, int(round(cell_w_px))) - 1, y0_px + max(1, int(round(cell_h_px))) - 1);
	vec2 cell_center_px = vec2(float(x0_px), float(y0_px)) + 0.5 * vec2(cell_w_px, cell_h_px);
	v_cdsd_cc = vec4(cd_sd, cell_center_px);

	int slot10 = clamp(int(round(COLOR.a)), 0, 2047) & 1023;
	vec3 g_origin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 vs_origin = vec3(g_origin.x, g_origin.z, g_origin.y);
	int flex_q = 0;

	if (tilt12 != 0) {
		int aq = (tilt12 >> 6) & 63;
		int bq = tilt12 & 63;
		float q_step = (8.0 * 3.14159265359 / 180.0) / 31.0;
		float alpha_vr = float(aq - 32) * q_step;
		float beta_vr = float(bq - 32) * q_step;
		float theta = length(vec2(alpha_vr, beta_vr));
		mat3 R_vr = mat3(1.0);
		if (theta > 1e-6) {
			float kx = alpha_vr / theta;
			float ky = beta_vr / theta;
			float c = cos(theta);
			float s = sin(theta);
			float t = 1.0 - c;
			R_vr = mat3(
				vec3(t * kx * kx + c, t * kx * ky, -s * ky),
				vec3(t * kx * ky,     t * ky * ky + c, s * kx),
				vec3(s * ky,          -s * kx,         c)
			);
		}
		float sin_e = max(0.15, sin(elev_rad));
		float cos_e = cos(elev_rad);
		float cot_e = cos_e / sin_e;
		vec3 r_u0 = R_vr[0];
		vec3 r_u1 = R_vr[1] * (-1.0 / sin_e);
		vec3 r_uz = R_vr[1] * cot_e + R_vr[2];
		vec2 m_c0 = vec2(r_u0.x, -r_u0.y * sin_e + r_u0.z * cos_e);
		vec2 m_c1 = vec2(r_u1.x, -r_u1.y * sin_e + r_u1.z * cos_e);
		vec2 p_tilt = vec2(r_uz.x, -r_uz.y * sin_e + r_uz.z * cos_e);
		mat2 M_aff_inv = inverse(mat2(m_c0, m_c1));
		vec2 v_par = M_aff_inv * p_tilt;
		float z_half = max(4.0, (0.5 * cell_h_px - 2.0) / max(0.25, cos_e));
		float hw_px = 0.5 * cell_w_px;
		float hh_px = 0.5 * cell_h_px;
		float exp_hw = abs(m_c0.x) * hw_px + abs(m_c1.x) * hh_px + z_half * abs(p_tilt.x) + 2.0;
		float exp_hh = abs(m_c0.y) * hw_px + abs(m_c1.y) * hh_px + z_half * abs(p_tilt.y) + 2.0;
		VERTEX.x *= max(1.0, exp_hw / max(1e-4, hw_px));
		VERTEX.y *= max(1.0, exp_hh / max(1e-4, hh_px));
		v_rvr_c0_z = vec4(R_vr[0], z_half);
		v_rvr_c1_px = vec4(R_vr[1], v_par.x);
		v_rvr_c2_py = vec4(R_vr[2], v_par.y);
		v_minv = vec4(M_aff_inv[0], M_aff_inv[1]);
	} else if (has_entity_fx_tex && slot10 > 0 && slot10 < 1022) {
		vec4 fx0_v = texelFetch(entity_fx_tex, ivec2(slot10, 0), 0);
		int fx_flags_v = int(round(fx0_v.a * 255.0));
		flex_q = (fx_flags_v >> 2) & 7;
		if (flex_q > 0) {
			vec4 fx1_v = texelFetch(entity_fx_tex, ivec2(slot10, 1), 0);
			int h_q = int(round(fx1_v.a * 255.0));
			float H_vox = max(1.0, float(h_q) * 0.5);
			float flex_u = float(flex_q) / 7.0;
			float texel_world_v = 2.0 / max(1e-4, abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
			float zoom_v = 1.0 / max(1e-4, texel_world_v);
			float zoom_fade_v = smoothstep(0.45, 0.75, zoom_v);
			float B_max = 10.5 / max(1.0, v_sc);

			vec2 bend_raw = vec2(0.0);
			if (env_surf_enabled) {
				ivec2 orig_i = ivec2(round(env_window_params.xy));
				ivec2 wi = ivec2(floor(vs_origin.xy));
				if (wi.x >= orig_i.x && wi.x < orig_i.x + 1024 && wi.y >= orig_i.y && wi.y < orig_i.y + 1024) {
					vec4 surf = texelFetch(env_surf_tex, ivec2(wi.x & 1023, wi.y & 1023), 0);
					bend_raw = clamp((round(surf.rg * 255.0) - 128.0) / 127.0, vec2(-1.0), vec2(1.0));
				}
			}
			vec2 wind_v = env_window_params.zw;
			vec2 ambient_sway = vec2(0.0);
			if (dot(wind_v, wind_v) > 1e-8) {
				float ph = dot(vs_origin.xy, vec2(0.073, 0.051));
				ambient_sway = wind_v * (0.14 + 0.06 * sin(ph));
			}
			vec2 total_bend = bend_raw + ambient_sway;
			float tb_len2 = dot(total_bend, total_bend);
			if (tb_len2 > 1.0) {
				total_bend *= inversesqrt(tb_len2);
			}
			vec2 b_w = total_bend * (flex_u * B_max * zoom_fade_v);
			float sin_e_v = max(0.15, sin(elev_rad));
			float cos_e_v = cos(elev_rad);
			float c_cam_v = cos(cam_yaw_rad);
			float s_cam_v = sin(cam_yaw_rad);
			vec2 b_vr = vec2(b_w.x * c_cam_v - b_w.y * s_cam_v, b_w.x * s_cam_v + b_w.y * c_cam_v);
			float u_z_tip = -0.25 * dot(b_w, b_w) / max(4.0, H_vox);
			vec2 d2 = vec2(b_vr.x, -b_vr.y * sin_e_v);
			vec2 d3 = vec2(0.0, u_z_tip * cos_e_v);
			float L_cap = 7.5 / max(1.0, v_sc);
			float a = length(d2);
			float b = abs(d3.y);
			float s = 1.0;
			if (b > 1e-6) {
				s = min(1.0, (-a + sqrt(a * a + 4.0 * b * L_cap)) / (2.0 * b));
			} else if (a > L_cap) {
				s = L_cap / a;
			}
			b_w *= s;
			b_vr *= s;
			d2 *= s;
			d3 *= (s * s);
			u_z_tip *= (s * s);

			vec2 pad_px = (a + b > 1e-4) ? (ceil(max(abs(d2), abs(d2 + d3))) + vec2(1.0)) : vec2(0.0);
			VERTEX.x *= (0.5 * cell_w_px + pad_px.x) / max(1e-4, 0.5 * cell_w_px);
			VERTEX.y *= (0.5 * cell_h_px + pad_px.y) / max(1e-4, 0.5 * cell_h_px);

			v_rvr_c0_z = vec4(d2.x, d2.y, d3.y, H_vox);
			v_rvr_c1_px = vec4(b_w.x, b_w.y, u_z_tip, 0.0);
			v_rvr_c2_py = vec4(b_vr.x, b_vr.y, 0.0, 0.0);
		}
	}

	vec2 cell_uv = VERTEX.xy + vec2(0.5);
	vec2 uv_out = vec2(uv_min_x, uv_min_y) + cell_uv * vec2(abs(INSTANCE_CUSTOM.z), INSTANCE_CUSTOM.w);
	vec2 delta_scr = vec2(VERTEX.x * q_w, VERTEX.y * q_h);
	v_uv_delta = vec4(uv_out, delta_scr);
	int micro_c = max(0, int(round(length(MODEL_MATRIX[2].xyz))) - 1);
	v_codes = ivec4(micro_c, slot10, tilt12, flex_q);
	v_team_rgba = vec4(COLOR.rgb, use_team_f);
	v_pivot_z = vec4(vs_origin, Z_LOCAL_BIAS);
	v_meta_f = vec4(dot(vs_origin - cam_center_vs, cam_to_cam_vs), v_sc, q_w, q_h);
}

void fragment() {
	vec2 v_uv = v_uv_delta.xy;
	vec2 v_delta_screen = v_uv_delta.zw;
	float v_pivot_depth = v_meta_f.x;
	float v_scale = v_meta_f.y;
	float v_inv_scale = 1.0 / v_scale;
	vec2 v_quad_size = v_meta_f.zw;
	int v_micro_code = v_codes.x;
	int v_slot10 = v_codes.y;
	int v_tilt12 = v_codes.z;
	int v_flex_q = v_codes.w;
	vec2 v_cd_sd = v_cdsd_cc.xy;
	vec2 v_cell_center_px = v_cdsd_cc.zw;

	float texel_world = max(0.25, abs(dFdx(v_delta_screen.x)));
	float sin_e = max(0.15, sin(elev_rad));
	float cos_e = cos(elev_rad);
	vec2 d_scr_loc = v_delta_screen * v_inv_scale;

	vec4 t0 = vec4(0.0);
	vec4 t1 = vec4(0.0);
	int h12 = 0;
	vec2 s_src_hit = d_scr_loc;
	ivec2 win_pk = ivec2(floor(v_cell_center_px + d_scr_loc));
	bool is_ihes = (v_tilt12 == 0 && v_flex_q > 0);
	vec2 ds_star = vec2(0.0);
	vec3 u_w_ihes = vec3(0.0);
	float zeta_ihes = 0.0;
	float H_ihes = 32.0;
	vec2 b_vr_ihes = vec2(0.0);

	if (v_tilt12 == 0 && !is_ihes) {
		t0 = texture(atlas_tex0, v_uv);
		t1 = texture(atlas_tex1, v_uv);
		h12 = ((int(round(t1.a * 255.0)) & 15) << 8) | int(round(t0.a * 255.0));
		win_pk = ivec2(floor(v_uv * 2048.0));
	} else if (is_ihes) {
		vec2 p0_f = v_uv * 2048.0 - 0.5;
		vec2 d2 = v_rvr_c0_z.xy;
		vec2 d3 = vec2(0.0, v_rvr_c0_z.z);
		H_ihes = v_rvr_c0_z.w;
		vec2 b_w = v_rvr_c1_px.xy;
		float u_z_tip = v_rvr_c1_px.z;
		b_vr_ihes = v_rvr_c2_py.xy;
		int N = clamp(int(ceil(length(d2) + 1.5 * abs(d3.y))), 1, 10);
		float du = 1.0 / float(N);
		float u_tol_lo = 0.45 * du;
		float u_tol_hi = du;
		bool prev_above = false;
		for (int si = 0; si < N; si++) {
			float u_hi = 1.0 - float(si) * du;
			float u_lo = max(0.0, 1.0 - float(si + 1) * du);
			float u_mid = 0.5 * (u_hi + u_lo);
			float z_mid = sqrt(u_mid);
			vec2 ds_cand = d2 * u_mid + d3 * (u_mid * z_mid);
			ivec2 pk = ivec2(floor(p0_f - ds_cand + vec2(0.5)));
			if (pk.x >= v_cell_px_bounds.x && pk.x <= v_cell_px_bounds.z && pk.y >= v_cell_px_bounds.y && pk.y <= v_cell_px_bounds.w) {
				vec4 k0 = texelFetch(atlas_tex0, pk, 0);
				vec4 k1 = texelFetch(atlas_tex1, pk, 0);
				int kh12 = ((int(round(k1.a * 255.0)) & 15) << 8) | int(round(k0.a * 255.0));
				if (kh12 > 0) {
					float kz = v_pivot_z.w + float(kh12 - 1) * HEIGHT_QUANT_STEP;
					float zeta_k = clamp((kz + floor(0.5 * H_ihes)) / H_ihes, 0.0, 1.0);
					float u_k = zeta_k * zeta_k;
					bool in_slab = (u_k >= u_lo - u_tol_lo && u_k <= u_hi + u_tol_hi);
					bool cliff_cross = prev_above && (u_k >= u_lo - u_tol_lo);
					if (in_slab || cliff_cross) {
						float u_ref = clamp(u_k, u_lo, u_hi);
						float z_ref = sqrt(u_ref);
						vec2 ds_ref = d2 * u_ref + d3 * (u_ref * z_ref);
						ivec2 pk_ref = ivec2(floor(p0_f - ds_ref + vec2(0.5)));
						if (pk_ref.x >= v_cell_px_bounds.x && pk_ref.x <= v_cell_px_bounds.z && pk_ref.y >= v_cell_px_bounds.y && pk_ref.y <= v_cell_px_bounds.w) {
							vec4 r0 = texelFetch(atlas_tex0, pk_ref, 0);
							vec4 r1 = texelFetch(atlas_tex1, pk_ref, 0);
							int rh12 = ((int(round(r1.a * 255.0)) & 15) << 8) | int(round(r0.a * 255.0));
							if (rh12 > 0) {
								float rz = v_pivot_z.w + float(rh12 - 1) * HEIGHT_QUANT_STEP;
								float zeta_r = clamp((rz + floor(0.5 * H_ihes)) / H_ihes, 0.0, 1.0);
								float r_u = zeta_r * zeta_r;
								t0 = r0; t1 = r1; h12 = rh12; win_pk = pk_ref;
								zeta_ihes = zeta_r;
								ds_star = d2 * r_u + d3 * (r_u * zeta_r);
								u_w_ihes = vec3(b_w * r_u, u_z_tip * (r_u * zeta_r));
								s_src_hit = d_scr_loc - ds_star;
								break;
							}
						}
						if (cliff_cross) {
							t0 = k0; t1 = k1; h12 = kh12; win_pk = pk;
							zeta_ihes = zeta_k;
							ds_star = d2 * u_k + d3 * (u_k * zeta_k);
							u_w_ihes = vec3(b_w * u_k, u_z_tip * (u_k * zeta_k));
							s_src_hit = d_scr_loc - ds_star;
							break;
						}
					}
					prev_above = (u_k < u_lo);
				} else {
					prev_above = false;
				}
			} else {
				prev_above = false;
			}
		}
	} else {
		mat2 M_aff_inv = mat2(v_minv.xy, v_minv.zw);
		vec2 s0 = M_aff_inv * d_scr_loc;
		vec2 v_par = vec2(v_rvr_c1_px.w, v_rvr_c2_py.w);
		float z_march = min(v_rvr_c0_z.w, 16.0);
		int n_steps = clamp(int(ceil(length(2.0 * z_march * v_par) * 3.0)), 8, 16);
		bool prev_above = false;
		for (int si = 0; si < n_steps; si++) {
			float z_hi = mix(z_march, -z_march, float(si) / float(n_steps));
			float z_lo = mix(z_march, -z_march, float(si + 1) / float(n_steps));
			float z_mid = 0.5 * (z_hi + z_lo);
			vec2 s_cand = s0 - z_mid * v_par;
			ivec2 pk = ivec2(floor(v_cell_center_px + s_cand));
			if (pk.x >= v_cell_px_bounds.x && pk.x <= v_cell_px_bounds.z && pk.y >= v_cell_px_bounds.y && pk.y <= v_cell_px_bounds.w) {
				vec4 k0 = texelFetch(atlas_tex0, pk, 0);
				vec4 k1 = texelFetch(atlas_tex1, pk, 0);
				int kh12 = ((int(round(k1.a * 255.0)) & 15) << 8) | int(round(k0.a * 255.0));
				if (kh12 > 0) {
					float kz = v_pivot_z.w + float(kh12 - 1) * HEIGHT_QUANT_STEP;
					bool in_slab = (kz >= z_lo - 0.5 && kz <= z_hi + 0.5);
					bool cliff_cross = prev_above && (kz >= z_lo - 0.5);
					bool wall_enter = (kz >= -6.0) && (z_mid >= -8.5) && (z_mid <= kz + 0.5) && (abs(z_mid - kz) <= 16.0);
					if (in_slab || cliff_cross || wall_enter) {
						vec2 s_ref = s0 - clamp(kz, z_lo, z_hi) * v_par;
						ivec2 pk_ref = ivec2(floor(v_cell_center_px + s_ref));
						if (pk_ref.x >= v_cell_px_bounds.x && pk_ref.x <= v_cell_px_bounds.z && pk_ref.y >= v_cell_px_bounds.y && pk_ref.y <= v_cell_px_bounds.w) {
							vec4 r0 = texelFetch(atlas_tex0, pk_ref, 0);
							vec4 r1 = texelFetch(atlas_tex1, pk_ref, 0);
							int rh12 = ((int(round(r1.a * 255.0)) & 15) << 8) | int(round(r0.a * 255.0));
							if (rh12 > 0) {
								t0 = r0; t1 = r1; h12 = rh12; s_src_hit = s_ref; win_pk = pk_ref;
								break;
							}
						}
						if (in_slab || cliff_cross || abs(z_mid - kz) <= 5.0) {
							t0 = k0; t1 = k1; h12 = kh12; s_src_hit = s_cand; win_pk = pk;
							break;
						}
					}
					prev_above = (kz < z_lo);
				} else {
					prev_above = false;
				}
			} else {
				prev_above = false;
			}
		}
	}

	int h_lo = int(round(t0.a * 255.0));
	int meta_a = int(round(t1.a * 255.0));
	int meta_b = int(round(t1.b * 255.0));

	// 18-bit exclusive layout: rel_yaw_384(0..8) | aux_mode(9) | aux_payload(10..15) | damage_q(16..17)
	int yaw384 = v_micro_code & 511;
	float rel_yaw = float(yaw384) * (6.28318530718 / 384.0);
	int aux_mode = (v_micro_code >> 9) & 1;
	int aux_pay = (v_micro_code >> 10) & 63;
	int damage_q = (v_micro_code >> 16) & 3;
	int tread_en = (aux_mode == 0) ? (aux_pay & 1) : 0;
	int tread_ph = (aux_mode == 0) ? ((aux_pay >> 1) & 3) : 0;
	int mid_z_bin = (aux_mode == 0) ? ((aux_pay >> 3) & 7) : 0;
	int rotor_b = (aux_mode == 1) ? (aux_pay & 15) : 0;
	float tread_mid_z = -10.0 + float(mid_z_bin) * 3.0;

	if (h12 == 0) {
		if (rotor_b <= 0) {
			discard;
		}
		// Quantized 1:1 art-pixel Bayer 4x4 circular rotor motion-blur disc on plane local_z == 0.0
		// Exact Bug #1 fix: ang = atan(disc_xy.y, disc_xy.x) - rel_yaw -> 0.000 deg drift at ALL cam_yaw & scale!
		float blur_u = float(rotor_b) / 15.0;
		vec2 disc_xy = vec2(d_scr_loc.x, -d_scr_loc.y / sin_e);
		float r_disc = length(disc_xy);
		float r_max = max(2.0, 0.5 * v_quad_size.x * v_inv_scale - 2.0);
		if (r_disc > r_max || r_disc < 1.5) {
			discard;
		}
		float ang = atan(disc_xy.y, disc_xy.x) - rel_yaw;
		float streak = 0.35 + 0.65 * abs(sin(2.0 * ang));
		float r_fade = 1.0 - smoothstep(r_max * 0.72, r_max, r_disc);
		float dens = blur_u * (0.18 + 0.34 * streak) * r_fade;
		// Part-local quantized Bayer 4x4 prevents rotor disc dither crawling during camera pan!
		float dither_disc = bayer4x4(ivec2(floor(disc_xy)));
		if (dither_disc >= dens) {
			discard;
		}
		float delta_d_disc = (-v_delta_screen.y * cos_e) / sin_e;
		float d_cam_disc = v_pivot_depth + delta_d_disc;
		float u_depth_disc = clamp((depth_range.y - d_cam_disc) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth_disc) : u_depth_disc;
		vec3 disc_rgb = mix(vec3(0.16, 0.19, 0.23), vec3(0.42, 0.46, 0.52), streak) * (ambient_color + sun_color * 0.65);
		ALBEDO = clamp(disc_rgb, 0.0, 1.0);
	} else {
		// Gate 3.1 & 3.2 + OPRT-8 + IHES: Exact scale-consistent depth recovery + Reversed-Z DEPTH
		float local_z = v_pivot_z.w + float(h12 - 1) * HEIGHT_QUANT_STEP;
		float local_z_w = (local_z + u_w_ihes.z) * v_scale;
		vec2 s_bent_w = is_ihes ? v_delta_screen : (s_src_hit * v_scale);
		vec3 q_src = vec3(s_bent_w.x, (local_z_w * cos_e - s_bent_w.y) / sin_e, local_z_w);
		mat3 R_vr = (v_tilt12 != 0) ? mat3(v_rvr_c0_z.xyz, v_rvr_c1_px.xyz, v_rvr_c2_py.xyz) : mat3(1.0);
		vec3 q_rot = (v_tilt12 != 0) ? (R_vr * q_src) : q_src;
		float delta_d_cam = q_rot.y * cos_e + q_rot.z * sin_e;
		float d_cam = v_pivot_depth + delta_d_cam;
		float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

		// Exact 3D world position in VoxelStack Z-up space (scale-consistent & OPRT-8 / IHES bent!)
		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		vec2 cam_horiz_f = vec2(s_cam, c_cam);
		vec3 hit_world = v_pivot_z.xyz
			+ q_rot.x * cam_right_vs
			+ vec3(q_rot.y * cam_horiz_f.x, q_rot.y * cam_horiz_f.y, q_rot.z);

		// Scale-invariant part-local 3D coordinates locked to unbent source (matches voxel_raymarch.gdshader!)
		vec2 d_scr_src = is_ihes ? (v_delta_screen - ds_star * v_scale) : (s_src_hit * v_scale);
		vec2 s_src_loc = d_scr_src * v_inv_scale;
		float dy_loc = (local_z * cos_e - s_src_loc.y) / sin_e;
		float c_r = cos(rel_yaw);
		float s_r = sin(rel_yaw);
		vec3 hit_loc_phys = vec3(
			c_r * s_src_loc.x + s_r * dy_loc,
			-s_r * s_src_loc.x + c_r * dy_loc,
			local_z
		);
		float dither_obj = bayer4x4(ivec2(floor(hit_loc_phys.xy + vec2(hit_loc_phys.z, 0.0))));

		vec2 ihes_k_xy = vec2(0.0);
		float ihes_ct = 1.0;
		float ihes_st = 0.0;
		bool has_ihes_rot = false;
		if (is_ihes && dot(b_vr_ihes, b_vr_ihes) > 1e-6) {
			vec2 slope_v = (2.0 * zeta_ihes / max(4.0, H_ihes)) * b_vr_ihes;
			float sl_len = length(slope_v);
			if (sl_len > 1e-4) {
				float theta_r = atan(sl_len);
				ihes_ct = cos(theta_r);
				ihes_st = sin(theta_r);
				ihes_k_xy = vec2(-slope_v.y, slope_v.x) / sl_len;
				has_ihes_rot = true;
			}
		}

		vec3 n0 = decode_octahedral(t1.rg);
		float team_w = float((meta_b >> 4) & 15) / 15.0;
		float em_w = float(meta_b & 15) / 15.0;
		int mat_id = (meta_a >> 4) & 15;
		vec4 mat_p = material_lut[clamp(mat_id, 0, 15)];

		// Unified Convex-Only GW-MBG on intact normals BEFORE apply_volumetric_damage()
		float zoom_fade = smoothstep(1.45, 1.05, texel_world);
		float w_conv = 0.0;
		bool is_conv[4] = bool[4](false, false, false, false);
		vec3 conv_n[4] = vec3[4](vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0));
		int conv_cnt = 0;
		if (mat_p.x <= 0.72 && em_w <= 0.5 && texel_world <= 1.45) {
			vec3 P0 = vec3(s_src_loc.x, dy_loc, local_z);
			const ivec2 offs[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
			bool n_ok[4] = bool[4](false, false, false, false);
			vec3 n_dP[4];
			vec3 n_nk[4];
			for (int k = 0; k < 4; k++) {
				ivec2 pk = win_pk + offs[k];
				vec4 k0 = texelFetch(atlas_tex0, pk, 0);
				vec4 k1 = texelFetch(atlas_tex1, pk, 0);
				int kh12 = ((int(round(k1.a * 255.0)) & 15) << 8) | int(round(k0.a * 255.0));
				if (kh12 <= 0) continue;
				float zk = v_pivot_z.w + float(kh12 - 1) * HEIGHT_QUANT_STEP;
				vec2 sk = s_src_loc + vec2(offs[k]);
				vec3 Pk = vec3(sk.x, (zk * cos_e - sk.y) / sin_e, zk);
				vec3 dPk = Pk - P0;
				vec3 nk = decode_octahedral(k1.rg);
				if (abs(dot(dPk, n0)) < 1.35 && dot(dPk, dPk) < 12.25 && dot(nk, n0) > -0.15) {
					n_ok[k] = true;
					n_dP[k] = dPk;
					n_nk[k] = nk;
					if (dot(nk - n0, normalize(dPk)) > 0.05) {
						is_conv[k] = true;
						vec3 nk_cns = vec3(v_cd_sd.x * nk.x - v_cd_sd.y * nk.y, v_cd_sd.y * nk.x + v_cd_sd.x * nk.y, nk.z);
						conv_n[k] = normalize(has_ihes_rot ? rodrigues_xy(nk_cns, ihes_k_xy, ihes_ct, ihes_st) : (R_vr * nk_cns));
						conv_cnt += 1;
					}
				}
			}
			if ((n_ok[0] || n_ok[1]) && (n_ok[2] || n_ok[3]) && conv_cnt > 0) {
				vec3 Pu = (n_ok[0] && n_ok[1]) ? (0.5 * (n_dP[0] - n_dP[1])) : (n_ok[0] ? n_dP[0] : -n_dP[1]);
				vec3 nu = (n_ok[0] && n_ok[1]) ? (0.5 * (n_nk[0] - n_nk[1])) : (n_ok[0] ? (n_nk[0] - n0) : (n0 - n_nk[1]));
				vec3 Pv = (n_ok[2] && n_ok[3]) ? (0.5 * (n_dP[2] - n_dP[3])) : (n_ok[2] ? n_dP[2] : -n_dP[3]);
				vec3 nv = (n_ok[2] && n_ok[3]) ? (0.5 * (n_nk[2] - n_nk[3])) : (n_ok[2] ? (n_nk[2] - n0) : (n0 - n_nk[3]));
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

		// Rotate intact normal by R_vr * R_z(d_yaw) (CNS-384 + OPRT-8) or Rodrigues (IHES) BEFORE damage!
		vec3 n_cns = vec3(v_cd_sd.x * n0.x - v_cd_sd.y * n0.y, v_cd_sd.y * n0.x + v_cd_sd.x * n0.y, n0.z);
		vec3 n_vr = normalize(has_ihes_rot ? rodrigues_xy(n_cns, ihes_k_xy, ihes_ct, ihes_st) : (R_vr * n_cns));

		vec3 rgb = t0.rgb;
		if (v_team_rgba.a > 0.5 && team_w > 0.02) {
			float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
			float shade = 0.22 + 1.28 * lum;
			float hi = (lum > 0.78) ? ((lum - 0.78) * 0.55) : 0.0;
			rgb = mix(rgb, clamp(v_team_rgba.rgb * shade + vec3(hi), 0.0, 1.0), team_w);
		}

		// Phase 5A: Closed-loop 4-phase pixel-locked tread lug motion on mat_id == 5 (matches Ray-March bit-for-bit!)
		if (tread_en != 0 && mat_id == tread_mat_id) {
			float dir_sign = (hit_loc_phys.z > tread_mid_z) ? 1.0 : -1.0; // Upper run +v, lower ground run -v
			int lug = int(floor(hit_loc_phys.y - dir_sign * float(tread_ph))) & 3;
			float lug_mul = (lug == 0) ? 0.84 : ((lug == 2) ? 1.14 : 1.0);
			rgb = clamp(rgb * lug_mul, 0.0, 1.0);
		}
		// Progressive 3D Volumetric Damage (0 LRU Atlas pollution, 0 discard, 0 DEPTH edit -> exact EntityID & Handback parity!)
		apply_volumetric_damage(hit_loc_phys, damage_q, rgb, n_vr, em_w);

		// Early Gameplay FX LUT (stealth_dither / holo scanline discard / Wet Lower-Z flag)
		vec4 fx0 = vec4(0.0);
		vec4 fx1 = vec4(0.0);
		int fx_flags = 0;
		if (has_entity_fx_tex && v_slot10 > 0) {
			fx0 = texelFetch(entity_fx_tex, ivec2(v_slot10, 0), 0);
			fx1 = texelFetch(entity_fx_tex, ivec2(v_slot10, 1), 0);
			if (fx0.g > 0.02 && dither_obj < fx0.g) {
				discard;
			}
			fx_flags = int(round(fx0.a * 255.0));
			if ((v_slot10 >= 1022 || (fx_flags & 1) != 0)) {
				int scan_bit = int(floor(hit_loc_phys.z * 1.5 + fx_time_sec * 5.0)) & 1;
				if (scan_bit == 0 && dither_obj < 0.62) {
					discard;
				}
			}
		}

		// Wet Lower-Z (only non-static units flooded by water_level_z, darkens albedo & boosts gloss)
		float wet_w = 0.0;
		if (((fx_flags & 2) != 0) && (water_level_z > -900.0) && (hit_world.z < water_level_z + 2.2)) {
			wet_w = smoothstep(water_level_z + 2.2, water_level_z - 0.3, hit_world.z);
			rgb *= mix(1.0, 0.56, wet_w);
		}
		float rough = mix(mat_p.x, min(mat_p.x, 0.18), wet_w);
		float spec_str = mix(mat_p.y, max(mat_p.y, 0.72), wet_w);
		float metallic = mat_p.z;
		float fres_str = mix(mat_p.w, max(mat_p.w, 0.42), wet_w);

		// Hoisted n_world_imp above shadow block for SHAC Receiver Normal-Offset + DDA Hero PointLights
		vec3 n_world_imp = vec3(c_cam * n_vr.x + s_cam * n_vr.y, -s_cam * n_vr.x + c_cam * n_vr.y, n_vr.z);
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		vec3 view_vr = normalize(vec3(0.0, cos_e, sin_e));
		vec3 half_v = normalize(sun_dir_vr + view_vr);
		float spec = pow(max(0.0, dot(n_vr, half_v)), mix(64.0, 6.0, rough)) * spec_str * step(0.01, ndotl);

		// SHAC + STAM (Unified RG16F Shadow Mask, Receiver Normal-Offset + tan(sun_el) bias + Foliage Transmittance)
		float shadow_mul = 1.0;
		float stam_t = 0.0;
		if (shadow_strength > 0.001) {
			float sin_sun = max(0.15, sun_dir_vr.z);
			float cos_sun = length(sun_dir_vr.xy);
			float tan_sun = sin_sun / max(0.15, cos_sun);
			float z_bias = clamp(0.85 + 0.55 * tan_sun, 1.05, 4.0);
			float tilt_drop = (v_tilt12 != 0) ? max(0.0, q_src.z - q_rot.z) : 0.0;
			vec3 p_shd = hit_world + vec3(n_world_imp.xy * 2.4 * (1.0 - abs(n_world_imp.z)) * smoothstep(0.0, 0.20, ndotl), 0.0);
			vec2 g_proj = p_shd.xy + p_shd.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				bool sh_has_sun = (sh.r >= 0.75);
				float sh_z_occ = sh.g;
				if (sh_has_sun && (hit_world.z + tilt_drop + z_bias < sh_z_occ)) {
					shadow_mul = 1.0 - shadow_strength * (1.0 - em_w);
				}
				if (mat_id == 8 && sh_has_sun && sh_z_occ > hit_world.z + 0.25) {
					float d_sun = (sh_z_occ - hit_world.z) / max(0.25, sin_sun);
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
			vec3 d_w = pl_pr.xyz - hit_world;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float dist = sqrt(dist2);
				vec3 d_vr = vec3(c_cam * d_w.x - s_cam * d_w.y, s_cam * d_w.x + c_cam * d_w.y, d_w.z);
				vec3 l_dir = d_vr / max(1e-4, dist);
				float l_dot_blk = max(0.0, dot(n_vr, l_dir));
				float l_dot = max(0.0, dot(n_pl, l_dir));
				float h_vis = 1.0;
				if (li < hsc && has_hero_blocker) {
					if (l_dot_blk <= 0.01) {
						h_vis = 0.0;
					} else if (hero_dda_used < 4) {
						h_vis = trace_hero_point_shadow(hit_world, n_world_imp, pl_pr.xyz);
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

		// #1 Metallic/Fresnel (soft diffuse, separated dielectric/metallic spec, 2-band horizon reflection, quantized Fresnel)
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

		vec3 lit = rgb * (ambient_color + sun_color * (0.38 + 0.82 * ndotl_q) * shadow_mul + pt_light) * diff_mul
			+ spec_col * ((spec_q * 0.45 + delta_spec_bevel) * shadow_mul) + pt_spec + metal_refl + stam_glow;
		// Linear Oklab Hue-Shifted Ramp (PointLights-aware l_eff, strictly BEFORE em_w & debug_tint_mode!)
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp(ndotl_q * shadow_mul + pt_lum * 0.85, 0.0, 1.0);
		lit = apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength);
		vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
		if (has_entity_fx_tex && v_slot10 > 0) {
			int fx_b = int(round(fx0.b * 255.0));
			int fx_mode = fx_b & 15;
			float fx_int = float((fx_b >> 4) & 15) / 15.0;
			if (v_slot10 >= 1022 || (fx_flags & 1) != 0) {
				float rim_l = 0.45 + 0.55 * clamp(1.0 - abs(n_vr.z), 0.0, 1.0);
				final_rgb = clamp(fx1.rgb * (0.65 + 0.50 * rim_l), 0.0, 1.0);
			} else if (fx_mode > 0 && fx_int > 0.01) {
				float pat_w = fx_int * 0.52;
				if (fx_mode == 5) {
					float gl_s = step(0.5, fract(hit_loc_phys.z * 0.35 + fx_time_sec * 7.0));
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
		// Post-FX HDR Emissives strictly AFTER status_tint/hit_flash clamps (skipping blueprints & cloaked units!)
		bool is_bp_or_holo = (v_slot10 >= 1022) || (has_entity_fx_tex && v_slot10 > 0 && (fx_flags & 1) != 0);
		bool is_cloaked = has_entity_fx_tex && v_slot10 > 0 && (fx0.g > 0.02);
		if (!is_bp_or_holo && !is_cloaked && em_w > 0.01 && hdr_emissive_gain > 0.001) {
			float pk = max(0.25, max(rgb.r, max(rgb.g, rgb.b)));
			vec3 em_hdr = (rgb / pk) * (em_w * hdr_emissive_gain);
			final_rgb += em_hdr;
		}
		if (debug_tint_mode > 0) {
			final_rgb = mix(final_rgb, vec3(0.95, 0.65, 0.18), 0.28); // Amber = Baked Impostor
		}
		ALBEDO = final_rgb;
	}
}
