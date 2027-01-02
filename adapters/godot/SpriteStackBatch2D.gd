@tool
class_name SpriteStackBatch2D
extends Node2D

const _SpriteStack2D := preload("SpriteStack2D.gd")

## VoxelStack Studio v1.5.3 — Shared Outline & Y-Sort Batcher for SpriteStack2D.
## Renders 100+ SpriteStack2D units inside 1 shared SubViewport (with crisp
## 4n/8n post-stack silhouette outline and y_sort_enabled) plus 1 shared
## CanvasGroup for projected ground shadows without double-darkening.

@export_enum("Off:0", "4-Neighbor:1", "8-Neighbor:2") var outline_mode: int = 1:
	set(value):
		outline_mode = clampi(value, 0, 2)
		if _outline_material != null:
			_outline_material.set_shader_parameter("outline_mode", outline_mode)
		_propagate_batch_id_encoding()

@export var inner_outline_enabled: bool = false:
	set(value):
		inner_outline_enabled = value
		if _outline_material != null:
			_outline_material.set_shader_parameter("inner_outline_enabled", inner_outline_enabled)
		_propagate_batch_id_encoding()

@export_range(0.0, 1.0, 0.05) var inner_outline_alpha: float = 0.85:
	set(value):
		if not is_finite(value):
			value = 0.85
		inner_outline_alpha = clampf(value, 0.0, 1.0)
		if _outline_material != null:
			_outline_material.set_shader_parameter("inner_outline_alpha", inner_outline_alpha)

@export var outline_color: Color = Color(0.043, 0.055, 0.078, 1.0):
	set(value):
		outline_color = value
		if _outline_material != null:
			_outline_material.set_shader_parameter("outline_color", outline_color)

@export_range(1.0, 8.0, 1.0) var default_pixel_scale: float = 2.0:
	set(value):
		if not is_finite(value):
			value = 2.0
		default_pixel_scale = clampf(value, 1.0, 8.0)

@export_range(0.0, 1.0, 0.01) var shadow_alpha: float = 0.42:
	set(value):
		if not is_finite(value):
			value = 0.42
		shadow_alpha = clampf(value, 0.0, 1.0)
		if _batch_shadow_group != null:
			_batch_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_alpha)

@export_range(0.0, 1.0, 0.01) var reflection_alpha: float = 0.48:
	set(value):
		if not is_finite(value):
			value = 0.48
		reflection_alpha = clampf(value, 0.0, 1.0)
		if _batch_reflection_group != null:
			_batch_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, reflection_alpha)

@export_range(256, 4096, 64) var max_viewport_dim: int = 2048
@export var enable_frustum_culling: bool = true
@export_range(0.0, 512.0, 8.0) var cull_margin_px: float = 128.0
@export var zoom_adaptive_z_stride: bool = true
@export_range(0, 2048, 32) var y_band_height: int = 0

var _batch_viewport: SubViewport = null
var _batch_vp_root: Node2D = null
var _batch_sprite: Sprite2D = null
var _batch_shadow_group: CanvasGroup = null
var _batch_reflection_group: CanvasGroup = null
var _outline_shader: Shader = null
var _fast_shader: Shader = null
var _outline_material: ShaderMaterial = null
var _empty_tex: ImageTexture = null

var _eff_scale: float = 2.0
var _last_snapped_origin: Vector2 = Vector2.ZERO
var _bound_units: Dictionary = {}
var _swarm_batches: Dictionary = {}
var _terrain_binding: Dictionary = {}
var _point_light_count: int = 0
var _point_light_pos_rad: PackedVector4Array = PackedVector4Array()
var _point_light_col_int: PackedVector4Array = PackedVector4Array()
var _searchlight_count: int = 0
var _searchlight_origin_cone: PackedVector4Array = PackedVector4Array()
var _searchlight_target_range: PackedVector4Array = PackedVector4Array()
var _searchlight_col_int: PackedVector4Array = PackedVector4Array()
var _vpl_light_steps: int = 0


func _init() -> void:
	_point_light_pos_rad.resize(16)
	_point_light_pos_rad.fill(Vector4.ZERO)
	_point_light_col_int.resize(16)
	_point_light_col_int.fill(Vector4.ZERO)
	_searchlight_origin_cone.resize(4)
	_searchlight_origin_cone.fill(Vector4.ZERO)
	_searchlight_target_range.resize(4)
	_searchlight_target_range.fill(Vector4.ZERO)
	_searchlight_col_int.resize(4)
	_searchlight_col_int.fill(Vector4.ZERO)


static func _safe_finite_float(val: Variant, fallback: float) -> float:
	var t: int = typeof(val)
	if t != TYPE_INT and t != TYPE_FLOAT:
		return fallback
	var f: float = float(val)
	return f if is_finite(f) else fallback


static func _safe_finite_vec2(val: Variant, fallback: Vector2) -> Vector2:
	if val is Vector2:
		var v: Vector2 = val as Vector2
		if is_finite(v.x) and is_finite(v.y):
			return v
	return fallback


static func _safe_finite_color(val: Variant, fallback: Color) -> Color:
	if val is Color:
		var c: Color = val as Color
		if is_finite(c.r) and is_finite(c.g) and is_finite(c.b) and is_finite(c.a):
			return c
	return fallback


static func _safe_vec4_array(val: Variant, target_len: int) -> PackedVector4Array:
	var out := PackedVector4Array()
	out.resize(target_len)
	out.fill(Vector4.ZERO)
	if val is PackedVector4Array:
		var src: PackedVector4Array = val as PackedVector4Array
		var n: int = mini(target_len, src.size())
		for i in range(n):
			var v: Vector4 = src[i]
			if is_finite(v.x) and is_finite(v.y) and is_finite(v.z) and is_finite(v.w):
				out[i] = v
	return out


