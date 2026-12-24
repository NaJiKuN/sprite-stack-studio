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
uniform int point_light_count = 0;
uniform vec4 point_lights_pos_r[32]; // xyz = world_vs, w = radius_vs
uniform vec4 point_lights_col_i[32]; // rgb = color, a = intensity

varying vec2 v_uv;
varying vec2 v_delta_screen;
varying vec4 v_pivot_z;
varying float v_pivot_depth;
varying vec4 v_team_rgba; // rgb = team color, a = use_team (0..1)
varying vec2 v_quad_size;
varying flat int v_micro_code; // 16-bit packed from orthogonal MODEL_MATRIX[2] length (0 NaN!)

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
	v_micro_code = max(0, int(round(length(MODEL_MATRIX[2].xyz))) - 1);
	v_delta_screen = vec2(VERTEX.x * q_w, VERTEX.y * q_h);
	v_team_rgba = vec4(COLOR.rgb, use_team_f);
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

	int yaw_bkt = v_micro_code & 63;
	int tread_en = (v_micro_code >> 6) & 1;
	int tread_ph = (v_micro_code >> 7) & 3;
	int rotor_b = (v_micro_code >> 9) & 15;
	int mid_z_bin = (v_micro_code >> 13) & 7;
	float tread_mid_z = -10.0 + float(mid_z_bin) * 3.0;

	float sin_e = max(0.15, sin(elev_rad));
	float cos_e = cos(elev_rad);
	float dither_px = bayer4x4(ivec2(FRAGCOORD.xy));

	if (h12 == 0) {
		if (rotor_b <= 0) {
			discard;
		}
		// Quantized 1:1 art-pixel Bayer 4x4 circular rotor motion-blur disc on plane local_z == 0.0
		float blur_u = float(rotor_b) / 15.0;
		float disc_dy = -v_delta_screen.y / sin_e;
		vec2 disc_xy = vec2(v_delta_screen.x, disc_dy);
		float r_disc = length(disc_xy);
		float r_max = max(2.0, 0.5 * v_quad_size.x - 2.0);
		if (r_disc > r_max || r_disc < 1.5) {
			discard;
		}
		float part_yaw = float(yaw_bkt) * (6.2831853 / 64.0);
		float ang = atan(disc_xy.y, disc_xy.x) + part_yaw;
		float streak = 0.35 + 0.65 * abs(sin(2.0 * ang));
		float r_fade = 1.0 - smoothstep(r_max * 0.72, r_max, r_disc);
		float dens = blur_u * (0.18 + 0.34 * streak) * r_fade;
		if (dither_px >= dens) {
			discard;
		}
		float delta_d_disc = (-v_delta_screen.y * cos_e) / sin_e;
		float d_cam_disc = v_pivot_depth + delta_d_disc;
		float u_depth_disc = clamp((depth_range.y - d_cam_disc) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth_disc) : u_depth_disc;
		vec3 disc_rgb = mix(vec3(0.16, 0.19, 0.23), vec3(0.42, 0.46, 0.52), streak) * (ambient_color + sun_color * 0.65);
		ALBEDO = clamp(disc_rgb, 0.0, 1.0);
	} else {
		// Gate 3.1 & 3.2: Exact depth recovery + Reversed-Z aware DEPTH output
		float local_z = v_pivot_z.w + float(h12 - 1) * HEIGHT_QUANT_STEP;
		float delta_y_cam = (local_z * cos_e - v_delta_screen.y) / sin_e;
		float delta_d_cam = (local_z - v_delta_screen.y * cos_e) / sin_e;
		float d_cam = v_pivot_depth + delta_d_cam;
		float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

		// Exact 3D world position in VoxelStack Z-up space
		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		vec2 cam_horiz_f = vec2(s_cam, c_cam);
		vec3 hit_world = v_pivot_z.xyz
			+ v_delta_screen.x * cam_right_vs
			+ vec3(delta_y_cam * cam_horiz_f.x, delta_y_cam * cam_horiz_f.y, local_z);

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

		// Phase 5A: Closed-loop 4-phase pixel-locked tread lug motion on mat_id == 5 (Rubber / Treads)
		if (tread_en != 0 && mat_id == tread_mat_id) {
			float part_yaw = float(yaw_bkt) * (6.2831853 / 64.0);
			vec2 part_fwd = vec2(-sin(part_yaw), cos(part_yaw)); // VoxelStack Z-up +Y forward!
			float s_along = dot(hit_world.xy - v_pivot_z.xy, part_fwd);
			float dir_sign = (local_z > tread_mid_z) ? 1.0 : -1.0; // Upper run +v, lower ground run -v
			int lug = int(floor(s_along - dir_sign * float(tread_ph))) & 3;
			float lug_mul = (lug == 0) ? 0.84 : ((lug == 2) ? 1.14 : 1.0);
			rgb = clamp(rgb * lug_mul, 0.0, 1.0);
		}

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
				if (sh.r > 0.5 && sh.g > 0.5 && hit_world.z < sh.g - 1.25) {
					shadow_mul = 1.0 - shadow_strength * (1.0 - em_w);
				}
			}
		}

		// AO-Safe Unified Lightfield: quantize incoming light ONLY (preserves continuous Albedo * Baked AO!)
		float ndotl_q = quantize_light_scalar(ndotl, shading_bands, dither_px);
		float spec_q = (shading_bands > 1) ? quantize_light_scalar(spec, max(2, shading_bands - 1), dither_px) : spec;

		// Dynamic Battle Point Lights (<=32) rotated via exact R_z(+cam_yaw) directly into n_vr frame!
		vec3 pt_light = vec3(0.0);
		int plc = clamp(point_light_count, 0, 32);
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - hit_world;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float dist = sqrt(dist2);
				float att = clamp(1.0 - dist / rad, 0.0, 1.0);
				att = att * att;
				vec3 d_vr = vec3(c_cam * d_w.x - s_cam * d_w.y, s_cam * d_w.x + c_cam * d_w.y, d_w.z);
				float l_dot = max(0.0, dot(n_vr, d_vr / max(1e-4, dist)));
				float p_term = quantize_light_scalar(att * (0.25 + 0.75 * l_dot), shading_bands, dither_px);
				vec4 pl_ci = point_lights_col_i[li];
				pt_light += pl_ci.rgb * (pl_ci.a * p_term);
			}
		}

		vec3 lit = rgb * (ambient_color + (sun_color * (0.38 + 0.82 * ndotl_q) + vec3(spec_q * 0.45)) * shadow_mul + pt_light);
		vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
		if (debug_tint_mode > 0) {
			final_rgb = mix(final_rgb, vec3(0.95, 0.65, 0.18), 0.28); // Amber = Baked Impostor
		}
		ALBEDO = final_rgb;
	}
}
