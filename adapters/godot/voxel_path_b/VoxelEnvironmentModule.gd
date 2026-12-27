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
## - Stage 2 (Phase 5C): `0-Frame` `WaterReflectionViewport` (Index 0 via `move_child(..., 0)`,
##   `WATER_REFLECTION_LAYER_MASK = 4`, `alloc_sz` texel-snap parity, `det = +1` mirror camera), strictly
##   opaque `water_pixel.gdshader` + Layer-2 `WaterEntityIDMirror`, terrain-aligned `80×80` `grass_shell.gdshader`,
##   `1-DC` `2,048` GPU ballistic voxel cubes (`64×32 RGBA32F Texture2DRD` + pre-dispatch zeroed `SplashRingSSBO`).
## - Stage 3 (Phase 5D): `VoxelDebrisRig` (`6-DOF` detached `.vsvox` parts with Persistent Battlefield Memory).

const _VoxelWorldBatch3D := preload("VoxelWorldBatch3D.gd")
const _VoxelDebrisRig := preload("VoxelDebrisRig.gd")

const SURF_SIZE := 1024
const WAVE_SIZE := 512
const MAX_EMITTERS := 256
const MAX_SPLASHES := 512
const MAX_PARTICLES := 2048
const MAX_SPAWN_PER_FRAME := 128
const GRASS_CELLS := 80
const GRASS_CELL_SIZE := 8.0
const FIXED_STEP_SEC := 1.0 / 60.0
const MAX_SUBSTEPS := 3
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

# Stage 1 & 2 RD Compute handles
var _rd: RenderingDevice = null
var _rd_ready: bool = false
var _cleaned_up: bool = false
var _nearest_sampler: RID = RID()
var _shd_surf: RID = RID()
var _pip_surf: RID = RID()
var _shd_wave: RID = RID()
var _pip_wave: RID = RID()
var _shd_part: RID = RID()
var _pip_part: RID = RID()
var _fallback_terr_rd: RID = RID()

var _surf_rd: Array[RID] = [RID(), RID()]
var _wave_rd: Array[RID] = [RID(), RID()]
var _surf_idx: int = 0
var _wave_idx: int = 0
var _surf_wrapper: Texture2DRD = null
var _wave_wrapper: Texture2DRD = null
var _part_pos_rd: RID = RID()
var _part_vel_rd: RID = RID()
var _part_pos_wrapper: Texture2DRD = null
var _part_vel_wrapper: Texture2DRD = null
var _emitter_ssbo: RID = RID()
var _splash_ssbo: RID = RID()
var _spawn_ssbo: RID = RID()

var _pending_impulses: Array[Dictionary] = []
var _frame_continuous: Array[Dictionary] = []
var _active_continuous: Array[Dictionary] = []
var _last_cont_phys_frame: int = -1
var _pending_spawns: Array[Dictionary] = []
var _spawn_cursor: int = 0
var _active_particle_ttl: float = 0.0
var _toroidal_origin: Vector2i = Vector2i(-512, -512)
var _prev_toroidal_origin: Vector2i = Vector2i(-512, -512)
var _needs_reset: bool = true
var _sim_accum_sec: float = 0.0
var _sim_time_sec: float = 0.0
var _tick_idx: int = 0
var _env_sleeping: bool = false
var _debris_stepped_this_frame: bool = false
var total_sim_ticks: int = 0
var total_impulse_dispatches: int = 0
var total_continuous_dispatches: int = 0
var gpu_profiling_enabled: bool = false
var _last_env_compute_gpu_ms: float = 0.0


func get_last_gpu_time_ms() -> float:
	return _last_env_compute_gpu_ms

# Stage 2 Scene Nodes (Water, 8/9 Reflections, 80x80 Grass, 1-DC GPU Particles)
var water_reflection_viewport: SubViewport = null
var water_reflection_camera: Camera3D = null
var water_mesh_inst: MeshInstance3D = null
var water_id_mirror: MeshInstance3D = null
var _water_mat: ShaderMaterial = null
var _water_id_mat: ShaderMaterial = null

var grass_mmi: MultiMeshInstance3D = null
var grass_id_mirror: MultiMeshInstance3D = null
var _grass_mat: ShaderMaterial = null
var _grass_id_mat: ShaderMaterial = null

var particle_mmi: MultiMeshInstance3D = null
var _particle_mat: ShaderMaterial = null

var _dc_water: int = 0
var _dc_water_refl: int = 0
var _refl_cleared_once: bool = false
var _dc_grass: int = 0
var _dc_particles: int = 0
var _last_substeps: int = 0
var _last_emitters_pushed: int = 0
var _rng := RandomNumberGenerator.new()
var debris_rig: RefCounted = null


func setup(p_rig: Control, cfg: Dictionary = {}) -> void:
	rig = p_rig
	terrain = rig._terrain if rig != null else null
	_rd = RenderingServer.get_rendering_device()
	_rng.seed = 20261224
	debris_rig = _VoxelDebrisRig.new()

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
	particles_enabled = bool(cfg.get("particles", true))
	if cfg.has("water_bbox_xy"):
		water_bbox_xy = cfg["water_bbox_xy"]
	elif terrain != null:
		var hw_t: float = float(terrain.get("world_half_w"))
		var hd_t: float = float(terrain.get("world_half_d"))
		if hw_t > 1.0 and hd_t > 1.0:
			water_bbox_xy = Rect2(-hw_t, -hd_t, hw_t * 2.0, hd_t * 2.0)

	if terrain != null and water_enabled and terrain.has_method("set_water_level"):
		if absf(float(terrain.get("water_level_z")) - water_level_z) > 1e-4:
			terrain.call("set_water_level", water_level_z)

	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	if _rd != null:
		_surf_wrapper = Texture2DRD.new()
		_wave_wrapper = Texture2DRD.new()
		_part_pos_wrapper = Texture2DRD.new()
		_part_vel_wrapper = Texture2DRD.new()
		RenderingServer.call_on_render_thread(_init_rd_resources.bind(base_dir.path_join("rd")))

	_ensure_scene_nodes(base_dir)