func _push_terrain_binding_to_material(fm: ShaderMaterial, binding: Dictionary, uws: float) -> void:
	if fm == null:
		return
	var enabled: bool = bool(binding.get("enabled", false))
	var hw_v: Variant = binding.get("heights_wet_tex", null)
	var ft_v: Variant = binding.get("fow_tex", null)
	var hw_tex: Texture2D = (hw_v as Texture2D) if (enabled and hw_v is Texture2D) else _empty_tex
	var ft_tex: Texture2D = (ft_v as Texture2D) if (enabled and ft_v is Texture2D) else _empty_tex
	var mmin: Vector2 = _safe_finite_vec2(binding.get("map_min_xy", Vector2(-512.0, -512.0)), Vector2(-512.0, -512.0))
	var msz: Vector2 = _safe_finite_vec2(binding.get("map_size_xy", Vector2(1024.0, 1024.0)), Vector2(1024.0, 1024.0))
	msz = Vector2(maxf(1.0, msz.x), maxf(1.0, msz.y))
	var gds: Vector2 = _safe_finite_vec2(binding.get("grid_dims", Vector2(129.0, 129.0)), Vector2(129.0, 129.0))
	gds = Vector2(maxf(2.0, gds.x), maxf(2.0, gds.y))
	var xray_col: Color = _safe_finite_color(binding.get("xray_color", Color(0.35, 0.78, 1.0, 1.0)), Color(0.35, 0.78, 1.0, 1.0))

	fm.set_shader_parameter("terrain_binding_enabled", enabled)
	fm.set_shader_parameter("terrain_heights_wet_tex", hw_tex if hw_tex != null else _empty_tex)
	fm.set_shader_parameter("terrain_fow_tex", ft_tex if ft_tex != null else _empty_tex)
	fm.set_shader_parameter("terrain_fow_enabled", enabled and bool(binding.get("fow_enabled", false)))
	fm.set_shader_parameter("terrain_map_min_xy", mmin)
	fm.set_shader_parameter("terrain_map_size_xy", msz)
	fm.set_shader_parameter("terrain_grid_dims", gds)
	fm.set_shader_parameter("terrain_cell_size_vox", maxf(0.1, _safe_finite_float(binding.get("cell_size_vox", 8.0), 8.0)))
	fm.set_shader_parameter("terrain_z_min_vox", _safe_finite_float(binding.get("z_min_vox", -32.0), -32.0))
	fm.set_shader_parameter("terrain_z_max_vox", _safe_finite_float(binding.get("z_max_vox", 64.0), 64.0))
	fm.set_shader_parameter("terrain_voxel_step_z", maxf(0.5, _safe_finite_float(binding.get("voxel_step_z", 1.5), 1.5)))
	fm.set_shader_parameter("terrain_water_level_z", _safe_finite_float(binding.get("water_level_z", 0.0), 0.0))
	fm.set_shader_parameter("terrain_cam_yaw_rad", _safe_finite_float(binding.get("cam_yaw_rad", 0.0), 0.0))
	fm.set_shader_parameter("terrain_xray_enabled", bool(binding.get("xray_enabled", true)))
	fm.set_shader_parameter("terrain_xray_color", Vector3(xray_col.r, xray_col.g, xray_col.b))
	fm.set_shader_parameter("terrain_conforming_shadows", bool(binding.get("conforming_shadows", true)))
	fm.set_shader_parameter("unit_world_scale", uws)
	if binding.has("water_time_sec"):
		fm.set_shader_parameter("water_time_sec", _safe_finite_float(binding.get("water_time_sec", 0.0), 0.0))
	if binding.has("water_shallow_rgb"):
		var ws_v: Variant = binding.get("water_shallow_rgb", null)
		if ws_v is Vector3:
			var ws3: Vector3 = ws_v as Vector3
			if is_finite(ws3.x) and is_finite(ws3.y) and is_finite(ws3.z):
				fm.set_shader_parameter("water_reflection_tint", ws3)
		elif ws_v is Color:
			var wsc: Color = ws_v as Color
			if is_finite(wsc.r) and is_finite(wsc.g) and is_finite(wsc.b):
				fm.set_shader_parameter("water_reflection_tint", Vector3(wsc.r, wsc.g, wsc.b))
	fm.set_shader_parameter("u_air_time_sec", _safe_finite_float(binding.get("air_time_sec", 0.0), 0.0))
	fm.set_shader_parameter("u_wind_vec_xy", _safe_finite_vec2(binding.get("wind_vec_xy", Vector2.ZERO), Vector2.ZERO))
	fm.set_shader_parameter("u_wind_gust_strength", clampf(_safe_finite_float(binding.get("wind_gust_strength", 0.35), 0.35), 0.0, 3.0))
	fm.set_shader_parameter("u_wind_gust_freq", clampf(_safe_finite_float(binding.get("wind_gust_freq", 0.65), 0.65), 0.05, 4.0))
	fm.set_shader_parameter("u_rotor_count", clampi(int(_safe_finite_float(binding.get("rotor_count", 0), 0.0)), 0, 4))
	fm.set_shader_parameter("u_rotor_pos_alt_str", _safe_vec4_array(binding.get("rotor_pos_alt_str", null), 4))
	fm.set_shader_parameter("u_rotor_rad_ge_ph", _safe_vec4_array(binding.get("rotor_rad_ge_ph", null), 4))
	fm.set_shader_parameter("u_blast_count", clampi(int(_safe_finite_float(binding.get("blast_count", 0), 0.0)), 0, 8))
	fm.set_shader_parameter("u_blast_pos_age_pow", _safe_vec4_array(binding.get("blast_pos_age_pow", null), 8))
	fm.set_shader_parameter("u_blast_spd_wid_dec", _safe_vec4_array(binding.get("blast_spd_wid_dec", null), 8))
	fm.set_shader_parameter("u_searchlight_count", clampi(int(_safe_finite_float(binding.get("searchlight_count", _searchlight_count), float(_searchlight_count))), 0, 4))
	fm.set_shader_parameter("u_searchlight_origin_cone", _safe_vec4_array(binding.get("searchlight_origin_cone", _searchlight_origin_cone), 4))
	fm.set_shader_parameter("u_searchlight_target_range", _safe_vec4_array(binding.get("searchlight_target_range", _searchlight_target_range), 4))
	fm.set_shader_parameter("u_searchlight_col_int", _safe_vec4_array(binding.get("searchlight_col_int", _searchlight_col_int), 4))
	fm.set_shader_parameter("vpl_light_steps", clampi(int(_safe_finite_float(binding.get("vpl_light_steps", _vpl_light_steps), float(_vpl_light_steps))), 0, 32))


func _resolve_swarm_uws(batch: Dictionary) -> float:
	var t_enabled: bool = bool(_terrain_binding.get("enabled", false))
	var t_ps: float = _safe_finite_float(_terrain_binding.get("terrain_pixel_scale", 0.0), 0.0)
	var b_ps: float = clampf(float(batch.get("pixel_scale", default_pixel_scale)), 1.0, 8.0)
	return (b_ps / t_ps) if (t_enabled and t_ps > 0.001) else 1.0


func set_terrain_binding(binding: Dictionary) -> void:
	_terrain_binding = binding.duplicate(false)
	if _terrain_binding.has("searchlight_count") or _terrain_binding.has("searchlight_origin_cone") or _terrain_binding.has("searchlight_target_range") or _terrain_binding.has("searchlight_col_int"):
		var sl_cnt: int = int(_safe_finite_float(_terrain_binding.get("searchlight_count", _searchlight_count), float(_searchlight_count)))
		var sl_oc: PackedVector4Array = _safe_vec4_array(_terrain_binding.get("searchlight_origin_cone", _searchlight_origin_cone), 4)
		var sl_tr: PackedVector4Array = _safe_vec4_array(_terrain_binding.get("searchlight_target_range", _searchlight_target_range), 4)
		var sl_ci: PackedVector4Array = _safe_vec4_array(_terrain_binding.get("searchlight_col_int", _searchlight_col_int), 4)
		_searchlight_count = clampi(sl_cnt, 0, 4)
		_searchlight_origin_cone = sl_oc
		_searchlight_target_range = sl_tr
		_searchlight_col_int = sl_ci
	if _terrain_binding.has("vpl_light_steps"):
		_vpl_light_steps = clampi(int(_safe_finite_float(_terrain_binding.get("vpl_light_steps", _vpl_light_steps), float(_vpl_light_steps))), 0, 32)
	var t_enabled: bool = bool(_terrain_binding.get("enabled", false))
	var z_min: float = _safe_finite_float(_terrain_binding.get("z_min_vox", -32.0), -32.0)
	var z_max: float = _safe_finite_float(_terrain_binding.get("z_max_vox", 64.0), 64.0)
	for child in get_children(false):
		if child is _SpriteStack2D:
			child.call("set_terrain_binding", _terrain_binding)
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		var uws: float = _resolve_swarm_uws(batch)
		_push_terrain_binding_to_material(batch.get("main_material", null), _terrain_binding, uws)
		_push_terrain_binding_to_material(batch.get("shadow_material", null), _terrain_binding, uws)
		if t_enabled:
			batch["z_min_vox"] = z_min
			batch["z_max_vox"] = z_max
		batch["unit_world_scale"] = uws
		_rebuild_swarm_shadow_mesh(batch, float(batch.get("sun_elev_deg", 55.0)), float(batch.get("z_min_vox", -32.0)), float(batch.get("z_max_vox", 64.0)), uws)


