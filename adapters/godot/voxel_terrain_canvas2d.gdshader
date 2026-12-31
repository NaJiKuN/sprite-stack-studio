shader_type canvas_item;

// VoxelStack Studio v1.5.8 — Batch T2 Track B Single-Draw Raymarched Voxel Terrain Shader
// Camera2D signed canvas coords (VERTEX), exact SpriteStack2D projection parity,
// continuous bilinear raymarch + 1-step bisection with exact crossing refinement,
// slope-classified cliff walls (zero Venetian-blind flat-top striping),
// 360° rotated Godot 4.4 NORMAL for PointLight2D, animated flowing water, scorch,
// Bayer4x4 shading_bands quantization, and Oklab ΔL=0 hue-shift.

// Textures (filter_nearest, repeat_disable — no wrap artifacts at map borders)
uniform sampler2D heights_wet_tex : filter_nearest, repeat_disable; // FORMAT_RGF: R=height_vox, G=wet_mask 0/1
uniform sampler2D splat_tex : filter_nearest, repeat_disable;       // FORMAT_RGBA8: R=c0, G=c1, B=road, A=cliff
uniform sampler2D scorch_tex : filter_nearest, repeat_disable;      // FORMAT_R8: R=scorch [0..1]

// Map bounds & heightmap grid
uniform vec2 map_min_xy = vec2(-512.0, -512.0);
uniform vec2 map_size_xy = vec2(1024.0, 1024.0);
uniform vec2 grid_dims = vec2(129.0, 129.0);
uniform float cell_size_vox = 8.0;
uniform float z_min_vox = -32.0;
uniform float z_max_vox = 64.0;
uniform float water_level_z = 0.0;

// Camera & projection parity with SpriteStack2D.gd
uniform vec2 cam_center_xy = vec2(0.0, 0.0);
uniform float cam_yaw_rad = 0.0;
uniform float pitch_rad = 0.7470009; // 42.8 deg default
uniform float pixel_scale = 2.0;
uniform float voxel_snap_xy = 2.0;
uniform float voxel_step_z = 1.5;

// Lighting, shading & style
uniform vec3 sun_dir_world = vec3(0.390, -0.390, 0.834);
uniform float shadow_strength = 0.56;
uniform int shading_bands = 5;
uniform float hue_shift_strength = 0.34;
uniform float time_sec = 0.0;
uniform bool animate_water = true;

// v1.6.0 U1: Unified Dynamic Point Lights (shared contract across terrain & units)
uniform int u_point_light_count = 0; // 0..16
uniform vec4 u_point_light_pos_rad[16]; // xyz = world_pos_vox, w = radius_vox
uniform vec4 u_point_light_col_int[16]; // rgb = sRGB color, a = intensity

// v1.6.0.2 P1: 2-level conservative max-height pyramid accelerator
uniform bool use_height_pyramid = false;
uniform sampler2D pyr_l1_tex : filter_nearest, repeat_disable;
uniform sampler2D pyr_l2_tex : filter_nearest, repeat_disable;
uniform vec2 pyr_l1_dims = vec2(16.0, 16.0);
uniform vec2 pyr_l2_dims = vec2(4.0, 4.0);

// v1.6.0 U3: Tactical layer (R8 FoW + 2-bit packed treads + vector rings)
uniform sampler2D fow_tex : filter_nearest, repeat_disable;
uniform sampler2D tread_tex : filter_nearest, repeat_disable;
uniform bool fow_enabled = false;
uniform bool tread_enabled = true;
uniform int u_ring_count = 0;
uniform vec4 u_ring_pos_rad_w[16]; // xy=world_xy, z=radius_vox, w=line_width_vox
uniform vec4 u_ring_col_style[16]; // rgb=sRGB, a=alpha (negative for dashed, positive for solid)

// v1.6.4 W1: Opt-in 6-layer pixel-art water shader (defaults preserve v1.6.3 bit-for-bit)
uniform bool water_enhanced = false;
uniform int water_layers_mask = 63; // bit0:bed refraction, bit1:warped Voronoi caustics, bit2:quantized wavelets, bit3:concentric shore lapping rings, bit4:pulsing sun glint, bit5:wake (W3)
uniform float water_quantize_levels = 8.0; // 0 = smooth A/B; 2..16 = pixel stepped
uniform float caustics_strength = 0.32;
uniform float ripple_strength = 0.55;
uniform float shore_foam_rings = 3.0;
uniform float bed_refraction_strength = 0.45;
uniform float water_wave_amp = 0.45;

// v1.6.4 W3: Layer 6 Sailed-Path Turning Wake (lazy 128x8 RGBAH; 0 fetches when u_wake_count == 0)
uniform int u_wake_count = 0;
uniform vec4 u_wake_head_xy_dir[8]; // xy = head_world_xy, zw = unit forward dir_xy
uniform vec4 u_wake_params[8];      // x = speed, y = half_len, z = half_w, w = flux
uniform vec4 u_wake_meta[8];        // x = pt_count, y = fade_alpha, z = lifetime_sec, w = reserved
uniform sampler2D u_wake_trail_tex : filter_nearest, repeat_disable;

// v1.6.5 F1: Zero-VRAM unified air force field & interactive pixel grass
uniform bool grass_enhanced = false;
uniform float grass_density = 0.65;
uniform float grass_blade_height_px = 3.0;
uniform float grass_bend_gain = 1.0;
uniform float u_air_time_sec = 0.0;
uniform vec2 u_wind_vec_xy = vec2(0.0);
uniform float u_wind_gust_strength = 0.35;
uniform float u_wind_gust_freq = 0.65;
uniform int u_rotor_count = 0;
uniform vec4 u_rotor_pos_alt_str[4];
uniform vec4 u_rotor_rad_ge_ph[4];
uniform int u_blast_count = 0;
uniform vec4 u_blast_pos_age_pow[8];
uniform vec4 u_blast_spd_wid_dec[8];

// Biome palette
uniform vec3 biome_c0 = vec3(0.62, 0.52, 0.37);          // Primary ground
uniform vec3 biome_c1 = vec3(0.32, 0.44, 0.24);          // Secondary ground
uniform vec3 biome_c2 = vec3(0.28, 0.29, 0.31);          // Road / pavement
uniform vec3 biome_c3 = vec3(0.44, 0.41, 0.37);          // Cliff / rock
uniform vec3 water_shallow_rgb = vec3(0.20, 0.52, 0.62);
uniform vec3 water_deep_rgb = vec3(0.07, 0.22, 0.34);
uniform vec3 foam_rgb = vec3(0.84, 0.91, 0.94);
uniform vec3 strata_dark_rgb = vec3(0.24, 0.21, 0.19);

varying vec2 v_canvas_px;

const int MAX_MARCH_STEPS = 512;
const int SHADOW_MARCH_STEPS = 10;

// ---- Color space helpers (matching sprite_stack_fast.gdshader) ----

float srgb_to_linear_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.04045) ? (cc / 12.92) : pow((cc + 0.055) / 1.055, 2.4);
}

float linear_to_srgb_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.0031308) ? (cc * 12.92) : (1.055 * pow(cc, 1.0 / 2.4) - 0.055);
}

vec3 rgb_to_oklab(vec3 srgb) {
	float r = srgb_to_linear_c(srgb.r);
	float g = srgb_to_linear_c(srgb.g);
	float b = srgb_to_linear_c(srgb.b);

	float l_lin = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
	float m_lin = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
	float s_lin = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

	float l = pow(max(l_lin, 0.0), 1.0 / 3.0);
	float m = pow(max(m_lin, 0.0), 1.0 / 3.0);
	float s = pow(max(s_lin, 0.0), 1.0 / 3.0);

	return vec3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	);
}

vec3 oklab_to_srgb(vec3 ok) {
	float l_ = ok.x + 0.3963377774 * ok.y + 0.2158037573 * ok.z;
	float m_ = ok.x - 0.1055613458 * ok.y - 0.0638541728 * ok.z;
	float s_ = ok.x - 0.0894841775 * ok.y - 1.2914855480 * ok.z;
	float l = l_ * l_ * l_;
	float m = m_ * m_ * m_;
	float s = s_ * s_ * s_;
	vec3 lin = max(vec3(0.0), vec3(
		+4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
	));
	return clamp(vec3(linear_to_srgb_c(lin.r), linear_to_srgb_c(lin.g), linear_to_srgb_c(lin.b)), 0.0, 1.0);
}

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

