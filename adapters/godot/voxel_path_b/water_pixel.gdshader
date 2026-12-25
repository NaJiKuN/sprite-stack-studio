shader_type spatial;
render_mode unshaded, depth_draw_always, cull_back;

// VoxelStack Studio v1.3 -- Strictly Opaque 1:1 Pixel-Voxel Water Shader & Layer-2 WaterEntityIDMirror
// - ZERO alpha blending (stays in Forward+ Depth Prepass; analytical shallow-seabed tint inside shader!).
// - Exact 1:1 bank edge via manual bilinear `sample_terrain_h(floor(p) + 0.5) < water_level_z` gated by
//   1:1 `env_surf.a` wet_mask inside the 960x960 domain, falling back to `terrain_rg.g` outside (0 Yaw=45 deg loss!).
// - Palette-quantized 4-band depth absorption + Bayer 4x4 transitions + 1px animated shoreline foam.
// - Wave-refracted 8/9 upside-down reflection (`(SCREEN_UV.x, 1.0 - SCREEN_UV.y) + round(grad_h * amp) * px`)
//   + RG16F shadows + <=32 Dynamic Battle Point Lights.
// - Layer-2 `entity_id_pass = true` writes `EntityID = 0` + exact water DEPTH -> 0 underwater ghost outline!

uniform sampler2D terrain_height_tex : filter_nearest;
uniform bool has_height_tex = false;
uniform vec4 terrain_grid_info = vec4(512.0, 512.0, 0.125, 128.0);
uniform float terrain_grid_d = 128.0;

uniform sampler2D env_surf_tex : filter_nearest;
uniform bool env_surf_enabled = false;
uniform sampler2D env_wave_tex : filter_nearest;
uniform bool env_wave_enabled = false;
uniform vec4 env_window_params = vec4(-512.0, -512.0, 1024.0, 0.0); // origin_x, origin_y, size_vox, water_level_z
uniform float env_time_sec = 0.0;

uniform sampler2D water_reflection_tex : filter_nearest;
uniform bool reflections_enabled = false;
uniform sampler2D shadow_mask_tex : filter_nearest;

uniform vec3 cam_center_vs = vec3(0.0);
uniform vec3 cam_to_cam_vs = vec3(0.0, 0.7337, 0.6794);
uniform vec2 depth_range = vec2(-2048.0, 1023.0);
uniform float cam_yaw_rad = 0.0;
uniform float elev_rad = 0.747;
uniform vec3 sun_dir_vr = vec3(0.4056, 0.4056, 0.8192);
uniform vec3 sun_color = vec3(1.0, 0.96, 0.88);
uniform vec3 ambient_color = vec3(0.35, 0.39, 0.46);
uniform float shadow_strength = 0.58;
uniform vec2 k_throw_world = vec2(-0.55, -0.55);
uniform vec4 shadow_uv_xform = vec4(0.002, 0.003, 0.5, 0.5);
uniform bool entity_id_pass = false;

uniform int shading_bands = 5;
uniform float hue_shift_strength = 0.0;
uniform int point_light_count = 0;
uniform int hero_shadow_count = 0;
uniform bool has_hero_blocker = false;
uniform sampler2D hero_blocker_tex : filter_nearest;
uniform vec4 hero_blocker_params = vec4(-384.0, -384.0, 0.33333333, 256.0);
uniform vec4 point_lights_pos_r[32];
uniform vec4 point_lights_col_i[32];

// v1.4.2 RG8 Fog of War + O(1) BUILD_GRID + <=32 Decals on water!
uniform sampler2D fow_tex : filter_linear;
uniform bool fow_enabled = false;
uniform vec4 fow_bounds = vec4(512.0, 512.0, 0.0009765625, 0.0009765625);
uniform bool build_grid_enabled = false;
uniform vec4 build_grid_rect = vec4(0.0, 0.0, 16.0, 1.0);
uniform ivec2 build_grid_dims = ivec2(0, 0);
uniform uvec4 build_grid_valid_mask = uvec4(0u);
uniform int decal_count = 0;
uniform vec4 decal_pos_rt[32];
uniform vec4 decal_col_p[32];

varying vec3 v_world_vs;

float eval_shac_occ(vec2 uv, float z_recv) {
	vec2 sh = texture(shadow_mask_tex, clamp(uv, vec2(0.0), vec2(1.0))).rg;
	return (sh.r >= 0.75 && z_recv < sh.g - 0.15) ? 1.0 : 0.0;
}