func _rebuild_swarm_shadow_mesh(
	batch: Dictionary,
	sun_elev: float,
	z_min: float,
	z_max: float,
	uws: float
) -> void:
	var sq_env: float = sin(deg_to_rad(80.0))
	var cos_max_env: float = cos(deg_to_rad(15.0))
	var cos_min_env: float = cos(deg_to_rad(80.0))
	var el_rad: float = deg_to_rad(clampf(sun_elev, 28.0, 85.0))
	var az_rad: float = deg_to_rad(float(batch.get("sun_az_deg", 45.0)))
	var lx: float = cos(el_rad) * cos(az_rad)
	var ly: float = cos(el_rad) * sin(az_rad)
	var lz: float = sin(el_rad)
	var k_x: float = -lx / lz
	var k_y: float = -ly / lz
	var k_len: float = sqrt(k_x * k_x + k_y * k_y)
	var world_dz_per_slice: float = float(batch.get("world_dz_per_slice", 1.0))
	var native_eff_step_env: float = world_dz_per_slice * cos_max_env
	var z0_e: int = int(batch.get("z0_e", 0))
	var z1_e: int = int(batch.get("z1_e", 1))
	var sh_pad_x: float = 0.0
	var sh_pad_y_up: float = 0.0
	var sh_pad_y_down: float = 0.0
	var t_enabled: bool = bool(_terrain_binding.get("enabled", false))
	var t_conf: bool = bool(_terrain_binding.get("conforming_shadows", true))
	if t_enabled and t_conf:
		var safe_uws: float = maxf(0.05, uws)
		var max_z_abs: float = maxf(absf(float(z0_e)), float(maxi(0, z1_e - 1)))
		var max_z_phys: float = max_z_abs * world_dz_per_slice
		var max_drop: float = clampf(z_max - z_min, 0.0, 256.0)
		var max_rise: float = minf(max_drop, max_z_phys * safe_uws + 1.5)
		sh_pad_x = (max_drop * k_len) / safe_uws
		sh_pad_y_up = maxf(max_rise * cos_max_env, max_drop * maxf(0.0, k_len * sq_env - cos_min_env)) / safe_uws
		sh_pad_y_down = (max_drop * (k_len * sq_env + cos_max_env)) / safe_uws

	var max_bend_px: float = clampf(_safe_finite_float(batch.get("max_bend_px", 0.0), 0.0), 0.0, 48.0)
	var bounds: Dictionary = _SpriteStack2D.compute_quad_bounds_for_part(
		int(batch.get("slice_w", 64)),
		int(batch.get("slice_h", 64)),
		batch.get("pivot_xy", Vector2(32.0, 32.0)),
		Vector2.ZERO,
		1.0,
		sq_env,
		z0_e,
		z1_e,
		native_eff_step_env,
		world_dz_per_slice,
		1.0,
		k_x,
		k_y,
		max_bend_px,
		max_bend_px,
		2.0,
		sh_pad_x,
		sh_pad_y_up,
		sh_pad_y_down
	)
	var new_shadow_mesh: ArrayMesh = _make_quad_array_mesh(bounds["shadow_rect"])
	batch["shadow_mesh"] = new_shadow_mesh
	batch["bounds"] = bounds
	batch["sh_pad"] = float(bounds["sh_pad"])

	var bands: Dictionary = batch.get("bands", {})
	for bk in bands.keys():
		var mmi_s: MultiMeshInstance2D = (bands[bk] as Dictionary).get("mmi_shadow", null)
		if mmi_s != null and is_instance_valid(mmi_s) and mmi_s.multimesh != null:
			mmi_s.multimesh.mesh = new_shadow_mesh
	var free_pool: Array = batch.get("free_pool", [])
	for fb in free_pool:
		var mmi_sf: MultiMeshInstance2D = (fb as Dictionary).get("mmi_shadow", null)
		if mmi_sf != null and is_instance_valid(mmi_sf) and mmi_sf.multimesh != null:
			mmi_sf.multimesh.mesh = new_shadow_mesh


func update_swarm_camera_and_sun(
	yaw_deg: float,
	pitch_deg: float,
	sun_az_deg: float,
	sun_elev_deg: float,
	pixel_scale: float,
	terrain_z_min: float,
	terrain_z_max: float,
	swarm_key: String = ""
) -> void:
	var safe_yaw: float = _safe_finite_float(yaw_deg, 35.0)
	var safe_pitch: float = clampf(_safe_finite_float(pitch_deg, 45.0), 15.0, 80.0)
	var safe_sun_az: float = _safe_finite_float(sun_az_deg, 45.0)
	var safe_sun_el: float = clampf(_safe_finite_float(sun_elev_deg, 55.0), 5.0, 89.0)
	var new_ps: float = clampf(_safe_finite_float(pixel_scale, default_pixel_scale), 1.0, 8.0)
	var safe_zmin: float = _safe_finite_float(terrain_z_min, -32.0)
	var safe_zmax: float = _safe_finite_float(terrain_z_max, 64.0)

	var yaw_rad: float = deg_to_rad(safe_yaw)
	var pitch_rad: float = deg_to_rad(safe_pitch)
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var el_sun: float = deg_to_rad(safe_sun_el)
	var az_sun: float = deg_to_rad(safe_sun_az)
	var sun_v := Vector3(cos(el_sun) * cos(az_sun), cos(el_sun) * sin(az_sun), sin(el_sun))
	var el_sh: float = deg_to_rad(clampf(safe_sun_el, 28.0, 85.0))
	var shadow_k := Vector2(-cos(el_sh) * cos(az_sun) / sin(el_sh), -cos(el_sh) * sin(az_sun) / sin(el_sh))

	var t_enabled: bool = bool(_terrain_binding.get("enabled", false))
	var t_ps: float = _safe_finite_float(_terrain_binding.get("terrain_pixel_scale", 0.0), 0.0)

	for sk in _swarm_batches.keys():
		if not swarm_key.is_empty() and str(sk) != swarm_key:
			continue
		var batch: Dictionary = _swarm_batches[sk]
		var old_ps: float = float(batch.get("pixel_scale", new_ps))
		var old_el: float = float(batch.get("sun_elev_deg", safe_sun_el))
		var old_zmin: float = float(batch.get("z_min_vox", safe_zmin))
		var old_zmax: float = float(batch.get("z_max_vox", safe_zmax))
		var old_uws: float = float(batch.get("unit_world_scale", 1.0))

		var uws: float = (new_ps / t_ps) if (t_enabled and t_ps > 0.001) else 1.0
		var world_dz_per_slice: float = float(batch.get("world_dz_per_slice", 1.0))
		var native_eff_step: float = world_dz_per_slice * cos_p

		batch["yaw_deg"] = safe_yaw
		batch["pitch_deg"] = safe_pitch
		batch["sun_az_deg"] = safe_sun_az
		batch["sun_elev_deg"] = safe_sun_el
		batch["pixel_scale"] = new_ps
		batch["z_min_vox"] = safe_zmin
		batch["z_max_vox"] = safe_zmax
		batch["unit_world_scale"] = uws
		batch["squash_y"] = squash_y

		for fm in [batch.get("main_material", null), batch.get("shadow_material", null)]:
			var mat: ShaderMaterial = fm as ShaderMaterial
			if mat == null:
				continue
			mat.set_shader_parameter("part_angle", yaw_rad)
			mat.set_shader_parameter("view_yaw", yaw_rad)
			mat.set_shader_parameter("squash_y", squash_y)
			mat.set_shader_parameter("native_eff_step", native_eff_step)
			mat.set_shader_parameter("sun_dir", sun_v)
			mat.set_shader_parameter("shadow_k", shadow_k)
			mat.set_shader_parameter("unit_world_scale", uws)
			mat.set_shader_parameter("terrain_z_min_vox", safe_zmin)
			mat.set_shader_parameter("terrain_z_max_vox", safe_zmax)

		var need_rebuild: bool = (
			absf(old_el - safe_sun_el) > 1e-3
			or absf(old_zmin - safe_zmin) > 1e-3
			or absf(old_zmax - safe_zmax) > 1e-3
			or absf(old_uws - uws) > 1e-3
		)
		if need_rebuild:
			_rebuild_swarm_shadow_mesh(batch, safe_sun_el, safe_zmin, safe_zmax, uws)

		if absf(old_ps - new_ps) > 1e-4:
			var bands: Dictionary = batch["bands"]
			for bk in bands.keys():
				var band: Dictionary = bands[bk]
				var positions: PackedVector2Array = band.get("positions", PackedVector2Array())
				var band_origin: Vector2 = band["band_origin"]
				var mmi_m: MultiMeshInstance2D = band.get("mmi_main", null)
				var mmi_s: MultiMeshInstance2D = band.get("mmi_shadow", null)
				var mm_m: MultiMesh = mmi_m.multimesh if (mmi_m != null and is_instance_valid(mmi_m)) else null
				var mm_s: MultiMesh = mmi_s.multimesh if (mmi_s != null and is_instance_valid(mmi_s)) else null
				var pcnt: int = positions.size()
				for i in range(pcnt):
					var xform := Transform2D(0.0, Vector2(new_ps, new_ps), 0.0, positions[i] - band_origin)
					if mm_m != null and i < mm_m.instance_count:
						mm_m.set_instance_transform_2d(i, xform)
					if mm_s != null and i < mm_s.instance_count:
						mm_s.set_instance_transform_2d(i, xform)


func set_unified_point_lights(count: int, pos_rad: PackedVector4Array, col_int: PackedVector4Array) -> void:
	_point_light_count = clampi(mini(count, mini(pos_rad.size(), col_int.size())), 0, 16)
	if _point_light_pos_rad.size() != 16:
		_point_light_pos_rad.resize(16)
	if _point_light_col_int.size() != 16:
		_point_light_col_int.resize(16)
	for i in range(16):
		if i < _point_light_count:
			var pr: Vector4 = pos_rad[i]
			var ci: Vector4 = col_int[i]
			_point_light_pos_rad[i] = pr if (is_finite(pr.x) and is_finite(pr.y) and is_finite(pr.z) and is_finite(pr.w)) else Vector4.ZERO
			_point_light_col_int[i] = ci if (is_finite(ci.x) and is_finite(ci.y) and is_finite(ci.z) and is_finite(ci.w)) else Vector4.ZERO
		else:
			_point_light_pos_rad[i] = Vector4.ZERO
			_point_light_col_int[i] = Vector4.ZERO
	for child in get_children(false):
		if child is _SpriteStack2D:
			child.call("set_unified_point_lights", _point_light_count, _point_light_pos_rad, _point_light_col_int)
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		var main_mat: ShaderMaterial = batch.get("main_material", null)
		if main_mat != null:
			main_mat.set_shader_parameter("u_point_light_count", _point_light_count)
			main_mat.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
			main_mat.set_shader_parameter("u_point_light_col_int", _point_light_col_int)


