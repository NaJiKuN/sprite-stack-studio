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

uniform int point_light_count = 0;
uniform vec4 point_lights_pos_r[32];
uniform vec4 point_lights_col_i[32];

varying vec3 v_world_vs;
varying vec3 v_normal_vs;
varying flat vec3 v_rgb;
varying flat float v_alive;

void vertex() {
	if (!particles_ready) {
		v_alive = 0.0;
		VERTEX = vec3(0.0, -9999.0, 0.0);
		v_world_vs = vec3(0.0);
		v_normal_vs = vec3(0.0, 0.0, 1.0);
		v_rgb = vec3(0.0);
	} else {
		ivec2 tc = ivec2(INSTANCE_ID & 63, INSTANCE_ID >> 6);
		vec4 p0 = texelFetch(particle_pos_tex, tc, 0);
		if (p0.w <= 0.001) {
			v_alive = 0.0;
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
	float c_cam = cos(cam_yaw_rad);
	float s_cam = sin(cam_yaw_rad);
	float sin_e = max(0.15, sin(elev_rad));
	vec3 n_vr = normalize(vec3(c_cam * v_normal_vs.x - s_cam * v_normal_vs.y, s_cam * v_normal_vs.x + c_cam * v_normal_vs.y, v_normal_vs.z));
	float ndotl = max(0.0, dot(n_vr, sun_dir_vr));

	float shadow_mul = 1.0;
	if (shadow_strength > 0.001 && v_world_vs.z > 0.25) {
		vec2 g_proj = v_world_vs.xy + v_world_vs.z * k_throw_world;
		vec2 rel_g = g_proj - cam_center_vs.xy;
		float rxg = rel_g.x * c_cam - rel_g.y * s_cam;
		float ryg = rel_g.x * s_cam + rel_g.y * c_cam;
		vec2 s_uv = vec2(rxg, -ryg * sin_e) * shadow_uv_xform.xy + shadow_uv_xform.zw;
		if (s_uv.x >= 0.0 && s_uv.x <= 1.0 && s_uv.y >= 0.0 && s_uv.y <= 1.0) {
			vec2 sh = texture(shadow_mask_tex, s_uv).rg;
			if (sh.r > 0.5 && sh.g > 0.5 && v_world_vs.z < sh.g - 1.0) {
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
			vec4 pl_ci = point_lights_col_i[li];
			pt_light += pl_ci.rgb * (pl_ci.a * att * att * 0.8);
		}
	}

	ALBEDO = clamp(v_rgb * (ambient_color + sun_color * (0.45 + 0.72 * ndotl) * shadow_mul + pt_light), 0.0, 1.0);
}
