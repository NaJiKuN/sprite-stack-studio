#version 450

// VoxelStack Studio v1.5.0-s3 -- Godot 4.3+ POST_OPAQUE CompositorEffect Compute Shader:
// Single-Pass: #4B Valley Mist + OS-HAO (r=3) + OSCS + OPED + 1-DC Depth-Directed Outlines + HDR Bloom Tag
// - 5 bindings: color image (0), entity_id (1), depth (2), entity_fx (3), linear FOW (4)
// - 112 B std430 Push Constants (<= 128 B Vulkan Core)

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba16f) uniform image2D u_color_img;
layout(set = 0, binding = 1) uniform sampler2D u_entity_id_tex;
layout(set = 0, binding = 2) uniform sampler2D u_depth_tex;
layout(set = 0, binding = 3) uniform sampler2D u_entity_fx_tex;
layout(set = 0, binding = 4) uniform sampler2D u_fow_tex;

layout(push_constant, std430) uniform OutlineParams {
	ivec4 size_mode;      // x=w, y=h, z=outline_mode(0..2), w=flags(bit0=revZ, bit1=fow_en, bit2=tag_hdr)
	vec4 outline_color;   // rgb=outline, a=strength
	vec4 select_color;    // rgb=select, a=strength
	vec4 cam_pos_orthow;  // xyz=cam_center_vs, w=ortho_w
	vec4 cam_ang_depth;   // x=ortho_h, y=cam_yaw_rad, z=elev_rad, w=depth_span
	uvec4 depth_fow_sun;  // x=floatBits(depth_max), y=floatBits(fow_half_w), z=floatBits(fow_half_d), w=snorm16(sun_xy)
	uvec4 fx_packed;      // x=oshao|oscs(u16), y=oped|mist(u16), z=base_z(s16)|falloff_h(u16), w=mist_rgb8|sun_z_neg
} pc;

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

ivec3 read_id_rgb(ivec2 p, ivec2 sz) {
	ivec2 cp = clamp(p, ivec2(0), sz - ivec2(1));
	vec2 uv = (vec2(cp) + 0.5) / vec2(sz);
	vec3 rgb = textureLod(u_entity_id_tex, uv, 0.0).rgb;
	return ivec3(int(round(rgb.r * 255.0)), int(round(rgb.g * 255.0)), int(round(rgb.b * 255.0)));
}

int unpack_slot(ivec3 rgb) {
	return (rgb.r & 127) | ((rgb.g & 7) << 7);
}

bool unpack_sel(ivec3 rgb) {
	return (rgb.r & 128) != 0;
}

float unpack_eid_u_depth(ivec3 rgb) {
	int d13 = ((rgb.g >> 3) << 8) | rgb.b;
	return (d13 > 0) ? (float(d13 - 1) / 8190.0) : 1.0;
}

float read_depth(ivec2 p, ivec2 sz) {
	ivec2 cp = clamp(p, ivec2(0), sz - ivec2(1));
	vec2 uv = (vec2(cp) + 0.5) / vec2(sz);
	return textureLod(u_depth_tex, uv, 0.0).r;
}

bool is_stealth_slot(int slot, int fx_w) {
	if (slot <= 0 || slot >= 1022 || fx_w <= 1) {
		return false;
	}
	return texelFetch(u_entity_fx_tex, ivec2(min(slot, fx_w - 1), 0), 0).g > 0.05;
}

