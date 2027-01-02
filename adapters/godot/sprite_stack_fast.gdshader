shader_type canvas_item;
render_mode blend_disabled;

// VoxelStack Studio v1.5.4 — Path A Turbo Single-Quad Raymarched Sprite-Stack Shader
// Supports packed RGBA32F slice_lut_tex (12-bit coords), safe Z-Run Skip,
// top-down early-out, 1-Tap/2-Tap Self-Shadow (before shading_bands & Oklab ΔL=0),
// dedicated shadow_only_pass, MultiMesh swarm team color, and 5-bit batch ID alpha.

uniform sampler2D color_tex : filter_nearest;
uniform sampler2D normal_tex : filter_nearest;
uniform sampler2D emissive_tex : filter_nearest;
uniform sampler2D team_tex : filter_nearest;
uniform sampler2D slice_lut_tex : filter_nearest;

uniform bool use_normal_sun = true;
uniform bool flip_normal_y = false;
uniform vec3 sun_dir = vec3(0.4056, 0.4056, 0.8192);
uniform float self_shadow_strength = 0.0;

uniform bool use_team_color = false;
uniform vec3 team_rgb = vec3(0.18, 0.77, 0.84);

uniform bool use_emissive = true;
uniform float emissive_boost = 0.34;

uniform bool palette_lock_enabled = false;
uniform int palette_count = 0;
uniform vec3 palette_rgb[64];
uniform vec3 palette_oklab[64];

uniform int shading_bands = 0;
uniform float hue_shift_strength = 0.0;

// Part & stack geometry uniforms
uniform vec2 pivot_xy = vec2(32.0, 32.0);
uniform vec2 slice_size = vec2(64.0, 64.0);
uniform vec2 part_world_xy = vec2(0.0);
uniform vec2 part_rx_ry = vec2(0.0);
uniform float part_angle = 0.0;
uniform float part_world_yaw = 0.0;
uniform float view_yaw = 0.0;
uniform float sr_eff = 1.0;
uniform float squash_y = 0.70710678;
uniform float native_eff_step = 0.70710678;
uniform float z_phys_step = 1.0;
uniform int min_z = 0;
uniform int draw_max_z = 1;
uniform int dyn_max_z = 1;
uniform int eff_z_offset = 0;
uniform int frame_idx = 0;
uniform int slices_per_frame = 1;
uniform int lut_count = 1;
uniform int z_stride = 1;

// Kinetic wave / shear / ripple uniforms
uniform vec2 slice_shear_xy = vec2(0.0);
uniform float wave_amp = 0.0;
uniform float wave_time = 0.0;
uniform float wave_freq = 2.5;
uniform vec2 ripple_dir = vec2(1.0, 0.0);
uniform float ripple_amp = 0.0;
uniform float ripple_freq = 18.0;
uniform float ripple_elapsed = 0.0;
uniform float ripple_duration = 0.32;

// Pass & batching mode uniforms
uniform bool shadow_only_pass = false;
uniform vec2 shadow_k = vec2(0.0);
uniform vec3 shadow_rgb = vec3(0.0);
uniform bool is_multimesh_swarm = false;
uniform bool encode_batch_id_alpha = false;
uniform int unit_id_5b = 0;

// v1.5.5 Path A+ uniforms (all opt-in / neutral defaults)
uniform float ghost_opacity = 1.0;
uniform float terrain_occlude_z_vox = 0.0;
uniform float terrain_occlusion_alpha = 0.28;
uniform bool pusher_cutout_enabled = false;
uniform vec2 pusher_local_xy = vec2(0.0);
uniform vec2 pusher_body_half_xy = vec2(11.0, 20.0);
uniform float pusher_body_up = 15.0;
uniform float emissive_blink_period = 0.0;
uniform float emissive_blink_duty = 0.5;
uniform float emissive_blink_phase = 0.0;
uniform float emissive_blink_time = 0.0;
uniform bool palette_row_enabled = false;
uniform sampler2D palette_rows_tex : filter_nearest;
uniform int palette_row_index = 0;
uniform int palette_row_count = 0;
uniform int palette_row_cols = 0;

// v1.6.0 U1: Unified Dynamic Point Lights & world-space coordinates
uniform vec3 unit_world_pos = vec3(0.0);
uniform float unit_world_scale = 1.0;
uniform int u_point_light_count = 0; // 0..16
uniform vec4 u_point_light_pos_rad[16]; // xyz = world_pos_vox, w = radius_vox
uniform vec4 u_point_light_col_int[16]; // rgb = sRGB color, a = intensity

// v1.7.0 C2: Unified Searchlights & Chroma-Preserving VPL Stepped Lighting
uniform int u_searchlight_count = 0; // 0..4
uniform vec4 u_searchlight_origin_cone[4];   // xyz = world_origin_vox, w = cone_half_rad
uniform vec4 u_searchlight_target_range[4];  // xy = live_target_xy, z = range_vox, w = mode_flags
uniform vec4 u_searchlight_col_int[4];       // rgb = sRGB color, a = intensity
uniform int vpl_light_steps = 0;             // 0 = disabled default, 2..32

// v1.6.0 U2: Per-pixel terrain binding, cliff occlusion/X-Ray, and conforming terrain shadows
uniform bool terrain_binding_enabled = false;
uniform sampler2D terrain_heights_wet_tex : filter_nearest, repeat_disable;
uniform sampler2D terrain_fow_tex : filter_nearest, repeat_disable;
uniform bool terrain_fow_enabled = false;
uniform bool fow_visible_in_explored = false;
uniform vec2 terrain_map_min_xy = vec2(-512.0, -512.0);
uniform vec2 terrain_map_size_xy = vec2(1024.0, 1024.0);
uniform vec2 terrain_grid_dims = vec2(129.0, 129.0);
uniform float terrain_cell_size_vox = 8.0;
uniform float terrain_z_min_vox = -32.0;
uniform float terrain_z_max_vox = 64.0;
uniform float terrain_voxel_step_z = 1.5;
uniform float terrain_water_level_z = 0.0;
uniform float terrain_cam_yaw_rad = 0.0;
uniform vec3 terrain_xray_color = vec3(0.35, 0.78, 1.0);
uniform bool terrain_xray_enabled = true;
uniform bool terrain_conforming_shadows = true;
uniform bool encode_xray_alpha_tag = false;

// v1.6.2 M1: Opt-in closed-form inverse analytical slice deformation (neutral defaults)
uniform vec2 deform_shear_xy = vec2(0.0);
uniform float deform_twist_z = 0.0;
uniform float deform_squash_z = 1.0;
uniform vec2 deform_wave_amp_xy = vec2(0.0);
uniform float deform_wave_freq = 1.0;
uniform float deform_wave_phase = 0.0;
uniform float deform_wave_anchor_z = 0.0;

// v1.6.6 M2: Opt-in per-part gyro stabilization & standalone altitude lift (neutral defaults)
uniform float part_deform_scale = 1.0;
uniform vec2 part_deform_base_offset_xy = vec2(0.0);
uniform float altitude_vox = 0.0;
uniform float clip_z_offset = 0.0;

// v1.6.2 M1: Opt-in 2D surface aesthetics (default false -> 0 px diff)
uniform bool curved_soft_ink = false;
uniform float curved_soft_ink_strength = 0.55;
uniform bool form_preserving_emissive = false;

// v1.6.7 X2: Opt-in zero-VRAM silhouette hit-flash (main foreground pass only)
uniform float hit_flash_amount = 0.0;
uniform vec3 hit_flash_rgb = vec3(1.0, 0.97, 0.90);

// v1.6.4 W2: Opt-in inverted mirror_z water reflection pass (neutral defaults)
uniform bool water_reflection_pass = false;
uniform float water_level_z_local = 0.0;
uniform float water_reflection_ripple_px = 1.8;
uniform float water_time_sec = 0.0;
uniform float water_hull_occlude_strength = 0.40;
uniform vec3 water_reflection_tint = vec3(0.20, 0.52, 0.62);

// v1.6.5 F2: Zero-VRAM unified air force field & GPU flexible MultiMesh swarms
uniform float u_air_time_sec = 0.0;
uniform vec2 u_wind_vec_xy = vec2(0.0);
uniform float u_wind_gust_strength = 0.35;
uniform float u_wind_gust_freq = 0.65;
uniform int u_rotor_count = 0;
uniform vec4 u_rotor_pos_alt_str[4];
uniform vec4 u_rotor_rad_ge_ph[4];
uniform int u_blast_count = 0;
uniform vec4 u_blast_pos_age_pow[8];
uniform vec4 u_blast_spd_wid_dec[8];
uniform float swarm_flex_gain = 1.0;
uniform float swarm_flex_max_px = 10.0;

varying vec2 v_local_px;
varying vec4 v_modulate;
varying vec4 v_inst_world;
varying flat vec2 v_swarm_bend_xy;
varying flat float v_swarm_squash_z;

const float TWO_PI = 6.28318530718;

float srgb_to_linear_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.04045) ? (cc / 12.92) : pow((cc + 0.055) / 1.055, 2.4);
}

float linear_to_srgb_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.0031308) ? (cc * 12.92) : (1.055 * pow(cc, 1.0 / 2.4) - 0.055);
}

vec3 rgb_to_oklab(vec3 srgb) {
	float r = srgb_to_linear_c(srgb.r);
	float g = srgb_to_linear_c(srgb.g);
	float b = srgb_to_linear_c(srgb.b);

	float l_lin = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
	float m_lin = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
	float s_lin = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

	float l = pow(max(l_lin, 0.0), 1.0 / 3.0);
	float m = pow(max(m_lin, 0.0), 1.0 / 3.0);
	float s = pow(max(s_lin, 0.0), 1.0 / 3.0);

	return vec3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	);
}