func _ensure_scene_nodes(base_dir: String) -> void:
	if rig == null or rig.main_viewport == null:
		return
	var rev_z: bool = _VoxelWorldBatch3D.detect_reversed_z()

	# 1. WaterReflectionViewport placed STRICTLY at index 0 BEFORE EntityIDViewport & main_viewport -> 0-Frame Lag!
	if water_reflection_viewport == null and rig._viewport_holder != null:
		water_reflection_viewport = SubViewport.new()
		water_reflection_viewport.name = "WaterReflectionViewport"
		water_reflection_viewport.size = rig.main_viewport.size
		water_reflection_viewport.world_3d = rig._shared_world
		water_reflection_viewport.use_hdr_2d = false
		water_reflection_viewport.transparent_bg = true
		water_reflection_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS if (water_enabled and water_reflections_enabled) else SubViewport.UPDATE_DISABLED
		water_reflection_viewport.msaa_3d = Viewport.MSAA_DISABLED
		water_reflection_viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
		rig._viewport_holder.add_child(water_reflection_viewport)
		rig._viewport_holder.move_child(water_reflection_viewport, 0) # CRITICAL: index 0 ALWAYS!

		var wenv := Environment.new()
		wenv.background_mode = Environment.BG_COLOR
		wenv.background_color = Color(0.0, 0.0, 0.0, 0.0)
		wenv.tonemap_mode = Environment.TONE_MAPPER_LINEAR

		water_reflection_camera = Camera3D.new()
		water_reflection_camera.name = "WaterMirrorOrthoCam"
		water_reflection_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
		water_reflection_camera.keep_aspect = Camera3D.KEEP_HEIGHT
		water_reflection_camera.size = rig.main_camera.size if rig.main_camera != null else 270.0
		water_reflection_camera.near = 1.0
		water_reflection_camera.far = 2048.0
		water_reflection_camera.cull_mask = _VoxelWorldBatch3D.WATER_REFLECTION_LAYER_MASK # Visual Layer 3 (bit 2 = 4)
		water_reflection_camera.environment = wenv
		water_reflection_camera.current = true
		water_reflection_viewport.add_child(water_reflection_camera)

	# 2. Strictly Opaque WaterPlane (Layer 1) + Layer-2 WaterEntityIDMirror (0 Underwater Ghost Outline!)
	if water_mesh_inst == null:
		var w_shd: Shader = _VoxelWorldBatch3D._load_shader_safe(base_dir.path_join("water_pixel.gdshader"))
		var w_plane := PlaneMesh.new()
		w_plane.size = Vector2(2048.0, 2048.0)
		w_plane.subdivide_width = 1
		w_plane.subdivide_depth = 1

		_water_mat = ShaderMaterial.new()
		_water_mat.shader = w_shd
		_water_mat.set_shader_parameter("entity_id_pass", false)
		if water_reflection_viewport != null:
			_water_mat.set_shader_parameter("water_reflection_tex", water_reflection_viewport.get_texture())

		_water_id_mat = ShaderMaterial.new()
		_water_id_mat.shader = w_shd
		_water_id_mat.set_shader_parameter("entity_id_pass", true)

		water_mesh_inst = MeshInstance3D.new()
		water_mesh_inst.name = "VoxelWaterPlane"
		water_mesh_inst.mesh = w_plane
		water_mesh_inst.layers = _VoxelWorldBatch3D.MAIN_SCENE_LAYER_MASK
		water_mesh_inst.material_override = _water_mat
		water_mesh_inst.custom_aabb = AABB(Vector3(-2048.0, -64.0, -2048.0), Vector3(4096.0, 256.0, 4096.0))
		water_mesh_inst.visible = water_enabled
		rig.main_viewport.add_child(water_mesh_inst)

		water_id_mirror = MeshInstance3D.new()
		water_id_mirror.name = "VoxelWaterEntityIDMirror"
		water_id_mirror.mesh = w_plane
		water_id_mirror.layers = _VoxelWorldBatch3D.ENTITY_ID_LAYER_MASK
		water_id_mirror.material_override = _water_id_mat
		water_id_mirror.custom_aabb = water_mesh_inst.custom_aabb
		water_id_mirror.visible = water_enabled
		rig.main_viewport.add_child(water_id_mirror)

	# 3. 1-DC Terrain-Aligned 80x80 Indexed Grass Shell Batch (4 Shells, EntityID == 0!)
	if grass_mmi == null:
		var g_shd: Shader = _VoxelWorldBatch3D._load_shader_safe(base_dir.path_join("grass_shell.gdshader"))
		var g_mesh: ArrayMesh = _build_indexed_grid_mesh(GRASS_CELLS, GRASS_CELL_SIZE)
		_grass_mat = ShaderMaterial.new()
		_grass_mat.shader = g_shd
		_grass_mat.set_shader_parameter("entity_id_pass", false)
		_grass_mat.set_shader_parameter("u_reversed_z", rev_z)
		_grass_mat.set_shader_parameter("depth_range", Vector2(-2048.0, 1023.0))

		var g_mm := MultiMesh.new()
		g_mm.transform_format = MultiMesh.TRANSFORM_3D
		g_mm.mesh = g_mesh
		g_mm.instance_count = 4
		g_mm.custom_aabb = AABB(Vector3(-1024.0, -64.0, -1024.0), Vector3(2048.0, 256.0, 2048.0))
		for k in range(4):
			g_mm.set_instance_transform(k, Transform3D.IDENTITY)

		grass_mmi = MultiMeshInstance3D.new()
		grass_mmi.name = "VoxelGrassShellBatch"
		grass_mmi.layers = _VoxelWorldBatch3D.MAIN_SCENE_LAYER_MASK
		grass_mmi.ignore_occlusion_culling = true
		grass_mmi.multimesh = g_mm
		grass_mmi.material_override = _grass_mat
		grass_mmi.visible = grass_enabled
		rig.main_viewport.add_child(grass_mmi)

		# Opt-in GrassEntityIDMirror ONLY when grass_occludes_outline == true
		_grass_id_mat = ShaderMaterial.new()
		_grass_id_mat.shader = g_shd
		_grass_id_mat.set_shader_parameter("entity_id_pass", true)
		_grass_id_mat.set_shader_parameter("u_reversed_z", rev_z)
		_grass_id_mat.set_shader_parameter("depth_range", Vector2(-2048.0, 1023.0))
		grass_id_mirror = MultiMeshInstance3D.new()
		grass_id_mirror.name = "VoxelGrassEntityIDMirror"
		grass_id_mirror.layers = _VoxelWorldBatch3D.ENTITY_ID_LAYER_MASK
		grass_id_mirror.ignore_occlusion_culling = true
		grass_id_mirror.multimesh = g_mm
		grass_id_mirror.material_override = _grass_id_mat
		grass_id_mirror.visible = grass_enabled and grass_occludes_outline
		rig.main_viewport.add_child(grass_id_mirror)

	# 4. 1-DC 2,048 GPU Ballistic Voxel Cube Batch (64x32 RGBA32F Texture2DRD, EntityID == 0!)
	if particle_mmi == null:
		var p_shd: Shader = _VoxelWorldBatch3D._load_shader_safe(base_dir.path_join("voxel_particle.gdshader"))
		var p_box := BoxMesh.new()
		p_box.size = Vector3.ONE
		_particle_mat = ShaderMaterial.new()
		_particle_mat.shader = p_shd
		_particle_mat.set_shader_parameter("particles_ready", false)
		p_box.material = _particle_mat

		var p_mm := MultiMesh.new()
		p_mm.transform_format = MultiMesh.TRANSFORM_3D
		p_mm.mesh = p_box
		p_mm.instance_count = MAX_PARTICLES
		p_mm.custom_aabb = AABB(Vector3(-4096.0, -512.0, -4096.0), Vector3(8192.0, 1024.0, 8192.0))
		for i in range(MAX_PARTICLES):
			p_mm.set_instance_transform(i, Transform3D.IDENTITY)

		particle_mmi = MultiMeshInstance3D.new()
		particle_mmi.name = "VoxelBallisticParticles"
		particle_mmi.layers = _VoxelWorldBatch3D.MAIN_SCENE_LAYER_MASK
		particle_mmi.ignore_occlusion_culling = true
		particle_mmi.multimesh = p_mm
		particle_mmi.visible = false
		rig.main_viewport.add_child(particle_mmi)