vec3 eval_unified_point_lights(vec3 world_pos, vec3 n_world, int bands, float dither) {
	int cnt = clamp(u_point_light_count, 0, 16);
	if (cnt <= 0) {
		return vec3(0.0);
	}
	vec3 acc = vec3(0.0);
	for (int i = 0; i < 16; i++) {
		if (i >= cnt) {
			break;
		}
		vec4 pr = u_point_light_pos_rad[i];
		vec4 ci = u_point_light_col_int[i];
		float rad = max(1.0, pr.w);
		vec3 to_l = pr.xyz - world_pos;
		float dist = length(to_l);
		if (dist >= rad || ci.a <= 0.001) {
			continue;
		}
		vec3 l_dir = (dist > 1e-4) ? (to_l / dist) : vec3(0.0, 0.0, 1.0);
		float t = 1.0 - (dist / rad);
		float ndl = max(0.18, dot(n_world, l_dir));
		float att_norm = t * t * ndl;
		if (bands > 1) {
			att_norm = floor(clamp(att_norm, 0.0, 1.0) * float(bands) + dither) / float(bands);
		}
		acc += ci.rgb * (att_norm * ci.a);
	}
	return acc;
}

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

// ---- v1.6.4 W1: Enhanced pixel-art water helpers ----

float crush(float v, float levels) {
	return (levels >= 1.5) ? floor(clamp(v, 0.0, 1.0) * levels + 0.5) / levels : v;
}

// Exact 3-harmonic wave elevation bounded in [-amp, +amp]
// CPU parity: VoxelTerrainCanvas2D.compute_water_wave_offset
float eval_water_wave_z(vec2 wxy, float t, float amp) {
	if (amp <= 1e-5) {
		return 0.0;
	}
	float w1 = sin(wxy.x * 0.095 + wxy.y * 0.055 - t * 1.65) * 0.52;
	float w2 = sin(-wxy.x * 0.060 + wxy.y * 0.130 + t * 1.20) * 0.31;
	float w3 = cos(wxy.x * 0.175 - wxy.y * 0.115 - t * 2.35) * 0.17;
	return (w1 + w2 + w3) * amp;
}

vec2 hash22(vec2 p) {
	p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
	return fract(sin(p) * 43758.5453123);
}

// 3x3 Voronoi cell search computing sqrt(d2) - sqrt(d1) on domain-warped pixel-snapped bed coords
float warped_voronoi_caustics(vec2 wp_s, float t_w) {
	vec2 p = wp_s * 0.11;
	p += vec2(
		sin(wp_s.y * 0.13 + t_w * 0.85) * 0.38 + cos(wp_s.x * 0.07 - t_w * 0.55) * 0.22,
		cos(wp_s.x * 0.12 - t_w * 0.72) * 0.38 + sin(wp_s.y * 0.08 + t_w * 0.62) * 0.22
	);
	vec2 n = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			o = 0.5 + 0.42 * sin(t_w * 0.95 + 6.2831853 * o);
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	float edge = sqrt(d2) - sqrt(d1);
	float ca = smoothstep(0.32, 0.02, edge);
	return crush(ca, max(2.0, water_quantize_levels));
}

// v1.6.4 W3: Layer 6 Sailed-Path Turning Wake & Hull Collar
// Returns vec4(arm_foam, stern_wash, collar_foam, local_flux).
// Uses max() reduction across all segments (NEVER +=) to prevent Voronoi/overlap crease seams in tight turns.
vec4 eval_water_wake(vec2 hit_w, vec2 wp_s, float t_w) {
	int wcnt = clamp(u_wake_count, 0, 8);
	if (wcnt <= 0) {
		return vec4(0.0);
	}
	float arm_foam = 0.0;
	float stern_wash = 0.0;
	float collar_foam = 0.0;
	float local_flux = 0.0;

	for (int s = 0; s < 8; s++) {
		if (s >= wcnt) {
			break;
		}
		vec4 wm = u_wake_meta[s];
		float fade = wm.y;
		if (fade <= 0.001) {
			continue;
		}
		vec4 whd = u_wake_head_xy_dir[s];
		vec4 wp = u_wake_params[s];
		vec2 head = whd.xy;
		vec2 dir = whd.zw;
		float d_len = length(dir);
		dir = (d_len > 1e-4) ? (dir / d_len) : vec2(1.0, 0.0);
		vec2 perp = vec2(-dir.y, dir.x);
		float spd = max(0.0, wp.x);
		float hlen = max(1.0, wp.y);
		float hw = max(1.0, wp.z);
		float flux = max(0.0, wp.w);
		int pt_cnt = clamp(int(wm.x + 0.5), 0, 128);
		float life = max(0.5, wm.z);

		vec2 rel_head = hit_w - head;
		float max_reach = max(96.0, max(spd * life, float(pt_cnt) * 1.5) + hlen + 48.0);
		if (dot(rel_head, rel_head) > max_reach * max_reach) {
			continue;
		}

		// Hull collar rings (crisp pixel-quantized concentric ripples even at idle/low speed)
		float along = dot(rel_head, dir);
		float across = dot(rel_head, perp);
		float ed = length(vec2(along / hlen, across / hw));
		if (ed >= 0.85 && ed <= 2.6) {
			float ring_env = smoothstep(2.6, 1.0, ed) * smoothstep(0.85, 0.98, ed);
			float c_phase = ed * 5.2 - t_w * (2.6 + spd * 0.15);
			float c_wave = smoothstep(0.35, 0.90, sin(c_phase * 3.1415926));
			float inner_ring = smoothstep(1.22, 0.88, ed);
			float seg_collar = max(c_wave * ring_env * 0.85, inner_ring * 0.92) * fade;
			collar_foam = max(collar_foam, seg_collar);
			local_flux = max(local_flux, ring_env * (0.35 + flux * 0.25) * fade);
		}

		// Curved sailed-path double-arm Kelvin foam wake & central stern wash
		if (pt_cnt >= 2) {
			vec4 t0 = texelFetch(u_wake_trail_tex, ivec2(0, s), 0);
			vec2 p0 = head + t0.xy;
			for (int k = 0; k < 127; k++) {
				if (k >= pt_cnt - 1) {
					break;
				}
				vec4 t1 = texelFetch(u_wake_trail_tex, ivec2(k + 1, s), 0);
				vec2 p1 = head + t1.xy;

				float age_max = max(t0.z, t1.z);
				float max_arm = hw * 0.85 + age_max * life * (1.8 + 0.14 * spd) + 3.5;
				vec2 bmin = min(p0, p1) - vec2(max_arm);
				vec2 bmax = max(p0, p1) + vec2(max_arm);
				if (hit_w.x >= bmin.x && hit_w.x <= bmax.x && hit_w.y >= bmin.y && hit_w.y <= bmax.y) {
					vec2 seg = p1 - p0;
					float seg_l2 = dot(seg, seg);
					float u = (seg_l2 > 1e-6) ? clamp(dot(hit_w - p0, seg) / seg_l2, 0.0, 1.0) : 0.0;
					vec2 q = p0 + seg * u;
					float lat_d = length(hit_w - q);
					float age_n = mix(t0.z, t1.z, u);
					float spd_n = mix(t0.w, t1.w, u);

					float arm_w = hw * 0.85 + age_n * life * (1.8 + 0.14 * spd);
					float att = (1.0 - age_n) * smoothstep(0.0, 0.06, age_n + 0.04) * clamp(spd_n * 1.4 + 0.15, 0.0, 1.0);

					float arm_band = 1.6 + age_n * 2.2;
					float arm_d = abs(lat_d - arm_w);
					if (arm_d < arm_band) {
						float seg_arm = smoothstep(arm_band, 0.0, arm_d) * att * fade;
						arm_foam = max(arm_foam, seg_arm);
						local_flux = max(local_flux, seg_arm * (0.65 + flux * 0.30));
					}

					float stern_lim = arm_w * 0.72;
					if (lat_d < stern_lim) {
						float s_env = smoothstep(stern_lim, stern_lim * 0.15, lat_d);
						float churn = hash21(wp_s * 0.5 + vec2(floor(t_w * 3.0), floor(age_n * 14.0)));
						float streak = smoothstep(0.28, 0.78, churn * 0.75 + 0.35 * sin(lat_d * 0.85 - t_w * 4.2));
						float seg_stern = s_env * streak * att * 0.82 * fade;
						stern_wash = max(stern_wash, seg_stern);
						local_flux = max(local_flux, s_env * att * (0.45 + flux * 0.25) * fade);
					}
				}

				t0 = t1;
				p0 = p1;
			}
		}
	}

	return vec4(arm_foam, stern_wash, collar_foam, local_flux);
}

