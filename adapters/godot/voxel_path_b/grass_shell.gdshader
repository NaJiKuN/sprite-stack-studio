shader_type spatial;
render_mode unshaded, depth_draw_always, cull_back;

// VoxelStack Studio v1.3 -- 1-DC Terrain-Aligned 80x80 Quantized Shell Grass (4 Shells, EntityID = 0)
// - Vertices snap 1:1 to HeightMapTerrain's 8-vox vertices -> ZERO hill-crest chord dip!
// - Continuous per-column base `h_col = sample_terrain_h(floor(p_xy) + 0.5) + k` (`k in 1..4`, always >= 1 vox
//   above terrain!) eliminates BOTH slope contour step-jumps AND Z-fighting on 20 deg slopes.
// - Reacts to 1024^2 @ 1:1 `env_surf` (tank paths, helicopter radial downwash, crater mowing) + RG16F shadows
//   + <=32 Dynamic Battle Point Lights + 3-step palette-quantized meadow greens (`L_env in [0.22..0.52]`).

uniform sampler2D terrain_height_tex : filter_nearest;
uniform bool has_height_tex = false;
uniform vec4 terrain_grid_info = vec4(512.0, 512.0, 0.125, 128.0);
uniform float terrain_grid_d = 128.0;

uniform sampler2D env_surf_tex : filter_nearest;
uniform bool env_surf_enabled = false;
uniform vec4 env_window_params = vec4(-512.0, -512.0, 1024.0, -999.0);
uniform float env_time_sec = 0.0;

uniform sampler2D shadow_mask_tex : filter_nearest;
uniform vec3 cam_center_vs = vec3(0.0);
uniform vec3 cam_to_cam_vs = vec3(0.0, 0.7337, 0.6794);
uniform float cam_yaw_rad = 0.0;
uniform float elev_rad = 0.747;
uniform vec2 depth_range = vec2(-1536.0, 511.0);
uniform bool u_reversed_z = true;

uniform vec3 sun_dir_vr = vec3(0.4056, 0.4056, 0.8192);
uniform vec3 sun_color = vec3(1.0, 0.96, 0.88);
// v1.4.2 Road Suppression (splat.b > 0.35) & RG8 Fog of War gating!
uniform sampler2D splat_tex : filter_linear;
uniform bool has_splat_tex = false;
uniform sampler2D fow_tex : filter_linear;
uniform bool fow_enabled = false;
uniform vec4 fow_bounds = vec4(512.0, 512.0, 0.0009765625, 0.0009765625);
uniform vec3 ambient_color = vec3(0.35, 0.39, 0.46);
uniform float shadow_strength = 0.58;
uniform vec2 k_throw_world = vec2(-0.55, -0.55);
uniform vec4 shadow_uv_xform = vec4(0.002, 0.003, 0.5, 0.5);

uniform float grass_density = 0.65;
uniform vec2 grass_wind_dir = vec2(1.0, 0.3);
uniform float grass_zoom_fade = 1.0;
uniform vec2 patch_center_vs = vec2(0.0);
uniform float patch_half_size = 320.0;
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

varying vec3 v_world_vs;
varying flat float v_shell_k;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.53);
	return fract(p.x * p.y);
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
	if (!has_height_tex) return 0.0;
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

// Smooth deterministic biome meadow mask (groups grass into natural meadows rather than noisy salt-and-pepper)
float sample_meadow_mask(vec2 p) {
	vec2 g = p * 0.014;
	float v = 0.5 + 0.28 * sin(g.x * 1.3 + 0.5) * cos(g.y * 1.1 - 0.3)
		+ 0.22 * sin((g.x - g.y) * 0.85 + 1.4);
	return clamp(v, 0.0, 1.0);
}

void vertex() {
	float k = float(INSTANCE_ID + 1); // 1, 2, 3, 4 voxels above terrain!
	v_shell_k = k;
	vec3 base_gd = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 w_xy = vec2(base_gd.x, base_gd.z);
	float h_v = sample_terrain_h(w_xy);
	VERTEX.y = h_v + k;
	vec3 wp_gd = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_vs = vec3(wp_gd.x, wp_gd.z, wp_gd.y);
}