static func _build_indexed_grid_mesh(cells: int, cell_sz: float) -> ArrayMesh:
	var gw: int = cells + 1
	var half: float = float(cells) * cell_sz * 0.5
	var verts := PackedVector3Array(); verts.resize(gw * gw)
	var norms := PackedVector3Array(); norms.resize(gw * gw)
	for iy in range(gw):
		var wz: float = float(iy) * cell_sz - half
		for ix in range(gw):
			var wx: float = float(ix) * cell_sz - half
			var idx: int = iy * gw + ix
			verts[idx] = Vector3(wx, 0.0, wz)
			norms[idx] = Vector3(0.0, 1.0, 0.0)
	var indices := PackedInt32Array(); indices.resize(cells * cells * 6)
	var k: int = 0
	for iy in range(cells):
		var r0: int = iy * gw
		var r1: int = (iy + 1) * gw
		for ix in range(cells):
			indices[k + 0] = r0 + ix; indices[k + 1] = r0 + ix + 1; indices[k + 2] = r1 + ix + 1
			indices[k + 3] = r0 + ix; indices[k + 4] = r1 + ix + 1; indices[k + 5] = r1 + ix
			k += 6
	var arrays: Array = []; arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_INDEX] = indices
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return am


func _exit_tree() -> void:
	cleanup()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		cleanup()


var _rd_owned_rids: Array[RID] = []


func cleanup() -> void:
	if _cleaned_up:
		return
	_cleaned_up = true
	_rd_ready = false
	for w in [_surf_wrapper, _wave_wrapper, _part_pos_wrapper, _part_vel_wrapper]:
		if w != null:
			(w as Texture2DRD).texture_rd_rid = RID()
	if _rd != null:
		# Pass the live `_rd_owned_rids` array reference so FIFO render-thread cleanup frees
		# every RID created by `_init_rd_resources`, even if `cleanup()` runs before init finishes!
		_pip_surf = RID(); _shd_surf = RID(); _pip_wave = RID(); _shd_wave = RID()
		_pip_part = RID(); _shd_part = RID(); _nearest_sampler = RID()
		_part_pos_rd = RID(); _part_vel_rd = RID()
		_emitter_ssbo = RID(); _splash_ssbo = RID(); _spawn_ssbo = RID(); _fallback_terr_rd = RID()
		_surf_rd = [RID(), RID()]; _wave_rd = [RID(), RID()]
		RenderingServer.call_on_render_thread(_free_rids_rt.bind(_rd, _rd_owned_rids))


static func _free_rids_rt(rd: RenderingDevice, rids: Array[RID]) -> void:
	if rd == null:
		return
	for r in rids:
		if r.is_valid():
			rd.free_rid(r)
	rids.clear()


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
	var pp: Array = _compile_compute_rt(rd_dir.path_join("voxel_particles_sim.glsl"))
	_shd_part = pp[0]; _pip_part = pp[1]

	var tf_fb := RDTextureFormat.new()
	tf_fb.width = 1; tf_fb.height = 1
	tf_fb.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
	tf_fb.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	_fallback_terr_rd = _rd.texture_create(tf_fb, RDTextureView.new(), [PackedFloat32Array([0.0, 0.0]).to_byte_array()])

	# Ping-pong 1024^2 RGBA8_UNORM env_surf (8 MB VRAM)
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

	# Ping-pong 512^2 RG16F env_wave (2 MB VRAM)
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

	# 64x32 RGBA32F GPU Ballistic Particle State Textures (64 KB VRAM total, 0 CPU readback!)
	var tf_part := RDTextureFormat.new()
	tf_part.width = 64; tf_part.height = 32
	tf_part.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	tf_part.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	_part_pos_rd = _rd.texture_create(tf_part, RDTextureView.new())
	_part_vel_rd = _rd.texture_create(tf_part, RDTextureView.new())
	_rd.texture_clear(_part_pos_rd, Color(0.0, 0.0, -999.0, 0.0), 0, 1, 0, 1)
	_rd.texture_clear(_part_vel_rd, Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)

	_surf_wrapper.texture_rd_rid = _surf_rd[0]
	_wave_wrapper.texture_rd_rid = _wave_rd[0]
	_part_pos_wrapper.texture_rd_rid = _part_pos_rd
	_part_vel_wrapper.texture_rd_rid = _part_vel_rd

	var em_buf := PackedByteArray(); em_buf.resize(16 + MAX_EMITTERS * 48)
	_emitter_ssbo = _rd.storage_buffer_create(em_buf.size(), em_buf)

	var sp_hdr := StreamPeerBuffer.new()
	sp_hdr.put_u32(0); sp_hdr.put_u32(MAX_SPLASHES); sp_hdr.put_u32(0); sp_hdr.put_u32(0)
	var sp_buf: PackedByteArray = sp_hdr.data_array
	sp_buf.resize(16 + MAX_SPLASHES * 16)
	_splash_ssbo = _rd.storage_buffer_create(sp_buf.size(), sp_buf)

	var spawn_buf := PackedByteArray(); spawn_buf.resize(16 + MAX_SPAWN_PER_FRAME * 32)
	_spawn_ssbo = _rd.storage_buffer_create(spawn_buf.size(), spawn_buf)
	_rd_owned_rids.append_array([
		_pip_surf, _shd_surf, _pip_wave, _shd_wave, _pip_part, _shd_part, _nearest_sampler,
		_surf_rd[0], _surf_rd[1], _wave_rd[0], _wave_rd[1],
		_part_pos_rd, _part_vel_rd,
		_emitter_ssbo, _splash_ssbo, _spawn_ssbo, _fallback_terr_rd,
	])
	_rd_ready = true


func is_rd_ready() -> bool:
	return _rd != null and _rd_ready and _surf_wrapper != null and _surf_wrapper.texture_rd_rid.is_valid()


func get_env_surf_texture() -> Texture2DRD:
	return _surf_wrapper if is_rd_ready() else null


func get_env_wave_texture() -> Texture2DRD:
	return _wave_wrapper if is_rd_ready() else null


func get_toroidal_origin() -> Vector2i:
	return _toroidal_origin


func get_wind_vector() -> Vector2:
	if _env_sleeping or grass_wind_dir.length_squared() < 1e-6:
		return Vector2.ZERO
	return grass_wind_dir * (0.28 + 0.18 * sin(_sim_time_sec * 2.1))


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


## Push a dynamic world emitter:
## - One-shot impulses (`type == 3`, explosions/craters): preserved across `substeps == 0` (144 Hz) and
##   applied strictly once on `step_i == 0` (no 2x/3x doubling at 30/20 Hz!).
## - Continuous emitters (`type in {0, 1, 2}`, treads/wakes/downwash): deduplicated per physics frame
##   (and optional `"id"`), held across `substeps == 0`, and applied on every `1/60 s` substep -> 1.00x across 20/30/60/144 Hz!
func push_emitter(emitter: Dictionary) -> void:
	var etype: int = int(round(float(emitter.get("type", 0))))
	if etype == 3:
		if _pending_impulses.size() < MAX_EMITTERS:
			_pending_impulses.append(emitter)
		return
	if Engine.is_in_physics_frame():
		var pf: int = Engine.get_physics_frames()
		if pf != _last_cont_phys_frame:
			_frame_continuous.clear()
			_last_cont_phys_frame = pf
	var eid_key: String = str(emitter.get("id", ""))
	if not eid_key.is_empty():
		for i in range(_frame_continuous.size()):
			if int(round(float(_frame_continuous[i].get("type", 0)))) == etype and str(_frame_continuous[i].get("id", "")) == eid_key:
				_frame_continuous[i] = emitter
				return
	if _frame_continuous.size() < MAX_EMITTERS:
		_frame_continuous.append(emitter)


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


