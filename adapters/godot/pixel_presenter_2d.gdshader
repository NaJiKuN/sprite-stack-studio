shader_type canvas_item;

// Clean-Room MIT Implementation — VoxelStack Studio Multi-Mode PixelPresenter2D
// Algorithmic inspiration: sp00nznet/tiberiansun-recomp (MIT) presenter pipeline
// (nearest / sharp_bilinear / integer / crt_subtle with zero barrel curvature).
// Zero external asset references, zero derivative intrinsics, zero GPL code.

uniform int presenter_mode = 0; // 0=nearest, 1=sharp_bilinear, 2=integer, 3=crt_subtle
uniform vec2 src_size_px = vec2(0.0, 0.0);
uniform vec2 dst_size_px = vec2(0.0, 0.0);
uniform vec4 letterbox_color : source_color = vec4(0.03, 0.04, 0.055, 1.0);
uniform float crt_scanline_strength : hint_range(0.0, 0.5) = 0.22;
uniform float crt_mask_strength : hint_range(0.0, 0.08) = 0.07;
uniform float crt_vignette_strength : hint_range(0.0, 0.14) = 0.12;

void fragment() {
	if (presenter_mode == 0) {
		COLOR = texture(TEXTURE, UV);
	} else {
		ivec2 tex_sz = max(textureSize(TEXTURE, 0), ivec2(1, 1));
		vec2 eff_src = (src_size_px.x > 0.0 && src_size_px.y > 0.0) ? src_size_px : vec2(tex_sz);
		vec2 eff_dst = (dst_size_px.x > 0.0 && dst_size_px.y > 0.0) ? dst_size_px : eff_src;

		vec2 scale_xy = eff_dst / max(eff_src, vec2(1.0));
		float fit_s = min(scale_xy.x, scale_xy.y);
		float s = fit_s;
		if (presenter_mode == 2) {
			float s_int = floor(fit_s);
			s = (s_int >= 1.0) ? s_int : fit_s;
		}
		vec2 rect_sz = max(vec2(1.0), floor(eff_src * s + vec2(0.5)));
		vec2 rect_pos = floor((eff_dst - rect_sz) * 0.5);

		vec2 dst_px = UV * eff_dst;
		vec2 uv_top = (dst_px - rect_pos) / rect_sz;
		if (uv_top.x < 0.0 || uv_top.x > 1.0 || uv_top.y < 0.0 || uv_top.y > 1.0) {
			COLOR = letterbox_color;
		} else {
			vec2 texel = uv_top * eff_src;
			vec2 p = texel - vec2(0.5);
			vec2 p0 = floor(p);
			vec2 f = p - p0;
			vec2 fw = clamp(eff_src / max(rect_sz, vec2(1.0)), vec2(1e-5), vec2(1.0));
			vec2 w = clamp((f - vec2(0.5)) / fw + vec2(0.5), vec2(0.0), vec2(1.0));
			ivec2 max_i = tex_sz - ivec2(1);
			ivec2 i0 = clamp(ivec2(p0), ivec2(0), max_i);
			ivec2 i1 = clamp(ivec2(p0) + ivec2(1), ivec2(0), max_i);

			vec4 c00 = texelFetch(TEXTURE, ivec2(i0.x, i0.y), 0);
			vec4 c10 = texelFetch(TEXTURE, ivec2(i1.x, i0.y), 0);
			vec4 c01 = texelFetch(TEXTURE, ivec2(i0.x, i1.y), 0);
			vec4 c11 = texelFetch(TEXTURE, ivec2(i1.x, i1.y), 0);
			vec4 col = mix(mix(c00, c10, w.x), mix(c01, c11, w.x), w.y);

			if (presenter_mode == 3) {
				float scale_y = rect_sz.y / max(eff_src.y, 1.0);
				float scan_fade = smoothstep(1.0, 2.0, scale_y);
				float scan_wave = 0.5 - 0.5 * cos(texel.y * 6.28318530718);
				float scan_mul = 1.0 - clamp(crt_scanline_strength, 0.0, 0.5) * scan_fade * scan_wave;

				float ms = clamp(crt_mask_strength, 0.0, 0.08);
				float px_col = mod(floor(dst_px.x), 3.0);
				vec3 mask = vec3(1.0 - ms, 1.0 - ms, 1.0 + ms * 0.5);
				if (px_col < 0.5) {
					mask = vec3(1.0 + ms * 0.5, 1.0 - ms, 1.0 - ms);
				} else if (px_col < 1.5) {
					mask = vec3(1.0 - ms, 1.0 + ms * 0.5, 1.0 - ms);
				}

				vec2 v_off = (uv_top - vec2(0.5)) * 2.0;
				float vig = 1.0 - clamp(crt_vignette_strength, 0.0, 0.14) * clamp(dot(v_off, v_off) * 0.5, 0.0, 1.0);
				col.rgb = clamp(col.rgb * scan_mul * mask * vig, 0.0, 1.0);
			}
			COLOR = col;
		}
	}
}