void fragment() {
	float edge_d = patch_half_size - max(abs(v_world_vs.x - patch_center_vs.x), abs(v_world_vs.y - patch_center_vs.y));
	float fade = clamp(edge_d / 32.0, 0.0, 1.0) * grass_zoom_fade;
	if (fade < 0.05) {
		discard;
	}

	vec2 col_i = floor(v_world_vs.xy);
	vec2 col_c = col_i + vec2(0.5);

	// v1.4.2 Road suppression (splat.b > 0.35) & RG8 FOW shroud culling
	if (has_splat_tex) {
		vec2 sp_uv = clamp((col_c + terrain_grid_info.xy) / max(vec2(1.0), terrain_grid_info.xy * 2.0), vec2(0.0), vec2(1.0));
		if (texture(splat_tex, sp_uv).b > 0.35) {
			discard;
		}
	}
	vec2 fow_rg = vec2(1.0, 1.0);
	if (fow_enabled) {
		vec2 f_uv = clamp((col_c + fow_bounds.xy) * fow_bounds.zw, vec2(0.0), vec2(1.0));
		fow_rg = texture(fow_tex, f_uv).rg;
		if (fow_rg.r < 0.25) {
			discard;
		}
	}
	bool fow_live_visible = (!fow_enabled) || (fow_rg.g > 0.75);

	float h_col = sample_terrain_h(col_c);
	float water_z = env_window_params.w;
	if (water_z > -900.0 && h_col <= water_z + 2.0) {
		discard;
	}

	// Slope filter (< 22 deg: tan(22 deg) ~ 0.404) & biome meadow mask
	float hx = (sample_terrain_h(col_c + vec2(2.0, 0.0)) - sample_terrain_h(col_c - vec2(2.0, 0.0))) * 0.25;
	float hy = (sample_terrain_h(col_c + vec2(0.0, 2.0)) - sample_terrain_h(col_c - vec2(0.0, 2.0))) * 0.25;
	if (hx * hx + hy * hy > 0.165) {
		discard;
	}
	float meadow = sample_meadow_mask(col_c);
	if (meadow < 0.34) {
		discard;
	}

	// Sample 1024^2 @ 1:1 toroidal env_surf (gated by fow_live_visible -> 0 hidden enemy grass bend maphack!)
	vec2 bend = vec2(0.0);
	if (env_surf_enabled && fow_live_visible) {
		ivec2 orig_i = ivec2(round(env_window_params.xy));
		int sz_i = int(round(env_window_params.z));
		ivec2 wi = ivec2(col_i);
		if (wi.x >= orig_i.x && wi.x < orig_i.x + sz_i && wi.y >= orig_i.y && wi.y < orig_i.y + sz_i) {
			vec4 surf = texelFetch(env_surf_tex, ivec2(wi.x & 1023, wi.y & 1023), 0);
			if (surf.b > 0.52 || surf.a > 0.60) {
				discard; // Tank tracks & blast craters cleanly mow grass!
			}
			bend = surf.rg * 2.0 - vec2(1.0);
		}
	}

	// Quantized horizontal wind + surface bend displacement locked to 1:1 art-pixel lattice!
	float ku = v_shell_k * 0.25;
	vec2 w_dir = normalize(grass_wind_dir + vec2(1e-4, 0.0));
	float gust_ph = sin(env_time_sec * 2.3 + dot(floor(col_i * 0.125), vec2(0.42, 0.29)));
	vec2 disp = round((ku * ku) * (w_dir * (1.1 + 0.9 * gust_ph) + bend * 3.2));
	vec2 blade_id = col_i - disp;

	// Art-Directed O(1) Brick-Staggered Clustered 3-5 px Grass Tufts inside self-contained 8x8 cells (0 TV static, 0 square grid rows!)
	// Odd rows stagger +4 vox in X (hexagonal organic spacing!) while tuft centers [2.5..5.5] & r<=2.25 stay 100% inside their cell!
	float row_idx = floor(blade_id.y * 0.125);
	float stag_x = mod(row_idx, 2.0) * 4.0;
	vec2 b_stag = vec2(blade_id.x + stag_x, blade_id.y);
	vec2 cell_id = floor(b_stag * 0.125);
	vec2 cell_loc = b_stag - cell_id * 8.0;
	float eff_cell_dens = clamp(grass_density * fade * smoothstep(0.36, 0.72, meadow), 0.0, 0.80);
	float r_cell = hash21(cell_id + vec2(13.7, 29.1));
	if (r_cell > eff_cell_dens) {
		discard; // Calm negative space between tufts so tactical units pop cleanly!
	}
	vec2 tuft_c = vec2(
		2.5 + hash21(cell_id + vec2(3.1, 1.7)) * 3.0,
		2.5 + hash21(cell_id + vec2(7.3, 5.9)) * 3.0
	);
	float r_base = 1.65 + 0.60 * hash21(cell_id + vec2(41.2, 11.4)); // 3..5 px wide clustered tuft!
	float dist_tuft = length(cell_loc - tuft_c);
	// Taper tuft silhouette inward as height shell k rises (wide 3-5 px root -> crisp 1-2 px crown)
	float r_lim = max(0.72, r_base * (1.0 - 0.23 * (v_shell_k - 1.0)));
	if (dist_tuft > r_lim) {
		discard;
	}
	float bend_mag = length(bend);
	float max_k = clamp(1.0 + floor((1.0 - dist_tuft / max(0.5, r_base)) * 3.1 + hash21(blade_id) * 0.85) - floor(bend_mag * 1.6), 1.0, 4.0);
	if (v_shell_k > max_k) {
		discard;
	}
	bool dry_reed_tuft = hash21(cell_id + vec2(53.1, 19.7)) > 0.88;

	// Exact continuous column DEPTH (`h_col + k >= h_col + 1.0` -> ZERO Z-fighting & ZERO contour jumps!)
	vec3 blade_world = vec3(col_c.x, col_c.y, h_col + v_shell_k);
	float d_cam = dot(blade_world - cam_center_vs, cam_to_cam_vs);
	float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
	DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

	if (entity_id_pass) {
		int d13_g = clamp(int(round(u_depth * 8190.0)) + 1, 1, 8191);
		ALBEDO = vec3(0.0, float(((d13_g >> 8) & 31) << 3) / 255.0, float(d13_g & 255) / 255.0);
	} else {
		// 3-step palette-quantized meadow greens (+12% subtle warm-ochre reed tufts) within L_env in [0.22..0.52]
		vec3 col_root = dry_reed_tuft ? vec3(0.26, 0.25, 0.16) : vec3(0.19, 0.29, 0.16);
		vec3 col_mid  = dry_reed_tuft ? vec3(0.36, 0.35, 0.20) : vec3(0.27, 0.40, 0.20);
		vec3 col_tip  = dry_reed_tuft ? vec3(0.45, 0.43, 0.23) : vec3(0.37, 0.50, 0.24);
		vec3 base_col = (v_shell_k <= 1.5) ? col_root : ((v_shell_k <= 2.5) ? col_mid : col_tip);

		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		float sin_e = max(0.15, sin(elev_rad));
		float shadow_mul = 1.0;
		float contact_ao = 0.0;
		{
			vec2 g_proj = blade_world.xy + blade_world.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				bool sun_bit = (sh.r >= 0.75);
				if (sun_bit && shadow_strength > 0.001 && (sh.g < 0.5 || blade_world.z < sh.g - 1.0)) {
					shadow_mul = 1.0 - shadow_strength;
				}
				contact_ao = clamp(sh.r - (sun_bit ? 1.0 : 0.0), 0.0, 0.48);
			}
		}
		float ao_mul = 1.0 - contact_ao;

		// Shared <=32 Dynamic Battle Point Lights + 2D Amanatides-Woo DDA Hero PointLights (<=8 scene, <=4/px!)
		float dither_px = bayer4x4(ivec2(col_i));
		vec3 pt_light = vec3(0.0);
		int plc = clamp(point_light_count, 0, 32);
		int hsc = clamp(hero_shadow_count, 0, plc);
		int hero_dda_used = 0;
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - blade_world;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float h_vis = 1.0;
				if (li < hsc && has_hero_blocker) {
					if (d_w.z <= -1.5) {
						h_vis = 0.0;
					} else if (hero_dda_used < 4) {
						h_vis = trace_hero_point_shadow(blade_world, vec3(0.0, 0.0, 1.0), pl_pr.xyz);
						hero_dda_used += 1;
					}
				}
				if (h_vis > 0.01) {
					float att = clamp(1.0 - sqrt(dist2) / rad, 0.0, 1.0);
					att = att * att;
					float p_term = quantize_light_scalar(att * 0.65 * h_vis, shading_bands, dither_px);
					vec4 pl_ci = point_lights_col_i[li];
					pt_light += pl_ci.rgb * (pl_ci.a * p_term);
				}
			}
		}

		float sun_step_raw = (v_shell_k >= 3.0) ? 0.92 : ((v_shell_k >= 2.0) ? 0.78 : 0.64);
		float sun_step = quantize_light_scalar(sun_step_raw, shading_bands, dither_px);
		vec3 lit = base_col * (ambient_color + sun_color * sun_step * shadow_mul + pt_light) * ao_mul;
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp((sun_step * shadow_mul + pt_lum * 0.85) * ao_mul, 0.0, 1.0);
		vec3 g_out = clamp(apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength), 0.0, 1.0);
		if (fow_enabled) {
			float vis_step = step(0.25 + dither_px * 0.45, fow_rg.g);
			g_out *= mix(0.42, 1.0, vis_step);
		}
		ALBEDO = g_out;
	}
}
