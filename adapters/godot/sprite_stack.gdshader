shader_type canvas_item;

// VoxelStack Studio v0.01 — Godot 4.2+ Sprite-Stack PBR & Oklab Shader
// Supports per-part Normal-Map Sun, Emissive Glow, Team Color Swap,
// GPU Oklab Palette Lock (zero dither), and optional 4n/8n Silhouette Outline.

uniform sampler2D normal_tex : filter_nearest;
uniform sampler2D emissive_tex : filter_nearest;
uniform sampler2D team_tex : filter_nearest;

uniform bool use_normal_sun = true;
uniform bool flip_normal_y = false;
uniform vec3 sun_dir = vec3(0.4056, 0.4056, 0.8192);

uniform bool use_team_color = false;
uniform vec3 team_rgb = vec3(0.18, 0.77, 0.84);

uniform bool use_emissive = true;
uniform float emissive_boost = 0.34;

uniform bool palette_lock_enabled = false;
uniform int palette_count = 0;
uniform vec3 palette_rgb[64];
uniform vec3 palette_oklab[64];

uniform int outline_mode = 0; // 0 = off, 1 = 4n, 2 = 8n
uniform vec4 outline_color : source_color = vec4(0.043, 0.055, 0.078, 1.0);
uniform vec4 cell_uv_bounds = vec4(0.0, 0.0, 1.0, 1.0);

varying vec4 v_modulate;

float srgb_to_linear_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.04045) ? (cc / 12.92) : pow((cc + 0.055) / 1.055, 2.4);
}

// Exact Bjorn Ottosson sRGB -> Oklab conversion matching engine/palette.py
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

bool uv_in_bounds(vec2 n_uv) {
	return (
		n_uv.x >= cell_uv_bounds.x && n_uv.x <= cell_uv_bounds.z &&
		n_uv.y >= cell_uv_bounds.y && n_uv.y <= cell_uv_bounds.w
	);
}

void vertex() {
	v_modulate = COLOR;
}

void fragment() {
	vec4 base_col = texture(TEXTURE, UV);

	// Transparent pixels: optional crisp 4n/8n silhouette outline pass
	if (base_col.a < 0.5) {
		if (outline_mode > 0 && base_col.a <= 0.01) {
			vec2 px = TEXTURE_PIXEL_SIZE;
			vec2 u_l = UV + vec2(-px.x, 0.0);
			vec2 u_r = UV + vec2(px.x, 0.0);
			vec2 u_u = UV + vec2(0.0, -px.y);
			vec2 u_d = UV + vec2(0.0, px.y);
			bool hit =
				(uv_in_bounds(u_l) && texture(TEXTURE, u_l).a >= 0.5) ||
				(uv_in_bounds(u_r) && texture(TEXTURE, u_r).a >= 0.5) ||
				(uv_in_bounds(u_u) && texture(TEXTURE, u_u).a >= 0.5) ||
				(uv_in_bounds(u_d) && texture(TEXTURE, u_d).a >= 0.5);
			if (!hit && outline_mode >= 2) {
				vec2 u_ul = UV + vec2(-px.x, -px.y);
				vec2 u_ur = UV + vec2(px.x, -px.y);
				vec2 u_dl = UV + vec2(-px.x, px.y);
				vec2 u_dr = UV + vec2(px.x, px.y);
				hit =
					(uv_in_bounds(u_ul) && texture(TEXTURE, u_ul).a >= 0.5) ||
					(uv_in_bounds(u_ur) && texture(TEXTURE, u_ur).a >= 0.5) ||
					(uv_in_bounds(u_dl) && texture(TEXTURE, u_dl).a >= 0.5) ||
					(uv_in_bounds(u_dr) && texture(TEXTURE, u_dr).a >= 0.5);
			}
			if (hit) {
				COLOR = outline_color * v_modulate;
			} else {
				COLOR = vec4(0.0);
			}
		} else {
			COLOR = vec4(0.0);
		}
	} else {
		vec3 rgb = base_col.rgb;
		vec4 norm_s = texture(normal_tex, UV);
		vec4 em_s = texture(emissive_tex, UV);
		vec4 tm_s = texture(team_tex, UV);

		float em_alpha = use_emissive ? em_s.a : 0.0;
		float tm_alpha = tm_s.a;

		// 1. Live Team Color Swap via team_tex.a
		if (use_team_color && tm_alpha > 0.02) {
			float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
			float shade = 0.22 + 1.28 * lum;
			float hi = (lum > 0.78) ? ((lum - 0.78) * (140.0 / 255.0)) : 0.0;
			vec3 team_shaded = clamp(team_rgb * shade + vec3(hi), 0.0, 1.0);
			rgb = mix(rgb, team_shaded, tm_alpha);
		}

		// 2. Dynamic Normal-Map Sun Shading (protected by 1.0 - em_alpha)
		if (use_normal_sun && norm_s.a > 0.01) {
			vec3 n = norm_s.rgb * 2.0 - 1.0;
			if (flip_normal_y) {
				n.y = -n.y;
			}
			float n_len = length(n);
			vec3 n_unit = (n_len > 1e-4) ? (n / n_len) : vec3(0.0, 0.0, 1.0);
			float l_len = length(sun_dir);
			vec3 l_unit = (l_len > 1e-4) ? (sun_dir / l_len) : vec3(0.4056, 0.4056, 0.8192);
			float ndotl = max(0.0, dot(n_unit, l_unit));
			float rim = max(0.0, 1.0 - abs(n_unit.z)) * 0.08;
			float sun_mul = 0.68 + 0.56 * ndotl + rim;
			float final_mul = sun_mul * (1.0 - em_alpha) + em_alpha;
			rgb *= final_mul;
		}

		// 3. Emissive Glow Boost
		if (use_emissive && em_alpha > 0.04) {
			rgb += em_s.rgb * emissive_boost * em_alpha;
		}
		rgb = clamp(rgb, 0.0, 1.0);

		// 4. Oklab Palette Lock (zero dithering; protects emissive > 0.15 and team_mask > 0.15)
		if (palette_lock_enabled && palette_count >= 2 && em_alpha <= 0.15 && tm_alpha <= 0.15) {
			vec3 lab = rgb_to_oklab(rgb);
			float best_dist2 = 1e9;
			vec3 best_rgb = rgb;
			int max_p = min(palette_count, 64);
			for (int i = 0; i < 64; i++) {
				if (i >= max_p) {
					break;
				}
				vec3 d = lab - palette_oklab[i];
				float dist2 = dot(d, d);
				if (dist2 < best_dist2) {
					best_dist2 = dist2;
					best_rgb = palette_rgb[i];
				}
			}
			rgb = best_rgb;
		}

		COLOR = vec4(rgb, base_col.a) * v_modulate;
	}
}