## Pack 19-bit particle attributes (0 ULP exact in float32):
## RGB565(0..15) | vox_size_2(16) | buoyant_smoke(17) | emissive_spark(18).
static func pack_rgb565_size(col: Color, vox_size: int = 1, buoyant_smoke: bool = false, emissive_spark: bool = false) -> float:
	var r5: int = clampi(int(round(clampf(col.r, 0.0, 1.0) * 31.0)), 0, 31)
	var g6: int = clampi(int(round(clampf(col.g, 0.0, 1.0) * 63.0)), 0, 63)
	var b5: int = clampi(int(round(clampf(col.b, 0.0, 1.0) * 31.0)), 0, 31)
	var szb: int = 1 if vox_size >= 2 else 0
	var smk: int = 1 if buoyant_smoke else 0
	var spk: int = 1 if emissive_spark else 0
	return float(r5 | (g6 << 5) | (b5 << 11) | (szb << 16) | (smk << 17) | (spk << 18))


## Spawn a burst of GPU voxel particles (ballistic debris, `buoyant_smoke: true` rising smoke, or
## `emissive_spark: true` self-lit battle sparks; optional `asset_id` samples authentic `.vsvox` SkinTable colors!).
func spawn_particles(burst: Dictionary) -> void:
	if not particles_enabled:
		return
	var cnt: int = clampi(int(burst.get("count", 16)), 1, MAX_SPAWN_PER_FRAME)
	var origin: Vector3 = burst.get("pos_vs", Vector3.ZERO)
	var base_vel: Vector3 = burst.get("vel_vs", Vector3.ZERO)
	var speed: float = float(burst.get("speed", 42.0))
	var spread_z: float = float(burst.get("spread_z", 36.0))
	var life: float = clampf(float(burst.get("life", 1.8)), 0.1, 8.0)
	var vox_sz: int = int(burst.get("size", 1))
	var is_smoke: bool = bool(burst.get("buoyant_smoke", false))
	var is_spark: bool = bool(burst.get("emissive_spark", false))
	var base_col: Color = burst.get("color", Color(0.82, 0.68, 0.44, 1.0))

	# Optional SkinTable color sampling directly from registered .vsvox asset!
	var palette: Array[Color] = []
	var aid: String = str(burst.get("asset_id", ""))
	if not aid.is_empty() and rig != null and rig.batch != null and rig.batch._assets.has(aid):
		var dec: Dictionary = rig.batch._assets[aid]
		var parts: Array = dec.get("parts", [])
		if not parts.is_empty() and parts[0].get("skin_tex0", null) is ImageTexture:
			var img: Image = (parts[0]["skin_tex0"] as ImageTexture).get_image()
			if img != null and not img.is_empty():
				var sc: int = mini(int(parts[0].get("skin_count", 32)), img.get_width())
				for k in range(mini(24, maxi(1, sc))):
					var sx: int = (k * 17) % maxi(1, sc)
					var c: Color = img.get_pixel(sx, 0)
					if c.r + c.g + c.b > 0.08:
						palette.append(c)

	for i in range(cnt):
		if _pending_spawns.size() >= MAX_SPAWN_PER_FRAME:
			break
		var ang: float = _rng.randf_range(0.0, TAU)
		var spd: float = speed * _rng.randf_range(0.35, 1.15)
		var vz: float = spread_z * _rng.randf_range(0.45, 1.25)
		var vel := base_vel + Vector3(cos(ang) * spd, sin(ang) * spd, vz)
		var pos := origin + Vector3(_rng.randf_range(-2.5, 2.5), _rng.randf_range(-2.5, 2.5), _rng.randf_range(0.0, 2.5))
		var col: Color = palette[i % palette.size()] if not palette.is_empty() else base_col
		_pending_spawns.append({
			"pos": pos,
			"life": life * _rng.randf_range(0.75, 1.15),
			"vel": vel,
			"packed_cs": pack_rgb565_size(col, vox_sz, is_smoke, is_spark),
		})
	_active_particle_ttl = maxf(_active_particle_ttl, life + 0.5)


static func snap_even_origin(center_xy: Vector2) -> Vector2i:
	var ox: int = int(floor((center_xy.x - float(SURF_SIZE) * 0.5) * 0.5)) * 2
	var oy: int = int(floor((center_xy.y - float(SURF_SIZE) * 0.5) * 0.5)) * 2
	return Vector2i(ox, oy)


## Synchronize the `det = +1` upward-looking `WaterReflectionViewport` camera with exact `alloc_sz` &
## `_ortho_world_sz.y` texel-snap parity (`0.00 px` reflection drift during slow camera pans!).
func sync_reflection_camera(
	alloc_sz: Vector2i,
	ortho_h: float,
	render_center_vs: Vector3,
	cam_yaw_rad: float,
	elev_rad: float,
	cam_dist: float,
	cam_near: float,
	cam_far: float
) -> void:
	if water_reflection_viewport == null or water_reflection_camera == null:
		return
	if water_reflection_viewport.size != alloc_sz:
		water_reflection_viewport.size = alloc_sz
	var sin_e: float = maxf(0.15, sin(elev_rad))
	var cos_e: float = cos(elev_rad)
	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)

	# Right-handed det=+1 upward-looking global mirror across Z = water_level_z:
	# r_m = (cy, -sy, 0), u_m = (+sy*sin_e, +cy*sin_e, +cos_e), t_m = (sy*cos_e, cy*cos_e, -sin_e)
	var r_m_gd := Vector3(cy, 0.0, -sy)
	var u_m_gd := Vector3(sy * sin_e, cos_e, cy * sin_e).normalized()
	var t_m_gd := Vector3(sy * cos_e, -sin_e, cy * cos_e).normalized()
	var c_m_vs := Vector3(render_center_vs.x, render_center_vs.y, 2.0 * water_level_z - render_center_vs.z)
	var pos_m_vs := c_m_vs + Vector3(sy * cos_e, cy * cos_e, -sin_e).normalized() * cam_dist
	var pos_m_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(pos_m_vs)

	water_reflection_camera.transform = Transform3D(Basis(r_m_gd, u_m_gd, t_m_gd), pos_m_gd)
	water_reflection_camera.size = ortho_h
	water_reflection_camera.near = cam_near
	water_reflection_camera.far = cam_far


func _pack_emitters_bytes(continuous: Array[Dictionary], impulses: Array[Dictionary]) -> PackedByteArray:
	var cont_cnt: int = mini(continuous.size(), MAX_EMITTERS)
	var imp_cnt: int = mini(impulses.size(), MAX_EMITTERS - cont_cnt)
	var total_cnt: int = cont_cnt + imp_cnt
	var sp := StreamPeerBuffer.new()
	# Header: emitter_count (total), continuous_count (step_i > 0 limit), pad, pad
	sp.put_u32(total_cnt); sp.put_u32(cont_cnt); sp.put_u32(0); sp.put_u32(0)
	for i in range(cont_cnt):
		var em: Dictionary = continuous[i]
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
	for i in range(imp_cnt):
		var em: Dictionary = impulses[i]
		var p: Vector3 = em.get("pos_vs", Vector3.ZERO)
		var r: float = maxf(1.0, float(em.get("radius", 12.0)))
		var d: Vector2 = em.get("dir_xy", Vector2.ZERO)
		var s: float = float(em.get("strength", 1.0))
		var t: float = float(em.get("type", 3))
		var htw: float = float(em.get("half_track_w", 9.0))
		var sc: float = float(em.get("scorch", 0.9))
		sp.put_float(p.x); sp.put_float(p.y); sp.put_float(p.z); sp.put_float(r)
		sp.put_float(d.x); sp.put_float(d.y); sp.put_float(s); sp.put_float(t)
		sp.put_float(htw); sp.put_float(sc); sp.put_float(1.0); sp.put_float(0.0)
	return sp.data_array