vec3 oklab_to_srgb(vec3 ok) {
	float l_ = ok.x + 0.3963377774 * ok.y + 0.2158037573 * ok.z;
	float m_ = ok.x - 0.1055613458 * ok.y - 0.0638541728 * ok.z;
	float s_ = ok.x - 0.0894841775 * ok.y - 1.2914855480 * ok.z;
	float l = l_ * l_ * l_;
	float m = m_ * m_ * m_;
	float s = s_ * s_ * s_;
	vec3 lin = max(vec3(0.0), vec3(
		+4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
	));
	return clamp(vec3(linear_to_srgb_c(lin.r), linear_to_srgb_c(lin.g), linear_to_srgb_c(lin.b)), 0.0, 1.0);
}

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

vec3 eval_unified_point_lights(vec3 world_pos, vec3 n_world, int bands, float dither) {
	int cnt = clamp(u_point_light_count, 0, 16);
	if (cnt <= 0) {
		return vec3(0.0);
	}
	vec3 acc = vec3(0.0);
	for (int i = 0; i < 16; i++) {
		if (i >= cnt) {
			break;
		}
		vec4 pr = u_point_light_pos_rad[i];
		vec4 ci = u_point_light_col_int[i];
		float rad = max(1.0, pr.w);
		vec3 to_l = pr.xyz - world_pos;
		float dist = length(to_l);
		if (dist >= rad || ci.a <= 0.001) {
			continue;
		}
		vec3 l_dir = (dist > 1e-4) ? (to_l / dist) : vec3(0.0, 0.0, 1.0);
		float t = 1.0 - (dist / rad);
		float ndl = max(0.18, dot(n_world, l_dir));
		float att_norm = t * t * ndl;
		if (bands > 1) {
			att_norm = floor(clamp(att_norm, 0.0, 1.0) * float(bands) + dither) / float(bands);
		}
		acc += ci.rgb * (att_norm * ci.a);
	}
	return acc;
}

vec3 eval_searchlights(vec3 world_pos, vec3 n_world) {
	int cnt = clamp(u_searchlight_count, 0, 4);
	if (cnt <= 0) {
		return vec3(0.0);
	}
	vec3 acc = vec3(0.0);
	for (int i = 0; i < 4; i++) {
		if (i >= cnt) {
			break;
		}
		vec4 oc = u_searchlight_origin_cone[i];
		vec4 tr = u_searchlight_target_range[i];
		vec4 ci = u_searchlight_col_int[i];
		if (ci.a <= 0.001) {
			continue;
		}
		float range_vox = max(1.0, tr.z);
		vec2 to_target = tr.xy - oc.xy;
		float t_len = length(to_target);
		if (t_len <= 1e-4) {
			continue;
		}
		vec2 dir_2d = to_target / t_len;
		vec2 d_xy = world_pos.xy - oc.xy;
		float dist_xy = length(d_xy);
		if (dist_xy > range_vox) {
			continue;
		}
		float cone_rad = clamp(oc.w, 0.02, 1.35);
		float cos_outer = cos(cone_rad);
		float cos_inner = cos(cone_rad * 0.72);
		float cone_w = 1.0;
		if (dist_xy > 1e-4) {
			vec2 p_dir = d_xy / dist_xy;
			float dp = dot(p_dir, dir_2d);
			cone_w = smoothstep(cos_outer, max(cos_outer + 1e-4, cos_inner), dp);
		}
		if (cone_w <= 0.001) {
			continue;
		}
		float dist_att = 1.0 - (dist_xy / range_vox);
		float beam_w = cone_w * (0.28 + 0.72 * dist_att * dist_att);
		float pool_dist = min(t_len, range_vox);
		vec2 pool_center = oc.xy + dir_2d * pool_dist;
		float pool_r = max(4.0, pool_dist * tan(cone_rad));
		float pool_d = length(world_pos.xy - pool_center) / pool_r;
		float pool_w = exp(-(pool_d * pool_d) * 1.65) * 0.65;
		vec3 to_l = oc.xyz - world_pos;
		float l_len = length(to_l);
		vec3 l_dir = (l_len > 1e-4) ? (to_l / l_len) : vec3(0.0, 0.0, 1.0);
		float ndl = max(0.18, dot(n_world, l_dir));
		acc += ci.rgb * (ci.a * (beam_w + pool_w) * ndl);
	}
	return acc;
}

ivec2 unpack_12b(float v) {
	int packed = int(floor(v + 0.5));
	return ivec2(packed & 4095, (packed >> 12) & 4095);
}

vec2 compute_kinetic_off(int z) {
	vec2 off = vec2(0.0);
	float dz_span = max(1.0, float(dyn_max_z - min_z));
	if (dot(slice_shear_xy, slice_shear_xy) > 1e-8) {
		float z_shear = max(0.0, float(z)) / max(1.0, float(dyn_max_z));
		off += slice_shear_xy * z_shear;
	}
	if (wave_amp > 0.001) {
		float z_norm = clamp(float(z - min_z) / dz_span, 0.0, 1.0);
		float ph = wave_time * wave_freq * TWO_PI - z_norm * 2.4;
		off += vec2(sin(ph) * wave_amp * z_norm, cos(ph * 0.7) * wave_amp * 0.35 * z_norm);
	}
	if (ripple_amp > 0.001) {
		float u_r = clamp(ripple_elapsed / max(0.01, ripple_duration), 0.0, 1.0);
		float env_r = (1.0 - u_r) * (1.0 - u_r);
		float z_norm_r = clamp(float(z - min_z) / dz_span, 0.0, 1.0);
		float trv = sin((ripple_elapsed * ripple_freq) - z_norm_r * TWO_PI);
		off += ripple_dir * (ripple_amp * env_r * trv);
	}
	return off;
}

// v1.6.5 F1/F2: Unified zero-VRAM air force field (CPU parity: VoxelTerrainCanvas2D.sample_air_force_xy)
vec2 eval_air_force_xy(vec2 wxy, float t_air, float phase_seed) {
	const float TAU_F = 6.28318530718;
	float ph = wxy.x * 0.045 + wxy.y * 0.031 + phase_seed * TAU_F;
	float gust = 1.0 + u_wind_gust_strength * (
		0.65 * sin(t_air * u_wind_gust_freq * TAU_F - ph)
		+ 0.35 * sin(t_air * u_wind_gust_freq * 11.7 + ph * 1.37)
	);
	vec2 force = u_wind_vec_xy * max(0.0, gust);

	int rcnt = clamp(u_rotor_count, 0, 4);
	for (int i = 0; i < 4; i++) {
		if (i >= rcnt) {
			break;
		}
		vec4 p = u_rotor_pos_alt_str[i];
		vec4 rg = u_rotor_rad_ge_ph[i];
		float strength = max(0.0, p.w);
		if (strength <= 0.0) {
			continue;
		}
		float alt = max(0.0, p.z);
		float ge_h = max(0.5, rg.y);
		float ratio = alt / ge_h;
		float ge = 1.0 / (1.0 + ratio * ratio);
		float safe_r = max(1.0, rg.x);
		vec2 d = wxy - p.xy;
		float dist = length(d);
		float gauss = exp(-(dist * dist) / (safe_r * safe_r));
		float center_damp = smoothstep(0.0, 2.0, dist);
		vec2 rad_dir = (dist > 1e-4) ? (d / dist) : vec2(0.0);
		float f_amp = clamp(rg.w, 0.0, 1.0);
		float flutter = (f_amp > 1e-4) ? (1.0 + f_amp * sin(t_air * 34.0 + dist * 0.65 + phase_seed * 12.5663706 + rg.z)) : 1.0;
		force += rad_dir * (strength * ge * gauss * center_damp * flutter);
	}

	int bcnt = clamp(u_blast_count, 0, 8);
	for (int i = 0; i < 8; i++) {
		if (i >= bcnt) {
			break;
		}
		vec4 bp = u_blast_pos_age_pow[i];
		vec4 bs = u_blast_spd_wid_dec[i];
		float power = max(0.0, bp.w);
		if (power <= 0.0) {
			continue;
		}
		float age = max(0.0, bp.z);
		vec2 d = wxy - bp.xy;
		float dist = length(d);
		float ring_r = age * max(1.0, bs.x);
		float dr = (dist - ring_r) / max(1.0, bs.y);
		float env = exp(-(dr * dr)) * exp(-age * max(0.0, bs.z));
		float center_damp = smoothstep(0.0, 1.5, dist);
		vec2 rad_dir = (dist > 1e-4) ? (d / dist) : vec2(0.0);
		force += rad_dir * (power * env * center_damp);
	}

	return force;
}

vec2 undeform_unit_xy(vec2 unit_xy, float u, vec2 shear_xy) {
	float aw = max(0.0, u - deform_wave_anchor_z) / max(1e-4, 1.0 - deform_wave_anchor_z);
	vec2 wave_off = deform_wave_amp_xy * (aw * sin(TWO_PI * (deform_wave_freq * u - deform_wave_phase)));
	vec2 q = unit_xy - part_deform_base_offset_xy - shear_xy * u - wave_off;
	float th = -deform_twist_z * u;
	float ct = cos(th);
	float st = sin(th);
	return vec2(ct * q.x - st * q.y, st * q.x + ct * q.y);
}

