shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

// VoxelStack Studio v1.5.0-s3 — LUT-Free Unified 5-Axis VFX Shader (`VoxelVfxDirector`)
// - Single shader source used for BOTH additive (`blend_add`, render_priority = 1) and
//   alpha-blended (`blend_mix`, render_priority = 0) MultiMesh VFX batches (<= 2 DCs, 0 LUT!).
// - Driven strictly by `COLOR` (rgb = base/HDR color, a = alpha for mix / gain for add) and
//   `INSTANCE_CUSTOM` (x = shape 0..4, y = progress u in [0,1], z = thickness, w = freq_hz).
// - Enforces `blend_add` ALPHA = 1.0 and `blend_mix` ALPHA >= 0.55 so `dst.a >= 0.0` even over
//   negative `-0.95` opaque HDR tags!

uniform bool is_additive = true;

varying vec2 v_local;
varying vec4 v_color;
varying vec4 v_custom;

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

void vertex() {
	v_local = UV * 2.0 - 1.0; // [-1, +1]
	v_local.y = -v_local.y;
	v_color = COLOR;
	v_custom = INSTANCE_CUSTOM;

	int shape = int(round(INSTANCE_CUSTOM.x));
	if (shape == 1 || shape == 2) {
		// Shape 1 (oriented beam/arc) & Shape 2 (ground-aligned shockwave ring) use MODEL_MATRIX directly
		vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
	} else {
		// Shapes 0 (flash/orb), 3 (smoke plume), 4 (shield/dome) billboard to camera in world scale
		vec3 origin = MODEL_MATRIX[3].xyz;
		float sx = length(MODEL_MATRIX[0].xyz);
		float sy = length(MODEL_MATRIX[1].xyz);
		vec3 cam_r = INV_VIEW_MATRIX[0].xyz;
		vec3 cam_u = INV_VIEW_MATRIX[1].xyz;
		vec3 cam_b = INV_VIEW_MATRIX[2].xyz;
		vec3 wp = origin + cam_r * (VERTEX.x * sx) + cam_u * (VERTEX.y * sy) + cam_b * 0.45;
		VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
	}
}

void fragment() {
	int shape = int(round(v_custom.x));
	float u = clamp(v_custom.y, 0.0, 1.0);
	float thick = clamp(v_custom.z, 0.04, 0.90);
	float freq = v_custom.w;
	vec2 p = v_local;
	float dither = bayer4x4(ivec2(FRAGCOORD.xy));

	float intensity = 0.0;
	float mix_cov = 1.0;

	if (shape == 0) {
		// Muzzle Flash / Plasma Orb: crisp starburst + bright core, fast decay
		float r = length(p);
		float star = exp(-abs(p.x) * (4.5 / thick)) * exp(-abs(p.y) * 2.2)
			+ exp(-abs(p.y) * (4.5 / thick)) * exp(-abs(p.x) * 2.2);
		float core = smoothstep(0.65, 0.05, r);
		float pulse = (freq > 0.1) ? (0.85 + 0.15 * sin(u * freq * 6.2831853)) : 1.0;
		float decay = pow(max(0.0, 1.0 - u), 1.35);
		intensity = clamp(core * 1.15 + star * 0.85, 0.0, 1.6) * decay * pulse;
		if (intensity < 0.06) {
			discard;
		}
		mix_cov = clamp(intensity, 0.0, 1.0);
	} else if (shape == 1) {
		// Oriented Laser / Rail Beam / Arc Ribbon: ease-out width, optional high-freq arc curl
		float arc_off = (freq > 0.1) ? (0.18 * sin(p.x * max(4.0, freq) + u * 24.0)) : 0.0;
		float dy = abs(p.y - arc_off);
		float half_w = max(0.06, thick * (1.0 - 0.65 * u * u));
		float end_fade = smoothstep(1.0, 0.88, abs(p.x));
		float beam = smoothstep(half_w, half_w * 0.15, dy) * end_fade;
		float pulse = (freq > 0.1) ? (0.80 + 0.20 * sin(u * freq * 6.2831853 + p.x * 6.0)) : 1.0;
		intensity = beam * (1.0 - 0.72 * u) * pulse;
		if (intensity < 0.05) {
			discard;
		}
		mix_cov = clamp(intensity, 0.0, 1.0);
	} else if (shape == 2) {
		// Expanding Ground Shockwave Ring: crisp rim around r = 0.82
		float r = length(p);
		float dist_rim = abs(r - 0.82);
		float rim = smoothstep(thick, thick * 0.15, dist_rim);
		float fade = 1.0 - pow(u, 1.1);
		intensity = rim * fade;
		if (intensity < 0.06) {
			discard;
		}
		mix_cov = clamp(intensity, 0.0, 1.0);
	} else if (shape == 3) {
		// Smoke / Steam Plume: LDR soft quantized disc, low-freq curl, Bayer alpha-dithered fade
		vec2 curl = vec2(sin(p.y * 3.1 + u * max(1.0, freq)), cos(p.x * 3.1 - u * max(1.0, freq))) * 0.08;
		float r = length(p + curl);
		float disc = smoothstep(0.92, 0.30, r);
		float fade = sin(clamp(u, 0.0, 1.0) * 3.14159265);
		float cov = disc * clamp(fade * 1.25, 0.0, 1.0);
		if (cov <= 0.04 || dither > cov) {
			discard;
		}
		intensity = 1.0;
		mix_cov = 1.0;
	} else {
		// Shield / EMP Pulse Dome / Hex Halo: crisp edge rim + subtle interior hex/scan shimmer
		float r = length(p);
		if (r > 0.96) {
			discard;
		}
		float rim = smoothstep(thick, thick * 0.12, abs(r - 0.84));
		float scan = 0.5 + 0.5 * sin(p.y * 18.0 - u * max(6.0, freq) * 6.2831853);
		float interior = smoothstep(0.86, 0.25, r) * (0.18 + 0.16 * scan);
		float env = smoothstep(0.0, 0.15, u) * (1.0 - smoothstep(0.65, 1.0, u));
		float cov = clamp((rim + interior) * env, 0.0, 1.0);
		if (cov < 0.06 || (!is_additive && cov < 0.25 && dither > cov * 2.5)) {
			discard;
		}
		intensity = clamp((rim * 1.25 + interior * 0.65) * env, 0.0, 1.4);
		mix_cov = cov;
	}

	ALBEDO = max(vec3(0.0), v_color.rgb * intensity);
	if (is_additive) {
		ALPHA = 1.0;
	} else {
		// Guaranteed >= 0.55 so dst.a >= 0.0 even over -0.95 opaque HDR tags!
		ALPHA = clamp(max(0.55, v_color.a * max(0.55, mix_cov)), 0.55, 1.0);
	}
}
