@tool
class_name VoxelEnvironmentModule
extends Node

## VoxelStack Studio v1.3 — Opt-In Living-World Environment Module (`var env = rig.enable_environment(cfg)`)
##
## Isolates ALL optional Phase 5 GPU simulation & rendering systems cleanly outside `VoxelViewportRig.gd`
## so `LLM_CONTRACT.md` stays <= 150 lines and zero cost is paid when disabled:
## - Stage 1 (Phase 5B): Dual-resolution toroidal compute (`1024² @ 1:1 RGBA8 env_surf` = 8 MB +
##   `512² @ 2 vox RG16F env_wave` = 2 MB) sharing an even-2 toroidal origin, dimensionless Velocity-Verlet
##   (`ALPHA = 0.36 <= 0.42`), fixed `1/60 s` substep accumulator (max 2/frame, `consume_splashes` on substep 0).
## - Stage 2 (Phase 5C): `0-Frame` `WaterReflectionViewport` (Index 0, `WATER_REFLECTION_LAYER_MASK = 4`,
##   `alloc_sz` texel-snap parity, `det = +1` mirror camera), strictly opaque `water_pixel.gdshader` +
##   Layer-2 `WaterEntityIDMirror`, terrain-aligned `80×80` `grass_shell.gdshader`, `1-DC` `2,048` GPU
##   ballistic voxel cubes (`64×32 RGBA32F Texture2DRD` + pre-dispatch zeroed `SplashRingSSBO`).
## - Stage 3 (Phase 5D): `VoxelDebrisRig` (`6-DOF` detached `.vsvox` parts with Persistent Battlefield Memory).

const SURF_SIZE := 1024
const WAVE_SIZE := 512
const MAX_EMITTERS := 256
const MAX_SPLASHES := 512
const FIXED_STEP_SEC := 1.0 / 60.0
const MAX_SUBSTEPS := 2
const WAVE_ALPHA := 0.36
const WAVE_DAMP := 0.988
const WAVE_SPONGE_TX := 16.0

var rig: Control = null
var terrain: MeshInstance3D = null

var water_enabled: bool = false
var water_reflections_enabled: bool = false
var water_level_z: float = -999.0
var grass_enabled: bool = false
var grass_density: float = 0.65
var grass_wind_dir: Vector2 = Vector2(1.0, 0.3)
var grass_occludes_outline: bool = false
var particles_enabled: bool = false
var water_bbox_xy: Rect2 = Rect2(-512.0, -512.0, 1024.0, 1024.0)

var _rd: RenderingDevice = null
var _rd_ready: bool = false
var _cleaned_up: bool = false
var _nearest_sampler: RID = RID()
var _shd_surf: RID = RID()
var _pip_surf: RID = RID()
var _shd_wave: RID = RID()
var _pip_wave: RID = RID()
var _fallback_terr_rd: RID = RID()

var _surf_rd: Array[RID] = [RID(), RID()]
var _wave_rd: Array[RID] = [RID(), RID()]
var _surf_idx: int = 0
var _wave_idx: int = 0
var _surf_wrapper: Texture2DRD = null
var _wave_wrapper: Texture2DRD = null
var _emitter_ssbo: RID = RID()
var _splash_ssbo: RID = RID()

var _pending_emitters: Array[Dictionary] = []
var _toroidal_origin: Vector2i = Vector2i(-512, -512)
var _prev_toroidal_origin: Vector2i = Vector2i(-512, -512)
var _needs_reset: bool = true
var _sim_accum_sec: float = 0.0
var _sim_time_sec: float = 0.0
var _tick_idx: int = 0
var _env_sleeping: bool = false

# Stage 2/3 handles (populated when enabled in Stage 2/3)
var water_reflection_viewport: SubViewport = null
var water_reflection_camera: Camera3D = null
var _dc_water: int = 0
var _dc_water_refl: int = 0
var _dc_grass: int = 0
var _dc_particles: int = 0
var _last_substeps: int = 0
var _last_emitters_pushed: int = 0