// Compute forward ray-AABB entry distance in Z steps for constant-direction step d_local.
// Returns negative value if ray will never enter box.
float ray_aabb_enter_steps(vec2 p, vec2 d, vec2 bmin, vec2 bmax) {
	float t_enter = -1e9;
	float t_exit = 1e9;
	if (abs(d.x) < 1e-6) {
		if (p.x < bmin.x || p.x > bmax.x) {
			return -1.0;
		}
	} else {
		float tx1 = (bmin.x - p.x) / d.x;
		float tx2 = (bmax.x - p.x) / d.x;
		t_enter = max(t_enter, min(tx1, tx2));
		t_exit = min(t_exit, max(tx1, tx2));
	}
	if (abs(d.y) < 1e-6) {
		if (p.y < bmin.y || p.y > bmax.y) {
			return -1.0;
		}
	} else {
		float ty1 = (bmin.y - p.y) / d.y;
		float ty2 = (bmax.y - p.y) / d.y;
		t_enter = max(t_enter, min(ty1, ty2));
		t_exit = min(t_exit, max(ty1, ty2));
	}
	if (t_enter > t_exit || t_exit < 0.0) {
		return -1.0;
	}
	return max(0.0, t_enter);
}

bool sample_slice_hit_alpha(int local_z, ivec2 ip) {
	if (local_z < 0 || local_z >= slices_per_frame) {
		return false;
	}
	if (ip.x < 0 || ip.y < 0 || ip.x >= int(slice_size.x) || ip.y >= int(slice_size.y)) {
		return false;
	}
	int aidx = clamp(frame_idx * slices_per_frame + local_z, 0, max(0, lut_count - 1));
	vec4 lut = texelFetch(slice_lut_tex, ivec2(aidx, 0), 0);
	ivec2 src_xy = unpack_12b(lut.r);
	ivec2 tr_xy = unpack_12b(lut.g);
	ivec2 tr_wh = unpack_12b(lut.b);
	if (tr_wh.x <= 0 || tr_wh.y <= 0) {
		return false;
	}
	if (ip.x < tr_xy.x || ip.y < tr_xy.y || ip.x >= tr_xy.x + tr_wh.x || ip.y >= tr_xy.y + tr_wh.y) {
		return false;
	}
	return texelFetch(color_tex, src_xy + ip, 0).a >= 0.5;
}

// Exact 4-tap bilinear height + nearest wet_mask matching voxel_terrain_canvas2d.gdshader
vec2 sample_terrain_hw(vec2 w) {
	vec2 uv = (w - terrain_map_min_xy) / max(vec2(1.0), terrain_map_size_xy);
	if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
		return vec2(-1e5, 0.0);
	}
	vec2 gmax = max(vec2(1.0), terrain_grid_dims - vec2(1.0));
	ivec2 imax = ivec2(int(gmax.x + 0.5), int(gmax.y + 0.5));
	vec2 gf = uv * gmax;
	ivec2 i0 = clamp(ivec2(floor(gf)), ivec2(0), imax);
	ivec2 i1 = clamp(i0 + ivec2(1, 1), ivec2(0), imax);
	vec2 fr = clamp(gf - vec2(i0), vec2(0.0), vec2(1.0));

	float h00 = texelFetch(terrain_heights_wet_tex, ivec2(i0.x, i0.y), 0).r;
	float h10 = texelFetch(terrain_heights_wet_tex, ivec2(i1.x, i0.y), 0).r;
	float h01 = texelFetch(terrain_heights_wet_tex, ivec2(i0.x, i1.y), 0).r;
	float h11 = texelFetch(terrain_heights_wet_tex, ivec2(i1.x, i1.y), 0).r;
	float h = mix(mix(h00, h10, fr.x), mix(h01, h11, fr.x), fr.y);

	ivec2 inear = clamp(ivec2(floor(gf + 0.5)), ivec2(0), imax);
	float wet = texelFetch(terrain_heights_wet_tex, inear, 0).g;
	return vec2(h, wet);
}

// v1.6.0 U3: 4-tap pre-split FoW sample (matching voxel_terrain_canvas2d.gdshader)
vec2 sample_terrain_fow_presplit(vec2 w) {
	vec2 uv = clamp((w - terrain_map_min_xy) / max(vec2(1.0), terrain_map_size_xy), vec2(0.0), vec2(1.0));
	ivec2 fdim = max(ivec2(1), textureSize(terrain_fow_tex, 0));
	ivec2 fmax = fdim - ivec2(1);
	vec2 gf = uv * vec2(fmax);
	ivec2 i0 = clamp(ivec2(floor(gf)), ivec2(0), fmax);
	ivec2 i1 = clamp(i0 + ivec2(1, 1), ivec2(0), fmax);
	vec2 fr = clamp(gf - vec2(i0), vec2(0.0), vec2(1.0));

	float r00 = texelFetch(terrain_fow_tex, ivec2(i0.x, i0.y), 0).r;
	float r10 = texelFetch(terrain_fow_tex, ivec2(i1.x, i0.y), 0).r;
	float r01 = texelFetch(terrain_fow_tex, ivec2(i0.x, i1.y), 0).r;
	float r11 = texelFetch(terrain_fow_tex, ivec2(i1.x, i1.y), 0).r;

	float exp00 = step(0.25, r00);
	float exp10 = step(0.25, r10);
	float exp01 = step(0.25, r01);
	float exp11 = step(0.25, r11);
	float vis00 = step(0.75, r00);
	float vis10 = step(0.75, r10);
	float vis01 = step(0.75, r01);
	float vis11 = step(0.75, r11);

	float exp_f = mix(mix(exp00, exp10, fr.x), mix(exp01, exp11, fr.x), fr.y);
	float vis_f = mix(mix(vis00, vis10, fr.x), mix(vis01, vis11, fr.x), fr.y);
	return vec2(exp_f, vis_f);
}

void vertex() {
	v_local_px = VERTEX;
	v_modulate = COLOR;
	v_swarm_bend_xy = vec2(0.0);
	v_swarm_squash_z = 1.0;
	if (is_multimesh_swarm) {
		v_inst_world = INSTANCE_CUSTOM;
		int flags_v = int(floor(INSTANCE_CUSTOM.w + 0.5));
		if ((flags_v & 4) != 0) {
			float seed = fract(sin(dot(INSTANCE_CUSTOM.xy, vec2(12.9898, 78.233))) * 43758.5453);
			vec2 f_w = eval_air_force_xy(INSTANCE_CUSTOM.xy, u_air_time_sec, seed) * swarm_flex_gain;
			float cy_v = cos(view_yaw);
			float sy_v = sin(view_yaw);
			vec2 bend_v = vec2(f_w.x * cy_v - f_w.y * sy_v, f_w.x * sy_v + f_w.y * cy_v);
			float max_b = max(0.0, swarm_flex_max_px);
			float b_len = length(bend_v);
			if (b_len > max_b) {
				bend_v = (b_len > 1e-6) ? (bend_v * (max_b / b_len)) : vec2(0.0);
				b_len = max_b;
			}
			v_swarm_bend_xy = bend_v;
			float ratio = b_len / max(1.0, swarm_flex_max_px);
			v_swarm_squash_z = clamp(1.0 - 0.16 * (ratio * ratio), 0.72, 1.0);
		}
	} else {
		v_inst_world = vec4(unit_world_pos, 0.0);
	}
}

