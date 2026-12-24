#version 450

// VoxelStack Studio v1.3 -- RD Compute Shader: 512^2 @ 2.0 vox/tx Toroidal Water Wave PDE (`RG16F`, 2 MB ping-pong)
// - Covers full 1024x1024 world voxels (`960x960` usable inside 16-texel quadratic absorbing sponge -> 0 Yaw=45 deg loss!).
// - Strictly dimensionless 60 Hz Velocity-Verlet (`ALPHA = 0.36 <= 0.42`, zero erroneous `* dt` freeze!).
// - Shared even-2 toroidal origin aligns 2x2 bit-for-bit with `1024^2` `voxel_env_surf.glsl`.
// - Additive clamped bank-breach velocity surge on `A == 254` cells (never erases prior waves!).
// - Consumes `SplashRingSSBO` strictly when `consume_splashes == 1` (`substep == 0`, zero 30 FPS double-splash!).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D u_terrain_rg;
layout(set = 0, binding = 1, rgba8) uniform readonly image2D u_surf_cur;
layout(set = 0, binding = 2, rg16f) uniform readonly image2D u_wave_in;
layout(set = 0, binding = 3, rg16f) uniform writeonly image2D u_wave_out;

struct EnvEmitter {
	vec4 pos_radius;   // xyz = world_vs, w = radius_vs
	vec4 dir_strength; // xy = velocity/dir, z = strength, w = type (0=tread, 1=wake, 2=downwash, 3=explosion)
	vec4 extra;
};

layout(std430, set = 0, binding = 4) readonly buffer EmittersBuf {
	uint emitter_count;
	uint continuous_count;
	uint _pad1;
	uint _pad2;
	EnvEmitter emitters[];
} eb;

layout(std430, set = 0, binding = 5) readonly buffer SplashRingBuf {
	uint splash_count;
	uint splash_cap;
	uint _pad0;
	uint _pad1;
	vec4 splashes[]; // xy = world_xy, z = impulse_strength, w = radius_vs
} sb;

layout(push_constant, std430) uniform WavePC {
	ivec4 orig_prev;    // xy = origin_vs (even!), zw = prev_origin_vs (even!)
	ivec4 dims_flags;   // x = wave_sz (512), y = step_bits (bit0=consume_splashes, bit1=skip_impulses), z = grid_w-1, w = grid_d-1
	vec4 terrain_info;  // x = half_w, y = half_d, z = inv_cell, w = water_level_z
	vec4 wave_params;   // x = alpha (0.36 <= 0.42), y = damp (0.988), z = sponge_tx (16.0), w = flags (bit0=has_terr, bit1=reset)
} pc;

float sample_terrain_h(vec2 w_xy, bool has_terr) {
	if (!has_terr) return -10.0;
	vec2 max_f = vec2(float(pc.dims_flags.z) - 1e-4, float(pc.dims_flags.w) - 1e-4);
	vec2 f = clamp((w_xy + pc.terrain_info.xy) * pc.terrain_info.z, vec2(0.0), max_f);
	ivec2 i0 = ivec2(floor(f));
	ivec2 i1 = min(i0 + ivec2(1), ivec2(pc.dims_flags.z, pc.dims_flags.w));
	vec2 t = f - vec2(i0);
	float h00 = texelFetch(u_terrain_rg, i0, 0).r;
	float h10 = texelFetch(u_terrain_rg, ivec2(i1.x, i0.y), 0).r;
	float h01 = texelFetch(u_terrain_rg, ivec2(i0.x, i1.y), 0).r;
	float h11 = texelFetch(u_terrain_rg, i1, 0).r;
	return mix(mix(h00, h10, t.x), mix(h01, h11, t.x), t.y);
}

bool in_cur_wave(ivec2 wv_cell, int wsz) {
	ivec2 co_cell = pc.orig_prev.xy >> 1;
	return (wv_cell.x >= co_cell.x && wv_cell.x < co_cell.x + wsz
		&& wv_cell.y >= co_cell.y && wv_cell.y < co_cell.y + wsz);
}

bool in_prev_wave(ivec2 wv_cell, int wsz, bool reset_all) {
	if (reset_all) return false;
	ivec2 po_cell = pc.orig_prev.zw >> 1;
	return (wv_cell.x >= po_cell.x && wv_cell.x < po_cell.x + wsz
		&& wv_cell.y >= po_cell.y && wv_cell.y < po_cell.y + wsz);
}