func set_searchlights(
	count: int,
	origin_cone: PackedVector4Array,
	target_range: PackedVector4Array,
	col_int: PackedVector4Array
) -> void:
	_searchlight_count = clampi(mini(count, mini(origin_cone.size(), mini(target_range.size(), col_int.size()))), 0, 4)
	if _searchlight_origin_cone.size() != 4:
		_searchlight_origin_cone.resize(4)
	if _searchlight_target_range.size() != 4:
		_searchlight_target_range.resize(4)
	if _searchlight_col_int.size() != 4:
		_searchlight_col_int.resize(4)
	for i in range(4):
		if i < _searchlight_count:
			var oc: Vector4 = origin_cone[i]
			var tr: Vector4 = target_range[i]
			var ci: Vector4 = col_int[i]
			_searchlight_origin_cone[i] = oc if (is_finite(oc.x) and is_finite(oc.y) and is_finite(oc.z) and is_finite(oc.w)) else Vector4.ZERO
			_searchlight_target_range[i] = tr if (is_finite(tr.x) and is_finite(tr.y) and is_finite(tr.z) and is_finite(tr.w)) else Vector4.ZERO
			_searchlight_col_int[i] = ci if (is_finite(ci.x) and is_finite(ci.y) and is_finite(ci.z) and is_finite(ci.w)) else Vector4.ZERO
		else:
			_searchlight_origin_cone[i] = Vector4.ZERO
			_searchlight_target_range[i] = Vector4.ZERO
			_searchlight_col_int[i] = Vector4.ZERO
	for child in get_children(false):
		if child is _SpriteStack2D:
			child.call("set_searchlights", _searchlight_count, _searchlight_origin_cone, _searchlight_target_range, _searchlight_col_int)
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		var main_mat: ShaderMaterial = batch.get("main_material", null)
		if main_mat != null:
			main_mat.set_shader_parameter("u_searchlight_count", _searchlight_count)
			main_mat.set_shader_parameter("u_searchlight_origin_cone", _searchlight_origin_cone)
			main_mat.set_shader_parameter("u_searchlight_target_range", _searchlight_target_range)
			main_mat.set_shader_parameter("u_searchlight_col_int", _searchlight_col_int)


func set_vpl_light_steps(steps: int) -> void:
	_vpl_light_steps = clampi(steps, 0, 32)
	for child in get_children(false):
		if child is _SpriteStack2D:
			child.call("set_vpl_light_steps", _vpl_light_steps)
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		var main_mat: ShaderMaterial = batch.get("main_material", null)
		if main_mat != null:
			main_mat.set_shader_parameter("vpl_light_steps", _vpl_light_steps)


func _enter_tree() -> void:
	_ensure_batch_scaffolding()
	if not child_entered_tree.is_connected(_on_child_entered_tree):
		child_entered_tree.connect(_on_child_entered_tree)
	if not child_exiting_tree.is_connected(_on_child_exiting_tree):
		child_exiting_tree.connect(_on_child_exiting_tree)
	if _batch_viewport != null:
		_batch_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	for child in get_children(false):
		_sync_child_batch_binding(child)
	set_process(true)


func _ready() -> void:
	for child in get_children(false):
		_sync_child_batch_binding(child)


func _exit_tree() -> void:
	set_process(false)
	if _batch_viewport != null and is_instance_valid(_batch_viewport):
		_batch_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	for child in get_children(false):
		if child is _SpriteStack2D:
			child.set_external_batch_targets(RID(), RID(), 1.0, false, RID())
			child.set_batch_id_encoding(false, 0)
	_bound_units.clear()
	_clear_all_swarm_batches(true)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_bound_units.clear()
		_clear_all_swarm_batches(true)
		_outline_material = null
		_outline_shader = null
		_fast_shader = null
		_empty_tex = null
		_batch_sprite = null
		_batch_vp_root = null
		_batch_viewport = null
		_batch_shadow_group = null
		_batch_reflection_group = null


func _load_fast_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("sprite_stack_fast.gdshader"))
	candidates.append("res://adapters/godot/sprite_stack_fast.gdshader")
	candidates.append("res://godot/sprite_stack_fast.gdshader")

	for cand in candidates:
		if ResourceLoader.exists(cand):
			var res := ResourceLoader.load(cand)
			if res is Shader:
				return res
		if FileAccess.file_exists(cand):
			var code: String = FileAccess.get_file_as_string(cand)
			if not code.is_empty():
				var sh := Shader.new()
				sh.code = code
				return sh
	return null


func _should_encode_batch_id() -> bool:
	return inner_outline_enabled and outline_mode > 0


static func _assign_spatial_unit_id_5b(world_pos: Vector2) -> int:
	var cx: int = int(floor(world_pos.x / 24.0))
	var cy: int = int(floor(world_pos.y / 24.0))
	return 1 + posmod(cx * 7 + cy * 13, 30)


func _propagate_batch_id_encoding() -> void:
	var enc: bool = _should_encode_batch_id()
	for child in get_children(false):
		if child is _SpriteStack2D and bool(child.get("use_shared_outline_batch")):
			var uid: int = _assign_spatial_unit_id_5b((child as Node2D).global_position) if enc else 0
			child.call("set_batch_id_encoding", enc, uid)
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		var main_mat: ShaderMaterial = batch.get("main_material", null)
		if main_mat != null:
			main_mat.set_shader_parameter("encode_batch_id_alpha", enc)
			main_mat.set_shader_parameter("unit_id_5b", 1 if enc else 0)


func _load_stack_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("sprite_stack.gdshader"))
	candidates.append("res://adapters/godot/sprite_stack.gdshader")
	candidates.append("res://godot/sprite_stack.gdshader")

	for cand in candidates:
		if ResourceLoader.exists(cand):
			var res := ResourceLoader.load(cand)
			if res is Shader:
				return res
		if FileAccess.file_exists(cand):
			var code: String = FileAccess.get_file_as_string(cand)
			if not code.is_empty():
				var sh := Shader.new()
				sh.code = code
				return sh
	return null


func _ensure_batch_scaffolding() -> void:
	if _empty_tex == null:
		var empty_img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		empty_img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
		_empty_tex = ImageTexture.create_from_image(empty_img)

	if _outline_shader == null:
		_outline_shader = _load_stack_shader()

	if _fast_shader == null:
		_fast_shader = _load_fast_shader()

	if _batch_shadow_group == null:
		_batch_shadow_group = CanvasGroup.new()
		_batch_shadow_group.name = "_BatchShadowGroup"
		_batch_shadow_group.z_index = -1
		_batch_shadow_group.z_as_relative = true
		_batch_shadow_group.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_batch_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_alpha)
		add_child(_batch_shadow_group, false, Node.INTERNAL_MODE_FRONT)

	if _batch_viewport == null:
		_batch_viewport = SubViewport.new()
		_batch_viewport.name = "_BatchOutlineViewport"
		_batch_viewport.transparent_bg = true
		_batch_viewport.use_hdr_2d = false
		_batch_viewport.snap_2d_transforms_to_pixel = true
		_batch_viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		_batch_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_batch_viewport.size = Vector2i(640, 360)
		add_child(_batch_viewport, false, Node.INTERNAL_MODE_FRONT)

		_batch_vp_root = Node2D.new()
		_batch_vp_root.name = "_BatchVPRoot"
		_batch_vp_root.position = Vector2.ZERO
		_batch_viewport.add_child(_batch_vp_root)
		RenderingServer.canvas_item_set_sort_children_by_y(_batch_vp_root.get_canvas_item(), true)

	if _outline_material == null:
		_outline_material = ShaderMaterial.new()
		if _outline_shader != null:
			_outline_material.shader = _outline_shader
		_outline_material.set_shader_parameter("normal_tex", _empty_tex)
		_outline_material.set_shader_parameter("emissive_tex", _empty_tex)
		_outline_material.set_shader_parameter("team_tex", _empty_tex)
		_outline_material.set_shader_parameter("use_normal_sun", false)
		_outline_material.set_shader_parameter("use_team_color", false)
		_outline_material.set_shader_parameter("use_emissive", false)
		_outline_material.set_shader_parameter("palette_lock_enabled", false)
		_outline_material.set_shader_parameter("cell_uv_bounds", Vector4(0.0, 0.0, 1.0, 1.0))
		_outline_material.set_shader_parameter("shading_bands", 0)
		_outline_material.set_shader_parameter("hue_shift_strength", 0.0)
		_outline_material.set_shader_parameter("outline_mode", outline_mode)
		_outline_material.set_shader_parameter("outline_color", outline_color)
		_outline_material.set_shader_parameter("inner_outline_enabled", inner_outline_enabled)
		_outline_material.set_shader_parameter("inner_outline_alpha", inner_outline_alpha)
		_outline_material.set_shader_parameter("decode_xray_alpha_tag", true)

	if _batch_sprite == null:
		_batch_sprite = Sprite2D.new()
		_batch_sprite.name = "_BatchOutlineSprite"
		_batch_sprite.centered = false
		_batch_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_batch_sprite.material = _outline_material
		_batch_sprite.texture = _batch_viewport.get_texture()
		add_child(_batch_sprite, false, Node.INTERNAL_MODE_FRONT)