func _pack_spawns_bytes(spawns: Array[Dictionary], cursor_start: int) -> PackedByteArray:
	var cnt: int = mini(spawns.size(), MAX_SPAWN_PER_FRAME)
	var sp := StreamPeerBuffer.new()
	sp.put_u32(cnt); sp.put_u32(cursor_start); sp.put_u32(0); sp.put_u32(0)
	for i in range(cnt):
		var it: Dictionary = spawns[i]
		var p: Vector3 = it["pos"]
		var v: Vector3 = it["vel"]
		sp.put_float(p.x); sp.put_float(p.y); sp.put_float(p.z); sp.put_float(float(it["life"]))
		sp.put_float(v.x); sp.put_float(v.y); sp.put_float(v.z); sp.put_float(float(it["packed_cs"]))
	return sp.data_array


func spawn_detached_part(spec: Dictionary) -> String:
	if debris_rig == null:
		debris_rig = _VoxelDebrisRig.new()
	if rig != null and rig._terrain != null:
		terrain = rig._terrain
	return str(debris_rig.call("spawn_detached_part", spec, terrain))


## Advance 6-DOF debris BEFORE `get_debris_entities()` so rendered tumbling parts have 0-Frame lag vs splashes/wreck_mask!
func step_debris(dt_sec: float) -> void:
	if rig != null and rig._terrain != null:
		terrain = rig._terrain
	if debris_rig != null:
		debris_rig.call("step", dt_sec, terrain, self)
	_debris_stepped_this_frame = true


func _filter_fow_emitters(src: Array[Dictionary]) -> Array[Dictionary]:
	if rig == null or not rig.has_method("get_fog_of_war"):
		return src
	var fow = rig.call("get_fog_of_war")
	if fow == null:
		return src
	var out: Array[Dictionary] = []
	for em in src:
		if str(em.get("fow_team", "friendly")).to_lower() == "enemy":
			var p: Vector3 = em.get("pos_vs", Vector3.ZERO)
			if not bool(fow.call("is_visible", p.x, p.y)):
				continue
		out.append(em)
	return out


func get_debris_entities() -> Array[Dictionary]:
	if debris_rig == null:
		return []
	var arr: Array[Dictionary] = debris_rig.call("to_batch_entities")
	for d in arr:
		d["requires_fow_visibility"] = true
	return arr


func step_frame(center_vs: Vector3, dt_sec: float, icon_melt_u: float = 0.0) -> void:
	if rig != null and rig._terrain != null:
		terrain = rig._terrain
	if not _debris_stepped_this_frame and debris_rig != null:
		debris_rig.call("step", dt_sec, terrain, self)
	_debris_stepped_this_frame = false

	# Latch latest continuous emitter frame (safe for both _process & _physics_process callers at 20/30/60/144 Hz!)
	if not _frame_continuous.is_empty():
		_active_continuous = _frame_continuous.duplicate()
		_frame_continuous.clear()

	_env_sleeping = icon_melt_u >= 0.5
	_sim_time_sec += maxf(0.0, dt_sec)
	if _active_particle_ttl > 0.0:
		_active_particle_ttl = maxf(0.0, _active_particle_ttl - maxf(0.0, dt_sec))

	_sim_accum_sec = minf(_sim_accum_sec + maxf(0.0, dt_sec), FIXED_STEP_SEC * float(MAX_SUBSTEPS))
	var substeps: int = 0
	while _sim_accum_sec >= FIXED_STEP_SEC - 1e-6 and substeps < MAX_SUBSTEPS:
		_sim_accum_sec = maxf(0.0, _sim_accum_sec - FIXED_STEP_SEC)
		substeps += 1
	if _needs_reset and substeps == 0:
		substeps = 1
	_last_substeps = substeps

	if _env_sleeping:
		_pending_impulses.clear()
		_pending_spawns.clear()
		_active_continuous.clear()
		_last_emitters_pushed = 0
		_last_env_compute_gpu_ms = 0.0
		return

	# CRITICAL Lockstep rule: on `substeps == 0` (e.g. 144 Hz), preserve impulses, spawns, continuous emitters,
	# AND `_prev_toroidal_origin` intact until the next fixed `1/60 s` physics tick fires!
	if substeps == 0:
		_last_emitters_pushed = 0
		_last_env_compute_gpu_ms = 0.0
		return

	var new_orig: Vector2i = snap_even_origin(Vector2(center_vs.x, center_vs.y))
	_prev_toroidal_origin = _toroidal_origin
	_toroidal_origin = new_orig

	var cont_snap: Array[Dictionary] = _filter_fow_emitters(_active_continuous.duplicate())
	_active_continuous.clear()
	var imp_snap: Array[Dictionary] = _filter_fow_emitters(_pending_impulses.duplicate())
	_pending_impulses.clear()
	_last_emitters_pushed = cont_snap.size() + imp_snap.size()
	total_sim_ticks += substeps
	total_impulse_dispatches += imp_snap.size()
	total_continuous_dispatches += cont_snap.size() * substeps

	var sp_snap: Array[Dictionary] = _pending_spawns.duplicate()
	_pending_spawns.clear()
	var sp_cursor: int = _spawn_cursor
	_spawn_cursor = (_spawn_cursor + sp_snap.size()) & (MAX_PARTICLES - 1)

	if _rd == null or _cleaned_up:
		_last_env_compute_gpu_ms = 0.0
		return

	var em_bytes: PackedByteArray = _pack_emitters_bytes(cont_snap, imp_snap)
	var sp_bytes: PackedByteArray = _pack_spawns_bytes(sp_snap, sp_cursor)
	var run_parts: bool = particles_enabled and (_active_particle_ttl > 0.0 or not sp_snap.is_empty())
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
		_dispatch_env_rt.bind(substeps, start_tick, orig_cur, orig_prev, do_reset, em_bytes, sp_bytes, run_parts, t_rd, has_t, t_info, water_level_z, gpu_profiling_enabled)
	)


