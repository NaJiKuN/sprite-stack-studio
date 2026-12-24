#version 450

// VoxelStack Studio v1.3 -- RD Compute Shader: 2,048 GPU Ballistic Voxel Cubes (`64x32 RGBA32F`, 64 KB)
// - Each thread owns 1 unique particle -> 0 write race on `u_part_pos` / `u_part_vel`!
// - Reads `terrain_height_rd` (RG32F) for exact terrain bounces, `EmittersSSBO` for helicopter downwash,
//   and appends wet-water crossings via `atomicAdd` into `SplashRingSSBO` (cleared to 0 pre-dispatch -> 0 race!).

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D u_terrain_rg;
layout(set = 0, binding = 1, rgba8) uniform readonly image2D u_surf_cur;
layout(set = 0, binding = 2, rgba32f) uniform image2D u_part_pos; // xyz = world_vs, w = life_sec (<=0 dead)
layout(set = 0, binding = 3, rgba32f) uniform image2D u_part_vel; // xyz = vel_vs, w = float(rgb565 | (sz_bin<<16))

struct EnvEmitter {
	vec4 pos_radius;
	vec4 dir_strength;
	vec4 extra;
};

layout(std430, set = 0, binding = 4) readonly buffer EmittersBuf {
	uint emitter_count;
	uint continuous_count;
	uint _pad1;
	uint _pad2;
	EnvEmitter emitters[];
} eb;

layout(std430, set = 0, binding = 5) buffer SplashRingBuf {
	uint splash_count;
	uint splash_cap;
	uint _pad0;
	uint _pad1;
	vec4 splashes[]; // xy = world_xy, z = impulse_strength, w = radius_vs
} sb;

struct SpawnItem {
	vec4 pos_life;   // xyz = world_vs, w = life_sec
	vec4 vel_col_sz; // xyz = vel_vs, w = float(packed_rgb565_sz)
};

layout(std430, set = 0, binding = 6) readonly buffer SpawnBuf {
	uint spawn_count;
	uint spawn_cursor;
	uint _pad0;
	uint _pad1;
	SpawnItem items[];
} spb;

layout(push_constant, std430) uniform PartPC {
	ivec4 orig_dims;   // xy = toroidal_origin (even), z = grid_w-1, w = grid_d-1
	vec4 terrain_info; // x = half_w, y = half_d, z = inv_cell, w = water_level_z
	vec4 sim_params;   // x = dt_sec (1/60), y = gravity (96.0), z = pflags (bit0=has_terr, bit1=apply_spawns, bit2=skip_impulses), w = surf_size (1024)
} pc;

float sample_terrain_h(vec2 w_xy, bool has_terr) {
	if (!has_terr) return 0.0;
	vec2 max_f = vec2(float(pc.orig_dims.z) - 1e-4, float(pc.orig_dims.w) - 1e-4);
	vec2 f = clamp((w_xy + pc.terrain_info.xy) * pc.terrain_info.z, vec2(0.0), max_f);
	ivec2 i0 = ivec2(floor(f));
	ivec2 i1 = min(i0 + ivec2(1), ivec2(pc.orig_dims.z, pc.orig_dims.w));
	vec2 t = f - vec2(i0);
	float h00 = texelFetch(u_terrain_rg, i0, 0).r;
	float h10 = texelFetch(u_terrain_rg, ivec2(i1.x, i0.y), 0).r;
	float h01 = texelFetch(u_terrain_rg, ivec2(i0.x, i1.y), 0).r;
	float h11 = texelFetch(u_terrain_rg, i1, 0).r;
	return mix(mix(h00, h10, t.x), mix(h01, h11, t.x), t.y);
}

