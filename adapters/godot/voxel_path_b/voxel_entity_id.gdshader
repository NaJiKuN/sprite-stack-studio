shader_type spatial;
render_mode unshaded, depth_draw_always, cull_disabled;

// VoxelStack Studio v1.0 — Lightweight EntityID Pass Shader for Paired Low-Res 1:1 SubViewport
// Shares exact MultiMesh RIDs & DEPTH formula (with u_reversed_z) so Forward+ & Mobile both get
// exact V7 EntityID+Depth Outlines that intersect cleanly with HeightMap terrain and GPUParticles3D.

const float HEIGHT_QUANT_STEP = 0.125;
const float Z_LOCAL_BIAS = -128.0;

uniform bool is_impostor = true;
uniform sampler2D atlas_tex0 : filter_nearest;
uniform sampler2D atlas_tex1 : filter_nearest;
uniform sampler3D grid_tex3d : filter_nearest;
uniform int grid_mode = 0;
uniform ivec3 grid_dims = ivec3(32, 32, 32);
uniform vec3 pivot_grid = vec3(16.0, 16.0, 0.0);
uniform vec3 box_center_offset_gd = vec3(0.0, 16.0, 0.0);
uniform float canonical_dz = 1.0;

uniform vec3 cam_center_vs = vec3(0.0);
uniform vec3 cam_to_cam_vs = vec3(0.0, 0.7337, 0.6794);
uniform float elev_rad = 0.747;
uniform vec2 depth_range = vec2(-1024.0, 1024.0);
uniform bool u_reversed_z = true;

varying vec2 v_uv;
varying vec2 v_delta_screen;
varying float v_pivot_depth;
varying float v_z_min;
varying flat float v_scale;
varying flat float v_entity_id_raw;
varying flat int v_frame_z_offset;
varying vec3 v_world_g;
varying vec3 v_rot_c0;
varying vec3 v_rot_c1;
varying vec3 v_rot_c2;
varying vec3 v_inv_c0;
varying vec3 v_inv_c1;
varying vec3 v_inv_c2;
varying vec3 v_part_origin_vs;
varying float v_cutaway_z;

ivec2 decode_grid_cell(ivec3 c) {
	vec4 g = texelFetch(grid_tex3d, ivec3(c.x, c.y, c.z + v_frame_z_offset), 0);
	int r = int(round(g.r * 255.0));
	if (grid_mode == 0) {
		int v16 = r | (int(round(g.g * 255.0)) << 8);
		if (v16 == 0) return ivec2(0, 0);
		if (v16 <= 255) return ivec2(1, v16);
		return ivec2(2, v16 - 256);
	}
	if (r == 0) return ivec2(0, 0);
	if (r < 255) return ivec2(1, r);
	return ivec2(2, 0);
}

void vertex() {
	// Packed 20-float MultiMesh convention (v1.4.0):
	// - Impostor: INSTANCE_CUSTOM = (uv_min_x, uv_min_y, ±uv_w, uv_h), COLOR.a = raw 11-bit code (slot10 | sel<<10 in 0..2047)
	// - OBB:      INSTANCE_CUSTOM = (code11_raw, cutaway_z, restack_spacing, (code9 | frame_idx6<<9)*4 + hb_ease)
	if (is_impostor) {
		vec2 cell_uv = vec2(UV.x, 1.0 - UV.y);
		v_uv = INSTANCE_CUSTOM.xy + cell_uv * vec2(abs(INSTANCE_CUSTOM.z), INSTANCE_CUSTOM.w);
		float q_w = length(MODEL_MATRIX[0].xyz);
		float q_h = length(MODEL_MATRIX[1].xyz);
		v_scale = max(1e-4, q_w / max(1e-4, abs(INSTANCE_CUSTOM.z) * 2048.0));
		v_delta_screen = vec2(VERTEX.x * q_w, VERTEX.y * q_h);
		v_entity_id_raw = COLOR.a;
		v_frame_z_offset = 0;
		vec3 g_orig = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
		vec3 vs_orig = vec3(g_orig.x, g_orig.z, g_orig.y);
		v_pivot_depth = dot(vs_orig - cam_center_vs, cam_to_cam_vs);
		v_z_min = Z_LOCAL_BIAS;
	} else {
		VERTEX += box_center_offset_gd;
		v_world_g = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		vec3 g_orig = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
		v_part_origin_vs = vec3(g_orig.x, g_orig.z, g_orig.y);
		mat3 sw = mat3(vec3(1.0, 0.0, 0.0), vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0));
		mat3 rot_vs = sw * mat3(MODEL_MATRIX) * sw;
		mat3 inv_rot = inverse(rot_vs);
		v_rot_c0 = rot_vs[0]; v_rot_c1 = rot_vs[1]; v_rot_c2 = rot_vs[2];
		v_inv_c0 = inv_rot[0]; v_inv_c1 = inv_rot[1]; v_inv_c2 = inv_rot[2];
		v_entity_id_raw = INSTANCE_CUSTOM.x;
		int micro15 = max(0, int(floor(INSTANCE_CUSTOM.w * 0.25 + 1e-4)));
		int frame_idx6 = (micro15 >> 9) & 63;
		v_frame_z_offset = frame_idx6 * grid_dims.z;
		v_cutaway_z = INSTANCE_CUSTOM.y;
		v_scale = 1.0;
	}
}

