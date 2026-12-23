@tool
class_name VoxelWorldBatch3D
extends Node3D

## VoxelStack Studio v1.0 — Godot 4.3+ Path B Production Hybrid Batch Renderer
##
## Implements Traps #1–#4 of the frozen Vertical Slice contract (Forward+ / Mobile + headless-safe):
## - Bulk `RenderingServer.multimesh_set_buffer(rid, PackedFloat32Array)` with strict 20-float stride
##   (`12 Transform3D + 4 Color + 4 CustomData = 80 B/instance`) -> <2 ms for 400+ parts!
## - Full Hybrid Path B loop: Two-Stage Frustum Culling -> `VoxelAtlasLRU` (2048² Bucketed Slabs) ->
##   `VoxelHandbackController` (0.35°/0.15° + 80ms Hysteresis + Pure-Yaw Exemption + 0.15s Yaw-Slew) ->
##   `VoxelRDComputeBaker` (raw RGBA8_UNORM Impostor + R8 Shadow Atlas + RG16F Unified Shadow Mask).
## - Paired EntityID MultiMeshInstance3D nodes sharing the EXACT same `MultiMesh` RIDs on Visibility
##   Layer 2 so the Low-Res EntityID SubViewport costs zero extra buffer uploads.
## - Exact multi-level 6-DOF Quaternion hierarchy (`hull -> turret -> gun`) with Gate 4.1 recoil
##   and `vsvox_to_godot_quat` conjugation.

const MAX_SHADOW_OVERSCAN_PX := 128
const INSTANCE_STRIDE_FLOATS := 20 # 12 Transform3D + 4 Color + 4 CustomData
const ENTITY_ID_LAYER_MASK := 2
const MAIN_SCENE_LAYER_MASK := 1
const ENTITY_ID_MAX_SLOTS := 127
const ENTITY_ID_SELECT_BIT := 128
const Z_LOCAL_BIAS := -128.0 # 12-bit height covers [-128.0 .. +383.75] voxels at 0.125 step

# Phase 4A: 9/9 Strategic Zoom Icon Melt contract (shared bit-for-bit with WebGL2 runtime!)
const STRATEGIC_ZOOM_ENTER := 0.42
const STRATEGIC_ZOOM_EXIT := 0.48
const ICON_MELT_DURATION_SEC := 0.32
const ICON_CLASS_ARMOR := 0
const ICON_CLASS_AIRCRAFT := 1
const ICON_CLASS_BUILDING := 2

const _VsvoxLoader := preload("VsvoxLoader.gd")
const _VoxelAtlasLRU := preload("VoxelAtlasLRU.gd")
const _VoxelHandback := preload("VoxelHandbackController.gd")
const _VoxelRDBaker := preload("VoxelRDComputeBaker.gd")

@export_file("*.vsvox") var vsvox_path: String = ""
@export_range(15.0, 85.0, 0.1) var camera_elevation_deg: float = 42.8
@export_range(0.0, 360.0, 0.5) var camera_yaw_deg: float = 0.0
@export_range(0.0, 360.0, 1.0) var sun_azimuth_deg: float = 315.0
@export_range(28.0, 85.0, 1.0) var sun_elevation_deg: float = 52.0
@export var z_shadow_max: float = 256.0
@export var z_struct_max: float = 80.0
@export var z_air_max: float = 160.0
@export var debug_tint_mode: int = 0
@export var enable_entity_id_mirrors: bool = true

var _is_reversed_z: bool = true
var _assets: Dictionary = {}          # asset_id -> decoded Vsvox dict
var _obb_batches: Dictionary = {}     # "asset_id|part_idx" -> { mmi, mmi_id, mm, mat, mat_id }
var _imp_batches: Dictionary = {}     # page_id -> { mmi, mmi_id, mm, mat, mat_id }
var _warned_keys: Dictionary = {}     # warn_key -> message (warn-once debug diagnostics)
var _eid_slot_by_ent: Dictionary = {} # ent_id_str -> 7-bit slot (1..127)
var _eid_last_seen_t: Dictionary = {} # ent_id_str -> handback sim_time
var _eid_free_slots: Array[int] = []  # deterministic free-list stack (pops 1..127)
var _prune_accum_sec: float = 0.0

var _raymarch_shader: Shader = null
var _impostor_shader: Shader = null
var _entity_id_shader: Shader = null
var _icon_shader: Shader = null

var _icon_mmi: MultiMeshInstance3D = null
var _icon_mm: MultiMesh = null
var _icon_mat: ShaderMaterial = null
var _in_strategic_zoom: bool = false
var icon_melt_raw: float = 0.0
var icon_melt_u: float = 0.0

var impostor_lru: RefCounted = null
var shadow_lru: RefCounted = null
var handback: RefCounted = null
var rd_baker: RefCounted = null

var last_telemetry: Dictionary = {}


func _init() -> void:
	_is_reversed_z = detect_reversed_z()
	rd_baker = _VoxelRDBaker.new()
	impostor_lru = _VoxelAtlasLRU.new(4, 8, 1.5, Callable(self, "_on_create_impostor_page"))
	shadow_lru = _VoxelAtlasLRU.new(1, 16, 1.0)
	handback = _VoxelHandback.new()
	_eid_free_slots.resize(ENTITY_ID_MAX_SLOTS)
	for s in range(ENTITY_ID_MAX_SLOTS):
		_eid_free_slots[s] = ENTITY_ID_MAX_SLOTS - s # pop_back() hands out 1, 2, 3...


func _ready() -> void:
	_is_reversed_z = detect_reversed_z()
	_load_shaders()
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	if rd_baker != null and rd_baker.is_rd_available():
		rd_baker.initialize(base_dir.path_join("rd"))
	if not vsvox_path.is_empty():
		register_vsvox_asset("default", vsvox_path)


func _exit_tree() -> void:
	if rd_baker != null:
		rd_baker.cleanup()


## Automatically detect whether the active Godot 4 rendering method uses Reversed-Z.
static func detect_reversed_z() -> bool:
	var method: String = RenderingServer.get_current_rendering_method().to_lower()
	return method != "gl_compatibility"


## Convert VoxelStack Z-up (+X right, +Y front, +Z up) <-> Godot Y-up (+X right, +Y up, +Z front).
static func vsvox_to_godot_pos(vs_pos: Vector3) -> Vector3:
	return Vector3(vs_pos.x, vs_pos.z, vs_pos.y)


static func godot_to_vsvox_pos(gd_pos: Vector3) -> Vector3:
	return Vector3(gd_pos.x, gd_pos.z, gd_pos.y)


## Exact quaternion conjugation by Y<->Z axis swap (`det(sw) = -1` reverses rotation handedness).
static func vsvox_to_godot_quat(vs_q: Quaternion) -> Quaternion:
	return Quaternion(-vs_q.x, -vs_q.z, -vs_q.y, vs_q.w).normalized()


## Gate 4.1 corrected 6-DOF child world position:
## T_world^(c) = T_world^(p) + R(q_world^(p)) * attach^(c) + R(q_world^(c)) * recoil^(c)
static func resolve_child_world_pos_vs(
	parent_pos_vs: Vector3,
	parent_quat_vs: Quaternion,
	child_quat_vs: Quaternion,
	attach_vs: Vector3,
	recoil_local_vs: Vector3
) -> Vector3:
	return parent_pos_vs + (parent_quat_vs * attach_vs) + (child_quat_vs * recoil_local_vs)


## Extract canonical `(yaw, pitch, roll)` in VoxelStack Z-up space from a unit quaternion.
## Matches ChassisSpringODE `R_z(yaw) * pure_swing(pitch, roll)` cleanly with zero gimbal mismatch.
static func quat_to_zyx_vs(q: Quaternion) -> Vector3:
	var fwd: Vector3 = q * Vector3(0.0, 1.0, 0.0)
	var yaw: float = atan2(-fwd.x, fwd.y)
	var q_tilt: Quaternion = (Quaternion(Vector3(0.0, 0.0, 1.0), -yaw) * q).normalized()
	var up_loc: Vector3 = q_tilt * Vector3(0.0, 0.0, 1.0)
	var roll: float = asin(clampf(up_loc.x, -1.0, 1.0))
	var pitch: float = atan2(-up_loc.y, up_loc.z)
	return Vector3(yaw, pitch, roll)