void main() {
	uint id = gl_GlobalInvocationID.x;
	if (id >= 2048u) return;

	ivec2 tc = ivec2(int(id & 63u), int(id >> 6u));
	vec4 p0 = imageLoad(u_part_pos, tc);
	vec4 v0 = imageLoad(u_part_vel, tc);

	int pflags = int(round(pc.sim_params.z));
	bool has_terr = (pflags & 1) != 0;
	bool apply_spawns = (pflags & 2) != 0;
	bool skip_impulses = (pflags & 4) != 0;

	// Check if this slot was freshly spawned this frame (strictly on step 0!)
	uint scnt = apply_spawns ? min(spb.spawn_count, 128u) : 0u;
	if (scnt > 0u) {
		uint rel = (id + 2048u - (spb.spawn_cursor & 2047u)) & 2047u;
		if (rel < scnt) {
			SpawnItem si = spb.items[rel];
			p0 = si.pos_life;
			v0 = si.vel_col_sz;
		}
	}

	if (p0.w <= 0.0) {
		imageStore(u_part_pos, tc, vec4(0.0, 0.0, -999.0, 0.0));
		return;
	}

	float dt = clamp(pc.sim_params.x, 0.001, 0.05);
	float prev_z = p0.z;
	vec3 pos = p0.xyz;
	vec3 vel = v0.xyz;
	float life = p0.w - dt;

	// Decode 19-bit particle flags: bit 17 = buoyant_smoke (+14 vox/s^2 upward, skips splashes/bounce!), bit 18 = emissive_spark
	int p_bits = max(0, int(round(v0.w)));
	bool is_smoke = ((p_bits >> 17) & 1) != 0;
	bool is_spark = ((p_bits >> 18) & 1) != 0;

	if (is_smoke) {
		// Rising buoyant battle smoke / ash (drifts gently with wind, never drops like a brick!)
		vel.z += 14.0 * dt;
		vel.xy += vec2(5.5, 2.0) * dt;
		vel *= pow(0.965, dt * 60.0);
	} else {
		float eff_grav = is_spark ? 42.0 : pc.sim_params.y;
		vel.z -= eff_grav * dt;
		vel *= pow(0.985, dt * 60.0);
	}

	// Helicopter radial downwash & blast push from EmittersSSBO (impulses on step 0 only!)
	uint raw_ecnt = skip_impulses ? eb.continuous_count : eb.emitter_count;
	uint ecnt = min(raw_ecnt, 256u);
	for (uint i = 0u; i < ecnt; i++) {
		EnvEmitter em = eb.emitters[i];
		int etype = int(round(em.dir_strength.w));
		if (etype != 2 && etype != 3) continue;
		vec2 dp = pos.xy - em.pos_radius.xy;
		float rad = max(4.0, em.pos_radius.w);
		float d2 = dot(dp, dp);
		if (d2 < rad * rad) {
			float dist = sqrt(d2);
			float fo = 1.0 - dist / rad;
			vec2 rdir = (dist > 0.5) ? (dp / dist) : vec2(1.0, 0.0);
			vel.xy += rdir * (fo * em.dir_strength.z * 65.0 * dt);
			vel.z += fo * em.dir_strength.z * 18.0 * dt;
		}
	}

	pos += vel * dt;

	// Exact wet-water splash detection (Bug #3 fix: require BOTH terrain below water AND wet a_c >= 0.99!
	// Buoyant smoke rises cleanly above rivers without triggering false water splashes!)
	float water_z = pc.terrain_info.w;
	if (!is_smoke && water_z > -900.0 && prev_z >= water_z && pos.z < water_z) {
		int ssz = int(round(pc.sim_params.w));
		ivec2 wi = ivec2(floor(pos.xy));
		bool in_win = (wi.x >= pc.orig_dims.x && wi.x < pc.orig_dims.x + ssz
			&& wi.y >= pc.orig_dims.y && wi.y < pc.orig_dims.y + ssz);
		bool is_wet = false;
		if (in_win) {
			float h_t = sample_terrain_h(pos.xy, has_terr);
			float a_c = imageLoad(u_surf_cur, ivec2(wi.x & (ssz - 1), wi.y & (ssz - 1))).a;
			is_wet = (h_t < water_z) && (a_c >= 0.99);
		}
		if (is_wet) {
			uint idx = atomicAdd(sb.splash_count, 1u);
			if (idx < sb.splash_cap) {
				float imp = clamp(abs(vel.z) * 0.015, 0.16, 0.72);
				sb.splashes[idx] = vec4(pos.xy, imp, 5.0);
			}
			life = 0.0;
		}
	}

	// Exact terrain height bounce (restitution + friction; buoyant smoke rises unimpeded!)
	if (life > 0.0 && !is_smoke) {
		float h_g = sample_terrain_h(pos.xy, has_terr);
		if (pos.z < h_g + 0.5) {
			pos.z = h_g + 0.5;
			if (vel.z < -4.0) {
				vel.z = -vel.z * 0.42;
			} else {
				vel.z = 0.0;
			}
			vel.xy *= 0.68;
		}
	}

	imageStore(u_part_pos, tc, vec4(pos, max(0.0, life)));
	imageStore(u_part_vel, tc, vec4(vel, v0.w));
}