func setup(p_rig: Control, cfg: Dictionary = {}) -> void:
	rig = p_rig
	terrain = rig._terrain if rig != null else null
	_rd = RenderingServer.get_rendering_device()

	if cfg.has("water_level_z"):
		water_level_z = float(cfg["water_level_z"])
		water_enabled = water_level_z > -900.0
	elif bool(cfg.get("water", false)):
		water_level_z = 0.0
		water_enabled = true
	water_reflections_enabled = bool(cfg.get("water_reflections", water_enabled))
	grass_enabled = bool(cfg.get("grass", false))
	grass_density = float(cfg.get("grass_density", 0.65))
	grass_wind_dir = cfg.get("grass_wind_dir", Vector2(1.0, 0.3))
	grass_occludes_outline = bool(cfg.get("grass_occludes_outline", false))
	particles_enabled = bool(cfg.get("particles", false))
	if cfg.has("water_bbox_xy"):
		water_bbox_xy = cfg["water_bbox_xy"]

	if terrain != null and water_enabled and terrain.has_method("set_water_level"):
		if absf(float(terrain.get("water_level_z")) - water_level_z) > 1e-4:
			terrain.call("set_water_level", water_level_z)

	if _rd != null:
		var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
		_surf_wrapper = Texture2DRD.new()
		_wave_wrapper = Texture2DRD.new()
		RenderingServer.call_on_render_thread(_init_rd_resources.bind(base_dir.path_join("rd")))


func _exit_tree() -> void:
	cleanup()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		cleanup()


func cleanup() -> void:
	if _cleaned_up:
		return
	_cleaned_up = true
	_rd_ready = false
	if _surf_wrapper != null:
		_surf_wrapper.texture_rd_rid = RID()
	if _wave_wrapper != null:
		_wave_wrapper.texture_rd_rid = RID()
	if _rd != null:
		var rids: Array[RID] = [
			_pip_surf, _shd_surf, _pip_wave, _shd_wave, _nearest_sampler,
			_surf_rd[0], _surf_rd[1], _wave_rd[0], _wave_rd[1],
			_emitter_ssbo, _splash_ssbo, _fallback_terr_rd,
		]
		_pip_surf = RID(); _shd_surf = RID(); _pip_wave = RID(); _shd_wave = RID()
		_nearest_sampler = RID(); _emitter_ssbo = RID(); _splash_ssbo = RID(); _fallback_terr_rd = RID()
		_surf_rd = [RID(), RID()]; _wave_rd = [RID(), RID()]
		RenderingServer.call_on_render_thread(_free_rids_rt.bind(_rd, rids))


static func _free_rids_rt(rd: RenderingDevice, rids: Array[RID]) -> void:
	if rd == null:
		return
	for r in rids:
		if r.is_valid():
			rd.free_rid(r)


func _compile_compute_rt(path: String) -> Array:
	if not FileAccess.file_exists(path):
		push_error("[VoxelEnvironmentModule] Missing GLSL file: %s" % path)
		return [RID(), RID()]
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = FileAccess.get_file_as_string(path)
	var spv: RDShaderSPIRV = _rd.shader_compile_spirv_from_source(src)
	if not spv.compile_error_compute.is_empty():
		push_error("[VoxelEnvironmentModule] GLSL error (%s):\n%s" % [path, spv.compile_error_compute])
		return [RID(), RID()]
	var shd: RID = _rd.shader_create_from_spirv(spv)
	var pip: RID = _rd.compute_pipeline_create(shd)
	return [shd, pip]


