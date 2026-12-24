#version 450

// VoxelStack Studio v1.4.2 -- Godot 4.3+ POST_OPAQUE CompositorEffect Compute Shader:
// 1-DC Depth-Directed EntityID Outline:
// - 10-bit fp16-safe Slot (1..1021) + 1-bit Select (bit 7 of R = 128)
// - 13-bit Normalized Depth Guard packed in unused EntityID bits (G[3..7] + B[0..7], 0.375-vox step!):
//   skips stamping outlines whenever MainViewport surface (Blueprint / Particle) is strictly closer than EntityID!
// - Bound 1024x2 RGBA8 `u_entity_fx_tex` (8 KB): cloaked units (`fx.g > 0.05`) write solid `slot10` for 100%
//   click-picking over buildings while NEVER bricking black (`0` outline unselected, soft `0.55` green rim selected)!

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba16f) uniform image2D u_color_img;
layout(set = 0, binding = 1) uniform sampler2D u_entity_id_tex;
layout(set = 0, binding = 2) uniform sampler2D u_depth_tex;
layout(set = 0, binding = 3) uniform sampler2D u_entity_fx_tex;

layout(push_constant, std430) uniform OutlineParams {
	ivec4 size_mode;     // xy = width, height, z = outline_mode (0=off, 1=4n, 2=8n), w = is_reversed_z (1=revZ)
	vec4 outline_color;  // rgb = outline color, a = strength
	vec4 select_color;   // rgb = selected highlight color (bit 7 of R = 128), a = unused
} pc;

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

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sz = pc.size_mode.xy;
	if (px.x >= sz.x || px.y >= sz.y) {
		return;
	}
	int mode = pc.size_mode.z;
	if (mode <= 0) {
		return;
	}

	ivec3 crgb = read_id_rgb(px, sz);
	float c_depth = read_depth(px, sz);
	bool rev_z = (pc.size_mode.w != 0);
	float main_u_depth = rev_z ? (1.0 - c_depth) : c_depth;
	float eid_u_depth = unpack_eid_u_depth(crgb);
	// 13-bit Depth Guard: if foreground Blueprint / Particle in MainViewport is strictly closer than EntityID -> 0 outline bleed!
	if (main_u_depth < eid_u_depth - 0.0005) {
		return;
	}

	int fx_w = textureSize(u_entity_fx_tex, 0).x;
	int c_slot = unpack_slot(crgb);
	bool c_sel = unpack_sel(crgb);
	const ivec2 offs4[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
	const ivec2 offs_diag[4] = ivec2[4](ivec2(-1, -1), ivec2(1, -1), ivec2(-1, 1), ivec2(1, 1));

	if (c_slot > 0) {
		bool c_stealth = is_stealth_slot(c_slot, fx_w);
		if (c_stealth) {
			// Friendly cloaked unit: 0 black outline unselected; soft translucent green rim on outer border when selected!
			if (!c_sel) {
				return;
			}
			bool on_edge = false;
			for (int i = 0; i < 4; i++) {
				if (unpack_slot(read_id_rgb(px + offs4[i], sz)) != c_slot) {
					on_edge = true;
					break;
				}
			}
			if (on_edge) {
				vec4 cur = imageLoad(u_color_img, px);
				imageStore(u_color_img, px, vec4(mix(cur.rgb, pc.select_color.rgb, 0.55), cur.a));
			}
			return;
		}

		// Distinct-unit silhouette separation (never fires on same-unit parts where n_slot == c_slot!)
		bool unit_boundary = false;
		bool touches_sel = c_sel;
		bool only_stealth_sel = true;
		for (int i = 0; i < 4; i++) {
			ivec2 np = px + offs4[i];
			ivec3 nrgb = read_id_rgb(np, sz);
			int n_slot = unpack_slot(nrgb);
			if (n_slot <= 0 || n_slot == c_slot) {
				continue;
			}
			bool n_sel = unpack_sel(nrgb);
			bool n_stealth = is_stealth_slot(n_slot, fx_w);
			if (n_stealth) {
				// Unselected cloaked unit NEVER stamps a dark silhouette border onto a factory behind it!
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
				float n_depth = read_depth(np, sz);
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
			vec4 cur = imageLoad(u_color_img, px);
			vec3 edge_col = touches_sel ? pc.select_color.rgb : pc.outline_color.rgb;
			float alpha = touches_sel ? (only_stealth_sel ? 0.55 : 0.90) : (pc.outline_color.a * 0.78);
			imageStore(u_color_img, px, vec4(mix(cur.rgb, edge_col, alpha), cur.a));
		}
		return;
	}

	// Background / terrain pixel (c_slot == 0): check 4 or 8 neighbors for an adjacent non-stealth (or selected stealth) entity
	bool any_solid_nbr = false;
	bool touches_selected = false;
	bool touches_stealth_sel = false;
	for (int i = 0; i < 4; i++) {
		ivec3 nrgb = read_id_rgb(px + offs4[i], sz);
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
		vec4 cur = imageLoad(u_color_img, px);
		vec3 edge_col = touches_selected ? pc.select_color.rgb : pc.outline_color.rgb;
		float alpha = touches_selected ? 0.95 : pc.outline_color.a;
		imageStore(u_color_img, px, vec4(mix(cur.rgb, edge_col, alpha), cur.a));
	} else if (touches_stealth_sel) {
		vec4 cur = imageLoad(u_color_img, px);
		imageStore(u_color_img, px, vec4(mix(cur.rgb, pc.select_color.rgb, 0.55), cur.a));
	}
}
