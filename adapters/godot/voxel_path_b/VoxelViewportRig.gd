@tool
class_name VoxelViewportRig
extends Control

## VoxelStack Studio v1.2 — Godot 4.3+ Path B Drop-In Viewport, Picking & VFX Rig
##
## Encapsulates ALL Path B hardware invariants in one reusable `Control` node:
## - Aspect-matched Low-Res 1:1 Art-Pixel SubViewport + paired EntityID SubViewport sharing ONE
##   explicit `World3D.new()` (zero click offset on 16:9, 16:10, 21:9, or resized windows!).
## - Synchronized Orthographic Camera3D pair (dist=512, near=1, far=2048 -> depth_range=(-1536, 511))
##   + `VoxelOutlineCompositor` (`CompositorEffect`) + `TONE_MAPPER_LINEAR` + `NEAREST` upscale.
## - `add_world_node(node)` for all 3D VFX / projectiles / GPUParticles3D so they depth-sort 1:1.
## - `attach_terrain(terrain)` auto-wiring Layer 2 EntityID mirror + RG16F Shadow Mask uniforms.
## - `screen_to_ground_vs()` via unconditional 1D Ray-March + 8-step Bisection (never diverges on cliffs!).
## - `pick_entity_at_screen()` using real asset bounding radius, visual center & closest `d_cam` priority,
##   plus `query_entities_in_rect()` for RTS box selection.

const _VoxelWorldBatch3D := preload("VoxelWorldBatch3D.gd")
const _VoxelOutlineCompositor := preload("VoxelOutlineCompositor.gd")
const _VoxelPostFXCompositor := preload("VoxelPostFXCompositor.gd")
const _VoxelEnvironmentModule := preload("VoxelEnvironmentModule.gd")
const _VoxelVfxDirector := preload("VoxelVfxDirector.gd")
const _VoxelFogOfWar := preload("VoxelFogOfWar.gd")
const _VoxelDestructibleVolume := preload("VoxelDestructibleVolume.gd")

const CAM_DIST := 1024.0
const CAM_NEAR := 1.0
const CAM_FAR := 3072.0
const DEPTH_RANGE := Vector2(CAM_DIST - CAM_FAR, CAM_DIST - CAM_NEAR) # (-2048.0, 1023.0) -> 0 near-clip down to zoom=0.15!

const _DISPLAY_PRESENT_SHADER_CODE := """
shader_type canvas_item;
uniform vec2 uv_scale = vec2(1.0, 1.0);
uniform vec2 uv_offset = vec2(0.0, 0.0);
uniform bool sharp_aa = true;
void fragment() {
	vec2 uv = vec2(0.5) + (UV - vec2(0.5)) * uv_scale + uv_offset;
	if (sharp_aa) {
		vec2 tex_sz = 1.0 / TEXTURE_PIXEL_SIZE;
		vec2 pc = uv * tex_sz - 0.5;
		vec2 i0 = floor(pc);
		vec2 f = pc - i0;
		vec2 fw = max(fwidth(pc), vec2(1e-5));
		vec2 w = clamp((f - 0.5) / fw + 0.5, 0.0, 1.0);
		uv = (i0 + 0.5 + w) / tex_sz;
	}
	COLOR = vec4(texture(TEXTURE, clamp(uv, vec2(0.0), vec2(1.0))).rgb, 1.0);
}
"""

@export var art_base_height: int = 270
@export var max_viewport_height: int = 540
@export var max_viewport_width: int = 1280
@export var background_color: Color = Color(0.08, 0.10, 0.14, 1.0)
@export var enable_texel_snap: bool = true
@export var sharp_bilinear_upscale: bool = true
@export var enable_gpu_profiling: bool = false
@export var trauma_decay_rate: float = 1.5

var main_viewport: SubViewport = null
var entity_id_viewport: SubViewport = null
var main_camera: Camera3D = null
var entity_id_camera: Camera3D = null
var display_rect: TextureRect = null
var outline_effect: CompositorEffect = null
var postfx_effect: CompositorEffect = null
var batch: Node3D = null
var world_root: SubViewport:
	get:
		return main_viewport

var cam_center_vs: Vector3 = Vector3.ZERO
var cam_yaw_rad: float = 0.0
var cam_elev_deg: float = 42.8
var cam_zoom: float = 1.0

var _shared_world: World3D = null
var _viewport_holder: Control = null
var _env_module: Node = null
var _vfx_director: Node = null
var _fow: RefCounted = null
var _destructible: RefCounted = null
var _build_grid_enabled: bool = false
var _build_grid_rect: Vector4 = Vector4(0.0, 0.0, 16.0, 1.0)
var _build_grid_dims: Vector2i = Vector2i.ZERO
var _build_grid_mask: Vector4i = Vector4i.ZERO
var _ground_decals_pos_rt: Array[Vector4] = []
var _ground_decals_col_p: Array[Vector4] = []
var _ground_decal_count: int = 0
var _terrain: MeshInstance3D = null
var _terrain_id_mirror: MeshInstance3D = null
var _terrain_mat: ShaderMaterial = null
var _terrain_id_mat: ShaderMaterial = null
var _display_mat: ShaderMaterial = null
var _render_center_vs: Vector3 = Vector3.ZERO
var _present_center_vs: Vector3 = Vector3.ZERO
var _present_cam_center_vs: Vector3 = Vector3.ZERO
var _trauma: float = 0.0
var _trauma_phase: float = 0.0
var _trauma_px: Vector2i = Vector2i.ZERO
var _last_bloom_eff: float = 0.0
var _subtexel_offset_px: Vector2 = Vector2.ZERO
var _logical_vp_sz: Vector2i = Vector2i(480, 270)
var _ortho_world_sz: Vector2 = Vector2(480.0, 270.0)
var _cached_eid_img: Image = null
var _render_frame_counter: int = 0
var _last_pixel_pick_frame_id: int = -100
var _consecutive_pixel_pick_frames: int = 0
var _initialized: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ensure_initialized()


## Safe to call manually before entering the tree (e.g. inside headless unit tests).
func ensure_initialized() -> void:
	if _initialized:
		return
	_initialized = true
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_shared_world = World3D.new()

	var holder := Control.new()
	holder.name = "ViewportHolder"
	holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(holder)
	_viewport_holder = holder

	_logical_vp_sz = _compute_viewport_px_size()
	var init_sz: Vector2i = Vector2i(_logical_vp_sz.x + 2, _logical_vp_sz.y + 2) if enable_texel_snap else _logical_vp_sz

	# CRITICAL: Add `entity_id_viewport` BEFORE `main_viewport` so Godot renders EntityID FIRST
	# in the exact same frame N (0-frame lag for VoxelOutlineCompositor depth + ID boundary check!),
	# and enable `use_hdr_2d = true` for bit-exact linear 0..255 storage without sRGB compression!
	entity_id_viewport = SubViewport.new()
	entity_id_viewport.name = "EntityIDViewport"
	entity_id_viewport.size = init_sz
	entity_id_viewport.world_3d = _shared_world
	entity_id_viewport.use_hdr_2d = true
	entity_id_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	entity_id_viewport.msaa_3d = Viewport.MSAA_DISABLED
	entity_id_viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	entity_id_viewport.transparent_bg = false
	holder.add_child(entity_id_viewport)

	main_viewport = SubViewport.new()
	main_viewport.name = "ArtPixelViewport"
	main_viewport.size = init_sz
	main_viewport.world_3d = _shared_world
	main_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	main_viewport.msaa_3d = Viewport.MSAA_DISABLED
	main_viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	main_viewport.transparent_bg = false
	holder.add_child(main_viewport)

	display_rect = TextureRect.new()
	display_rect.name = "PixelDisplay"
	display_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# Aspect-matched SubViewport + STRETCH_SCALE + Sharp-Bilinear UV compensation = 1:1 parity & 0% swim!
	display_rect.stretch_mode = TextureRect.STRETCH_SCALE
	display_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	display_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR if sharp_bilinear_upscale else CanvasItem.TEXTURE_FILTER_NEAREST
	display_rect.texture = main_viewport.get_texture()
	display_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var present_shd := Shader.new()
	present_shd.code = _DISPLAY_PRESENT_SHADER_CODE
	_display_mat = ShaderMaterial.new()
	_display_mat.shader = present_shd
	display_rect.material = _display_mat
	add_child(display_rect)

	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = background_color
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR

	main_camera = Camera3D.new()
	main_camera.name = "MainOrthoCam"
	main_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	main_camera.keep_aspect = Camera3D.KEEP_HEIGHT
	main_camera.size = float(art_base_height)
	main_camera.near = CAM_NEAR
	main_camera.far = CAM_FAR
	main_camera.cull_mask = 1
	main_camera.environment = env
	main_camera.current = true

	outline_effect = _VoxelOutlineCompositor.new()
	outline_effect.entity_id_texture = entity_id_viewport.get_texture()
	postfx_effect = _VoxelPostFXCompositor.new()
	var comp := Compositor.new()
	comp.compositor_effects = [outline_effect, postfx_effect]
	main_camera.compositor = comp
	main_viewport.add_child(main_camera)

	var eid_env := Environment.new()
	eid_env.background_mode = Environment.BG_COLOR
	eid_env.background_color = Color(0.0, 0.0, 0.0, 1.0)
	eid_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR

	entity_id_camera = Camera3D.new()
	entity_id_camera.name = "EntityIDOrthoCam"
	entity_id_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	entity_id_camera.keep_aspect = Camera3D.KEEP_HEIGHT
	entity_id_camera.size = float(art_base_height)
	entity_id_camera.near = CAM_NEAR
	entity_id_camera.far = CAM_FAR
	entity_id_camera.cull_mask = 2
	entity_id_camera.environment = eid_env
	entity_id_camera.current = true
	entity_id_viewport.add_child(entity_id_camera)

	batch = _VoxelWorldBatch3D.new()
	batch.name = "VoxelWorldBatch3D"
	batch.camera_elevation_deg = cam_elev_deg
	main_viewport.add_child(batch)
	if outline_effect != null:
		outline_effect.set("entity_fx_texture", batch.get_entity_fx_texture())
	_sync_cameras()


static func _set_layers_recursive(n: Node, layer_mask: int) -> void:
	if n is VisualInstance3D:
		(n as VisualInstance3D).layers = layer_mask
	for child in n.get_children():
		_set_layers_recursive(child, layer_mask)


## Add ANY 3D VFX / GPUParticles3D / Projectile / Ring node (or multi-node VFX scene) inside the
## art-pixel 3D world! Recursively assigns `layer_mask` to all VisualInstance3D descendants.
## NEVER add 3D gameplay VFX to the root Control (it would render behind TextureRect!).
func add_world_node(node: Node3D, layer_mask: int = 1) -> void:
	ensure_initialized()
	_set_layers_recursive(node, layer_mask)
	if node.get_parent() != main_viewport:
		if node.get_parent() != null:
			node.get_parent().remove_child(node)
		main_viewport.add_child(node)


