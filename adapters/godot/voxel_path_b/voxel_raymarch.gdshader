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
uniform int tread_mat_id = 5;    // Verified in engine/materials.py: 5 = Rubber / Treads
uniform bool u_reflection_pass = false;
uniform float u_water_clip_z = -999.0;
uniform float u_rotor_sweep_radius = 0.0;
uniform int shading_bands = 0;   // 0 = smooth (v1.2.1 default), >1 = AO-safe quantized lightfield
uniform int point_light_count = 0;
uniform vec4 point_lights_pos_r[32]; // xyz = world_vs, w = radius_vs
uniform vec4 point_lights_col_i[32]; // rgb = color, a = intensity

varying vec3 v_world_g;
varying vec3 v_rot_c0;
varying vec3 v_rot_c1;
varying vec3 v_rot_c2;
varying vec3 v_inv_c0;
varying vec3 v_inv_c1;
varying vec3 v_inv_c2;
varying vec3 v_part_origin_vs;
varying vec4 v_team_rgba;   // rgb = team_rgb, a = use_team
varying vec4 v_inst_custom; // x = entity_id_norm, y = cutaway_z, z = restack_spacing, w = micro_code*4 + hb_ease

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

	int micro_code = max(0, int(floor(v_inst_custom.w * 0.25 + 1e-4)));
	float hb_ease = clamp(v_inst_custom.w - float(micro_code) * 4.0, 0.0, 1.0);
	// 9-bit exclusive layout: aux_mode(0) | aux_payload(1..6) | damage_q(7..8)
	int aux_mode = micro_code & 1;
	int aux_pay = (micro_code >> 1) & 63;
	int damage_q = (micro_code >> 7) & 3;
	int tread_en = (aux_mode == 0) ? (aux_pay & 1) : 0;
	int tread_ph = (aux_mode == 0) ? ((aux_pay >> 1) & 3) : 0;
	int mid_z_bin = (aux_mode == 0) ? ((aux_pay >> 3) & 7) : 0;
	int rotor_b = (aux_mode == 1) ? (aux_pay & 15) : 0;
	float tread_mid_z = -10.0 + float(mid_z_bin) * 3.0;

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

	// Replace early AABB discard with `aabb_hit` so rays missing thin rotor blades still test the tilted rotor disc!
	bool aabb_hit = true;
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
			if (oa < 0.0 || oa >= bm) { aabb_hit = false; break; }
		} else {
			float t0 = (0.0 - oa) * id;
			float t1 = (bm - oa) * id;
			if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
			if (t0 > t_enter) { t_enter = t0; enter_axis = a; }
			if (t1 < t_exit) { t_exit = t1; }
		}
	}
	if (t_exit < max(0.0, t_enter)) aabb_hit = false;

	bool hit = false;
	bool is_interior = false;
	int skin_idx = -1;
	vec3 face_n = vec3(0.0, 0.0, 1.0);
	float t = max(0.0, t_enter);

	// Phase 5C Pre-DDA Half-Space Waterline Clip (clips ray entry at z_world >= u_water_clip_z
	// with `enter_axis = -1` so submerged amphibious tracks NEVER occlude above-water reflections!)
	if (aabb_hit && u_reflection_pass) {
		vec3 o_phys = vec3(o_g.x - pivot_grid.x, o_g.y - pivot_grid.y, (o_g.z - pivot_grid.z) * eff_dz);
		vec3 d_phys = vec3(d.x, d.y, d.z * eff_dz);
		vec3 rot_row2 = vec3(rot_vs[0].z, rot_vs[1].z, rot_vs[2].z);
		float zw0 = v_part_origin_vs.z + dot(rot_row2, o_phys);
		float zws = dot(rot_row2, d_phys);
		if (zws > 1e-6) {
			float t_clip = (u_water_clip_z - zw0) / zws;
			if (t_clip > t_enter) {
				t_enter = t_clip;
				enter_axis = -1;
				face_n = normalize(inv_rot_vs * vec3(0.0, 0.0, -1.0));
			}
		} else if (zw0 < u_water_clip_z) {
			aabb_hit = false;
		}
		if (t_exit < max(0.0, t_enter)) aabb_hit = false;
		t = max(0.0, t_enter);
	}

	if (aabb_hit) {
		ivec3 step_dir = ivec3(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1, d.z >= 0.0 ? 1 : -1);
		ivec3 c = clamp(ivec3(floor(o_g + t * d)), ivec3(0), dims - ivec3(1));
		if (t_enter > 0.0 && enter_axis >= 0) {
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
	}

	float dither_px = bayer4x4(ivec2(FRAGCOORD.xy));

	if (!hit) {
		// Full 6-DOF Tilted Rotor Motion-Blur Disc on local plane z_loc == 0.0 (D_sweep BoxMesh)
		if (rotor_b <= 0 || u_rotor_sweep_radius <= 0.5 || abs(d.z) <= 1e-5) {
			discard;
		}
		float t_disc = (pivot_grid.z - o_g.z) * inv_d.z;
		if (t_disc < 0.0) {
			discard;
		}
		vec3 p_disc_g = o_g + t_disc * d;
		vec3 p_disc_loc = vec3(p_disc_g.x - pivot_grid.x, p_disc_g.y - pivot_grid.y, 0.0);
		float r_d = length(p_disc_loc.xy);
		if (r_d > u_rotor_sweep_radius || r_d < 1.5) {
			discard;
		}
		vec3 hit_world_disc = v_part_origin_vs + rot_vs * p_disc_loc;
		if (u_reflection_pass && hit_world_disc.z < u_water_clip_z) {
			discard;
		}
		float blur_u = float(rotor_b) / 15.0;
		float ang = atan(p_disc_loc.y, p_disc_loc.x);
		float streak = 0.35 + 0.65 * abs(sin(2.0 * ang));
		float r_fade = 1.0 - smoothstep(u_rotor_sweep_radius * 0.72, u_rotor_sweep_radius, r_d);
		float dens = blur_u * (0.18 + 0.34 * streak) * r_fade;
		float dither_disc = bayer4x4(ivec2(floor(p_disc_loc.xy)));
		if (dither_disc >= dens) {
			discard;
		}
		float d_cam_disc = dot(hit_world_disc - cam_center_vs, cam_to_cam_vs);
		float u_depth_disc = clamp((depth_range.y - d_cam_disc) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth_disc) : u_depth_disc;
		vec3 disc_rgb = mix(vec3(0.16, 0.19, 0.23), vec3(0.42, 0.46, 0.52), streak) * (ambient_color + sun_color * 0.65);
		ALBEDO = clamp(disc_rgb, 0.0, 1.0);
	} else {
		vec3 pos_g = o_g + t * d;
		vec3 hit_loc_phys = vec3(pos_g.x - pivot_grid.x, pos_g.y - pivot_grid.y, (pos_g.z - pivot_grid.z) * eff_dz);
		vec3 hit_world_vs = v_part_origin_vs + rot_vs * hit_loc_phys;
		if (u_reflection_pass && hit_world_vs.z < u_water_clip_z - 0.15) {
			discard;
		}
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

		// Phase 5A: Closed-loop 4-phase tread lug shading matching Impostor bit-for-bit on mat_id == 5!
		if (tread_en != 0 && mat_id == tread_mat_id) {
			float dir_sign = (hit_loc_phys.z > tread_mid_z) ? 1.0 : -1.0;
			int lug = int(floor(hit_loc_phys.y - dir_sign * float(tread_ph))) & 3;
			float lug_mul = (lug == 0) ? 0.84 : ((lug == 2) ? 1.14 : 1.0);
			rgb = clamp(rgb * lug_mul, 0.0, 1.0);
		}
		if (damage_q < 0) { rgb = vec3(0.0); }

		vec3 n_world = normalize(transpose(inv_rot_vs) * n_loc);
		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		vec3 n_vr = normalize(vec3(c_cam * n_world.x - s_cam * n_world.y, s_cam * n_world.x + c_cam * n_world.y, n_world.z));

		vec4 mat_p = material_lut[clamp(mat_id, 0, 15)];
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		float sin_e = max(0.15, sin(elev_rad));
		// Exact view vector in reflection pass flips Z -> -sin(E) so underside speculars match mirror ray!
		vec3 view_vr = normalize(vec3(0.0, cos(elev_rad), u_reflection_pass ? -sin_e : sin_e));
		vec3 half_v = normalize(sun_dir_vr + view_vr);
		float spec = pow(max(0.0, dot(n_vr, half_v)), mix(64.0, 6.0, mat_p.x)) * mat_p.y * step(0.01, ndotl);

		// Gate 3.3: Unified RG16F Shadow Mask (+Z_w * k_throw coplanarity)
		float shadow_mul = 1.0;
		if (!u_reflection_pass && shadow_strength > 0.001 && hit_world_vs.z > 0.25) {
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

		// AO-Safe Unified Lightfield: object-space Bayer 4x4 eliminates dither boiling during camera pan!
		float dither_obj = bayer4x4(ivec2(floor(hit_loc_phys.xy + vec2(hit_loc_phys.z, 0.0))));
		float ndotl_q = quantize_light_scalar(ndotl, shading_bands, dither_obj);
		float spec_q = (shading_bands > 1) ? quantize_light_scalar(spec, max(2, shading_bands - 1), dither_obj) : spec;

		// Dynamic Battle Point Lights (<=32) rotated via exact R_z(+cam_yaw) directly into n_vr frame!
		vec3 pt_light = vec3(0.0);
		int plc = clamp(point_light_count, 0, 32);
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - hit_world_vs;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float dist = sqrt(dist2);
				float att = clamp(1.0 - dist / rad, 0.0, 1.0);
				att = att * att;
				vec3 d_vr = vec3(c_cam * d_w.x - s_cam * d_w.y, s_cam * d_w.x + c_cam * d_w.y, d_w.z);
				float l_dot = max(0.0, dot(n_vr, d_vr / max(1e-4, dist)));
				float p_term = quantize_light_scalar(att * (0.25 + 0.75 * l_dot), shading_bands, dither_obj);
				vec4 pl_ci = point_lights_col_i[li];
				pt_light += pl_ci.rgb * (pl_ci.a * p_term);
			}
		}

		vec3 refl_bounce = u_reflection_pass ? (max(0.0, -n_world.z) * vec3(0.28, 0.38, 0.46) + vec3(0.08, 0.12, 0.16)) : vec3(0.0);
		vec3 lit = rgb * (ambient_color + refl_bounce + (sun_color * (0.38 + 0.82 * ndotl_q) + vec3(spec_q * 0.45)) * shadow_mul + pt_light);
		vec3 final_rgb = clamp(mix(lit, rgb + rgb * (0.42 * em_w), em_w), 0.0, 1.0);
		if (debug_tint_mode > 0 && !u_reflection_pass) {
			// Cyan = Live 3D Ray-March (ease == 1), Yellow = 0.15s Handback Slew (0 < ease < 1)
			vec3 tint = (hb_ease > 0.99) ? vec3(0.22, 0.91, 1.0) : vec3(0.98, 0.85, 0.20);
			final_rgb = mix(final_rgb, tint, 0.34);
		}
		ALBEDO = final_rgb;
	}
}
