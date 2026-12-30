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

varying vec2 v_local_px;
varying vec4 v_modulate;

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

void vertex() {
	v_local_px = VERTEX;
	v_modulate = COLOR;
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
	vec3 eff_unit_world = unit_world_pos;
	float cy_t = cy;
	float sy_t = sy;
	int step_stride = max(1, z_stride);
	bool static_ray = (wave_amp <= 0.001 && ripple_amp <= 0.001 && dot(slice_shear_xy, slice_shear_xy) <= 1e-8);

	// Per -1 Z step delta in slice-local pixel space for safe tight-box ray-AABB skipping
	vec2 d_screen_per_down_z = vec2(0.0, native_eff_step);
	if (shadow_only_pass) {
		float sh_wx_d = -z_phys_step * shadow_k.x;
		float sh_wy_d = -z_phys_step * shadow_k.y;
		float sh_rx_d = sh_wx_d * cy - sh_wy_d * sy;
		float sh_ry_d = sh_wx_d * sy + sh_wy_d * cy;
		d_screen_per_down_z = vec2(sh_rx_d, sh_ry_d * safe_squash);
	}
	vec2 d_rel = vec2(d_screen_per_down_z.x, d_screen_per_down_z.y / safe_squash);
	// Since draw_y moves by +d_screen_per_down_z, rel = v_local_px - draw moves by -d_rel
	vec2 d_local = vec2(ca * (-d_rel.x) + sa * (-d_rel.y), -sa * (-d_rel.x) + ca * (-d_rel.y)) * inv_sr;

	bool hit = false;
	ivec2 hit_atlas_px = ivec2(0);
	ivec2 hit_local_px = ivec2(0);
	int hit_local_z = 0;

	int z = z_hi;
	int guard = 0;
	while (z >= z_lo && guard < 512) {
		guard += 1;
		int local_z = z - eff_z_offset;
		int aidx = clamp(frame_idx * slices_per_frame + local_z, 0, lut_count - 1);
		vec4 lut = texelFetch(slice_lut_tex, ivec2(aidx, 0), 0);
		ivec2 src_xy = unpack_12b(lut.r);
		ivec2 tr_xy = unpack_12b(lut.g);
		ivec2 tr_wh = unpack_12b(lut.b);
		ivec2 run_meta = unpack_12b(lut.a);
		int run_len = max(1, run_meta.x);
		bool is_empty = (run_meta.y != 0) || (tr_wh.x <= 0) || (tr_wh.y <= 0);

		// Safe Z-Run Skip on empty slices unconditionally
		if (is_empty) {
			z -= run_len;
			continue;
		}

		vec2 kin = static_ray ? vec2(0.0) : compute_kinetic_off(z);
		float draw_x;
		float draw_y;
		if (shadow_only_pass) {
			float z_phys = float(z) * z_phys_step;
			float sh_wx = part_world_xy.x + z_phys * shadow_k.x;
			float sh_wy = part_world_xy.y + z_phys * shadow_k.y;
			float sh_rx = sh_wx * cy - sh_wy * sy + kin.x;
			float sh_ry = sh_wx * sy + sh_wy * cy + kin.y / max(0.1, safe_squash);
			draw_x = sh_rx;
			draw_y = sh_ry * safe_squash;
		} else {
			float z_y = float(z) * native_eff_step;
			draw_x = part_rx_ry.x + kin.x;
			draw_y = part_rx_ry.y * safe_squash + kin.y - z_y;
		}

		vec2 rel = vec2(v_local_px.x - draw_x, (v_local_px.y - draw_y) / safe_squash);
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
				break;
			}
			z -= step_stride;
		} else if (static_ray && run_len > 1) {
			// Safe tight-box ray-AABB skip: slices in run share identical tight rect
			vec2 bmin = vec2(tr_xy) - vec2(0.5);
			vec2 bmax = vec2(tr_xy + tr_wh) + vec2(0.5);
			float t_enter = ray_aabb_enter_steps(uv_px, d_local, bmin, bmax);
			int safe_skip = (t_enter < 0.0) ? run_len : max(1, min(run_len, int(floor(t_enter))));
			z -= safe_skip;
		} else {
			z -= step_stride;
		}
	}

	if (!hit) {
		discard;
	}

	float hit_world_z = float(hit_local_z + eff_z_offset) * z_phys_step;
	bool terrain_occluded = (!shadow_only_pass && terrain_occlude_z_vox > 0.001 && hit_world_z < terrain_occlude_z_vox);

	if (!shadow_only_pass) {
		// Foreground cliff occlusion (zero cost/change when terrain_occlude_z_vox == 0.0)
		if (terrain_occluded) {
			if (terrain_occlusion_alpha <= 0.01 || bayer4x4(ivec2(floor(v_local_px))) >= clamp(terrain_occlusion_alpha, 0.0, 1.0)) {
				discard;
			}
		}

		// v1.5.5: Pusher BODY dithered cutout window (reads unit standing behind tall stacks)
		if (pusher_cutout_enabled) {
			float slice_lift = float(hit_local_z + eff_z_offset) * native_eff_step;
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
		float ndotl_eff = 0.5;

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

			if (hue_shift_strength > 0.001 || shading_bands > 1) {
				if (shading_bands > 1) {
					float dither_px = bayer4x4(hit_local_px);
					ndotl = quantize_light_scalar(ndotl, shading_bands, dither_px);
				}
			}
			ndotl_eff = ndotl;
			float rim = max(0.0, 1.0 - abs(n_unit.z)) * 0.08;
			float sun_mul = 0.68 + 0.56 * ndotl + rim;
			float final_mul = sun_mul * (1.0 - em_alpha) + em_alpha;
			rgb *= final_mul;
		}

		// 2b. Opt-in Linear Oklab ΔL=0 Hue-Shift
		if (hue_shift_strength > 0.001 || shading_bands > 1) {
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
			rgb += em_s.rgb * emissive_boost * em_alpha;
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

		// 5. v1.6.0 U1: Unified Dynamic Point Lights (after Oklab ΔL=0 & Oklab Palette Lock, before clamp/X-Ray)
		if (u_point_light_count > 0) {
			float rx_hit = v_local_px.x * safe_uws;
			float ry_hit = (v_local_px.y + float(hit_local_z + eff_z_offset) * native_eff_step) * safe_uws / safe_squash;
			vec2 hit_world_xy = eff_unit_world.xy + vec2(rx_hit * cy_t + ry_hit * sy_t, -rx_hit * sy_t + ry_hit * cy_t);
			float hit_world_z_abs = eff_unit_world.z + float(hit_local_z + eff_z_offset) * z_phys_step * safe_uws;
			float pt_dither = (shading_bands > 1) ? bayer4x4(hit_local_px) : 0.0;
			vec3 pt_light = eval_unified_point_lights(vec3(hit_world_xy, hit_world_z_abs), n_world, shading_bands, pt_dither);
			rgb += base_albedo * pt_light * (1.0 - em_alpha);
			rgb = clamp(rgb, 0.0, 1.0);
		}

		if (terrain_occluded) {
			rgb *= vec3(0.55, 0.65, 0.78);
		}

		if (!is_multimesh_swarm) {
			rgb *= v_modulate.rgb;
		}

		float out_a = 1.0;
		if (encode_batch_id_alpha) {
			int uid = clamp(unit_id_5b, 1, 30);
			out_a = float(uid * 8) / 255.0; // [8..240] within [8..247]; 255 reserved for LegacyPerSlice
		}
		COLOR = vec4(rgb, out_a);
	}
}