## Opt-in single-line activation for Phase 5 Living-World Environment (`VoxelEnvironmentModule.gd`).
func enable_environment(cfg: Dictionary = {}) -> Node:
	ensure_initialized()
	if _env_module != null and is_instance_valid(_env_module):
		_env_module.queue_free()
	_env_module = _VoxelEnvironmentModule.new()
	_env_module.name = "VoxelEnvironmentModule"
	add_child(_env_module)
	_env_module.call("setup", self, cfg)
	if enable_gpu_profiling:
		set_gpu_profiling(true)
	_sync_cameras()
	return _env_module


## Enable/disable real Vulkan GPU timing across ALL 5 passes (main, EntityID, 8/9 reflection, env compute, baker/shadow compute).
func set_gpu_profiling(enabled: bool) -> void:
	enable_gpu_profiling = enabled
	ensure_initialized()
	if main_viewport != null:
		RenderingServer.viewport_set_measure_render_time(main_viewport.get_viewport_rid(), enabled)
	if entity_id_viewport != null:
		RenderingServer.viewport_set_measure_render_time(entity_id_viewport.get_viewport_rid(), enabled)
	if batch != null and batch.rd_baker != null:
		batch.rd_baker.gpu_profiling_enabled = enabled
	if _env_module != null and is_instance_valid(_env_module):
		_env_module.set("gpu_profiling_enabled", enabled)
		var wrv: SubViewport = _env_module.get("water_reflection_viewport")
		if wrv != null:
			RenderingServer.viewport_set_measure_render_time(wrv.get_viewport_rid(), enabled)


## Read latest Vulkan GPU timings (note: Vulkan ring buffer lags 2-3 frames; settle >=6 frames before benchmarking!).
func get_gpu_frame_timings() -> Dictionary:
	var main_gpu: float = RenderingServer.viewport_get_measured_render_time_gpu(main_viewport.get_viewport_rid()) if main_viewport != null else 0.0
	var main_cpu: float = RenderingServer.viewport_get_measured_render_time_cpu(main_viewport.get_viewport_rid()) if main_viewport != null else 0.0
	var eid_gpu: float = RenderingServer.viewport_get_measured_render_time_gpu(entity_id_viewport.get_viewport_rid()) if entity_id_viewport != null else 0.0
	var refl_gpu: float = 0.0
	var env_comp: float = 0.0
	if _env_module != null and is_instance_valid(_env_module):
		var wrv: SubViewport = _env_module.get("water_reflection_viewport")
		if wrv != null and wrv.render_target_update_mode != SubViewport.UPDATE_DISABLED:
			refl_gpu = RenderingServer.viewport_get_measured_render_time_gpu(wrv.get_viewport_rid())
		if _env_module.has_method("get_last_gpu_time_ms"):
			env_comp = float(_env_module.call("get_last_gpu_time_ms"))
	var baker_comp: float = 0.0
	if batch != null and batch.rd_baker != null and batch.rd_baker.has_method("get_last_gpu_time_ms"):
		baker_comp = float(batch.rd_baker.get_last_gpu_time_ms())
	var adapter: String = RenderingServer.get_video_adapter_name()
	var al: String = adapter.to_lower()
	var is_sw: bool = ("llvmpipe" in al) or ("lavapipe" in al) or ("swiftshader" in al)
	return {
		"main_gpu_ms": main_gpu,
		"eid_gpu_ms": eid_gpu,
		"refl_gpu_ms": refl_gpu,
		"env_compute_ms": env_comp,
		"baker_compute_ms": baker_comp,
		"total_gpu_ms": main_gpu + eid_gpu + refl_gpu + env_comp + baker_comp,
		"main_cpu_ms": main_cpu,
		"adapter_name": adapter,
		"is_software_vulkan": is_sw,
	}


func get_environment_module() -> Node:
	return _env_module


## Opt-in single-line activation for LUT-free unified MultiMesh VFX (`VoxelVfxDirector.gd`, <= 2 DCs, sleeps at 9/9).
func enable_vfx(cfg: Dictionary = {}) -> Node:
	ensure_initialized()
	if _vfx_director != null and is_instance_valid(_vfx_director):
		_vfx_director.queue_free()
	_vfx_director = _VoxelVfxDirector.new()
	_vfx_director.name = "VoxelVfxDirector"
	add_child(_vfx_director)
	_vfx_director.call("setup", self, cfg)
	return _vfx_director


func get_vfx_director() -> Node:
	return _vfx_director


## Opt-in Maphack-Proof 128x128 RG8 Fog of War (`R=explored, G=visible <= R`).
func enable_fog_of_war(cfg: Dictionary = {}) -> RefCounted:
	ensure_initialized()
	if _fow == null:
		_fow = _VoxelFogOfWar.new()
	var hw: float = float(cfg.get("world_half_w", _terrain.get("world_half_w") if _terrain != null else 512.0))
	var hd: float = float(cfg.get("world_half_d", _terrain.get("world_half_d") if _terrain != null else 512.0))
	var gsz: int = int(cfg.get("grid_size", 128))
	var fsp: float = float(cfg.get("fade_speed", 10.0))
	_fow.call("setup", hw, hd, gsz, fsp)
	return _fow


func get_fog_of_war() -> RefCounted:
	return _fow


## Lazy Copy-on-First-Carve destructible volume manager (0 VRAM / 0 OBB DCs for intact buildings!).
func get_destructible_manager() -> RefCounted:
	ensure_initialized()
	if _destructible == null:
		_destructible = _VoxelDestructibleVolume.new(self, batch, _env_module)
	elif _env_module != null and is_instance_valid(_env_module):
		_destructible.call("set_environment_module", _env_module)
	return _destructible


func carve_entity_sphere(entity: Dictionary, world_pos_vs: Vector3, radius_vox: float, opts: Dictionary = {}) -> Dictionary:
	return get_destructible_manager().call("carve_sphere", entity, world_pos_vs, radius_vox, opts)


func carve_entity_grid_aabb(entity: Dictionary, min_g: Vector3i, max_g: Vector3i, opts: Dictionary = {}) -> Dictionary:
	return get_destructible_manager().call("carve_grid_aabb", entity, min_g, max_g, opts)