func _dispatch_env_rt(
	substeps: int,
	start_tick: int,
	orig_cur: Vector2i,
	orig_prev: Vector2i,
	do_reset: bool,
	em_bytes: PackedByteArray,
	sp_bytes: PackedByteArray,
	run_parts: bool,
	t_rd: RID,
	has_t: bool,
	t_info: Dictionary,
	w_level_z: float,
	profile_gpu: bool
) -> void:
	if _rd == null or _cleaned_up or not _rd_ready:
		return
	if not _pip_surf.is_valid() or not _pip_wave.is_valid():
		return
	if profile_gpu:
		var cnt: int = _rd.get_captured_timestamps_count()
		var beg_ns: int = -1
		var end_ns: int = -1
		for ti in range(cnt):
			var nm: String = _rd.get_captured_timestamp_name(ti)
			if nm == "vs_env_begin":
				beg_ns = _rd.get_captured_timestamp_gpu_time(ti)
			elif nm == "vs_env_end":
				end_ns = _rd.get_captured_timestamp_gpu_time(ti)
		if beg_ns >= 0 and end_ns >= beg_ns:
			_last_env_compute_gpu_ms = float(end_ns - beg_ns) / 1000000.0
		_rd.capture_timestamp("vs_env_begin")

	var use_t_rd: RID = t_rd if (has_t and t_rd.is_valid() and _rd.texture_is_valid(t_rd)) else _fallback_terr_rd
	var has_t_f: float = 1.0 if (has_t and t_rd.is_valid() and _rd.texture_is_valid(t_rd)) else 0.0
	var hw: float = float(t_info.get("world_half_w", 512.0))
	var hd: float = float(t_info.get("world_half_d", 512.0))
	var inv_c: float = 1.0 / maxf(1e-4, float(t_info.get("cell_size", 8.0)))
	var gw_m1: int = int(t_info.get("grid_w", 129)) - 1
	var gd_m1: int = int(t_info.get("grid_d", 129)) - 1

	if em_bytes.size() > 0:
		_rd.buffer_update(_emitter_ssbo, 0, em_bytes.size(), em_bytes)
	if sp_bytes.size() > 0:
		_rd.buffer_update(_spawn_ssbo, 0, sp_bytes.size(), sp_bytes)

	var zero_u32 := PackedByteArray([0, 0, 0, 0])
	var gx_s: int = SURF_SIZE / 8
	var gx_w: int = WAVE_SIZE / 8

	# Deterministic 1/60 s lockstep pipeline order per substep:
	# 1) env_surf (s_in -> s_out) -> 2) particles (reads fresh s_out, fixed 1/60s dt) -> 3) env_wave (reads fresh s_out + splashes)
	for step_i in range(substeps):
		var s_in: int = _surf_idx
		var s_out: int = 1 - _surf_idx
		var w_in: int = _wave_idx
		var w_out: int = 1 - _wave_idx
		var step_prev: Vector2i = orig_prev if step_i == 0 else orig_cur
		var step_reset: bool = do_reset and step_i == 0
		var skip_impulses: bool = step_i > 0

		# 1. Dispatch 1024^2 @ 1:1 Surface Field (`voxel_env_surf.glsl`, impulses on step_i == 0 only!)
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
			sp_s.put_float(has_t_f); sp_s.put_float(1.0 if step_reset else 0.0); sp_s.put_float(1.0 if skip_impulses else 0.0); sp_s.put_float(0.0)
			var pc_s: PackedByteArray = sp_s.data_array
			var cl_s: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl_s, _pip_surf)
			_rd.compute_list_bind_uniform_set(cl_s, uset_s, 0)
			_rd.compute_list_set_push_constant(cl_s, pc_s, pc_s.size())
			_rd.compute_list_dispatch(cl_s, gx_s, gx_s, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset_s):
				_rd.free_rid(uset_s)

		# 2. Dispatch GPU Ballistic Voxel Particles (reads FRESH s_out, fixed 1/60s dt, spawns on step_i == 0 only!)
		var step_ran_parts: bool = false
		if run_parts and _pip_part.is_valid():
			_rd.buffer_update(_splash_ssbo, 0, 4, zero_u32)
			var up0 := RDUniform.new(); up0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; up0.binding = 0; up0.add_id(_nearest_sampler); up0.add_id(use_t_rd)
			var up1 := RDUniform.new(); up1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; up1.binding = 1; up1.add_id(_surf_rd[s_out])
			var up2 := RDUniform.new(); up2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; up2.binding = 2; up2.add_id(_part_pos_rd)
			var up3 := RDUniform.new(); up3.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; up3.binding = 3; up3.add_id(_part_vel_rd)
			var up4 := RDUniform.new(); up4.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; up4.binding = 4; up4.add_id(_emitter_ssbo)
			var up5 := RDUniform.new(); up5.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; up5.binding = 5; up5.add_id(_splash_ssbo)
			var up6 := RDUniform.new(); up6.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; up6.binding = 6; up6.add_id(_spawn_ssbo)
			var uset_p: RID = _rd.uniform_set_create([up0, up1, up2, up3, up4, up5, up6], _shd_part, 0)
			if uset_p.is_valid():
				var pflags: int = (1 if has_t_f > 0.5 else 0) | (2 if step_i == 0 else 0) | (4 if skip_impulses else 0)
				var sp_p := StreamPeerBuffer.new()
				sp_p.put_32(orig_cur.x); sp_p.put_32(orig_cur.y); sp_p.put_32(gw_m1); sp_p.put_32(gd_m1)
				sp_p.put_float(hw); sp_p.put_float(hd); sp_p.put_float(inv_c); sp_p.put_float(w_level_z)
				sp_p.put_float(FIXED_STEP_SEC); sp_p.put_float(96.0); sp_p.put_float(float(pflags)); sp_p.put_float(float(SURF_SIZE))
				var pc_p: PackedByteArray = sp_p.data_array
				var cl_p: int = _rd.compute_list_begin()
				_rd.compute_list_bind_compute_pipeline(cl_p, _pip_part)
				_rd.compute_list_bind_uniform_set(cl_p, uset_p, 0)
				_rd.compute_list_set_push_constant(cl_p, pc_p, pc_p.size())
				_rd.compute_list_dispatch(cl_p, MAX_PARTICLES / 64, 1, 1)
				_rd.compute_list_end()
				if _rd.uniform_set_is_valid(uset_p):
					_rd.free_rid(uset_p)
				step_ran_parts = true

		# 3. Dispatch 512^2 @ 2vox Wave PDE (symmetric 2x2 neighbors, consumes fresh SplashRingSSBO, impulses on step_i == 0 only!)
		var uw0 := RDUniform.new(); uw0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; uw0.binding = 0; uw0.add_id(_nearest_sampler); uw0.add_id(use_t_rd)
		var uw1 := RDUniform.new(); uw1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uw1.binding = 1; uw1.add_id(_surf_rd[s_out])
		var uw2 := RDUniform.new(); uw2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uw2.binding = 2; uw2.add_id(_wave_rd[w_in])
		var uw3 := RDUniform.new(); uw3.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uw3.binding = 3; uw3.add_id(_wave_rd[w_out])
		var uw4 := RDUniform.new(); uw4.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; uw4.binding = 4; uw4.add_id(_emitter_ssbo)
		var uw5 := RDUniform.new(); uw5.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; uw5.binding = 5; uw5.add_id(_splash_ssbo)
		var uset_w: RID = _rd.uniform_set_create([uw0, uw1, uw2, uw3, uw4, uw5], _shd_wave, 0)
		if uset_w.is_valid():
			var flag_bits: int = (1 if has_t_f > 0.5 else 0) | (2 if step_reset else 0)
			var w_step_bits: int = (1 if step_ran_parts else 0) | (2 if skip_impulses else 0)
			var sp_w := StreamPeerBuffer.new()
			sp_w.put_32(orig_cur.x); sp_w.put_32(orig_cur.y); sp_w.put_32(step_prev.x); sp_w.put_32(step_prev.y)
			sp_w.put_32(WAVE_SIZE); sp_w.put_32(w_step_bits); sp_w.put_32(gw_m1); sp_w.put_32(gd_m1)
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

	if profile_gpu:
		_rd.capture_timestamp("vs_env_end")

	_surf_wrapper.texture_rd_rid = _surf_rd[_surf_idx]
	_wave_wrapper.texture_rd_rid = _wave_rd[_wave_idx]