void fragment() {
	int code11 = clamp(int(round(v_entity_id_raw)), 0, 2047);
	int slot10 = code11 & 1023;
	// Blueprints (1022/1023) NEVER write EntityID or occlude clicking units underneath!
	// Friendly stealth units write solid slot10 -> 100% pixel-clickable over factories; outline filtered in compositor!
	if (slot10 >= 1022) {
		discard;
	}
	float u_depth_out = 1.0;
	if (is_impostor) {
		vec4 t0 = texture(atlas_tex0, v_uv);
		vec4 t1 = texture(atlas_tex1, v_uv);
		int h12 = ((int(round(t1.a * 255.0)) & 15) << 8) | int(round(t0.a * 255.0));
		if (h12 == 0) discard;
		float local_z = (v_z_min + float(h12 - 1) * HEIGHT_QUANT_STEP) * v_scale;
		float sin_e = max(0.15, sin(elev_rad));
		float delta_d = (local_z - v_delta_screen.y * cos(elev_rad)) / sin_e;
		float d_cam = v_pivot_depth + delta_d;
		u_depth_out = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth_out) : u_depth_out;
	} else {
		mat3 rot_vs = mat3(v_rot_c0, v_rot_c1, v_rot_c2);
		mat3 inv_rot = mat3(v_inv_c0, v_inv_c1, v_inv_c2);
		vec3 hit_back_vs = vec3(v_world_g.x, v_world_g.z, v_world_g.y);
		vec3 ray_dir_w = normalize(-cam_to_cam_vs);
		vec3 ray_orig_w = hit_back_vs - ray_dir_w * 256.0;
		float inv_dz = 1.0 / max(1e-4, canonical_dz);
		vec3 o_loc = inv_rot * (ray_orig_w - v_part_origin_vs);
		vec3 d_loc = inv_rot * ray_dir_w;
		vec3 o_g = vec3(o_loc.x, o_loc.y, o_loc.z * inv_dz) + pivot_grid;
		vec3 d = normalize(vec3(d_loc.x, d_loc.y, d_loc.z * inv_dz));
		int z_lim = (v_cutaway_z > 0.5) ? min(int(round(v_cutaway_z)), grid_dims.z) : grid_dims.z;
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
		for (int iter = 0; iter < 384; iter++) {
			if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || c.z < 0 || c.z >= dims.z) break;
			ivec2 cell = decode_grid_cell(c);
			if (cell.x == 2 || cell.x == 0) { hit = true; break; }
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
				int win = 0; float tj = tx;
				if (ty < tj) { tj = ty; win = 1; }
				if (tz < tj) { tj = tz; win = 2; }
				t = max(t, tj);
				ivec3 lo = c - ivec3(dist - 1); ivec3 hi = c + ivec3(dist - 1);
				ivec3 cn = clamp(ivec3(floor(o_g + t * d)), lo, hi);
				if (win == 0) cn.x = (step_dir.x > 0) ? b_far.x : (b_far.x - 1);
				else if (win == 1) cn.y = (step_dir.y > 0) ? b_far.y : (b_far.y - 1);
				else cn.z = (step_dir.z > 0) ? b_far.z : (b_far.z - 1);
				c = cn;
				next_b = vec3(step_dir.x > 0 ? float(c.x + 1) : float(c.x), step_dir.y > 0 ? float(c.y + 1) : float(c.y), step_dir.z > 0 ? float(c.z + 1) : float(c.z));
				t_max = vec3(abs(d.x) > 1e-7 ? (next_b.x - o_g.x) * inv_d.x : 1e20, abs(d.y) > 1e-7 ? (next_b.y - o_g.y) * inv_d.y : 1e20, abs(d.z) > 1e-7 ? (next_b.z - o_g.z) * inv_d.z : 1e20);
			} else {
				if (t_max.x <= t_max.y && t_max.x <= t_max.z) { t = max(t, t_max.x); c.x += step_dir.x; t_max.x += t_delta.x; }
				else if (t_max.y <= t_max.z) { t = max(t, t_max.y); c.y += step_dir.y; t_max.y += t_delta.y; }
				else { t = max(t, t_max.z); c.z += step_dir.z; t_max.z += t_delta.z; }
			}
		}
		if (!hit) discard;
		vec3 pos_g = o_g + t * d;
		vec3 hit_loc_phys = vec3(pos_g.x - pivot_grid.x, pos_g.y - pivot_grid.y, (pos_g.z - pivot_grid.z) * canonical_dz);
		vec3 hit_world_vs = v_part_origin_vs + rot_vs * hit_loc_phys;
		float d_cam = dot(hit_world_vs - cam_center_vs, cam_to_cam_vs);
		u_depth_out = clamp((depth_range.y - d_cam) / max(1e-4, depth_range.y - depth_range.x), 0.0, 1.0);
		DEPTH = u_reversed_z ? (1.0 - u_depth_out) : u_depth_out;
	}
	int sel = (code11 >> 10) & 1;
	int d13 = clamp(int(round(u_depth_out * 8190.0)) + 1, 1, 8191);
	int g_byte = ((slot10 >> 7) & 7) | (((d13 >> 8) & 31) << 3);
	int b_byte = d13 & 255;
	ALBEDO = vec3(
		float((slot10 & 127) | (sel << 7)) / 255.0,
		float(g_byte) / 255.0,
		float(b_byte) / 255.0
	);
}
