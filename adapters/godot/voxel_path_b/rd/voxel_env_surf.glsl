#version 450

// VoxelStack Studio v1.3 -- RD Compute Shader: 1024^2 @ 1:1 Toroidal Surface Field (`RGBA8_UNORM`, 8 MB ping-pong)
// - R, G: Signed grass bend vector (128 = 0.0), deterministic 1-LSB/tick spring recovery (~2.1s, 0 quantization stall!)
// - B:    Unsigned sand tracks & crater rims (0..255), deterministic 1-LSB every 11 ticks (~46.8s, 0 stall!)
// - A:    Mutually-exclusive dual-use channel:
//         * terrain_h < water_level_z: 0 = dry isolated desert crater, 254 = 1-tick breach trigger into env_wave, 255 = wet water
//         * terrain_h >= water_level_z: wet shoreline sand darkening + explosion scorch (decays every 11 ticks)
// - Shared even-2 toroidal origin locks 2x2 bit-for-bit with 512^2 `voxel_env_wave.glsl`.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D u_terrain_rg;
layout(set = 0, binding = 1, rgba8) uniform readonly image2D u_surf_in;
layout(set = 0, binding = 2, rgba8) uniform writeonly image2D u_surf_out;

struct EnvEmitter {
	vec4 pos_radius;   // xyz = world_vs, w = radius_vs
	vec4 dir_strength; // xy = velocity/dir, z = strength, w = type (0=tread, 1=wake, 2=downwash, 3=explosion)
	vec4 extra;        // x = half_track_w, y = scorch, z = bend_mul, w = unused
};

layout(std430, set = 0, binding = 3) readonly buffer EmittersBuf {
	uint emitter_count;
	uint continuous_count;
	uint _pad1;
	uint _pad2;
	EnvEmitter emitters[];
} eb;

layout(push_constant, std430) uniform SurfPC {
	ivec4 orig_prev;    // xy = origin_vs (even!), zw = prev_origin_vs (even!)
	ivec4 dims_tick;    // x = surf_sz (1024), y = tick_idx, z = grid_w-1, w = grid_d-1
	vec4 terrain_info;  // x = half_w, y = half_d, z = inv_cell, w = water_level_z
	vec4 flags;         // x = has_terrain (0/1), y = reset_all (0/1), z = skip_impulses (0=all, 1=continuous only), w = unused
} pc;

float sample_terrain_h(vec2 w_xy) {
	if (pc.flags.x < 0.5) return 0.0;
	vec2 max_f = vec2(float(pc.dims_tick.z) - 1e-4, float(pc.dims_tick.w) - 1e-4);
	vec2 f = clamp((w_xy + pc.terrain_info.xy) * pc.terrain_info.z, vec2(0.0), max_f);
	ivec2 i0 = ivec2(floor(f));
	ivec2 i1 = min(i0 + ivec2(1), ivec2(pc.dims_tick.z, pc.dims_tick.w));
	vec2 t = f - vec2(i0);
	float h00 = texelFetch(u_terrain_rg, i0, 0).r;
	float h10 = texelFetch(u_terrain_rg, ivec2(i1.x, i0.y), 0).r;
	float h01 = texelFetch(u_terrain_rg, ivec2(i0.x, i1.y), 0).r;
	float h11 = texelFetch(u_terrain_rg, i1, 0).r;
	return mix(mix(h00, h10, t.x), mix(h01, h11, t.x), t.y);
}

float sample_terrain_wet_basin(vec2 w_xy) {
	if (pc.flags.x < 0.5) return 0.0;
	vec2 f = clamp((w_xy + pc.terrain_info.xy) * pc.terrain_info.z, vec2(0.0), vec2(float(pc.dims_tick.z), float(pc.dims_tick.w)));
	return texelFetch(u_terrain_rg, ivec2(round(f)), 0).g;
}

bool in_prev_window(ivec2 wv) {
	if (pc.flags.y > 0.5) return false;
	return (wv.x >= pc.orig_prev.z && wv.x < pc.orig_prev.z + pc.dims_tick.x
		&& wv.y >= pc.orig_prev.w && wv.y < pc.orig_prev.w + pc.dims_tick.x);
}