## Resolve full multi-level 6-DOF part hierarchy for an entity dict (supports `part_poses` & `recoil_by_part`).
static func resolve_hierarchy_6dof(decoded: Dictionary, entity: Dictionary) -> Array[Dictionary]:
	var parts: Array = decoded.get("parts", [])
	var n: int = parts.size()
	var resolved: Array[Dictionary] = []
	resolved.resize(n)

	var root_pos: Vector3 = entity.get("pos_vs", Vector3.ZERO)
	var root_q: Quaternion = (entity.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
	var sc: float = maxf(0.05, float(entity.get("scale", 1.0)))
	var part_poses: Dictionary = entity.get("part_poses", {})
	var recoil_map: Dictionary = entity.get("recoil_by_part", {})

	for pi in range(n):
		var p: Dictionary = parts[pi]
		var pid: String = str(p["id"])
		var pidx: int = int(p.get("parent_idx", -1))

		var p_pos: Vector3 = root_pos
		var p_q: Quaternion = root_q
		if pidx >= 0 and pidx < pi and not resolved[pidx].is_empty():
			p_pos = resolved[pidx]["world_pos"]
			p_q = resolved[pidx]["world_quat"]

		var pose: Dictionary = part_poses.get(pid, {})
		var q_world: Quaternion
		if pose.has("world_quat_vs"):
			# Pre-stabilized world quaternion (e.g., Zero-Gimbal-Drift 80% Turret Gyro-Stabilizer!)
			q_world = (pose["world_quat_vs"] as Quaternion).normalized()
		elif pose.has("quat_vs"):
			q_world = (p_q * (pose["quat_vs"] as Quaternion)).normalized()
		else:
			var lyaw: float = deg_to_rad(float(p.get("base_yaw_deg", 0.0))) + float(pose.get("yaw_rad", 0.0))
			var lpitch: float = float(pose.get("pitch_rad", 0.0))
			var lroll: float = float(pose.get("roll_rad", 0.0))
			var q_loc: Quaternion = _VoxelHandback.quat_from_zyx_vs(lyaw, lpitch, lroll)
			q_world = (p_q * q_loc).normalized()

		var att: Vector3 = (p["attach_xyz"] as Vector3) * sc
		var rec_local := Vector3.ZERO
		if recoil_map.has(pid):
			var rec_v = recoil_map[pid]
			if rec_v is Vector3:
				rec_local = rec_v * sc
			elif rec_v is Dictionary:
				var off_px: float = float(rec_v.get("offset_px", 0.0)) * sc
				rec_local = Vector3(0.0, -off_px, 0.0) # -Y bore recoil in VoxelStack convention

		var w_pos: Vector3 = resolve_child_world_pos_vs(p_pos, p_q, q_world, att, rec_local)
		var ypr: Vector3 = quat_to_zyx_vs(q_world)
		resolved[pi] = {
			"part": p,
			"world_pos": w_pos,
			"world_quat": q_world,
			"world_yaw_rad": ypr.x,
			"world_pitch_rad": ypr.y,
			"world_roll_rad": ypr.z,
		}
	return resolved


## Gate 3.3 Asymmetric Shadow Overscan & Sunward Frustum Culling Bounds (matches WebGL2 identically).
static func compute_asymmetric_shadow_layout(
	art_w: int,
	art_h: int,
	cam_yaw_rad: float,
	elev_rad: float,
	sun_az_deg: float,
	sun_el_deg: float,
	struct_max_z: float = 80.0,
	air_max_z: float = 160.0
) -> Dictionary:
	var el_c: float = deg_to_rad(clampf(sun_el_deg, 28.0, 85.0))
	var az_r: float = deg_to_rad(sun_az_deg)
	var lx: float = cos(el_c) * cos(az_r)
	var ly: float = cos(el_c) * sin(az_r)
	var lz: float = sin(el_c)
	var kx: float = -lx / lz
	var ky: float = -ly / lz

	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)
	var sin_e: float = sin(elev_rad)
	var cos_e: float = cos(elev_rad)
	var kx_cam: float = kx * cy - ky * sy
	var ky_cam: float = kx * sy + ky * cy

	var disp_x: float = struct_max_z * kx_cam
	var disp_y_down: float = struct_max_z * (ky_cam * sin_e + cos_e)
	var pad_r: int = mini(MAX_SHADOW_OVERSCAN_PX, int(ceil(disp_x))) if disp_x > 0.0 else 0
	var pad_l: int = mini(MAX_SHADOW_OVERSCAN_PX, int(ceil(-disp_x))) if disp_x < 0.0 else 0
	var pad_b: int = mini(MAX_SHADOW_OVERSCAN_PX, int(ceil(disp_y_down))) if disp_y_down > 0.0 else 0
	var pad_t: int = mini(MAX_SHADOW_OVERSCAN_PX, int(ceil(-disp_y_down))) if disp_y_down < 0.0 else 0

	var sw: int = art_w + pad_l + pad_r
	var sh: int = art_h + pad_t + pad_b
	var uv_sx: float = 1.0 / float(maxi(1, sw))
	var uv_sy: float = 1.0 / float(maxi(1, sh))
	var min_x: float = -float(art_w) * 0.5 - float(pad_l)
	var min_y_up: float = -float(art_h) * 0.5 - float(pad_b)

	return {
		"k_throw_world": Vector2(kx, ky),
		"pad_left": pad_l,
		"pad_right": pad_r,
		"pad_top": pad_t,
		"pad_bottom": pad_b,
		"shadow_w": sw,
		"shadow_h": sh,
		"uv_xform": Vector4(uv_sx, uv_sy, -min_x * uv_sx, -min_y_up * uv_sy),
		"sunward_expand": Vector2(absf(air_max_z * kx_cam), absf(air_max_z * ky_cam * sin_e)),
	}


## Pack one instance into a 20-float Godot 4 `RenderingServer.multimesh_set_buffer` slice:
## `[0..11] = Transform3D (3x4 row-major), [12..15] = Color, [16..19] = CustomData`.
static func write_instance_20f(
	buf: PackedFloat32Array,
	inst_idx: int,
	xform: Transform3D,
	col: Color,
	custom: Color
) -> void:
	var o: int = inst_idx * INSTANCE_STRIDE_FLOATS
	var b: Basis = xform.basis
	var p: Vector3 = xform.origin
	buf[o + 0] = b.x.x; buf[o + 1] = b.y.x; buf[o + 2] = b.z.x; buf[o + 3] = p.x
	buf[o + 4] = b.x.y; buf[o + 5] = b.y.y; buf[o + 6] = b.z.y; buf[o + 7] = p.y
	buf[o + 8] = b.x.z; buf[o + 9] = b.y.z; buf[o + 10] = b.z.z; buf[o + 11] = p.z
	buf[o + 12] = col.r; buf[o + 13] = col.g; buf[o + 14] = col.b; buf[o + 15] = col.a
	buf[o + 16] = custom.r; buf[o + 17] = custom.g; buf[o + 18] = custom.b; buf[o + 19] = custom.a


## Push packed 20-float buffer directly into RenderingServer in ONE bulk C++ call (Trap #3!).
static func push_multimesh_buffer_20f(mm: MultiMesh, count: int, buf: PackedFloat32Array) -> void:
	if mm.instance_count != count:
		mm.instance_count = count
	if count > 0:
		RenderingServer.multimesh_set_buffer(mm.get_rid(), buf)


static func compute_impostor_bounds(p: Dictionary, can_dz: float, rel_yaw_rad: float, elev_rad: float) -> Dictionary:
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var sin_e: float = sin(elev_rad)
	var cos_e: float = cos(elev_rad)
	var cy: float = cos(rel_yaw_rad)
	var sy: float = sin(rel_yaw_rad)
	var xs: Array[float] = [-piv.x, float(gsz.x) - piv.x]
	var ys: Array[float] = [-piv.y, float(gsz.y) - piv.y]
	var zs: Array[float] = [-piv.z * can_dz, (float(gsz.z) - piv.z) * can_dz]
	var min_x: float = 1e9; var max_x: float = -1e9
	var min_y: float = 1e9; var max_y: float = -1e9
	for lx in xs:
		for ly in ys:
			var rx: float = cy * lx - sy * ly
			var ry: float = sy * lx + cy * ly
			for lz in zs:
				var sx: float = rx
				var sy_p: float = -ry * sin_e + lz * cos_e
				if sx < min_x: min_x = sx
				if sx > max_x: max_x = sx
				if sy_p < min_y: min_y = sy_p
				if sy_p > max_y: max_y = sy_p
	# Symmetric pivot-centered cell guarantees quad origin == part world pivot identically
	# while fitting standard RTS parts (incl. off-center barrels) inside the same slab tier.
	var half_x: float = ceil(maxf(absf(min_x), absf(max_x))) + 2.0
	var half_y: float = ceil(maxf(absf(min_y), absf(max_y))) + 2.0
	var cw: int = maxi(4, int(half_x * 2.0))
	var ch: int = maxi(4, int(half_y * 2.0))
	return {
		"cell_w": cw,
		"cell_h": ch,
		"center_x": half_x,
		"center_y": half_y,
	}