void main() {
	ivec2 lid = ivec2(gl_GlobalInvocationID.xy);
	int wsz = pc.dims_flags.x;
	if (lid.x >= wsz || lid.y >= wsz) return;

	int wmask = wsz - 1;
	int smask = (wsz * 2) - 1;
	int flag_bits = int(round(pc.wave_params.w));
	bool has_terr = (flag_bits & 1) != 0;
	bool reset_all = (flag_bits & 2) != 0;

	ivec2 wv_vox0 = pc.orig_prev.xy + lid * 2;
	ivec2 wv_cell = wv_vox0 >> 1;
	ivec2 tw = ivec2(wv_cell.x & wmask, wv_cell.y & wmask);
	vec2 w_center = vec2(wv_vox0) + vec2(1.0);
	float water_z = pc.terrain_info.w;

	if (water_z <= -900.0) {
		imageStore(u_wave_out, tw, vec4(0.0));
		return;
	}

	// Inspect exact 2x2 sub-block in 1024^2 `env_surf` for wet coverage & 1-tick breach triggers (A == 254)
	int wet_cnt = 0;
	int breach_cnt = 0;
	float h_terr = sample_terrain_h(w_center, has_terr);
	for (int oy = 0; oy < 2; oy++) {
		for (int ox = 0; ox < 2; ox++) {
			ivec2 sv = wv_vox0 + ivec2(ox, oy);
			int ai = int(round(imageLoad(u_surf_cur, ivec2(sv.x & smask, sv.y & smask)).a * 255.0));
			if (ai >= 254) {
				wet_cnt += 1;
				if (ai == 254) breach_cnt += 1;
			}
		}
	}

	if (wet_cnt == 0) {
		imageStore(u_wave_out, tw, vec4(0.0));
		return;
	}

	vec2 cur = in_prev_wave(wv_cell, wsz, reset_all) ? imageLoad(u_wave_in, tw).rg : vec2(0.0);
	float h_c = cur.r;
	float v_c = cur.g;

	// Symmetric Neumann shoreline reflection on dry/out-of-window neighbors (Bug #4 fix: full 2x2 sub-block check + in_cur_wave!)
	const ivec2 d4[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
	float h_sum = 0.0;
	for (int k = 0; k < 4; k++) {
		ivec2 nc = wv_cell + d4[k];
		ivec2 nv0 = nc * 2;
		bool n_in_cur = in_cur_wave(nc, wsz);
		bool n_wet = false;
		if (n_in_cur) {
			for (int oy = 0; oy < 2 && !n_wet; oy++) {
				for (int ox = 0; ox < 2; ox++) {
					ivec2 nsv = nv0 + ivec2(ox, oy);
					int na = int(round(imageLoad(u_surf_cur, ivec2(nsv.x & smask, nsv.y & smask)).a * 255.0));
					if (na >= 254) {
						n_wet = true;
						break;
					}
				}
			}
		}
		if (n_in_cur && n_wet) {
			float nh = in_prev_wave(nc, wsz, reset_all) ? imageLoad(u_wave_in, ivec2(nc.x & wmask, nc.y & wmask)).r : 0.0;
			h_sum += nh;
		} else {
			h_sum += h_c * 0.92; // Symmetric soft shoreline reflection
		}
	}

	// 16-texel quadratic absorbing sponge border prevents toroidal wrap-around ghost waves!
	float sp_tx = max(1.0, pc.wave_params.z);
	float edge_d = float(min(min(lid.x, wsz - 1 - lid.x), min(lid.y, wsz - 1 - lid.y)));
	float sp_u = clamp(edge_d / sp_tx, 0.0, 1.0);
	float sponge_mul = mix(0.72, 1.0, sp_u * sp_u);

	// Strictly dimensionless 60 Hz Velocity-Verlet (alpha = 0.36 <= 0.42 -> unconditionally CFL-stable!)
	float alpha = min(pc.wave_params.x, 0.42);
	float damp = pc.wave_params.y;
	float lap = h_sum - 4.0 * h_c;
	float v_next = (v_c + alpha * lap) * damp * sponge_mul;

	// Additive clamped bank-breach velocity surge (never overwrites h or erases prior waves!)
	if (breach_cnt > 0) {
		float depth_sc = clamp((water_z - h_terr) * 0.25, 0.5, 2.0);
		v_next -= 0.10 * float(breach_cnt) * depth_sc;
	}

	// Dynamic world emitters (continuous on every 1/60s step, impulses strictly on step 0!)
	bool skip_imp = (pc.dims_flags.y & 2) != 0;
	uint raw_ecnt = skip_imp ? eb.continuous_count : eb.emitter_count;
	uint ecnt = min(raw_ecnt, 256u);
	for (uint i = 0u; i < ecnt; i++) {
		EnvEmitter em = eb.emitters[i];
		int etype = int(round(em.dir_strength.w));
		if (etype == 0) continue; // Dry tank treads don't directly disturb deep water unless type == 1
		vec2 dp = w_center - em.pos_radius.xy;
		float rad = max(2.0, em.pos_radius.w);
		float d2 = dot(dp, dp);
		if (d2 > rad * rad) continue;
		float dist = sqrt(d2);
		float falloff = 1.0 - dist / rad;
		float str = em.dir_strength.z;
		if (etype == 1) {
			// Ship / Amphibious bow wake & stern trough
			v_next += (falloff * 0.42 - 0.14) * str;
		} else if (etype == 2) {
			// Helicopter downwash ring ripple
			float ring = sin(dist * 0.75) * falloff;
			v_next += ring * str * 0.22;
		} else if (etype == 3) {
			// Explosion / Splash crater impulse
			v_next -= falloff * str * 0.65;
		}
	}

	// Consume GPU Ballistic Particle splashes strictly when particles stepped this tick!
	if ((pc.dims_flags.y & 1) != 0) {
		uint scnt = min(sb.splash_count, sb.splash_cap);
		for (uint si = 0u; si < scnt; si++) {
			vec4 sp = sb.splashes[si];
			vec2 dp = w_center - sp.xy;
			float rad = max(2.0, sp.w);
			float d2 = dot(dp, dp);
			if (d2 < rad * rad) {
				float falloff = 1.0 - sqrt(d2) / rad;
				v_next -= falloff * sp.z;
			}
		}
	}

	v_next = clamp(v_next, -2.5, 2.5);
	float h_next = clamp(h_c + v_next, -4.0, 4.0) * sponge_mul;
	imageStore(u_wave_out, tw, vec4(h_next, v_next, 0.0, 0.0));
}
