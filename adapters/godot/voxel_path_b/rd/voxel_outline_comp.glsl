#version 450

// VoxelStack Studio v1.0 -- Godot 4.3+ CompositorEffect Compute Shader: 1-DC EntityID + Depth Outline (Gate V7)
// Runs on the Low-Res 1:1 Art-Pixel SubViewport color buffer in-place:
// - Full crisp outline at Z=0 ground contact (EntityID > 0 vs EntityID == 0)
// - 0 seam lines between articulated parts of the same unit (shared EntityID!)
// - 0 false interior lines on stepped roofs / buildings
// - Bright green tactical highlight for selected unit (EntityID == 255)

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba16f) uniform image2D u_color_img;
layout(set = 0, binding = 1) uniform sampler2D u_entity_id_tex;

layout(push_constant, std430) uniform OutlineParams {
	ivec4 size_mode;     // xy = width, height, z = outline_mode (0=off, 1=4n, 2=8n), w = unused
	vec4 outline_color;  // rgb = outline color, a = strength
	vec4 select_color;   // rgb = selected highlight color (EntityID == 255), a = unused
} pc;

int read_id(ivec2 p, ivec2 sz) {
	ivec2 cp = clamp(p, ivec2(0), sz - ivec2(1));
	vec2 uv = (vec2(cp) + 0.5) / vec2(sz);
	return int(round(textureLod(u_entity_id_tex, uv, 0.0).r * 255.0));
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

	int cid = read_id(px, sz);
	const ivec2 offs4[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
	const ivec2 offs_diag[4] = ivec2[4](ivec2(-1, -1), ivec2(1, -1), ivec2(-1, 1), ivec2(1, 1));

	if (cid > 0) {
		// Distinct-unit silhouette separation (never fires on same-unit parts where nid == cid!)
		bool unit_boundary = false;
		bool touches_sel = (cid == 255);
		for (int i = 0; i < 4; i++) {
			int nid = read_id(px + offs4[i], sz);
			if (nid > 0 && nid != cid && nid > cid) {
				unit_boundary = true;
				if (nid == 255) touches_sel = true;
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

	// Background / terrain pixel (EntityID == 0): check 4 or 8 neighbors for an adjacent entity
	int max_nbr = 0;
	bool touches_selected = false;
	for (int i = 0; i < 4; i++) {
		int nid = read_id(px + offs4[i], sz);
		if (nid > 0) {
			max_nbr = max(max_nbr, nid);
			if (nid == 255) touches_selected = true;
		}
	}
	if (mode >= 2 && max_nbr == 0) {
		for (int i = 0; i < 4; i++) {
			int nid = read_id(px + offs_diag[i], sz);
			if (nid > 0) {
				max_nbr = max(max_nbr, nid);
				if (nid == 255) touches_selected = true;
			}
		}
	}

	if (max_nbr > 0) {
		vec4 cur = imageLoad(u_color_img, px);
		vec3 edge_col = touches_selected ? pc.select_color.rgb : pc.outline_color.rgb;
		float alpha = touches_selected ? 0.95 : pc.outline_color.a;
		imageStore(u_color_img, px, vec4(mix(cur.rgb, edge_col, alpha), cur.a));
	}
}