static func compute_sun_shadow_bounds(p: Dictionary, can_dz: float, sun_rel_yaw_rad: float, sun_elev_rad: float) -> Dictionary:
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var el: float = clampf(sun_elev_rad, deg_to_rad(28.0), deg_to_rad(85.0))
	var cot_el: float = cos(el) / sin(el)
	var cy: float = cos(sun_rel_yaw_rad)
	var sy: float = sin(sun_rel_yaw_rad)
	var xs: Array[float] = [-piv.x, float(gsz.x) - piv.x]
	var ys: Array[float] = [-piv.y, float(gsz.y) - piv.y]
	var zs: Array[float] = [-piv.z * can_dz, (float(gsz.z) - piv.z) * can_dz]
	var min_u: float = 1e9; var max_u: float = -1e9
	var min_v: float = 1e9; var max_v: float = -1e9
	for lx in xs:
		for ly in ys:
			var rx: float = cy * lx - sy * ly
			var ry: float = sy * lx + cy * ly
			for lz in zs:
				var u: float = rx - lz * cot_el
				if u < min_u: min_u = u
				if u > max_u: max_u = u
				if ry < min_v: min_v = ry
				if ry > max_v: max_v = ry
	min_u -= 2.0; max_u += 2.0
	min_v -= 2.0; max_v += 2.0
	return {
		"cell_w": maxi(4, int(ceil(max_u - min_u))),
		"cell_h": maxi(4, int(ceil(max_v - min_v))),
		"offset_u": 0.5 * (min_u + max_u),
		"offset_v": 0.5 * (min_v + max_v),
	}


func _load_shaders() -> void:
	if _raymarch_shader != null and _impostor_shader != null and _entity_id_shader != null and _icon_shader != null:
		return
	_is_reversed_z = detect_reversed_z()
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	_raymarch_shader = _load_shader_safe(base_dir.path_join("voxel_raymarch.gdshader"))
	_impostor_shader = _load_shader_safe(base_dir.path_join("voxel_impostor.gdshader"))
	_entity_id_shader = _load_shader_safe(base_dir.path_join("voxel_entity_id.gdshader"))
	_icon_shader = _load_shader_safe(base_dir.path_join("voxel_strategic_icon.gdshader"))
	_ensure_strategic_icon_batch()


func _ensure_strategic_icon_batch() -> void:
	if _icon_mmi != null:
		return
	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)
	_icon_mat = ShaderMaterial.new()
	if _icon_shader != null:
		_icon_mat.shader = _icon_shader
	quad.material = _icon_mat

	_icon_mm = MultiMesh.new()
	_icon_mm.transform_format = MultiMesh.TRANSFORM_3D
	_icon_mm.use_colors = true
	_icon_mm.use_custom_data = true
	_icon_mm.mesh = quad
	_icon_mm.custom_aabb = AABB(Vector3(-4096.0, -512.0, -4096.0), Vector3(8192.0, 1024.0, 8192.0))
	_icon_mm.instance_count = 0

	_icon_mmi = MultiMeshInstance3D.new()
	_icon_mmi.name = "StrategicIconsBatch"
	_icon_mmi.layers = MAIN_SCENE_LAYER_MASK
	_icon_mmi.ignore_occlusion_culling = true
	_icon_mmi.visible = false
	_icon_mmi.multimesh = _icon_mm
	add_child(_icon_mmi)


## Phase 4A pure-CPU 9/9 Strategic Zoom Icon Melt state step (0.32s melt + 0.42/0.48 hysteresis!).
static func step_icon_melt_state(in_strategic: bool, melt_raw: float, cam_zoom: float, dt_sec: float) -> Dictionary:
	var next_strat: bool = in_strategic
	if not next_strat and cam_zoom <= STRATEGIC_ZOOM_ENTER:
		next_strat = true
	elif next_strat and cam_zoom >= STRATEGIC_ZOOM_EXIT:
		next_strat = false

	var step_delta: float = maxf(0.0, dt_sec) / ICON_MELT_DURATION_SEC
	var next_raw: float = clampf(melt_raw + (step_delta if next_strat else -step_delta), 0.0, 1.0)
	var u: float = next_raw * next_raw * (3.0 - 2.0 * next_raw)
	return {
		"in_strategic": next_strat,
		"melt_raw": next_raw,
		"melt_u": u,
		"suppress_bakes": next_raw > 0.0,
		"skip_models": next_raw >= 1.0,
	}


static func resolve_entity_icon_class(ent: Dictionary) -> int:
	if ent.has("icon_class"):
		var raw_c = ent["icon_class"]
		if raw_c is int:
			return clampi(int(raw_c), 0, 2)
		var s := str(raw_c).to_lower()
		if s == "aircraft" or s == "air": return ICON_CLASS_AIRCRAFT
		if s == "building" or s == "structure": return ICON_CLASS_BUILDING
		return ICON_CLASS_ARMOR
	if bool(ent.get("is_static_building", false)):
		return ICON_CLASS_BUILDING
	if int(ent.get("caster_layer", 0)) == 1:
		return ICON_CLASS_AIRCRAFT
	return ICON_CLASS_ARMOR


func reset_icon_melt() -> void:
	_in_strategic_zoom = false
	icon_melt_raw = 0.0
	icon_melt_u = 0.0


static func _load_shader_safe(path: String) -> Shader:
	if ResourceLoader.exists(path):
		return ResourceLoader.load(path) as Shader
	if FileAccess.file_exists(path):
		var s := Shader.new()
		s.code = FileAccess.get_file_as_string(path)
		return s
	return null


func _on_create_impostor_page(page_id: int) -> Dictionary:
	var page: Dictionary = rd_baker.create_impostor_page() if rd_baker != null else {}
	_ensure_impostor_page_batch(page_id, page)
	return page


func _ensure_impostor_page_batch(page_id: int, page: Dictionary) -> void:
	if _imp_batches.has(page_id):
		return
	if _impostor_shader == null:
		_load_shaders()
	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)

	var mat := ShaderMaterial.new()
	if _impostor_shader != null:
		mat.shader = _impostor_shader
	if page.has("tex0"):
		mat.set_shader_parameter("atlas_tex0", page["tex0"])
		mat.set_shader_parameter("atlas_tex1", page["tex1"])
	if rd_baker != null and rd_baker.is_rd_available():
		mat.set_shader_parameter("shadow_mask_tex", rd_baker.get_shadow_mask_texture())
	mat.set_shader_parameter("u_reversed_z", _is_reversed_z)
	# Sync default 16-entry MaterialLUT onto impostor pages from first registered asset
	for a in _assets.values():
		var ml: Array = a.get("material_lut", [])
		if ml.size() == 16:
			mat.set_shader_parameter("material_lut", ml)
			break
	quad.material = mat

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = quad
	mm.custom_aabb = AABB(Vector3(-4096.0, -512.0, -4096.0), Vector3(8192.0, 1024.0, 8192.0))
	mm.instance_count = 0

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "ImpostorPage_%d" % page_id
	mmi.layers = MAIN_SCENE_LAYER_MASK
	mmi.ignore_occlusion_culling = true
	mmi.multimesh = mm
	add_child(mmi)

	var mmi_id: MultiMeshInstance3D = null
	var mat_id: ShaderMaterial = null
	if enable_entity_id_mirrors and _entity_id_shader != null:
		mat_id = ShaderMaterial.new()
		mat_id.shader = _entity_id_shader
		mat_id.set_shader_parameter("is_impostor", true)
		mat_id.set_shader_parameter("u_reversed_z", _is_reversed_z)
		if page.has("tex0"):
			mat_id.set_shader_parameter("atlas_tex0", page["tex0"])
			mat_id.set_shader_parameter("atlas_tex1", page["tex1"])
		mmi_id = MultiMeshInstance3D.new()
		mmi_id.name = "ImpostorPageID_%d" % page_id
		mmi_id.layers = ENTITY_ID_LAYER_MASK
		mmi_id.multimesh = mm # Shares exact MultiMesh RID! (Trap #4)
		mmi_id.material_override = mat_id
		add_child(mmi_id)

	_imp_batches[page_id] = {"mmi": mmi, "mmi_id": mmi_id, "mm": mm, "mat": mat, "mat_id": mat_id}


func register_vsvox_asset(asset_id: String, path: String) -> Dictionary:
	var decoded: Dictionary = _VsvoxLoader.load_vsvox(path, true, true)
	if decoded.is_empty():
		return {}
	var pid_list: Array[String] = []
	var pid_set: Dictionary = {}
	for p in decoded.get("parts", []):
		var pid: String = str(p["id"])
		pid_list.append(pid)
		pid_set[pid] = true
	decoded["_part_ids"] = pid_list
	decoded["_part_id_set"] = pid_set
	decoded["_cached_bounds"] = _compute_asset_bounds(decoded)
	_assets[asset_id] = decoded
	_ensure_obb_batches(asset_id, decoded)
	return decoded


## Warn-once debug diagnostics (`OS.is_debug_build()`) so typos in asset_id / part_id / entity id
## fail loudly with exact valid names instead of silently rendering invisible or frozen units.
func _warn_once(warn_key: String, msg: String) -> void:
	if not OS.is_debug_build():
		return
	if _warned_keys.has(warn_key):
		return
	_warned_keys[warn_key] = msg
	push_warning("[VoxelWorldBatch3D] " + msg)