func _filter_fow_entities(entities: Array) -> Array:
	if _fow == null:
		return entities
	var assets_map: Dictionary = batch.get("_assets") if (batch != null and is_instance_valid(batch)) else {}
	var out: Array = []
	for ent in entities:
		var need_vis: bool = (str(ent.get("fow_team", "")).to_lower() == "enemy") or bool(ent.get("requires_fow_visibility", false))
		if need_vis:
			var p: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			var vis_ok: bool = bool(_fow.call("is_visible", p.x, p.y))
			if not vis_ok:
				var aid: String = str(ent.get("asset_id", ""))
				if assets_map.has(aid):
					var parts_a: Array = (assets_map[aid] as Dictionary).get("parts", [])
					if not parts_a.is_empty():
						var p0: Dictionary = parts_a[0]
						var gsz: Vector3i = p0["grid_size"]
						var piv: Vector3 = p0["pivot_xyz"]
						var sc: float = maxf(0.05, float(ent.get("scale", 1.0)))
						var x0: float = -piv.x * sc + 2.0
						var x1: float = (float(gsz.x) - piv.x) * sc - 2.0
						var y0: float = -piv.y * sc + 2.0
						var y1: float = (float(gsz.y) - piv.y) * sc - 2.0
						if x1 > x0 and y1 > y0:
							var qv: Quaternion = (ent.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
							var fwd: Vector3 = qv * Vector3(0.0, 1.0, 0.0)
							var yaw: float = atan2(-fwd.x, fwd.y)
							var cy: float = cos(yaw); var sy: float = sin(yaw)
							var corners := [Vector2(x0, y0), Vector2(x1, y0), Vector2(x0, y1), Vector2(x1, y1)]
							for c2 in corners:
								var wx: float = p.x + cy * c2.x - sy * c2.y
								var wy: float = p.y + sy * c2.x + cy * c2.y
								if bool(_fow.call("is_visible", wx, wy)):
									vis_ok = true
									break
			if not vis_ok:
				continue
		out.append(ent)
	return out


func _filter_fow_lighting(lighting: Dictionary) -> Dictionary:
	if _fow == null or not lighting.has("point_lights"):
		return lighting
	var raw_l: Array = lighting.get("point_lights", [])
	if raw_l.is_empty():
		return lighting
	var filt: Array = []
	for l in raw_l:
		if bool(l.get("fow_ignore", false)):
			filt.append(l)
			continue
		var p: Vector3 = l.get("pos_vs", Vector3.ZERO)
		if not bool(_fow.call("is_visible", p.x, p.y)):
			continue
		filt.append(l)
	var out_l: Dictionary = lighting.duplicate(false)
	out_l["point_lights"] = filt
	return out_l


## O(1) 128-bit BUILD_GRID overlay (up to 11x11 per-cell green/red coloring with zero shader loops!).
func set_build_grid(origin_xy: Vector2, cols: int, rows: int, cell_vox: float, valid_mask_bits: PackedInt32Array) -> void:
	_build_grid_enabled = cols > 0 and rows > 0
	_build_grid_rect = Vector4(origin_xy.x, origin_xy.y, maxf(2.0, cell_vox), 1.0)
	_build_grid_dims = Vector2i(clampi(cols, 0, 11), clampi(rows, 0, 11))
	var w0: int = valid_mask_bits[0] if valid_mask_bits.size() > 0 else 0
	var w1: int = valid_mask_bits[1] if valid_mask_bits.size() > 1 else 0
	var w2: int = valid_mask_bits[2] if valid_mask_bits.size() > 2 else 0
	var w3: int = valid_mask_bits[3] if valid_mask_bits.size() > 3 else 0
	_build_grid_mask = Vector4i(w0, w1, w2, w3)


func clear_build_grid() -> void:
	_build_grid_enabled = false
	_build_grid_dims = Vector2i.ZERO
	_build_grid_mask = Vector4i.ZERO


## <=32 Hill-Conforming 1:1 Tactical Ground Decals (type: 0=SELECTION_RING, 1=RANGE_CIRCLE, 2=MOVE_MARKER).
func set_ground_decals(decals: Array) -> void:
	var cnt: int = mini(32, decals.size())
	_ground_decal_count = cnt
	if _ground_decals_pos_rt.size() != 32:
		_ground_decals_pos_rt.resize(32)
		_ground_decals_col_p.resize(32)
	for i in range(32):
		if i < cnt:
			var d: Dictionary = decals[i]
			var xy_v = d.get("pos_xy", Vector2.ZERO)
			var px: float = xy_v.x if (xy_v is Vector2 or xy_v is Vector3) else 0.0
			var py: float = xy_v.y if (xy_v is Vector2 or xy_v is Vector3) else 0.0
			var r: float = maxf(2.0, float(d.get("radius", 16.0)))
			var t_raw = d.get("type", 0)
			var t_i: int = 0
			if t_raw is int:
				t_i = clampi(int(t_raw), 0, 2)
			else:
				var ts := str(t_raw).to_lower()
				if ts == "range_circle" or ts == "range": t_i = 1
				elif ts == "move_marker" or ts == "move": t_i = 2
			var col: Color = d.get("color", Color(0.20, 0.94, 0.44, 1.0))
			var al: float = clampf(float(d.get("alpha", col.a)), 0.0, 1.0)
			_ground_decals_pos_rt[i] = Vector4(px, py, r, float(t_i))
			_ground_decals_col_p[i] = Vector4(col.r, col.g, col.b, al)
		else:
			_ground_decals_pos_rt[i] = Vector4.ZERO
			_ground_decals_col_p[i] = Vector4.ZERO


func sync_fow_to_material(mat: ShaderMaterial) -> void:
	if mat == null:
		return
	var en: bool = _fow != null
	mat.set_shader_parameter("fow_enabled", en)
	if en:
		mat.set_shader_parameter("fow_tex", _fow.call("get_texture"))
		mat.set_shader_parameter("fow_bounds", _fow.call("get_bounds_vec4"))


func sync_tactical_overlays_to_material(mat: ShaderMaterial) -> void:
	if mat == null:
		return
	sync_fow_to_material(mat)
	mat.set_shader_parameter("build_grid_enabled", _build_grid_enabled)
	if _build_grid_enabled:
		mat.set_shader_parameter("build_grid_rect", _build_grid_rect)
		mat.set_shader_parameter("build_grid_dims", _build_grid_dims)
		mat.set_shader_parameter("build_grid_valid_mask", _build_grid_mask)
	mat.set_shader_parameter("decal_count", _ground_decal_count)
	if _ground_decal_count > 0:
		mat.set_shader_parameter("decal_pos_rt", _ground_decals_pos_rt)
		mat.set_shader_parameter("decal_col_p", _ground_decals_col_p)


## Keep the Layer-2 Terrain EntityID mirror & GPU height texture synchronized after any `rebuild_mesh()`.
func sync_terrain_mesh(_new_mesh: Mesh = null) -> void:
	if _terrain != null and is_instance_valid(_terrain) and _terrain_id_mirror != null and is_instance_valid(_terrain_id_mirror):
		_terrain_id_mirror.mesh = _terrain.mesh
		_terrain_id_mirror.transform = _terrain.transform
		_terrain_id_mirror.custom_aabb = _terrain.custom_aabb
	_bind_terrain_height_tex()


func _bind_terrain_height_tex() -> void:
	if _terrain == null or not is_instance_valid(_terrain) or _terrain_mat == null:
		return
	if not _terrain.has_method("get_height_texture") or not _terrain.has_method("get_terrain_grid_info"):
		return
	var htex: Texture2D = _terrain.call("get_height_texture")
	var ginfo: Dictionary = _terrain.call("get_terrain_grid_info")
	var has_tex: bool = htex != null
	for m in [_terrain_mat, _terrain_id_mat]:
		if m == null:
			continue
		m.set_shader_parameter("has_height_tex", has_tex)
		if has_tex:
			m.set_shader_parameter("terrain_height_tex", htex)
			m.set_shader_parameter("terrain_grid_info", ginfo["info_vec4"])
			m.set_shader_parameter("terrain_grid_d", float(ginfo["grid_d_m1"]))


## Attach a HeightMapTerrain (or any MeshInstance3D ground mesh): applies terrain_pixel.gdshader,
## binds the RG16F Shadow Mask Texture2DRD, and creates its auto-synced Layer 2 EntityID mirror.
func attach_terrain(terrain: MeshInstance3D) -> void:
	ensure_initialized()
	if _terrain != null and is_instance_valid(_terrain) and _terrain != terrain:
		if _terrain.has_signal("mesh_rebuilt") and _terrain.is_connected("mesh_rebuilt", Callable(self, "sync_terrain_mesh")):
			_terrain.disconnect("mesh_rebuilt", Callable(self, "sync_terrain_mesh"))
	_terrain = terrain
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	var shd_path: String = base_dir.path_join("terrain_pixel.gdshader")
	var terrain_shd: Shader = _VoxelWorldBatch3D._load_shader_safe(shd_path)
	var rev_z: bool = _VoxelWorldBatch3D.detect_reversed_z()

	_terrain_mat = ShaderMaterial.new()
	_terrain_mat.shader = terrain_shd
	_terrain_mat.set_shader_parameter("u_reversed_z", rev_z)
	_terrain_mat.set_shader_parameter("depth_range", DEPTH_RANGE)
	_terrain_mat.set_shader_parameter("entity_id_pass", false)

	_terrain_id_mat = ShaderMaterial.new()
	_terrain_id_mat.shader = terrain_shd
	_terrain_id_mat.set_shader_parameter("u_reversed_z", rev_z)
	_terrain_id_mat.set_shader_parameter("depth_range", DEPTH_RANGE)
	_terrain_id_mat.set_shader_parameter("entity_id_pass", true)

	terrain.layers = 1
	terrain.material_override = _terrain_mat
	add_world_node(terrain, 1)
	if terrain.mesh == null and terrain.has_method("rebuild_mesh"):
		terrain.call("rebuild_mesh")

	if _terrain_id_mirror != null and is_instance_valid(_terrain_id_mirror):
		_terrain_id_mirror.queue_free()
	_terrain_id_mirror = MeshInstance3D.new()
	_terrain_id_mirror.name = "TerrainEntityIDMirror"
	_terrain_id_mirror.layers = 2
	_terrain_id_mirror.mesh = terrain.mesh
	_terrain_id_mirror.transform = terrain.transform
	_terrain_id_mirror.custom_aabb = terrain.custom_aabb
	_terrain_id_mirror.material_override = _terrain_id_mat
	main_viewport.add_child(_terrain_id_mirror)
	if terrain.has_signal("mesh_rebuilt") and not terrain.is_connected("mesh_rebuilt", Callable(self, "sync_terrain_mesh")):
		terrain.connect("mesh_rebuilt", Callable(self, "sync_terrain_mesh"))
	if terrain.has_signal("height_field_updated") and not terrain.is_connected("height_field_updated", Callable(self, "_on_terrain_height_updated")):
		terrain.connect("height_field_updated", Callable(self, "_on_terrain_height_updated"))
	_bind_terrain_height_tex()
	_bind_terrain_shadow_tex()
	if _env_module != null and is_instance_valid(_env_module):
		_env_module.set("terrain", terrain)
		var env_wz: float = float(_env_module.get("water_level_z"))
		if env_wz > -900.0 and terrain.has_method("set_water_level") and absf(float(terrain.get("water_level_z")) - env_wz) > 1e-4:
			terrain.call("set_water_level", env_wz)


func _on_terrain_height_updated(_dirty_rect: Rect2i) -> void:
	_bind_terrain_height_tex()


func _bind_terrain_shadow_tex() -> void:
	if _terrain_mat == null or batch == null or batch.rd_baker == null or not batch.rd_baker.is_rd_available():
		return
	var shd_tex: Texture2DRD = batch.rd_baker.get_shadow_mask_texture()
	if shd_tex != null and shd_tex.texture_rd_rid.is_valid():
		_terrain_mat.set_shader_parameter("shadow_mask_tex", shd_tex)
		if _terrain_id_mat != null:
			_terrain_id_mat.set_shader_parameter("shadow_mask_tex", shd_tex)


func set_camera(center_vs: Vector3, yaw_rad: float, zoom: float = 1.0, elev_deg: float = 42.8) -> void:
	ensure_initialized()
	cam_center_vs = center_vs
	cam_yaw_rad = yaw_rad
	cam_zoom = maxf(0.15, zoom)
	cam_elev_deg = clampf(elev_deg, 15.0, 85.0)
	_sync_cameras()


## Return logical Control pixel size (falls back to 1280x720 in headless/unlaid-out tests).
func get_display_size() -> Vector2:
	var sz: Vector2 = size
	if sz.x > 1.0 and sz.y > 1.0:
		return sz
	return Vector2(1280.0, 720.0)


func get_world_view_size() -> Vector2:
	var dsz: Vector2 = get_display_size()
	var aspect: float = dsz.x / maxf(1.0, dsz.y)
	var wh: float = float(art_base_height) / maxf(0.15, cam_zoom)
	return Vector2(wh * aspect, wh)


func _compute_viewport_px_size() -> Vector2i:
	var dsz: Vector2 = get_display_size()
	var aspect: float = dsz.x / maxf(1.0, dsz.y)
	var wv_h: float = float(art_base_height) / maxf(0.15, cam_zoom)
	var vp_h: int = clampi(int(round(wv_h)), 120, max_viewport_height)
	var vp_w: int = int(round(float(vp_h) * aspect))
	# Preserve exact display aspect even when ultrawide 21:9/32:9 hits max_viewport_width!
	if vp_w > max_viewport_width:
		vp_w = max_viewport_width
		vp_h = maxi(120, int(round(float(vp_w) / aspect)))
	elif vp_w < 160:
		vp_w = 160
		vp_h = mini(max_viewport_height, maxi(120, int(round(float(vp_w) / aspect))))
	return Vector2i(vp_w, vp_h)


func get_logical_viewport_size() -> Vector2i:
	return _logical_vp_sz


func get_render_center_vs() -> Vector3:
	return _render_center_vs


func get_present_center_vs() -> Vector3:
	return _present_center_vs


func add_camera_trauma(amount: float) -> void:
	_trauma = clampf(_trauma + maxf(0.0, amount), 0.0, 1.0)
	_recompute_trauma_px()
	_sync_cameras()


func get_trauma() -> float:
	return _trauma


func get_trauma_px() -> Vector2i:
	return _trauma_px


func _recompute_trauma_px() -> void:
	if _trauma <= 0.001:
		_trauma = 0.0
		_trauma_px = Vector2i.ZERO
		return
	var shake: float = _trauma * _trauma
	var max_px: float = 8.0 * shake
	var ox: int = int(round(max_px * cos(_trauma_phase * 37.0 + 0.7)))
	var oy: int = int(round(max_px * sin(_trauma_phase * 53.0 + 1.1)))
	if max_px >= 0.5 and ox == 0 and oy == 0:
		ox = 1
	_trauma_px = Vector2i(ox, oy)


func get_subtexel_offset_px() -> Vector2:
	return _subtexel_offset_px


func _get_camera_basis_vs() -> Dictionary:
	var elev_rad: float = deg_to_rad(cam_elev_deg)
	var sin_e: float = maxf(0.15, sin(elev_rad))
	var cos_e: float = cos(elev_rad)
	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)
	return {
		"elev_rad": elev_rad,
		"sin_e": sin_e,
		"cos_e": cos_e,
		"right": Vector3(cy, -sy, 0.0),
		"up": Vector3(-sy * sin_e, -cy * sin_e, cos_e).normalized(),
		"to_cam": Vector3(sy * cos_e, cy * cos_e, sin_e).normalized(),
	}