func _compute_base_eff_scale() -> float:
	var chosen: float = 0.0
	for child in get_children(false):
		if child is _SpriteStack2D and bool(child.get("use_shared_outline_batch")):
			var ps: float = clampf(float(child.get("pixel_scale")), 1.0, 8.0)
			chosen = ps if chosen <= 0.0 else minf(chosen, ps)
	for sk in _swarm_batches.keys():
		var b_ps: float = clampf(float((_swarm_batches[sk] as Dictionary).get("pixel_scale", default_pixel_scale)), 1.0, 8.0)
		chosen = b_ps if chosen <= 0.0 else minf(chosen, b_ps)
	return chosen if chosen > 0.0 else default_pixel_scale


func ensure_reflection_group() -> RID:
	if _batch_reflection_group == null and is_inside_tree():
		_batch_reflection_group = CanvasGroup.new()
		_batch_reflection_group.name = "_BatchReflectionGroup"
		_batch_reflection_group.z_index = -1
		_batch_reflection_group.z_as_relative = true
		_batch_reflection_group.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_batch_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, reflection_alpha)
		add_child(_batch_reflection_group, false, Node.INTERNAL_MODE_FRONT)
		move_child(_batch_reflection_group, 0)
	return _batch_reflection_group.get_canvas_item() if _batch_reflection_group != null else RID()


func _sync_child_batch_binding(node: Node) -> void:
	if not (node is _SpriteStack2D):
		return
	node.call("set_unified_point_lights", _point_light_count, _point_light_pos_rad, _point_light_col_int)
	if not _terrain_binding.is_empty():
		node.call("set_terrain_binding", _terrain_binding)
	node.call("set_searchlights", _searchlight_count, _searchlight_origin_cone, _searchlight_target_range, _searchlight_col_int)
	node.call("set_vpl_light_steps", _vpl_light_steps)
	if _batch_vp_root == null or _batch_shadow_group == null:
		return
	var unit := node as Node2D
	var key: int = unit.get_instance_id()
	if bool(unit.get("use_shared_outline_batch")):
		_eff_scale = _compute_base_eff_scale()
		_bound_units[key] = unit
		var enc: bool = _should_encode_batch_id()
		var uid: int = _assign_spatial_unit_id_5b(unit.global_position) if enc else 0
		var refl_rid: RID = RID()
		if bool(unit.get("water_reflection_enabled")):
			refl_rid = ensure_reflection_group()
		elif _batch_reflection_group != null:
			refl_rid = _batch_reflection_group.get_canvas_item()
		unit.call("set_batch_id_encoding", enc, uid)
		unit.set_external_batch_targets(
			_batch_vp_root.get_canvas_item(),
			_batch_shadow_group.get_canvas_item(),
			_eff_scale,
			true,
			refl_rid
		)
	elif _bound_units.has(key):
		_bound_units.erase(key)
		unit.call("set_batch_id_encoding", false, 0)
		unit.set_external_batch_targets(RID(), RID(), 1.0, true, RID())


func _on_child_entered_tree(node: Node) -> void:
	_sync_child_batch_binding(node)


func _on_child_exiting_tree(node: Node) -> void:
	if node is _SpriteStack2D:
		_bound_units.erase(node.get_instance_id())
		node.call("set_batch_id_encoding", false, 0)
		node.set_external_batch_targets(RID(), RID(), 1.0, false, RID())


func _process(_delta: float) -> void:
	if not is_inside_tree() or _batch_viewport == null or _batch_vp_root == null or _batch_sprite == null or _batch_shadow_group == null:
		return

	var vp: Viewport = get_viewport()
	var vp_rect_size: Vector2 = vp.get_visible_rect().size if vp != null else Vector2(1280.0, 720.0)
	if vp_rect_size.x <= 1.0 or vp_rect_size.y <= 1.0:
		vp_rect_size = Vector2(1280.0, 720.0)

	var inv: Transform2D = vp.get_canvas_transform().affine_inverse() if vp != null else Transform2D.IDENTITY
	var p0: Vector2 = inv * Vector2.ZERO
	var p1: Vector2 = inv * Vector2(vp_rect_size.x, 0.0)
	var p2: Vector2 = inv * Vector2(0.0, vp_rect_size.y)
	var p3: Vector2 = inv * vp_rect_size
	var min_pt := Vector2(
		minf(minf(p0.x, p1.x), minf(p2.x, p3.x)),
		minf(minf(p0.y, p1.y), minf(p2.y, p3.y))
	)
	var max_pt := Vector2(
		maxf(maxf(p0.x, p1.x), maxf(p2.x, p3.x)),
		maxf(maxf(p0.y, p1.y), maxf(p2.y, p3.y))
	)
	var world_span: Vector2 = (max_pt - min_pt).max(Vector2(16.0, 16.0))

	var eff_scale: float = _compute_base_eff_scale()
	var safe_max_vp_dim: int = maxi(16, max_viewport_dim)
	var max_dim_f: float = float(maxi(16, safe_max_vp_dim - 4))
	if world_span.x / eff_scale > max_dim_f or world_span.y / eff_scale > max_dim_f:
		eff_scale = maxf(eff_scale, maxf(world_span.x / max_dim_f, world_span.y / max_dim_f))
	_eff_scale = eff_scale

	var snapped_origin := (min_pt / eff_scale).floor() * eff_scale
	_last_snapped_origin = snapped_origin
	var needed_w: int = clampi(int(ceilf((max_pt.x - snapped_origin.x) / eff_scale)) + 4, 16, safe_max_vp_dim)
	var needed_h: int = clampi(int(ceilf((max_pt.y - snapped_origin.y) / eff_scale)) + 4, 16, safe_max_vp_dim)
	var target_vp_size := Vector2i(needed_w, needed_h)
	if _batch_viewport.size != target_vp_size:
		_batch_viewport.size = target_vp_size

	_batch_vp_root.position = Vector2.ZERO
	_batch_sprite.centered = false
	_batch_sprite.global_position = snapped_origin
	_batch_sprite.global_rotation = 0.0
	_batch_sprite.global_scale = Vector2(eff_scale, eff_scale)
	_batch_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_alpha)
	_batch_shadow_group.global_rotation = 0.0
	_batch_shadow_group.global_scale = Vector2.ONE
	var refl_group_gpos: Vector2 = Vector2.ZERO
	if _batch_reflection_group != null:
		_batch_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, reflection_alpha)
		_batch_reflection_group.global_rotation = 0.0
		_batch_reflection_group.global_scale = Vector2.ONE
		refl_group_gpos = _batch_reflection_group.global_position

	var view_rect := Rect2(min_pt, max_pt - min_pt).grow(cull_margin_px)
	var cam_zoom: float = vp.get_canvas_transform().get_scale().x if vp != null else 1.0
	var adaptive_stride: int = 1 if cam_zoom >= 0.75 else (2 if cam_zoom >= 0.4 else 3)
	var enc_id: bool = _should_encode_batch_id()

	var sh_group_gpos: Vector2 = _batch_shadow_group.global_position
	for child in get_children(false):
		if not (child is _SpriteStack2D):
			continue
		var unit := child as Node2D
		var want_batch: bool = bool(unit.get("use_shared_outline_batch"))
		var key: int = unit.get_instance_id()
		var is_bound: bool = _bound_units.has(key)

		if want_batch and not is_bound:
			_sync_child_batch_binding(unit)
		elif not want_batch and is_bound:
			_sync_child_batch_binding(unit)

		if not want_batch:
			continue

		if absf(float(unit.get("_external_eff_scale")) - eff_scale) > 1e-4:
			unit.set("_external_eff_scale", eff_scale)
			unit.call("_mark_dirty")

		if zoom_adaptive_z_stride and int(unit.get("render_mode")) == _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST:
			if int(unit.get("z_stride")) != adaptive_stride:
				unit.set("z_stride", adaptive_stride)

		if enc_id:
			var uid_5b: int = _assign_spatial_unit_id_5b(unit.global_position)
			if not bool(unit.get("_batch_encode_id_alpha")) or int(unit.get("_batch_unit_id_5b")) != uid_5b:
				unit.call("set_batch_id_encoding", true, uid_5b)

		var in_view: bool = (not enable_frustum_culling) or view_rect.has_point(unit.global_position)
		var vis: bool = unit.is_visible_in_tree() and in_view
		var st_rid: RID = unit.get("_stack_root_rid")
		if st_rid.is_valid():
			var lift_px: float = 0.0
			if unit.has_method("get_standalone_altitude_lift_px"):
				lift_px = float(unit.call("get_standalone_altitude_lift_px"))
			RenderingServer.canvas_item_set_visible(st_rid, vis)
			RenderingServer.canvas_item_set_transform(
				st_rid,
				Transform2D(0.0, (unit.global_position + Vector2(0.0, -lift_px) - snapped_origin) / eff_scale)
			)
			RenderingServer.canvas_item_set_modulate(
				st_rid,
				Color(unit.modulate.r, unit.modulate.g, unit.modulate.b, 1.0)
			)
		var sh_rid: RID = unit.get("_shadow_root_rid")
		if sh_rid.is_valid():
			RenderingServer.canvas_item_set_visible(sh_rid, vis and bool(unit.get("_has_active_shadow")))
			RenderingServer.canvas_item_set_transform(
				sh_rid,
				Transform2D(0.0, unit.global_position - sh_group_gpos)
			)
		if bool(unit.get("water_reflection_enabled")) and _batch_reflection_group == null:
			var new_rrid: RID = ensure_reflection_group()
			if new_rrid.is_valid():
				_batch_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, reflection_alpha)
				_batch_reflection_group.global_rotation = 0.0
				_batch_reflection_group.global_scale = Vector2.ONE
				refl_group_gpos = _batch_reflection_group.global_position
				unit.set("_external_reflection_parent_rid", new_rrid)
				unit.call("_mark_dirty")
		if _batch_reflection_group != null:
			var refl_root_rid: RID = unit.get("_reflection_root_rid")
			if refl_root_rid.is_valid():
				RenderingServer.canvas_item_set_visible(refl_root_rid, vis and bool(unit.get("_has_active_reflection")))
				RenderingServer.canvas_item_set_transform(
					refl_root_rid,
					Transform2D(0.0, unit.global_position - refl_group_gpos)
				)

	_update_swarm_band_transforms(snapped_origin, sh_group_gpos, eff_scale, adaptive_stride)


