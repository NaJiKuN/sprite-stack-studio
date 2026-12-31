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
uniform bool inner_outline_enabled = false;
uniform float inner_outline_alpha = 0.85;

uniform int shading_bands = 0; // 0 = smooth legacy, >1 = Bayer-dithered quantized lightfield
uniform float hue_shift_strength = 0.0; // 0.0 = disabled legacy, >0.001 = Linear Oklab ΔL=0 hue-shift
uniform bool occlusion_dither_enabled = false;
uniform bool decode_xray_alpha_tag = false;
uniform float hit_flash_amount = 0.0;
uniform vec3 hit_flash_rgb = vec3(1.0, 0.97, 0.90);

varying vec4 v_modulate;

float srgb_to_linear_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.04045) ? (cc / 12.92) : pow((cc + 0.055) / 1.055, 2.4);
}

float linear_to_srgb_c(float c) {
	float cc = clamp(c, 0.0, 1.0);
	return (cc <= 0.0031308) ? (cc * 12.92) : (1.055 * pow(cc, 1.0 / 2.4) - 0.055);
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
	// Inner separation & batch-ID alpha decode pass runs BEFORE base_col.a < 0.5
	// so tagged opaque pixels ([8..247], 255) always restore COLOR.a = 1.0 even when outline_mode == 0.
	if (inner_outline_enabled) {
		ivec2 tex_sz = textureSize(TEXTURE, 0);
		ivec2 max_c = max(ivec2(0), tex_sz - ivec2(1));
		ivec2 px_coord = clamp(ivec2(floor(UV * vec2(tex_sz))), ivec2(0), max_c);
		vec4 raw = texelFetch(TEXTURE, px_coord, 0);
		int tag_byte = int(floor(raw.a * 255.0 + 0.5));
		if (decode_xray_alpha_tag && tag_byte >= 3 && tag_byte <= 6) {
			COLOR = vec4(raw.rgb, 1.0) * v_modulate;
		} else if (tag_byte >= 8) {
			vec3 out_rgb = raw.rgb;
			if (outline_mode > 0) {
				int tl = (px_coord.x > 0) ? int(round(texelFetch(TEXTURE, px_coord + ivec2(-1, 0), 0).a * 255.0)) : 0;
				int tr = (px_coord.x + 1 < tex_sz.x) ? int(round(texelFetch(TEXTURE, px_coord + ivec2(1, 0), 0).a * 255.0)) : 0;
				int tu = (px_coord.y > 0) ? int(round(texelFetch(TEXTURE, px_coord + ivec2(0, -1), 0).a * 255.0)) : 0;
				int td = (px_coord.y + 1 < tex_sz.y) ? int(round(texelFetch(TEXTURE, px_coord + ivec2(0, 1), 0).a * 255.0)) : 0;
				bool inner_hit =
					(tl >= 8 && tl != tag_byte) ||
					(tr >= 8 && tr != tag_byte) ||
					(tu >= 8 && tu != tag_byte) ||
					(td >= 8 && td != tag_byte);
				if (inner_hit) {
					out_rgb = mix(out_rgb, outline_color.rgb, clamp(inner_outline_alpha, 0.0, 1.0));
				}
			}
			COLOR = vec4(out_rgb, 1.0) * v_modulate;
		} else if (outline_mode > 0 && tag_byte <= 2) {
			bool hit =
				(px_coord.x > 0 && int(round(texelFetch(TEXTURE, px_coord + ivec2(-1, 0), 0).a * 255.0)) >= 8) ||
				(px_coord.x + 1 < tex_sz.x && int(round(texelFetch(TEXTURE, px_coord + ivec2(1, 0), 0).a * 255.0)) >= 8) ||
				(px_coord.y > 0 && int(round(texelFetch(TEXTURE, px_coord + ivec2(0, -1), 0).a * 255.0)) >= 8) ||
				(px_coord.y + 1 < tex_sz.y && int(round(texelFetch(TEXTURE, px_coord + ivec2(0, 1), 0).a * 255.0)) >= 8);
			if (!hit && outline_mode >= 2) {
				hit =
					(px_coord.x > 0 && px_coord.y > 0 && int(round(texelFetch(TEXTURE, px_coord + ivec2(-1, -1), 0).a * 255.0)) >= 8) ||
					(px_coord.x + 1 < tex_sz.x && px_coord.y > 0 && int(round(texelFetch(TEXTURE, px_coord + ivec2(1, -1), 0).a * 255.0)) >= 8) ||
					(px_coord.x > 0 && px_coord.y + 1 < tex_sz.y && int(round(texelFetch(TEXTURE, px_coord + ivec2(-1, 1), 0).a * 255.0)) >= 8) ||
					(px_coord.x + 1 < tex_sz.x && px_coord.y + 1 < tex_sz.y && int(round(texelFetch(TEXTURE, px_coord + ivec2(1, 1), 0).a * 255.0)) >= 8);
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
		vec4 base_col;
		ivec2 tex_sz_e = ivec2(1);
		ivec2 px_e = ivec2(0);
		bool xray_decoded = false;
		if (decode_xray_alpha_tag) {
			tex_sz_e = textureSize(TEXTURE, 0);
			px_e = clamp(ivec2(floor(UV * vec2(tex_sz_e))), ivec2(0), max(ivec2(0), tex_sz_e - ivec2(1)));
			base_col = texelFetch(TEXTURE, px_e, 0);
			int tag_byte_e = int(floor(base_col.a * 255.0 + 0.5));
			if (tag_byte_e >= 3 && tag_byte_e <= 6) {
				COLOR = vec4(base_col.rgb, 1.0) * v_modulate;
				xray_decoded = true;
			}
		} else {
			base_col = texture(TEXTURE, UV);
		}

		// Transparent pixels: optional crisp 4n/8n silhouette outline pass
		if (!xray_decoded && base_col.a < 0.5) {
			if (outline_mode > 0 && base_col.a <= 0.01) {
				vec2 px = TEXTURE_PIXEL_SIZE;
				vec2 u_l = UV + vec2(-px.x, 0.0);
				vec2 u_r = UV + vec2(px.x, 0.0);
				vec2 u_u = UV + vec2(0.0, -px.y);
				vec2 u_d = UV + vec2(0.0, px.y);
				bool hit = false;
				if (decode_xray_alpha_tag) {
					ivec2 max_e = max(ivec2(0), tex_sz_e - ivec2(1));
					if (uv_in_bounds(u_l)) {
						float na = texelFetch(TEXTURE, clamp(px_e + ivec2(-1, 0), ivec2(0), max_e), 0).a;
						int nt = int(floor(na * 255.0 + 0.5));
						hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
					}
					if (!hit && uv_in_bounds(u_r)) {
						float na = texelFetch(TEXTURE, clamp(px_e + ivec2(1, 0), ivec2(0), max_e), 0).a;
						int nt = int(floor(na * 255.0 + 0.5));
						hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
					}
					if (!hit && uv_in_bounds(u_u)) {
						float na = texelFetch(TEXTURE, clamp(px_e + ivec2(0, -1), ivec2(0), max_e), 0).a;
						int nt = int(floor(na * 255.0 + 0.5));
						hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
					}
					if (!hit && uv_in_bounds(u_d)) {
						float na = texelFetch(TEXTURE, clamp(px_e + ivec2(0, 1), ivec2(0), max_e), 0).a;
						int nt = int(floor(na * 255.0 + 0.5));
						hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
					}
					if (!hit && outline_mode >= 2) {
						if (uv_in_bounds(UV + vec2(-px.x, -px.y))) {
							float na = texelFetch(TEXTURE, clamp(px_e + ivec2(-1, -1), ivec2(0), max_e), 0).a;
							int nt = int(floor(na * 255.0 + 0.5));
							hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
						}
						if (!hit && uv_in_bounds(UV + vec2(px.x, -px.y))) {
							float na = texelFetch(TEXTURE, clamp(px_e + ivec2(1, -1), ivec2(0), max_e), 0).a;
							int nt = int(floor(na * 255.0 + 0.5));
							hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
						}
						if (!hit && uv_in_bounds(UV + vec2(-px.x, px.y))) {
							float na = texelFetch(TEXTURE, clamp(px_e + ivec2(-1, 1), ivec2(0), max_e), 0).a;
							int nt = int(floor(na * 255.0 + 0.5));
							hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
						}
						if (!hit && uv_in_bounds(UV + vec2(px.x, px.y))) {
							float na = texelFetch(TEXTURE, clamp(px_e + ivec2(1, 1), ivec2(0), max_e), 0).a;
							int nt = int(floor(na * 255.0 + 0.5));
							hit = hit || (na >= 0.5 && (nt < 3 || nt > 6));
						}
					}
				} else {
					hit =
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
				}
				if (hit) {
					COLOR = outline_color * v_modulate;
				} else {
					COLOR = vec4(0.0);
				}
			} else {
				COLOR = vec4(0.0);
			}
		} else if (!xray_decoded) {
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

			bool has_sun = (use_normal_sun && norm_s.a > 0.01);
			float ndotl_eff = 0.5;

			// 2. Dynamic Normal-Map Sun Shading (protected by 1.0 - em_alpha)
			if (has_sun) {
				vec3 n = norm_s.rgb * 2.0 - 1.0;
				if (flip_normal_y) {
					n.y = -n.y;
				}
				float n_len = length(n);
				vec3 n_unit = (n_len > 1e-4) ? (n / n_len) : vec3(0.0, 0.0, 1.0);
				float l_len = length(sun_dir);
				vec3 l_unit = (l_len > 1e-4) ? (sun_dir / l_len) : vec3(0.4056, 0.4056, 0.8192);
				float ndotl = max(0.0, dot(n_unit, l_unit));
				if (hue_shift_strength > 0.001 || shading_bands > 1) {
					if (shading_bands > 1) {
						float dither_px = bayer4x4(ivec2(floor(UV / max(TEXTURE_PIXEL_SIZE, vec2(1e-6)))));
						ndotl = quantize_light_scalar(ndotl, shading_bands, dither_px);
					}
				}
				ndotl_eff = ndotl;
				float rim = max(0.0, 1.0 - abs(n_unit.z)) * 0.08;
				float sun_mul = 0.68 + 0.56 * ndotl + rim;
				float final_mul = sun_mul * (1.0 - em_alpha) + em_alpha;
				rgb *= final_mul;
			}

			// 2b. Opt-in Linear Oklab ΔL=0 Hue-Shift (strictly gated & returned to sRGB before Palette Lock)
			if (hue_shift_strength > 0.001 || shading_bands > 1) {
				float eff_str = clamp(hue_shift_strength, 0.0, 1.0) * (1.0 - em_alpha);
				if (eff_str > 0.001 && has_sun) {
					vec3 ok = rgb_to_oklab(clamp(rgb, 0.0, 1.0));
					float L = clamp(ok.x, 0.0, 1.0);
					float env = 4.0 * L * (1.0 - L);
					float le = clamp(ndotl_eff, 0.0, 1.0);
					float sh_w = pow(max(0.0, 1.0 - le), 1.4);
					float hi_w = smoothstep(0.55, 1.0, le);
					ok.y += (eff_str * env) * (0.012 * hi_w - 0.008 * sh_w);
					ok.z += (eff_str * env) * (0.032 * hi_w - 0.036 * sh_w);
					ok.yz *= (1.0 + 0.12 * eff_str * (4.0 * le * (1.0 - le)));
					rgb = oklab_to_srgb(ok);
				}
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

			if (hit_flash_amount > 0.0001) {
				rgb = mix(rgb, hit_flash_rgb, clamp(hit_flash_amount, 0.0, 1.0));
			}

			if (occlusion_dither_enabled && v_modulate.a < 0.999) {
				if (v_modulate.a <= 0.01 || bayer4x4(ivec2(floor(FRAGCOORD.xy))) >= clamp(v_modulate.a, 0.0, 1.0)) {
					discard;
				}
				COLOR = vec4(rgb * v_modulate.rgb, 1.0);
			} else {
				COLOR = vec4(rgb, base_col.a) * v_modulate;
			}
		}
	}
}