## Update all Stage 2 visual layers (WaterPlane + WaterEntityIDMirror + 8/9 Reflections + 80x80 Grass + GPU Particles)
## and compute honest active environmental Draw Calls (with automatic 9/9 Strategic Zoom sleep -> 0 DCs!).
func update_visuals(
	entities: Array,
	lighting: Dictionary,
	shadow_layout: Dictionary,
	present_center_vs: Vector3,
	cam_yaw_rad: float,
	elev_rad: float,
	cam_zoom: float,
	ortho_world_sz: Vector2,
	depth_range: Vector2,
	sim_center_vs: Vector3 = Vector3(1e30, 1e30, 1e30)
) -> void:
	if rig == null:
		return
	var eff_sim_center_vs: Vector3 = sim_center_vs if sim_center_vs.x < 1e20 else present_center_vs
	var ready: bool = is_rd_ready()
	var htex: Texture2D = terrain.call("get_height_texture") if (terrain != null and terrain.has_method("get_height_texture")) else null
	var ginfo: Dictionary = terrain.call("get_terrain_grid_info") if (terrain != null and terrain.has_method("get_terrain_grid_info")) else {}
	var has_htex: bool = htex != null and not ginfo.is_empty()
	var shd_tex: Texture2DRD = rig.batch.rd_baker.get_shadow_mask_texture() if (rig.batch != null and rig.batch.rd_baker != null and rig.batch.rd_baker.is_rd_available()) else null

	var sun_az_rad: float = deg_to_rad(float(lighting.get("sun_az_deg", rig.batch.sun_azimuth_deg)))
	var sun_el_rad: float = deg_to_rad(clampf(float(lighting.get("sun_el_deg", rig.batch.sun_elevation_deg)), 28.0, 85.0))
	var sun_vr_az: float = sun_az_rad + cam_yaw_rad
	var sun_dir_vr := Vector3(cos(sun_el_rad) * cos(sun_vr_az), cos(sun_el_rad) * sin(sun_vr_az), sin(sun_el_rad)).normalized()
	var sun_col: Vector3 = lighting.get("sun_color", Vector3(1.0, 0.96, 0.88))
	var amb_col: Vector3 = lighting.get("ambient_color", Vector3(0.35, 0.39, 0.46))
	var eff_shd: float = float(lighting.get("shadow_strength", 0.58)) * (1.0 - float(rig.batch.icon_melt_u))
	var win_params := Vector4(float(_toroidal_origin.x), float(_toroidal_origin.y), float(SURF_SIZE), water_level_z)

	var sin_e: float = maxf(0.15, sin(elev_rad))
	var cos_e: float = cos(elev_rad)
	var sy: float = sin(cam_yaw_rad)
	var cy: float = cos(cam_yaw_rad)
	var cam_to_cam_vs := Vector3(sy * cos_e, cy * cos_e, sin_e).normalized()

	# 1. WaterPlane + WaterEntityIDMirror + 8/9 Reflections (sleeps automatically in 9/9 Strategic Zoom!)
	var show_water: bool = water_enabled and not _env_sleeping
	var show_refl: bool = show_water and water_reflections_enabled
	_dc_water = 0
	_dc_water_refl = 0
	if water_mesh_inst != null and water_id_mirror != null:
		water_mesh_inst.visible = show_water
		water_id_mirror.visible = show_water
		if show_water:
			_dc_water = 1
			var w_pos_gd := Vector3(present_center_vs.x, water_level_z, present_center_vs.y)
			water_mesh_inst.position = w_pos_gd
			water_id_mirror.position = w_pos_gd
			for m in [_water_mat, _water_id_mat]:
				if m == null: continue
				m.set_shader_parameter("has_height_tex", has_htex)
				if has_htex:
					m.set_shader_parameter("terrain_height_tex", htex)
					m.set_shader_parameter("terrain_grid_info", ginfo["info_vec4"])
					m.set_shader_parameter("terrain_grid_d", float(ginfo["grid_d_m1"]))
				m.set_shader_parameter("env_surf_enabled", ready)
				m.set_shader_parameter("env_wave_enabled", ready)
				if ready:
					m.set_shader_parameter("env_surf_tex", _surf_wrapper)
					m.set_shader_parameter("env_wave_tex", _wave_wrapper)
				m.set_shader_parameter("env_window_params", win_params)
				m.set_shader_parameter("env_time_sec", _sim_time_sec)
				m.set_shader_parameter("cam_center_vs", present_center_vs)
				m.set_shader_parameter("cam_to_cam_vs", cam_to_cam_vs)
				m.set_shader_parameter("depth_range", depth_range)
			if _water_mat != null:
				_water_mat.set_shader_parameter("cam_yaw_rad", cam_yaw_rad)
				_water_mat.set_shader_parameter("elev_rad", elev_rad)
				_water_mat.set_shader_parameter("sun_dir_vr", sun_dir_vr)
				_water_mat.set_shader_parameter("sun_color", sun_col)
				_water_mat.set_shader_parameter("ambient_color", amb_col)
				_water_mat.set_shader_parameter("shadow_strength", eff_shd)
				_water_mat.set_shader_parameter("k_throw_world", shadow_layout["k_throw_world"])
				_water_mat.set_shader_parameter("shadow_uv_xform", shadow_layout["uv_xform"])
				if shd_tex != null and shd_tex.texture_rd_rid.is_valid():
					_water_mat.set_shader_parameter("shadow_mask_tex", shd_tex)
				_VoxelWorldBatch3D.sync_point_lights_to_material(_water_mat, lighting)
				if rig != null and rig.has_method("sync_tactical_overlays_to_material"):
					rig.call("sync_tactical_overlays_to_material", _water_mat)

	if water_reflection_viewport != null:
		if show_refl:
			var refl_cam_dict := {
				"center_vs": Vector3(present_center_vs.x, present_center_vs.y, 2.0 * water_level_z - present_center_vs.z),
				"yaw_rad": cam_yaw_rad,
				"elev_rad": elev_rad,
				"art_w": int(round(ortho_world_sz.x)),
				"art_h": int(round(ortho_world_sz.y)),
				"depth_range": depth_range,
			}
			_dc_water_refl = rig.batch.update_water_reflections(entities, refl_cam_dict, lighting, water_level_z, water_bbox_xy, terrain)
			if _dc_water_refl > 0:
				water_reflection_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
				_refl_cleared_once = true
			elif not _refl_cleared_once:
				water_reflection_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
				_refl_cleared_once = true
			else:
				water_reflection_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		else:
			rig.batch.update_water_reflections([], {}, lighting, -999.0)
			water_reflection_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		if _water_mat != null:
			_water_mat.set_shader_parameter("reflections_enabled", show_refl and _dc_water_refl > 0)

	# 2. 1-DC Terrain-Aligned 80x80 Grass Shell Batch (fades smoothly over zoom in [0.65, 0.88] -> 0 DCs when zoomed out!)
	var g_zoom_fade: float = clampf((cam_zoom - 0.65) / (0.88 - 0.65), 0.0, 1.0)
	var show_grass: bool = grass_enabled and not _env_sleeping and g_zoom_fade > 0.02
	_dc_grass = 0
	if grass_mmi != null:
		grass_mmi.visible = show_grass
		if grass_id_mirror != null:
			grass_id_mirror.visible = show_grass and grass_occludes_outline
		if show_grass:
			_dc_grass = 1
			# Snap grass patch strictly to HeightMapTerrain's 8-vox vertex grid -> 0 vertex swim & 0 chord dip!
			var snap_x: float = round(eff_sim_center_vs.x / GRASS_CELL_SIZE) * GRASS_CELL_SIZE
			var snap_y: float = round(eff_sim_center_vs.y / GRASS_CELL_SIZE) * GRASS_CELL_SIZE
			grass_mmi.position = Vector3(snap_x, 0.0, snap_y)
			if grass_id_mirror != null:
				grass_id_mirror.position = grass_mmi.position
			for m in [_grass_mat, _grass_id_mat]:
				if m == null: continue
				m.set_shader_parameter("has_height_tex", has_htex)
				if has_htex:
					m.set_shader_parameter("terrain_height_tex", htex)
					m.set_shader_parameter("terrain_grid_info", ginfo["info_vec4"])
					m.set_shader_parameter("terrain_grid_d", float(ginfo["grid_d_m1"]))
				m.set_shader_parameter("env_surf_enabled", ready)
				if ready:
					m.set_shader_parameter("env_surf_tex", _surf_wrapper)
				m.set_shader_parameter("env_window_params", win_params)
				m.set_shader_parameter("env_time_sec", _sim_time_sec)
				m.set_shader_parameter("cam_center_vs", present_center_vs)
				m.set_shader_parameter("cam_to_cam_vs", cam_to_cam_vs)
				m.set_shader_parameter("cam_yaw_rad", cam_yaw_rad)
				m.set_shader_parameter("elev_rad", elev_rad)
				m.set_shader_parameter("depth_range", depth_range)
				m.set_shader_parameter("grass_density", grass_density)
				m.set_shader_parameter("grass_wind_dir", grass_wind_dir)
				m.set_shader_parameter("grass_zoom_fade", g_zoom_fade)
				m.set_shader_parameter("patch_center_vs", Vector2(snap_x, snap_y))
				m.set_shader_parameter("patch_half_size", float(GRASS_CELLS) * GRASS_CELL_SIZE * 0.5)
			if _grass_mat != null:
				_grass_mat.set_shader_parameter("sun_dir_vr", sun_dir_vr)
				_grass_mat.set_shader_parameter("sun_color", sun_col)
				_grass_mat.set_shader_parameter("ambient_color", amb_col)
				_grass_mat.set_shader_parameter("shadow_strength", eff_shd)
				_grass_mat.set_shader_parameter("k_throw_world", shadow_layout["k_throw_world"])
				_grass_mat.set_shader_parameter("shadow_uv_xform", shadow_layout["uv_xform"])
				if shd_tex != null and shd_tex.texture_rd_rid.is_valid():
					_grass_mat.set_shader_parameter("shadow_mask_tex", shd_tex)
				_VoxelWorldBatch3D.sync_point_lights_to_material(_grass_mat, lighting)
				if terrain != null and terrain.has_method("has_splat_map") and bool(terrain.call("has_splat_map")):
					_grass_mat.set_shader_parameter("has_splat_tex", true)
					_grass_mat.set_shader_parameter("splat_tex", terrain.call("get_splat_texture"))
				else:
					_grass_mat.set_shader_parameter("has_splat_tex", false)
				if rig != null and rig.has_method("sync_fow_to_material"):
					rig.call("sync_fow_to_material", _grass_mat)

	# 3. 1-DC 2,048 GPU Voxel Cubes (ballistic debris + auto buoyant smoke & emissive sparks on FOW-visible damaged units!)
	var fow_vis_obj = rig.call("get_fog_of_war") if (rig != null and rig.has_method("get_fog_of_war")) else null
	if particles_enabled and not _env_sleeping and _last_substeps > 0 and (_tick_idx % 4) == 0:
		var dmg_budget: int = 6
		for ent in entities:
			if dmg_budget <= 0:
				break
			var dmg_v: float = float(ent.get("damage_level", 0.0))
			if dmg_v < 0.45:
				continue
			var ep: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			if fow_vis_obj != null and not bool(fow_vis_obj.call("is_visible", ep.x, ep.y)):
				continue
			var smoke_z: float = ep.z + 10.0
			spawn_particles({
				"count": 1, "pos_vs": Vector3(ep.x, ep.y, smoke_z),
				"speed": 4.0, "spread_z": 12.0, "life": 1.6, "size": 2,
				"buoyant_smoke": true,
				"color": Color(0.16, 0.16, 0.18, 1.0) if dmg_v >= 0.75 else Color(0.28, 0.28, 0.30, 1.0),
			})
			if dmg_v >= 0.65:
				spawn_particles({
					"count": 1, "pos_vs": Vector3(ep.x, ep.y, smoke_z - 1.0),
					"speed": 14.0, "spread_z": 24.0, "life": 0.65, "size": 1,
					"emissive_spark": true, "color": Color(1.0, 0.52, 0.14, 1.0),
				})
			dmg_budget -= 1

	var show_parts: bool = particles_enabled and ready and not _env_sleeping and _active_particle_ttl > 0.0
	_dc_particles = 0
	if particle_mmi != null:
		particle_mmi.visible = show_parts
		if show_parts:
			_dc_particles = 1
			_particle_mat.set_shader_parameter("particles_ready", true)
			_particle_mat.set_shader_parameter("particle_pos_tex", _part_pos_wrapper)
			_particle_mat.set_shader_parameter("particle_vel_tex", _part_vel_wrapper)
			_particle_mat.set_shader_parameter("cam_center_vs", present_center_vs)
			_particle_mat.set_shader_parameter("cam_yaw_rad", cam_yaw_rad)
			_particle_mat.set_shader_parameter("elev_rad", elev_rad)
			_particle_mat.set_shader_parameter("sun_dir_vr", sun_dir_vr)
			_particle_mat.set_shader_parameter("sun_color", sun_col)
			_particle_mat.set_shader_parameter("ambient_color", amb_col)
			_particle_mat.set_shader_parameter("shadow_strength", eff_shd)
			_particle_mat.set_shader_parameter("hdr_emissive_gain", float(lighting.get("hdr_emissive_gain", 0.85)))
			_particle_mat.set_shader_parameter("k_throw_world", shadow_layout["k_throw_world"])
			_particle_mat.set_shader_parameter("shadow_uv_xform", shadow_layout["uv_xform"])
			if shd_tex != null and shd_tex.texture_rd_rid.is_valid():
				_particle_mat.set_shader_parameter("shadow_mask_tex", shd_tex)
			_VoxelWorldBatch3D.sync_point_lights_to_material(_particle_mat, lighting)
			if rig != null and rig.has_method("sync_fow_to_material"):
				rig.call("sync_fow_to_material", _particle_mat)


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