func get_debug_warning_count() -> int:
	return _warned_keys.size()


func get_debug_warnings() -> Dictionary:
	return _warned_keys.duplicate()


func clear_debug_warnings() -> void:
	_warned_keys.clear()


func _validate_entity_part_keys(aid: String, decoded: Dictionary, ent: Dictionary) -> void:
	if not OS.is_debug_build():
		return
	var pset: Dictionary = decoded.get("_part_id_set", {})
	var valid_str: String = str(decoded.get("_part_ids", []))
	var part_poses: Dictionary = ent.get("part_poses", {})
	for k in part_poses.keys():
		var ks: String = str(k)
		if not pset.has(ks):
			_warn_once("part_pose|%s|%s" % [aid, ks], "Unknown part_id '%s' in part_poses for asset '%s'. Valid part_ids: %s" % [ks, aid, valid_str])
	var recoil_map: Dictionary = ent.get("recoil_by_part", {})
	for k in recoil_map.keys():
		var ks: String = str(k)
		if not pset.has(ks):
			_warn_once("recoil_part|%s|%s" % [aid, ks], "Unknown part_id '%s' in recoil_by_part for asset '%s'. Valid part_ids: %s" % [ks, aid, valid_str])


## Lazy collision-free 7-bit Slot Free-List (1..127) + 1-bit Select (bit 7 = 128).
## Only called AFTER at least one part of the entity passes Frustum Culling!
func _acquire_entity_id_byte(ent_id_str: String, selected: bool, overflow_box: Array) -> int:
	var now_t: float = float(handback.get_sim_time())
	var slot: int
	if _eid_slot_by_ent.has(ent_id_str):
		slot = int(_eid_slot_by_ent[ent_id_str])
		_eid_last_seen_t[ent_id_str] = now_t
	elif not _eid_free_slots.is_empty():
		slot = int(_eid_free_slots.pop_back())
		_eid_slot_by_ent[ent_id_str] = slot
		_eid_last_seen_t[ent_id_str] = now_t
	else:
		# Graceful fallback when >127 distinct units are simultaneously visible (non-owned slot)
		slot = (absi(ent_id_str.hash()) % ENTITY_ID_MAX_SLOTS) + 1
		overflow_box[0] = int(overflow_box[0]) + 1
	return slot | (ENTITY_ID_SELECT_BIT if selected else 0)


func prune_entity_id_slots(max_idle_sec: float = 2.0) -> int:
	var now_t: float = float(handback.get_sim_time())
	var to_erase: Array = []
	for k in _eid_slot_by_ent.keys():
		var last_t: float = float(_eid_last_seen_t.get(k, now_t))
		if (now_t - last_t) > max_idle_sec:
			to_erase.append(k)
	for k in to_erase:
		var freed_slot: int = int(_eid_slot_by_ent[k])
		_eid_slot_by_ent.erase(k)
		_eid_last_seen_t.erase(k)
		_eid_free_slots.append(freed_slot)
	return to_erase.size()


func get_allocated_eid_count() -> int:
	return _eid_slot_by_ent.size()


func get_entity_id_byte(ent_id_str: String, selected: bool = false) -> int:
	if not _eid_slot_by_ent.has(ent_id_str):
		return 0
	return int(_eid_slot_by_ent[ent_id_str]) | (ENTITY_ID_SELECT_BIT if selected else 0)


## Exact cumulative multi-level hierarchy bounds (`hull -> turret -> tall radar` + centered `piv.z > 0`).
static func _compute_asset_bounds(decoded: Dictionary) -> Dictionary:
	var parts: Array = decoded.get("parts", [])
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var n: int = parts.size()
	if n == 0:
		return {"bounding_radius": 18.0, "visual_center_z": 8.0, "min_z_bot": 0.0, "max_z_top": 16.0}

	var cum_att: Array[Vector3] = []
	cum_att.resize(n)
	for pi in range(n):
		var acc := Vector3.ZERO
		var cur: int = pi
		var guard: int = 0
		while cur >= 0 and cur < n and guard <= n:
			acc += parts[cur]["attach_xyz"] as Vector3
			var next_idx: int = int(parts[cur].get("parent_idx", -1))
			if next_idx == cur:
				break
			cur = next_idx
			guard += 1
		cum_att[pi] = acc

	var max_rad: float = 8.0
	var min_z_bot: float = INF
	var max_z_top: float = -INF
	for pi in range(n):
		var p: Dictionary = parts[pi]
		var gsz: Vector3i = p["grid_size"]
		var piv: Vector3 = p["pivot_xyz"]
		var att: Vector3 = cum_att[pi]
		var xy_rad: float = Vector2(att.x, att.y).length() + 0.5 * Vector2(float(gsz.x), float(gsz.y)).length()
		var z_bot: float = att.z - piv.z * can_dz
		var z_top: float = att.z + (float(gsz.z) - piv.z) * can_dz
		min_z_bot = minf(min_z_bot, z_bot)
		max_z_top = maxf(max_z_top, z_top)
		max_rad = maxf(max_rad, xy_rad)
	var total_h: float = maxf(1.0, max_z_top - min_z_bot)
	max_rad = maxf(max_rad, total_h * 0.55)
	return {
		"bounding_radius": max_rad,
		"visual_center_z": 0.5 * (min_z_bot + max_z_top),
		"min_z_bot": min_z_bot,
		"max_z_top": max_z_top,
	}


## Return exact live asset schema (part_ids, socket_ids, grid_sizes, visual pick bounds) so game code
## and LLMs NEVER need to guess part or socket names!
func get_asset_schema(asset_id: String) -> Dictionary:
	if not _assets.has(asset_id):
		return {}
	var decoded: Dictionary = _assets[asset_id]
	var parts: Array = decoded.get("parts", [])
	var sockets: Array = decoded.get("sockets", [])
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var bounds: Dictionary = decoded.get("_cached_bounds", _compute_asset_bounds(decoded))
	var part_ids: Array[String] = []
	var parts_info: Array[Dictionary] = []
	for pi in range(parts.size()):
		var p: Dictionary = parts[pi]
		var pid: String = str(p["id"])
		part_ids.append(pid)
		parts_info.append({
			"id": pid,
			"parent_idx": int(p.get("parent_idx", -1)),
			"grid_size": p["grid_size"],
			"pivot_xyz": p["pivot_xyz"],
			"attach_xyz": p["attach_xyz"],
			"grid_mode": "RGBA8" if int(p.get("grid_mode", 0)) == 1 else "RG8",
			"caster_layer_default": int(p.get("caster_layer_default", 0)),
		})
	var socket_ids: Array[String] = []
	var sockets_info: Array[Dictionary] = []
	for s in sockets:
		socket_ids.append(str(s["id"]))
		sockets_info.append({
			"id": str(s["id"]),
			"parent_id": str(s["parent_id"]),
			"kind": str(s["kind"]),
			"fire_group": str(s["fire_group"]),
		})
	return {
		"asset_id": asset_id,
		"canonical_size": decoded.get("canonical_size", Vector3i.ZERO),
		"canonical_dz": can_dz,
		"has_true_underside": bool(decoded.get("has_true_underside", false)),
		"bounding_radius": float(bounds["bounding_radius"]),
		"visual_center_z": float(bounds["visual_center_z"]),
		"min_z_bot": float(bounds["min_z_bot"]),
		"max_z_top": float(bounds["max_z_top"]),
		"part_ids": part_ids,
		"parts": parts_info,
		"socket_ids": socket_ids,
		"sockets": sockets_info,
	}


