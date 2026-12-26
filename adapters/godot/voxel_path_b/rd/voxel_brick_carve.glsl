#version 450

// VoxelStack Studio v1.4.3 -- 4-Pass Separable Chebyshev L-inf Carve & Distance Field Kernel
//
// Operates on Vulkan-Core mandatory `RGBA8` (`grid_mode == 1`, `TEXTURE_USAGE_STORAGE_BIT`):
//   - r == 0         : Interior solid (exposed on carve -> shaded with interior_rgb + 4-tap cavity AO)
//   - 1 <= r <= 254  : Air voxel with exact/conservative Chebyshev L-inf distance (NEVER 255!)
//   - r == 255       : Surface skin voxel (`skin_idx = g | b<<8 | a<<16`)
//
// Zero shared memory (fixed 34^3 ping-pong SSBO A/B = 157 KB each, <= 32^3 sub-box chunking):
//   Pass 0: Carve (sphere or AABB) inside B & init 1-vox halo H = [b_min-1 .. b_max] into d_a
//   Pass 1: 1D X separable sweep  (d_a -> d_b)
//   Pass 2: 1D Y separable sweep  (d_b -> d_a)
//   Pass 3: 1D Z separable sweep + writeback strictly inside B (air only -> r in [1..254])
//
// Globally proves `df_new <= df_exact` across the entire volume & across multi-chunk carves (0 ray tunneling!).

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;

layout(set = 0, binding = 0, rgba8) uniform image3D u_grid3d;
layout(set = 0, binding = 1, std430) buffer ScratchA { uint d_a[]; };
layout(set = 0, binding = 2, std430) buffer ScratchB { uint d_b[]; };

layout(push_constant, std430) uniform CarveParams {
	ivec4 box_min_pass;   // xyz = b_min, w = pass_idx (0..3)
	ivec4 box_size_mode;  // xyz = b_size (<=32), w = op_mode (0=sphere, 1=aabb_erase, 2=recompute_only)
	ivec4 grid_dims_pad;  // xyz = W, D, Z, w = frame_z_offset
	vec4  shape_a;        // sphere: (cx, cy, cz, radius) | aabb: (min.x, min.y, min.z, 0)
	vec4  shape_b;        // aabb: (max.x, max.y, max.z, 0)
} pc;

uint lidx(int lx, int ly, int lz, int hx, int hy) {
	return uint(lx + hx * (ly + hy * lz));
}

void main() {
	int pass_idx = pc.box_min_pass.w;
	ivec3 b_min = pc.box_min_pass.xyz;
	ivec3 b_size = pc.box_size_mode.xyz;
	int op_mode = pc.box_size_mode.w;
	ivec3 dims = pc.grid_dims_pad.xyz;
	int fz_off = pc.grid_dims_pad.w;

	int hx = b_size.x + 2;
	int hy = b_size.y + 2;
	int hz = b_size.z + 2;

	if (pass_idx == 0) {
		ivec3 lp = ivec3(gl_GlobalInvocationID.xyz);
		if (lp.x >= hx || lp.y >= hy || lp.z >= hz) {
			return;
		}
		ivec3 gp = b_min - ivec3(1) + lp;
		uint d0 = 254u;
		bool in_vol = (gp.x >= 0 && gp.x < dims.x && gp.y >= 0 && gp.y < dims.y && gp.z >= 0 && gp.z < dims.z);
		if (in_vol) {
			bool in_box = (lp.x >= 1 && lp.x <= b_size.x && lp.y >= 1 && lp.y <= b_size.y && lp.z >= 1 && lp.z <= b_size.z);
			bool carved = false;
			if (in_box) {
				if (op_mode == 0) {
					vec3 dp = (vec3(gp) + vec3(0.5)) - pc.shape_a.xyz;
					carved = (dot(dp, dp) <= pc.shape_a.w * pc.shape_a.w);
				} else if (op_mode == 1) {
					carved = (
						float(gp.x) >= pc.shape_a.x && float(gp.x) < pc.shape_b.x &&
						float(gp.y) >= pc.shape_a.y && float(gp.y) < pc.shape_b.y &&
						float(gp.z) >= pc.shape_a.z && float(gp.z) < pc.shape_b.z
					);
				}
			}
			ivec3 gc = ivec3(gp.x, gp.y, gp.z + fz_off);
			if (carved) {
				d0 = 254u;
				imageStore(u_grid3d, gc, vec4(1.0 / 255.0, 0.0, 0.0, 0.0));
			} else {
				vec4 g = imageLoad(u_grid3d, gc);
				int r = int(round(g.r * 255.0));
				if (r == 0 || r == 255) {
					d0 = 0u;
				} else if (in_box) {
					d0 = 254u;
				} else {
					d0 = uint(clamp(r, 1, 254));
				}
			}
		}
		d_a[lidx(lp.x, lp.y, lp.z, hx, hy)] = d0;
		return;
	}

	if (pass_idx == 1) {
		ivec3 lp = ivec3(gl_GlobalInvocationID.xyz);
		if (lp.x >= hx || lp.y >= hy || lp.z >= hz) {
			return;
		}
		uint best = 254u;
		for (int kx = 0; kx < hx; kx++) {
			uint v = max(d_a[lidx(kx, lp.y, lp.z, hx, hy)], uint(abs(lp.x - kx)));
			best = min(best, v);
		}
		d_b[lidx(lp.x, lp.y, lp.z, hx, hy)] = best;
		return;
	}

	if (pass_idx == 2) {
		ivec3 lp = ivec3(gl_GlobalInvocationID.xyz);
		if (lp.x >= hx || lp.y >= hy || lp.z >= hz) {
			return;
		}
		uint best = 254u;
		for (int ky = 0; ky < hy; ky++) {
			uint v = max(d_b[lidx(lp.x, ky, lp.z, hx, hy)], uint(abs(lp.y - ky)));
			best = min(best, v);
		}
		d_a[lidx(lp.x, lp.y, lp.z, hx, hy)] = best;
		return;
	}

	// Pass 3: 1D Z sweep + writeback strictly inside B (solid voxels left untouched, air strictly in [1..254])
	ivec3 ip = ivec3(gl_GlobalInvocationID.xyz);
	if (ip.x >= b_size.x || ip.y >= b_size.y || ip.z >= b_size.z) {
		return;
	}
	ivec3 lp = ip + ivec3(1);
	ivec3 gp = b_min + ip;
	if (gp.x < 0 || gp.x >= dims.x || gp.y < 0 || gp.y >= dims.y || gp.z < 0 || gp.z >= dims.z) {
		return;
	}
	if (d_a[lidx(lp.x, lp.y, lp.z, hx, hy)] == 0u) {
		return;
	}
	uint best = 254u;
	for (int kz = 0; kz < hz; kz++) {
		uint v = max(d_a[lidx(lp.x, lp.y, kz, hx, hy)], uint(abs(lp.z - kz)));
		best = min(best, v);
	}
	uint r_out = clamp(best, 1u, 254u);
	imageStore(u_grid3d, ivec3(gp.x, gp.y, gp.z + fz_off), vec4(float(r_out) / 255.0, 0.0, 0.0, 0.0));
}
