#version 450

// VoxelStack Studio v1.0 -- Godot 4.3+ RenderingDevice Compute Shader: 2xRGBA8 Impostor Baker
// Writes bit-exact raw RGBA8_UNORM directly into Texture2DRD (zero sRGB / Tonemap corruption!).
// Uses exact Strict Single-Axis 3D DDA + Integer Chebyshev L-inf Slab Jump (Gates 1.1, 2.1, 2.2).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

const float HEIGHT_QUANT_STEP = 0.125;

layout(set = 0, binding = 0) uniform sampler3D u_grid3d;
layout(set = 0, binding = 1) uniform sampler2D u_skin0;
layout(set = 0, binding = 2) uniform sampler2D u_skin1;
layout(set = 0, binding = 3, rgba8) uniform writeonly image2D u_atlas_tex0;
layout(set = 0, binding = 4, rgba8) uniform writeonly image2D u_atlas_tex1;

layout(push_constant, std430) uniform BakeParams {
	ivec4 slot_rect;     // xy = slot pixel origin inside 2048^2 page, zw = cellW, cellH
	ivec4 grid_info;     // xyz = W, D, Z, w = grid_mode (bit 0) | (frame_z_offset << 1)
	vec4 pivot_dz;       // xyz = pivot_bake_grid, w = canonical_dz
	vec4 cell_center_z;  // xy = cell_center_px, z = z_min_local, w = elev_rad
	vec4 angle_pad;      // x = rel_yaw_rad, yzw = interior_rgb (v1.4.3 carved interior shading!)
} pc;

vec3 decode_octahedral(vec2 enc) {
	vec2 f = enc * 2.0 - 1.0;
	float z = 1.0 - abs(f.x) - abs(f.y);
	if (z < 0.0) {
		vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
		f += (-z) * (-s);
	}
	return normalize(vec3(f, z));
}

vec2 encode_octahedral(vec3 n) {
	float s = abs(n.x) + abs(n.y) + abs(n.z);
	vec2 p = n.xy / max(1e-6, s);
	if (n.z < 0.0) {
		vec2 sg = vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
		p = (1.0 - abs(p.yx)) * sg;
	}
	return clamp(p * 0.5 + 0.5, 0.0, 1.0);
}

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
	int idx = int(round(g.g * 255.0)) | (int(round(g.b * 255.0)) << 8) | (int(round(g.a * 255.0)) << 16);
	return ivec2(2, idx);
}

