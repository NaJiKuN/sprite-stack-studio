#version 450

// VoxelStack Studio v1.0 -- Godot 4.3+ RenderingDevice Compute Shader: Sun-Relative Surface-Voxel Shadow Baker
// Bakes exact sun-dropped voxel silhouette into R8_UNORM 2048^2 Shadow Atlas (0% invalidation on camera turn!).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler3D u_grid3d;
layout(set = 0, binding = 1, r8) uniform writeonly image2D u_shadow_atlas;

layout(push_constant, std430) uniform ShadowBakeParams {
	ivec4 slot_rect;     // xy = slot pixel origin inside 2048^2 page, zw = cellW, cellH
	ivec4 grid_info;     // xyz = W, D, Z, w = grid_mode (bit 0) | (frame_z_offset << 1)
	vec4 pivot_dz;       // xyz = pivot_grid, w = canonical_dz
	vec4 center_angles;  // xy = cell_center_px, z = sun_rel_yaw_rad, w = sun_elev_rad
} pc;

ivec2 decode_grid_cell(ivec3 c, int grid_mode, int frame_z_offset) {
	vec4 g = texelFetch(u_grid3d, ivec3(c.x, c.y, c.z + frame_z_offset), 0);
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
	return ivec2(2, 0);
}

void main() {
	ivec2 lp = ivec2(gl_GlobalInvocationID.xy);
	ivec2 dst_px = pc.slot_rect.xy - ivec2(1) + lp;
	if (lp.x > pc.slot_rect.z + 1 || lp.y > pc.slot_rect.w + 1) {
		return;
	}
	if (lp.x == 0 || lp.y == 0 || lp.x > pc.slot_rect.z || lp.y > pc.slot_rect.w) {
		imageStore(u_shadow_atlas, dst_px, vec4(0.0));
		return;
	}

	float gu = float(lp.x - 1) + 0.5 - pc.center_angles.x;
	float gv = float(lp.y - 1) + 0.5 - pc.center_angles.y;

	float el = clamp(pc.center_angles.w, 0.4887, 1.4835); // [28 deg, 85 deg]
	vec3 sun_dir_rel = vec3(cos(el), 0.0, sin(el));
	vec3 o_sun = vec3(gu, gv, 0.0) + 512.0 * sun_dir_rel;

	float sun_rel_yaw = pc.center_angles.z;
	float cy = cos(-sun_rel_yaw);
	float sy = sin(-sun_rel_yaw);
	vec3 o_loc = vec3(cy * o_sun.x - sy * o_sun.y, sy * o_sun.x + cy * o_sun.y, o_sun.z);
	vec3 d_loc = -vec3(cy * sun_dir_rel.x - sy * sun_dir_rel.y, sy * sun_dir_rel.x + cy * sun_dir_rel.y, sun_dir_rel.z);

	float inv_dz = 1.0 / max(1e-4, pc.pivot_dz.w);
	vec3 o_g = vec3(o_loc.x, o_loc.y, o_loc.z * inv_dz) + pc.pivot_dz.xyz;
	vec3 d = normalize(vec3(d_loc.x, d_loc.y, d_loc.z * inv_dz));
	ivec3 dims = pc.grid_info.xyz;
	int grid_mode = pc.grid_info.w & 1;
	int frame_z_offset = pc.grid_info.w >> 1;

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
			if (oa < 0.0 || oa >= bm) {
				imageStore(u_shadow_atlas, dst_px, vec4(0.0));
				return;
			}
		} else {
			float t0 = (0.0 - oa) * id;
			float t1 = (bm - oa) * id;
			if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
			if (t0 > t_enter) { t_enter = t0; enter_axis = a; }
			if (t1 < t_exit) { t_exit = t1; }
		}
	}
	if (t_exit < max(0.0, t_enter)) {
		imageStore(u_shadow_atlas, dst_px, vec4(0.0));
		return;
	}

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
		ivec2 cell = decode_grid_cell(c, grid_mode, frame_z_offset);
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
			int win = 0;
			float tj = tx;
			if (ty < tj) { tj = ty; win = 1; }
			if (tz < tj) { tj = tz; win = 2; }
			t = max(t, tj);
			ivec3 lo = c - ivec3(dist - 1);
			ivec3 hi = c + ivec3(dist - 1);
			ivec3 cn = clamp(ivec3(floor(o_g + t * d)), lo, hi);
			if (win == 0) cn.x = (step_dir.x > 0) ? b_far.x : (b_far.x - 1);
			else if (win == 1) cn.y = (step_dir.y > 0) ? b_far.y : (b_far.y - 1);
			else cn.z = (step_dir.z > 0) ? b_far.z : (b_far.z - 1);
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
				t = max(t, t_max.x); c.x += step_dir.x; t_max.x += t_delta.x;
			} else if (t_max.y <= t_max.z) {
				t = max(t, t_max.y); c.y += step_dir.y; t_max.y += t_delta.y;
			} else {
				t = max(t, t_max.z); c.z += step_dir.z; t_max.z += t_delta.z;
			}
		}
	}

	float packed_h = 0.0;
	if (hit) {
		float z_hit_phys = ((o_g + t * d).z - pc.pivot_dz.z) * pc.pivot_dz.w;
		if (c.z == 0 && pc.pivot_dz.z <= 1.05) {
			z_hit_phys = max(z_hit_phys, 1.0);
		}
		int h8 = clamp(int(round((z_hit_phys + 16.0) * 2.0)) + 1, 1, 255);
		packed_h = float(h8) / 255.0;
	}
	imageStore(u_shadow_atlas, dst_px, vec4(packed_h, 0.0, 0.0, 1.0));
}