# ---------------------------------------------------------------------------
# MultiMeshInstance2D Swarm Mode (y_band_height == 0 default => 1 DC)
# ---------------------------------------------------------------------------

static func _make_quad_array_mesh(rect: Rect2) -> ArrayMesh:
	var x0: float = rect.position.x
	var y0: float = rect.position.y
	var x1: float = x0 + rect.size.x
	var y1: float = y0 + rect.size.y
	var verts := PackedVector2Array([
		Vector2(x0, y0), Vector2(x1, y0), Vector2(x1, y1),
		Vector2(x0, y0), Vector2(x1, y1), Vector2(x0, y1),
	])
	var uvs := PackedVector2Array([
		Vector2(0.0, 0.0), Vector2(1.0, 0.0), Vector2(1.0, 1.0),
		Vector2(0.0, 0.0), Vector2(1.0, 1.0), Vector2(0.0, 1.0),
	])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func register_swarm_asset(swarm_key: String, manifest_path: String, config: Dictionary = {}) -> Error:
	_ensure_batch_scaffolding()
	clear_swarm_batch(swarm_key)
	var loader: Node2D = _SpriteStack2D.new()
	loader.auto_animate = false
	loader.pixel_scale = float(config.get("pixel_scale", default_pixel_scale))
	loader.yaw_deg = float(config.get("yaw_deg", 35.0))
	loader.pitch_deg = float(config.get("pitch_deg", 45.0))
	loader.sun_az_deg = float(config.get("sun_az_deg", 45.0))
	loader.sun_elev_deg = float(config.get("sun_elev_deg", 55.0))
	loader.z_scale = float(config.get("z_scale", 1.0))
	loader.shadow_color = config.get("shadow_color", Color(0.0, 0.0, 0.0, shadow_alpha))
	loader.shading_bands = int(config.get("shading_bands", 0))
	loader.hue_shift_strength = float(config.get("hue_shift_strength", 0.0))
	loader.self_shadow_strength = float(config.get("self_shadow_strength", 0.0))
	var err: Error = loader.load_manifest(manifest_path)
	if err != OK or loader._parts.is_empty():
		loader.free()
		return err if err != OK else ERR_CANT_OPEN

	var part_idx: int = clampi(int(config.get("part_idx", 0)), 0, loader._parts.size() - 1)
	var p: Dictionary = loader._parts[part_idx]
	var yaw_rad: float = loader._effective_yaw_rad()
	var pitch_rad: float = deg_to_rad(clampf(loader.pitch_deg, 15.0, 80.0))
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var world_dz_per_slice: float = loader._resolve_world_dz_per_slice()
	var native_eff_step: float = world_dz_per_slice * cos_p
	var z_phys_step: float = world_dz_per_slice
	var throw_v: Dictionary = loader.compute_shadow_throw_vector()
	var k_x: float = float(throw_v["kX"])
	var k_y: float = float(throw_v["kY"])
	var z0_e: int = int(p["z_offset"])
	var spf: int = int(p["slices_per_frame"])
	var z1_e: int = z0_e + spf

	var sq_env: float = sin(deg_to_rad(80.0))
	var cos_max_env: float = cos(deg_to_rad(15.0))
	var native_eff_step_env: float = world_dz_per_slice * cos_max_env
	var flex_foliage: bool = bool(config.get("flexible_foliage", false))
	var default_bend: float = 12.0 if flex_foliage else 0.0
	var max_bend_px: float = clampf(_safe_finite_float(config.get("max_bend_px", default_bend), default_bend), 0.0, 48.0)
	var flex_gain: float = clampf(_safe_finite_float(config.get("flex_gain", 1.0), 1.0), 0.0, 6.0)
	var bounds: Dictionary = _SpriteStack2D.compute_quad_bounds_for_part(
		int(p["slice_w"]),
		int(p["slice_h"]),
		p["pivot_xy"],
		Vector2.ZERO,
		1.0,
		sq_env,
		z0_e,
		z1_e,
		native_eff_step_env,
		world_dz_per_slice,
		1.0,
		k_x,
		k_y,
		max_bend_px,
		max_bend_px
	)
	var main_mesh: ArrayMesh = _make_quad_array_mesh(bounds["main_rect"])
	var shadow_mesh: ArrayMesh = _make_quad_array_mesh(bounds["shadow_rect"])

	var main_mat: ShaderMaterial = (p["fast_material"] as ShaderMaterial).duplicate() as ShaderMaterial
	var shadow_mat: ShaderMaterial = (p["fast_shadow_material"] as ShaderMaterial).duplicate() as ShaderMaterial
	var enc_id: bool = _should_encode_batch_id()
	for fm in [main_mat, shadow_mat]:
		fm.set_shader_parameter("is_multimesh_swarm", true)
		fm.set_shader_parameter("swarm_flex_gain", flex_gain)
		fm.set_shader_parameter("swarm_flex_max_px", max_bend_px)
		fm.set_shader_parameter("part_world_xy", Vector2.ZERO)
		fm.set_shader_parameter("part_rx_ry", Vector2.ZERO)
		fm.set_shader_parameter("part_angle", yaw_rad)
		fm.set_shader_parameter("part_world_yaw", 0.0)
		fm.set_shader_parameter("view_yaw", yaw_rad)
		fm.set_shader_parameter("sr_eff", 1.0)
		fm.set_shader_parameter("squash_y", squash_y)
		fm.set_shader_parameter("native_eff_step", native_eff_step)
		fm.set_shader_parameter("z_phys_step", z_phys_step)
		fm.set_shader_parameter("min_z", mini(0, z0_e))
		fm.set_shader_parameter("draw_max_z", z1_e)
		fm.set_shader_parameter("dyn_max_z", z1_e)
		fm.set_shader_parameter("eff_z_offset", z0_e)
		fm.set_shader_parameter("frame_idx", clampi(int(config.get("frame_idx", 0)), 0, maxi(0, int(p["frame_count"]) - 1)))
		fm.set_shader_parameter("slices_per_frame", spf)
		fm.set_shader_parameter("shadow_k", Vector2(k_x, k_y))
		fm.set_shader_parameter("shadow_rgb", Vector3(loader.shadow_color.r, loader.shadow_color.g, loader.shadow_color.b))
	main_mat.set_shader_parameter("shadow_only_pass", false)
	main_mat.set_shader_parameter("encode_batch_id_alpha", enc_id)
	main_mat.set_shader_parameter("encode_xray_alpha_tag", true)
	main_mat.set_shader_parameter("unit_id_5b", 1 if enc_id else 0)
	main_mat.set_shader_parameter("u_point_light_count", _point_light_count)
	main_mat.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
	main_mat.set_shader_parameter("u_point_light_col_int", _point_light_col_int)
	shadow_mat.set_shader_parameter("shadow_only_pass", true)
	shadow_mat.set_shader_parameter("encode_batch_id_alpha", false)
	shadow_mat.set_shader_parameter("encode_xray_alpha_tag", false)
	shadow_mat.set_shader_parameter("unit_id_5b", 0)

	# Keep strong refs to textures/LUT so freeing loader cannot drop them
	var tex_refs: Array = [p["color_tex"], p["normal_tex"], p["emissive_tex"], p["team_tex"], p["slice_lut_tex"]]
	var ps: float = loader.pixel_scale
	var sw_p: int = int(p["slice_w"])
	var sh_p: int = int(p["slice_h"])
	var piv_p: Vector2 = p["pivot_xy"]
	var yaw_d: float = loader.yaw_deg
	var pitch_d: float = loader.pitch_deg
	var sun_az_d: float = loader.sun_az_deg
	var sun_el_d: float = loader.sun_elev_deg
	loader.free()

	var batch_dict: Dictionary = {
		"main_mesh": main_mesh,
		"shadow_mesh": shadow_mesh,
		"main_material": main_mat,
		"shadow_material": shadow_mat,
		"tex_refs": tex_refs,
		"bands": {},
		"free_pool": [],
		"pixel_scale": ps,
		"bounds": bounds,
		"squash_y": squash_y,
		"sh_pad": float(bounds["sh_pad"]),
		"cast_shadow": bool(config.get("cast_shadow", true)),
		"slice_w": sw_p,
		"slice_h": sh_p,
		"pivot_xy": piv_p,
		"z0_e": z0_e,
		"z1_e": z1_e,
		"world_dz_per_slice": world_dz_per_slice,
		"yaw_deg": yaw_d,
		"pitch_deg": pitch_d,
		"sun_az_deg": sun_az_d,
		"sun_elev_deg": sun_el_d,
		"z_min_vox": _safe_finite_float(_terrain_binding.get("z_min_vox", -32.0), -32.0),
		"z_max_vox": _safe_finite_float(_terrain_binding.get("z_max_vox", 64.0), 64.0),
		"unit_world_scale": 1.0,
		"flexible_foliage": flex_foliage,
		"max_bend_px": max_bend_px,
		"flex_gain": flex_gain,
	}
	_swarm_batches[swarm_key] = batch_dict
	if not _terrain_binding.is_empty():
		var uws: float = _resolve_swarm_uws(batch_dict)
		batch_dict["unit_world_scale"] = uws
		_push_terrain_binding_to_material(main_mat, _terrain_binding, uws)
		_push_terrain_binding_to_material(shadow_mat, _terrain_binding, uws)
		if bool(_terrain_binding.get("enabled", false)):
			_rebuild_swarm_shadow_mesh(batch_dict, sun_el_d, float(batch_dict["z_min_vox"]), float(batch_dict["z_max_vox"]), uws)
	main_mat.set_shader_parameter("u_searchlight_count", _searchlight_count)
	main_mat.set_shader_parameter("u_searchlight_origin_cone", _searchlight_origin_cone)
	main_mat.set_shader_parameter("u_searchlight_target_range", _searchlight_target_range)
	main_mat.set_shader_parameter("u_searchlight_col_int", _searchlight_col_int)
	main_mat.set_shader_parameter("vpl_light_steps", _vpl_light_steps)
	return OK