func _sync_cameras() -> void:
	if main_camera == null or entity_id_camera == null:
		return
	var b: Dictionary = _get_camera_basis_vs()
	var wv: Vector2 = get_world_view_size()
	_logical_vp_sz = _compute_viewport_px_size()
	var alloc_sz: Vector2i = Vector2i(_logical_vp_sz.x + 2, _logical_vp_sz.y + 2) if enable_texel_snap else _logical_vp_sz
	if main_viewport != null and main_viewport.size != alloc_sz:
		main_viewport.size = alloc_sz
		entity_id_viewport.size = alloc_sz

	var texel_world: float = wv.y / maxf(1.0, float(_logical_vp_sz.y))
	var ground_fwd := Vector3(sin(cam_yaw_rad), cos(cam_yaw_rad), 0.0)
	if enable_texel_snap:
		var u_cam: float = cam_center_vs.dot(b["right"])
		var v_cam: float = cam_center_vs.dot(b["up"])
		var u_snap: float = round(u_cam / texel_world) * texel_world
		var v_snap: float = round(v_cam / texel_world) * texel_world
		var fx: float = (u_cam - u_snap) / texel_world
		var fy: float = (v_cam - v_snap) / texel_world
		_subtexel_offset_px = Vector2(fx, fy)
		# Ground-plane horizontal snap (`_render_center_vs.z == cam_center_vs.z`):
		# produces identical (-fx*t, -fy*t) screen shift AND keeps shadow mask 1:1 (0% shadow swimming)!
		_render_center_vs = cam_center_vs - (b["right"] as Vector3) * (fx * texel_world) + ground_fwd * (fy * texel_world / float(b["sin_e"]))
		var ortho_h: float = texel_world * float(alloc_sz.y)
		var ortho_w: float = texel_world * float(alloc_sz.x)
		_ortho_world_sz = Vector2(ortho_w, ortho_h)
		if _display_mat != null:
			_display_mat.set_shader_parameter("uv_scale", Vector2(wv.x / ortho_w, wv.y / ortho_h))
			_display_mat.set_shader_parameter("uv_offset", Vector2(fx / float(alloc_sz.x), -fy / float(alloc_sz.y)))
			_display_mat.set_shader_parameter("sharp_aa", sharp_bilinear_upscale)
	else:
		_subtexel_offset_px = Vector2.ZERO
		_render_center_vs = cam_center_vs
		_ortho_world_sz = wv
		if _display_mat != null:
			_display_mat.set_shader_parameter("uv_scale", Vector2.ONE)
			_display_mat.set_shader_parameter("uv_offset", Vector2.ZERO)
			_display_mat.set_shader_parameter("sharp_aa", sharp_bilinear_upscale)

	var trauma_world := Vector3.ZERO
	if _trauma_px != Vector2i.ZERO:
		trauma_world = (b["right"] as Vector3) * (float(_trauma_px.x) * texel_world) - ground_fwd * (float(_trauma_px.y) * texel_world / float(b["sin_e"]))
	_present_center_vs = _render_center_vs + trauma_world
	_present_cam_center_vs = cam_center_vs + trauma_world

	if display_rect != null:
		display_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR if sharp_bilinear_upscale else CanvasItem.TEXTURE_FILTER_NEAREST

	var cam_pos_vs: Vector3 = _present_center_vs + (b["to_cam"] as Vector3) * CAM_DIST
	var cam_pos_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(cam_pos_vs)
	var right_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(b["right"])
	var up_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(b["up"])
	var back_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(b["to_cam"])
	var xf := Transform3D(Basis(right_gd, up_gd, back_gd), cam_pos_gd)

	main_camera.transform = xf
	main_camera.size = _ortho_world_sz.y
	entity_id_camera.transform = xf
	entity_id_camera.size = _ortho_world_sz.y
	if _env_module != null and is_instance_valid(_env_module) and _env_module.has_method("sync_reflection_camera"):
		_env_module.call("sync_reflection_camera", alloc_sz, _ortho_world_sz.y, _present_center_vs, cam_yaw_rad, float(b["elev_rad"]), CAM_DIST, CAM_NEAR, CAM_FAR)


## Single-call frame update: resizes aspect-matched SubViewports, syncs texel-snapped cameras & terrain
## shadows, and executes the full Path B hybrid batch render (`Impostors + OBB + RG16F Shadows + 9/9 Icons`).
func render_frame(
	entities: Array,
	lighting: Dictionary,
	dt_sec: float,
	camera_opts: Dictionary = {}
) -> Dictionary:
	ensure_initialized()
	_recompute_trauma_px()
	_sync_cameras()
	_render_frame_counter += 1
	_cached_eid_img = null

	var cam_dict: Dictionary = {
		"center_vs": _present_center_vs,
		"yaw_rad": cam_yaw_rad,
		"elev_rad": deg_to_rad(cam_elev_deg),
		"art_w": int(round(_ortho_world_sz.x)),
		"art_h": int(round(_ortho_world_sz.y)),
		"zoom": cam_zoom,
		"depth_range": DEPTH_RANGE,
		"is_turning": bool(camera_opts.get("is_turning", false)),
		"force_raymarch": bool(camera_opts.get("force_raymarch", false)),
		"enable_icon_melt": bool(camera_opts.get("enable_icon_melt", true)),
		"simulate_rd_resident": bool(camera_opts.get("simulate_rd_resident", false)),
		"terrain_node": _terrain,
	}
	var render_entities: Array = entities
	if _env_module != null and is_instance_valid(_env_module):
		# Advance 6-DOF debris BEFORE fetching entities so tumbling parts have 0-Frame lag vs splashes & wreck_mask!
		if _env_module.has_method("step_debris"):
			_env_module.call("step_debris", dt_sec)
		if _env_module.has_method("get_debris_entities"):
			var deb: Array = _env_module.call("get_debris_entities")
			if not deb.is_empty():
				render_entities = entities.duplicate()
				render_entities.append_array(deb)

	# Unified Maphack-Proof FOW filter across render, 8/9 reflections, debris & battle PointLights!
	render_entities = _filter_fow_entities(render_entities)
	var eff_lighting: Dictionary = _filter_fow_lighting(lighting)

	# v1.4.3 L2-Hot 256x256 R16F Hero PointLight Blocker (0.000 ms when no hero_shadow lights OR stationary!)
	var has_any_hero_light: bool = false
	for l in (eff_lighting.get("point_lights", []) as Array):
		if bool(l.get("hero_shadow", false)):
			has_any_hero_light = true
			break
	if has_any_hero_light and _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("update_hero_blocker"):
		_terrain.call("update_hero_blocker", _render_center_vs, render_entities, batch)
		if eff_lighting == lighting:
			eff_lighting = lighting.duplicate(false)
		eff_lighting["_hero_blocker_tex"] = _terrain.call("get_hero_blocker_texture")
		eff_lighting["_hero_blocker_params"] = _terrain.call("get_hero_blocker_params")

	var tel: Dictionary = batch.update_frame(render_entities, cam_dict, eff_lighting, dt_sec)
	if _env_module != null and is_instance_valid(_env_module):
		_env_module.call("step_frame", _render_center_vs, dt_sec, float(batch.icon_melt_u))
		if batch.has_method("sync_env_surf_uniforms"):
			batch.call("sync_env_surf_uniforms", _env_module)
		_env_module.call(
			"update_visuals", render_entities, eff_lighting, tel["shadow_layout"],
			_present_center_vs, cam_yaw_rad, deg_to_rad(cam_elev_deg), cam_zoom, _ortho_world_sz, DEPTH_RANGE, _render_center_vs
		)
		var env_dc: int = int(_env_module.call("get_active_draw_calls"))
		tel["draw_calls_env"] = env_dc
		tel["draw_calls_total"] = int(tel["draw_calls_total"]) + env_dc
	else:
		tel["draw_calls_env"] = 0
	if _vfx_director != null and is_instance_valid(_vfx_director):
		var b_vfx: Dictionary = _get_camera_basis_vs()
		var vfx_dc: int = int(_vfx_director.call("step_and_upload", dt_sec, float(batch.icon_melt_u), b_vfx["to_cam"], _fow))
		tel["draw_calls_vfx"] = vfx_dc
		tel["draw_calls_total"] = int(tel["draw_calls_total"]) + vfx_dc
	else:
		tel["draw_calls_vfx"] = 0
	_sync_terrain_uniforms(tel["shadow_layout"], eff_lighting)
	_sync_compositors(eff_lighting)
	if _trauma > 0.0 and dt_sec > 0.0:
		_trauma_phase += dt_sec
		_trauma = maxf(0.0, _trauma - trauma_decay_rate * dt_sec)
	return tel


func _sync_compositors(lighting: Dictionary) -> void:
	var b: Dictionary = _get_camera_basis_vs()
	var sun_az_rad: float = deg_to_rad(float(lighting.get("sun_az_deg", batch.sun_azimuth_deg if batch != null else 315.0)))
	var sun_el_rad: float = deg_to_rad(clampf(float(lighting.get("sun_el_deg", batch.sun_elevation_deg if batch != null else 52.0)), 28.0, 85.0))
	var sun_vr_az: float = sun_az_rad + cam_yaw_rad
	var sun_dir_vr := Vector3(cos(sun_el_rad) * cos(sun_vr_az), cos(sun_el_rad) * sin(sun_vr_az), sin(sun_el_rad)).normalized()
	var is_rev_z: bool = _VoxelWorldBatch3D.detect_reversed_z()

	var eff_bloom: float = _last_bloom_eff
	if lighting.has("bloom_eff"):
		eff_bloom = float(lighting["bloom_eff"])
	elif postfx_effect != null and absf(float(postfx_effect.get("bloom_eff")) - _last_bloom_eff) > 1e-5:
		eff_bloom = float(postfx_effect.get("bloom_eff"))
	elif outline_effect != null and absf(float(outline_effect.get("bloom_eff")) - _last_bloom_eff) > 1e-5:
		eff_bloom = float(outline_effect.get("bloom_eff"))
	_last_bloom_eff = eff_bloom

	if outline_effect != null and outline_effect.has_method("sync_frame_state"):
		var out_p := {
			"bloom_eff": eff_bloom,
			"cam_center_vs": _present_center_vs,
			"ortho_world_sz": _ortho_world_sz,
			"cam_yaw_rad": cam_yaw_rad,
			"elev_rad": float(b["elev_rad"]),
			"depth_range": DEPTH_RANGE,
			"sun_dir_vr": sun_dir_vr,
			"is_reversed_z": is_rev_z,
			"fow_enabled": _fow != null,
			"fow_texture": _fow.call("get_texture") if _fow != null else null,
			"fow_bounds": _fow.call("get_bounds_vec4") if _fow != null else Vector4(512.0, 512.0, 1.0 / 1024.0, 1.0 / 1024.0),
		}
		for k in ["outline_mode", "outline_color", "select_color", "oshao_eff", "oscs_strength", "crease_strength", "mist_density", "mist_base_z", "mist_falloff_h", "mist_color"]:
			if lighting.has(k):
				out_p[k] = lighting[k]
		outline_effect.call("sync_frame_state", out_p)

	if postfx_effect != null and postfx_effect.has_method("sync_frame_state"):
		var pfx_p := {
			"bloom_eff": eff_bloom,
			"depth_range": DEPTH_RANGE,
			"depth_span": DEPTH_RANGE.y - DEPTH_RANGE.x,
			"is_reversed_z": is_rev_z,
		}
		if lighting.has("hdr_threshold"):
			pfx_p["hdr_threshold"] = float(lighting["hdr_threshold"])
		postfx_effect.call("sync_frame_state", pfx_p)


