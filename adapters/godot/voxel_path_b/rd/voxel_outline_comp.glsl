#version 450

// VoxelStack Studio v1.4 -- Godot 4.3+ CompositorEffect Compute Shader:
// 1-DC Depth-Directed EntityID Outline (10-bit fp16-safe Slot 1..1023 + 1-bit Select bit 7 of R = 128)
// Runs on the Low-Res 1:1 Art-Pixel SubViewport color buffer in-place:
// - Full crisp outline at Z=0 ground contact (c_slot == 0 vs n_slot > 0)
// - 0 seam lines between articulated parts of the same unit (n_slot == c_slot)
// - 0 false interior lines on stepped roofs / buildings
// - Crisp 1px separator even inside multi-selected squads (distinct 10-bit slots!)
// - Depth-directed boundary: ALWAYS painted on the FARTHER unit (never eats front unit or selected halo!)

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba16f) uniform image2D u_color_img;
layout(set = 0, binding = 1) uniform sampler2D u_entity_id_tex;
layout(set = 0, binding = 2) uniform sampler2D u_depth_tex;

layout(push_constant, std430) uniform OutlineParams {
	ivec4 size_mode;     // xy = width, height, z = outline_mode (0=off, 1=4n, 2=8n), w = is_reversed_z (1=revZ)
	vec4 outline_color;  // rgb = outline color, a = strength
	vec4 select_color;   // rgb = selected highlight color (bit 7 of R = 128), a = unused
} pc;

ivec2 read_id_rg(ivec2 p, ivec2 sz) {
	ivec2 cp = clamp(p, ivec2(0), sz - ivec2(1));
	vec2 uv = (vec2(cp) + 0.5) / vec2(sz);
	vec2 rg = textureLod(u_entity_id_tex, uv, 0.0).rg;
	return ivec2(int(round(rg.r * 255.0)), int(round(rg.g * 255.0)));
}

int unpack_slot(ivec2 rg) {
	return (rg.x & 127) | ((rg.y & 7) << 7);
}

bool unpack_sel(ivec2 rg) {
	return (rg.x & 128) != 0;
}

float read_depth(ivec2 p, ivec2 sz) {
	ivec2 cp = clamp(p, ivec2(0), sz - ivec2(1));
	vec2 uv = (vec2(cp) + 0.5) / vec2(sz);
	return textureLod(u_depth_tex, uv, 0.0).r;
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

	ivec2 crg = read_id_rg(px, sz);
	int c_slot = unpack_slot(crg);
	bool c_sel = unpack_sel(crg);
	const ivec2 offs4[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
	const ivec2 offs_diag[4] = ivec2[4](ivec2(-1, -1), ivec2(1, -1), ivec2(-1, 1), ivec2(1, 1));

	if (c_slot > 0) {
		// Distinct-unit silhouette separation (never fires on same-unit parts where n_slot == c_slot!)
		float c_depth = read_depth(px, sz);
		bool rev_z = (pc.size_mode.w != 0);
		bool unit_boundary = false;
		bool touches_sel = c_sel;
		for (int i = 0; i < 4; i++) {
			ivec2 np = px + offs4[i];
			ivec2 nrg = read_id_rg(np, sz);
			int n_slot = unpack_slot(nrg);
			if (n_slot <= 0 || n_slot == c_slot) {
				continue;
			}
			bool n_sel = unpack_sel(nrg);
			if (n_sel && !c_sel) {
				unit_boundary = true;
				touches_sel = true;
			} else if (c_sel && !n_sel) {
				continue;
			} else {
				float n_depth = read_depth(np, sz);
				bool n_closer = rev_z ? (n_depth > c_depth + 1e-6) : (n_depth < c_depth - 1e-6);
				bool same_depth = abs(n_depth - c_depth) <= 1e-6;
				if (n_closer || (same_depth && n_slot > c_slot)) {
					unit_boundary = true;
					if (c_sel || n_sel) {
						touches_sel = true;
					}
				}
			}
		}
		if (unit_boundary) {
			vec4 cur = imageLoad(u_color_img, px);
			vec3 edge_col = touches_sel ? pc.select_color.rgb : pc.outline_color.rgb;
			float alpha = touches_sel ? 0.90 : (pc.outline_color.a * 0.78);
			imageStore(u_color_img, px, vec4(mix(cur.rgb, edge_col, alpha), cur.a));
		}
		return;
	}

	// Background / terrain pixel (c_slot == 0): check 4 or 8 neighbors for an adjacent entity
	bool any_nbr = false;
	bool touches_selected = false;
	for (int i = 0; i < 4; i++) {
		ivec2 nrg = read_id_rg(px + offs4[i], sz);
		if (unpack_slot(nrg) > 0) {
			any_nbr = true;
			if (unpack_sel(nrg)) touches_selected = true;
		}
	}
	if (mode >= 2 && !any_nbr) {
		for (int i = 0; i < 4; i++) {
			ivec2 nrg = read_id_rg(px + offs_diag[i], sz);
			if (unpack_slot(nrg) > 0) {
				any_nbr = true;
				if (unpack_sel(nrg)) touches_selected = true;
			}
		}
	}

	if (any_nbr) {
		vec4 cur = imageLoad(u_color_img, px);
		vec3 edge_col = touches_selected ? pc.select_color.rgb : pc.outline_color.rgb;
		float alpha = touches_selected ? 0.95 : pc.outline_color.a;
		imageStore(u_color_img, px, vec4(mix(cur.rgb, edge_col, alpha), cur.a));
	}
}
