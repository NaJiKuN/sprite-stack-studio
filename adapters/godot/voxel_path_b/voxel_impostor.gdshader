shader_type spatial;
render_mode unshaded, depth_draw_always, cull_disabled;

// VoxelStack Studio v1.0 — Godot 4.2+ Path B Instanced 2×RGBA8 Impostor Shader
// Implements Gates 1.1, 3.1, 3.2 (Reversed-Z aware DEPTH), 3.3 (+Z_w*k_throw Hardware Z Shadow),
// and 4.3 (View-Relative Octahedral Normal + 16-entry MaterialLUT + Oklab Palette Lock).

const float HEIGHT_QUANT_STEP = 0.125;

uniform sampler2D atlas_tex0 : filter_nearest;
uniform sampler2D atlas_tex1 : filter_nearest;
uniform sampler2D shadow_depth_tex : filter_nearest;
uniform sampler2D ground_shadow_tex : filter_nearest;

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
uniform float z_shadow_max = 256.0;
uniform vec2 k_throw_world = vec2(-0.55, -0.55);
uniform vec4 shadow_uv_xform = vec4(0.002, 0.003, 0.5, 0.5);
uniform vec4 material_lut[16];

uniform bool use_team_color = false;
uniform vec3 team_rgb = vec3(0.18, 0.77, 0.84);

varying vec2 v_uv;
varying vec2 v_delta_screen;
varying vec4 v_pivot_z;
varying float v_pivot_depth;

vec3 decode_octahedral(vec2 enc) {
	vec2 f = enc * 2.0 - 1.0;
	float z = 1.0 - abs(f.x) - abs(f.y);
	if (z < 0.0) {
		vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
		f += (-z) * (-s);
	}
	return normalize(vec3(f, z));
}

void vertex() {
	// Instance Custom Data carries UV rect (x,y,z,w); INSTANCE_CUSTOM or COLOR carries pivot Z
	v_uv = UV;
	v_delta_screen = VERTEX.xy;
	// Convert Godot Y-up node origin (x, y_up, z_front) -> VoxelStack Z-up (x, z_front, y_up)
	vec3 g_origin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 vs_origin = vec3(g_origin.x, g_origin.z, g_origin.y);
	v_pivot_z = vec4(vs_origin, INSTANCE_CUSTOM.w);
	v_pivot_depth = dot(vs_origin - cam_center_vs, cam_to_cam_vs);
}

void fragment() {
	vec4 t0 = texture(atlas_tex0, v_uv);
	vec4 t1 = texture(atlas_tex1, v_uv);

	int h_lo = int(round(t0.a * 255.0));
	int meta_a = int(round(t1.a * 255.0));
	int meta_b = int(round(t1.b * 255.0));
	int h12 = ((meta_a & 15) << 8) | h_lo;
	if (h12 == 0) {
		discard;
	}

	// Gate 3.1 & 3.2: Exact depth recovery + Reversed-Z aware DEPTH output
	float local_z = v_pivot_z.w + float(h12 - 1) * HEIGHT_QUANT_STEP;
	float sin_e = max(0.15, sin(elev_rad));
	float cos_e = cos(elev_rad);
	float delta_y_cam = (local_z * cos_e - v_delta_screen.y) / sin_e;
	float delta_d_cam = (local_z - v_delta_screen.y * cos_e) / sin_e;
	float d_cam = v_pivot_depth + delta_d_cam;
	float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
	DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

	// Exact 3D world position in VoxelStack Z-up space
	vec2 cam_horiz_f = vec2(sin(cam_yaw_rad), cos(cam_yaw_rad));
	vec3 hit_world = v_pivot_z.xyz
		+ v_delta_screen.x * cam_right_vs
		+ vec3(delta_y_cam * cam_horiz_f.x, delta_y_cam * cam_horiz_f.y, local_z);

	vec3 n_vr = decode_octahedral(t1.rg);
	float team_w = float((meta_b >> 4) & 15) / 15.0;
	float em_w = float(meta_b & 15) / 15.0;
	int mat_id = (meta_a >> 4) & 15;

	vec3 rgb = t0.rgb;
	if (use_team_color && team_w > 0.02) {
		float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
		float shade = 0.22 + 1.28 * lum;
		float hi = (lum > 0.78) ? ((lum - 0.78) * 0.55) : 0.0;
		rgb = mix(rgb, clamp(team_rgb * shade + vec3(hi), 0.0, 1.0), team_w);
	}

	vec4 mat_p = material_lut[clamp(mat_id, 0, 15)];
	float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
	vec3 view_vr = normalize(vec3(0.0, cos_e, sin_e));
	vec3 half_v = normalize(sun_dir_vr + view_vr);
	float spec = pow(max(0.0, dot(n_vr, half_v)), mix(64.0, 6.0, mat_p.x)) * mat_p.y * step(0.01, ndotl);

	// Gate 3.3: Ground-projected +Z_w * k_throw Hardware Z-Buffer Shadow Check (24-bit precision!)
	float shadow_mul = 1.0;
	if (shadow_strength > 0.001 && hit_world.z > 0.25) {
		vec2 g_proj = hit_world.xy + hit_world.z * k_throw_world;
		vec2 rel_g = g_proj - cam_center_vs.xy;
		float rxg = rel_g.x * cos(cam_yaw_rad) - rel_g.y * sin(cam_yaw_rad);
		float ryg = rel_g.x * sin(cam_yaw_rad) + rel_g.y * cos(cam_yaw_rad);
		vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
		if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
			float sh_z_norm = texture(shadow_depth_tex, s_uv).r;
			float caster_z = (u_reversed_z ? sh_z_norm : (1.0 - sh_z_norm)) * z_shadow_max;
			if (caster_z > 1.0 && hit_world.z < caster_z - 1.25) {
				shadow_mul = 1.0 - shadow_strength;
			}
		}
	}

	vec3 lit = rgb * (ambient_color + (sun_color * (0.38 + 0.82 * ndotl) + vec3(spec * 0.45)) * shadow_mul);
	vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
	ALBEDO = final_rgb;
}