// v1.6.5 F1: Unified zero-VRAM air force field (CPU parity: VoxelTerrainCanvas2D.sample_air_force_xy)
vec2 eval_air_force_xy(vec2 wxy, float t_air, float phase_seed) {
	const float TAU_F = 6.28318530718;
	float ph = wxy.x * 0.045 + wxy.y * 0.031 + phase_seed * TAU_F;
	float gust = 1.0 + u_wind_gust_strength * (
		0.65 * sin(t_air * u_wind_gust_freq * TAU_F - ph)
		+ 0.35 * sin(t_air * u_wind_gust_freq * 11.7 + ph * 1.37)
	);
	vec2 force = u_wind_vec_xy * max(0.0, gust);

	int rcnt = clamp(u_rotor_count, 0, 4);
	for (int i = 0; i < 4; i++) {
		if (i >= rcnt) {
			break;
		}
		vec4 p = u_rotor_pos_alt_str[i];
		vec4 rg = u_rotor_rad_ge_ph[i];
		float strength = max(0.0, p.w);
		if (strength <= 0.0) {
			continue;
		}
		float alt = max(0.0, p.z);
		float ge_h = max(0.5, rg.y);
		float ratio = alt / ge_h;
		float ge = 1.0 / (1.0 + ratio * ratio);
		float safe_r = max(1.0, rg.x);
		vec2 d = wxy - p.xy;
		float dist = length(d);
		float gauss = exp(-(dist * dist) / (safe_r * safe_r));
		float center_damp = smoothstep(0.0, 2.0, dist);
		vec2 rad_dir = (dist > 1e-4) ? (d / dist) : vec2(0.0);
		float f_amp = clamp(rg.w, 0.0, 1.0);
		float flutter = (f_amp > 1e-4) ? (1.0 + f_amp * sin(t_air * 34.0 + dist * 0.65 + phase_seed * 12.5663706 + rg.z)) : 1.0;
		force += rad_dir * (strength * ge * gauss * center_damp * flutter);
	}

	int bcnt = clamp(u_blast_count, 0, 8);
	for (int i = 0; i < 8; i++) {
		if (i >= bcnt) {
			break;
		}
		vec4 bp = u_blast_pos_age_pow[i];
		vec4 bs = u_blast_spd_wid_dec[i];
		float power = max(0.0, bp.w);
		if (power <= 0.0) {
			continue;
		}
		float age = max(0.0, bp.z);
		vec2 d = wxy - bp.xy;
		float dist = length(d);
		float ring_r = age * max(1.0, bs.x);
		float dr = (dist - ring_r) / max(1.0, bs.y);
		float env = exp(-(dr * dr)) * exp(-age * max(0.0, bs.z));
		float center_damp = smoothstep(0.0, 1.5, dist);
		vec2 rad_dir = (dist > 1e-4) ? (d / dist) : vec2(0.0);
		force += rad_dir * (power * env * center_damp);
	}

	return force;
}

// ---- Coordinate & map sampling helpers ----

vec2 snap_xy(vec2 w) {
	float s = max(0.05, voxel_snap_xy);
	return floor(w / s + 0.5) * s;
}

vec2 world_to_uv(vec2 w) {
	return (w - map_min_xy) / max(vec2(1.0), map_size_xy);
}

bool uv_in_bounds(vec2 uv) {
	return (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0);
}

// Exact inverse of SpriteStack2D.gd projection:
//   rx = dx * cos_y - dy * sin_y
//   ry = dx * sin_y + dy * cos_y
//   sy_art = ry * squash_y - z * cos_p
vec2 canvas_to_world_at_z(vec2 art_px, float z, vec2 center_xy, float cos_y, float sin_y, float squash_y, float cos_p) {
	float ry = (art_px.y + z * cos_p) / max(0.15, squash_y);
	float rx = art_px.x;
	return center_xy + vec2(rx * cos_y + ry * sin_y, -rx * sin_y + ry * cos_y);
}

// Continuous 4-tap bilinear height sample + crisp nearest wet_mask matching vertex grid (0..grid_dims-1)
vec2 sample_height_wet_raw(vec2 w) {
	vec2 uv = world_to_uv(w);
	if (!uv_in_bounds(uv)) {
		return vec2(-1e5, 0.0);
	}
	vec2 gmax = max(vec2(1.0), grid_dims - vec2(1.0));
	ivec2 imax = ivec2(int(gmax.x + 0.5), int(gmax.y + 0.5));
	vec2 gf = uv * gmax;
	ivec2 i0 = clamp(ivec2(floor(gf)), ivec2(0), imax);
	ivec2 i1 = clamp(i0 + ivec2(1, 1), ivec2(0), imax);
	vec2 fr = clamp(gf - vec2(i0), vec2(0.0), vec2(1.0));

	float h00 = texelFetch(heights_wet_tex, ivec2(i0.x, i0.y), 0).r;
	float h10 = texelFetch(heights_wet_tex, ivec2(i1.x, i0.y), 0).r;
	float h01 = texelFetch(heights_wet_tex, ivec2(i0.x, i1.y), 0).r;
	float h11 = texelFetch(heights_wet_tex, ivec2(i1.x, i1.y), 0).r;
	float h = mix(mix(h00, h10, fr.x), mix(h01, h11, fr.x), fr.y);

	ivec2 inear = clamp(ivec2(floor(gf + 0.5)), ivec2(0), imax);
	float wet = texelFetch(heights_wet_tex, inear, 0).g;
	return vec2(h, wet);
}

vec4 sample_splat_at(vec2 w) {
	vec2 uv = world_to_uv(w);
	if (!uv_in_bounds(uv)) {
		return vec4(1.0, 0.0, 0.0, 0.0);
	}
	ivec2 sdim = textureSize(splat_tex, 0);
	vec2 smax = max(vec2(1.0), vec2(sdim - ivec2(1)));
	ivec2 isp = clamp(ivec2(floor(uv * smax + 0.5)), ivec2(0), max(ivec2(0), sdim - ivec2(1)));
	return texelFetch(splat_tex, isp, 0);
}

float sample_scorch_at(vec2 w) {
	vec2 uv = world_to_uv(w);
	if (!uv_in_bounds(uv)) {
		return 0.0;
	}
	ivec2 cdim = textureSize(scorch_tex, 0);
	vec2 cmax = max(vec2(1.0), vec2(cdim - ivec2(1)));
	ivec2 ic = clamp(ivec2(floor(uv * cmax + 0.5)), ivec2(0), max(ivec2(0), cdim - ivec2(1)));
	return texelFetch(scorch_tex, ic, 0).r;
}

