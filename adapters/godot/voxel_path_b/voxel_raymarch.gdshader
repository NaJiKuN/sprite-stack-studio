shader_type spatial;
render_mode unshaded, depth_draw_always, cull_front;

// VoxelStack Studio v1.0 — Godot 4.3+ Path B Instanced OBB Strict Single-Axis 3D DDA Ray-March Shader
// Implements Gates 1.2, 2.1, 2.2 (Strict Single-Axis DDA + Integer L∞ Jump), 2.3 (Interior v==0),
// 3.2 (VoxelStack Z-up <-> Godot Y-up + Reversed-Z aware DEPTH), 3.3 (RG16F Unified Shadow Mask),
// and 20-float packed MultiMesh buffers (per-instance Team Color, Cutaway Z, Re-stack, Debug Ease).

uniform sampler3D grid_tex3d : filter_nearest;
uniform sampler2D skin_tex0 : filter_nearest;
uniform sampler2D skin_tex1 : filter_nearest;
uniform sampler2D shadow_mask_tex : filter_nearest;
uniform int grid_mode = 0; // 0 = RG8, 1 = RGBA8
uniform ivec3 grid_dims = ivec3(32, 32, 32);
uniform vec3 pivot_grid = vec3(16.0, 16.0, 0.0);
uniform vec3 box_center_offset_gd = vec3(0.0, 16.0, 0.0);
uniform float canonical_dz = 1.0;
uniform vec3 interior_rgb = vec3(0.28, 0.30, 0.33);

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
uniform vec4 material_lut[16];
uniform int debug_tint_mode = 0; // 1 = Cyan RM / Yellow Handback Slew

varying vec3 v_world_g;
varying vec3 v_rot_c0;
varying vec3 v_rot_c1;
varying vec3 v_rot_c2;
varying vec3 v_inv_c0;
varying vec3 v_inv_c1;
varying vec3 v_inv_c2;
varying vec3 v_part_origin_vs;
varying vec4 v_team_rgba;   // rgb = team_rgb, a = use_team
varying vec4 v_inst_custom; // x = entity_id_norm, y = cutaway_z, z = restack_spacing, w = debug_ease

vec3 decode_octahedral(vec2 enc) {
	vec2 f = enc * 2.0 - 1.0;
	float z = 1.0 - abs(f.x) - abs(f.y);
	if (z < 0.0) {
		vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
		f += (-z) * (-s);
	}
	return normalize(vec3(f, z));
}

ivec2 decode_grid_cell(ivec3 c) {
	vec4 g = texelFetch(grid_tex3d, c, 0);
	int r = int(round(g.r * 255.0));
	if (grid_mode == 0) {
		int g8 = int(round(g.g * 255.0));
		int v16 = r | (g8 << 8);
		if (v16 == 0) return ivec2(0, 0);
		if (v16 <= 255) return ivec2(1, v16);
		return ivec2(2, v16 - 256);
	}
	if (r == 0) return ivec2(0, 0);
	if (r < 255) return ivec2(1, r);
	int idx = int(round(g.g * 255.0)) | (int(round(g.b * 255.0)) << 8) | (int(round(g.a * 255.0)) << 16);
	return ivec2(2, idx);
}

void vertex() {
	VERTEX += box_center_offset_gd;
	v_world_g = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 g_orig = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	v_part_origin_vs = vec3(g_orig.x, g_orig.z, g_orig.y);
	mat3 m3 = mat3(MODEL_MATRIX);
	mat3 sw = mat3(vec3(1.0, 0.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0));
	mat3 rot_vs = sw * m3 * sw;
	mat3 inv_rot_vs = inverse(rot_vs);
	v_rot_c0 = rot_vs[0]; v_rot_c1 = rot_vs[1]; v_rot_c2 = rot_vs[2];
	v_inv_c0 = inv_rot_vs[0]; v_inv_c1 = inv_rot_vs[1]; v_inv_c2 = inv_rot_vs[2];
	v_team_rgba = COLOR;
	v_inst_custom = INSTANCE_CUSTOM;
}