float bayer4x4(ivec2 px) {
	int idx = ((px.y & 3) << 2) | (px.x & 3);
	const int M[16] = int[16](
		0, 8, 2, 10,
		12, 4, 14, 6,
		3, 11, 1, 9,
		15, 7, 13, 5
	);
	return (float(M[idx]) + 0.5) / 16.0;
}

float quantize_light_scalar(float v, int bands, float dither) {
	if (bands <= 1) return v;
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

float sample_terrain_h(vec2 w_xy) {
	if (!has_height_tex) return -6.0;
	vec2 max_f = vec2(terrain_grid_info.w - 1e-4, terrain_grid_d - 1e-4);
	vec2 f = clamp((w_xy + terrain_grid_info.xy) * terrain_grid_info.z, vec2(0.0), max_f);
	ivec2 i0 = ivec2(floor(f));
	ivec2 i1 = min(i0 + ivec2(1), ivec2(int(terrain_grid_info.w), int(terrain_grid_d)));
	vec2 t = f - vec2(i0);
	float h00 = texelFetch(terrain_height_tex, i0, 0).r;
	float h10 = texelFetch(terrain_height_tex, ivec2(i1.x, i0.y), 0).r;
	float h01 = texelFetch(terrain_height_tex, ivec2(i0.x, i1.y), 0).r;
	float h11 = texelFetch(terrain_height_tex, i1, 0).r;
	return mix(mix(h00, h10, t.x), mix(h01, h11, t.x), t.y);
}

float sample_terrain_wet_basin(vec2 w_xy) {
	if (!has_height_tex) return 1.0;
	vec2 f = clamp((w_xy + terrain_grid_info.xy) * terrain_grid_info.z, vec2(0.0), vec2(terrain_grid_info.w, terrain_grid_d));
	return texelFetch(terrain_height_tex, ivec2(round(f)), 0).g;
}

void vertex() {
	vec3 wp_gd = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_vs = vec3(wp_gd.x, wp_gd.z, wp_gd.y);
}

void fragment() {
	float water_z = env_window_params.w;
	vec2 p_vox = floor(v_world_vs.xy) + vec2(0.5);
	float h_terr = sample_terrain_h(p_vox);
	if (h_terr >= water_z - 0.05) {
		discard;
	}

	ivec2 orig_i = ivec2(round(env_window_params.xy));
	int sz_i = int(round(env_window_params.z));
	ivec2 wi = ivec2(floor(v_world_vs.xy));
	// Usable inner 960x960 domain (inside 16-texel = 32-vox sponge border); outer falls back to full-map terrain_rg.g!
	bool in_inner = env_surf_enabled
		&& (wi.x >= orig_i.x + 32 && wi.x < orig_i.x + sz_i - 32
		&& wi.y >= orig_i.y + 32 && wi.y < orig_i.y + sz_i - 32);

	bool is_wet = false;
	if (in_inner) {
		ivec2 tc = ivec2(wi.x & 1023, wi.y & 1023);
		float a_c = texelFetch(env_surf_tex, tc, 0).a;
		if (a_c >= 0.5) {
			is_wet = true;
		} else {
			// Check 4-neighbors at exact 1:1 bank boundary so shoreline never staircases on 2x2 cells!
			float a_n = max(
				max(texelFetch(env_surf_tex, ivec2((wi.x + 1) & 1023, wi.y & 1023), 0).a,
					texelFetch(env_surf_tex, ivec2((wi.x - 1) & 1023, wi.y & 1023), 0).a),
				max(texelFetch(env_surf_tex, ivec2(wi.x & 1023, (wi.y + 1) & 1023), 0).a,
					texelFetch(env_surf_tex, ivec2(wi.x & 1023, (wi.y - 1) & 1023), 0).a)
			);
			is_wet = (a_n >= 0.5) && (sample_terrain_wet_basin(p_vox) > 0.5);
		}
	} else {
		is_wet = sample_terrain_wet_basin(p_vox) > 0.5;
	}

	if (!is_wet) {
		discard;
	}

	if (entity_id_pass) {
		// WaterEntityIDMirror: writes EntityID = 0 + 13-bit depth in (G[3..7], B[0..7])!
		float d_cam_w = dot(vec3(v_world_vs.xy, water_z) - cam_center_vs, cam_to_cam_vs);
		float u_d_w = clamp((depth_range.y - d_cam_w) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		int d13_w = clamp(int(round(u_d_w * 8190.0)) + 1, 1, 8191);
		ALBEDO = vec3(0.0, float(((d13_w >> 8) & 31) << 3) / 255.0, float(d13_w & 255) / 255.0);
	} else {
		// World-voxel-locked Bayer 4x4 eliminates screen-door dither boiling on river depth & foam during camera pan!
		float dither_px = bayer4x4(wi);

		vec2 fow_rg = vec2(1.0, 1.0);
		bool fow_unexplored = false;
		if (fow_enabled) {
			vec2 f_uv = clamp((v_world_vs.xy + fow_bounds.xy) * fow_bounds.zw, vec2(0.0), vec2(1.0));
			fow_rg = texture(fow_tex, f_uv).rg;
			fow_unexplored = (fow_rg.r < 0.05 + dither_px * 0.45);
		}
		if (fow_unexplored) {
			ALBEDO = vec3(0.02, 0.025, 0.035);
		} else {
		bool fow_live_visible = (!fow_enabled) || (fow_rg.g > 0.75);

		float depth = max(0.0, water_z - h_terr);

		// Sample live 512^2 @ 2vox wave height & gradient (gated by fow_live_visible -> 0 FOW ripple leak!)
		float h_wave = 0.0;
		vec2 grad_h = vec2(0.0);
		if (in_inner && env_wave_enabled && fow_live_visible) {
			ivec2 wc = ivec2((wi.x >> 1) & 511, (wi.y >> 1) & 511);
			h_wave = texelFetch(env_wave_tex, wc, 0).r;
			float h_r = texelFetch(env_wave_tex, ivec2((wc.x + 1) & 511, wc.y), 0).r;
			float h_u = texelFetch(env_wave_tex, ivec2(wc.x, (wc.y + 1) & 511), 0).r;
			grad_h = vec2(h_r - h_wave, h_u - h_wave);
		}
		// Subtle pixel-quantized ambient ripple so calm rivers read alive without smooth 3D noise
		float amb_rip = sin(floor(p_vox.x * 0.5) * 0.55 + env_time_sec * 2.1) * cos(floor(p_vox.y * 0.5) * 0.45 - env_time_sec * 1.4);
		grad_h += vec2(amb_rip * 0.06, -amb_rip * 0.04);

		// Palette-quantized 4-band depth absorption (restrained tactical L_env in [0.22..0.52], zero smooth 3D gradients!)
		float d_norm = clamp(depth / 7.5 + h_wave * 0.08, 0.0, 1.0);
		float d_step = floor(d_norm * 3.0 + (dither_px - 0.5) * 0.55);
		vec3 col_shallow = vec3(0.32, 0.48, 0.46); // Analytical sandy-teal shallow seabed blend
		vec3 col_mid1 = vec3(0.20, 0.39, 0.44);
		vec3 col_mid2 = vec3(0.14, 0.30, 0.38);
		vec3 col_deep = vec3(0.10, 0.22, 0.32);
		vec3 base_col = (d_step < 0.5) ? col_shallow : ((d_step < 1.5) ? col_mid1 : ((d_step < 2.5) ? col_mid2 : col_deep));

		// Crisp 1px animated shoreline foam & wave crest glint
		float foam_w = 1.65 + 0.45 * sin(env_time_sec * 2.8 + p_vox.x * 0.32 + p_vox.y * 0.27);
		bool is_foam = (depth < foam_w) && (dither_px < 0.72 || depth < 0.85);
		if (is_foam || abs(h_wave) > 0.75) {
			base_col = mix(base_col, vec3(0.56, 0.65, 0.68), is_foam ? 0.68 : 0.45);
		}

		// Unified lighting: perturbed water normal + RG16F shadows + stepped specular glint + <=32 PointLights
		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		float sin_e = max(0.15, sin(elev_rad));
		vec3 n_w = normalize(vec3(-grad_h.x * 0.55, -grad_h.y * 0.55, 1.0));
		vec3 n_vr = normalize(vec3(c_cam * n_w.x - s_cam * n_w.y, s_cam * n_w.x + c_cam * n_w.y, n_w.z));
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		vec3 view_vr = normalize(vec3(0.0, cos(elev_rad), sin_e));
		vec3 half_v = normalize(sun_dir_vr + view_vr);
		float spec_raw = pow(max(0.0, dot(n_vr, half_v)), 28.0) * 0.65;
		float spec_q = step(0.28, spec_raw) * 0.24; // Crisp pixel-art water glint!

		float texel_world = max(0.25, abs(dFdx(dot(v_world_vs.xy, vec2(c_cam, -s_cam)))));
		float shadow_mul = 1.0;
		float caustic_shd = 1.0;
		if (shadow_strength > 0.001) {
			float z_recv = water_z;
			vec2 g_proj = v_world_vs.xy + z_recv * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh0 = texture(shadow_mask_tex, s_uv).rg;
				float occ0 = (sh0.r >= 0.75 && z_recv < sh0.g - 0.15) ? 1.0 : 0.0;
				float occ_eff = occ0;
				float zoom_pen = clamp((1.0 / texel_world - 0.70) / 0.20, 0.0, 1.0);
				if (zoom_pen > 0.001) {
					vec2 st = shadow_uv_xform.xy * max(1.0, round(texel_world));
					vec2 shL = texture(shadow_mask_tex, clamp(s_uv + vec2(-st.x, 0.0), vec2(0.0), vec2(1.0))).rg;
					vec2 shR = texture(shadow_mask_tex, clamp(s_uv + vec2(+st.x, 0.0), vec2(0.0), vec2(1.0))).rg;
					vec2 shU = texture(shadow_mask_tex, clamp(s_uv + vec2(0.0, +st.y), vec2(0.0), vec2(1.0))).rg;
					vec2 shD = texture(shadow_mask_tex, clamp(s_uv + vec2(0.0, -st.y), vec2(0.0), vec2(1.0))).rg;
					float h_gap = max(0.0, max(sh0.g, max(max(shL.g, shR.g), max(shU.g, shD.g))) - z_recv);
					if (h_gap > 14.0) {
						float r_pen = clamp((h_gap - 14.0) * 0.032 / max(0.35, sun_dir_vr.z), 0.0, 2.5);
						vec2 step_c = st * r_pen;
						float occ_sum = occ0
							+ eval_shac_occ(s_uv + vec2(-step_c.x, 0.0), z_recv)
							+ eval_shac_occ(s_uv + vec2(+step_c.x, 0.0), z_recv)
							+ eval_shac_occ(s_uv + vec2(0.0, +step_c.y), z_recv)
							+ eval_shac_occ(s_uv + vec2(0.0, -step_c.y), z_recv);
						float f_occ;
						if (r_pen > 1.25) {
							vec2 step_d = step_c * 0.70710678;
							occ_sum += eval_shac_occ(s_uv + vec2(-step_d.x, -step_d.y), z_recv)
								+ eval_shac_occ(s_uv + vec2(+step_d.x, -step_d.y), z_recv)
								+ eval_shac_occ(s_uv + vec2(-step_d.x, +step_d.y), z_recv)
								+ eval_shac_occ(s_uv + vec2(+step_d.x, +step_d.y), z_recv);
							f_occ = occ_sum / 9.0;
						} else {
							f_occ = occ_sum / 5.0;
						}
						float pen_vis = (f_occ >= 0.99) ? 1.0 : ((f_occ <= 0.01) ? 0.0 : clamp(floor(2.0 * f_occ + dither_px) * 0.5, 0.0, 1.0));
						occ_eff = mix(occ0, pen_vis, zoom_pen);
					}
				}
				shadow_mul = 1.0 - shadow_strength * occ_eff;
				caustic_shd = clamp(1.0 - occ_eff, 0.0, 1.0);
			}
		}

		// #3 World-Locked 6 FPS Shallow Caustics (shallow-depth gated, shadow-protected, +0 DC)
		float caustic_depth = smoothstep(0.15, 0.65, depth) * (1.0 - smoothstep(2.4, 4.8, depth));
		if (!is_foam && caustic_depth > 0.02 && caustic_shd > 0.01 && ndotl > 0.05 && fow_live_visible) {
			float t_c6 = floor(env_time_sec * 6.0) / 6.0;
			vec2 cp = floor(v_world_vs.xy);
			float w1 = abs(sin(cp.x * 0.42 + cp.y * 0.31 + t_c6 * 2.4) + cos(cp.y * 0.48 - cp.x * 0.23 - t_c6 * 1.9));
			float w2 = abs(cos(cp.x * 0.33 - cp.y * 0.44 + t_c6 * 1.7) + sin(cp.x * 0.27 + cp.y * 0.39 - t_c6 * 2.2));
			float ridge = max(1.0 - smoothstep(0.0, 0.28, w1), 1.0 - smoothstep(0.0, 0.28, w2));
			float c_cell = step(0.45, ridge);
			float c_amt = c_cell * caustic_depth * caustic_shd * ndotl * 0.22;
			base_col = mix(base_col, vec3(0.62, 0.86, 0.84), c_amt);
		}

		float ndotl_q = quantize_light_scalar(ndotl, max(3, shading_bands), dither_px);
		vec3 pt_light = vec3(0.0);
		vec3 water_world = vec3(v_world_vs.xy, water_z);
		int plc = clamp(point_light_count, 0, 32);
		int hsc = clamp(hero_shadow_count, 0, plc);
		int hero_dda_used = 0;
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - water_world;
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
						h_vis = trace_hero_point_shadow(water_world, n_w, pl_pr.xyz);
						hero_dda_used += 1;
					}
				}
				if (h_vis > 0.01) {
					float att = clamp(1.0 - dist / rad, 0.0, 1.0);
					att = att * att;
					float p_term = quantize_light_scalar(att * (0.30 + 0.70 * l_dot) * h_vis, max(3, shading_bands), dither_px);
					vec4 pl_ci = point_lights_col_i[li];
					pt_light += pl_ci.rgb * (pl_ci.a * p_term * 0.85);
				}
			}
		}

		vec3 lit = base_col * (ambient_color + sun_color * (0.48 + 0.58 * ndotl_q) * shadow_mul + pt_light) + sun_color * (spec_q * shadow_mul);
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp(ndotl_q * shadow_mul + pt_lum * 0.85, 0.0, 1.0);
		lit = apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength);

		// 8/9 Wave-Refracted Upside-Down Reflection gated by fow_live_visible -> 0 FOW enemy reflection leak!
		if (reflections_enabled && fow_live_visible) {
			vec2 refl_sz = vec2(max(ivec2(1), textureSize(water_reflection_tex, 0)));
			vec2 refl_off_px = round(grad_h * 5.5); // Integer art-pixel wave refraction (0 sub-pixel blur!)
			vec2 refl_uv = clamp(vec2(SCREEN_UV.x, 1.0 - SCREEN_UV.y) + refl_off_px / refl_sz, vec2(0.0), vec2(1.0));
			vec4 refl = texture(water_reflection_tex, refl_uv);
			if (refl.a > 0.05) {
				float fresnel_q = (d_step >= 1.5) ? 0.64 : 0.52;
				vec3 tinted_refl = mix(refl.rgb, refl.rgb * vec3(0.80, 0.92, 0.98), 0.28);
				lit = mix(lit, tinted_refl, fresnel_q * refl.a);
			}
		}
		if (fow_enabled) {
			float vis_step = step(0.25 + dither_px * 0.45, fow_rg.g);
			lit *= mix(0.42, 1.0, vis_step);
		}
		if (build_grid_enabled && build_grid_dims.x > 0 && build_grid_dims.y > 0) {
			vec2 rel_bg = v_world_vs.xy - build_grid_rect.xy;
			float csz = max(2.0, build_grid_rect.z);
			ivec2 gc = ivec2(floor(rel_bg / csz));
			if (gc.x >= 0 && gc.x < build_grid_dims.x && gc.y >= 0 && gc.y < build_grid_dims.y) {
				int bit_idx = gc.y * build_grid_dims.x + gc.x;
				if (bit_idx >= 0 && bit_idx < 128) {
					int w_idx = bit_idx >> 5;
					uint w_val = (w_idx == 0) ? build_grid_valid_mask.x : ((w_idx == 1) ? build_grid_valid_mask.y : ((w_idx == 2) ? build_grid_valid_mask.z : build_grid_valid_mask.w));
					bool cell_ok = ((w_val >> uint(bit_idx & 31)) & 1u) != 0u;
					vec2 cell_local = rel_bg - vec2(gc) * csz;
					bool on_border = (cell_local.x < 1.2 || cell_local.y < 1.2 || cell_local.x > csz - 1.2 || cell_local.y > csz - 1.2);
					vec3 gcol = cell_ok ? vec3(0.18, 0.94, 0.42) : vec3(0.96, 0.22, 0.18);
					lit = mix(lit, gcol, on_border ? 0.85 : 0.28);
				}
			}
		}
		int dc = clamp(decal_count, 0, 32);
		for (int di = 0; di < dc; di++) {
			vec4 dpr = decal_pos_rt[di];
			float dist = length(v_world_vs.xy - dpr.xy);
			float r = max(2.0, dpr.z);
			if (dist > r + 2.0) continue;
			vec4 dcp = decal_col_p[di];
			if (abs(dist - r) <= 1.25) {
				lit = mix(lit, dcp.rgb, 0.82 * clamp(dcp.a, 0.0, 1.0));
			}
		}
		ALBEDO = clamp(lit, 0.0, 1.0);
		}
	}
}