void main() {
	ivec2 lp = ivec2(gl_GlobalInvocationID.xy);
	// Clear 1px gutter border as well as cell interior: invocation covers [0..cellW+1, 0..cellH+1]
	ivec2 dst_px = pc.slot_rect.xy - ivec2(1) + lp;
	if (lp.x > pc.slot_rect.z + 1 || lp.y > pc.slot_rect.w + 1) {
		return;
	}
	if (lp.x == 0 || lp.y == 0 || lp.x > pc.slot_rect.z || lp.y > pc.slot_rect.w) {
		imageStore(u_atlas_tex0, dst_px, vec4(0.0));
		imageStore(u_atlas_tex1, dst_px, vec4(0.0));
		return;
	}

	vec2 cell_px = vec2(float(lp.x - 1) + 0.5, float(lp.y - 1) + 0.5);
	float sx = cell_px.x - pc.cell_center_z.x;
	float sy_up = cell_px.y - pc.cell_center_z.y;

	float elev = pc.cell_center_z.w;
	float sin_e = sin(elev);
	float cos_e = cos(elev);
	vec3 ray_orig_vr = vec3(sx, -sy_up * sin_e, sy_up * cos_e) + 256.0 * vec3(0.0, cos_e, sin_e);
	vec3 ray_dir_vr = vec3(0.0, -cos_e, -sin_e);

	float rel_yaw = pc.angle_pad.x;
	float cy = cos(-rel_yaw);
	float sy = sin(-rel_yaw);
	vec3 o_loc = vec3(cy * ray_orig_vr.x - sy * ray_orig_vr.y, sy * ray_orig_vr.x + cy * ray_orig_vr.y, ray_orig_vr.z);
	vec3 d_loc = vec3(cy * ray_dir_vr.x - sy * ray_dir_vr.y, sy * ray_dir_vr.x + cy * ray_dir_vr.y, ray_dir_vr.z);

	float can_dz = max(1e-4, pc.pivot_dz.w);
	float inv_dz = 1.0 / can_dz;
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
				imageStore(u_atlas_tex0, dst_px, vec4(0.0));
				imageStore(u_atlas_tex1, dst_px, vec4(0.0));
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
		imageStore(u_atlas_tex0, dst_px, vec4(0.0));
		imageStore(u_atlas_tex1, dst_px, vec4(0.0));
		return;
	}

	float t = max(0.0, t_enter);
	ivec3 step_dir = ivec3(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1, d.z >= 0.0 ? 1 : -1);
	vec3 face_n = vec3(0.0, 0.0, 1.0);
	ivec3 c = clamp(ivec3(floor(o_g + t * d)), ivec3(0), dims - ivec3(1));
	if (t_enter > 0.0 && enter_axis >= 0) {
		if (enter_axis == 0) { c.x = (step_dir.x > 0) ? 0 : (dims.x - 1); face_n = vec3(-float(step_dir.x), 0.0, 0.0); }
		else if (enter_axis == 1) { c.y = (step_dir.y > 0) ? 0 : (dims.y - 1); face_n = vec3(0.0, -float(step_dir.y), 0.0); }
		else if (enter_axis == 2) { c.z = (step_dir.z > 0) ? 0 : (dims.z - 1); face_n = vec3(0.0, 0.0, -float(step_dir.z)); }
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
	for (int iter = 0; iter < 384; iter++) {
		if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || c.z < 0 || c.z >= dims.z) break;
		ivec2 cell = decode_grid_cell(c, grid_mode, frame_z_offset);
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

	if (!hit || (!is_interior && skin_idx < 0)) {
		imageStore(u_atlas_tex0, dst_px, vec4(0.0));
		imageStore(u_atlas_tex1, dst_px, vec4(0.0));
		return;
	}

	vec3 albedo_out;
	vec3 n_loc;
	float s1_b_out;
	int mat_byte;
	if (is_interior) {
		// Exact parity with voxel_raymarch.gdshader: 4-tap local u_grid3d cavity AO + scorch variation!
		ivec3 fn_i = ivec3(round(face_n));
		ivec3 c_front = c + fn_i;
		ivec3 t1 = (abs(face_n.x) > 0.5) ? ivec3(0, 1, 0) : ivec3(1, 0, 0);
		ivec3 t2 = (abs(face_n.z) > 0.5) ? ivec3(0, 1, 0) : ivec3(0, 0, 1);
		float occ = 0.0;
		ivec3 nbs[4] = ivec3[4](c_front + t1, c_front - t1, c_front + t2, c_front - t2);
		for (int ni = 0; ni < 4; ni++) {
			ivec3 nb = nbs[ni];
			if (nb.x >= 0 && nb.x < dims.x && nb.y >= 0 && nb.y < dims.y && nb.z >= 0 && nb.z < dims.z) {
				if (decode_grid_cell(nb, grid_mode, frame_z_offset).x != 1) {
					occ += 1.0;
				}
			}
		}
		float cav_ao = 1.0 - 0.14 * occ;
		float h_sc = fract(sin(dot(vec3(c), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float scorch = 0.78 + 0.28 * h_sc;
		vec3 base_int = (dot(pc.angle_pad.yzw, pc.angle_pad.yzw) > 0.001) ? pc.angle_pad.yzw : vec3(0.28, 0.30, 0.33);
		albedo_out = clamp(base_int * (cav_ao * scorch), 0.0, 1.0);
		n_loc = face_n;
		s1_b_out = 0.0;
		mat_byte = 6 << 4; // Concrete / exposed rubble matte
	} else {
		ivec2 st = ivec2(skin_idx & 1023, skin_idx >> 10);
		vec4 s0 = texelFetch(u_skin0, st, 0);
		vec4 s1 = texelFetch(u_skin1, st, 0);
		albedo_out = s0.rgb;
		n_loc = decode_octahedral(s1.rg);
		s1_b_out = s1.b;
		mat_byte = int(round(s1.a * 255.0)) & 0xF0;
	}

	// Rotate Part-Local physical normal into View-Relative space by R_z(+rel_yaw)
	float cp = cos(rel_yaw);
	float sp = sin(rel_yaw);
	vec3 n_vr = normalize(vec3(cp * n_loc.x - sp * n_loc.y, sp * n_loc.x + cp * n_loc.y, n_loc.z));
	vec2 oct_vr = encode_octahedral(n_vr);

	vec3 pos_g = o_g + t * d;
	float local_z_phys = (pos_g.z - pc.pivot_dz.z) * can_dz;
	int h12 = clamp(int(round((local_z_phys - pc.cell_center_z.z) / HEIGHT_QUANT_STEP)) + 1, 1, 4095);
	int h_lo = h12 & 255;
	int h_hi = (h12 >> 8) & 15;

	imageStore(u_atlas_tex0, dst_px, vec4(albedo_out, float(h_lo) / 255.0));
	imageStore(u_atlas_tex1, dst_px, vec4(oct_vr, s1_b_out, float(mat_byte | h_hi) / 255.0));
}