func _init_rd_resources(rd_dir: String) -> void:
	if _rd == null or _cleaned_up:
		return
	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_nearest_sampler = _rd.sampler_create(ss)

	var ps: Array = _compile_compute_rt(rd_dir.path_join("voxel_env_surf.glsl"))
	_shd_surf = ps[0]; _pip_surf = ps[1]
	var pw: Array = _compile_compute_rt(rd_dir.path_join("voxel_env_wave.glsl"))
	_shd_wave = pw[0]; _pip_wave = pw[1]

	# 1x1 RG32F fallback so bindings are 100% valid even before terrain attaches!
	var tf_fb := RDTextureFormat.new()
	tf_fb.width = 1; tf_fb.height = 1
	tf_fb.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
	tf_fb.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	var fb_bytes := PackedFloat32Array([0.0, 0.0]).to_byte_array()
	_fallback_terr_rd = _rd.texture_create(tf_fb, RDTextureView.new(), [fb_bytes])

	# Ping-pong 1024^2 RGBA8_UNORM env_surf (8 MB VRAM total)
	var tf_surf := RDTextureFormat.new()
	tf_surf.width = SURF_SIZE; tf_surf.height = SURF_SIZE
	tf_surf.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	tf_surf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	for i in range(2):
		_surf_rd[i] = _rd.texture_create(tf_surf, RDTextureView.new())
		_rd.texture_clear(_surf_rd[i], Color(0.5, 0.5, 0.0, 0.0), 0, 1, 0, 1)

	# Ping-pong 512^2 RG16F env_wave (2 MB VRAM total)
	var tf_wave := RDTextureFormat.new()
	tf_wave.width = WAVE_SIZE; tf_wave.height = WAVE_SIZE
	tf_wave.format = RenderingDevice.DATA_FORMAT_R16G16_SFLOAT
	tf_wave.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	for i in range(2):
		_wave_rd[i] = _rd.texture_create(tf_wave, RDTextureView.new())
		_rd.texture_clear(_wave_rd[i], Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)

	_surf_wrapper.texture_rd_rid = _surf_rd[0]
	_wave_wrapper.texture_rd_rid = _wave_rd[0]

	var em_buf := PackedByteArray(); em_buf.resize(16 + MAX_EMITTERS * 48)
	_emitter_ssbo = _rd.storage_buffer_create(em_buf.size(), em_buf)

	var sp_hdr := StreamPeerBuffer.new()
	sp_hdr.put_u32(0); sp_hdr.put_u32(MAX_SPLASHES); sp_hdr.put_u32(0); sp_hdr.put_u32(0)
	var sp_buf: PackedByteArray = sp_hdr.data_array
	sp_buf.resize(16 + MAX_SPLASHES * 16)
	_splash_ssbo = _rd.storage_buffer_create(sp_buf.size(), sp_buf)
	_rd_ready = true


func is_rd_ready() -> bool:
	return _rd != null and _rd_ready and _surf_wrapper != null and _surf_wrapper.texture_rd_rid.is_valid()


func get_env_surf_texture() -> Texture2DRD:
	return _surf_wrapper if is_rd_ready() else null


func get_env_wave_texture() -> Texture2DRD:
	return _wave_wrapper if is_rd_ready() else null


func get_toroidal_origin() -> Vector2i:
	return _toroidal_origin


func set_water_config(level_z: float, enable_reflections: bool = true) -> void:
	water_level_z = level_z
	water_enabled = level_z > -900.0
	water_reflections_enabled = enable_reflections and water_enabled
	if terrain != null and terrain.has_method("set_water_level"):
		terrain.call("set_water_level", water_level_z)
	_needs_reset = true


func set_grass_config(enabled: bool, density: float = 0.65, wind_dir: Vector2 = Vector2(1.0, 0.3), occludes_outline: bool = false) -> void:
	grass_enabled = enabled
	grass_density = density
	grass_wind_dir = wind_dir
	grass_occludes_outline = occludes_outline


## Queue a dynamic world emitter for the next compute step:
## `type`: 0 = tank treads/grass crush, 1 = ship/amphibious wake, 2 = helicopter downwash, 3 = explosion/crater.
func push_emitter(emitter: Dictionary) -> void:
	if _pending_emitters.size() < MAX_EMITTERS:
		_pending_emitters.append(emitter)


## Stamp a crater into `HeightMapTerrain` (GPU RG32F <0.05 ms) AND emit a 1:1 `env_surf` rim/scorch/wave burst!
func stamp_crater(world_xy: Vector2, radius: float, depth: float, rim_height: float = 1.5) -> Dictionary:
	var res := {"vertex_deformed": false, "breached_water": false, "dirty_rect": Rect2i()}
	if terrain != null and terrain.has_method("stamp_crater"):
		res = terrain.call("stamp_crater", world_xy, radius, depth, rim_height)
	push_emitter({
		"pos_vs": Vector3(world_xy.x, world_xy.y, terrain.sample_height(world_xy.x, world_xy.y) if terrain != null else 0.0),
		"radius": maxf(3.0, radius),
		"dir_xy": Vector2.ZERO,
		"strength": clampf(depth / 6.0, 0.4, 2.0),
		"type": 3,
		"scorch": 1.0,
	})
	return res