float eval_oshao_axis(
	ivec2 px,
	ivec2 delta,
	ivec2 sz,
	int c_slot,
	int fx_w,
	float main_u_c,
	float depth_span,
	float t_scale
) {
	ivec2 pp = px + delta;
	ivec2 pm = px - delta;
	float d_p = read_depth(pp, sz);
	float d_m = read_depth(pm, sz);
	bool rev_z = (pc.size_mode.w & 1) != 0;
	float u_p = rev_z ? (1.0 - d_p) : d_p;
	float u_m = rev_z ? (1.0 - d_m) : d_m;
	if (u_p >= 0.9995 || u_m >= 0.9995) {
		return 0.0;
	}
	ivec3 rgb_p = read_id_rgb(pp, sz);
	ivec3 rgb_m = read_id_rgb(pm, sz);
	float eid_u_p = unpack_eid_u_depth(rgb_p);
	float eid_u_m = unpack_eid_u_depth(rgb_m);
	// Both endpoints must pass the 0.00020 13-bit grass/smoke guard
	if (u_p < eid_u_p - 0.00020 || u_m < eid_u_m - 0.00020) {
		return 0.0;
	}
	int slot_p = unpack_slot(rgb_p);
	int slot_m = unpack_slot(rgb_m);
	if (is_stealth_slot(slot_p, fx_w) || is_stealth_slot(slot_m, fx_w)) {
		return 0.0;
	}
	float dd_p = (main_u_c - u_p) * depth_span;
	float dd_m = (main_u_c - u_m) * depth_span;
	float sum_dd = dd_p + dd_m;
	if (sum_dd <= 0.45 * t_scale) {
		return 0.0;
	}
	float r_max = ((slot_p != c_slot || slot_m != c_slot) ? 6.0 : 9.0) * t_scale;
	if (max(dd_p, dd_m) > r_max) {
		return 0.0;
	}
	return clamp((sum_dd - 0.45 * t_scale) / (1.8 * t_scale), 0.0, 1.0);
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = pc.size_mode.xy;
	if (px.x >= sz.x || px.y >= sz.y) {
		return;
	}

	int mode = pc.size_mode.z;
	bool rev_z = (pc.size_mode.w & 1) != 0;
	bool fow_en = (pc.size_mode.w & 2) != 0;
	bool tag_hdr = (pc.size_mode.w & 4) != 0;

	float oshao_eff = float(pc.fx_packed.x & 0xFFFFu) * (2.0 / 65535.0);
	float oscs_strength = float((pc.fx_packed.x >> 16) & 0xFFFFu) * (2.0 / 65535.0);
	float crease_strength = float(pc.fx_packed.y & 0xFFFFu) * (2.0 / 65535.0);
	float mist_density = float((pc.fx_packed.y >> 16) & 0xFFFFu) * (2.0 / 65535.0);

	if (mode <= 0 && mist_density <= 0.001 && crease_strength <= 0.001 && oscs_strength <= 0.001 && oshao_eff <= 0.001 && !tag_hdr) {
		return;
	}

	// 1. Load center color, EntityID, and depth
	vec4 cur = imageLoad(u_color_img, px);
	bool dirty = false;
	ivec3 crgb = read_id_rgb(px, sz);
	float c_depth = read_depth(px, sz);
	float main_u_depth = rev_z ? (1.0 - c_depth) : c_depth;
	float eid_u_depth = unpack_eid_u_depth(crgb);
	int c_slot = unpack_slot(crgb);
	bool c_sel = unpack_sel(crgb);
	int fx_w = textureSize(u_entity_fx_tex, 0).x;

	float ortho_w = pc.cam_pos_orthow.w;
	float ortho_h = pc.cam_ang_depth.x;
	float cam_yaw_rad = pc.cam_ang_depth.y;
	float elev_rad = pc.cam_ang_depth.z;
	float depth_span = max(1e-4, pc.cam_ang_depth.w);
	float depth_max = uintBitsToFloat(pc.depth_fow_sun.x);
	float texel_world = ortho_h / max(1.0, float(sz.y));
	float t_scale = max(1.0, texel_world);
	float sin_e = max(0.15, sin(elev_rad));
	float cos_e = cos(elev_rad);

	// 2. UNCONDITIONALLY (OUTSIDE particle depth guard!): #4B Valley Mist
	if (mist_density > 0.001 && main_u_depth < 0.9995) {
		float d_cam = depth_max - main_u_depth * depth_span;
		vec2 uv_c = (vec2(px) + 0.5) / vec2(sz);
		float sx = (uv_c.x - 0.5) * ortho_w;
		float sy = (0.5 - uv_c.y) * ortho_h;
		float cy = cos(cam_yaw_rad);
		float sy_cam = sin(cam_yaw_rad);
		vec3 cam_right_vs = vec3(cy, -sy_cam, 0.0);
		vec3 cam_up_vs = normalize(vec3(-sy_cam * sin_e, -cy * sin_e, cos_e));
		vec3 cam_to_cam_vs = normalize(vec3(sy_cam * cos_e, cy * cos_e, sin_e));
		vec3 p_world = pc.cam_pos_orthow.xyz + sx * cam_right_vs + sy * cam_up_vs + d_cam * cam_to_cam_vs;

		float mist_base_z = float(bitfieldExtract(int(pc.fx_packed.z), 0, 16)) / 16.0;
		float mist_falloff_h = max(1.0, float((pc.fx_packed.z >> 16) & 0xFFFFu) / 16.0);
		vec3 mist_color = vec3(
			float(pc.fx_packed.w & 255u),
			float((pc.fx_packed.w >> 8) & 255u),
			float((pc.fx_packed.w >> 16) & 255u)
		) / 255.0;

		float h_above = max(0.0, p_world.z - mist_base_z);
		float m_raw = clamp(mist_density * exp(-h_above / mist_falloff_h), 0.0, 0.85);
		if (fow_en) {
			vec2 fow_half_wh = max(vec2(1.0), vec2(uintBitsToFloat(pc.depth_fow_sun.y), uintBitsToFloat(pc.depth_fow_sun.z)));
			vec2 f_uv = clamp((p_world.xy + fow_half_wh) / (2.0 * fow_half_wh), vec2(0.0), vec2(1.0));
			vec2 fow_rg = textureLod(u_fow_tex, f_uv, 0.0).rg;
			m_raw *= fow_rg.r * mix(0.42, 1.0, fow_rg.g);
		}
		float dither_w = bayer4x4(ivec2(floor(p_world.xy)));
		float m_w = clamp(floor(m_raw * 12.0 + dither_w) / 12.0, 0.0, 0.85);
		if (m_w > 0.001) {
			// HDR-preserving blend: preserve > 1.0 emissive excess so bloom & highlights survive mist
			vec3 cur_ldr = min(cur.rgb, vec3(1.0));
			vec3 cur_hdr = max(vec3(0.0), cur.rgb - vec3(1.0));
			cur.rgb = mix(cur_ldr, mist_color, m_w) + cur_hdr;
			dirty = true;
		}
	}

	// 3. Depth-guarded opaque/entity region (skips closer foreground blueprints/particles)
	if (main_u_depth >= eid_u_depth - 0.0005) {
		const ivec2 offs4[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
		ivec3 nrgb4[4];
		int nslot4[4];
		bool nsel4[4];
		bool nstealth4[4];
		for (int i = 0; i < 4; i++) {
			nrgb4[i] = read_id_rgb(px + offs4[i], sz);
			nslot4[i] = unpack_slot(nrgb4[i]);
			nsel4[i] = unpack_sel(nrgb4[i]);
			nstealth4[i] = is_stealth_slot(nslot4[i], fx_w);
		}

		bool c_stealth = is_stealth_slot(c_slot, fx_w);
		bool apply_outline = false;
		bool outline_is_sel = false;
		vec3 out_col = pc.outline_color.rgb;
		float out_alpha = pc.outline_color.a;

		if (mode > 0) {
			if (c_slot > 0) {
				if (c_stealth) {
					if (c_sel) {
						for (int i = 0; i < 4; i++) {
							if (nslot4[i] != c_slot) {
								apply_outline = true;
								outline_is_sel = true;
								out_col = pc.select_color.rgb;
								out_alpha = 0.55;
								break;
							}
						}
					}
				} else {
					bool unit_boundary = false;
					bool touches_sel = c_sel;
					bool only_stealth_sel = true;
					for (int i = 0; i < 4; i++) {
						int n_slot = nslot4[i];
						if (n_slot <= 0 || n_slot == c_slot) {
							continue;
						}
						bool n_sel = nsel4[i];
						if (nstealth4[i]) {
							if (n_sel) {
								unit_boundary = true;
								touches_sel = true;
							}
							continue;
						}
						if (n_sel && !c_sel) {
							unit_boundary = true;
							touches_sel = true;
							only_stealth_sel = false;
						} else if (c_sel && !n_sel) {
							continue;
						} else {
							float n_depth = read_depth(px + offs4[i], sz);
							bool n_closer = rev_z ? (n_depth > c_depth + 1e-6) : (n_depth < c_depth - 1e-6);
							bool same_depth = abs(n_depth - c_depth) <= 1e-6;
							if (n_closer || (same_depth && n_slot > c_slot)) {
								unit_boundary = true;
								only_stealth_sel = false;
								if (c_sel || n_sel) {
									touches_sel = true;
								}
							}
						}
					}
					if (unit_boundary) {
						apply_outline = true;
						outline_is_sel = touches_sel;
						out_col = touches_sel ? pc.select_color.rgb : pc.outline_color.rgb;
						out_alpha = touches_sel ? (only_stealth_sel ? 0.55 : 0.90) : (pc.outline_color.a * 0.78);
					}
				}
			} else {
				const ivec2 offs_diag[4] = ivec2[4](ivec2(-1, -1), ivec2(1, -1), ivec2(-1, 1), ivec2(1, 1));
				bool any_solid_nbr = false;
				bool touches_selected = false;
				bool touches_stealth_sel = false;
				for (int i = 0; i < 4; i++) {
					int ns = nslot4[i];
					if (ns > 0) {
						bool n_sel = nsel4[i];
						if (nstealth4[i]) {
							if (n_sel) touches_stealth_sel = true;
						} else {
							any_solid_nbr = true;
							if (n_sel) touches_selected = true;
						}
					}
				}
				if (mode >= 2 && !any_solid_nbr) {
					for (int i = 0; i < 4; i++) {
						ivec3 nrgb = read_id_rgb(px + offs_diag[i], sz);
						int ns = unpack_slot(nrgb);
						if (ns > 0) {
							bool n_sel = unpack_sel(nrgb);
							if (is_stealth_slot(ns, fx_w)) {
								if (n_sel) touches_stealth_sel = true;
							} else {
								any_solid_nbr = true;
								if (n_sel) touches_selected = true;
							}
						}
					}
				}
				if (any_solid_nbr) {
					apply_outline = true;
					outline_is_sel = touches_selected;
					out_col = touches_selected ? pc.select_color.rgb : pc.outline_color.rgb;
					out_alpha = touches_selected ? 0.95 : pc.outline_color.a;
				} else if (touches_stealth_sel) {
					apply_outline = true;
					outline_is_sel = true;
					out_col = pc.select_color.rgb;
					out_alpha = 0.55;
				}
			}
		}

		if (!outline_is_sel) {
			float max_c = max(cur.r, max(cur.g, cur.b));
			// Single-Radius r=3 OS-HAO (skips sky, emissives > 1.01, stealth, and center main_u < eid_u - 0.00020)
			if (oshao_eff > 0.001 && !c_stealth && max_c <= 1.01 && main_u_depth < 0.9995 && main_u_depth >= eid_u_depth - 0.00020) {
				float h_x = eval_oshao_axis(px, ivec2(3, 0), sz, c_slot, fx_w, main_u_depth, depth_span, t_scale);
				float h_y = eval_oshao_axis(px, ivec2(0, 3), sz, c_slot, fx_w, main_u_depth, depth_span, t_scale);
				float h_tot = min(1.0, h_x + h_y);
				if (h_tot > 0.0001) {
					cur.rgb *= 1.0 - oshao_eff * 0.34 * h_tot;
					dirty = true;
				}
			}

			// OSCS + OPED strictly on non-stealth opaque unit pixels (c_slot > 0)
			if (c_slot > 0 && !c_stealth && max_c <= 1.01 && (oscs_strength > 0.001 || crease_strength > 0.001)) {
				float u4[4];
				for (int i = 0; i < 4; i++) {
					float d_n = read_depth(px + offs4[i], sz);
					u4[i] = rev_z ? (1.0 - d_n) : d_n;
				}

				if (oscs_strength > 0.001) {
					vec2 sun_xy = vec2(
						float(bitfieldExtract(int(pc.depth_fow_sun.w), 0, 16)),
						float(bitfieldExtract(int(pc.depth_fow_sun.w), 16, 16))
					) / 32767.0;
					float sun_z = sqrt(max(0.0, 1.0 - dot(sun_xy, sun_xy))) * ((((pc.fx_packed.w >> 24) & 1u) != 0u) ? -1.0 : 1.0);
					vec3 sun_dir_vr = normalize(vec3(sun_xy, sun_z));

					// -L_u (march toward sun_dir_vr in pixel space) & continuous back-face guard
					vec2 s_dir = vec2(sun_dir_vr.x, sun_dir_vr.y * sin_e - sun_dir_vr.z * cos_e);
					float len_2d = length(s_dir);
					float dd_sun = sun_dir_vr.y * cos_e + sun_dir_vr.z * sin_e;
					float proj_k = dd_sun / max(0.15, len_2d);

					float dz_dx = (u4[0] - u4[1]) * depth_span / (2.0 * texel_world);
					float dz_dy_up = (u4[3] - u4[2]) * depth_span / (2.0 * texel_world);
					vec3 n_cam = normalize(vec3(-dz_dx, -dz_dy_up, 1.0));
					vec3 sun_cam = vec3(sun_dir_vr.x, -sun_dir_vr.y * sin_e + sun_dir_vr.z * cos_e, dd_sun);
					float bf_guard = smoothstep(0.05, 0.28, dot(n_cam, sun_cam)) * smoothstep(0.15, 0.40, len_2d);

					if (bf_guard > 0.001) {
						vec2 step_dir = s_dir / max(1e-4, len_2d);
						float occ = 0.0;
						for (int si = 1; si <= 4; si++) {
							float r_px = float(si) * 1.5;
							ivec2 spx = px + ivec2(round(step_dir * r_px));
							ivec3 srgb = read_id_rgb(spx, sz);
							int s_slot = unpack_slot(srgb);
							if (s_slot <= 0 || is_stealth_slot(s_slot, fx_w)) {
								continue;
							}
							float d_s = read_depth(spx, sz);
							float u_s = rev_z ? (1.0 - d_s) : d_s;
							float eid_u_s = unpack_eid_u_depth(srgb);
							if (u_s < eid_u_s - 0.0005 || u_s >= 0.9995) {
								continue;
							}
							float u_ray = main_u_depth - (r_px * texel_world * proj_k) / depth_span;
							float hit_delta = (u_ray - u_s) * depth_span;
							if (hit_delta > 0.35 * t_scale && hit_delta < 5.5 * t_scale) {
								float w_s = smoothstep(5.5 * t_scale, 3.2 * t_scale, hit_delta) * (1.0 - float(si - 1) * 0.16);
								occ = max(occ, w_s);
							}
						}
						if (occ > 0.001) {
							cur.rgb *= 1.0 - clamp(oscs_strength * 0.28 * occ * bf_guard, 0.0, 0.55);
							dirty = true;
						}
					}
				}

				if (crease_strength > 0.001) {
					// OPED: 0.0005 depth guard, same-slot internal creases only (darkens recessed side only -> 0 G8-VK regression)
					float crease_w = 0.0;
					for (int axis = 0; axis < 2; axis++) {
						int i0 = axis * 2;
						int i1 = i0 + 1;
						if (nslot4[i0] == c_slot && nslot4[i1] == c_slot) {
							float eid0 = unpack_eid_u_depth(nrgb4[i0]);
							float eid1 = unpack_eid_u_depth(nrgb4[i1]);
							if (u4[i0] >= eid0 - 0.0005 && u4[i1] >= eid1 - 0.0005) {
								float d0 = (main_u_depth - u4[i0]) * depth_span;
								float d1 = (main_u_depth - u4[i1]) * depth_span;
								float dd_closer = max(d0, d1);
								float dd_other = min(d0, d1);
								if (dd_closer > 1.5 * t_scale && (dd_closer + dd_other) > 0.65 * t_scale) {
									crease_w = max(crease_w, clamp((dd_closer - 1.5 * t_scale) / (2.5 * t_scale), 0.0, 1.0));
								}
							}
						}
					}
					if (crease_w > 0.001) {
						cur.rgb = mix(cur.rgb, pc.outline_color.rgb, clamp(crease_strength * 0.45 * crease_w, 0.0, 0.65));
						dirty = true;
					}
				}
			}
		}

		if (apply_outline) {
			cur.rgb = mix(cur.rgb, out_col, out_alpha);
			dirty = true;
		}
	}

	// 4. STRICTLY AFTER Outlines (and OUTSIDE particle guard!): negative alpha tags opaque HDR for Bilateral Bloom
	if (tag_hdr && max(cur.r, max(cur.g, cur.b)) > 1.02) {
		cur.a = -0.95;
		dirty = true;
	}

	// 5. Single conditional writeback
	if (dirty) {
		imageStore(u_color_img, px, cur);
	}
}