## Resolve all 3D sockets for `entity` in exact 6-DOF + Gate 4.1 recoil space!
## Returns Array of `{ id, kind, parent_id, fire_group, fire_order, color, world_pos_vs, world_dir_vs,
## world_quat_vs, world_pos_gd, world_dir_gd }` for spawning bullets, muzzle flashes, exhausts, and lights.
func resolve_sockets_world_vs(asset_id: String, entity: Dictionary) -> Array[Dictionary]:
	if not _assets.has(asset_id):
		_warn_once("asset|" + asset_id, "Unknown asset_id '%s' in resolve_sockets_world_vs(). Registered assets: %s" % [asset_id, str(_assets.keys())])
		return []
	var decoded: Dictionary = _assets[asset_id]
	_validate_entity_part_keys(asset_id, decoded, entity)
	var hier: Array[Dictionary] = resolve_hierarchy_6dof(decoded, entity)
	if hier.is_empty():
		return []
	var sc: float = maxf(0.05, float(entity.get("scale", 1.0)))
	var by_id: Dictionary = {}
	for h in hier:
		by_id[str(h["part"]["id"])] = h
	var out: Array[Dictionary] = []
	for s in decoded.get("sockets", []):
		var pid: String = str(s.get("parent_id", ""))
		var pnode: Dictionary
		if by_id.has(pid):
			pnode = by_id[pid]
		else:
			if not pid.is_empty():
				_warn_once("sock_parent|%s|%s|%s" % [asset_id, str(s.get("id", "")), pid], "Socket '%s' references unknown parent_id '%s' in asset '%s' (falling back to root part). Valid part_ids: %s" % [str(s.get("id", "")), pid, asset_id, str(by_id.keys())])
			pnode = hier[0]
		var p_pos: Vector3 = pnode["world_pos"]
		var p_q: Quaternion = pnode["world_quat"]
		var loff_xy: Vector2 = s.get("local_offset_px", Vector2.ZERO)
		var loff := Vector3(loff_xy.x, loff_xy.y, float(s.get("local_z_px", 0.0))) * sc
		var w_pos: Vector3 = p_pos + (p_q * loff)
		var q_s_loc := Quaternion(Vector3(0.0, 0.0, 1.0), deg_to_rad(float(s.get("yaw_deg", 0.0))))
		var w_q: Quaternion = (p_q * q_s_loc).normalized()
		var w_dir: Vector3 = (w_q * Vector3(0.0, 1.0, 0.0)).normalized()
		out.append({
			"id": str(s["id"]),
			"kind": str(s.get("kind", "custom")),
			"parent_id": pid,
			"fire_group": str(s.get("fire_group", "")),
			"fire_order": int(s.get("fire_order", 0)),
			"draw_layer": str(s.get("draw_layer", "auto")),
			"color": s.get("color", Color.WHITE),
			"world_pos_vs": w_pos,
			"world_dir_vs": w_dir,
			"world_quat_vs": w_q,
			"world_pos_gd": vsvox_to_godot_pos(w_pos),
			"world_dir_gd": vsvox_to_godot_pos(w_dir),
		})
	return out


## Look up a single 3D socket by `socket_id` (returns empty Dictionary if missing).
func get_socket_world_vs(asset_id: String, entity: Dictionary, socket_id: String) -> Dictionary:
	for s in resolve_sockets_world_vs(asset_id, entity):
		if str(s["id"]) == socket_id:
			return s
	return {}


## Compute exact O(1) visual center (x, y, z + visual_center_z), vertical extent, and picking radius.
func get_entity_pick_bounds_vs(entity: Dictionary) -> Dictionary:
	var aid: String = str(entity.get("asset_id", "default"))
	var pos_vs: Vector3 = entity.get("pos_vs", Vector3.ZERO)
	var sc: float = maxf(0.05, float(entity.get("scale", 1.0)))
	var rad: float = 18.0 * sc
	var center_z: float = 8.0 * sc
	var min_z_bot: float = 0.0
	var max_z_top: float = 16.0 * sc
	if _assets.has(aid):
		var decoded: Dictionary = _assets[aid]
		var bounds: Dictionary = decoded.get("_cached_bounds", _compute_asset_bounds(decoded))
		rad = float(bounds["bounding_radius"]) * sc
		center_z = float(bounds["visual_center_z"]) * sc
		min_z_bot = float(bounds["min_z_bot"]) * sc
		max_z_top = float(bounds["max_z_top"]) * sc
	return {
		"visual_center_vs": Vector3(pos_vs.x, pos_vs.y, pos_vs.z + center_z),
		"radius_vs": rad,
		"min_z_bot_vs": min_z_bot,
		"max_z_top_vs": max_z_top,
		"icon_class": resolve_entity_icon_class(entity),
	}


func _ensure_obb_batches(asset_id: String, decoded: Dictionary) -> void:
	if _raymarch_shader == null:
		_load_shaders()
	var parts: Array = decoded.get("parts", [])
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var mat_lut: Array = decoded.get("material_lut", [])

	for pi in range(parts.size()):
		var key := "%s|%d" % [asset_id, pi]
		if _obb_batches.has(key):
			continue
		var p: Dictionary = parts[pi]
		var gsz: Vector3i = p["grid_size"]
		var piv: Vector3 = p["pivot_xyz"]
		var box_offset_gd := Vector3(
			float(gsz.x) * 0.5 - piv.x,
			(float(gsz.z) * 0.5 - piv.z) * can_dz,
			float(gsz.y) * 0.5 - piv.y
		)

		var box := BoxMesh.new()
		box.size = Vector3(float(gsz.x), float(gsz.z) * can_dz, float(gsz.y))

		var mat := ShaderMaterial.new()
		if _raymarch_shader != null:
			mat.shader = _raymarch_shader
		mat.set_shader_parameter("grid_tex3d", p["grid_tex3d"])
		mat.set_shader_parameter("skin_tex0", p["skin_tex0"])
		mat.set_shader_parameter("skin_tex1", p["skin_tex1"])
		if rd_baker != null and rd_baker.is_rd_available():
			mat.set_shader_parameter("shadow_mask_tex", rd_baker.get_shadow_mask_texture())
		mat.set_shader_parameter("grid_mode", int(p["grid_mode"]))
		mat.set_shader_parameter("grid_dims", gsz)
		mat.set_shader_parameter("pivot_grid", piv)
		mat.set_shader_parameter("box_center_offset_gd", box_offset_gd)
		mat.set_shader_parameter("canonical_dz", can_dz)
		mat.set_shader_parameter("interior_rgb", Vector3(p["interior_rgb"].r, p["interior_rgb"].g, p["interior_rgb"].b))
		mat.set_shader_parameter("u_reversed_z", _is_reversed_z)
		if mat_lut.size() == 16:
			mat.set_shader_parameter("material_lut", mat_lut)
		box.material = mat

		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = box
		mm.custom_aabb = AABB(Vector3(-4096.0, -512.0, -4096.0), Vector3(8192.0, 1024.0, 8192.0))
		mm.instance_count = 0

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "OBB_%s_%d" % [asset_id, pi]
		mmi.layers = MAIN_SCENE_LAYER_MASK
		mmi.ignore_occlusion_culling = true
		mmi.multimesh = mm
		add_child(mmi)

		var mmi_id: MultiMeshInstance3D = null
		var mat_id: ShaderMaterial = null
		if enable_entity_id_mirrors and _entity_id_shader != null:
			mat_id = ShaderMaterial.new()
			mat_id.shader = _entity_id_shader
			mat_id.set_shader_parameter("is_impostor", false)
			mat_id.set_shader_parameter("grid_tex3d", p["grid_tex3d"])
			mat_id.set_shader_parameter("grid_mode", int(p["grid_mode"]))
			mat_id.set_shader_parameter("grid_dims", gsz)
			mat_id.set_shader_parameter("pivot_grid", piv)
			mat_id.set_shader_parameter("box_center_offset_gd", box_offset_gd)
			mat_id.set_shader_parameter("canonical_dz", can_dz)
			mat_id.set_shader_parameter("u_reversed_z", _is_reversed_z)
			mmi_id = MultiMeshInstance3D.new()
			mmi_id.name = "OBBID_%s_%d" % [asset_id, pi]
			mmi_id.layers = ENTITY_ID_LAYER_MASK
			mmi_id.multimesh = mm # Shares exact MultiMesh RID! (Trap #4)
			mmi_id.material_override = mat_id
			add_child(mmi_id)

		_obb_batches[key] = {"mmi": mmi, "mmi_id": mmi_id, "mm": mm, "mat": mat, "mat_id": mat_id}