void fragment() {
	mat3 rot_vs = mat3(v_rot_c0, v_rot_c1, v_rot_c2);
	mat3 inv_rot_vs = mat3(v_inv_c0, v_inv_c1, v_inv_c2);

	vec3 hit_back_vs = vec3(v_world_g.x, v_world_g.z, v_world_g.y);
	vec3 ray_dir_w = normalize(-cam_to_cam_vs);
	vec3 ray_orig_w = hit_back_vs - ray_dir_w * 256.0;

	float eff_dz = canonical_dz * clamp(v_inst_custom.z > 0.01 ? v_inst_custom.z : 1.0, 0.05, 1.0);
	float inv_dz = 1.0 / max(1e-4, eff_dz);
	vec3 o_loc = inv_rot_vs * (ray_orig_w - v_part_origin_vs);
	vec3 d_loc = inv_rot_vs * ray_dir_w;
	vec3 o_g = vec3(o_loc.x, o_loc.y, o_loc.z * inv_dz) + pivot_grid;
	vec3 d = normalize(vec3(d_loc.x, d_loc.y, d_loc.z * inv_dz));

	int cut_z = (v_inst_custom.y > 0.5) ? int(round(v_inst_custom.y)) : -1;
	int z_lim = (cut_z > 0) ? min(cut_z, grid_dims.z) : grid_dims.z;
	ivec3 dims = ivec3(grid_dims.x, grid_dims.y, z_lim);
	vec3 inv_d = vec3(
		abs(d.x) > 1e-7 ? 1.0 / d.x : 1e20,
		abs(d.y) > 1e-7 ? 1.0 / d.y : 1e20,
		abs(d.z) > 1e-7 ? 1.0 / d.z : 1e20
	);

	float t_enter = -1e20;
	float t_exit = 1e20;
	int enter_axis = -1;
	vec3 b_max = vec3(dims);
	for (int a = 0; a < 3; a++) {
		float da = (a == 0) ? d.x : ((a == 1) ? d.y : d.z);
		float oa = (a == 0) ? o_g.x : ((a == 1) ? o_g.y : o_g.z);
		float bm = (a == 0) ? b_max.x : ((a == 1) ? b_max.y : b_max.z);
		float id = (a == 0) ? inv_d.x : ((a == 1) ? inv_d.y : inv_d.z);
		if (abs(da) <= 1e-7) {
			if (oa < 0.0 || oa >= bm) discard;
		} else {
			float t0 = (0.0 - oa) * id;
			float t1 = (bm - oa) * id;
			if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
			if (t0 > t_enter) { t_enter = t0; enter_axis = a; }
			if (t1 < t_exit) { t_exit = t1; }
		}
	}
	if (t_exit < max(0.0, t_enter)) discard;

	float t = max(0.0, t_enter);
	ivec3 step_dir = ivec3(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1, d.z >= 0.0 ? 1 : -1);
	ivec3 c = clamp(ivec3(floor(o_g + t * d)), ivec3(0), dims - ivec3(1));
	if (t_enter > 0.0) {
		if (enter_axis == 0) c.x = (step_dir.x > 0) ? 0 : (dims.x - 1);
		else if (enter_axis == 1) c.y = (step_dir.y > 0) ? 0 : (dims.y - 1);
		else if (enter_axis == 2) c.z = (step_dir.z > 0) ? 0 : (dims.z - 1);
	}

	vec3 next_b = vec3(
		step_dir.x > 0 ? float(c.x + 1) : float(c.x),
		step_dir.y > 0 ? float(c.y + 1) : float(c.y),
		step_dir.z > 0 ? float(c.z + 1) : float(c.z)
	);
	vec3 t_max = vec3(
		abs(d.x) > 1e-7 ? (next_b.x - o_g.x) * inv_d.x : 1e20,
		abs(d.y) > 1e-7 ? (next_b.y - o_g.y) * inv_d.y : 1e20,
		abs(d.z) > 1e-7 ? (next_b.z - o_g.z) * inv_d.z : 1e20
	);
	vec3 t_delta = vec3(
		abs(d.x) > 1e-7 ? abs(inv_d.x) : 1e20,
		abs(d.y) > 1e-7 ? abs(inv_d.y) : 1e20,
		abs(d.z) > 1e-7 ? abs(inv_d.z) : 1e20
	);

	bool hit = false;
	bool is_interior = false;
	int skin_idx = -1;
	vec3 face_n = vec3(0.0, 0.0, 1.0);

	for (int iter = 0; iter < 384; iter++) {
		if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || c.z < 0 || c.z >= dims.z) break;
		ivec2 cell = decode_grid_cell(c);
		if (cell.x == 2) { hit = true; skin_idx = cell.y; break; }
		if (cell.x == 0) { hit = true; is_interior = true; break; }

		int dist = cell.y;
		if (dist >= 2) {
			ivec3 b_far = ivec3(
				step_dir.x > 0 ? (c.x + dist) : (c.x - dist + 1),
				step_dir.y > 0 ? (c.y + dist) : (c.y - dist + 1),
				step_dir.z > 0 ? (c.z + dist) : (c.z - dist + 1)
			);
			float tx = abs(d.x) > 1e-7 ? (float(b_far.x) - o_g.x) * inv_d.x : 1e20;
			float ty = abs(d.y) > 1e-7 ? (float(b_far.y) - o_g.y) * inv_d.y : 1e20;
			float tz = abs(d.z) > 1e-7 ? (float(b_far.z) - o_g.z) * inv_d.z : 1e20;
			int win = 0;
			float tj = tx;
			if (ty < tj) { tj = ty; win = 1; }
			if (tz < tj) { tj = tz; win = 2; }
			t = max(t, tj);
			ivec3 lo = c - ivec3(dist - 1);
			ivec3 hi = c + ivec3(dist - 1);
			ivec3 cn = clamp(ivec3(floor(o_g + t * d)), lo, hi);
			if (win == 0) { cn.x = (step_dir.x > 0) ? b_far.x : (b_far.x - 1); face_n = vec3(-float(step_dir.x), 0.0, 0.0); }
			else if (win == 1) { cn.y = (step_dir.y > 0) ? b_far.y : (b_far.y - 1); face_n = vec3(0.0, -float(step_dir.y), 0.0); }
			else { cn.z = (step_dir.z > 0) ? b_far.z : (b_far.z - 1); face_n = vec3(0.0, 0.0, -float(step_dir.z)); }
			c = cn;
			next_b = vec3(
				step_dir.x > 0 ? float(c.x + 1) : float(c.x),
				step_dir.y > 0 ? float(c.y + 1) : float(c.y),
				step_dir.z > 0 ? float(c.z + 1) : float(c.z)
			);
			t_max = vec3(
				abs(d.x) > 1e-7 ? (next_b.x - o_g.x) * inv_d.x : 1e20,
				abs(d.y) > 1e-7 ? (next_b.y - o_g.y) * inv_d.y : 1e20,
				abs(d.z) > 1e-7 ? (next_b.z - o_g.z) * inv_d.z : 1e20
			);
		} else {
			if (t_max.x <= t_max.y && t_max.x <= t_max.z) {
				t = max(t, t_max.x); c.x += step_dir.x; t_max.x += t_delta.x; face_n = vec3(-float(step_dir.x), 0.0, 0.0);
			} else if (t_max.y <= t_max.z) {
				t = max(t, t_max.y); c.y += step_dir.y; t_max.y += t_delta.y; face_n = vec3(0.0, -float(step_dir.y), 0.0);
			} else {
				t = max(t, t_max.z); c.z += step_dir.z; t_max.z += t_delta.z; face_n = vec3(0.0, 0.0, -float(step_dir.z));
			}
		}
	}

	if (!hit) discard;

	vec3 pos_g = o_g + t * d;
	vec3 hit_loc_phys = vec3(pos_g.x - pivot_grid.x, pos_g.y - pivot_grid.y, (pos_g.z - pivot_grid.z) * eff_dz);
	vec3 hit_world_vs = v_part_origin_vs + rot_vs * hit_loc_phys;
	float d_cam = dot(hit_world_vs - cam_center_vs, cam_to_cam_vs);
	float u_depth = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
	DEPTH = u_reversed_z ? (1.0 - u_depth) : u_depth;

	vec3 rgb = interior_rgb;
	vec3 n_loc = face_n;
	float team_w = 0.0;
	float em_w = 0.0;
	int mat_id = 0;

	if (!is_interior) {
		ivec2 st = ivec2(skin_idx & 1023, skin_idx >> 10);
		vec4 s0 = texelFetch(skin_tex0, st, 0);
		vec4 s1 = texelFetch(skin_tex1, st, 0);
		rgb = s0.rgb;
		n_loc = decode_octahedral(s1.rg);
		int mb = int(round(s1.b * 255.0));
		int ma = int(round(s1.a * 255.0));
		team_w = float((mb >> 4) & 15) / 15.0;
		em_w = float(mb & 15) / 15.0;
		mat_id = (ma >> 4) & 15;
	}

	if (v_team_rgba.a > 0.5 && team_w > 0.02) {
		float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
		float shade = 0.22 + 1.28 * lum;
		float hi = (lum > 0.78) ? ((lum - 0.78) * 0.55) : 0.0;
		rgb = mix(rgb, clamp(v_team_rgba.rgb * shade + vec3(hi), 0.0, 1.0), team_w);
	}

	vec3 n_world = normalize(transpose(inv_rot_vs) * n_loc);
	float c_cam = cos(cam_yaw_rad);
	float s_cam = sin(cam_yaw_rad);
	vec3 n_vr = normalize(vec3(c_cam * n_world.x - s_cam * n_world.y, s_cam * n_world.x + c_cam * n_world.y, n_world.z));

	vec4 mat_p = material_lut[clamp(mat_id, 0, 15)];
	float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
	float sin_e = max(0.15, sin(elev_rad));
	vec3 view_vr = normalize(vec3(0.0, cos(elev_rad), sin_e));
	vec3 half_v = normalize(sun_dir_vr + view_vr);
	float spec = pow(max(0.0, dot(n_vr, half_v)), mix(64.0, 6.0, mat_p.x)) * mat_p.y * step(0.01, ndotl);

	// Gate 3.3: Unified RG16F Shadow Mask (+Z_w * k_throw coplanarity)
	float shadow_mul = 1.0;
	if (shadow_strength > 0.001 && hit_world_vs.z > 0.25) {
		vec2 g_proj = hit_world_vs.xy + hit_world_vs.z * k_throw_world;
		vec2 rel_g = g_proj - cam_center_vs.xy;
		float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
		float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
		vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
		if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
			vec2 sh = texture(shadow_mask_tex, s_uv).rg;
			if (sh.r > 0.5 && sh.g > 0.5 && hit_world_vs.z < sh.g - 1.25) {
				shadow_mul = 1.0 - shadow_strength * (1.0 - em_w);
			}
		}
	}

	vec3 lit = rgb * (ambient_color + (sun_color * (0.38 + 0.82 * ndotl) + vec3(spec * 0.45)) * shadow_mul);
	vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
	if (debug_tint_mode > 0) {
		// Cyan = Live 3D Ray-March (ease == 1), Yellow = 0.15s Handback Slew (0 < ease < 1)
		vec3 tint = (v_inst_custom.w > 0.99) ? vec3(0.22, 0.91, 1.0) : vec3(0.98, 0.85, 0.20);
		final_rgb = mix(final_rgb, tint, 0.34);
	}
	ALBEDO = final_rgb;
}
