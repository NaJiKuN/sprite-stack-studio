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
uniform int point_light_count = 0;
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

	// Sample 1024^2 @ 1:1 toroidal env_surf (tank bend, helicopter downwash, crater/track mowing)
	vec2 bend = vec2(0.0);
	if (env_surf_enabled) {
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

	// Discrete blade height (1..4 shells), thinned cleanly with density & edge fade
	float r_blade = hash21(blade_id);
	float eff_dens = clamp(grass_density * fade * smoothstep(0.34, 0.72, meadow), 0.0, 0.95);
	if (r_blade > eff_dens) {
		discard;
	}
	float max_k = 1.0 + floor(hash21(blade_id + vec2(19.3, 7.1)) * 3.99);
	// Bent grass flattens slightly under tanks / helicopter downwash
	float bend_mag = length(bend);
	max_k = max(1.0, max_k - floor(bend_mag * 1.6));
	if (v_shell_k > max_k) {
		discard;
	}

	// Exact continuous column DEPTH (`h_col + k >= h_col + 1.0` -> ZERO Z-fighting & ZERO contour jumps!)
	vec3 blade_world = vec3(col_c.x, col_c.y, h_col + v_shell_k);
	float d_cam = dot(blade_world - cam_center_vs, cam_to_cam_vs);
	float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
	DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

	if (entity_id_pass) {
		ALBEDO = vec3(0.0);
	} else {
		// 3-step palette-quantized meadow greens restrained inside tactical ceiling L_env in [0.22..0.52]
		vec3 col_root = vec3(0.20, 0.30, 0.16);
		vec3 col_mid  = vec3(0.28, 0.42, 0.20);
		vec3 col_tip  = vec3(0.38, 0.51, 0.24);
		vec3 base_col = (v_shell_k <= 1.5) ? col_root : ((v_shell_k <= 2.5) ? col_mid : col_tip);

		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		float sin_e = max(0.15, sin(elev_rad));
		float shadow_mul = 1.0;
		if (shadow_strength > 0.001) {
			vec2 g_proj = blade_world.xy + blade_world.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				if (sh.r > 0.5 && (sh.g < 0.5 || blade_world.z < sh.g - 1.0)) {
					shadow_mul = 1.0 - shadow_strength;
				}
			}
		}

		// Shared <=32 Dynamic Battle Point Lights + World-Locked AO-Safe Lightfield Quantization (Bug #5 fix!)
		float dither_px = bayer4x4(ivec2(col_i));
		vec3 pt_light = vec3(0.0);
		int plc = clamp(point_light_count, 0, 32);
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - blade_world;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float att = clamp(1.0 - sqrt(dist2) / rad, 0.0, 1.0);
				att = att * att;
				float p_term = quantize_light_scalar(att * 0.65, shading_bands, dither_px);
				vec4 pl_ci = point_lights_col_i[li];
				pt_light += pl_ci.rgb * (pl_ci.a * p_term);
			}
		}

		float sun_step_raw = (v_shell_k >= 3.0) ? 0.92 : ((v_shell_k >= 2.0) ? 0.78 : 0.64);
		float sun_step = quantize_light_scalar(sun_step_raw, shading_bands, dither_px);
		ALBEDO = clamp(base_col * (ambient_color + sun_color * sun_step * shadow_mul + pt_light), 0.0, 1.0);
	}
}