## Full Hybrid Frame Update: Frustum Culling -> LRU Impostor/Shadow -> Handback -> RD Compute -> MultiMesh Bulk Push.
func update_frame(entities: Array, camera: Dictionary, lighting: Dictionary, dt_sec: float) -> Dictionary:
	var t0_usec: int = Time.get_ticks_usec()
	impostor_lru.begin_frame()
	shadow_lru.begin_frame()
	handback.advance_clock(dt_sec)

	var cam_center_vs: Vector3 = camera.get("center_vs", Vector3.ZERO)
	var cam_yaw_rad: float = float(camera.get("yaw_rad", deg_to_rad(camera_yaw_deg)))
	var elev_rad: float = float(camera.get("elev_rad", deg_to_rad(camera_elevation_deg)))
	var elev_deg: float = rad_to_deg(elev_rad)
	var art_w: int = int(camera.get("art_w", 480))
	var art_h: int = int(camera.get("art_h", 270))
	var cam_zoom: float = maxf(0.10, float(camera.get("zoom", 1.0)))
	var enable_icon_melt: bool = bool(camera.get("enable_icon_melt", true))
	var cam_turning: bool = bool(camera.get("is_turning", false))
	var force_raymarch: bool = bool(camera.get("force_raymarch", false)) or (rd_baker == null or not rd_baker.is_rd_available())
	var simulate_rd_for_tests: bool = bool(camera.get("simulate_rd_resident", false))
	if simulate_rd_for_tests:
		force_raymarch = false

	# Phase 4A: 9/9 Strategic Zoom Icon Melt (0.32s dissolve -> 0 parts drawn, 1 Instanced Icon Draw Call!)
	var melt_st: Dictionary
	if enable_icon_melt:
		melt_st = step_icon_melt_state(_in_strategic_zoom, icon_melt_raw, cam_zoom, dt_sec)
		_in_strategic_zoom = bool(melt_st["in_strategic"])
		icon_melt_raw = float(melt_st["melt_raw"])
		icon_melt_u = float(melt_st["melt_u"])
	else:
		melt_st = {"in_strategic": false, "melt_raw": 0.0, "melt_u": 0.0, "suppress_bakes": false, "skip_models": false}
		_in_strategic_zoom = false
		icon_melt_raw = 0.0
		icon_melt_u = 0.0
	var suppress_new_bakes: bool = bool(melt_st["suppress_bakes"])
	var skip_models: bool = bool(melt_st["skip_models"])
	var model_scale_mul: float = lerpf(1.0, 0.72, icon_melt_u) if icon_melt_u > 0.001 else 1.0

	var sun_az: float = float(lighting.get("sun_az_deg", sun_azimuth_deg))
	var sun_el: float = float(lighting.get("sun_el_deg", sun_elevation_deg))
	var sun_az_rad: float = deg_to_rad(sun_az)
	var sun_el_rad: float = deg_to_rad(clampf(sun_el, 28.0, 85.0))
	var shadow_layout: Dictionary = compute_asymmetric_shadow_layout(
		art_w, art_h, cam_yaw_rad, elev_rad, sun_az, sun_el, z_struct_max, z_air_max
	)

	var view_hw: float = float(art_w) * 0.5
	var view_hh: float = float(art_h) * 0.5
	var sin_e: float = maxf(0.15, sin(elev_rad))
	var cos_e: float = cos(elev_rad)
	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)
	var cam_right_vs := Vector3(cy, -sy, 0.0)
	var cam_up_vs := Vector3(-sy * sin_e, -cy * sin_e, cos_e).normalized()
	var cam_to_cam_vs := Vector3(sy * cos_e, cy * cos_e, sin_e).normalized()
	var cam_right_gd: Vector3 = vsvox_to_godot_pos(cam_right_vs)
	var cam_up_gd: Vector3 = vsvox_to_godot_pos(cam_up_vs)
	var cam_fwd_gd: Vector3 = vsvox_to_godot_pos(cam_to_cam_vs)
	var sun_vr_az: float = sun_az_rad + cam_yaw_rad
	var sun_dir_vr := Vector3(cos(sun_el_rad) * cos(sun_vr_az), cos(sun_el_rad) * sin(sun_vr_az), sin(sun_el_rad)).normalized()

	var obb_buckets: Dictionary = {} # key -> Array of { xform, col, custom }
	for k in _obb_batches.keys():
		obb_buckets[k] = []
	var imp_buckets: Dictionary = {} # page_id -> Array of { xform, col, custom }
	var icon_instances: Array[Dictionary] = []
	var shd_quad_floats := PackedFloat32Array()
	var shd_quad_count: int = 0

	var parts_visible: int = 0
	var parts_impostor: int = 0
	var parts_raymarch: int = 0
	var parts_slew: int = 0
	var culled_s1: int = 0
	var culled_s2: int = 0
	var ease_sum: float = 0.0
	var ease_cnt: int = 0
	var eid_overflow_box: Array = [0]

	for ei in range(entities.size()):
		var ent: Dictionary = entities[ei]
		var aid: String = str(ent.get("asset_id", "default"))
		if not _assets.has(aid):
			_warn_once("asset|" + aid, "Unknown asset_id '%s' in update_frame(). Registered assets: %s" % [aid, str(_assets.keys())])
			continue

		# Phase 4A: Strategic Zoom Icon collection (1 instanced quad per visible unit!)
		if icon_melt_u > 0.001:
			var r_pos: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			var ic_cls: int = resolve_entity_icon_class(ent)
			var base_sz: float = 14.5 if ic_cls == ICON_CLASS_BUILDING else 9.0
			var icon_sz: float = (base_sz / maxf(0.18, cam_zoom)) * lerpf(0.68, 1.0, icon_melt_u)
			var ic_cull: Dictionary = _VoxelAtlasLRU.cull_part_two_stage(
				r_pos, icon_sz * 0.75, icon_sz * 0.55, icon_sz * 0.55,
				Vector2(cam_center_vs.x, cam_center_vs.y), cam_yaw_rad, elev_rad, view_hw, view_hh
			)
			if bool(ic_cull["visible"]):
				var ic_team: Color = ent.get("team_color", Color(0.18, 0.77, 0.84, 1.0))
				var r_q: Quaternion = (ent.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
				var r_ypr: Vector3 = quat_to_zyx_vs(r_q)
				var rel_heading: float = r_ypr.x + cam_yaw_rad
				var ic_sel: float = 1.0 if bool(ent.get("selected", false)) else 0.0
				var ic_gd_pos: Vector3 = vsvox_to_godot_pos(Vector3(r_pos.x, r_pos.y, r_pos.z + 8.0))
				var ic_basis := Basis(cam_right_gd * icon_sz, cam_up_gd * icon_sz, cam_fwd_gd)
				icon_instances.append({
					"xform": Transform3D(ic_basis, ic_gd_pos),
					"col": Color(ic_team.r, ic_team.g, ic_team.b, icon_melt_u),
					"custom": Color(float(ic_cls), rel_heading, ic_sel, 0.0),
				})
			elif skip_models:
				culled_s1 += 1

		# Once melted (icon_melt_raw >= 1.0), skip ALL model hierarchy, LRU, shadow & OBB/Impostor work!
		if skip_models:
			continue

		var decoded: Dictionary = _assets[aid]
		if not ent.has("id"):
			_warn_once("missing_id|" + aid, "Entity for asset '%s' is missing required stable 'id' key (array-index fallback corrupts HandbackController & EntityID on unit death!)." % aid)
		_validate_entity_part_keys(aid, decoded, ent)
		var can_dz: float = float(decoded.get("canonical_dz", 1.0))
		var sc: float = maxf(0.05, float(ent.get("scale", 1.0))) * model_scale_mul
		var is_static: bool = bool(ent.get("is_static_building", false))
		var use_team: float = 1.0 if bool(ent.get("use_team", false)) else 0.0
		var team_c: Color = ent.get("team_color", Color(0.18, 0.77, 0.84, 1.0))
		var team_packed := Color(team_c.r, team_c.g, team_c.b, use_team)
		var is_selected: bool = bool(ent.get("selected", false))
		var cut_z: float = float(ent.get("cutaway_z", -1.0))
		var restack_sp: float = float(ent.get("restack_spacing", 1.0))
		var ent_id_str: String = str(ent.get("id", ei))
		var ent_eid_byte: int = -1
		var eid_norm: float = 0.0

		var hier: Array[Dictionary] = resolve_hierarchy_6dof(decoded, ent)
		for pi in range(hier.size()):
			var node: Dictionary = hier[pi]
			var p: Dictionary = node["part"]
			var gsz: Vector3i = p["grid_size"]
			var w_pos: Vector3 = node["world_pos"]
			var rad: float = 0.5 * Vector3(float(gsz.x), float(gsz.y), float(gsz.z) * can_dz).length() * sc
			var cell_hw: float = 0.5 * (Vector2(float(gsz.x), float(gsz.y)).length() + 4.0) * sc
			var cell_hh: float = 0.5 * (Vector2(float(gsz.x), float(gsz.y)).length() * sin_e + float(gsz.z) * can_dz * cos_e + 6.0) * sc

			# Shadow Pass sunward frustum culling + Sun-Relative R8 Shadow Atlas LRU
			var sun_exp: Vector2 = shadow_layout["sunward_expand"]
			var shd_cull: Dictionary = _VoxelAtlasLRU.cull_part_two_stage(
				w_pos, rad, cell_hw, cell_hh, Vector2(cam_center_vs.x, cam_center_vs.y),
				cam_yaw_rad, elev_rad, view_hw, view_hh, sun_exp.x, sun_exp.x, sun_exp.y, sun_exp.y
			)
			if bool(shd_cull["visible"]):
				var is_elev: bool = int(ent.get("caster_layer", p["caster_layer_default"])) == 1
				var alt_world: float = (w_pos.z + 2.0) if is_elev else 0.0
				var sun_rel_yaw: float = float(node["world_yaw_rad"]) - sun_az_rad
				var q_shd: Dictionary = _VoxelAtlasLRU.quantize_facing_rad(sun_rel_yaw, 96 if is_static else 48)
				var shd_key: String = _VoxelAtlasLRU.make_shadow_key(aid, str(p["id"]), int(q_shd["idx"]), sun_el)
				var shd_slot = shadow_lru.peek(shd_key)
				if shd_slot == null and not suppress_new_bakes:
					var sb: Dictionary = compute_sun_shadow_bounds(p, can_dz, float(q_shd["snapped_rad"]), sun_el_rad)
					var acq_s: Dictionary = shadow_lru.acquire(shd_key, float(sb["cell_w"]), float(sb["cell_h"]))
					if str(acq_s["status"]) == "bake_now":
						shd_slot = acq_s["slot"]
						shd_slot["shd_offset_u"] = float(sb["offset_u"])
						shd_slot["shd_offset_v"] = float(sb["offset_v"])
						shadow_lru.record_bake_duration(0.05)
						if rd_baker != null and rd_baker.is_rd_available() and p["grid_tex3d"] != null:
							rd_baker.queue_shadow_bake({
								"grid_tex3d_rid": (p["grid_tex3d"] as Texture3D).get_rid(),
								"grid_size": gsz, "grid_mode": int(p["grid_mode"]),
								"pivot_xyz": p["pivot_xyz"], "canonical_dz": can_dz,
								"slot_x": int(shd_slot["x"]), "slot_y": int(shd_slot["y"]),
								"cell_w": int(shd_slot["cell_w"]), "cell_h": int(shd_slot["cell_h"]),
								"center_x": float(shd_slot["cell_w"]) * 0.5 - float(sb["offset_u"]),
								"center_y": float(shd_slot["cell_h"]) * 0.5 - float(sb["offset_v"]),
								"sun_rel_yaw_rad": float(q_shd["snapped_rad"]),
								"sun_elev_rad": sun_el_rad,
							})
				elif shd_slot != null:
					shadow_lru.acquire(shd_key, float(shd_slot["cell_w"]), float(shd_slot["cell_h"]))

				var kt: Vector2 = shadow_layout["k_throw_world"]
				var gp_x: float = w_pos.x + w_pos.z * kt.x
				var gp_y: float = w_pos.y + w_pos.z * kt.y
				if shd_slot != null:
					var ou: float = float(shd_slot["shd_offset_u"]) * sc
					var ov: float = float(shd_slot["shd_offset_v"]) * sc
					var wx: float = gp_x + cos(sun_az_rad) * ou - sin(sun_az_rad) * ov
					var wy: float = gp_y + sin(sun_az_rad) * ou + cos(sun_az_rad) * ov
					var dxg: float = wx - cam_center_vs.x
					var dyg: float = wy - cam_center_vs.y
					var sx_g: float = dxg * cy - dyg * sy
					var sy_g: float = -(dxg * sy + dyg * cy) * sin_e
					var inv_p: float = 1.0 / float(_VoxelAtlasLRU.ATLAS_PAGE_SIZE)
					shd_quad_floats.append_array([
						sx_g, sy_g, float(shd_slot["cell_w"]) * 0.5 * sc, float(shd_slot["cell_h"]) * 0.5 * sc,
						float(shd_slot["x"]) * inv_p, float(shd_slot["y"]) * inv_p,
						float(shd_slot["cell_w"]) * inv_p, float(shd_slot["cell_h"]) * inv_p,
						alt_world, sun_az_rad + cam_yaw_rad, 1.0 / sin_e, 0.0
					])
					shd_quad_count += 1

			# Main Viewport Two-Stage Frustum Culling BEFORE Impostor LRU lookup
			var cull: Dictionary = _VoxelAtlasLRU.cull_part_two_stage(
				w_pos, rad, cell_hw, cell_hh, Vector2(cam_center_vs.x, cam_center_vs.y),
				cam_yaw_rad, elev_rad, view_hw, view_hh
			)
			if not bool(cull["visible"]):
				if int(cull["stage_culled"]) == 1: culled_s1 += 1
				else: culled_s2 += 1
				continue
			parts_visible += 1
			if ent_eid_byte < 0:
				ent_eid_byte = _acquire_entity_id_byte(ent_id_str, is_selected, eid_overflow_box)
				eid_norm = float(ent_eid_byte) / 255.0

			var n_facings: int = _VoxelAtlasLRU.resolve_facing_count(Vector2(float(gsz.x), float(gsz.y)).length() * 0.5 * sc, is_static)
			var rel_yaw: float = float(node["world_yaw_rad"]) + cam_yaw_rad
			var qf: Dictionary = _VoxelAtlasLRU.quantize_facing_rad(rel_yaw, n_facings)
			var snapped_world_yaw: float = float(qf["snapped_rad"]) - cam_yaw_rad
			var imp_key: String = _VoxelAtlasLRU.make_impostor_key(aid, str(p["id"]), int(qf["idx"]), elev_deg)

			var cut_active: bool = (cut_z >= 0.0 and cut_z < float(gsz.z))
			var restack_active: bool = restack_sp < 0.999
			var tilt_mag: float = maxf(absf(float(node["world_pitch_rad"])), absf(float(node["world_roll_rad"])))

			var slot = null
			if (not force_raymarch) and (not cam_turning) and (not cut_active) and (not restack_active) and (tilt_mag <= deg_to_rad(0.35)):
				var existing = impostor_lru.peek(imp_key)
				if existing != null:
					slot = impostor_lru.acquire(imp_key, float(existing["cell_w"]), float(existing["cell_h"]))["slot"]
				elif not suppress_new_bakes:
					var ib: Dictionary = compute_impostor_bounds(p, can_dz, float(qf["snapped_rad"]), elev_rad)
					var acq: Dictionary = impostor_lru.acquire(imp_key, float(ib["cell_w"]), float(ib["cell_h"]))
					if str(acq["status"]) == "bake_now":
						slot = acq["slot"]
						slot["center_offset_x"] = float(ib["center_x"])
						slot["center_offset_y"] = float(ib["center_y"])
						slot["z_min_phys"] = Z_LOCAL_BIAS
						impostor_lru.record_bake_duration(0.12)
						if rd_baker != null and rd_baker.is_rd_available() and p["grid_tex3d"] != null:
							var page_h: Dictionary = impostor_lru.pages[int(slot["page_id"])]["gpu_handle"]
							rd_baker.queue_impostor_bake({
								"page": page_h,
								"grid_tex3d_rid": (p["grid_tex3d"] as Texture3D).get_rid(),
								"skin0_rid": (p["skin_tex0"] as Texture2D).get_rid(),
								"skin1_rid": (p["skin_tex1"] as Texture2D).get_rid(),
								"grid_size": gsz, "grid_mode": int(p["grid_mode"]),
								"pivot_xyz": p["pivot_xyz"], "canonical_dz": can_dz,
								"slot_x": int(slot["x"]), "slot_y": int(slot["y"]),
								"cell_w": int(slot["cell_w"]), "cell_h": int(slot["cell_h"]),
								"center_x": float(ib["center_x"]), "center_y": float(ib["center_y"]),
								"z_min_local": float(slot["z_min_phys"]),
								"elev_rad": elev_rad, "rel_yaw_rad": float(qf["snapped_rad"]),
							})

			var inst_key := "%s|%s" % [ent_id_str, str(p["id"])]
			var hb: Dictionary = handback.step(
				inst_key, dt_sec, force_raymarch or cam_turning,
				float(node["world_yaw_rad"]), float(node["world_pitch_rad"]), float(node["world_roll_rad"]),
				cut_active, restack_active, slot != null, snapped_world_yaw, node["world_quat"]
			)
			ease_sum += float(hb["ease"])
			ease_cnt += 1

			if int(hb["mode"]) == _VoxelHandback.MODE_IMPOSTOR and slot != null:
				parts_impostor += 1
				var page_id: int = int(slot["page_id"])
				if not imp_buckets.has(page_id):
					imp_buckets[page_id] = []
				var inv_p: float = 1.0 / float(_VoxelAtlasLRU.ATLAS_PAGE_SIZE)
				var gd_pos: Vector3 = vsvox_to_godot_pos(w_pos)
				var cw_sc: float = float(slot["cell_w"]) * sc
				var ch_sc: float = float(slot["cell_h"]) * sc
				# Camera-aligned screen-facing billboard basis matching orthographic projection exactly
				var quad_basis := Basis(cam_right_gd * cw_sc, cam_up_gd * ch_sc, cam_fwd_gd)
				var signed_uv_w: float = (float(slot["cell_w"]) * inv_p) * (1.0 if use_team > 0.5 else -1.0)
				imp_buckets[page_id].append({
					"xform": Transform3D(quad_basis, gd_pos),
					"col": Color(team_c.r, team_c.g, team_c.b, eid_norm),
					"custom": Color(
						float(slot["x"]) * inv_p, float(slot["y"]) * inv_p,
						signed_uv_w, float(slot["cell_h"]) * inv_p
					),
				})
			else:
				if int(hb["mode"]) == _VoxelHandback.MODE_HANDBACK_SLEW:
					parts_slew += 1
				else:
					parts_raymarch += 1
				var bkey := "%s|%d" % [aid, pi]
				var gd_pos: Vector3 = vsvox_to_godot_pos(w_pos)
				var rq_vs: Quaternion = hb["render_quat_vs"]
				var gd_basis := Basis(vsvox_to_godot_quat(rq_vs)).scaled(Vector3.ONE * sc)
				obb_buckets[bkey].append({
					"xform": Transform3D(gd_basis, gd_pos),
					"col": team_packed,
					"custom": Color(eid_norm, cut_z if cut_active else -1.0, restack_sp, float(hb["ease"])),
				})

	# Periodic O(active) cleanup of destroyed units in HandbackController & EntityID Slot Pool
	if not skip_models:
		_prune_accum_sec += maxf(0.0, dt_sec)
		if _prune_accum_sec >= 0.5:
			_prune_accum_sec = 0.0
			handback.prune_stale(2.0)
			prune_entity_id_slots(2.0)

	# Queue RD Compute Shadow Composition & flush dirty RD jobs (skip shadow resize when melted to icons!)
	if rd_baker != null and rd_baker.is_rd_available():
		if not skip_models:
			rd_baker.queue_shadow_compose(
				int(shadow_layout["shadow_w"]), int(shadow_layout["shadow_h"]),
				shadow_layout["uv_xform"], shd_quad_floats, shd_quad_count
			)
		rd_baker.flush_render_thread()

	# Bulk push all MultiMesh buffers via RenderingServer.multimesh_set_buffer (20 floats/inst, Trap #3!)
	var t_pack0: int = Time.get_ticks_usec()
	var dc_obb: int = 0
	var dc_imp: int = 0
	var dc_icons: int = 0
	# Synchronize exactly with Ortho Camera3D (cam_dist=512, near=1, far=2048) so GPUParticles3D & terrain match 1:1!
	var depth_range: Vector2 = camera.get("depth_range", Vector2(-1536.0, 511.0))

	for bkey in obb_buckets.keys():
		var arr: Array = obb_buckets[bkey]
		var rec: Dictionary = _obb_batches[bkey]
		var cnt: int = arr.size()
		var buf := PackedFloat32Array()
		buf.resize(cnt * INSTANCE_STRIDE_FLOATS)
		for i in range(cnt):
			var it: Dictionary = arr[i]
			write_instance_20f(buf, i, it["xform"], it["col"], it["custom"])
		push_multimesh_buffer_20f(rec["mm"], cnt, buf)
		(rec["mmi"] as MultiMeshInstance3D).visible = cnt > 0
		if rec["mmi_id"] != null:
			(rec["mmi_id"] as MultiMeshInstance3D).visible = cnt > 0
		if cnt > 0:
			dc_obb += 1
			_sync_shader_params(rec["mat"], cam_center_vs, cam_right_vs, cam_to_cam_vs, cam_yaw_rad, elev_rad, depth_range, sun_dir_vr, lighting, shadow_layout)
			if rec["mat_id"] != null:
				_sync_id_params(rec["mat_id"], cam_center_vs, cam_to_cam_vs, elev_rad, depth_range)

	for page_id in _imp_batches.keys():
		var arr: Array = imp_buckets.get(page_id, [])
		var rec: Dictionary = _imp_batches[page_id]
		var cnt: int = arr.size()
		var buf := PackedFloat32Array()
		buf.resize(cnt * INSTANCE_STRIDE_FLOATS)
		for i in range(cnt):
			var it: Dictionary = arr[i]
			write_instance_20f(buf, i, it["xform"], it["col"], it["custom"])
		push_multimesh_buffer_20f(rec["mm"], cnt, buf)
		(rec["mmi"] as MultiMeshInstance3D).visible = cnt > 0
		if rec["mmi_id"] != null:
			(rec["mmi_id"] as MultiMeshInstance3D).visible = cnt > 0
		if cnt > 0:
			dc_imp += 1
			_sync_shader_params(rec["mat"], cam_center_vs, cam_right_vs, cam_to_cam_vs, cam_yaw_rad, elev_rad, depth_range, sun_dir_vr, lighting, shadow_layout)
			if rec["mat_id"] != null:
				_sync_id_params(rec["mat_id"], cam_center_vs, cam_to_cam_vs, elev_rad, depth_range)

	# Push 1 SINGLE Instanced Draw Call for ALL Strategic Zoom Icons (9/9 Icon Melt!)
	if icon_instances.size() > 0 and _icon_mm == null:
		if _icon_shader == null:
			_load_shaders()
		_ensure_strategic_icon_batch()
	if _icon_mm != null and _icon_mmi != null:
		var ic_cnt: int = icon_instances.size()
		var ic_buf := PackedFloat32Array()
		ic_buf.resize(ic_cnt * INSTANCE_STRIDE_FLOATS)
		for i in range(ic_cnt):
			var it: Dictionary = icon_instances[i]
			write_instance_20f(ic_buf, i, it["xform"], it["col"], it["custom"])
		push_multimesh_buffer_20f(_icon_mm, ic_cnt, ic_buf)
		_icon_mmi.visible = ic_cnt > 0
		if ic_cnt > 0:
			dc_icons = 1

	var pack_ms: float = float(Time.get_ticks_usec() - t_pack0) / 1000.0
	var total_ms: float = float(Time.get_ticks_usec() - t0_usec) / 1000.0
	var imp_tel: Dictionary = impostor_lru.get_telemetry()
	var shd_tel: Dictionary = shadow_lru.get_telemetry()

	last_telemetry = {
		"draw_calls_impostor": dc_imp,
		"draw_calls_obb": dc_obb,
		"draw_calls_icons": dc_icons,
		"draw_calls_total": dc_imp + dc_obb + dc_icons + 2,
		"parts_visible": parts_visible,
		"parts_impostor": parts_impostor,
		"parts_raymarch": parts_raymarch,
		"parts_slew": parts_slew,
		"icons_visible": icon_instances.size(),
		"icon_melt_u": icon_melt_u,
		"in_strategic_zoom": _in_strategic_zoom,
		"culled_stage1": culled_s1,
		"culled_stage2": culled_s2,
		"avg_ease": ease_sum / float(ease_cnt) if ease_cnt > 0 else 0.0,
		"imp_lru_hit_rate": float(imp_tel["hit_rate"]),
		"imp_lru_bakes": int(imp_tel["bakes"]),
		"shd_lru_bakes": int(shd_tel["bakes"]),
		"chatter_count": int(handback.total_chatter_events),
		"eid_slots_used": _eid_slot_by_ent.size(),
		"eid_overflow_count": int(eid_overflow_box[0]),
		"debug_warnings": _warned_keys.size(),
		"pack_ms": pack_ms,
		"frame_cpu_ms": total_ms,
		"shadow_layout": shadow_layout,
	}
	return last_telemetry


func _sync_shader_params(
	mat: ShaderMaterial,
	cam_center_vs: Vector3,
	cam_right_vs: Vector3,
	cam_to_cam_vs: Vector3,
	cam_yaw_rad: float,
	elev_rad: float,
	depth_range: Vector2,
	sun_dir_vr: Vector3,
	lighting: Dictionary,
	shadow_layout: Dictionary
) -> void:
	if mat == null:
		return
	mat.set_shader_parameter("cam_center_vs", cam_center_vs)
	mat.set_shader_parameter("cam_right_vs", cam_right_vs)
	mat.set_shader_parameter("cam_to_cam_vs", cam_to_cam_vs)
	mat.set_shader_parameter("cam_yaw_rad", cam_yaw_rad)
	mat.set_shader_parameter("elev_rad", elev_rad)
	mat.set_shader_parameter("depth_range", depth_range)
	mat.set_shader_parameter("sun_dir_vr", sun_dir_vr)
	mat.set_shader_parameter("sun_color", lighting.get("sun_color", Vector3(1.0, 0.96, 0.88)))
	mat.set_shader_parameter("ambient_color", lighting.get("ambient_color", Vector3(0.35, 0.39, 0.46)))
	mat.set_shader_parameter("shadow_strength", float(lighting.get("shadow_strength", 0.58)))
	mat.set_shader_parameter("k_throw_world", shadow_layout["k_throw_world"])
	mat.set_shader_parameter("shadow_uv_xform", shadow_layout["uv_xform"])
	mat.set_shader_parameter("debug_tint_mode", debug_tint_mode)


func _sync_id_params(mat_id: ShaderMaterial, cam_center_vs: Vector3, cam_to_cam_vs: Vector3, elev_rad: float, depth_range: Vector2) -> void:
	mat_id.set_shader_parameter("cam_center_vs", cam_center_vs)
	mat_id.set_shader_parameter("cam_to_cam_vs", cam_to_cam_vs)
	mat_id.set_shader_parameter("elev_rad", elev_rad)
	mat_id.set_shader_parameter("depth_range", depth_range)


## Backward-compatible OBB batching entry point (now powered by bulk 20-float `multimesh_set_buffer`!).
func update_instances(entities: Array) -> int:
	var tel: Dictionary = update_frame(
		entities,
		{"force_raymarch": true, "art_w": 8192, "art_h": 8192},
		{"sun_az_deg": sun_azimuth_deg, "sun_el_deg": sun_elevation_deg},
		0.016
	)
	return int(tel["draw_calls_obb"])
