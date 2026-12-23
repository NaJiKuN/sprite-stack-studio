shader_type spatial;
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled;

// VoxelStack Studio v1.0 — Godot 4.3+ Path B 9/9 Strategic Zoom Instanced Icon Shader
// Renders all 150-400+ zoomed-out units in ONE SINGLE MultiMesh Draw Call (20 floats/instance):
// - COLOR           = (team_r, team_g, team_b, melt_alpha)
// - INSTANCE_CUSTOM = (icon_class [0=armor, 1=aircraft, 2=building], rel_heading_rad, selected_flag, unused)

uniform vec3 select_border_color = vec3(0.20, 0.96, 0.46);
uniform vec3 dark_border_color = vec3(0.05, 0.07, 0.10);

varying vec2 v_local;
varying vec4 v_color;
varying vec4 v_meta;

void vertex() {
	v_local = UV * 2.0 - 1.0; // [-1, +1] quad space (UV.y=0 top -> -1, UV.y=1 bottom -> +1)
	v_local.y = -v_local.y;   // +Y up in screen space
	v_color = COLOR;
	v_meta = INSTANCE_CUSTOM;
}

float sd_box(vec2 p, vec2 b) {
	vec2 d = abs(p) - b;
	return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float sd_diamond(vec2 p, float r) {
	return (abs(p.x) + abs(p.y)) - r;
}

float sd_hex(vec2 p, float r) {
	vec2 q = abs(p);
	return max(q.x * 0.8660254 + q.y * 0.5, q.y) - r;
}

void fragment() {
	float alpha_mul = v_color.a;
	if (alpha_mul <= 0.01) {
		discard;
	}

	int icon_cls = int(round(v_meta.x));
	float heading = v_meta.y;
	bool is_sel = v_meta.z > 0.5;
	vec2 p = v_local;

	// Outer tactical badge SDF by unit class
	float d_outer = 1.0;
	float d_glyph = 1.0;

	if (icon_cls == 1) {
		// Aircraft / Gunship: crisp tactical chevron diamond + rotor bar
		d_outer = sd_diamond(p, 0.72);
		float d_wing = sd_box(p - vec2(0.0, 0.04), vec2(0.38, 0.08));
		float d_fuse = sd_box(p, vec2(0.10, 0.34));
		d_glyph = min(d_wing, d_fuse);
	} else if (icon_cls == 2) {
		// Building / Power Factory: bold industrial hexagon + power core square
		d_outer = sd_hex(p, 0.78);
		float d_core = sd_box(p, vec2(0.28, 0.28));
		float d_inner = -sd_box(p, vec2(0.14, 0.14));
		d_glyph = max(d_core, d_inner);
	} else {
		// Armor / Tank: NATO-style heavy armored plate + oval turret tread glyph
		d_outer = sd_box(p, vec2(0.68, 0.56)) - 0.08;
		float d_oval = length(vec2(p.x * 0.78, p.y * 1.15)) - 0.30;
		float d_inner = -(length(vec2(p.x * 0.78, p.y * 1.15)) - 0.17);
		d_glyph = max(d_oval, d_inner);
	}

	// Directional heading pointer tick rotated around badge for mobile units (armor / aircraft)
	float d_arrow = 1.0;
	if (icon_cls != 2) {
		float ch = cos(-heading);
		float sh = sin(-heading);
		vec2 rp = vec2(ch * p.x - sh * p.y, sh * p.x + ch * p.y);
		vec2 ap = rp - vec2(0.0, 0.80);
		d_arrow = max(abs(ap.x) * 1.35 + ap.y, -ap.y - 0.16) - 0.12;
	}

	float d_shape = min(d_outer, d_arrow);
	float border_w = is_sel ? 0.14 : 0.11;
	if (d_shape > border_w) {
		discard;
	}

	vec3 team_rgb = v_color.rgb;
	vec3 border_col = is_sel ? select_border_color : dark_border_color;
	vec3 fill_col = mix(team_rgb * 0.82, team_rgb * 1.12, clamp(p.y * 0.5 + 0.5, 0.0, 1.0));
	vec3 final_col = border_col;

	if (d_shape <= 0.0) {
		final_col = (d_arrow <= 0.0) ? vec3(0.96, 0.98, 1.0) : fill_col;
		if (d_outer <= 0.0 && d_glyph <= 0.0) {
			final_col = vec3(0.95, 0.97, 1.0);
		}
	}

	ALBEDO = clamp(final_col, 0.0, 1.0);
	ALPHA = alpha_mul;
}