func clear_runtime_fx(terrain_ref = null) -> void:
	if debris_rig != null:
		debris_rig.call("clear", terrain_ref)
	_needs_reset = true
	_sim_accum_sec = 0.0
	_active_particle_ttl = 0.0
	_debris_stepped_this_frame = false
	_active_continuous.clear()
	_frame_continuous.clear()
	_pending_impulses.clear()
	_pending_spawns.clear()
	_spawn_cursor = 0
	if _rd != null and not _cleaned_up:
		RenderingServer.call_on_render_thread(_clear_particles_rt)


func _clear_particles_rt() -> void:
	if _rd == null or _cleaned_up or not _rd_ready:
		return
	if _part_pos_rd.is_valid() and _rd.texture_is_valid(_part_pos_rd):
		_rd.texture_clear(_part_pos_rd, Color(0.0, 0.0, -999.0, 0.0), 0, 1, 0, 1)
	if _part_vel_rd.is_valid() and _rd.texture_is_valid(_part_vel_rd):
		_rd.texture_clear(_part_vel_rd, Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)


func get_telemetry() -> Dictionary:
	return {
		"rd_ready": is_rd_ready(),
		"sleeping_9_9": _env_sleeping,
		"water_enabled": water_enabled,
		"water_reflections_enabled": water_reflections_enabled,
		"water_level_z": water_level_z,
		"grass_enabled": grass_enabled,
		"grass_occludes_outline": grass_occludes_outline,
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
		"debris_count": debris_rig.items.size() if debris_rig != null else 0,
	}