func _sync_terrain_uniforms(shadow_layout: Dictionary, lighting: Dictionary) -> void:
	if _terrain_mat == null:
		return
	if _terrain != null and is_instance_valid(_terrain):
		if _terrain.has_method("flush_gpu_height_if_dirty"):
			_terrain.call("flush_gpu_height_if_dirty")
		if _terrain.has_method("sync_sliding_origin"):
			_terrain.call("sync_sliding_origin", _render_center_vs)
			if _terrain_id_mirror != null and is_instance_valid(_terrain_id_mirror):
				_terrain_id_mirror.position = _terrain.position
	_bind_terrain_height_tex()
	if _terrain_mat.get_shader_parameter("shadow_mask_tex") == null:
		_bind_terrain_shadow_tex()
	var b: Dictionary = _get_camera_basis_vs()
	var sun_az_rad: float = deg_to_rad(float(lighting.get("sun_az_deg", batch.sun_azimuth_deg)))
	var sun_el_rad: float = deg_to_rad(clampf(float(lighting.get("sun_el_deg", batch.sun_elevation_deg)), 28.0, 85.0))
	var sun_vr_az: float = sun_az_rad + cam_yaw_rad
	var sun_dir_vr := Vector3(cos(sun_el_rad) * cos(sun_vr_az), cos(sun_el_rad) * sin(sun_vr_az), sin(sun_el_rad)).normalized()
	var eff_shd: float = float(lighting.get("shadow_strength", 0.58)) * (1.0 - float(batch.icon_melt_u))
	var clip_inner: float = float(_terrain.call("get_clipmap_inner_half")) if (_terrain != null and is_instance_valid(_terrain) and _terrain.has_method("get_clipmap_inner_half")) else 0.0

	for m in [_terrain_mat, _terrain_id_mat]:
		if m == null:
			continue
		m.set_shader_parameter("clipmap_inner_half", clip_inner)
		m.set_shader_parameter("cam_center_vs", _present_center_vs)
		m.set_shader_parameter("cam_to_cam_vs", b["to_cam"])
		m.set_shader_parameter("cam_yaw_rad", cam_yaw_rad)
		m.set_shader_parameter("elev_rad", float(b["elev_rad"]))
		m.set_shader_parameter("sun_dir_vr", sun_dir_vr)
		m.set_shader_parameter("sun_color", lighting.get("sun_color", Vector3(1.0, 0.96, 0.88)))
		m.set_shader_parameter("ambient_color", lighting.get("ambient_color", Vector3(0.35, 0.39, 0.46)))
		m.set_shader_parameter("shadow_strength", eff_shd)
		m.set_shader_parameter("k_throw_world", shadow_layout["k_throw_world"])
		m.set_shader_parameter("shadow_uv_xform", shadow_layout["uv_xform"])
	_VoxelWorldBatch3D.sync_point_lights_to_material(_terrain_mat, lighting)
	sync_tactical_overlays_to_material(_terrain_mat)
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("has_splat_map") and bool(_terrain.call("has_splat_map")):
		_terrain_mat.set_shader_parameter("has_splat_tex", true)
		_terrain_mat.set_shader_parameter("splat_tex", _terrain.call("get_splat_texture"))
		_terrain_mat.set_shader_parameter("biome_c0", _terrain.get("biome_c0"))
		_terrain_mat.set_shader_parameter("biome_c1", _terrain.get("biome_c1"))
		_terrain_mat.set_shader_parameter("biome_c2", _terrain.get("biome_c2"))
		_terrain_mat.set_shader_parameter("biome_c3", _terrain.get("biome_c3"))
	else:
		_terrain_mat.set_shader_parameter("has_splat_tex", false)
	if _env_module != null and is_instance_valid(_env_module):
		_env_module.call("sync_terrain_env_uniforms", _terrain_mat)
	else:
		_terrain_mat.set_shader_parameter("env_surf_enabled", false)


## Convert screen pixel delta into exact VoxelStack XY ground pan (`ground(p + delta) - ground(p)`),
## accounting for `cam_yaw_rad`, `cam_zoom`, display aspect, and `1 / sin(elev_rad)` foreshortening.
## Sign convention: for mouse-drag panning, subtract (`cam_center_vs -= Vector3(pan.x, pan.y, 0.0)`);
## for directional screen-space movement, add (`+=`).
func screen_delta_to_world_pan(delta_px: Vector2) -> Vector2:
	var dsz: Vector2 = get_display_size()
	var wv: Vector2 = get_world_view_size()
	var b: Dictionary = _get_camera_basis_vs()
	var dx_cam: float = delta_px.x * (wv.x / maxf(1.0, dsz.x))
	var dy_cam: float = delta_px.y * (wv.y / maxf(1.0, dsz.y)) / float(b["sin_e"])
	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)
	return Vector2(dx_cam * cy + dy_cam * sy, -dx_cam * sy + dy_cam * cy)