func set_swarm_instances(swarm_key: String, instances: Array) -> void:
	if not _swarm_batches.has(swarm_key):
		return
	_ensure_batch_scaffolding()
	var batch: Dictionary = _swarm_batches[swarm_key]
	var grouped: Dictionary = {}
	for raw_inst in instances:
		var pos := Vector2.ZERO
		var team_rgb := Color(1.0, 1.0, 1.0, 0.0)
		var use_team: bool = false
		var inst_ps: float = float(batch["pixel_scale"])
		var cdata := Color(0.0, 0.0, 0.0, 0.0)
		if raw_inst is Vector2:
			pos = raw_inst
			cdata = Color(pos.x, pos.y, 0.0, 0.0)
		elif typeof(raw_inst) == TYPE_DICTIONARY:
			var d: Dictionary = raw_inst
			pos = d.get("pos", Vector2.ZERO)
			var c: Color = d.get("team_rgb", Color(0.18, 0.77, 0.84, 1.0))
			use_team = bool(d.get("use_team", false))
			team_rgb = Color(c.r, c.g, c.b, 1.0 if use_team else 0.0)
			if d.has("pixel_scale"):
				inst_ps = clampf(float(d["pixel_scale"]), 1.0, 8.0)
			if d.has("custom_data") and d["custom_data"] is Color:
				cdata = d["custom_data"] as Color
			elif d.has("world_pos") and d["world_pos"] is Vector3:
				var wp: Vector3 = d["world_pos"] as Vector3
				cdata = Color(wp.x, wp.y, wp.z, float(d.get("flags", 0)))
			else:
				cdata = Color(pos.x, pos.y, 0.0, float(d.get("flags", 0)))
		var band_idx: int = 0 if y_band_height <= 0 else int(floor(pos.y / float(y_band_height)))
		if not grouped.has(band_idx):
			grouped[band_idx] = []
		(grouped[band_idx] as Array).append({"pos": pos, "color": team_rgb, "pixel_scale": inst_ps, "custom_data": cdata})

	var bands: Dictionary = batch["bands"]
	var free_pool: Array = batch.get("free_pool", [])
	var stale_keys: Array = []
	for bk in bands.keys():
		if not grouped.has(bk):
			stale_keys.append(bk)
	for bk in stale_keys:
		var sb: Dictionary = bands[bk]
		var mmi_m_s: MultiMeshInstance2D = sb.get("mmi_main", null)
		if mmi_m_s != null and is_instance_valid(mmi_m_s):
			mmi_m_s.visible = false
			if mmi_m_s.multimesh != null:
				mmi_m_s.multimesh.instance_count = 0
		var mmi_s_s: MultiMeshInstance2D = sb.get("mmi_shadow", null)
		if mmi_s_s != null and is_instance_valid(mmi_s_s):
			mmi_s_s.visible = false
			if mmi_s_s.multimesh != null:
				mmi_s_s.multimesh.instance_count = 0
		sb["count"] = 0
		sb["custom_data"] = []
		sb["positions"] = PackedVector2Array()
		free_pool.append(sb)
		bands.erase(bk)
	batch["free_pool"] = free_pool

	var cast_sh: bool = bool(batch.get("cast_shadow", true))
	var main_mesh: ArrayMesh = batch["main_mesh"]
	var shadow_mesh: ArrayMesh = batch["shadow_mesh"]
	var main_mat: ShaderMaterial = batch["main_material"]
	var shadow_mat: ShaderMaterial = batch["shadow_material"]
	if is_inside_tree():
		_batch_shadow_group.global_rotation = 0.0
		_batch_shadow_group.global_scale = Vector2.ONE
	var sh_group_gpos: Vector2 = _batch_shadow_group.global_position if is_inside_tree() else _batch_shadow_group.position
	var eff_scale: float = maxf(0.05, _eff_scale)

	for bk in grouped.keys():
		var band_idx: int = int(bk)
		var list: Array = grouped[bk]
		list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var ay: float = (a["pos"] as Vector2).y
			var by: float = (b["pos"] as Vector2).y
			if absf(ay - by) > 1e-4:
				return ay < by
			return (a["pos"] as Vector2).x < (b["pos"] as Vector2).x
		)
		var band_origin_world := Vector2.ZERO if y_band_height <= 0 else Vector2(0.0, (float(band_idx) + 0.5) * float(y_band_height))
		var band: Dictionary = bands.get(bk, {})
		if band.is_empty():
			if not free_pool.is_empty():
				band = free_pool.pop_back()
				var mmi_m_r: MultiMeshInstance2D = band.get("mmi_main", null)
				if mmi_m_r != null and is_instance_valid(mmi_m_r):
					mmi_m_r.name = "_SwarmMain_%s_%d" % [swarm_key, band_idx]
					mmi_m_r.visible = true
					mmi_m_r.z_index = -1 if y_band_height <= 0 else 0
					if mmi_m_r.multimesh != null:
						mmi_m_r.multimesh.mesh = main_mesh
				var mmi_s_r: MultiMeshInstance2D = band.get("mmi_shadow", null)
				if mmi_s_r != null and is_instance_valid(mmi_s_r):
					mmi_s_r.name = "_SwarmShadow_%s_%d" % [swarm_key, band_idx]
					mmi_s_r.visible = true
					if mmi_s_r.multimesh != null:
						mmi_s_r.multimesh.mesh = shadow_mesh
				bands[bk] = band
			else:
				var mmi_main := MultiMeshInstance2D.new()
				mmi_main.name = "_SwarmMain_%s_%d" % [swarm_key, band_idx]
				mmi_main.material = main_mat
				mmi_main.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
				mmi_main.z_index = -1 if y_band_height <= 0 else 0
				var mm_main := MultiMesh.new()
				mm_main.transform_format = MultiMesh.TRANSFORM_2D
				mm_main.use_colors = true
				mm_main.use_custom_data = true
				mm_main.mesh = main_mesh
				mmi_main.multimesh = mm_main
				_batch_vp_root.add_child(mmi_main)

				var mmi_shadow: MultiMeshInstance2D = null
				if cast_sh:
					mmi_shadow = MultiMeshInstance2D.new()
					mmi_shadow.name = "_SwarmShadow_%s_%d" % [swarm_key, band_idx]
					mmi_shadow.material = shadow_mat
					mmi_shadow.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
					var mm_sh := MultiMesh.new()
					mm_sh.transform_format = MultiMesh.TRANSFORM_2D
					mm_sh.use_colors = false
					mm_sh.use_custom_data = true
					mm_sh.mesh = shadow_mesh
					mmi_shadow.multimesh = mm_sh
					_batch_shadow_group.add_child(mmi_shadow)

				band = {
					"mmi_main": mmi_main,
					"mmi_shadow": mmi_shadow,
					"band_origin": band_origin_world,
					"count": 0,
					"custom_data": [],
					"positions": PackedVector2Array(),
				}
				bands[bk] = band

		var mmi_m: MultiMeshInstance2D = band["mmi_main"]
		var mmi_s: MultiMeshInstance2D = band.get("mmi_shadow", null)
		mmi_m.visible = true
		if mmi_s != null and is_instance_valid(mmi_s):
			mmi_s.visible = true
		var mm_m: MultiMesh = mmi_m.multimesh
		var mm_s: MultiMesh = mmi_s.multimesh if mmi_s != null else null
		if not mm_m.use_custom_data:
			mm_m.instance_count = 0
			mm_m.use_custom_data = true
		if mm_s != null and not mm_s.use_custom_data:
			mm_s.instance_count = 0
			mm_s.use_custom_data = true
		var cnt: int = list.size()
		mm_m.instance_count = cnt
		if mm_s != null:
			mm_s.instance_count = cnt
		var cdata_mirror: Array = []
		cdata_mirror.resize(cnt)
		var pos_mirror := PackedVector2Array()
		pos_mirror.resize(cnt)
		for i in range(cnt):
			var item: Dictionary = list[i]
			var inst_world_pos: Vector2 = item["pos"]
			var inst_ps: float = float(item["pixel_scale"])
			var cdata: Color = item["custom_data"]
			var xform := Transform2D(0.0, Vector2(inst_ps, inst_ps), 0.0, inst_world_pos - band_origin_world)
			mm_m.set_instance_transform_2d(i, xform)
			mm_m.set_instance_color(i, item["color"])
			mm_m.set_instance_custom_data(i, cdata)
			if mm_s != null:
				mm_s.set_instance_transform_2d(i, xform)
				mm_s.set_instance_custom_data(i, cdata)
			cdata_mirror[i] = cdata
			pos_mirror[i] = inst_world_pos
		band["band_origin"] = band_origin_world
		band["count"] = cnt
		band["custom_data"] = cdata_mirror
		band["positions"] = pos_mirror
		mmi_m.z_index = -1 if y_band_height <= 0 else 0

	batch["free_pool"] = free_pool
	_update_swarm_band_transforms(_last_snapped_origin, sh_group_gpos, eff_scale, 1)