// v1.6.0 U3: 4-tap pre-split FoW sample (prevents false EXPLORED halo on 255 <-> 0 borders)
vec2 sample_fow_presplit(vec2 w) {
	vec2 uv = clamp((w - map_min_xy) / max(vec2(1.0), map_size_xy), vec2(0.0), vec2(1.0));
	ivec2 fdim = max(ivec2(1), textureSize(fow_tex, 0));
	ivec2 fmax = fdim - ivec2(1);
	vec2 gf = uv * vec2(fmax);
	ivec2 i0 = clamp(ivec2(floor(gf)), ivec2(0), fmax);
	ivec2 i1 = clamp(i0 + ivec2(1, 1), ivec2(0), fmax);
	vec2 fr = clamp(gf - vec2(i0), vec2(0.0), vec2(1.0));

	float r00 = texelFetch(fow_tex, ivec2(i0.x, i0.y), 0).r;
	float r10 = texelFetch(fow_tex, ivec2(i1.x, i0.y), 0).r;
	float r01 = texelFetch(fow_tex, ivec2(i0.x, i1.y), 0).r;
	float r11 = texelFetch(fow_tex, ivec2(i1.x, i1.y), 0).r;

	float exp00 = step(0.25, r00);
	float exp10 = step(0.25, r10);
	float exp01 = step(0.25, r01);
	float exp11 = step(0.25, r11);
	float vis00 = step(0.75, r00);
	float vis10 = step(0.75, r10);
	float vis01 = step(0.75, r01);
	float vis11 = step(0.75, r11);

	float exp_f = mix(mix(exp00, exp10, fr.x), mix(exp01, exp11, fr.x), fr.y);
	float vis_f = mix(mix(vis00, vis10, fr.x), mix(vis01, vis11, fr.x), fr.y);
	return vec2(exp_f, vis_f);
}

// v1.6.0 U3: Cell-centered, edge-clamped 2-bit packed tread unpack
float sample_tread_at(vec2 w) {
	vec2 uv = clamp((w - map_min_xy) / max(vec2(1.0), map_size_xy), vec2(0.0), vec2(1.0));
	ivec2 tdim = textureSize(tread_tex, 0);
	int tw = max(4, tdim.x * 4);
	int th = max(1, tdim.y);
	int tx = clamp(int(floor(uv.x * float(tw))), 0, tw - 1);
	int ty = clamp(int(floor(uv.y * float(th))), 0, th - 1);
	int b = int(round(texelFetch(tread_tex, ivec2(tx >> 2, ty), 0).r * 255.0));
	return float((b >> ((tx & 3) * 2)) & 3) / 3.0;
}

void vertex() {
	v_canvas_px = VERTEX;
}

