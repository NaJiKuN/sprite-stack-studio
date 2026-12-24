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

varying vec2 v_uv;
varying vec2 v_delta_screen;
varying vec4 v_pivot_z;
varying float v_pivot_depth;
varying vec4 v_team_rgba; // rgb = team color, a = use_team (0..1)
varying vec2 v_quad_size;
varying flat float v_scale;
varying flat float v_inv_scale;
varying flat int v_micro_code; // 18-bit packed from orthogonal MODEL_MATRIX[2] length (0 NaN, ~7x float32 margin!)
varying flat int v_slot10;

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

void vertex() {
	// 20-float packed MultiMesh layout:
	// - MODEL_MATRIX[2] = cam_fwd_gd * (1.0 + float(micro_code_16bit)) [100% orthogonal, det > 0, 0 NaN!]
	// - INSTANCE_CUSTOM = (uv_min_x, uv_min_y, ±uv_w (sign encodes use_team!), uv_h)
	// - COLOR           = (team_r, team_g, team_b, entity_id_norm)
	float use_team_f = (INSTANCE_CUSTOM.z >= 0.0) ? 1.0 : 0.0;
	// QuadMesh UV.y=0 is top (+0.5) while Compute baker row 0 is bottom (-0.5) -> flip V
	vec2 cell_uv = vec2(UV.x, 1.0 - UV.y);
	v_uv = INSTANCE_CUSTOM.xy + cell_uv * vec2(abs(INSTANCE_CUSTOM.z), INSTANCE_CUSTOM.w);
	float q_w = length(MODEL_MATRIX[0].xyz);
	float q_h = length(MODEL_MATRIX[1].xyz);
	v_quad_size = vec2(q_w, q_h);
	// Recover exact entity scale (1.0 at steady, 0.72 during 9/9 shrink, or custom scale != 1.0) at 0 extra bits!
	float cell_w_px = max(1e-4, abs(INSTANCE_CUSTOM.z) * 2048.0);
	v_scale = max(1e-4, q_w / cell_w_px);
	v_inv_scale = 1.0 / v_scale;
	v_micro_code = max(0, int(round(length(MODEL_MATRIX[2].xyz))) - 1);
	v_delta_screen = vec2(VERTEX.x * q_w, VERTEX.y * q_h);
	v_team_rgba = vec4(COLOR.rgb, use_team_f);
	v_slot10 = clamp(int(round(COLOR.a)), 0, 2047) & 1023;
	vec3 g_origin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 vs_origin = vec3(g_origin.x, g_origin.z, g_origin.y);
	v_pivot_z = vec4(vs_origin, Z_LOCAL_BIAS);
	v_pivot_depth = dot(vs_origin - cam_center_vs, cam_to_cam_vs);
}

