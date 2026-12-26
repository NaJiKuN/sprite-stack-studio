shader_type spatial;
render_mode unshaded, depth_draw_always, cull_back;

// VoxelStack Studio v1.3 -- 1-DC GPU Ballistic Voxel Cubes (`2,048` Cubes via 64x32 RGBA32F Texture2DRD)
// - ZERO CPU readback, ZERO per-frame MultiMesh buffer uploads, EntityID == 0 (Layer 1 only!).
// - Snaps every cube strictly onto the 1:1 voxel lattice (`floor(pos_vs) + 0.5`) with sun + RG16F shadows + PointLights.

uniform sampler2D particle_pos_tex : filter_nearest;
uniform sampler2D particle_vel_tex : filter_nearest;
uniform bool particles_ready = false;
uniform sampler2D shadow_mask_tex : filter_nearest;

uniform vec3 cam_center_vs = vec3(0.0);
uniform float cam_yaw_rad = 0.0;
uniform float elev_rad = 0.747;
uniform vec3 sun_dir_vr = vec3(0.4056, 0.4056, 0.8192);
uniform vec3 sun_color = vec3(1.0, 0.96, 0.88);
uniform vec3 ambient_color = vec3(0.35, 0.39, 0.46);
uniform float shadow_strength = 0.58;
uniform vec2 k_throw_world = vec2(-0.55, -0.55);
uniform vec4 shadow_uv_xform = vec4(0.002, 0.003, 0.5, 0.5);

uniform int shading_bands = 0;
uniform float hue_shift_strength = 0.0;
uniform float hdr_emissive_gain = 0.85;
uniform int point_light_count = 0;
uniform vec4 point_lights_pos_r[32];
uniform vec4 point_lights_col_i[32];
// v1.4.2 RG8 Fog of War culling -> 0 sparks/smoke leaking above unexplored/explored fog!
uniform sampler2D fow_tex : filter_linear;
uniform bool fow_enabled = false;
uniform vec4 fow_bounds = vec4(512.0, 512.0, 0.0009765625, 0.0009765625);

varying vec3 v_world_vs;
varying vec3 v_normal_vs;
varying flat vec3 v_rgb;
varying flat float v_alive;
varying flat float v_emissive;