## Shared even-2 toroidal origin locks `1024^2 @ 1:1 env_surf` and `512^2 @ 2 vox env_wave` 2x2 bit-for-bit!
static func snap_even_origin(center_xy: Vector2) -> Vector2i:
	var ox: int = int(floor((center_xy.x - float(SURF_SIZE) * 0.5) * 0.5)) * 2
	var oy: int = int(floor((center_xy.y - float(SURF_SIZE) * 0.5) * 0.5)) * 2
	return Vector2i(ox, oy)


func _pack_emitters_bytes(emitters: Array[Dictionary]) -> PackedByteArray:
	var cnt: int = mini(emitters.size(), MAX_EMITTERS)
	var sp := StreamPeerBuffer.new()
	sp.put_u32(cnt); sp.put_u32(0); sp.put_u32(0); sp.put_u32(0)
	for i in range(cnt):
		var em: Dictionary = emitters[i]
		var p: Vector3 = em.get("pos_vs", Vector3.ZERO)
		var r: float = maxf(1.0, float(em.get("radius", 12.0)))
		var d: Vector2 = em.get("dir_xy", Vector2.ZERO)
		var s: float = float(em.get("strength", 1.0))
		var t: float = float(em.get("type", 0))
		var htw: float = float(em.get("half_track_w", 9.0))
		var sc: float = float(em.get("scorch", 0.9))
		sp.put_float(p.x); sp.put_float(p.y); sp.put_float(p.z); sp.put_float(r)
		sp.put_float(d.x); sp.put_float(d.y); sp.put_float(s); sp.put_float(t)
		sp.put_float(htw); sp.put_float(sc); sp.put_float(1.0); sp.put_float(0.0)
	return sp.data_array


func step_frame(center_vs: Vector3, dt_sec: float, icon_melt_u: float = 0.0) -> void:
	if rig != null and rig._terrain != null:
		terrain = rig._terrain
	_env_sleeping = icon_melt_u >= 0.5
	_sim_time_sec += maxf(0.0, dt_sec)

	var new_orig: Vector2i = snap_even_origin(Vector2(center_vs.x, center_vs.y))
	_prev_toroidal_origin = _toroidal_origin
	_toroidal_origin = new_orig

	# Fixed 1/60s accumulator (max 2 substeps/frame -> cross-FPS deterministic Velocity-Verlet!)
	_sim_accum_sec = minf(_sim_accum_sec + maxf(0.0, dt_sec), FIXED_STEP_SEC * float(MAX_SUBSTEPS))
	var substeps: int = 0
	while _sim_accum_sec >= FIXED_STEP_SEC - 1e-6 and substeps < MAX_SUBSTEPS:
		_sim_accum_sec = maxf(0.0, _sim_accum_sec - FIXED_STEP_SEC)
		substeps += 1
	if _needs_reset and substeps == 0:
		substeps = 1
	_last_substeps = substeps

	var em_snap: Array[Dictionary] = _pending_emitters.duplicate()
	_pending_emitters.clear()
	_last_emitters_pushed = em_snap.size()

	if _env_sleeping or substeps == 0 or _rd == null or _cleaned_up:
		_dc_water = 0; _dc_water_refl = 0; _dc_grass = 0; _dc_particles = 0
		return

	var em_bytes: PackedByteArray = _pack_emitters_bytes(em_snap)
	var t_info: Dictionary = terrain.get_terrain_grid_info() if (terrain != null and terrain.has_method("get_terrain_grid_info")) else {}
	var has_t: bool = not t_info.is_empty()
	var t_rd: RID = terrain.get_height_rd_rid() if (terrain != null and terrain.has_method("get_height_rd_rid")) else RID()
	var orig_cur: Vector2i = _toroidal_origin
	var orig_prev: Vector2i = _prev_toroidal_origin
	var do_reset: bool = _needs_reset
	_needs_reset = false
	var start_tick: int = _tick_idx
	_tick_idx += substeps

	RenderingServer.call_on_render_thread(
		_dispatch_env_rt.bind(substeps, start_tick, orig_cur, orig_prev, do_reset, em_bytes, t_rd, has_t, t_info, water_level_z)
	)