func _update_swarm_band_transforms(
	snapped_origin: Vector2,
	sh_group_gpos: Vector2,
	eff_scale: float,
	adaptive_stride: int
) -> void:
	var inv_s: float = 1.0 / maxf(0.05, eff_scale)
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		if zoom_adaptive_z_stride:
			var main_mat: ShaderMaterial = batch.get("main_material", null)
			var sh_mat: ShaderMaterial = batch.get("shadow_material", null)
			if main_mat != null:
				main_mat.set_shader_parameter("z_stride", adaptive_stride)
			if sh_mat != null:
				sh_mat.set_shader_parameter("z_stride", adaptive_stride)
		var bands: Dictionary = batch["bands"]
		for bk in bands.keys():
			var band: Dictionary = bands[bk]
			var band_origin_world: Vector2 = band["band_origin"]
			var mmi_main: MultiMeshInstance2D = band.get("mmi_main", null)
			if mmi_main != null and is_instance_valid(mmi_main):
				mmi_main.z_index = -1 if y_band_height <= 0 else 0
				mmi_main.transform = Transform2D(
					0.0,
					Vector2(inv_s, inv_s),
					0.0,
					(band_origin_world - snapped_origin) * inv_s
				)
			var mmi_shadow: MultiMeshInstance2D = band.get("mmi_shadow", null)
			if mmi_shadow != null and is_instance_valid(mmi_shadow):
				mmi_shadow.transform = Transform2D(0.0, band_origin_world - sh_group_gpos)


func get_swarm_draw_call_count(swarm_key: String = "") -> int:
	var total: int = 0
	for sk in _swarm_batches.keys():
		if not swarm_key.is_empty() and str(sk) != swarm_key:
			continue
		var bands: Dictionary = _swarm_batches[sk]["bands"]
		for bk in bands.keys():
			var b: Dictionary = bands[bk]
			if int(b.get("count", 0)) > 0 and b.get("mmi_main", null) != null:
				total += 1
	return total


func _free_swarm_band(band: Dictionary, _immediate: bool = true) -> void:
	for k in ["mmi_main", "mmi_shadow"]:
		var node: Node = band.get(k, null)
		if node != null and is_instance_valid(node):
			var p: Node = node.get_parent()
			if p != null:
				p.remove_child(node)
			node.free()


func clear_swarm_batch(swarm_key: String = "") -> void:
	if swarm_key.is_empty():
		_clear_all_swarm_batches(true)
		return
	if not _swarm_batches.has(swarm_key):
		return
	var batch: Dictionary = _swarm_batches[swarm_key]
	var bands: Dictionary = batch["bands"]
	for bk in bands.keys():
		_free_swarm_band(bands[bk], true)
	bands.clear()
	var free_pool: Array = batch.get("free_pool", [])
	for fb in free_pool:
		_free_swarm_band(fb, true)
	free_pool.clear()
	_swarm_batches.erase(swarm_key)


func _clear_all_swarm_batches(_immediate: bool = true) -> void:
	for sk in _swarm_batches.keys():
		var batch: Dictionary = _swarm_batches[sk]
		var bands: Dictionary = batch["bands"]
		for bk in bands.keys():
			_free_swarm_band(bands[bk], true)
		bands.clear()
		var free_pool: Array = batch.get("free_pool", [])
		for fb in free_pool:
			_free_swarm_band(fb, true)
		free_pool.clear()
	_swarm_batches.clear()
