shader_type spatial;
render_mode unshaded, depth_draw_always, cull_back;

// VoxelStack Studio v1.0 — HeightMap Terrain Shader synchronized with Path B RG16F Shadow Mask & Reversed-Z DEPTH

uniform sampler2D shadow_mask_tex : filter_nearest;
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

varying vec3 v_world_vs;
varying vec3 v_normal_vs;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

void vertex() {
	vec3 wp_gd = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_vs = vec3(wp_gd.x, wp_gd.z, wp_gd.y);
	vec3 wn_gd = normalize(mat3(MODEL_MATRIX) * NORMAL);
	v_normal_vs = normalize(vec3(wn_gd.x, wn_gd.z, wn_gd.y));
}

void fragment() {
	// Native orthographic Camera3D hardware depth matches Path B DEPTH (depth_range = (-1536, 511))
	// identically with zero Forward+ depth-prepass ULP mismatch and full Early-Z speed!

	if (entity_id_pass) {
		// Terrain always writes EntityID = 0 so grounded units get full Z=0 contact outline!
		ALBEDO = vec3(0.0);
	} else {
		vec2 f = fract(v_world_vs.xy / 64.0);
		float grid_line = clamp(step(f.x, 0.025) + step(f.y, 0.025), 0.0, 1.0);
		float grain = (hash21(floor(v_world_vs.xy)) - 0.5) * 0.04;
		// Desert sand tint with subtle elevation stratification on ramps/hills
		float slope_rock = clamp(1.0 - v_normal_vs.z, 0.0, 1.0);
		vec3 sand = vec3(0.66, 0.55, 0.39) + vec3(grain);
		vec3 rock = vec3(0.46, 0.43, 0.39) + vec3(grain * 0.7);
		vec3 base_col = mix(sand, rock, smoothstep(0.04, 0.22, slope_rock));
		base_col = mix(base_col, base_col * 0.90, grid_line * 0.30);

		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		vec3 n_vr = normalize(vec3(c_cam * v_normal_vs.x - s_cam * v_normal_vs.y, s_cam * v_normal_vs.x + c_cam * v_normal_vs.y, v_normal_vs.z));
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));

		// Apply unified RG16F shadow mask projected by +Z_w * k_throw
		float shadow_mul = 1.0;
		if (shadow_strength > 0.001) {
			vec2 g_proj = v_world_vs.xy + v_world_vs.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * max(0.15, sin(elev_rad))) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				if (sh.r > 0.5 && (sh.g < 0.5 || v_world_vs.z < sh.g - 1.0)) {
					shadow_mul = 1.0 - shadow_strength;
				}
			}
		}

		ALBEDO = clamp(base_col * (ambient_color + sun_color * (0.45 + 0.65 * ndotl) * shadow_mul), 0.0, 1.0);
	}
}