## Closed-Loop AI Scene Audit: call inside `--headless --quit-after 3` to verify live visibility,
## physical terrain grounding (via `min_z_bot_vs`, exempting aircraft & planted building foundations),
## project.godot `[rendering]` contract, debug warnings, and EntityID / Handback budgets!
func run_scene_audit(
	entities: Array,
	lighting: Dictionary = {},
	height_fn: Callable = Callable(),
	camera_opts: Dictionary = {}
) -> Dictionary:
	ensure_initialized()
	var tel: Dictionary = render_frame(entities, lighting, 1.0 / 60.0, camera_opts)
	var issues: Array[String] = []

	# 1. Verify runtime project.godot [rendering] contract
	var rm: String = str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "forward_plus")).to_lower()
	var tex_f: int = int(ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter", 1))
	var msaa: int = int(ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_3d", 0))
	var ssaa: int = int(ProjectSettings.get_setting("rendering/anti_aliasing/quality/screen_space_aa", 0))
	var settings_ok: bool = (rm == "forward_plus" or rm == "mobile") and tex_f == 0 and msaa == 0 and ssaa == 0
	if not settings_ok:
		issues.append("project.godot [rendering] mismatch (method=%s, tex_filter=%d, msaa_3d=%d, ssaa=%d); set forward_plus, default_texture_filter=0, msaa_3d=0, screen_space_aa=0." % [rm, tex_f, msaa, ssaa])

	# 2. Surface any warn-once debug diagnostics from VoxelWorldBatch3D
	var dbg_warns: Dictionary = batch.get_debug_warnings()
	for wk in dbg_warns.keys():
		issues.append(str(dbg_warns[wk]))

	# 3. Screen visibility & coverage ratio
	var dsz: Vector2 = get_display_size()
	var screen_rect := Rect2(Vector2.ZERO, dsz)
	var on_screen_cnt: int = 0
	var ground_fn: Callable = height_fn
	if not ground_fn.is_valid() and _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("sample_height"):
		ground_fn = Callable(_terrain, "sample_height")

	var ground_pen_ids: Array[String] = []
	for ei in range(entities.size()):
		var ent: Dictionary = entities[ei]
		var eid_s: String = str(ent.get("id", ei))
		var pb: Dictionary = batch.get_entity_pick_bounds_vs(ent)
		if screen_rect.has_point(world_to_screen(pb["visual_center_vs"])):
			on_screen_cnt += 1
		if ground_fn.is_valid() and int(ent.get("caster_layer", 0)) == 0 and not bool(ent.get("is_overhang", false)):
			var p_vs: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			var gz: float = float(ground_fn.call(p_vs.x, p_vs.y))
			if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("sample_height_layered"):
				var lay_g: Dictionary = _terrain.call("sample_height_layered", p_vs.x, p_vs.y, p_vs.z)
				if bool(lay_g.get("on_platform", false)):
					gz = float(lay_g["z"])
			var bottom_z: float = p_vs.z + float(pb["min_z_bot_vs"])
			var is_bldg: bool = bool(ent.get("is_static_building", false))
			if bottom_z > gz + 6.0:
				ground_pen_ids.append(eid_s)
				issues.append("Entity '%s' floats %.1f vox above terrain (bottom_z=%.1f vs ground=%.1f); set pos_vs.z from terrain.sample_height(x, y)." % [eid_s, bottom_z - gz, bottom_z, gz])
			elif (not is_bldg) and bottom_z < gz - 4.0:
				ground_pen_ids.append(eid_s)
				issues.append("Ground unit '%s' is sunk %.1f vox below terrain (bottom_z=%.1f vs ground=%.1f); check ChassisSpringODE or sample_height(x, y)." % [eid_s, gz - bottom_z, bottom_z, gz])

	var cov_ratio: float = float(on_screen_cnt) / float(entities.size()) if entities.size() > 0 else 1.0
	if entities.size() > 0 and int(tel["parts_visible"]) == 0 and int(tel["icons_visible"]) == 0:
		issues.append("All %d entities are off-screen or unregistered (parts_visible=0, icons_visible=0); check rig.set_camera() center_vs and asset_id." % entities.size())
	if int(tel["eid_overflow_count"]) > 0:
		issues.append("EntityID 10-bit slot pool overflowed (%d visible units > 1023); zoom out to 9/9 Strategic Icons or reduce visible cluster density." % int(tel["eid_overflow_count"]))
	if int(tel["chatter_count"]) > 0:
		issues.append("HandbackController recorded %d chatter events; verify no RigidBody3D jitter is driving unit orientation." % int(tel["chatter_count"]))
	var env_tel: Dictionary = {}
	var rd_live: bool = (batch.rd_baker != null and batch.rd_baker.is_rd_available()) or bool(camera_opts.get("simulate_rd_resident", false))
	if _env_module != null and is_instance_valid(_env_module):
		env_tel = _env_module.call("get_telemetry")
		var wrv: SubViewport = _env_module.get("water_reflection_viewport")
		if wrv != null and wrv.get_index() >= main_viewport.get_index():
			issues.append("WaterReflectionViewport index (%d) must precede ArtPixelViewport (%d) for 0-Frame reflection parity!" % [wrv.get_index(), main_viewport.get_index()])
		if rd_live:
			var extra_dc: int = int(tel.get("draw_calls_vfx", 0)) + int(tel.get("draw_calls_destructible", 0))
			var in_full_melt: bool = bool(tel.get("in_strategic_zoom", false)) and float(tel.get("icon_melt_u", 0.0)) >= 0.99
			var dc_budget: int = (4 if in_full_melt else 14) + extra_dc
			if int(tel["draw_calls_total"]) > dc_budget:
				issues.append("Honest draw_calls_total (%d, env=%d) exceeded RTS budget (<= %d)." % [int(tel["draw_calls_total"]), int(tel.get("draw_calls_env", 0)), dc_budget])

	return {
		"ok": issues.is_empty(),
		"issues": issues,
		"warnings_count": dbg_warns.size(),
		"entity_count": entities.size(),
		"parts_visible": int(tel["parts_visible"]),
		"icons_visible": int(tel["icons_visible"]),
		"screen_coverage_ratio": cov_ratio,
		"draw_calls_total": int(tel["draw_calls_total"]),
		"draw_calls_env": int(tel.get("draw_calls_env", 0)),
		"chatter_count": int(tel["chatter_count"]),
		"eid_slots_used": int(tel["eid_slots_used"]),
		"eid_overflow_count": int(tel["eid_overflow_count"]),
		"ground_penetration_ids": ground_pen_ids,
		"project_settings_ok": settings_ok,
		"rd_headless_fallback": not rd_live,
		"env_telemetry": env_tel,
	}


## Project a VoxelStack Z-up world position to Control local screen pixels (exact on any aspect ratio!).
func world_to_screen(world_vs: Vector3) -> Vector2:
	var dsz: Vector2 = get_display_size()
	var wv: Vector2 = get_world_view_size()
	var b: Dictionary = _get_camera_basis_vs()
	var rel: Vector3 = world_vs - _present_cam_center_vs
	var sx: float = rel.dot(b["right"])
	var sy_up: float = rel.dot(b["up"])
	var ndc_x: float = sx / maxf(1e-4, wv.x * 0.5)
	var ndc_y: float = sy_up / maxf(1e-4, wv.y * 0.5)
	return Vector2((ndc_x * 0.5 + 0.5) * dsz.x, (-ndc_y * 0.5 + 0.5) * dsz.y)


## Texel-Snapped HUD Screen Anchor Rect (`< 0.5` display-px lock during diagonal sub-texel pans!).
## Projects the entity's tight active-frame bounds into ArtPixelViewport coordinates relative to `_render_center_vs`,
## snaps the anchor to integer art-pixels, and applies the exact inverse of `_display_mat`'s `uv_scale + uv_offset`.
func get_entity_hud_rect_px(entity: Dictionary, snap_to_art_grid: bool = true) -> Rect2:
	ensure_initialized()
	var dsz: Vector2 = get_display_size()
	var b: Dictionary = _get_camera_basis_vs()
	var pb: Dictionary = batch.get_entity_pick_bounds_vs(entity) if batch != null else {
		"visual_center_vs": entity.get("pos_vs", Vector3.ZERO),
		"radius_vs": 16.0, "min_z_bot_vs": 0.0, "max_z_top_vs": 16.0,
	}
	var p_vs: Vector3 = entity.get("pos_vs", Vector3.ZERO)
	var rad: float = float(pb["radius_vs"])
	var top_vs := Vector3(p_vs.x, p_vs.y, p_vs.z + float(pb["max_z_top_vs"]))
	var bot_vs := Vector3(p_vs.x, p_vs.y, p_vs.z + float(pb["min_z_bot_vs"]))

	var alloc_sz: Vector2 = Vector2(main_viewport.size) if (main_viewport != null and main_viewport.size.x > 0) else Vector2(_logical_vp_sz)
	var ortho_sz: Vector2 = _ortho_world_sz if (_ortho_world_sz.x > 1.0 and _ortho_world_sz.y > 1.0) else get_world_view_size()
	var uv_scale: Vector2 = _display_mat.get_shader_parameter("uv_scale") if (_display_mat != null and _display_mat.get_shader_parameter("uv_scale") is Vector2) else Vector2.ONE
	var uv_offset: Vector2 = _display_mat.get_shader_parameter("uv_offset") if (_display_mat != null and _display_mat.get_shader_parameter("uv_offset") is Vector2) else Vector2.ZERO

	# Project into SubViewport pixel space relative to snapped `_present_center_vs`
	var rel_top: Vector3 = top_vs - _present_center_vs
	var rel_bot: Vector3 = bot_vs - _present_center_vs
	var vp_cx: float = (rel_top.dot(b["right"]) / maxf(1e-4, ortho_sz.x) + 0.5) * alloc_sz.x
	var vp_top_y: float = (-rel_top.dot(b["up"]) / maxf(1e-4, ortho_sz.y) + 0.5) * alloc_sz.y
	var vp_bot_y: float = (-rel_bot.dot(b["up"]) / maxf(1e-4, ortho_sz.y) + 0.5) * alloc_sz.y
	var vp_hw: float = (rad / maxf(1e-4, ortho_sz.x)) * alloc_sz.x
	if snap_to_art_grid and enable_texel_snap:
		vp_cx = round(vp_cx)
		vp_top_y = round(vp_top_y)
		vp_bot_y = round(vp_bot_y)
		vp_hw = maxf(4.0, round(vp_hw))

	# Exact inverse of `_DISPLAY_PRESENT_SHADER_CODE`: `uv_disp = 0.5 + (uv_vp - 0.5 - uv_offset) / uv_scale`
	var uv_x0: float = 0.5 + ((vp_cx - vp_hw) / maxf(1.0, alloc_sz.x) - 0.5 - uv_offset.x) / maxf(1e-4, uv_scale.x)
	var uv_x1: float = 0.5 + ((vp_cx + vp_hw) / maxf(1.0, alloc_sz.x) - 0.5 - uv_offset.x) / maxf(1e-4, uv_scale.x)
	var uv_y0: float = 0.5 + (vp_top_y / maxf(1.0, alloc_sz.y) - 0.5 - uv_offset.y) / maxf(1e-4, uv_scale.y)
	var uv_y1: float = 0.5 + (vp_bot_y / maxf(1.0, alloc_sz.y) - 0.5 - uv_offset.y) / maxf(1e-4, uv_scale.y)
	var sx0: float = uv_x0 * dsz.x
	var sx1: float = uv_x1 * dsz.x
	var sy0: float = minf(uv_y0, uv_y1) * dsz.y
	var sy1: float = maxf(uv_y0, uv_y1) * dsz.y
	return Rect2(sx0, sy0, maxf(8.0, sx1 - sx0), maxf(8.0, sy1 - sy0))


## Exact 3D orthographic pick onto HeightMap terrain using 1D Ray-March + 8-step Bisection!
## - Never diverges even on steep >42.8° slopes or vertical cliffs (unlike fixed-point iteration!)
## - Always hits the NEAREST visible hill crest along the camera ray (< 0.02 voxel accuracy)
## - Falls back to exact analytical Z=0 intersection when `height_fn` is invalid.
func screen_to_ground_vs(
	screen_pos: Vector2,
	height_fn: Callable = Callable(),
	z_max: float = 128.0,
	z_min: float = -32.0
) -> Vector3:
	var dsz: Vector2 = get_display_size()
	var wv: Vector2 = get_world_view_size()
	var b: Dictionary = _get_camera_basis_vs()
	var ndc_x: float = (screen_pos.x / maxf(1.0, dsz.x) - 0.5) * 2.0
	var ndc_y: float = -(screen_pos.y / maxf(1.0, dsz.y) - 0.5) * 2.0
	var sx: float = ndc_x * (wv.x * 0.5)
	var sy_up: float = ndc_y * (wv.y * 0.5)

	var p0: Vector3 = _present_cam_center_vs + (b["right"] as Vector3) * sx + (b["up"] as Vector3) * sy_up
	var ray_dir: Vector3 = -(b["to_cam"] as Vector3) # ray_dir.z = -sin_e < 0
	var sin_e: float = float(b["sin_e"])

	# v1.4.3 Layered Bridge / Overpass Deck intersection first along descending ray (nearest visible surface!)
	var best_plat_t: float = INF
	var best_plat_hit := Vector3.ZERO
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("get_platforms"):
		var plats: Array = _terrain.call("get_platforms")
		for plat in plats:
			var dz_p: float = float(plat.get("deck_z", 0.0))
			var tp: float = (p0.z - dz_p) / sin_e
			if tp < best_plat_t:
				var hp: Vector3 = p0 + ray_dir * tp
				var lo: Vector2 = plat["min_xy"]
				var hi: Vector2 = plat["max_xy"]
				if hp.x >= lo.x and hp.x <= hi.x and hp.y >= lo.y and hp.y <= hi.y:
					var pz_exact: float = float(_terrain.call("sample_platform_z", plat, hp.x, hp.y))
					if pz_exact > -1e10:
						var tp2: float = (p0.z - pz_exact) / sin_e
						var hp2: Vector3 = p0 + ray_dir * tp2
						if hp2.x >= lo.x and hp2.x <= hi.x and hp2.y >= lo.y and hp2.y <= hi.y and tp2 < best_plat_t:
							best_plat_t = tp2
							best_plat_hit = Vector3(hp2.x, hp2.y, pz_exact)

	if not height_fn.is_valid():
		if best_plat_t < INF:
			return best_plat_hit
		var t_flat: float = p0.z / sin_e
		var pf: Vector3 = p0 + ray_dir * t_flat
		return Vector3(pf.x, pf.y, 0.0)

	# 1D Ray-March downward from z_max to z_min until first sign change f(t) = p.z - h(p.x, p.y) <= 0
	var t_start: float = (p0.z - z_max) / sin_e
	var t_end: float = (p0.z - z_min) / sin_e
	var step_t: float = 4.0
	var t_prev: float = t_start
	var p_prev: Vector3 = p0 + ray_dir * t_prev
	var f_prev: float = p_prev.z - float(height_fn.call(p_prev.x, p_prev.y))
	if f_prev <= 0.0:
		if best_plat_t < t_prev:
			return best_plat_hit
		return Vector3(p_prev.x, p_prev.y, float(height_fn.call(p_prev.x, p_prev.y)))

	var t_cur: float = t_start + step_t
	while t_cur <= t_end + step_t:
		var t_clamped: float = minf(t_cur, t_end)
		var p_cur: Vector3 = p0 + ray_dir * t_clamped
		var f_cur: float = p_cur.z - float(height_fn.call(p_cur.x, p_cur.y))
		if f_cur <= 0.0:
			# 8-step Bisection -> guaranteed convergence to < 4 / 256 = 0.0156 voxels!
			var lo: float = t_prev
			var hi: float = t_clamped
			for _i in range(8):
				var mid: float = 0.5 * (lo + hi)
				var pm: Vector3 = p0 + ray_dir * mid
				var fm: float = pm.z - float(height_fn.call(pm.x, pm.y))
				if fm > 0.0:
					lo = mid
				else:
					hi = mid
			var t_hit: float = 0.5 * (lo + hi)
			if best_plat_t < t_hit:
				return best_plat_hit
			var hit_p: Vector3 = p0 + ray_dir * t_hit
			return Vector3(hit_p.x, hit_p.y, float(height_fn.call(hit_p.x, hit_p.y)))
		if t_cur >= t_end:
			break
		t_prev = t_clamped
		t_cur += step_t

	if best_plat_t < INF:
		return best_plat_hit
	# Fallback if terrain lies outside [z_min, z_max]
	var t0: float = p0.z / sin_e
	var p_fb: Vector3 = p0 + ray_dir * t0
	return Vector3(p_fb.x, p_fb.y, float(height_fn.call(p_fb.x, p_fb.y)))


## Exact 1:1 pixel-accurate click picking via the paired EntityID SubViewport (handles concave L-shaped
## buildings, elevated gunships, and tight squads with 0 px error under `enable_texel_snap = true`!).
## IMPORTANT: Call ONLY on `InputEventMouseButton` clicks (never every-frame hover!); caches 1 readback/frame
## and fires a warn-once guard if invoked > 10 consecutive frames. Falls back cleanly to `pick_entity_at_screen()`
## in `--headless` mode or during `9/9` Strategic Zoom Icon Melt.
func pick_entity_pixel_accurate(
	screen_pos: Vector2,
	entities: Array,
	fallback_min_radius_px: float = 12.0
) -> Dictionary:
	ensure_initialized()
	if _render_frame_counter != _last_pixel_pick_frame_id:
		if _render_frame_counter == _last_pixel_pick_frame_id + 1:
			_consecutive_pixel_pick_frames += 1
		else:
			_consecutive_pixel_pick_frames = 1
		_last_pixel_pick_frame_id = _render_frame_counter
		if _consecutive_pixel_pick_frames > 10 and batch != null:
			batch._warn_once(
				"pixel_pick_hover",
				"pick_entity_pixel_accurate() called on >10 consecutive frames (synchronous GPU readback stall!). Use pick_entity_at_screen() for hover and pick_entity_pixel_accurate() on MOUSE_BUTTON clicks only."
			)

	var is_headless: bool = DisplayServer.get_name().to_lower() == "headless" or RenderingServer.get_rendering_device() == null
	var vis_entities: Array = _filter_fow_entities(entities)
	if is_headless or entity_id_viewport == null or (batch != null and float(batch.icon_melt_u) > 0.5):
		return pick_entity_at_screen(screen_pos, vis_entities, fallback_min_radius_px)

	if _cached_eid_img == null:
		var vp_tex: ViewportTexture = entity_id_viewport.get_texture()
		if vp_tex == null:
			return pick_entity_at_screen(screen_pos, entities, fallback_min_radius_px)
		_cached_eid_img = vp_tex.get_image()
	if _cached_eid_img == null or _cached_eid_img.is_empty():
		return pick_entity_at_screen(screen_pos, entities, fallback_min_radius_px)

	var dsz: Vector2 = get_display_size()
	var uv_disp := Vector2(screen_pos.x / maxf(1.0, dsz.x), screen_pos.y / maxf(1.0, dsz.y))
	var uv_scale: Vector2 = _display_mat.get_shader_parameter("uv_scale") if (_display_mat != null and _display_mat.get_shader_parameter("uv_scale") is Vector2) else Vector2.ONE
	var uv_offset: Vector2 = _display_mat.get_shader_parameter("uv_offset") if (_display_mat != null and _display_mat.get_shader_parameter("uv_offset") is Vector2) else Vector2.ZERO
	# Bit-exact match to `_DISPLAY_PRESENT_SHADER_CODE`: `uv = 0.5 + (UV - 0.5) * uv_scale + uv_offset`
	var uv_vp: Vector2 = (Vector2(0.5, 0.5) + (uv_disp - Vector2(0.5, 0.5)) * uv_scale + uv_offset).clamp(Vector2.ZERO, Vector2.ONE)
	var iw: int = _cached_eid_img.get_width()
	var ih: int = _cached_eid_img.get_height()
	var px: int = clampi(int(floor(uv_vp.x * float(iw))), 0, iw - 1)
	var py: int = clampi(int(floor(uv_vp.y * float(ih))), 0, ih - 1)
	var c: Color = _cached_eid_img.get_pixel(px, py)
	var r8: int = int(round(c.r * 255.0))
	var g8: int = int(round(c.g * 255.0))
	var slot10: int = (r8 & 127) | ((g8 & 7) << 7)
	if slot10 <= 0 or batch == null:
		return {}
	var eid_str: String = batch.get_entity_id_from_slot(slot10)
	if eid_str.is_empty():
		return {}
	for ei in range(vis_entities.size()):
		var ent: Dictionary = vis_entities[ei]
		if str(ent.get("id", ei)) == eid_str:
			return ent
	return {}


## Pure-CPU entity picking matching BOTH 3D voxel mode & 9/9 Strategic Icon mode:
## - Uses real registered asset bounding radius (so huge 128x128 buildings pick cleanly!)
## - Projects visual center (x, y, z + half_h) instead of ground base
## - Disambiguates overlapping units (e.g. Gunship over Tank) by highest `d_cam` (nearest to camera!)
func pick_entity_at_screen(
	screen_pos: Vector2,
	entities: Array,
	min_radius_px: float = 16.0
) -> Dictionary:
	ensure_initialized()
	var vis_entities: Array = _filter_fow_entities(entities)
	var dsz: Vector2 = get_display_size()
	var wv: Vector2 = get_world_view_size()
	var px_per_vox: float = dsz.y / maxf(1e-4, wv.y)
	var b: Dictionary = _get_camera_basis_vs()
	var to_cam: Vector3 = b["to_cam"]
	var in_icons: bool = float(batch.icon_melt_u) >= 0.5

	var best_ent: Dictionary = {}
	var best_d_cam: float = -1e20
	var best_dist: float = 1e20

	for ent in vis_entities:
		var pb: Dictionary = batch.get_entity_pick_bounds_vs(ent)
		var vc: Vector3
		var rad_px: float
		if in_icons:
			var r_pos: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			vc = Vector3(r_pos.x, r_pos.y, r_pos.z + 8.0)
			var is_bldg: bool = int(pb["icon_class"]) == _VoxelWorldBatch3D.ICON_CLASS_BUILDING
			var icon_world_r: float = (14.5 if is_bldg else 9.0) * 0.55 / maxf(0.18, cam_zoom)
			rad_px = maxf(min_radius_px, icon_world_r * px_per_vox)
		else:
			vc = pb["visual_center_vs"]
			rad_px = maxf(min_radius_px, float(pb["radius_vs"]) * px_per_vox)

		var scr: Vector2 = world_to_screen(vc)
		var dist: float = scr.distance_to(screen_pos)
		if dist <= rad_px:
			var d_cam: float = (vc - _present_cam_center_vs).dot(to_cam)
			# Nearest-to-camera priority (higher d_cam wins; near-coplanar tie broken by cursor distance)
			if d_cam > best_d_cam + 2.0 or (absf(d_cam - best_d_cam) <= 2.0 and dist < best_dist):
				best_d_cam = d_cam
				best_dist = dist
				best_ent = ent
	return best_ent


## RTS Box-Selection: returns all entities whose visual center projects inside `screen_rect`.
func query_entities_in_rect(screen_rect: Rect2, entities: Array) -> Array[Dictionary]:
	ensure_initialized()
	var vis_entities: Array = _filter_fow_entities(entities)
	var r: Rect2 = screen_rect.abs()
	var in_icons: bool = float(batch.icon_melt_u) >= 0.5
	var selected: Array[Dictionary] = []
	for ent in vis_entities:
		var vc: Vector3
		if in_icons:
			var p: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			vc = Vector3(p.x, p.y, p.z + 8.0)
		else:
			vc = batch.get_entity_pick_bounds_vs(ent)["visual_center_vs"]
		if r.has_point(world_to_screen(vc)):
			selected.append(ent)
	return selected


## ==================== v1.4.0 DETERMINISTIC LOCKSTEP & AI DIAGNOSTIC TOOLS ====================

static func _fnv1a_i64(h: int, v: int) -> int:
	return (h ^ v) * 1099511628211


static func _fnv1a_qfloat(h: int, f: float) -> int:
	return _fnv1a_i64(h, int(round(f * 1000.0)))


static func _fnv1a_str(h: int, s: String) -> int:
	var b: PackedByteArray = s.to_utf8_buffer()
	var acc: int = h
	for i in range(b.size()):
		acc = (acc ^ int(b[i])) * 1099511628211
	return _fnv1a_i64(acc, b.size())


static func _canonical_quat(q_in: Quaternion) -> Quaternion:
	var q: Quaternion = q_in.normalized()
	if q.w < -1e-6:
		return -q
	if absf(q.w) <= 1e-6:
		if q.z < -1e-6:
			return -q
		if absf(q.z) <= 1e-6:
			if q.y < -1e-6:
				return -q
			if absf(q.y) <= 1e-6 and q.x < 0.0:
				return -q
	return q


## 64-bit FNV-1a Lockstep simulation hash (quantized floats, canonicalized quaternion signs q == -q,
## and id-sorted entities + ODEs + 6-DOF debris -> 100% bit-identical across 20 / 30 / 60 / 144 Hz!).
func compute_lockstep_hash(entities: Array = [], extra_odes: Array = []) -> int:
	var h: int = -3750763034362895579 # 0xcbf29ce484222325 signed 64-bit FNV offset basis
	var sorted_ents: Array = []
	for ei in range(entities.size()):
		var ent: Dictionary = entities[ei]
		sorted_ents.append({"k": str(ent.get("id", ei)), "e": ent})
	sorted_ents.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["k"]) < str(b["k"]))

	h = _fnv1a_i64(h, sorted_ents.size())
	for item in sorted_ents:
		var ent: Dictionary = item["e"]
		var aid: String = str(ent.get("asset_id", "default"))
		h = _fnv1a_str(h, str(item["k"]))
		h = _fnv1a_str(h, aid)
		var pos: Vector3 = ent.get("pos_vs", Vector3.ZERO)
		h = _fnv1a_qfloat(h, pos.x); h = _fnv1a_qfloat(h, pos.y); h = _fnv1a_qfloat(h, pos.z)
		var q: Quaternion = _canonical_quat(ent.get("quat_vs", Quaternion.IDENTITY) as Quaternion)
		h = _fnv1a_qfloat(h, q.x); h = _fnv1a_qfloat(h, q.y); h = _fnv1a_qfloat(h, q.z); h = _fnv1a_qfloat(h, q.w)
		h = _fnv1a_qfloat(h, float(ent.get("scale", 1.0)))
		h = _fnv1a_qfloat(h, float(ent.get("damage_level", 0.0)))
		var f_idx: int = int(ent.get("frame_idx", 0))
		if batch != null and batch._assets.has(aid):
			var finfo: Dictionary = _VoxelWorldBatch3D.resolve_entity_frame_info(batch._assets[aid], ent)
			f_idx = int(finfo["frame_idx"])
		h = _fnv1a_i64(h, f_idx)

	# Hash extra ChassisSpringODE states (analytical closed-form invariance!)
	h = _fnv1a_i64(h, extra_odes.size())
	for ode in extra_odes:
		if ode == null:
			continue
		h = _fnv1a_qfloat(h, float(ode.pitch_rad))
		h = _fnv1a_qfloat(h, float(ode.roll_rad))
		h = _fnv1a_qfloat(h, float(ode.pitch_vel))
		h = _fnv1a_qfloat(h, float(ode.roll_vel))
		h = _fnv1a_qfloat(h, float(ode.ground_z))
		h = _fnv1a_qfloat(h, float(ode.hull_yaw_rad))
		h = _fnv1a_qfloat(h, float(ode.turret_rel_yaw_rad))
		h = _fnv1a_qfloat(h, float(ode.tread_phase))
		h = _fnv1a_qfloat(h, float(ode.current_recoil_px))
		h = _fnv1a_i64(h, 1 if bool(ode.is_sleeping) else 0)

	# Hash active 6-DOF VoxelDebrisRig items if environment module is attached
	if _env_module != null and is_instance_valid(_env_module):
		var dr = _env_module.get("debris_rig")
		if dr != null and dr.get("items") != null:
			var d_items: Array = (dr.get("items") as Array).duplicate()
			d_items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a.get("id", "")) < str(b.get("id", "")))
			h = _fnv1a_i64(h, d_items.size())
			for dit in d_items:
				h = _fnv1a_str(h, str(dit.get("id", "")))
				var dp: Vector3 = dit.get("pos_vs", Vector3.ZERO)
				h = _fnv1a_qfloat(h, dp.x); h = _fnv1a_qfloat(h, dp.y); h = _fnv1a_qfloat(h, dp.z)
				var dq: Quaternion = _canonical_quat(dit.get("quat_vs", Quaternion.IDENTITY) as Quaternion)
				h = _fnv1a_qfloat(h, dq.x); h = _fnv1a_qfloat(h, dq.y); h = _fnv1a_qfloat(h, dq.z); h = _fnv1a_qfloat(h, dq.w)
				h = _fnv1a_i64(h, 1 if bool(dit.get("settled", false)) else 0)
	return h