void fragment() {
	float ps = max(0.001, pixel_scale);
	vec2 art_px = floor(v_canvas_px / ps) + 0.5;
	ivec2 art_ipx = ivec2(floor(v_canvas_px / ps));

	float p_rad = clamp(pitch_rad, 0.26, 1.40);
	float squash_y = sin(p_rad);
	float cos_p = cos(p_rad);
	float cos_y = cos(cam_yaw_rad);
	float sin_y = sin(cam_yaw_rad);

	float z_hi = max(z_max_vox, z_min_vox + 1.0);
	float z_lo = min(z_min_vox, z_hi - 1.0);
	float z_span = z_hi - z_lo;
	float max_dz_xy = 0.5 * max(1.0, cell_size_vox) * max(0.15, squash_y) / max(0.1, cos_p);
	float eff_step_z = min(max(0.5, voxel_step_z), max_dz_xy);
	int step_count = clamp(int(ceil(z_span / eff_step_z)), 8, MAX_MARCH_STEPS - 1);
	float step_dz = z_span / float(step_count);

	int i_start = 0;
	int i_end = step_count;
	bool use_pyr = use_height_pyramid && (pyr_l1_dims.x >= 1.0 && pyr_l1_dims.y >= 1.0 && pyr_l2_dims.x >= 1.0 && pyr_l2_dims.y >= 1.0);
	vec2 gmax = max(vec2(1.0), grid_dims - vec2(1.0));
	vec2 inv_map_to_gf = gmax / max(vec2(1.0), map_size_xy);
	vec2 ray_dgf_per_dz = vec2(-sin_y, -cos_y) * (cos_p / max(0.15, squash_y)) * inv_map_to_gf;
	ivec2 l1_idims = ivec2(int(pyr_l1_dims.x + 0.5), int(pyr_l1_dims.y + 0.5));
	ivec2 l2_idims = ivec2(int(pyr_l2_dims.x + 0.5), int(pyr_l2_dims.y + 0.5));

	if (use_pyr) {
		vec2 w_start = canvas_to_world_at_z(art_px, z_hi, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
		vec2 gf0 = (w_start - map_min_xy) * inv_map_to_gf;
		vec2 bmin = vec2(-1e-3);
		vec2 bmax = gmax + vec2(1e-3);
		float t_enter = 0.0;
		float t_exit = z_span;
		bool miss = false;
		if (abs(ray_dgf_per_dz.x) < 1e-7) {
			if (gf0.x < bmin.x || gf0.x > bmax.x) {
				miss = true;
			}
		} else {
			float tx1 = (bmin.x - gf0.x) / ray_dgf_per_dz.x;
			float tx2 = (bmax.x - gf0.x) / ray_dgf_per_dz.x;
			t_enter = max(t_enter, min(tx1, tx2));
			t_exit = min(t_exit, max(tx1, tx2));
		}
		if (!miss) {
			if (abs(ray_dgf_per_dz.y) < 1e-7) {
				if (gf0.y < bmin.y || gf0.y > bmax.y) {
					miss = true;
				}
			} else {
				float ty1 = (bmin.y - gf0.y) / ray_dgf_per_dz.y;
				float ty2 = (bmax.y - gf0.y) / ray_dgf_per_dz.y;
				t_enter = max(t_enter, min(ty1, ty2));
				t_exit = min(t_exit, max(ty1, ty2));
			}
		}
		if (miss || t_enter > t_exit) {
			COLOR = vec4(0.0);
			discard;
		}
		i_start = max(0, int(floor(t_enter / step_dz)) - 1);
		i_end = min(step_count, int(ceil(t_exit / step_dz)) + 1);
	}

	bool hit = false;
	float hit_z = z_lo;
	float hit_wet = 0.0;
	vec2 hit_w = vec2(0.0);
	float z_prev = z_hi + step_dz;
	float h_prev = z_lo;
	bool prev_valid = false;

	// Continuous bilinear raymarch (NO snap_xy/snap_z in march -> eliminates staircase ledges & striping)
	// With optional 2-level conservative max-height pyramid (FixAABB + Analytical 2D Grid DDA).
	int step_idx = i_start;
	for (int iter = 0; iter < MAX_MARCH_STEPS; iter++) {
		if (step_idx > i_end) {
			break;
		}
		float z_curr = z_hi - float(step_idx) * step_dz;
		vec2 w_curr = canvas_to_world_at_z(art_px, z_curr, cam_center_xy, cos_y, sin_y, squash_y, cos_p);

		if (use_pyr) {
			vec2 uv_c = world_to_uv(w_curr);
			if (uv_in_bounds(uv_c)) {
				vec2 gf = uv_c * gmax;
				int k_skip = 0;

				// L2 coarse block (B = 32.0 cells)
				const float B2 = 32.0;
				int b2x = (ray_dgf_per_dz.x < -1e-7) ? (int(ceil(gf.x / B2)) - 1) : int(floor(gf.x / B2));
				int b2y = (ray_dgf_per_dz.y < -1e-7) ? (int(ceil(gf.y / B2)) - 1) : int(floor(gf.y / B2));
				if (b2x >= 0 && b2x < l2_idims.x && b2y >= 0 && b2y < l2_idims.y) {
					float blk_max2 = texelFetch(pyr_l2_tex, ivec2(b2x, b2y), 0).r;
					if (z_curr > blk_max2) {
						float dx_edge = (ray_dgf_per_dz.x > 1e-7) ? ((float(b2x + 1) * B2 - gf.x - 1e-3) / ray_dgf_per_dz.x)
							: ((ray_dgf_per_dz.x < -1e-7) ? ((float(b2x) * B2 - gf.x + 1e-3) / ray_dgf_per_dz.x) : 1e9);
						float dy_edge = (ray_dgf_per_dz.y > 1e-7) ? ((float(b2y + 1) * B2 - gf.y - 1e-3) / ray_dgf_per_dz.y)
							: ((ray_dgf_per_dz.y < -1e-7) ? ((float(b2y) * B2 - gf.y + 1e-3) / ray_dgf_per_dz.y) : 1e9);
						float dz_exit = max(0.0, min(dx_edge, dy_edge));
						float dz_vert = max(0.0, z_curr - blk_max2 - 1e-3);
						float dz_safe = min(dz_exit, dz_vert);
						k_skip = int(floor(max(0.0, dz_safe) / step_dz));
					}
				}

				// L1 fine block (B = 8.0 cells) — only if L2 did not skip
				if (k_skip == 0) {
					const float B1 = 8.0;
					int b1x = (ray_dgf_per_dz.x < -1e-7) ? (int(ceil(gf.x / B1)) - 1) : int(floor(gf.x / B1));
					int b1y = (ray_dgf_per_dz.y < -1e-7) ? (int(ceil(gf.y / B1)) - 1) : int(floor(gf.y / B1));
					if (b1x >= 0 && b1x < l1_idims.x && b1y >= 0 && b1y < l1_idims.y) {
						float blk_max1 = texelFetch(pyr_l1_tex, ivec2(b1x, b1y), 0).r;
						if (z_curr > blk_max1) {
							float dx_edge = (ray_dgf_per_dz.x > 1e-7) ? ((float(b1x + 1) * B1 - gf.x - 1e-3) / ray_dgf_per_dz.x)
								: ((ray_dgf_per_dz.x < -1e-7) ? ((float(b1x) * B1 - gf.x + 1e-3) / ray_dgf_per_dz.x) : 1e9);
							float dy_edge = (ray_dgf_per_dz.y > 1e-7) ? ((float(b1y + 1) * B1 - gf.y - 1e-3) / ray_dgf_per_dz.y)
								: ((ray_dgf_per_dz.y < -1e-7) ? ((float(b1y) * B1 - gf.y + 1e-3) / ray_dgf_per_dz.y) : 1e9);
							float dz_exit = max(0.0, min(dx_edge, dy_edge));
							float dz_vert = max(0.0, z_curr - blk_max1 - 1e-3);
							float dz_safe = min(dz_exit, dz_vert);
							k_skip = int(floor(max(0.0, dz_safe) / step_dz));
						}
					}
				}

				if (k_skip >= 1) {
					step_idx += k_skip;
					prev_valid = false;
					continue;
				}
			}
		}

		vec2 hw = sample_height_wet_raw(w_curr);

		if (hw.x > -1e4) {
			float h_curr = hw.x;
			if (h_curr >= z_curr) {
				hit = true;
				hit_wet = hw.y;

				if (step_idx > 0 && prev_valid) {
					// 1-step binary bisection + linear crossing refinement on continuous heightfield
					float z_hi_b = z_prev;
					float h_hi_b = h_prev;
					float z_lo_b = z_curr;
					float h_lo_b = h_curr;

					float z_mid = 0.5 * (z_hi_b + z_lo_b);
					vec2 w_mid = canvas_to_world_at_z(art_px, z_mid, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
					vec2 hw_mid = sample_height_wet_raw(w_mid);
					if (hw_mid.x > -1e4) {
						if (hw_mid.x >= z_mid) {
							z_lo_b = z_mid;
							h_lo_b = hw_mid.x;
							hit_wet = hw_mid.y;
						} else {
							z_hi_b = z_mid;
							h_hi_b = hw_mid.x;
						}
					}
					float f_hi = h_hi_b - z_hi_b; // < 0 (above terrain)
					float f_lo = h_lo_b - z_lo_b; // >= 0 (inside terrain)
					float t_cross = clamp(-f_hi / max(0.001, f_lo - f_hi), 0.0, 1.0);
					hit_z = mix(z_hi_b, z_lo_b, t_cross);
					hit_w = canvas_to_world_at_z(art_px, hit_z, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
					vec2 hw_hit = sample_height_wet_raw(hit_w);
					if (hw_hit.x > -1e4) {
						hit_wet = hw_hit.y;
					}
				} else {
					hit_z = h_curr;
					hit_w = w_curr;
				}
				break;
			}
			prev_valid = true;
			h_prev = h_curr;
		} else {
			prev_valid = false;
		}
		z_prev = z_curr;
		step_idx += 1;
	}

	if (!hit) {
		COLOR = vec4(0.0);
		discard;
	}

	// Water plane intersection (only when ray reaches below water_level_z in a wet cell)
	bool is_water = false;
	float water_depth = 0.0;
	if (hit_z < water_level_z && hit_wet >= 0.5) {
		is_water = true;
		vec2 w_water = canvas_to_world_at_z(art_px, water_level_z, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
		vec2 hw_w = sample_height_wet_raw(w_water);
		if (hw_w.x > -1e4 && hw_w.y >= 0.5 && hw_w.x < water_level_z) {
			hit_w = w_water;
			water_depth = max(0.0, water_level_z - hw_w.x);
		} else {
			water_depth = max(0.0, water_level_z - hit_z);
		}
		hit_z = water_level_z;
	}

	// Continuous terrain slope & outward normal at exact crossing (zero Venetian-blind flat-top flickering)
	vec3 n_w = vec3(0.0, 0.0, 1.0);
	float slope_mag = 0.0;
	float wall_n_blend = 0.0;
	bool water_tilt_active = false;
	bool grass_tilt_active = false;
	float local_max_h = hit_z;
	if (!is_water) {
		float eps = max(1.0, cell_size_vox * 0.25);
		float h_xp = sample_height_wet_raw(hit_w + vec2(eps, 0.0)).x;
		float h_xm = sample_height_wet_raw(hit_w - vec2(eps, 0.0)).x;
		float h_yp = sample_height_wet_raw(hit_w + vec2(0.0, eps)).x;
		float h_ym = sample_height_wet_raw(hit_w - vec2(0.0, eps)).x;
		if (h_xp < -1e4) { h_xp = hit_z; }
		if (h_xm < -1e4) { h_xm = hit_z; }
		if (h_yp < -1e4) { h_yp = hit_z; }
		if (h_ym < -1e4) { h_ym = hit_z; }
		local_max_h = max(hit_z, max(max(h_xp, h_xm), max(h_yp, h_ym)));

		vec2 g = vec2(h_xm - h_xp, h_ym - h_yp);
		slope_mag = length(g) / max(1.0, 2.0 * eps);
		// Continuous slope transition: 0 on flat ground/plateaus, 1 on true steep cliffs (dh/dx >= 0.90)
		wall_n_blend = smoothstep(0.35, 0.90, slope_mag);
		if (dot(g, g) > 1e-4) {
			vec3 wall_n = normalize(vec3(normalize(g), 0.12));
			n_w = normalize(mix(vec3(0.0, 0.0, 1.0), wall_n, wall_n_blend));
		}
	}
	bool is_cliff_face = (!is_water) && (slope_mag >= 0.45);

	// Pixel-art snapped XY strictly for surface grain, road pebbles, and wave streaks
	vec2 wp_s = floor(snap_xy(hit_w) / max(0.5, voxel_snap_xy));

	// Base albedo
	vec3 albedo = biome_c0;
	if (is_water) {
		if (!water_enhanced) {
			float depth_t = clamp(water_depth / 14.0, 0.0, 1.0);
			albedo = mix(water_shallow_rgb, water_deep_rgb, depth_t);
			float t_w = animate_water ? time_sec : 0.0;
			// Flowing horizontal pixel-art wave streaks (no polka-dot grid)
			float flow = sin(wp_s.x * 0.14 + t_w * 1.1) * 1.7 + sin(wp_s.x * 0.07 - t_w * 0.6) * 0.9;
			float w1 = sin(wp_s.y * 0.42 + flow - t_w * 1.8);
			float w2 = sin(wp_s.y * 0.22 - wp_s.x * 0.06 + t_w * 1.2);
			float ripple = w1 * 0.65 + w2 * 0.35;
			float glint = step(0.84, ripple) * step(0.52, hash21(vec2(floor(wp_s.x * 0.25), floor(wp_s.y * 0.5))));
			if (glint > 0.5) {
				albedo = mix(albedo, foam_rgb, 0.28);
			} else if (ripple > 0.58) {
				albedo = mix(albedo, water_shallow_rgb * 1.16, 0.32);
			} else if (ripple < -0.58) {
				albedo *= 0.92;
			}
			// Shore foam band near water_level_z - h_water
			float foam_edge = 1.9 + 0.5 * sin(wp_s.y * 0.45 + wp_s.x * 0.25 + t_w * 2.2);
			if (water_depth < foam_edge) {
				float f_amt = smoothstep(foam_edge, 0.2, water_depth);
				albedo = mix(albedo, foam_rgb, 0.72 * f_amt);
			}
		} else {
			float depth_t = clamp(water_depth / 14.0, 0.0, 1.0);
			float ql = water_quantize_levels;
			albedo = mix(water_shallow_rgb, water_deep_rgb, crush(depth_t, ql));
			float t_w = animate_water ? time_sec : 0.0;

			// L1 (bit 0): Subsurface Bed Refraction
			if ((water_layers_mask & 1) != 0 && bed_refraction_strength > 0.001) {
				float shore_fade = smoothstep(0.0, 2.5, water_depth);
				vec2 refr_off = vec2(
					sin(wp_s.y * 0.24 + t_w * 1.9),
					cos(wp_s.x * 0.21 - t_w * 1.5)
				) * (bed_refraction_strength * 2.4 * shore_fade);
				vec2 bed_w = hit_w + refr_off;
				vec2 hw_bed = sample_height_wet_raw(bed_w);
				if (hw_bed.x > -1e4 && hw_bed.y >= 0.5 && hw_bed.x < water_level_z) {
					vec4 sp_bed = sample_splat_at(bed_w);
					float bsum = sp_bed.r + sp_bed.g + sp_bed.b + sp_bed.a;
					vec3 bed_col = biome_c0;
					if (bsum > 0.001) {
						bed_col = (biome_c0 * sp_bed.r + biome_c1 * sp_bed.g + biome_c2 * sp_bed.b + biome_c3 * sp_bed.a) / bsum;
					}
					vec2 bed_wp_s = floor(snap_xy(bed_w) / max(0.5, voxel_snap_xy));
					float bed_grain = (hash21(bed_wp_s) - 0.5) * 0.04;
					bed_col = clamp(bed_col * 0.72 + bed_grain, 0.0, 1.0);
					float refr_w = clamp(exp(-water_depth * 0.22) * bed_refraction_strength, 0.0, 0.92);
					albedo = mix(albedo, bed_col, refr_w);
				}
			}

			// L2 (bit 1): Warped Voronoi Caustics (shallow water only)
			if ((water_layers_mask & 2) != 0 && water_depth < 12.0 && caustics_strength > 0.001) {
				float ca_mask = smoothstep(12.0, 1.0, water_depth) * smoothstep(0.0, 0.8, water_depth);
				float ca_val = warped_voronoi_caustics(wp_s, t_w);
				vec3 ca_col = clamp(mix(water_shallow_rgb * 1.45, foam_rgb, 0.45), 0.0, 1.0);
				albedo = mix(albedo, ca_col, clamp(ca_val * ca_mask * caustics_strength, 0.0, 0.85));
			}

			// L6 (bit 5) pre-pass: evaluate wake contribution so wake_flux can boost Layer 3 wavelets (0 fetches when off/idle)
			vec4 wake_val = vec4(0.0);
			if ((water_layers_mask & 32) != 0 && u_wake_count > 0) {
				wake_val = eval_water_wake(hit_w, wp_s, t_w);
			}

			// L3 (bit 2): Quantized Pixel Wavelets
			bool has_wavelets = (water_layers_mask & 4) != 0 && ripple_strength > 0.001;
			float wavelet_h = 0.5;
			vec2 wavelet_grad = vec2(0.0);
			if (has_wavelets) {
				float eff_ripple = clamp(ripple_strength * (1.0 + wake_val.w * 0.85), 0.0, 1.5);
				float w_a = sin(wp_s.x * 0.28 + wp_s.y * 0.14 - t_w * 1.75) * 0.50;
				float w_b = sin(-wp_s.x * 0.19 + wp_s.y * 0.36 + t_w * 1.35) * 0.32;
				float w_c = cos(wp_s.x * 0.43 - wp_s.y * 0.29 - t_w * 2.40) * 0.18;
				wavelet_h = crush(clamp(0.5 + 0.5 * (w_a + w_b + w_c), 0.0, 1.0), ql);

				float w_ax = sin((wp_s.x + 1.0) * 0.28 + wp_s.y * 0.14 - t_w * 1.75) * 0.50
					+ sin(-(wp_s.x + 1.0) * 0.19 + wp_s.y * 0.36 + t_w * 1.35) * 0.32
					+ cos((wp_s.x + 1.0) * 0.43 - wp_s.y * 0.29 - t_w * 2.40) * 0.18;
				float w_ay = sin(wp_s.x * 0.28 + (wp_s.y + 1.0) * 0.14 - t_w * 1.75) * 0.50
					+ sin(-wp_s.x * 0.19 + (wp_s.y + 1.0) * 0.36 + t_w * 1.35) * 0.32
					+ cos(wp_s.x * 0.43 - (wp_s.y + 1.0) * 0.29 - t_w * 2.40) * 0.18;
				float wx_q = crush(clamp(0.5 + 0.5 * w_ax, 0.0, 1.0), ql);
				float wy_q = crush(clamp(0.5 + 0.5 * w_ay, 0.0, 1.0), ql);
				wavelet_grad = vec2(wavelet_h - wx_q, wavelet_h - wy_q);

				float crest = smoothstep(0.62, 0.92, wavelet_h);
				float trough = smoothstep(0.38, 0.08, wavelet_h);
				albedo = mix(albedo, clamp(water_shallow_rgb * 1.24, 0.0, 1.0), clamp(crest * eff_ripple * 0.48, 0.0, 0.85));
				albedo = mix(albedo, albedo * 0.84, clamp(trough * eff_ripple * 0.42, 0.0, 0.72));
			}

			// L4 (bit 3): Concentric Shore Lapping Rings
			if ((water_layers_mask & 8) != 0 && shore_foam_rings > 0.01) {
				float wobble = sin(wp_s.y * 0.33 + wp_s.x * 0.27 + t_w * 2.1) * 0.38
					+ cos(wp_s.x * 0.19 - wp_s.y * 0.23 - t_w * 1.4) * 0.24;
				float shore_d = max(0.0, water_depth + wobble);
				float ring_span = max(2.2, shore_foam_rings * 1.85);
				float rim = smoothstep(1.45, 0.25, water_depth + wobble * 0.5);
				albedo = mix(albedo, foam_rgb, rim * 0.82);
				if (shore_d < ring_span) {
					float ring_env = smoothstep(ring_span, 0.4, shore_d);
					float phase = shore_d * (shore_foam_rings / max(1.0, ring_span * 0.45)) - t_w * 1.65;
					float band = smoothstep(0.62, 0.88, sin(phase * 6.2831853));
					float band_q = crush(band * ring_env, max(2.0, ql));
					albedo = mix(albedo, foam_rgb, band_q * 0.58);
				}
			}

			// L5 (bit 4): Pulsing Pixel Sun Glint aligned to sun_dir_world.xy on wave crests
			if ((water_layers_mask & 16) != 0) {
				vec2 s_xy = sun_dir_world.xy;
				float s_len = length(s_xy);
				vec2 s_dir = (s_len > 1e-4) ? (s_xy / s_len) : vec2(0.7071, -0.7071);
				float wg_len = length(wavelet_grad);
				float sun_align = (wg_len > 1e-4)
					? clamp(0.5 + 0.5 * dot(wavelet_grad / wg_len, s_dir), 0.0, 1.0)
					: (0.55 + 0.45 * sin(dot(wp_s, s_dir) * 0.22 - t_w * 2.2));
				float crest_src = has_wavelets ? wavelet_h : (0.5 + 0.5 * eval_water_wave_z(hit_w, t_w, 1.0));
				float sparkle_cell = hash21(floor(wp_s * 0.5) + vec2(floor(t_w * 2.5), floor(t_w * 1.7)));
				float pulse = 0.5 + 0.5 * sin(t_w * 3.8 + wp_s.x * 0.37 - wp_s.y * 0.29);
				float crest_gate = smoothstep(0.60, 0.86, crest_src);
				float glint_mask = step(0.82, sparkle_cell) * step(0.45, pulse) * crest_gate * smoothstep(0.35, 0.90, sun_align);
				albedo = mix(albedo, mix(foam_rgb, vec3(1.0, 0.98, 0.92), 0.65), glint_mask * (0.45 + 0.50 * pulse));
			}

			// L6 (bit 5): Blend quantized sailed-path wake & hull collar foam
			float wake_foam_raw = max(max(wake_val.x, wake_val.y * 0.78), wake_val.z * 0.90);
			if (wake_foam_raw > 0.01) {
				float wf_q = crush(clamp(wake_foam_raw, 0.0, 1.0), max(2.0, ql));
				albedo = mix(albedo, foam_rgb, clamp(wf_q * 0.88, 0.0, 0.92));
			}

			// Subtle water surface normal tilt (<= 0.18 slope) from quantized wavelet gradient
			if (length(wavelet_grad) > 1e-4) {
				vec2 g_tilt = wavelet_grad * (1.2 * clamp(ripple_strength, 0.0, 1.0));
				float g_len = length(g_tilt);
				if (g_len > 0.18) {
					g_tilt *= (0.18 / g_len);
				}
				n_w = normalize(vec3(g_tilt, 1.0));
				water_tilt_active = true;
			}
		}
	} else {
		vec4 sp = sample_splat_at(hit_w);
		float wsum = sp.r + sp.g + sp.b + sp.a;
		vec3 ground_col = biome_c0;
		if (wsum > 0.001) {
			ground_col = (biome_c0 * sp.r + biome_c1 * sp.g + biome_c2 * sp.b + biome_c3 * sp.a) / wsum;
		}
		// Subtle deterministic world-snapped grain + soft macro tone variation
		float grain = (hash21(wp_s) - 0.5) * 0.032;
		float macro = (sin(wp_s.x * 0.09) * cos(wp_s.y * 0.09)) * 0.025;
		ground_col = clamp(ground_col + grain + macro, 0.0, 1.0);

		if (is_cliff_face) {
			// Continuous geological cliff strata computed strictly from actual hit_z
			float band_h = max(1.8, voxel_step_z * 2.4);
			float strata_id = floor(hit_z / band_h);
			float strata_var = hash21(vec2(strata_id, 17.3));
			float strata_seam = smoothstep(0.18, 0.0, fract(hit_z / band_h));
			vec3 rock_base = mix(biome_c3, strata_dark_rgb, 0.14 + 0.24 * strata_var);
			rock_base = mix(rock_base, strata_dark_rgb, strata_seam * 0.22);
			rock_base = clamp(rock_base + grain * 0.65, 0.0, 1.0);
			// Subtle crevice darkening on lower slopes without flat-top sand striping
			float face_ao = mix(1.0, 0.84, clamp((local_max_h - hit_z) / 14.0, 0.0, 1.0));
			rock_base *= face_ao;
			// Smoothly blend rock strata onto steep cliffs; preserve ground albedo on gentle hills
			float rock_mask = smoothstep(0.45, 1.15, slope_mag);
			albedo = mix(ground_col, rock_base, rock_mask);
		} else {
			albedo = ground_col;
			// Crisp road edge accent when B channel dominates
			if (sp.b > 0.35) {
				float pebble = (hash21(wp_s + vec2(9.1, 3.7)) - 0.5) * 0.05;
				albedo = clamp(mix(albedo, biome_c2, 0.65) + pebble, 0.0, 1.0);
			}
		}

		// v1.6.0 U3: 2-bit packed vehicle/unit tread marks on soil/snow/sand only (skip water, cliffs & roads)
		float tread_val = 0.0;
		if (tread_enabled && !is_cliff_face && sp.b <= 0.35) {
			tread_val = sample_tread_at(hit_w);
			if (tread_val > 0.01) {
				vec3 tread_col = mix(albedo * 0.48, strata_dark_rgb * 0.72, 0.35);
				albedo = mix(albedo, tread_col, clamp(tread_val * 0.72, 0.0, 0.72));
			}
		}

		// Scorch / crater darkening from scorch_tex
		float scorch = sample_scorch_at(hit_w);
		if (scorch > 0.01) {
			vec3 char_col = vec3(0.09, 0.08, 0.07);
			albedo = mix(albedo, char_col, clamp(scorch * 0.85, 0.0, 0.88));
		}

		// v1.6.5 F1: Interactive pixel-art grass blades & unified air-field deflection (0 B VRAM, +0 DC)
		if (grass_enhanced && !is_cliff_face && sp.r > 0.35 && sp.b <= 0.35 && scorch <= 0.15) {
			float flatten = clamp(tread_val * 1.15, 0.0, 1.0);
			float stand = 1.0 - flatten * 0.85;
			float blade_h = clamp(grass_blade_height_px, 1.0, 6.0);
			float gain = clamp(grass_bend_gain, 0.0, 3.0);
			float active_thr = 1.0 - clamp(grass_density, 0.0, 1.0);
			float max_bend = blade_h * 0.95 + 0.5;
			vec2 base_air = eval_air_force_xy(hit_w, u_air_time_sec, 0.0);
			vec2 up_dir = vec2(-sin_y, -cos_y);
			vec2 sun_opp = (length(sun_dir_world.xy) > 1e-4) ? -normalize(sun_dir_world.xy) : vec2(-0.7071, 0.7071);

			vec2 tuft_cell = floor(wp_s / 3.0);
			bool hit_blade = false;
			bool hit_shadow = false;
			float best_u = -1.0;
			float best_var = 0.0;
			vec2 best_bend = vec2(0.0);

			for (int dy = -1; dy <= 1; dy++) {
				for (int dx = -1; dx <= 1; dx++) {
					vec2 nc = tuft_cell + vec2(float(dx), float(dy));
					float nh = hash21(nc + vec2(3.17, 7.91));
					if (nh < active_thr) {
						continue;
					}
					vec2 anchor = nc * 3.0 + vec2(
						0.5 + floor(hash21(nc + vec2(11.3, 2.7)) * 2.0),
						0.5 + floor(hash21(nc + vec2(5.1, 13.9)) * 2.0)
					);
					float gust_var = 1.0 + 0.18 * u_wind_gust_strength * sin(u_air_time_sec * u_wind_gust_freq * 6.2831853 + nc.x * 0.71 + nc.y * 0.53 + nh * 6.2831853);
					vec2 air_f = base_air * gust_var;
					vec2 raw_bend = air_f * (0.28 * gain * stand * (blade_h / 3.0));
					float blen = length(raw_bend);
					vec2 bend_px = (blen > max_bend && blen > 1e-4) ? (raw_bend * (max_bend / blen)) : raw_bend;

					float eff_h = max(0.6, blade_h * (0.65 + 0.45 * hash21(nc + vec2(29.1, 1.3))) * stand);
					float upright_h = eff_h * clamp(1.0 - length(bend_px) / max(1.0, blade_h * 1.45), 0.22, 1.0);
					vec2 tip_off = up_dir * (upright_h * 0.65) + bend_px;
					vec2 rel = (wp_s + vec2(0.5)) - anchor;

					vec2 sh_px = floor(anchor + sun_opp * 0.8 + bend_px * 0.25);
					if (all(equal(wp_s, sh_px))) {
						hit_shadow = true;
					}

					float seg_l2 = dot(tip_off, tip_off);
					float u = (seg_l2 > 1e-4) ? clamp(dot(rel, tip_off) / seg_l2, 0.0, 1.0) : 0.0;
					vec2 closest = tip_off * u;
					float d_px = length(rel - closest);
					if (d_px <= 0.62 && u > best_u) {
						hit_blade = true;
						best_u = u;
						best_var = nh;
						best_bend = bend_px;
					}
				}
			}

			if (hit_shadow && !hit_blade) {
				albedo *= mix(0.76, 0.90, flatten);
			}
			if (hit_blade) {
				vec3 g_root = mix(biome_c0, biome_c1, 0.45) * 0.74;
				vec3 g_mid = mix(biome_c0 * 0.92, biome_c1 * 1.08, 0.55);
				vec3 g_tip = clamp(mix(biome_c0, biome_c1, 0.50) * 1.28 + vec3(0.03, 0.05, 0.01), 0.0, 1.0);
				vec3 blade_col = (best_u < 0.5)
					? mix(g_root, g_mid, best_u * 2.0)
					: mix(g_mid, g_tip, (best_u - 0.5) * 2.0);
				blade_col = clamp(blade_col + (best_var - 0.5) * 0.08, 0.0, 1.0);
				if (flatten > 0.01) {
					vec3 crushed_col = mix(blade_col * 0.58, strata_dark_rgb, 0.40);
					blade_col = mix(blade_col, crushed_col, flatten * 0.85);
				}
				albedo = mix(albedo, blade_col, clamp(0.78 + 0.20 * best_u, 0.0, 0.98));

				vec2 g_tilt = best_bend * (0.09 * best_u * stand);
				float gt_len = length(g_tilt);
				if (gt_len > 0.14) {
					g_tilt *= (0.14 / gt_len);
				}
				if (gt_len > 1e-4) {
					n_w = normalize(vec3(g_tilt, 1.0));
					grass_tilt_active = true;
				}
			}
		}
	}

	// Directional sun lighting + 10-step self-shadow march from actual hit_z
	float l_len = length(sun_dir_world);
	vec3 l_unit = (l_len > 1e-4) ? (sun_dir_world / l_len) : vec3(0.390, -0.390, 0.834);
	float ndotl = max(0.0, dot(n_w, l_unit));

	float shadow_occ = 0.0;
	if (shadow_strength > 0.001 && l_unit.z > 0.05) {
		vec3 s_origin = vec3(hit_w, hit_z + 0.5 * max(0.5, voxel_step_z));
		if (wall_n_blend > 0.1) {
			s_origin.xy += n_w.xy * max(1.0, cell_size_vox * 0.25) * wall_n_blend;
		}
		float s_step = max(1.5, cell_size_vox * 0.45);
		for (int s = 1; s <= SHADOW_MARCH_STEPS; s++) {
			vec3 sp_pos = s_origin + l_unit * (float(s) * s_step);
			vec2 s_hw = sample_height_wet_raw(sp_pos.xy);
			if (s_hw.x < -1e4) {
				break;
			}
			if (s_hw.x > sp_pos.z + 0.35) {
				shadow_occ = 1.0;
				break;
			}
		}
	}

	float ndotl_lit = ndotl * (1.0 - shadow_occ * clamp(shadow_strength, 0.0, 1.0));
	if (shading_bands > 1) {
		float dither_px = bayer4x4(art_ipx);
		ndotl_lit = quantize_light_scalar(ndotl_lit, shading_bands, dither_px);
	}

	float wall_amb = mix(1.0, 0.86, wall_n_blend);
	float sun_mul = (0.62 + 0.52 * ndotl_lit) * wall_amb;
	vec3 rgb = albedo * sun_mul;

	// Oklab ΔL=0 Hue-Shift (matching sprite_stack_fast.gdshader)
	if (hue_shift_strength > 0.001) {
		float eff_str = clamp(hue_shift_strength, 0.0, 1.0);
		vec3 ok = rgb_to_oklab(clamp(rgb, 0.0, 1.0));
		float L = clamp(ok.x, 0.0, 1.0);
		float env = 4.0 * L * (1.0 - L);
		float le = clamp(ndotl_lit, 0.0, 1.0);
		float sh_w = pow(max(0.0, 1.0 - le), 1.4);
		float hi_w = smoothstep(0.55, 1.0, le);
		ok.y += (eff_str * env) * (0.012 * hi_w - 0.008 * sh_w);
		ok.z += (eff_str * env) * (0.032 * hi_w - 0.036 * sh_w);
		ok.yz *= (1.0 + 0.12 * eff_str * (4.0 * le * (1.0 - le)));
		rgb = oklab_to_srgb(ok);
	}

	// v1.6.0 U3: Evaluate FoW before point lights so SHROUD/EXPLORED zero out dynamic light contribution
	bool fow_is_vis = true;
	bool fow_is_exp = true;
	if (fow_enabled) {
		vec2 fv = sample_fow_presplit(hit_w);
		float d_fow = bayer4x4(art_ipx);
		fow_is_vis = fv.y >= d_fow;
		fow_is_exp = fv.x >= d_fow;
	}

	// v1.6.0 U1: Unified Dynamic Point Lights (after Oklab ΔL=0; NORMAL output below stays intact for PointLight2D)
	if (u_point_light_count > 0 && fow_is_vis) {
		float pt_dither = (shading_bands > 1) ? bayer4x4(art_ipx) : 0.0;
		vec3 pt_light = eval_unified_point_lights(vec3(hit_w, hit_z), n_w, shading_bands, pt_dither);
		rgb += albedo * pt_light;
	}

	// v1.6.0 U3: FoW tint applied AFTER lighting & Oklab (SHROUD ~0.14x cool dark; EXPLORED ~0.52x cool blue-tinted)
	if (fow_enabled) {
		if (!fow_is_exp) {
			rgb = rgb * vec3(0.11, 0.135, 0.175);
		} else if (!fow_is_vis) {
			rgb = rgb * vec3(0.44, 0.51, 0.61);
		}
	}

	// v1.6.0 U3: Tactical vector rings at hit_w (0 B VRAM, +0 DC; hidden in SHROUD)
	if (u_ring_count > 0 && fow_is_exp) {
		int rcnt = clamp(u_ring_count, 0, 16);
		for (int ri = 0; ri < 16; ri++) {
			if (ri >= rcnt) {
				break;
			}
			vec4 rpr = u_ring_pos_rad_w[ri];
			vec4 rci = u_ring_col_style[ri];
			float rad = rpr.z;
			float lw = max(0.25, rpr.w);
			float r_alpha = abs(rci.a);
			if (rad <= 0.01 || r_alpha <= 0.001) {
				continue;
			}
			vec2 rd = hit_w - rpr.xy;
			float rdist = length(rd);
			if (abs(rdist - rad) <= lw * 0.5) {
				bool draw_px = true;
				if (rci.a < 0.0) {
					float ang = atan(rd.y, rd.x);
					float segs = max(8.0, round(rad * 0.35));
					draw_px = fract((ang / 6.2831853 + 0.5) * segs) < 0.55;
				}
				if (draw_px) {
					rgb = mix(rgb, rci.rgb, clamp(r_alpha, 0.0, 1.0));
				}
			}
		}
	}

	// Rotate world normal into camera-aligned Godot 4.4 canvas_item NORMAL space for PointLight2D.
	// Godot 4.4 canvas_item NORMAL is screen-space: +X right, +Y down, +Z out of screen (verified in Vulkan 4.4.1).
	// Flat tops/water emit (0, 0, 1) for symmetric radial pools; cliff faces emit rotated outward wall normal.
	if (wall_n_blend > 0.001) {
		float nrx = n_w.x * cos_y - n_w.y * sin_y;
		float nry = n_w.x * sin_y + n_w.y * cos_y;
		float nrz = n_w.z;
		vec3 wall_cam_n = normalize(vec3(nrx, nry * squash_y, max(0.15, nry * cos_p + nrz * squash_y)));
		NORMAL = normalize(mix(vec3(0.0, 0.0, 1.0), wall_cam_n, wall_n_blend));
	} else if (water_tilt_active || grass_tilt_active) {
		float nrx = n_w.x * cos_y - n_w.y * sin_y;
		float nry = n_w.x * sin_y + n_w.y * cos_y;
		float nrz = n_w.z;
		NORMAL = normalize(vec3(nrx, nry * squash_y, max(0.15, nry * cos_p + nrz * squash_y)));
	} else {
		NORMAL = vec3(0.0, 0.0, 1.0);
	}

	COLOR = vec4(clamp(rgb, 0.0, 1.0), 1.0);
}