func _dispatch_env_rt(
	substeps: int,
	start_tick: int,
	orig_cur: Vector2i,
	orig_prev: Vector2i,
	do_reset: bool,
	em_bytes: PackedByteArray,
	t_rd: RID,
	has_t: bool,
	t_info: Dictionary,
	w_level_z: float
) -> void:
	if _rd == null or _cleaned_up or not _rd_ready:
		return
	if not _pip_surf.is_valid() or not _pip_wave.is_valid():
		return

	var use_t_rd: RID = t_rd if (has_t and t_rd.is_valid() and _rd.texture_is_valid(t_rd)) else _fallback_terr_rd
	var has_t_f: float = 1.0 if (has_t and t_rd.is_valid() and _rd.texture_is_valid(t_rd)) else 0.0
	var hw: float = float(t_info.get("world_half_w", 512.0))
	var hd: float = float(t_info.get("world_half_d", 512.0))
	var inv_c: float = 1.0 / maxf(1e-4, float(t_info.get("cell_size", 8.0)))
	var gw_m1: int = int(t_info.get("grid_w", 129)) - 1
	var gd_m1: int = int(t_info.get("grid_d", 129)) - 1

	if em_bytes.size() > 0:
		_rd.buffer_update(_emitter_ssbo, 0, em_bytes.size(), em_bytes)

	var gx_s: int = SURF_SIZE / 8
	var gx_w: int = WAVE_SIZE / 8

	for step_i in range(substeps):
		var s_in: int = _surf_idx
		var s_out: int = 1 - _surf_idx
		var w_in: int = _wave_idx
		var w_out: int = 1 - _wave_idx
		var step_prev: Vector2i = orig_prev if step_i == 0 else orig_cur
		var step_reset: bool = do_reset and step_i == 0

		# 1. Dispatch 1024^2 @ 1:1 Surface Field (`voxel_env_surf.glsl`)
		var us0 := RDUniform.new(); us0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; us0.binding = 0; us0.add_id(_nearest_sampler); us0.add_id(use_t_rd)
		var us1 := RDUniform.new(); us1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; us1.binding = 1; us1.add_id(_surf_rd[s_in])
		var us2 := RDUniform.new(); us2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; us2.binding = 2; us2.add_id(_surf_rd[s_out])
		var us3 := RDUniform.new(); us3.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; us3.binding = 3; us3.add_id(_emitter_ssbo)
		var uset_s: RID = _rd.uniform_set_create([us0, us1, us2, us3], _shd_surf, 0)
		if uset_s.is_valid():
			var sp_s := StreamPeerBuffer.new()
			sp_s.put_32(orig_cur.x); sp_s.put_32(orig_cur.y); sp_s.put_32(step_prev.x); sp_s.put_32(step_prev.y)
			sp_s.put_32(SURF_SIZE); sp_s.put_32(start_tick + step_i); sp_s.put_32(gw_m1); sp_s.put_32(gd_m1)
			sp_s.put_float(hw); sp_s.put_float(hd); sp_s.put_float(inv_c); sp_s.put_float(w_level_z)
			sp_s.put_float(has_t_f); sp_s.put_float(1.0 if step_reset else 0.0); sp_s.put_float(0.0); sp_s.put_float(0.0)
			var pc_s: PackedByteArray = sp_s.data_array
			var cl_s: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl_s, _pip_surf)
			_rd.compute_list_bind_uniform_set(cl_s, uset_s, 0)
			_rd.compute_list_set_push_constant(cl_s, pc_s, pc_s.size())
			_rd.compute_list_dispatch(cl_s, gx_s, gx_s, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset_s):
				_rd.free_rid(uset_s)

		# 2. Dispatch 512^2 @ 2 vox Wave PDE (`voxel_env_wave.glsl`, reading freshly updated `_surf_rd[s_out]`)
		var uw0 := RDUniform.new(); uw0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; uw0.binding = 0; uw0.add_id(_nearest_sampler); uw0.add_id(use_t_rd)
		var uw1 := RDUniform.new(); uw1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uw1.binding = 1; uw1.add_id(_surf_rd[s_out])
		var uw2 := RDUniform.new(); uw2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uw2.binding = 2; uw2.add_id(_wave_rd[w_in])
		var uw3 := RDUniform.new(); uw3.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uw3.binding = 3; uw3.add_id(_wave_rd[w_out])
		var uw4 := RDUniform.new(); uw4.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; uw4.binding = 4; uw4.add_id(_emitter_ssbo)
		var uw5 := RDUniform.new(); uw5.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; uw5.binding = 5; uw5.add_id(_splash_ssbo)
		var uset_w: RID = _rd.uniform_set_create([uw0, uw1, uw2, uw3, uw4, uw5], _shd_wave, 0)
		if uset_w.is_valid():
			var flag_bits: int = (1 if has_t_f > 0.5 else 0) | (2 if step_reset else 0)
			var consume_sp: int = 1 if step_i == 0 else 0
			var sp_w := StreamPeerBuffer.new()
			sp_w.put_32(orig_cur.x); sp_w.put_32(orig_cur.y); sp_w.put_32(step_prev.x); sp_w.put_32(step_prev.y)
			sp_w.put_32(WAVE_SIZE); sp_w.put_32(consume_sp); sp_w.put_32(gw_m1); sp_w.put_32(gd_m1)
			sp_w.put_float(hw); sp_w.put_float(hd); sp_w.put_float(inv_c); sp_w.put_float(w_level_z)
			sp_w.put_float(WAVE_ALPHA); sp_w.put_float(WAVE_DAMP); sp_w.put_float(WAVE_SPONGE_TX); sp_w.put_float(float(flag_bits))
			var pc_w: PackedByteArray = sp_w.data_array
			var cl_w: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl_w, _pip_wave)
			_rd.compute_list_bind_uniform_set(cl_w, uset_w, 0)
			_rd.compute_list_set_push_constant(cl_w, pc_w, pc_w.size())
			_rd.compute_list_dispatch(cl_w, gx_w, gx_w, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset_w):
				_rd.free_rid(uset_w)

		_surf_idx = s_out
		_wave_idx = w_out

	_surf_wrapper.texture_rd_rid = _surf_rd[_surf_idx]
	_wave_wrapper.texture_rd_rid = _wave_rd[_wave_idx]