float bayer4x4(ivec2 px) {
	int idx = ((px.y & 3) << 2) | (px.x & 3);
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

vec3 linear_rgb_to_oklab(vec3 c) {
	vec3 cl = max(vec3(0.0), c);
	float l_c = 0.4122214708 * cl.r + 0.5363325363 * cl.g + 0.0514459929 * cl.b;
	float m_c = 0.2119034982 * cl.r + 0.6806995451 * cl.g + 0.1073969566 * cl.b;
	float s_c = 0.0883024619 * cl.r + 0.2817188376 * cl.g + 0.6299787005 * cl.b;
	float l_ = pow(max(0.0, l_c), 0.3333333333);
	float m_ = pow(max(0.0, m_c), 0.3333333333);
	float s_ = pow(max(0.0, s_c), 0.3333333333);
	return vec3(
		0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
		1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
		0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
	);
}

vec3 oklab_to_linear_rgb(vec3 ok) {
	float l_ = ok.x + 0.3963377774 * ok.y + 0.2158037573 * ok.z;
	float m_ = ok.x - 0.1055613458 * ok.y - 0.0638541728 * ok.z;
	float s_ = ok.x - 0.0894841775 * ok.y - 1.2914855480 * ok.z;
	float l = l_ * l_ * l_;
	float m = m_ * m_ * m_;
	float s = s_ * s_ * s_;
	return max(vec3(0.0), vec3(
		+4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
	));
}

vec3 apply_oklab_hue_shift_linear(vec3 lin_rgb, float l_eff, float strength) {
	if (strength <= 0.001) {
		return lin_rgb;
	}
	vec3 ok = linear_rgb_to_oklab(lin_rgb);
	float L = clamp(ok.x, 0.0, 1.0);
	float env = 4.0 * L * (1.0 - L);
	float s = clamp(strength, 0.0, 1.0);
	float le = clamp(l_eff, 0.0, 1.0);
	float sh_w = pow(max(0.0, 1.0 - le), 1.4);
	float hi_w = smoothstep(0.55, 1.0, le);
	ok.y += (s * env) * (0.012 * hi_w - 0.008 * sh_w);
	ok.z += (s * env) * (0.032 * hi_w - 0.036 * sh_w);
	ok.yz *= (1.0 + 0.12 * s * (4.0 * le * (1.0 - le)));
	return clamp(oklab_to_linear_rgb(ok), 0.0, 1.0);
}

void vertex() {
	if (!particles_ready) {
		v_alive = 0.0;
		v_emissive = 0.0;
		VERTEX = vec3(0.0, -9999.0, 0.0);
		v_world_vs = vec3(0.0);
		v_normal_vs = vec3(0.0, 0.0, 1.0);
		v_rgb = vec3(0.0);
	} else {
		ivec2 tc = ivec2(INSTANCE_ID & 63, INSTANCE_ID >> 6);
		vec4 p0 = texelFetch(particle_pos_tex, tc, 0);
		if (p0.w <= 0.001) {
			v_alive = 0.0;
			v_emissive = 0.0;
			VERTEX = vec3(0.0, -9999.0, 0.0);
			v_world_vs = vec3(0.0);
			v_normal_vs = vec3(0.0, 0.0, 1.0);
			v_rgb = vec3(0.0);
		} else {
			v_alive = 1.0;
			int packed = max(0, int(round(texelFetch(particle_vel_tex, tc, 0).w)));
			float r5 = float(packed & 31) / 31.0;
			float g6 = float((packed >> 5) & 63) / 63.0;
			float b5 = float((packed >> 11) & 31) / 31.0;
			float vox_sz = (((packed >> 16) & 1) != 0) ? 2.0 : 1.0;
			v_emissive = (((packed >> 18) & 1) != 0) ? 1.0 : 0.0;
			v_rgb = vec3(r5, g6, b5);

			// Snap particle center strictly onto 1:1 voxel lattice (0 Mixels!)
			vec3 c_vs = floor(p0.xyz) + vec3(0.5);
			vec3 c_gd = vec3(c_vs.x, c_vs.z, c_vs.y);
			VERTEX = VERTEX * vox_sz + c_gd;
			v_world_vs = c_vs + vec3(VERTEX.x - c_gd.x, VERTEX.z - c_gd.z, VERTEX.y - c_gd.y);
			v_normal_vs = normalize(vec3(NORMAL.x, NORMAL.z, NORMAL.y));
		}
	}
}

void fragment() {
	if (v_alive < 0.5) {
		discard;
	}
	if (fow_enabled) {
		vec2 f_uv = clamp((v_world_vs.xy + fow_bounds.xy) * fow_bounds.zw, vec2(0.0), vec2(1.0));
		if (texture(fow_tex, f_uv).g < 0.5) {
			discard;
		}
	}
	if (v_emissive > 0.5) {
		// Peak-normalized HDR battle ember / spark (> 1.02 triggers Bilateral Bloom cleanly without accidental clamping!)
		float pk = max(v_rgb.r, max(v_rgb.g, v_rgb.b));
		vec3 norm_c = (pk > 1e-4) ? (v_rgb / pk) : vec3(0.0);
		ALBEDO = norm_c * (1.0 + max(0.0, hdr_emissive_gain) * 0.65);
	} else {
		float c_cam = cos(cam_yaw_rad);
		float s_cam = sin(cam_yaw_rad);
		float sin_e = max(0.15, sin(elev_rad));
		vec3 n_vr = normalize(vec3(c_cam * v_normal_vs.x - s_cam * v_normal_vs.y, s_cam * v_normal_vs.x + c_cam * v_normal_vs.y, v_normal_vs.z));
		float ndotl = max(0.0, dot(n_vr, sun_dir_vr));
		float dither_px = bayer4x4(ivec2(floor(v_world_vs.xy + vec2(v_world_vs.z, 0.0))));
		float ndotl_q = quantize_light_scalar(ndotl, shading_bands, dither_px);

		float shadow_mul = 1.0;
		if (shadow_strength > 0.001) {
			vec2 g_proj = v_world_vs.xy + v_world_vs.z * k_throw_world;
			vec2 rel_g = g_proj - cam_center_vs.xy;
			float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
			float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
			vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
			if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
				vec2 sh = texture(shadow_mask_tex, s_uv).rg;
				if (sh.r >= 0.75 && v_world_vs.z < sh.g - 0.65) {
					shadow_mul = 1.0 - shadow_strength;
				}
			}
		}

		vec3 pt_light = vec3(0.0);
		int plc = clamp(point_light_count, 0, 32);
		for (int li = 0; li < plc; li++) {
			vec4 pl_pr = point_lights_pos_r[li];
			vec3 d_w = pl_pr.xyz - v_world_vs;
			float dist2 = dot(d_w, d_w);
			float rad = max(1.0, pl_pr.w);
			if (dist2 < rad * rad) {
				float att = clamp(1.0 - sqrt(dist2) / rad, 0.0, 1.0);
				float p_term = quantize_light_scalar(att * att * 0.8, shading_bands, dither_px);
				vec4 pl_ci = point_lights_col_i[li];
				pt_light += pl_ci.rgb * (pl_ci.a * p_term);
			}
		}

		vec3 lit = v_rgb * (ambient_color + sun_color * (0.45 + 0.72 * ndotl_q) * shadow_mul + pt_light);
		float pt_lum = dot(pt_light, vec3(0.299, 0.587, 0.114));
		float l_eff = clamp(ndotl_q * shadow_mul + pt_lum * 0.85, 0.0, 1.0);
		ALBEDO = clamp(apply_oklab_hue_shift_linear(lit, l_eff, hue_shift_strength), 0.0, 1.0);
	}
}