void fragment() {
	vec4 t0 = texture(atlas_tex0, v_uv);
	vec4 t1 = texture(atlas_tex1, v_uv);

	int h_lo = int(round(t0.a * 255.0));
	int meta_a = int(round(t1.a * 255.0));
	int meta_b = int(round(t1.b * 255.0));
	int h12 = ((meta_a & 15) << 8) | h_lo;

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

	float sin_e = max(0.15, sin(elev_rad));
	float cos_e = cos(elev_rad);
	float dither_px = bayer4x4(ivec2(FRAGCOORD.xy));
	vec2 d_scr_loc = v_delta_screen * v_inv_scale;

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
		// Gate 3.1 & 3.2: Exact scale-consistent depth recovery (`local_z_w = local_z * v_scale`) + Reversed-Z DEPTH
		float local_z = v_pivot_z.w + float(h12 - 1) * HEIGHT_QUANT_STEP;
		float local_z_w = local_z * v_scale;
		float delta_y_cam = (local_z_w * cos_e - v_delta_screen.y) / sin_e;
		float delta_d_cam = (local_z_w - v_delta_screen.y * cos_e) / sin_e;
		float d_cam = v_pivot_depth + delta_d_cam;
		float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

		// Exact 3D world position in VoxelStack Z-up space (scale-consistent during 9/9 Melt & scale != 1.0!)
		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		vec2 cam_horiz_f = vec2(s_cam, c_cam);
		vec3 hit_world = v_pivot_z.xyz
			+ v_delta_screen.x * cam_right_vs
			+ vec3(delta_y_cam * cam_horiz_f.x, delta_y_cam * cam_horiz_f.y, local_z_w);

		// Scale-invariant part-local 3D coordinates (matches voxel_raymarch.gdshader `hit_loc_phys` identically!)
		float dy_loc = (local_z * cos_e - d_scr_loc.y) / sin_e;
		float c_r = cos(rel_yaw);
		float s_r = sin(rel_yaw);
		vec3 hit_loc_phys = vec3(
			c_r * d_scr_loc.x + s_r * dy_loc,
			-s_r * d_scr_loc.x + c_r * dy_loc,
			local_z
		);

		vec3 n_vr = decode_octahedral(t1.rg);
		float team_w = float((meta_b >> 4) & 15) / 15.0;
		float em_w = float(meta_b & 15) / 15.0;
		int mat_id = (meta_a >> 4) & 15;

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

		vec4 mat_p = material_lut[clamp(mat_id, 0, 15)];
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		vec3 view_vr = normalize(vec3(0.0, cos_e, sin_e));
		vec3 half_v = normalize(sun_dir_vr + view_vr);
		float spec = pow(max(0.0, dot(n_vr, half_v)), mix(64.0, 6.0, mat_p.x)) * mat_p.y * step(0.01, ndotl);

		// Gate 3.3: Unified RG16F Shadow Mask (+Z_w * k_throw coplanarity, zero 8-bit quantization, G=0 for ground!)
		float shadow_mul = 1.0;
		if (shadow_strength > 0.001 && hit_world.z > 0.25) {
			vec2 g_proj = hit_world.xy + hit_world.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				if (sh.r >= 0.75 && sh.g > 0.5 && hit_world.z < sh.g - 1.25) {
					shadow_mul = 1.0 - shadow_strength * (1.0 - em_w);
				}
			}
		}

		// AO-Safe Unified Lightfield: object-space Bayer 4x4 eliminates dither boiling during camera pan!
		float dither_obj = bayer4x4(ivec2(floor(hit_loc_phys.xy + vec2(hit_loc_phys.z, 0.0))));

		// v1.4.2 Gameplay FX LUT (hit_flash / stealth_dither / status_tint / blueprint hologram)
		vec4 fx0 = vec4(0.0);
		vec4 fx1 = vec4(0.0);
		if (has_entity_fx_tex && v_slot10 > 0) {
			fx0 = texelFetch(entity_fx_tex, ivec2(v_slot10, 0), 0);
			fx1 = texelFetch(entity_fx_tex, ivec2(v_slot10, 1), 0);
			if (fx0.g > 0.02 && dither_obj < fx0.g) {
				discard;
			}
			int fx_flags = int(round(fx0.a * 255.0));
			if ((v_slot10 >= 1022 || (fx_flags & 1) != 0)) {
				int scan_bit = int(floor(hit_loc_phys.z * 1.5 + fx_time_sec * 5.0)) & 1;
				if (scan_bit == 0 && dither_obj < 0.62) {
					discard;
				}
			}
		}
		float ndotl_q = quantize_light_scalar(ndotl, shading_bands, dither_obj);
		float spec_q = (shading_bands > 1) ? quantize_light_scalar(spec, max(2, shading_bands - 1), dither_obj) : spec;

		// Dynamic Battle Point Lights (<=32) + 2D Amanatides-Woo DDA Hero PointLights (<=8 scene, <=4/px!)
		vec3 n_world_imp = vec3(c_cam * n_vr.x + s_cam * n_vr.y, -s_cam * n_vr.x + c_cam * n_vr.y, n_vr.z);
		vec3 pt_light = vec3(0.0);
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
				float l_dot = max(0.0, dot(n_vr, d_vr / max(1e-4, dist)));
				float h_vis = 1.0;
				if (li < hsc && has_hero_blocker) {
					if (l_dot <= 0.01) {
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
				}
			}
		}

		vec3 lit = rgb * (ambient_color + (sun_color * (0.38 + 0.82 * ndotl_q) + vec3(spec_q * 0.45)) * shadow_mul + pt_light);
		// Linear Oklab Hue-Shifted Ramp (PointLights-aware l_eff, strictly BEFORE em_w & debug_tint_mode!)
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp(ndotl_q * shadow_mul + pt_lum * 0.85, 0.0, 1.0);
		lit = apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength);
		vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
		if (has_entity_fx_tex && v_slot10 > 0) {
			int fx_b = int(round(fx0.b * 255.0));
			int fx_mode = fx_b & 15;
			float fx_int = float((fx_b >> 4) & 15) / 15.0;
			int fx_flags = int(round(fx0.a * 255.0));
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
		if (debug_tint_mode > 0) {
			final_rgb = mix(final_rgb, vec3(0.95, 0.65, 0.18), 0.28); // Amber = Baked Impostor
		}
		ALBEDO = final_rgb;
	}
}