func sync_terrain_env_uniforms(mat: ShaderMaterial) -> void:
	if mat == null:
		return
	var ready: bool = is_rd_ready()
	mat.set_shader_parameter("env_surf_enabled", ready)
	mat.set_shader_parameter("env_time_sec", _sim_time_sec)
	mat.set_shader_parameter("env_window_params", Vector4(
		float(_toroidal_origin.x), float(_toroidal_origin.y), float(SURF_SIZE), water_level_z
	))
	if ready:
		mat.set_shader_parameter("env_surf_tex", _surf_wrapper)


func get_active_draw_calls() -> int:
	if _env_sleeping:
		return 0
	return _dc_water + _dc_water_refl + _dc_grass + _dc_particles


func get_telemetry() -> Dictionary:
	return {
		"rd_ready": is_rd_ready(),
		"sleeping_9_9": _env_sleeping,
		"water_enabled": water_enabled,
		"water_level_z": water_level_z,
		"grass_enabled": grass_enabled,
		"particles_enabled": particles_enabled,
		"toroidal_origin": _toroidal_origin,
		"tick_idx": _tick_idx,
		"substeps": _last_substeps,
		"emitters_pushed": _last_emitters_pushed,
		"dc_water": _dc_water,
		"dc_water_refl": _dc_water_refl,
		"dc_grass": _dc_grass,
		"dc_particles": _dc_particles,
		"draw_calls_env": get_active_draw_calls(),
	}