void fragment() {
	int z_hi = min(draw_max_z - 1, eff_z_offset + slices_per_frame - 1);
	int z_lo = max(min_z, eff_z_offset);
	if (z_hi < z_lo || slices_per_frame <= 0 || lut_count <= 0) {
		discard;
	}

	float safe_squash = max(0.05, squash_y);
	float safe_sr = max(0.05, sr_eff);
	float inv_sr = 1.0 / safe_sr;
	float ca = cos(part_angle);
	float sa = sin(part_angle);
	float cy = cos(view_yaw);
	float sy = sin(view_yaw);
	float safe_uws = max(0.05, unit_world_scale);
	vec3 eff_unit_world = is_multimesh_swarm ? v_inst_world.xyz : unit_world_pos;
	int flags_packed = is_multimesh_swarm ? int(floor(v_inst_world.w + 0.5)) : 0;
	bool eff_xray = is_multimesh_swarm ? ((flags_packed & 1) != 0) : terrain_xray_enabled;
	bool eff_fow_exp = is_multimesh_swarm ? ((flags_packed & 2) != 0) : fow_visible_in_explored;
	bool eff_flex_foliage = is_multimesh_swarm && ((flags_packed & 4) != 0);
	vec2 eff_deform_shear = deform_shear_xy * part_deform_scale + (eff_flex_foliage ? v_swarm_bend_xy : vec2(0.0));
	float eff_deform_squash = clamp(deform_squash_z * (eff_flex_foliage ? v_swarm_squash_z : 1.0), 0.05, 3.0);
	float cy_t = terrain_binding_enabled ? cos(terrain_cam_yaw_rad) : cy;
	float sy_t = terrain_binding_enabled ? sin(terrain_cam_yaw_rad) : sy;
	int step_stride = max(1, z_stride);
	bool has_deform = (
		abs(eff_deform_squash - 1.0) > 1e-4
		|| dot(eff_deform_shear, eff_deform_shear) > 1e-8
		|| dot(part_deform_base_offset_xy, part_deform_base_offset_xy) > 1e-8
		|| abs(deform_twist_z) > 1e-5
		|| dot(deform_wave_amp_xy, deform_wave_amp_xy) > 1e-8
	);
	float safe_dsz = max(0.05, eff_deform_squash);
	int z_base = min_z;
	int loop_lo = has_deform ? (z_base + int(floor(float(z_lo - z_base) * safe_dsz))) : z_lo;
	int loop_hi = has_deform ? min(loop_lo + 511, z_base + int(ceil(float(z_hi - z_base) * safe_dsz))) : z_hi;
	if (loop_hi < loop_lo) {
		discard;
	}
	bool static_ray = (!has_deform && wave_amp <= 0.001 && ripple_amp <= 0.001 && dot(slice_shear_xy, slice_shear_xy) <= 1e-8);
	bool is_refl_pass = (water_reflection_pass && !shadow_only_pass);
	bool use_conforming_shadow = (shadow_only_pass && terrain_binding_enabled && terrain_conforming_shadows);
	float eff_wl = terrain_binding_enabled ? terrain_water_level_z : water_level_z_local;
	float z_to_y_px = native_eff_step / max(1e-4, z_phys_step * safe_uws);
	float z_water_offset_px = (eff_wl - eff_unit_world.z) * z_to_y_px;
	float eff_clip_z = (clip_z_offset > 0.0001) ? clip_z_offset : 0.0;
	float clip_shift_px = eff_clip_z * (native_eff_step / max(1e-4, z_phys_step));
	vec2 surf_world_xy = eff_unit_world.xy;

	// Per -1 Z step delta in slice-local pixel space for safe tight-box ray-AABB skipping
	vec2 d_screen_per_down_z = vec2(0.0, native_eff_step);
	if (shadow_only_pass) {
		float sh_wx_d = -z_phys_step * shadow_k.x;
		float sh_wy_d = -z_phys_step * shadow_k.y;
		float sh_rx_d = sh_wx_d * cy_t - sh_wy_d * sy_t;
		float sh_ry_d = sh_wx_d * sy_t + sh_wy_d * cy_t;
		d_screen_per_down_z = vec2(sh_rx_d, sh_ry_d * safe_squash);
	}
	vec2 d_rel = vec2(d_screen_per_down_z.x, d_screen_per_down_z.y / safe_squash);
	// Since draw_y moves by +d_screen_per_down_z, rel = v_local_px - draw moves by -d_rel
	vec2 d_local = vec2(ca * (-d_rel.x) + sa * (-d_rel.y), -sa * (-d_rel.x) + ca * (-d_rel.y)) * inv_sr;

	bool hit = false;
	ivec2 hit_atlas_px = ivec2(0);
	ivec2 hit_local_px = ivec2(0);
	int hit_local_z = 0;
	int hit_z_out = 0;

	// v1.6.0 U3: Early-out shadow pass when caster itself is hidden by FoW
	if (shadow_only_pass && terrain_binding_enabled && terrain_fow_enabled) {
		vec2 caster_fv = sample_terrain_fow_presplit(eff_unit_world.xy);
		if (eff_fow_exp ? (caster_fv.x < 0.5) : (caster_fv.y < 0.5)) {
			discard;
		}
	}

	if (is_refl_pass) {
		float rx_surf = v_local_px.x * safe_uws;
		float ry_surf = (v_local_px.y + z_water_offset_px) * safe_uws / safe_squash;
		surf_world_xy = eff_unit_world.xy + vec2(rx_surf * cy_t + ry_surf * sy_t, -rx_surf * sy_t + ry_surf * cy_t);

		// ZERO-DRY-LAND-LEAK CLIP (first check before slice scan)
		if (terrain_binding_enabled) {
			vec2 hw_surf = sample_terrain_hw(surf_world_xy);
			if (hw_surf.x < -1e4 || hw_surf.y < 0.5 || hw_surf.x >= terrain_water_level_z) {
				discard;
			}
			// Guard foreground raised banks/cliffs between camera and water surface
			float cos_p_r = sqrt(max(0.0, 1.0 - min(0.999, safe_squash * safe_squash)));
			vec2 dir_xy_r = vec2(sy_t, cy_t) * cos_p_r;
			float ds_r = max(2.0, terrain_cell_size_vox * 0.5);
			for (int sr = 1; sr <= 48; sr++) {
				float dist_r = float(sr) * ds_r;
				float ray_z_r = eff_wl + safe_squash * dist_r;
				if (ray_z_r > terrain_z_max_vox) {
					break;
				}
				vec2 hw_occ = sample_terrain_hw(surf_world_xy + dir_xy_r * dist_r);
				if (hw_occ.x < -1e4) {
					break;
				}
				if (hw_occ.x > ray_z_r + 0.05) {
					discard;
				}
			}
			if (terrain_fow_enabled) {
				vec2 fv_surf = sample_terrain_fow_presplit(surf_world_xy);
				if (eff_fow_exp ? (fv_surf.x < 0.5) : (fv_surf.y < 0.5)) {
					discard;
				}
			}
		}

		// Pixel-snapped horizontal wave ripple (~1.8x stronger than bed refraction)
		float row_y = floor(v_local_px.y);
		float rip_x = sin(row_y * 0.65 + water_time_sec * 3.4 + surf_world_xy.x * 0.12) * water_reflection_ripple_px
			+ sin(row_y * 1.15 - water_time_sec * 2.1) * (water_reflection_ripple_px * 0.35);
		vec2 refl_px = vec2(v_local_px.x + rip_x, v_local_px.y);

		// Physically correct inverted mirror_z scan: ASCENDING z_out (NO descending run_len skip!)
		int z_out = loop_lo;
		int guard = 0;
		while (z_out <= loop_hi && guard < 512) {
			guard += 1;
			float z_phys_r = float(z_out) * z_phys_step;
			if (eff_clip_z > 0.0 && z_phys_r < eff_clip_z) {
				z_out += has_deform ? 1 : step_stride;
				continue;
			}
			float z_vox_abs = eff_unit_world.z + (z_phys_r - eff_clip_z) * safe_uws;
			if (z_vox_abs < eff_wl - 0.05) {
				z_out += has_deform ? 1 : step_stride;
				continue;
			}
			int z_src = z_out;
			float z_src_f = float(z_out);
			if (has_deform) {
				z_src_f = float(z_base) + float(z_out - z_base) / safe_dsz;
				z_src = int(floor(z_src_f + 0.5));
				if (z_src < z_lo || z_src > z_hi) {
					z_out += 1;
					continue;
				}
			}
			int local_z = z_src - eff_z_offset;
			int aidx = clamp(frame_idx * slices_per_frame + local_z, 0, lut_count - 1);
			vec4 lut = texelFetch(slice_lut_tex, ivec2(aidx, 0), 0);
			ivec2 src_xy = unpack_12b(lut.r);
			ivec2 tr_xy = unpack_12b(lut.g);
			ivec2 tr_wh = unpack_12b(lut.b);
			ivec2 run_meta = unpack_12b(lut.a);
			bool is_empty = (run_meta.y != 0) || (tr_wh.x <= 0) || (tr_wh.y <= 0);
			if (is_empty) {
				z_out += has_deform ? 1 : step_stride;
				continue;
			}

			vec2 kin = static_ray ? vec2(0.0) : compute_kinetic_off(z_src);
			vec2 rel;
			float z_y = float(z_out) * native_eff_step - clip_shift_px;
			if (has_deform) {
				float u_def = clamp((z_src_f - float(min_z)) / max(1.0, float(dyn_max_z - min_z)), 0.0, 1.0);
				vec2 unit_xy = vec2(refl_px.x - kin.x, (refl_px.y - kin.y + 2.0 * z_water_offset_px - z_y) / safe_squash);
				rel = undeform_unit_xy(unit_xy, u_def, eff_deform_shear) - part_rx_ry;
			} else {
				float draw_x = part_rx_ry.x + kin.x;
				float draw_y_refl = part_rx_ry.y * safe_squash + kin.y - 2.0 * z_water_offset_px + z_y;
				rel = vec2(refl_px.x - draw_x, (refl_px.y - draw_y_refl) / safe_squash);
			}

			vec2 p_local = vec2(ca * rel.x + sa * rel.y, -sa * rel.x + ca * rel.y) * inv_sr;
			vec2 uv_px = p_local + pivot_xy;
			ivec2 ip = ivec2(floor(uv_px));
			if (ip.x >= tr_xy.x && ip.y >= tr_xy.y && ip.x < tr_xy.x + tr_wh.x && ip.y < tr_xy.y + tr_wh.y) {
				ivec2 ap = src_xy + ip;
				if (texelFetch(color_tex, ap, 0).a >= 0.5) {
					hit = true;
					hit_atlas_px = ap;
					hit_local_px = ip;
					hit_local_z = local_z;
					hit_z_out = z_out;
					break;
				}
			}
			z_out += has_deform ? 1 : step_stride;
		}
		if (!hit) {
			discard;
		}
	} else if (use_conforming_shadow) {
		float cos_p = sqrt(max(0.0, 1.0 - min(0.999, safe_squash * safe_squash)));
		vec2 sh_k_rot = vec2(shadow_k.x * cy_t - shadow_k.y * sy_t, shadow_k.x * sy_t + shadow_k.y * cy_t);

		// Pre-march 6-FLOP 2D screen-space shadow-strip slab early discard
		if (!has_deform && safe_squash >= 0.15) {
			float kin_pad = static_ray ? 0.0 : (length(slice_shear_xy) + wave_amp * 1.1 + ripple_amp);
			float rad_px = length(max(pivot_xy, slice_size - pivot_xy)) * safe_sr + 2.0 + kin_pad;
			vec2 v_drop = vec2(sh_k_rot.x, sh_k_rot.y * safe_squash + cos_p);
			vec2 v_slice = vec2(sh_k_rot.x, sh_k_rot.y * safe_squash);
			float z_max_eff = max(max(terrain_z_max_vox, terrain_z_min_vox), terrain_water_level_z);
			float z_min_eff = min(terrain_z_min_vox, terrain_z_max_vox);
			float u_min = (eff_unit_world.z - z_max_eff - 0.5) / safe_uws;
			float u_max = (eff_unit_world.z - z_min_eff + 0.5) / safe_uws;
			float s_max = float(z_hi) * z_phys_step - eff_clip_z;
			if (eff_clip_z > 0.0 && s_max < 0.0) {
				discard;
			}
			float s_min = (eff_clip_z > 0.0) ? max(0.0, float(z_lo) * z_phys_step - eff_clip_z) : float(z_lo) * z_phys_step;
			vec2 p_scr = v_local_px - vec2(part_rx_ry.x, part_rx_ry.y * safe_squash);

			float len_d = length(v_drop);
			if (len_d > 1e-4) {
				vec2 n_drop = vec2(-v_drop.y, v_drop.x) / len_d;
				float pd = dot(p_scr, n_drop);
				float cs = dot(v_slice, n_drop);
				if (pd < min(s_min * cs, s_max * cs) - rad_px || pd > max(s_min * cs, s_max * cs) + rad_px) {
					discard;
				}
			}
			float len_s = length(v_slice);
			if (len_s > 1e-4) {
				vec2 n_slice = vec2(-v_slice.y, v_slice.x) / len_s;
				float ps = dot(p_scr, n_slice);
				float cd = dot(v_drop, n_slice);
				if (ps < min(u_min * cd, u_max * cd) - rad_px || ps > max(u_min * cd, u_max * cd) + rad_px) {
					discard;
				}
			}
			if (len_d > 1e-4) {
				vec2 t_drop = v_drop / len_d;
				float pt = dot(p_scr, t_drop);
				float ct = dot(v_slice, t_drop);
				if (pt < u_min * len_d + min(s_min * ct, s_max * ct) - rad_px || pt > u_max * len_d + max(s_min * ct, s_max * ct) + rad_px) {
					discard;
				}
			}
		}

		// Adaptive top-down terrain march + 1-step bisection + linear interpolation
		float tz_hi = max(terrain_z_max_vox, terrain_z_min_vox + 1.0);
		float tz_lo = min(terrain_z_min_vox, tz_hi - 1.0);
		float tz_span = tz_hi - tz_lo;
		float max_dz_xy = 0.5 * max(1.0, terrain_cell_size_vox) * max(0.15, safe_squash) / max(0.1, cos_p);
		float eff_step_z = min(max(0.5, terrain_voxel_step_z), max_dz_xy);
		int step_count = clamp(int(ceil(tz_span / eff_step_z)), 8, 511);
		float step_dz = tz_span / float(step_count);
		float inv_sq_g = 1.0 / max(0.15, safe_squash);
		float rx_rel = v_local_px.x * safe_uws;

		bool ground_hit = false;
		float h_g = tz_lo;
		float g_wet = 0.0;
		vec2 g_w = eff_unit_world.xy;
		float z_prev_g = tz_hi + step_dz;
		float h_prev_g = tz_lo;
		bool prev_valid_g = false;

		for (int i = 0; i < 512; i++) {
			if (i > step_count) {
				break;
			}
			float z_curr = tz_hi - float(i) * step_dz;
			float dz_rel = z_curr - eff_unit_world.z;
			float ry_rel = (v_local_px.y * safe_uws + dz_rel * cos_p) * inv_sq_g;
			vec2 w_at_z = eff_unit_world.xy + vec2(rx_rel * cy_t + ry_rel * sy_t, -rx_rel * sy_t + ry_rel * cy_t);
			vec2 hw = sample_terrain_hw(w_at_z);
			if (hw.x > -1e4) {
				if (hw.x >= z_curr) {
					ground_hit = true;
					g_wet = hw.y;
					if (i > 0 && prev_valid_g) {
						float z_hi_b = z_prev_g;
						float h_hi_b = h_prev_g;
						float z_lo_b = z_curr;
						float h_lo_b = hw.x;
						float z_mid = 0.5 * (z_hi_b + z_lo_b);
						float ry_mid = (v_local_px.y * safe_uws + (z_mid - eff_unit_world.z) * cos_p) * inv_sq_g;
						vec2 w_mid = eff_unit_world.xy + vec2(rx_rel * cy_t + ry_mid * sy_t, -rx_rel * sy_t + ry_mid * cy_t);
						vec2 hw_mid = sample_terrain_hw(w_mid);
						if (hw_mid.x > -1e4) {
							if (hw_mid.x >= z_mid) {
								z_lo_b = z_mid;
								h_lo_b = hw_mid.x;
								g_wet = hw_mid.y;
							} else {
								z_hi_b = z_mid;
								h_hi_b = hw_mid.x;
							}
						}
						float f_hi = h_hi_b - z_hi_b;
						float f_lo = h_lo_b - z_lo_b;
						float t_cross = clamp(-f_hi / max(0.001, f_lo - f_hi), 0.0, 1.0);
						h_g = mix(z_hi_b, z_lo_b, t_cross);
						float ry_hit = (v_local_px.y * safe_uws + (h_g - eff_unit_world.z) * cos_p) * inv_sq_g;
						g_w = eff_unit_world.xy + vec2(rx_rel * cy_t + ry_hit * sy_t, -rx_rel * sy_t + ry_hit * cy_t);
						vec2 hw_hit = sample_terrain_hw(g_w);
						if (hw_hit.x > -1e4) {
							g_wet = hw_hit.y;
						}
					} else {
						h_g = hw.x;
						g_w = w_at_z;
					}
					break;
				}
				prev_valid_g = true;
				h_prev_g = hw.x;
			} else {
				prev_valid_g = false;
			}
			z_prev_g = z_curr;
		}
		if (!ground_hit) {
			discard;
		}

		// Water refraction + pixel wave-break
		if (g_wet >= 0.5 && h_g < terrain_water_level_z) {
			float ry_water = (v_local_px.y * safe_uws + (terrain_water_level_z - eff_unit_world.z) * cos_p) * inv_sq_g;
			vec2 w_water = eff_unit_world.xy + vec2(rx_rel * cy_t + ry_water * sy_t, -rx_rel * sy_t + ry_water * cy_t);
			vec2 hw_w = sample_terrain_hw(w_water);
			if (hw_w.x > -1e4 && hw_w.y >= 0.5 && hw_w.x < terrain_water_level_z) {
				g_w = w_water;
			}
			h_g = terrain_water_level_z;
			if (bayer4x4(ivec2(floor(v_local_px))) >= 0.45) {
				discard;
			}
		}

		// v1.6.0 U3: Discard conforming shadow landing inside SHROUD
		if (terrain_fow_enabled && sample_terrain_fow_presplit(g_w).x < 0.5) {
			discard;
		}

		// Exact slice inverse projection matching d_local & yaw_snap_steps
		vec2 dg = (g_w - eff_unit_world.xy) / safe_uws;
		vec2 g_rot = vec2(dg.x * cy_t - dg.y * sy_t, dg.x * sy_t + dg.y * cy_t);
		float hit_dz_above_g = 0.0;

		int z_out = loop_hi;
		int guard = 0;
		while (z_out >= loop_lo && guard < 512) {
			guard += 1;
			if (eff_clip_z > 0.0 && float(z_out) * z_phys_step < eff_clip_z) {
				break;
			}
			int z_src = z_out;
			float z_src_f = float(z_out);
			if (has_deform) {
				z_src_f = float(z_base) + float(z_out - z_base) / safe_dsz;
				z_src = int(floor(z_src_f + 0.5));
				if (z_src < z_lo || z_src > z_hi) {
					z_out -= 1;
					continue;
				}
			}
			int local_z = z_src - eff_z_offset;
			int aidx = clamp(frame_idx * slices_per_frame + local_z, 0, lut_count - 1);
			vec4 lut = texelFetch(slice_lut_tex, ivec2(aidx, 0), 0);
			ivec2 src_xy = unpack_12b(lut.r);
			ivec2 tr_xy = unpack_12b(lut.g);
			ivec2 tr_wh = unpack_12b(lut.b);
			ivec2 run_meta = unpack_12b(lut.a);
			int run_len = max(1, run_meta.x);
			bool is_empty = (run_meta.y != 0) || (tr_wh.x <= 0) || (tr_wh.y <= 0);

			if (is_empty) {
				z_out -= has_deform ? 1 : run_len;
				continue;
			}

			float z_phys = float(z_out) * z_phys_step - eff_clip_z;
			float dz_above_g = (eff_unit_world.z + z_phys * safe_uws) - h_g;
			if (dz_above_g < -0.5) {
				break;
			}

			vec2 kin = static_ray ? vec2(0.0) : compute_kinetic_off(z_src);
			vec2 sh_w = shadow_k * (dz_above_g / safe_uws);
			vec2 sh_rot = vec2(sh_w.x * cy_t - sh_w.y * sy_t, sh_w.x * sy_t + sh_w.y * cy_t);
			vec2 d_rot;
			if (has_deform) {
				float u_def = clamp((z_src_f - float(min_z)) / max(1.0, float(dyn_max_z - min_z)), 0.0, 1.0);
				vec2 unit_xy = g_rot - sh_rot - vec2(kin.x, kin.y / max(0.1, safe_squash));
				d_rot = undeform_unit_xy(unit_xy, u_def, eff_deform_shear) - part_rx_ry;
			} else {
				d_rot = g_rot - part_rx_ry - sh_rot - vec2(kin.x, kin.y / max(0.1, safe_squash));
			}
			vec2 p_local = vec2(ca * d_rot.x + sa * d_rot.y, -sa * d_rot.x + ca * d_rot.y) * inv_sr;
			vec2 uv_px = p_local + pivot_xy;
			ivec2 ip = ivec2(floor(uv_px));

			if (ip.x >= tr_xy.x && ip.y >= tr_xy.y && ip.x < tr_xy.x + tr_wh.x && ip.y < tr_xy.y + tr_wh.y) {
				ivec2 ap = src_xy + ip;
				if (texelFetch(color_tex, ap, 0).a >= 0.5) {
					hit = true;
					hit_atlas_px = ap;
					hit_local_px = ip;
					hit_local_z = local_z;
					hit_z_out = z_out;
					hit_dz_above_g = dz_above_g;
					break;
				}
				z_out -= step_stride;
			} else if (static_ray && run_len > 1) {
				vec2 bmin = vec2(tr_xy) - vec2(0.5);
				vec2 bmax = vec2(tr_xy + tr_wh) + vec2(0.5);
				float t_enter = ray_aabb_enter_steps(uv_px, d_local, bmin, bmax);
				int safe_skip = (t_enter < 0.0) ? run_len : max(1, min(run_len, int(floor(t_enter))));
				z_out -= safe_skip;
			} else {
				z_out -= step_stride;
			}
		}

		if (!hit) {
			discard;
		}

		// Post-hit adaptive sun-segment occlusion check (5..48 taps including t = 1.0)
		vec2 hit_slice_w = g_w - hit_dz_above_g * shadow_k;
		float hit_slice_z = h_g + hit_dz_above_g;
		int sun_taps = clamp(int(ceil(length(hit_slice_w - g_w) / max(2.0, terrain_cell_size_vox * 0.25))), 5, 48);
		for (int ti = 1; ti <= 48; ti++) {
			if (ti > sun_taps) {
				break;
			}
			float t = float(ti) / float(sun_taps);
			vec2 w_t = mix(g_w, hit_slice_w, t);
			float z_t = mix(h_g + 0.5, hit_slice_z, t);
			vec2 hw_t = sample_terrain_hw(w_t);
			if (hw_t.x > -1e4 && hw_t.x > z_t + 0.5) {
				discard;
			}
		}
	} else {
		int z_out = loop_hi;
		int guard = 0;
		while (z_out >= loop_lo && guard < 512) {
			guard += 1;
			if (eff_clip_z > 0.0 && float(z_out) * z_phys_step < eff_clip_z) {
				break;
			}
			int z_src = z_out;
			float z_src_f = float(z_out);
			if (has_deform) {
				z_src_f = float(z_base) + float(z_out - z_base) / safe_dsz;
				z_src = int(floor(z_src_f + 0.5));
				if (z_src < z_lo || z_src > z_hi) {
					z_out -= 1;
					continue;
				}
			}
			int local_z = z_src - eff_z_offset;
			int aidx = clamp(frame_idx * slices_per_frame + local_z, 0, lut_count - 1);
			vec4 lut = texelFetch(slice_lut_tex, ivec2(aidx, 0), 0);
			ivec2 src_xy = unpack_12b(lut.r);
			ivec2 tr_xy = unpack_12b(lut.g);
			ivec2 tr_wh = unpack_12b(lut.b);
			ivec2 run_meta = unpack_12b(lut.a);
			int run_len = max(1, run_meta.x);
			bool is_empty = (run_meta.y != 0) || (tr_wh.x <= 0) || (tr_wh.y <= 0);

			// Safe Z-Run Skip on empty slices unconditionally (when undeformed)
			if (is_empty) {
				z_out -= has_deform ? 1 : run_len;
				continue;
			}

			vec2 kin = static_ray ? vec2(0.0) : compute_kinetic_off(z_src);
			vec2 rel;
			if (shadow_only_pass) {
				float alt_sh = (!terrain_binding_enabled && !use_conforming_shadow && altitude_vox > 0.001) ? altitude_vox : 0.0;
				float z_phys = float(z_out) * z_phys_step - eff_clip_z + alt_sh;
				if (has_deform) {
					float u_def = clamp((z_src_f - float(min_z)) / max(1.0, float(dyn_max_z - min_z)), 0.0, 1.0);
					float sh_zx = z_phys * shadow_k.x;
					float sh_zy = z_phys * shadow_k.y;
					float sh_zrx = sh_zx * cy_t - sh_zy * sy_t;
					float sh_zry = sh_zx * sy_t + sh_zy * cy_t;
					vec2 unit_xy = vec2(
						v_local_px.x - sh_zrx - kin.x,
						(v_local_px.y - kin.y) / safe_squash - sh_zry
					);
					rel = undeform_unit_xy(unit_xy, u_def, eff_deform_shear) - part_rx_ry;
				} else {
					float sh_wx = part_world_xy.x + z_phys * shadow_k.x;
					float sh_wy = part_world_xy.y + z_phys * shadow_k.y;
					float sh_rx = sh_wx * cy_t - sh_wy * sy_t + kin.x;
					float sh_ry = sh_wx * sy_t + sh_wy * cy_t + kin.y / max(0.1, safe_squash);
					float draw_x = sh_rx;
					float draw_y = sh_ry * safe_squash;
					rel = vec2(v_local_px.x - draw_x, (v_local_px.y - draw_y) / safe_squash);
				}
			} else {
				float z_y = float(z_out) * native_eff_step - clip_shift_px;
				if (has_deform) {
					float u_def = clamp((z_src_f - float(min_z)) / max(1.0, float(dyn_max_z - min_z)), 0.0, 1.0);
					vec2 unit_xy = vec2(v_local_px.x - kin.x, (v_local_px.y - kin.y + z_y) / safe_squash);
					rel = undeform_unit_xy(unit_xy, u_def, eff_deform_shear) - part_rx_ry;
				} else {
					float draw_x = part_rx_ry.x + kin.x;
					float draw_y = part_rx_ry.y * safe_squash + kin.y - z_y;
					rel = vec2(v_local_px.x - draw_x, (v_local_px.y - draw_y) / safe_squash);
				}
			}

			vec2 p_local = vec2(ca * rel.x + sa * rel.y, -sa * rel.x + ca * rel.y) * inv_sr;
			vec2 uv_px = p_local + pivot_xy;
			ivec2 ip = ivec2(floor(uv_px));

			if (ip.x >= tr_xy.x && ip.y >= tr_xy.y && ip.x < tr_xy.x + tr_wh.x && ip.y < tr_xy.y + tr_wh.y) {
				ivec2 ap = src_xy + ip;
				if (texelFetch(color_tex, ap, 0).a >= 0.5) {
					hit = true;
					hit_atlas_px = ap;
					hit_local_px = ip;
					hit_local_z = local_z;
					hit_z_out = z_out;
					break;
				}
				z_out -= step_stride;
			} else if (static_ray && run_len > 1) {
				// Safe tight-box ray-AABB skip: slices in run share identical tight rect
				vec2 bmin = vec2(tr_xy) - vec2(0.5);
				vec2 bmax = vec2(tr_xy + tr_wh) + vec2(0.5);
				float t_enter = ray_aabb_enter_steps(uv_px, d_local, bmin, bmax);
				int safe_skip = (t_enter < 0.0) ? run_len : max(1, min(run_len, int(floor(t_enter))));
				z_out -= safe_skip;
			} else {
				z_out -= step_stride;
			}
		}

		if (!hit) {
			discard;
		}
	}

	float hit_world_z = float(hit_z_out) * z_phys_step - eff_clip_z;
	vec2 hit_world_xy = eff_unit_world.xy;
	float hit_world_z_abs = eff_unit_world.z + hit_world_z * safe_uws;
	if (!shadow_only_pass && (terrain_binding_enabled || u_point_light_count > 0 || u_searchlight_count > 0)) {
		float rx_hit = v_local_px.x * safe_uws;
		float ry_hit = (v_local_px.y + float(hit_z_out) * native_eff_step - clip_shift_px) * safe_uws / safe_squash;
		hit_world_xy = eff_unit_world.xy + vec2(rx_hit * cy_t + ry_hit * sy_t, -rx_hit * sy_t + ry_hit * cy_t);
	}

	bool terrain_occluded = (!shadow_only_pass && !terrain_binding_enabled && terrain_occlude_z_vox > 0.001 && hit_world_z < terrain_occlude_z_vox);
	bool per_pixel_occluded = false;
	// v1.6.0 U3: Hoist FoW state strictly BEFORE cliffs, X-Ray, and lighting
	float exp_f = 1.0;
	float vis_f = 1.0;
	bool fow_is_vis = true;

	if (shadow_only_pass && terrain_binding_enabled && terrain_fow_enabled && !use_conforming_shadow) {
		float rx_rel = v_local_px.x * safe_uws;
		float ry_rel = (v_local_px.y * safe_uws) / max(0.15, safe_squash);
		vec2 g_w = eff_unit_world.xy + vec2(rx_rel * cy_t + ry_rel * sy_t, -rx_rel * sy_t + ry_rel * cy_t);
		if (sample_terrain_fow_presplit(g_w).x < 0.5) {
			discard;
		}
	}

	if (!shadow_only_pass && !is_refl_pass) {
		// v1.6.0 U3: Coherent FoW cutoff (no Bayer discard!) strictly before cliffs, X-Ray & lighting
		if (terrain_binding_enabled && terrain_fow_enabled) {
			vec2 fv = sample_terrain_fow_presplit(hit_world_xy);
			exp_f = fv.x;
			vis_f = fv.y;
			if (eff_fow_exp ? (exp_f < 0.5) : (vis_f < 0.5)) {
				discard;
			}
			fow_is_vis = eff_fow_exp ? (vis_f >= bayer4x4(ivec2(floor(v_local_px)))) : true;
		}

		// v1.6.0 U2: Per-pixel cliff occlusion + X-Ray via heights_wet_tex
		if (terrain_binding_enabled) {
			vec2 hw_hit = sample_terrain_hw(hit_world_xy);
			if (hw_hit.x > -1e4 && hw_hit.x > hit_world_z_abs + 0.45) {
				per_pixel_occluded = true;
			} else {
				float cos_p = sqrt(max(0.0, 1.0 - min(0.999, safe_squash * safe_squash)));
				vec2 dir_xy = vec2(sy_t, cy_t) * cos_p;
				float dir_z = safe_squash;
				float ds = max(2.0, terrain_cell_size_vox * 0.5);
				for (int s = 1; s <= 48; s++) {
					float dist = float(s) * ds;
					float ray_z = hit_world_z_abs + dir_z * dist;
					if (ray_z > terrain_z_max_vox) {
						break;
					}
					vec2 ray_xy = hit_world_xy + dir_xy * dist;
					vec2 hw_r = sample_terrain_hw(ray_xy);
					if (hw_r.x < -1e4) {
						break;
					}
					if (hw_r.x > ray_z + 0.45) {
						per_pixel_occluded = true;
						break;
					}
				}
			}
			if (per_pixel_occluded) {
				bool allow_xray = eff_xray && (!terrain_fow_enabled || vis_f >= 0.5);
				if (allow_xray && terrain_occlusion_alpha > 0.01) {
					if (bayer4x4(ivec2(floor(v_local_px))) >= clamp(terrain_occlusion_alpha, 0.0, 1.0)) {
						discard;
					}
				} else {
					discard;
				}
			}
		} else if (terrain_occluded) {
			// Legacy foreground cliff occlusion (zero cost/change when terrain_occlude_z_vox == 0.0)
			if (terrain_occlusion_alpha <= 0.01 || bayer4x4(ivec2(floor(v_local_px))) >= clamp(terrain_occlusion_alpha, 0.0, 1.0)) {
				discard;
			}
		}

		// v1.5.5: Pusher BODY dithered cutout window (reads unit standing behind tall stacks)
		if (pusher_cutout_enabled) {
			float slice_lift = float(hit_local_z + eff_z_offset) * native_eff_step - clip_shift_px;
			float up_from_feet = pusher_local_xy.y - v_local_px.y;
			if (slice_lift > up_from_feet + 3.0) {
				vec2 body_center = pusher_local_xy - vec2(0.0, pusher_body_up);
				vec2 cd = (v_local_px - body_center) / max(vec2(1.0), pusher_body_half_xy);
				float far2 = dot(cd, cd);
				if (far2 < 1.0) {
					ivec2 fp = ivec2(floor(v_local_px));
					bool keep = (((fp.x + fp.y) & 1) == 0) && (far2 > 0.55 || ((fp.y & 1) == 0));
					if (!keep) {
						discard;
					}
				}
			}
		}

		// v1.5.5: Evenly see-through front-surface pass (blend_disabled & batch-ID safe)
		if (ghost_opacity < 0.999) {
			if (ghost_opacity <= 0.001 || bayer4x4(ivec2(floor(v_local_px))) >= clamp(ghost_opacity, 0.0, 1.0)) {
				discard;
			}
		}
	}

	if (shadow_only_pass) {
		COLOR = vec4(shadow_rgb, 1.0);
	} else if (is_refl_pass) {
		vec4 base_col = texelFetch(color_tex, hit_atlas_px, 0);
		vec4 norm_s = texelFetch(normal_tex, hit_atlas_px, 0);
		vec4 em_s = texelFetch(emissive_tex, hit_atlas_px, 0);
		vec4 tm_s = texelFetch(team_tex, hit_atlas_px, 0);

		vec3 refl_rgb = base_col.rgb;
		float em_alpha = use_emissive ? em_s.a : 0.0;
		float tm_alpha = tm_s.a;
		if (use_team_color && tm_alpha > 0.02) {
			float lum = dot(refl_rgb, vec3(0.299, 0.587, 0.114));
			float shade = 0.22 + 1.28 * lum;
			float hi = (lum > 0.78) ? ((lum - 0.78) * (140.0 / 255.0)) : 0.0;
			vec3 team_shaded = clamp(team_rgb * shade + vec3(hi), 0.0, 1.0);
			refl_rgb = mix(refl_rgb, team_shaded, tm_alpha);
		}
		if (use_normal_sun && norm_s.a > 0.01) {
			float c_wy = cos(part_world_yaw);
			float s_wy = sin(part_world_yaw);
			vec3 n = norm_s.rgb * 2.0 - 1.0;
			if (flip_normal_y) {
				n.y = -n.y;
			}
			float n_len = length(n);
			vec3 n_unit = (n_len > 1e-4) ? (n / n_len) : vec3(0.0, 0.0, 1.0);
			vec3 n_world = vec3(
				n_unit.x * c_wy - n_unit.y * s_wy,
				n_unit.x * s_wy + n_unit.y * c_wy,
				-n_unit.z
			);
			float l_len = length(sun_dir);
			vec3 l_unit = (l_len > 1e-4) ? (sun_dir / l_len) : vec3(0.4056, 0.4056, 0.8192);
			float ndotl = max(0.0, dot(n_world, l_unit));
			float sun_mul = 0.68 + 0.50 * ndotl;
			refl_rgb *= (sun_mul * (1.0 - em_alpha) + em_alpha);
		}
		if (use_emissive && em_alpha > 0.04) {
			refl_rgb += em_s.rgb * emissive_boost * em_alpha;
		}
		float dist_above_wl = max(0.0, hit_world_z_abs - eff_wl);
		float hull_occ = mix(1.0 - clamp(water_hull_occlude_strength, 0.0, 0.85), 1.0, smoothstep(0.0, 4.5, dist_above_wl));
		refl_rgb *= hull_occ;
		refl_rgb = mix(refl_rgb, water_reflection_tint, 0.28);
		refl_rgb *= v_modulate.rgb;
		COLOR = vec4(clamp(refl_rgb, 0.0, 1.0), 1.0);
	} else {
		vec4 base_col = texelFetch(color_tex, hit_atlas_px, 0);
		vec4 norm_s = texelFetch(normal_tex, hit_atlas_px, 0);
		vec4 em_s = texelFetch(emissive_tex, hit_atlas_px, 0);
		vec4 tm_s = texelFetch(team_tex, hit_atlas_px, 0);

		vec3 rgb = base_col.rgb;
		float em_alpha = use_emissive ? em_s.a : 0.0;
		if (em_alpha > 0.01 && emissive_blink_period > 0.001) {
			float bph = fract(emissive_blink_time / emissive_blink_period + emissive_blink_phase);
			if (bph >= clamp(emissive_blink_duty, 0.0, 1.0)) {
				em_alpha = 0.0;
			}
		}
		float tm_alpha = tm_s.a;

		// v1.5.5: Zero-atlas-duplication Palette Row Swap (before sun shading & Oklab)
		if (palette_row_enabled && palette_row_count > 1 && palette_row_cols > 0 && palette_row_index > 0) {
			int tgt_row = clamp(palette_row_index, 0, palette_row_count - 1);
			int max_c = min(palette_row_cols, 32);
			int best_j = 0;
			float best_d2 = 1e9;
			for (int j = 0; j < 32; j++) {
				if (j >= max_c) {
					break;
				}
				vec3 c0 = texelFetch(palette_rows_tex, ivec2(j, 0), 0).rgb;
				vec3 diff = rgb - c0;
				float d2 = dot(diff, diff);
				if (d2 < best_d2) {
					best_d2 = d2;
					best_j = j;
				}
			}
			rgb = texelFetch(palette_rows_tex, ivec2(best_j, tgt_row), 0).rgb;
		}

		bool eff_use_team = is_multimesh_swarm ? (v_modulate.a > 0.5) : use_team_color;
		vec3 eff_team_rgb = is_multimesh_swarm ? v_modulate.rgb : team_rgb;

		// 1. Live Team Color Swap via team_tex.a
		if (eff_use_team && tm_alpha > 0.02) {
			float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
			float shade = 0.22 + 1.28 * lum;
			float hi = (lum > 0.78) ? ((lum - 0.78) * (140.0 / 255.0)) : 0.0;
			vec3 team_shaded = clamp(eff_team_rgb * shade + vec3(hi), 0.0, 1.0);
			rgb = mix(rgb, team_shaded, tm_alpha);
		}

		vec3 base_albedo = rgb;

		// Decode local normal and rotate by +part_world_yaw into world space BEFORE sun & point lighting
		float c_wy = cos(part_world_yaw);
		float s_wy = sin(part_world_yaw);
		vec3 n_unit = vec3(0.0, 0.0, 1.0);
		if (norm_s.a > 0.01) {
			vec3 n = norm_s.rgb * 2.0 - 1.0;
			if (flip_normal_y) {
				n.y = -n.y;
			}
			float n_len = length(n);
			if (n_len > 1e-4) {
				n_unit = n / n_len;
			}
		}
		vec3 n_world = vec3(
			n_unit.x * c_wy - n_unit.y * s_wy,
			n_unit.x * s_wy + n_unit.y * c_wy,
			n_unit.z
		);

		bool has_sun = (use_normal_sun && norm_s.a > 0.01);
		int vpl_s = clamp(vpl_light_steps, 0, 32);
		bool use_vpl = (vpl_s >= 2);
		int eff_bands = use_vpl ? 0 : shading_bands;
		float ndotl_eff = 0.5;
		float sun_mul_vpl = 1.0;

		// 2. Dynamic Normal-Map Sun Shading + 1-Tap/2-Tap Self-Shadow BEFORE shading_bands & Oklab ΔL=0
		if (has_sun) {
			float l_len = length(sun_dir);
			vec3 l_unit = (l_len > 1e-4) ? (sun_dir / l_len) : vec3(0.4056, 0.4056, 0.8192);
			float ndotl = max(0.0, dot(n_world, l_unit));

			// 1-Tap/2-Tap Self-Shadow applied BEFORE shading_bands and Oklab ΔL=0 hue shift
			if (self_shadow_strength > 0.001) {
				vec2 l_local = vec2(
					l_unit.x * c_wy + l_unit.y * s_wy,
					-l_unit.x * s_wy + l_unit.y * c_wy
				);
				float lxy_len = max(0.15, length(l_local));
				vec2 l_dir2 = l_local / lxy_len;
				int dz1 = max(1, int(round(2.0 * l_unit.z / lxy_len)));
				ivec2 tap1_xy = hit_local_px + ivec2(round(l_dir2 * 2.0));
				bool occ1 = sample_slice_hit_alpha(hit_local_z + dz1, tap1_xy);
				bool occ2 = false;
				if (!occ1) {
					int dz2 = max(2, dz1 * 2);
					ivec2 tap2_xy = hit_local_px + ivec2(round(l_dir2 * 4.0));
					occ2 = sample_slice_hit_alpha(hit_local_z + dz2, tap2_xy);
				}
				if (occ1 || occ2) {
					float occ_w = occ1 ? 1.0 : 0.6;
					ndotl *= (1.0 - clamp(self_shadow_strength, 0.0, 1.0) * occ_w);
				}
			}

			// v1.6.2 M1: Opt-in curved soft ink (AFTER self-shadow, BEFORE shading_bands / Oklab / palette lock)
			float soft_w = 0.0;
			if (curved_soft_ink) {
				float axis_align = max(abs(n_unit.x), max(abs(n_unit.y), abs(n_unit.z)));
				float curve_w = 1.0 - smoothstep(0.84, 0.96, axis_align);
				if (curve_w > 0.001) {
					float ink_w = (
						sample_slice_hit_alpha(hit_local_z, hit_local_px + ivec2(1, 0))
						&& sample_slice_hit_alpha(hit_local_z, hit_local_px + ivec2(-1, 0))
						&& sample_slice_hit_alpha(hit_local_z, hit_local_px + ivec2(0, 1))
						&& sample_slice_hit_alpha(hit_local_z, hit_local_px + ivec2(0, -1))
					) ? 1.0 : 0.0;
					soft_w = curve_w * ink_w * clamp(curved_soft_ink_strength, 0.0, 1.0);
					if (soft_w > 0.0) {
						ndotl = mix(ndotl, smoothstep(0.0, 1.0, ndotl) * 0.82 + 0.14, soft_w * 0.45);
					}
				}
			}

			if (hue_shift_strength > 0.001 || eff_bands > 1) {
				if (eff_bands > 1) {
					float dither_px = bayer4x4(hit_local_px);
					ndotl = quantize_light_scalar(ndotl, eff_bands, dither_px);
				}
			}
			ndotl_eff = ndotl;
			float rim = max(0.0, 1.0 - abs(n_unit.z)) * 0.08;
			float sun_mul = 0.68 + 0.56 * ndotl + rim;
			if (soft_w > 0.0) {
				sun_mul = mix(sun_mul, 0.76 + 0.46 * ndotl + rim, soft_w * 0.50);
			}
			sun_mul_vpl = sun_mul;
			if (!use_vpl) {
				float final_mul = form_preserving_emissive
					? mix(sun_mul, 0.72 + 0.36 * ndotl + 0.14 * rim, em_alpha)
					: (sun_mul * (1.0 - em_alpha) + em_alpha);
				rgb *= final_mul;
			}
		}

		// v1.7.0 C2: Chroma-preserving VPL stepped diffuse lighting (pre-Oklab, pre-emissive, pre-Palette-Lock)
		if (use_vpl) {
			vec3 pt_vpl = vec3(0.0);
			vec3 sl_vpl = vec3(0.0);
			if (!(terrain_binding_enabled && terrain_fow_enabled && !fow_is_vis)) {
				if (u_point_light_count > 0) {
					pt_vpl = eval_unified_point_lights(vec3(hit_world_xy, hit_world_z_abs), n_world, 0, 0.0);
				}
				if (u_searchlight_count > 0) {
					sl_vpl = eval_searchlights(vec3(hit_world_xy, hit_world_z_abs), n_world);
				}
			}
			vec3 lit = vec3(sun_mul_vpl) + (pt_vpl + sl_vpl);
			float lum = dot(lit, vec3(0.299, 0.587, 0.114));
			float half_s = float(vpl_s) * 0.5;
			float q = floor(clamp(lum, 0.0, 2.0) * half_s + 0.5) / half_s;
			lit *= (q / max(1e-4, lum));
			rgb = base_albedo * mix(lit, vec3(1.0), em_alpha);
		}

		// 2b. Opt-in Linear Oklab ΔL=0 Hue-Shift
		if (hue_shift_strength > 0.001 || eff_bands > 1) {
			float eff_str = clamp(hue_shift_strength, 0.0, 1.0) * (1.0 - em_alpha);
			if (eff_str > 0.001 && has_sun) {
				vec3 ok = rgb_to_oklab(clamp(rgb, 0.0, 1.0));
				float L = clamp(ok.x, 0.0, 1.0);
				float env = 4.0 * L * (1.0 - L);
				float le = clamp(ndotl_eff, 0.0, 1.0);
				float sh_w = pow(max(0.0, 1.0 - le), 1.4);
				float hi_w = smoothstep(0.55, 1.0, le);
				ok.y += (eff_str * env) * (0.012 * hi_w - 0.008 * sh_w);
				ok.z += (eff_str * env) * (0.032 * hi_w - 0.036 * sh_w);
				ok.yz *= (1.0 + 0.12 * eff_str * (4.0 * le * (1.0 - le)));
				rgb = oklab_to_srgb(ok);
			}
		}

		// 3. Emissive Glow Boost
		if (use_emissive && em_alpha > 0.04) {
			if (form_preserving_emissive) {
				rgb += em_s.rgb * (emissive_boost * (0.65 + 0.45 * ndotl_eff)) * em_alpha;
				float peak = max(rgb.r, max(rgb.g, rgb.b));
				if (peak > 1.0) {
					rgb *= (1.0 - exp(-peak * 1.35)) / peak;
				}
			} else {
				rgb += em_s.rgb * emissive_boost * em_alpha;
			}
		}
		rgb = clamp(rgb, 0.0, 1.0);

		// 4. Oklab Palette Lock
		if (palette_lock_enabled && palette_count >= 2 && em_alpha <= 0.15 && tm_alpha <= 0.15) {
			vec3 lab = rgb_to_oklab(rgb);
			float best_dist2 = 1e9;
			vec3 best_rgb = rgb;
			int max_p = min(palette_count, 64);
			for (int i = 0; i < 64; i++) {
				if (i >= max_p) {
					break;
				}
				vec3 d = lab - palette_oklab[i];
				float dist2 = dot(d, d);
				if (dist2 < best_dist2) {
					best_dist2 = dist2;
					best_rgb = palette_rgb[i];
				}
			}
			rgb = best_rgb;
		}

		// 5. v1.6.0 U1: Unified Dynamic Point Lights + v1.7.0 C2 Searchlights (after Oklab ΔL=0 & Oklab Palette Lock, before clamp/X-Ray)
		//    v1.6.0 U3: Zero dynamic lights in EXPLORED static props (!fow_is_vis)
		//    Skipped when vpl_light_steps >= 2 (already folded pre-Oklab/emissive/Palette-Lock)
		if (!use_vpl && (u_point_light_count > 0 || u_searchlight_count > 0) && !(terrain_binding_enabled && terrain_fow_enabled && !fow_is_vis)) {
			vec3 dyn_light = vec3(0.0);
			if (u_point_light_count > 0) {
				float pt_dither = (shading_bands > 1) ? bayer4x4(hit_local_px) : 0.0;
				dyn_light += eval_unified_point_lights(vec3(hit_world_xy, hit_world_z_abs), n_world, shading_bands, pt_dither);
			}
			if (u_searchlight_count > 0) {
				dyn_light += eval_searchlights(vec3(hit_world_xy, hit_world_z_abs), n_world);
			}
			rgb += base_albedo * dyn_light * (1.0 - em_alpha);
			rgb = clamp(rgb, 0.0, 1.0);
		}

		if (hit_flash_amount > 0.0001) {
			rgb = mix(rgb, hit_flash_rgb, clamp(hit_flash_amount, 0.0, 1.0));
		}

		if (per_pixel_occluded) {
			rgb = mix(rgb * 0.55, terrain_xray_color, 0.55);
		} else if (terrain_occluded) {
			rgb *= vec3(0.55, 0.65, 0.78);
		}

		// v1.6.0 U3: EXPLORED cool tint (0.52x matching terrain, no discard) for static props
		if (terrain_binding_enabled && terrain_fow_enabled && eff_fow_exp && !fow_is_vis) {
			rgb = rgb * vec3(0.44, 0.51, 0.61);
		}

		if (!is_multimesh_swarm) {
			rgb *= v_modulate.rgb;
		}

		float out_a = 1.0;
		if (encode_xray_alpha_tag && (per_pixel_occluded || terrain_occluded || ghost_opacity < 0.999)) {
			out_a = 4.0 / 255.0;
		} else if (encode_batch_id_alpha) {
			int uid = clamp(unit_id_5b, 1, 30);
			out_a = float(uid * 8) / 255.0; // [8..240] within [8..247]; 255 reserved for LegacyPerSlice
		}
		COLOR = vec4(rgb, out_a);
	}
}
