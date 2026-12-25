shader_type spatial;
render_mode unshaded, depth_draw_always, cull_back;

// VoxelStack Studio v1.3 — Vulkan-Safe RG32F GPU-Displaced HeightMap Terrain Shader
// - Uses `filter_nearest` on `terrain_height_tex` (RG32F) + manual 4-tap bilinear `R` interpolation
//   (100% Vulkan 1.4 compliant, zero half-texel drift, identical vertex height in EntityID pass!).
// - Reads `1024^2 @ 1:1` toroidal `env_surf_tex` (RGBA8) for crisp 1-voxel sand ruts, blast scorch,
//   wet shoreline darkening, and wind-blown sand drift.
// - Unified AO-Safe Quantized Lightfield + <=32 Dynamic Battle Point Lights (R_z(+cam_yaw)).

uniform sampler2D shadow_mask_tex : filter_nearest;
uniform sampler2D terrain_height_tex : filter_nearest;
uniform bool has_height_tex = false;
uniform vec4 terrain_grid_info = vec4(512.0, 512.0, 0.125, 128.0); // half_w, half_d, inv_cell, grid_w-1
uniform float terrain_grid_d = 128.0; // grid_d - 1
uniform float clipmap_inner_half = 0.0; // >0 enables 2-Tier Clipmap outer river-chord protection strictly outside seam!

uniform sampler2D env_surf_tex : filter_nearest;
uniform bool env_surf_enabled = false;
uniform vec4 env_window_params = vec4(-512.0, -512.0, 1024.0, -999.0); // origin_x, origin_y, size_vox, water_level_z
uniform float env_time_sec = 0.0;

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
uniform bool entity_id_pass = false;

uniform int shading_bands = 0;
uniform float hue_shift_strength = 0.0;
uniform int point_light_count = 0;
uniform int hero_shadow_count = 0;
uniform bool has_hero_blocker = false;
uniform sampler2D hero_blocker_tex : filter_nearest;
uniform vec4 hero_blocker_params = vec4(-384.0, -384.0, 0.33333333, 256.0);
uniform vec4 point_lights_pos_r[32];
uniform vec4 point_lights_col_i[32];

// v1.4.2 Multi-Biome Splatmap (has_splat_tex=false keeps legacy desert 100% bit-identical!)
uniform sampler2D splat_tex : filter_linear;
uniform bool has_splat_tex = false;
uniform vec3 biome_c0 = vec3(0.62, 0.52, 0.37);
uniform vec3 biome_c1 = vec3(0.32, 0.44, 0.24);
uniform vec3 biome_c2 = vec3(0.28, 0.29, 0.31);
uniform vec3 biome_c3 = vec3(0.44, 0.41, 0.37);

// v1.4.2 Maphack-Proof 128x128 RG8 Fog of War (R=explored, G=visible <= R -> 0 bilinear explored halo!)
uniform sampler2D fow_tex : filter_linear;
uniform bool fow_enabled = false;
uniform vec4 fow_bounds = vec4(512.0, 512.0, 0.0009765625, 0.0009765625); // half_w, half_d, 1/(2*hw), 1/(2*hd)

// v1.4.2 O(1) 128-bit BUILD_GRID (up to 11x11 per-cell green/red coloring in ZERO loops!)
uniform bool build_grid_enabled = false;
uniform vec4 build_grid_rect = vec4(0.0, 0.0, 16.0, 1.0); // origin_x, origin_y, cell_vox, unused
uniform ivec2 build_grid_dims = ivec2(0, 0);               // cols, rows
uniform uvec4 build_grid_valid_mask = uvec4(0u);         // 128 valid/blocked cell bits

// v1.4.2 <=32 Hill-Conforming 1:1 Tactical Ground Decals (0=SELECTION_RING, 1=RANGE_CIRCLE, 2=MOVE_MARKER)
uniform int decal_count = 0;
uniform vec4 decal_pos_rt[32];  // xy = world_vs, z = radius_vox, w = type (0,1,2)
uniform vec4 decal_col_p[32];   // rgb = color, a = pulse/alpha

varying vec3 v_world_vs;
varying vec3 v_normal_vs;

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

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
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