## Capture a 2x2 VLM-readable AI Diagnostic Sheet (strictly call OUTSIDE GPU benchmark timing frames!):
## [ Top-Left: Main Scene  | Top-Right: False-Color 10-bit EntityID + Selection ]
## [ Bot-Left: False-Color RG16F Shadow + Contact AO + Alt | Bot-Right: 8/9 Water Reflection ]
func capture_ai_diagnostic_sheet(save_path: String = "") -> Image:
	ensure_initialized()
	if main_viewport == null:
		return null
	var main_img: Image = main_viewport.get_texture().get_image()
	if main_img == null:
		return null
	main_img.convert(Image.FORMAT_RGB8)
	main_img.convert(Image.FORMAT_RGBA8)
	var w: int = main_img.get_width()
	var h: int = main_img.get_height()

	# Panel 2 (Top-Right): False-Color 10-bit EntityID + Selection Halo
	var eid_vis := Image.create(w, h, false, Image.FORMAT_RGBA8)
	eid_vis.fill(Color(0.07, 0.08, 0.11, 1.0))
	if entity_id_viewport != null:
		var raw_eid: Image = entity_id_viewport.get_texture().get_image()
		if raw_eid != null:
			var ew: int = mini(w, raw_eid.get_width())
			var eh: int = mini(h, raw_eid.get_height())
			for y in range(eh):
				for x in range(ew):
					var px: Color = raw_eid.get_pixel(x, y)
					var r8: int = int(round(px.r * 255.0))
					var g8: int = int(round(px.g * 255.0))
					var slot10: int = (r8 & 127) | ((g8 & 7) << 7)
					var sel: bool = (r8 & 128) != 0
					if slot10 > 0:
						var hue: float = fposmod(float(slot10) * 0.6180339887, 1.0)
						var c_id: Color = Color.from_hsv(hue, 0.78, 0.92, 1.0)
						if sel:
							c_id = c_id.lerp(Color(0.25, 1.0, 0.35, 1.0), 0.58)
						eid_vis.set_pixel(x, y, c_id)

	# Panel 3 (Bottom-Left): False-Color RG16F Shadow + Contact AO + Elevated Alt
	var shd_vis := Image.create(w, h, false, Image.FORMAT_RGBA8)
	shd_vis.fill(Color(0.07, 0.09, 0.12, 1.0))
	if batch != null and batch.rd_baker != null and batch.rd_baker.has_method("read_shadow_mask_diagnostic_sync"):
		var raw_shd: Image = batch.rd_baker.call("read_shadow_mask_diagnostic_sync")
		if raw_shd != null:
			var sw: int = raw_shd.get_width()
			var sh: int = raw_shd.get_height()
			for y in range(h):
				var sy_s: int = clampi(int(float(h - 1 - y) / float(maxi(1, h)) * float(sh)), 0, sh - 1)
				for x in range(w):
					var sx_s: int = clampi(int(float(x) / float(maxi(1, w)) * float(sw)), 0, sw - 1)
					var rg: Color = raw_shd.get_pixel(sx_s, sy_s)
					var r_v: float = rg.r
					var g_v: float = rg.g
					var has_sun: bool = r_v >= 0.75
					var ao_v: float = clampf(r_v - (1.0 if has_sun else 0.0), 0.0, 0.48)
					var ao_n: float = clampf(ao_v / 0.48, 0.0, 1.0)
					var col := Color(0.07, 0.09, 0.12, 1.0)
					if has_sun:
						var h_n: float = clampf((g_v + 16.0) / 112.0, 0.0, 1.0)
						col = Color(0.16, 0.40, 0.88, 1.0).lerp(Color(1.0, 0.76, 0.18, 1.0), h_n)
						if ao_n > 0.02:
							col = col.lerp(Color(0.18, 0.92, 0.96, 1.0), ao_n * 0.65)
					elif ao_n > 0.02:
						col = Color(0.14 + 0.78 * ao_n, 0.10 + 0.12 * ao_n, 0.24 + 0.68 * ao_n, 1.0) # Magenta = Contact AO
					shd_vis.set_pixel(x, y, col)

	# Panel 4 (Bottom-Right): 8/9 Upside-Down Water Reflection Pass
	var refl_vis := Image.create(w, h, false, Image.FORMAT_RGBA8)
	refl_vis.fill(Color(0.05, 0.10, 0.15, 1.0))
	if _env_module != null and is_instance_valid(_env_module):
		var wrv: SubViewport = _env_module.get("water_reflection_viewport")
		if wrv != null:
			var r_img: Image = wrv.get_texture().get_image()
			if r_img != null:
				r_img.convert(Image.FORMAT_RGBA8)
				if r_img.get_width() != w or r_img.get_height() != h:
					r_img.resize(w, h, Image.INTERPOLATE_NEAREST)
				refl_vis = r_img

	var gap: int = 2
	var out := Image.create(w * 2 + gap, h * 2 + gap, false, Image.FORMAT_RGBA8)
	out.fill(Color(0.03, 0.04, 0.06, 1.0))
	out.blit_rect(main_img, Rect2i(0, 0, w, h), Vector2i(0, 0))
	out.blit_rect(eid_vis, Rect2i(0, 0, w, h), Vector2i(w + gap, 0))
	out.blit_rect(shd_vis, Rect2i(0, 0, w, h), Vector2i(0, h + gap))
	# Composite transparent 8/9 reflection pass over an opaque dark-water panel so VLM/PNG viewers read it cleanly!
	var refl_bg := Image.create(w, h, false, Image.FORMAT_RGBA8)
	refl_bg.fill(Color(0.05, 0.10, 0.16, 1.0))
	refl_bg.blend_rect(refl_vis, Rect2i(0, 0, w, h), Vector2i(0, 0))
	out.blit_rect(refl_bg, Rect2i(0, 0, w, h), Vector2i(w + gap, h + gap))

	if not save_path.is_empty():
		out.save_png(save_path)
	return out