void main() {
	ivec2 lid = ivec2(gl_GlobalInvocationID.xy);
	int sz = pc.dims_tick.x;
	if (lid.x >= sz || lid.y >= sz) return;

	int mask = sz - 1;
	ivec2 wv = pc.orig_prev.xy + lid;
	ivec2 t_px = ivec2(wv.x & mask, wv.y & mask);
	vec2 w_pos = vec2(wv) + vec2(0.5);

	float h_terr = sample_terrain_h(w_pos);
	float water_z = pc.terrain_info.w;
	bool water_on = (water_z > -900.0);
	bool below_water = water_on && (h_terr < water_z);

	int r_i = 128;
	int g_i = 128;
	int b_i = 0;
	int a_i = 0;

	if (in_prev_window(wv)) {
		vec4 prev = imageLoad(u_surf_in, t_px);
		r_i = int(round(prev.r * 255.0));
		g_i = int(round(prev.g * 255.0));
		b_i = int(round(prev.b * 255.0));
		a_i = int(round(prev.a * 255.0));

		// Deterministic integer-tick grass bend spring recovery (~2.1s, zero 8-bit quantization stall!)
		if (r_i > 128) r_i -= 1;
		else if (r_i < 128) r_i += 1;
		if (g_i > 128) g_i -= 1;
		else if (g_i < 128) g_i += 1;

		// Deterministic slow track/scorch persistence (~46.8s: 1 LSB every 11 ticks -> guaranteed to reach 0!)
		bool slow_decay = ((pc.dims_tick.y % 11) == 0);
		if (slow_decay && b_i > 0) b_i -= 1;

		if (below_water) {
			// Connected-water cellular frontier on 1:1 voxel lattice
			if (a_i == 254) {
				a_i = 255; // Promote 1-tick breach trigger to established wet water
			} else if (a_i < 254) {
				// Isolated depressed cell (e.g. crater): flood ONLY if a 4-neighbor inside window is wet!
				const ivec2 d4[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
				bool touch_wet = false;
				for (int k = 0; k < 4; k++) {
					ivec2 nw = wv + d4[k];
					if (in_prev_window(nw)) {
						int na = int(round(imageLoad(u_surf_in, ivec2(nw.x & mask, nw.y & mask)).a * 255.0));
						if (na >= 254) {
							float nh = sample_terrain_h(vec2(nw) + vec2(0.5));
							if (nh < water_z) {
								touch_wet = true;
								break;
							}
						}
					}
				}
				a_i = touch_wet ? 254 : 0;
			}
		} else {
			// Dry land: decay scorch every 11 ticks; darken wet shoreline adjacent to wet water
			if (a_i >= 254) a_i = 200; // Newly raised crater berm starts damp
			else if (slow_decay && a_i > 0) a_i -= 1;

			if (water_on && (h_terr - water_z) < 2.5) {
				const ivec2 d4[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
				for (int k = 0; k < 4; k++) {
					ivec2 nw = wv + d4[k];
					if (in_prev_window(nw)) {
						int na = int(round(imageLoad(u_surf_in, ivec2(nw.x & mask, nw.y & mask)).a * 255.0));
						if (na >= 254 && sample_terrain_h(vec2(nw) + vec2(0.5)) < water_z) {
							a_i = max(a_i, 208);
							break;
						}
					}
				}
			}
		}
	} else {
		// Newly scrolled toroidal border strip: initialize wet_mask strictly from CPU river basin `G`!
		// Guarantees dry desert craters STAY dry across camera pans and river basins STAY wet!
		if (below_water) {
			a_i = (sample_terrain_wet_basin(w_pos) > 0.5) ? 255 : 0;
		}
	}

	// Apply dynamic world emitters (<=256): continuous on every 1/60s step, impulses strictly on step 0!
	uint raw_ecnt = (pc.flags.z > 0.5) ? eb.continuous_count : eb.emitter_count;
	uint ecnt = min(raw_ecnt, 256u);
	vec2 bend_f = vec2(float(r_i - 128), float(g_i - 128)) / 127.0;
	for (uint i = 0u; i < ecnt; i++) {
		EnvEmitter em = eb.emitters[i];
		vec2 dp = w_pos - em.pos_radius.xy;
		float rad = max(1.0, em.pos_radius.w);
		float d2 = dot(dp, dp);
		if (d2 > rad * rad) continue;
		float dist = sqrt(d2);
		float falloff = 1.0 - dist / rad;
		int etype = int(round(em.dir_strength.w));
		float str = em.dir_strength.z;

		if (etype == 0) {
			// Tank / Vehicle dual treads + grass crush
			vec2 fwd = em.dir_strength.xy;
			float fl = length(fwd);
			vec2 fdir = (fl > 1e-4) ? (fwd / fl) : vec2(0.0, 1.0);
			vec2 rdir = vec2(fdir.y, -fdir.x);
			float lat = abs(dot(dp, rdir));
			float half_tw = max(3.0, em.extra.x);
			if (!below_water && abs(lat - half_tw) <= 2.2) {
				b_i = max(b_i, int(round(clamp(str * 215.0, 0.0, 255.0))));
			}
			vec2 push_d = fdir;
			if (dist > 0.5) {
				vec2 pm = mix(fdir, dp / dist, 0.5);
				push_d = (dot(pm, pm) > 1e-6) ? normalize(pm) : fdir;
			}
			bend_f = clamp(bend_f + push_d * (falloff * str * 0.85), vec2(-1.0), vec2(1.0));
		} else if (etype == 2) {
			// Helicopter radial downwash parting grass
			vec2 rpush = (dist > 0.5) ? (dp / dist) : vec2(1.0, 0.0);
			bend_f = clamp(bend_f + rpush * (falloff * str * 0.95), vec2(-1.0), vec2(1.0));
		} else if (etype == 3) {
			// Explosion / Artillery crater: crisp 1:1 rim in B + scorch in A (dry land only!) + radial blast bend
			float rim_w = smoothstep(0.55, 0.85, dist / rad) * (1.0 - smoothstep(0.85, 1.0, dist / rad));
			if (!below_water) {
				b_i = max(b_i, int(round(clamp((falloff * 0.8 + rim_w * 0.9) * str * 240.0, 0.0, 255.0))));
				a_i = max(a_i, int(round(clamp(falloff * em.extra.y * 235.0, 0.0, 240.0))));
			}
			vec2 rpush = (dist > 0.5) ? (dp / dist) : vec2(1.0, 0.0);
			bend_f = clamp(bend_f + rpush * (falloff * str), vec2(-1.0), vec2(1.0));
		}
	}

	r_i = clamp(int(round(bend_f.x * 127.0)) + 128, 0, 255);
	g_i = clamp(int(round(bend_f.y * 127.0)) + 128, 0, 255);
	imageStore(u_surf_out, t_px, vec4(float(r_i) / 255.0, float(g_i) / 255.0, float(b_i) / 255.0, float(a_i) / 255.0));
}