// Vulkan-compliant manual 4-tap bilinear R interpolation matching HeightMapTerrain.sample_height() bit-for-bit!
float sample_terrain_h(vec2 w_xy) {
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

void vertex() {
	vec3 local_p = VERTEX;
	vec3 n_vs = vec3(0.0, 0.0, 1.0);
	if (has_height_tex) {
		vec3 base_gd = (MODEL_MATRIX * vec4(local_p, 1.0)).xyz;
		vec2 w_xy = vec2(base_gd.x, base_gd.z);
		float h_c = sample_terrain_h(w_xy);
		// Coarse Clipmap river-chord protection STRICTLY outside the `+-clipmap_inner_half` seam (0 seam cliff tears!)
		if (clipmap_inner_half > 0.5 && max(abs(local_p.x), abs(local_p.z)) > clipmap_inner_half + 0.5) {
			ivec2 g_max = ivec2(int(terrain_grid_info.w), int(terrain_grid_d));
			ivec2 gc = clamp(ivec2(round((w_xy + terrain_grid_info.xy) * terrain_grid_info.z)), ivec2(0), g_max);
			float min_wet_h = h_c;
			bool any_wet = false;
			for (int oy = -2; oy <= 2; oy += 2) {
				for (int ox = -2; ox <= 2; ox += 2) {
					vec2 rg = texelFetch(terrain_height_tex, clamp(gc + ivec2(ox, oy), ivec2(0), g_max), 0).rg;
					if (rg.g > 0.5) {
						any_wet = true;
						min_wet_h = min(min_wet_h, rg.r);
					}
				}
			}
			if (any_wet) {
				h_c = min(h_c, min_wet_h);
			}
		}
		local_p.y = h_c;
		float eps = 2.0;
		float hx = (sample_terrain_h(w_xy + vec2(eps, 0.0)) - sample_terrain_h(w_xy - vec2(eps, 0.0))) / (2.0 * eps);
		float hy = (sample_terrain_h(w_xy + vec2(0.0, eps)) - sample_terrain_h(w_xy - vec2(0.0, eps))) / (2.0 * eps);
		n_vs = normalize(vec3(-hx, -hy, 1.0));
	} else {
		vec3 wn_gd = normalize(mat3(MODEL_MATRIX) * NORMAL);
		n_vs = normalize(vec3(wn_gd.x, wn_gd.z, wn_gd.y));
	}
	VERTEX = local_p;
	vec3 wp_gd = (MODEL_MATRIX * vec4(local_p, 1.0)).xyz;
	v_world_vs = vec3(wp_gd.x, wp_gd.z, wp_gd.y);
	v_normal_vs = n_vs;
}

void fragment() {
	// Clip overhanging Clipmap outer skirt cleanly at exact map borders (0 phantom edge plateaus!)
	if (has_height_tex && (abs(v_world_vs.x) > terrain_grid_info.x + 0.5 || abs(v_world_vs.y) > terrain_grid_info.y + 0.5)) {
		discard;
	}
	if (entity_id_pass) {
		// Terrain writes EntityID = 0 + 13-bit normalized depth in (G[3..7], B[0..7]) for foreground Blueprint/Particle outline guard!
		float d_cam_eid = dot(v_world_vs - cam_center_vs, cam_to_cam_vs);
		float u_d_eid = clamp((depth_range.y - d_cam_eid) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		int d13_eid = clamp(int(round(u_d_eid * 8190.0)) + 1, 1, 8191);
		ALBEDO = vec3(0.0, float(((d13_eid >> 8) & 31) << 3) / 255.0, float(d13_eid & 255) / 255.0);
	} else {
		vec2 p_vox = floor(v_world_vs.xy);
		float dither_px = bayer4x4(ivec2(p_vox));

		// v1.4.2 RG8 Fog of War sample (R=explored, G=visible <= R)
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

		vec2 f = fract(v_world_vs.xy / 64.0);
		float grid_line = clamp(step(f.x, 0.025) + step(f.y, 0.025), 0.0, 1.0);
		float grain = (hash21(p_vox) - 0.5) * 0.04;
		float slope_rock = clamp(1.0 - v_normal_vs.z, 0.0, 1.0);
		vec3 base_col;
		if (has_splat_tex) {
			vec2 sp_uv = clamp((v_world_vs.xy + terrain_grid_info.xy) / max(vec2(1.0), terrain_grid_info.xy * 2.0), vec2(0.0), vec2(1.0));
			vec4 sw = texture(splat_tex, sp_uv);
			float w_sum = max(1e-4, sw.r + sw.g + sw.b + sw.a);
			sw /= w_sum;
			vec3 biome_mix = biome_c0 * sw.r + biome_c1 * sw.g + biome_c2 * sw.b + biome_c3 * sw.a + vec3(grain * (1.0 - sw.b * 0.5));
			base_col = mix(biome_mix, biome_c3 + vec3(grain * 0.7), smoothstep(0.08, 0.28, slope_rock) * (1.0 - sw.b * 0.6));
			// Crisp road edge striping when B channel dominates
			if (sw.b > 0.55) {
				base_col = mix(base_col, base_col * 0.92, 0.25);
			}
		} else {
			vec3 sand = vec3(0.62, 0.52, 0.37) + vec3(grain);
			vec3 rock = vec3(0.44, 0.41, 0.37) + vec3(grain * 0.7);
			base_col = mix(sand, rock, smoothstep(0.04, 0.22, slope_rock));
		}
		base_col = mix(base_col, base_col * 0.90, grid_line * 0.28);

		// Subtle 1px wind-blown sand drift on elevated dune ridges (pixel-locked!)
		if (env_surf_enabled && fow_live_visible && v_world_vs.z > 3.0) {
			vec2 wind_p = floor(p_vox - vec2(floor(env_time_sec * 10.0), floor(env_time_sec * 3.0)));
			float w_streak = step(0.955, hash21(vec2(floor(wind_p.x * 0.25), wind_p.y)));
			base_col = mix(base_col, base_col * 1.10, w_streak * 0.35);
		}

		// Phase 5B: 1024^2 @ 1:1 toroidal surface field (gated by fow_live_visible -> 0 FOW track maphack!)
		vec3 n_surf = v_normal_vs;
		if (env_surf_enabled && fow_live_visible) {
			ivec2 orig_i = ivec2(round(env_window_params.xy));
			int sz_i = int(round(env_window_params.z));
			ivec2 wi = ivec2(p_vox);
			if (wi.x >= orig_i.x && wi.x < orig_i.x + sz_i && wi.y >= orig_i.y && wi.y < orig_i.y + sz_i) {
				ivec2 tc = ivec2(wi.x & 1023, wi.y & 1023);
				vec4 surf = texelFetch(env_surf_tex, tc, 0);
				// B channel: dual tank ruts & crater rims (stepped pixel-art darkening + subtle sunlit rim!)
				float track_v = surf.b;
				if (track_v > 0.08) {
					float t_step = floor(track_v * 3.0 + 0.5) / 3.0;
					base_col = mix(base_col, base_col * 0.64, t_step * 0.78);
					// Sub-cell normal dent from 1-voxel track/crater gradient
					float b_r = texelFetch(env_surf_tex, ivec2((wi.x + 1) & 1023, wi.y & 1023), 0).b;
					float b_u = texelFetch(env_surf_tex, ivec2(wi.x & 1023, (wi.y + 1) & 1023), 0).b;
					n_surf = normalize(n_surf + vec3((b_r - track_v) * 0.45, (b_u - track_v) * 0.45, 0.0));
				}
				// A channel on dry land (or inside dry isolated crater): blast scorch & wet shoreline sand!
				float water_z = env_window_params.w;
				bool is_submerged_wet = (v_world_vs.z < water_z) && (surf.a > 0.5);
				if (!is_submerged_wet && surf.a > 0.08) {
					float sc_step = floor(surf.a * 3.0 + 0.5) / 3.0;
					bool near_shore = (water_z > -900.0) && (v_world_vs.z >= water_z - 0.5) && (v_world_vs.z < water_z + 2.8);
					vec3 tint = near_shore ? vec3(0.32, 0.28, 0.22) : vec3(0.16, 0.14, 0.12);
					base_col = mix(base_col, tint, sc_step * (near_shore ? 0.52 : 0.72));
				}
			}
		}

		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		float sin_e = max(0.15, sin(elev_rad));
		vec3 n_vr = normalize(vec3(c_cam * n_surf.x - s_cam * n_surf.y, s_cam * n_surf.x + c_cam * n_surf.y, n_surf.z));
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		float ndotl_q = quantize_light_scalar(ndotl, shading_bands, dither_px);
		float texel_world = max(0.25, abs(dFdx(dot(v_world_vs.xy, vec2(c_cam, -s_cam)))));

		// Unified RG16F SHAC shadow mask + integer-step dFdx CH-BPP + hill-locked Contact AO
		float shadow_mul = 1.0;
		float contact_ao = 0.0;
		{
			vec2 g_proj = v_world_vs.xy + v_world_vs.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh0 = texture(shadow_mask_tex, s_uv).rg;
				bool sun_bit = (sh0.r >= 0.75);
				contact_ao = clamp(sh0.r - (sun_bit ? 1.0 : 0.0), 0.0, 0.48);
				if (shadow_strength > 0.001) {
					float z_recv = v_world_vs.z;
					float occ0 = (sun_bit && z_recv < sh0.g - 0.15) ? 1.0 : 0.0;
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
				}
			}
		}
		float ao_mul = 1.0 - contact_ao;

		// Shared Dynamic Battle Point Lights (<=32) + 2D Amanatides-Woo DDA Hero PointLights (<=8 scene, <=4/px!)
		vec3 pt_light = vec3(0.0);
		int plc = clamp(point_light_count, 0, 32);
		int hsc = clamp(hero_shadow_count, 0, plc);
		int hero_dda_used = 0;
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - v_world_vs;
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
						h_vis = trace_hero_point_shadow(v_world_vs, n_surf, pl_pr.xyz);
						hero_dda_used += 1;
					}
				}
				if (h_vis > 0.01) {
					float att = clamp(1.0 - dist / rad, 0.0, 1.0);
					att = att * att;
					float p_term = quantize_light_scalar(att * (0.25 + 0.75 * l_dot) * h_vis, shading_bands, dither_px);
					vec4 pl_ci = point_lights_col_i[li];
					pt_light += pl_ci.rgb * (pl_ci.a * p_term);
				}
			}
		}

		vec3 lit = base_col * (ambient_color + sun_color * (0.45 + 0.65 * ndotl_q) * shadow_mul + pt_light) * ao_mul;
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp((ndotl_q * shadow_mul + pt_lum * 0.85) * ao_mul, 0.0, 1.0);
		vec3 out_rgb = clamp(apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength), 0.0, 1.0);

		// v1.4.2 RG8 Fog of War dimming for explored-not-visible terrain (zero false halo!)
		if (fow_enabled) {
			float vis_step = step(0.25 + dither_px * 0.45, fow_rg.g);
			out_rgb *= mix(0.42, 1.0, vis_step);
		}

		// v1.4.2 O(1) 128-bit BUILD_GRID (zero loops, up to 11x11 per-cell green/red hill-conforming overlay!)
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
					float ga = on_border ? 0.85 : ((dither_px < 0.45) ? 0.34 : 0.14);
					out_rgb = mix(out_rgb, gcol, ga);
				}
			}
		}

		// v1.4.2 <=32 Hill-Conforming Tactical Ground Decals (early-out at 0!)
		int dc = clamp(decal_count, 0, 32);
		for (int di = 0; di < dc; di++) {
			vec4 dpr = decal_pos_rt[di];
			float dist = length(v_world_vs.xy - dpr.xy);
			float r = max(2.0, dpr.z);
			if (dist > r + 2.0) continue;
			int dtype = int(round(dpr.w));
			vec4 dcp = decal_col_p[di];
			float alpha_d = clamp(dcp.a, 0.0, 1.0);
			if (dtype == 0) {
				// SELECTION_RING (1.5 vox crisp ring)
				if (abs(dist - r) <= 1.25) {
					out_rgb = mix(out_rgb, dcp.rgb, 0.88 * alpha_d);
				}
			} else if (dtype == 1) {
				// RANGE_CIRCLE (dashed tactical range arc)
				if (abs(dist - r) <= 1.15) {
					float ang_d = atan(v_world_vs.y - dpr.y, v_world_vs.x - dpr.x);
					if (fract(ang_d * 6.366) < 0.55) {
						out_rgb = mix(out_rgb, dcp.rgb, 0.72 * alpha_d);
					}
				}
			} else {
				// MOVE_MARKER (pulsing chevron / target cross + ring)
				vec2 dv = abs(v_world_vs.xy - dpr.xy);
				bool cross_hit = (min(dv.x, dv.y) <= 1.0 && max(dv.x, dv.y) <= r);
				bool ring_hit = abs(dist - r) <= 1.2;
				if (cross_hit || ring_hit) {
					out_rgb = mix(out_rgb, dcp.rgb, 0.90 * alpha_d);
				}
			}
		}

		ALBEDO = clamp(out_rgb, 0.0, 1.0);
		}
	}
}