## Capture a 100%-opaque horizontal N-frame motion strip PNG (`RGB8 -> RGBA8`).
## Calls `sim_step_fn.call(i, dt_step)` and draws each step synchronously via `RenderingServer.force_draw(false)`.
func capture_filmstrip_png(save_path: String = "", sim_step_fn: Callable = Callable(), frames: int = 6, dt_step: float = 1.0 / 60.0) -> Image:
	ensure_initialized()
	if main_viewport == null:
		return null
	var n_frames: int = maxi(1, frames)
	var is_headless: bool = DisplayServer.get_name().to_lower() == "headless"
	var tiles: Array[Image] = []
	for i in range(n_frames):
		if sim_step_fn.is_valid():
			sim_step_fn.call(i, dt_step)
		if not is_headless:
			RenderingServer.force_draw(false)
			var img: Image = main_viewport.get_texture().get_image()
			if img != null and not img.is_empty():
				img.convert(Image.FORMAT_RGB8)
				img.convert(Image.FORMAT_RGBA8)
				tiles.append(img)
	if tiles.is_empty():
		return null
	var tw: int = tiles[0].get_width()
	var th: int = tiles[0].get_height()
	var strip := Image.create(tw * tiles.size(), th, false, Image.FORMAT_RGBA8)
	for i in range(tiles.size()):
		if tiles[i].get_width() != tw or tiles[i].get_height() != th:
			tiles[i].resize(tw, th, Image.INTERPOLATE_NEAREST)
		strip.blit_rect(tiles[i], Rect2i(0, 0, tw, th), Vector2i(i * tw, 0))
	if not save_path.is_empty():
		strip.save_png(save_path)
	return strip
