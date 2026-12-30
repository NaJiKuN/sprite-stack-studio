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
const MAIN_SCENE_LAYER_MASK := 1        # Visual Layer 1 (bit 0)
const ENTITY_ID_LAYER_MASK := 2         # Visual Layer 2 (bit 1)
const WATER_REFLECTION_LAYER_MASK := 4  # Visual Layer 3 (bit 2)
const ENTITY_ID_MAX_SLOTS := 1021       # 10-bit fp16-safe slots [1..1021]; 1022=bp_valid, 1023=bp_invalid
const ENTITY_ID_BLUEPRINT_VALID_SLOT := 1022
const ENTITY_ID_BLUEPRINT_INVALID_SLOT := 1023
const ENTITY_ID_SELECT_BIT := 1024      # bit 10 -> total code in [0..2047] (0 ULP in fp16 & fp32!)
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
var _eid_slot_by_ent: Dictionary = {} # ent_id_str -> 10-bit slot (1..1023)
var _eid_ent_by_slot: Dictionary = {} # 10-bit slot (1..1023) -> ent_id_str (O(1) reverse map for pixel picking!)
var _eid_last_seen_t: Dictionary = {} # ent_id_str -> handback sim_time
var _eid_next_slot: int = 1           # O(1) bump allocator (0 prefill loop!)
var _eid_recycled_slots: Array[int] = []
var _imp_miss_first_frame: Dictionary = {} # imp_key -> first-seen frame idx (2 FIFO anti-starvation!)
var _frame_counter: int = 0
var _prune_accum_sec: float = 0.0
var _fx_time_sec: float = 0.0
var _entity_fx_img: Image = null
var _entity_fx_tex: ImageTexture = null
var _entity_fx_dirty: bool = false
var _entity_fx_written_slots: Dictionary = {} # slot10 -> true (cleared lazily to 0 when FX ends!)
var _fx_slot_last_frame: Dictionary = {} # slot10 -> _frame_counter (deduplicates update_water_reflections!)
var _last_water_level_z: float = -999.0
var _env_surf_tex: Texture2D = null
var _env_surf_enabled: bool = false
var _env_window_params: Vector4 = Vector4(-512.0, -512.0, 0.0, 0.0)
var _prewarmed_elastic_keys: Dictionary = {}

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
	_eid_next_slot = 1
	_eid_recycled_slots.clear()
	_init_entity_fx_texture()


func _init_entity_fx_texture() -> void:
	if _entity_fx_img != null:
		return
	# Forward-compatible 1024x2 RGBA8 (8 KB, strictly linear — NEVER source_color!):
	# Row 0: R = hit_flash, G = stealth_dither, B = (pattern_mode4 | intensity4<<4), A = flags (bit0 = hologram_scanline)
	# Row 1: RGB = linear status_tint_rgb, A = wipe_z_progress (v1.5.0 forward-compatible!)
	_entity_fx_img = Image.create(1024, 2, false, Image.FORMAT_RGBA8)
	_entity_fx_img.fill(Color(0.0, 0.0, 0.0, 0.0))
	var bp_b: float = float(1 | (12 << 4)) / 255.0
	var bp_a: float = 1.0 / 255.0
	_entity_fx_img.set_pixel(ENTITY_ID_BLUEPRINT_VALID_SLOT, 0, Color(0.0, 0.0, bp_b, bp_a))
	_entity_fx_img.set_pixel(ENTITY_ID_BLUEPRINT_VALID_SLOT, 1, Color(0.18, 0.96, 0.45, 0.0))
	_entity_fx_img.set_pixel(ENTITY_ID_BLUEPRINT_INVALID_SLOT, 0, Color(0.0, 0.0, bp_b, bp_a))
	_entity_fx_img.set_pixel(ENTITY_ID_BLUEPRINT_INVALID_SLOT, 1, Color(0.98, 0.24, 0.20, 0.0))
	_entity_fx_tex = ImageTexture.create_from_image(_entity_fx_img)
	_entity_fx_dirty = false


func get_entity_fx_texture() -> Texture2D:
	if _entity_fx_tex == null:
		_init_entity_fx_texture()
	return _entity_fx_tex


static func _resolve_status_fx(ent: Dictionary) -> Dictionary:
	var mode: int = int(ent.get("fx_pattern", 0))
	var inten: float = clampf(float(ent.get("status_intensity", 0.0)), 0.0, 1.0)
	var col := Color(0.0, 0.0, 0.0, 0.0)
	if ent.has("status_tint"):
		var raw = ent["status_tint"]
		if raw is Color:
			col = raw as Color
			if mode == 0: mode = 2
			if inten <= 0.001: inten = 0.65
		else:
			var s := str(raw).to_lower()
			if s == "cryo" or s == "frost":
				mode = 2; col = Color(0.32, 0.78, 1.0, 1.0); if inten <= 0.001: inten = 0.72
			elif s == "shield":
				mode = 3; col = Color(0.24, 0.88, 1.0, 1.0); if inten <= 0.001: inten = 0.68
			elif s == "poison" or s == "acid":
				mode = 4; col = Color(0.32, 0.94, 0.26, 1.0); if inten <= 0.001: inten = 0.68
			elif s == "emp":
				mode = 5; col = Color(0.54, 0.68, 1.0, 1.0); if inten <= 0.001: inten = 0.75
			elif s == "overcharge" or s == "rage":
				mode = 6; col = Color(1.0, 0.48, 0.16, 1.0); if inten <= 0.001: inten = 0.75
	return {"mode": clampi(mode, 0, 15), "inten": inten, "col": col}


func _write_entity_fx_for_slot(slot10: int, ent: Dictionary, terrain_node: Variant = null, decoded: Dictionary = {}, sc_override: float = -1.0, flex_q: int = 0, H_q: int = 0) -> void:
	if slot10 <= 0 or slot10 >= ENTITY_ID_BLUEPRINT_VALID_SLOT:
		return
	if int(_fx_slot_last_frame.get(slot10, -1)) == _frame_counter:
		return
	_fx_slot_last_frame[slot10] = _frame_counter
	if _entity_fx_img == null:
		_init_entity_fx_texture()
	var hf: float = clampf(float(ent.get("hit_flash", 0.0)), 0.0, 1.0)
	var st: float = clampf(float(ent.get("stealth_dither", 0.0)), 0.0, 1.0)
	var st_fx: Dictionary = _resolve_status_fx(ent)
	var pat_m: int = int(st_fx["mode"])
	var pat_i: int = int(round(float(st_fx["inten"]) * 15.0))
	var fq: int = clampi(flex_q, 0, 7)
	var hq: int = clampi(H_q, 1, 255) if fq > 0 else 0
	var is_wet: bool = false
	if (not bool(ent.get("is_static_building", false))) and terrain_node != null and is_instance_valid(terrain_node) and terrain_node.has_method("is_flooded"):
		var wz_raw = terrain_node.get("water_level_z")
		var water_z: float = float(wz_raw) if wz_raw != null else -999.0
		if water_z > -900.0:
			var dec: Dictionary = decoded
			if dec.is_empty():
				var aid: String = str(ent.get("asset_id", "default"))
				if _assets.has(aid):
					dec = _assets[aid]
			var parts_arr: Array = dec.get("parts", [])
			var gsz_y: float = float((parts_arr[0]["grid_size"] as Vector3i).y) if not parts_arr.is_empty() else 32.0
			var sc_p: float = sc_override if sc_override > 0.0 else maxf(0.05, float(ent.get("scale", 1.0)))
			var rp_pos: Vector3 = ent.get("pos_vs", Vector3.ZERO)
			var q_vs: Quaternion = (ent.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
			var probe_off: Vector3 = (q_vs * Vector3(0.0, 1.0, 0.0)) * (0.42 * gsz_y * sc_p)
			var on_platform: bool = bool(ent.get("on_platform", false))
			var has_sh: bool = terrain_node.has_method("sample_height")
			for p_probe in [rp_pos, rp_pos + probe_off, rp_pos - probe_off]:
				if bool(terrain_node.call("is_flooded", p_probe.x, p_probe.y)):
					var th_p: float = float(terrain_node.call("sample_height", p_probe.x, p_probe.y)) if has_sh else -999.0
					if p_probe.z <= water_z + 1.2 or ((not on_platform) and rp_pos.z <= water_z + 2.0 and th_p < water_z):
						is_wet = true
						break
	var has_fx: bool = (hf > 0.004) or (st > 0.004) or (pat_m > 0 and pat_i > 0) or is_wet or (fq > 0)
	if has_fx:
		var flags_b: int = (1 if pat_m == 1 else 0) | (2 if is_wet else 0) | ((fq & 7) << 2)
		var b_byte: int = (pat_m & 15) | ((pat_i & 15) << 4)
		var c0 := Color(hf, st, float(b_byte) / 255.0, float(flags_b) / 255.0)
		var tc: Color = st_fx["col"]
		var c1 := Color(tc.r, tc.g, tc.b, float(hq) / 255.0)
		_entity_fx_img.set_pixel(slot10, 0, c0)
		_entity_fx_img.set_pixel(slot10, 1, c1)
		_entity_fx_written_slots[slot10] = true
		_entity_fx_dirty = true
	elif _entity_fx_written_slots.has(slot10):
		_entity_fx_img.set_pixel(slot10, 0, Color(0.0, 0.0, 0.0, 0.0))
		_entity_fx_img.set_pixel(slot10, 1, Color(0.0, 0.0, 0.0, 0.0))
		_entity_fx_written_slots.erase(slot10)
		_entity_fx_dirty = true


func _flush_entity_fx_tex() -> void:
	if not _entity_fx_dirty or _entity_fx_img == null:
		return
	if _entity_fx_tex == null:
		_entity_fx_tex = ImageTexture.create_from_image(_entity_fx_img)
	else:
		_entity_fx_tex.update(_entity_fx_img)
	_entity_fx_dirty = false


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


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and rd_baker != null:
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
	if q.length_squared() < 1e-12:
		return Vector3.ZERO
	var qn: Quaternion = q.normalized()
	if qn.w < 0.0:
		qn = -qn
	var zw_len: float = sqrt(qn.z * qn.z + qn.w * qn.w)
	var yaw: float
	if zw_len > 1e-7:
		yaw = 2.0 * atan2(qn.z, qn.w)
	else:
		var fwd: Vector3 = qn * Vector3(0.0, 1.0, 0.0)
		yaw = atan2(-fwd.x, fwd.y)
	var q_tilt: Quaternion = (Quaternion(Vector3(0.0, 0.0, 1.0), -yaw) * qn).normalized()
	if q_tilt.w < 0.0:
		q_tilt = -q_tilt
	var v_len: float = sqrt(q_tilt.x * q_tilt.x + q_tilt.y * q_tilt.y)
	if v_len < 1e-7:
		return Vector3(yaw, 0.0, 0.0)
	var mag: float = 2.0 * atan2(v_len, q_tilt.w)
	return Vector3(yaw, (q_tilt.x / v_len) * mag, (q_tilt.y / v_len) * mag)


## Phase 5A: Signed 3-bit pivot-relative tread_mid_z encoder (`-10.0 + 3.0 * bin` covers `[-10..+11]` vox).
static func encode_tread_mid_z_bin(mid_z_rel: float) -> int:
	return clampi(int(round((mid_z_rel + 10.0) / 3.0)), 0, 7)


## Auto-compute part-local tread midpoint Z from `z_min_phys` (works for BOTH bottom-pivoted & center-pivoted assets!).
static func compute_part_default_tread_mid_z(p: Dictionary, can_dz: float) -> float:
	var piv: Vector3 = p["pivot_xyz"]
	var gsz: Vector3i = p["grid_size"]
	var z_min: float = float(p.get("z_min_phys", -piv.z * can_dz))
	var z_max: float = float(p.get("z_max_phys", (float(gsz.z) - piv.z) * can_dz))
	return z_min + clampf(0.35 * maxf(1.0, z_max - z_min), 2.5, 9.0)


## Phase 5A: Exact circular sweep radius around local XY pivot for spinning rotor parts.
static func compute_part_rotor_sweep_radius(p: Dictionary) -> float:
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	return maxf(maxf(absf(-piv.x), absf(float(gsz.x) - piv.x)), maxf(absf(-piv.y), absf(float(gsz.y) - piv.y)))


static func is_part_z_rotor(p: Dictionary) -> bool:
	var mot: Dictionary = p.get("motion", {})
	return str(mot.get("mode", "")) == "spin" and str(mot.get("axis", "z")) == "z"


## Pack 18-bit integer into strictly orthogonal `MODEL_MATRIX[2] = cam_fwd_gd * (1.0 + float(code))` (`det > 0`, 0 NaN!).
## Hard bit ceiling: 18 bits (`max = 262,015`, ~7x float32 safety margin below 0.5 -- NEVER add a 19th bit!).
## Layout:
## - bits 0..8   (9b): rel_yaw_384 (0..383 -> 0.0000 deg error for 32/48/64/128/192/384 facings!)
## - bit  9      (1b): aux_mode (0 = ground/treads, 1 = spinning rotor -- physically mutually exclusive)
## - bits 10..15 (6b): aux_payload:
##     * mode 0: tread_en(bit 0) | tread_ph(bits 1..2) | mid_z_signed(bits 3..5)
##     * mode 1: rotor_blur(bits 0..3)
## - bits 16..17 (2b): damage_q (0..3: intact, chipped, scorched+embers, ruined)
static func pack_impostor_micro_code(
	rel_yaw_rad: float,
	tread_en: bool,
	tread_phase: float,
	rotor_blur: float,
	mid_z_rel: float,
	damage_level: float = 0.0
) -> int:
	var yaw384: int = int(round(fposmod(rel_yaw_rad, TAU) / TAU * 384.0)) % 384
	var rb: int = clampi(int(round(clampf(rotor_blur, 0.0, 1.0) * 15.0)), 0, 15)
	var aux_mode: int = 1 if rb > 0 else 0
	var aux_pay: int = 0
	if aux_mode == 1:
		aux_pay = rb
	else:
		var ten: int = 1 if tread_en else 0
		var tph: int = int(floor(fposmod(tread_phase, 4.0))) & 3
		var mzb: int = encode_tread_mid_z_bin(mid_z_rel)
		aux_pay = ten | (tph << 1) | (mzb << 3)
	var dmg_q: int = clampi(int(round(clampf(damage_level, 0.0, 1.0) * 3.0)), 0, 3)
	return yaw384 | (aux_mode << 9) | (aux_pay << 10) | (dmg_q << 16)


## Pack 15-bit OBB micro_code + hb_ease into `INSTANCE_CUSTOM.w = float(code15) * 4.0 + clamp(hb_ease, 0, 1)`.
## Layout: aux_mode(0) | aux_payload(1..6) | damage_q(7..8) | frame_idx6(9..14) -> max 131,069 (0 ULP in float32!).
static func pack_obb_micro_custom_w(
	hb_ease: float,
	tread_en: bool,
	tread_phase: float,
	rotor_blur: float,
	mid_z_rel: float,
	damage_level: float = 0.0,
	frame_idx: int = 0
) -> float:
	var rb: int = clampi(int(round(clampf(rotor_blur, 0.0, 1.0) * 15.0)), 0, 15)
	var aux_mode: int = 1 if rb > 0 else 0
	var aux_pay: int = 0
	if aux_mode == 1:
		aux_pay = rb
	else:
		var ten: int = 1 if tread_en else 0
		var tph: int = int(floor(fposmod(tread_phase, 4.0))) & 3
		var mzb: int = encode_tread_mid_z_bin(mid_z_rel)
		aux_pay = ten | (tph << 1) | (mzb << 3)
	var dmg_q: int = clampi(int(round(clampf(damage_level, 0.0, 1.0) * 3.0)), 0, 3)
	var f6: int = frame_idx & 63
	var code15: int = aux_mode | (aux_pay << 1) | (dmg_q << 7) | (f6 << 9)
	return float(code15) * 4.0 + clampf(hb_ease, 0.0, 1.0)


## Encode CNS-384 sub-facing delta k in [32..96] (k=64 -> d_yaw=0, k=0 -> identity, covers +-11.25 deg for 16-facing parts at 0.0 ULP!).
static func encode_cns384_k(rel_yaw_true: float, rel_yaw_baked: float) -> int:
	var d_yaw: float = clampf(wrapf(rel_yaw_true - rel_yaw_baked, -PI, PI), -0.20, 0.20)
	return 64 + clampi(int(round(d_yaw / (TAU / 1024.0))), -32, 32)


## Encode OPRT-8 pure-swing 12-bit vr tilt in [0..4095] (0 -> flat identity) for 0.0 ULP INSTANCE_CUSTOM.y.
static func encode_oprt8_tilt12(world_quat: Quaternion, world_yaw_rad: float, cam_yaw_rad: float) -> int:
	var q_tw: Quaternion = (world_quat * Quaternion(Vector3(0.0, 0.0, 1.0), -world_yaw_rad)).normalized()
	if q_tw.w < 0.0:
		q_tw = -q_tw
	var v_xyz := Vector3(q_tw.x, q_tw.y, q_tw.z)
	var v_len: float = v_xyz.length()
	if v_len < 1e-7:
		return 0
	var ang: float = 2.0 * atan2(v_len, q_tw.w)
	var rv_w: Vector3 = v_xyz * (ang / v_len)
	var c_cam: float = cos(cam_yaw_rad)
	var s_cam: float = sin(cam_yaw_rad)
	var alpha_vr: float = c_cam * rv_w.x - s_cam * rv_w.y
	var beta_vr: float = s_cam * rv_w.x + c_cam * rv_w.y
	if maxf(absf(alpha_vr), absf(beta_vr)) < 0.002:
		return 0
	var q_step: float = deg_to_rad(8.0) / 31.0
	var aq: int = clampi(int(round(alpha_vr / q_step)) + 32, 1, 63)
	var bq: int = clampi(int(round(beta_vr / q_step)) + 32, 1, 63)
	return (aq << 6) | bq


## Deterministic Lockstep frame resolver for an entity dict (supports clip+clip_time OR explicit frame_idx).
static func resolve_entity_frame_info(decoded: Dictionary, entity: Dictionary) -> Dictionary:
	if entity.has("frame_idx"):
		var fi: int = int(entity["frame_idx"])
		var sfi: int = int(entity.get("shadow_frame_idx", fi))
		return {"frame_idx": fi, "shadow_frame_idx": sfi, "shadow_stride": 1, "clip_id": str(entity.get("clip", ""))}
	var clips_arr: Array = decoded.get("clips", [])
	if entity.has("clip") or not clips_arr.is_empty():
		return _VsvoxLoader.resolve_clip_frame(decoded, str(entity.get("clip", "")), float(entity.get("clip_time", 0.0)))
	return {"frame_idx": 0, "shadow_frame_idx": 0, "shadow_stride": 1, "clip_id": ""}


## Resolve full multi-level 6-DOF part hierarchy for an entity dict.
## Supports `part_poses` (incl. `linear_offset_vs` & per-part `frame_idx`), `recoil_by_part`, `only_part_id`,
## `hidden_parts`, and v1.4.0 `Sparse Attach Deltas` (`Hip Bobbing`) with safe `posmod` clamping against `--watch`.
static func resolve_hierarchy_6dof(decoded: Dictionary, entity: Dictionary) -> Array[Dictionary]:
	var parts: Array = decoded.get("parts", [])
	var n: int = parts.size()
	var full_resolved: Array[Dictionary] = []
	full_resolved.resize(n)

	var root_pos: Vector3 = entity.get("pos_vs", Vector3.ZERO)
	var root_q: Quaternion = (entity.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
	var sc: float = maxf(0.05, float(entity.get("scale", 1.0)))
	var part_poses: Dictionary = entity.get("part_poses", {})
	var recoil_map: Dictionary = entity.get("recoil_by_part", {})
	var only_part_id: String = str(entity.get("only_part_id", ""))
	var hidden_arr: Array = entity.get("hidden_parts", [])
	var hidden_set: Dictionary = {}
	for hp in hidden_arr:
		hidden_set[str(hp)] = true

	var finfo: Dictionary = resolve_entity_frame_info(decoded, entity)
	var ent_f: int = int(finfo["frame_idx"])
	var ent_sf: int = int(finfo["shadow_frame_idx"])
	var ad_map: Dictionary = decoded.get("attach_delta_map", {})

	var out: Array[Dictionary] = []
	for pi in range(n):
		var p: Dictionary = parts[pi]
		var pid: String = str(p["id"])
		var pose: Dictionary = part_poses.get(pid, {})
		var p_fc: int = maxi(1, int(p.get("frame_count", 1)))
		var p_frame: int = posmod(int(pose.get("frame_idx", ent_f)), p_fc) if p_fc > 1 else 0
		var p_sframe: int = posmod(int(pose.get("shadow_frame_idx", ent_sf)), p_fc) if p_fc > 1 else 0

		if not only_part_id.is_empty():
			if pid != only_part_id:
				continue
			# Detached single-part mode: render strictly around part's own pivot_xyz (ignore attach_xyz & parent!)
			var q_single: Quaternion = root_q
			if pose.has("world_quat_vs"):
				q_single = (pose["world_quat_vs"] as Quaternion).normalized()
			var lin_off_s: Vector3 = (pose.get("linear_offset_vs", Vector3.ZERO) as Vector3) * sc
			var ypr_s: Vector3 = quat_to_zyx_vs(q_single)
			out.append({
				"part": p,
				"part_idx": pi,
				"pose": pose,
				"frame_idx": p_frame,
				"shadow_frame_idx": p_sframe,
				"world_pos": root_pos + lin_off_s,
				"world_quat": q_single,
				"world_yaw_rad": ypr_s.x,
				"world_pitch_rad": ypr_s.y,
				"world_roll_rad": ypr_s.z,
			})
			return out

		var pidx: int = int(p.get("parent_idx", -1))
		var p_pos: Vector3 = root_pos
		var p_q: Quaternion = root_q
		var parent_frame: int = 0
		if pidx >= 0 and pidx < pi and not full_resolved[pidx].is_empty():
			p_pos = full_resolved[pidx]["world_pos"]
			p_q = full_resolved[pidx]["world_quat"]
			parent_frame = int(full_resolved[pidx]["frame_idx"])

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
		# v1.4.0 Hip Bobbing: apply sparse per-parent-frame attach delta in parent local space!
		if pidx >= 0 and parent_frame > 0 and not ad_map.is_empty():
			var ad_key: int = (pi << 16) | parent_frame
			if ad_map.has(ad_key):
				att += (ad_map[ad_key]["delta_xyz"] as Vector3) * sc

		var rec_local := Vector3.ZERO
		if recoil_map.has(pid):
			var rec_v = recoil_map[pid]
			if rec_v is Vector3:
				rec_local = rec_v * sc
			elif rec_v is Dictionary:
				var off_px: float = float(rec_v.get("offset_px", 0.0)) * sc
				rec_local = Vector3(0.0, -off_px, 0.0) # -Y bore recoil in VoxelStack convention

		var lin_off: Vector3 = (pose.get("linear_offset_vs", Vector3.ZERO) as Vector3) * sc
		var w_pos: Vector3 = resolve_child_world_pos_vs(p_pos, p_q, q_world, att, rec_local) + lin_off
		var ypr: Vector3 = quat_to_zyx_vs(q_world)
		var entry := {
			"part": p,
			"part_idx": pi,
			"pose": pose,
			"frame_idx": p_frame,
			"shadow_frame_idx": p_sframe,
			"world_pos": w_pos,
			"world_quat": q_world,
			"world_yaw_rad": ypr.x,
			"world_pitch_rad": ypr.y,
			"world_roll_rad": ypr.z,
		}
		full_resolved[pi] = entry
		if not hidden_set.has(pid):
			out.append(entry)
	return out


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


## Compute strict integer local centering offset `c_loc = floor(center(frame_bounds[f]) - pivot)`
## so small/animated parts (trooper, gun barrels) pack 100% into the 32 px slab tier with 0.0000 DEPTH drift!
## Forced to Vector3.ZERO for spinning rotors so the rotor_blur disc never shifts off its shaft.
static func compute_part_frame_c_loc(p: Dictionary, can_dz: float, frame_idx: int = 0, use_rotor_sweep: bool = false, is_elastic: bool = false) -> Vector3:
	if use_rotor_sweep:
		return Vector3.ZERO
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var fbounds: Array = p.get("frame_bounds", [])
	var fb: Array = [0, 0, 0, gsz.x, gsz.y, gsz.z]
	if frame_idx >= 0 and frame_idx < fbounds.size():
		fb = fbounds[frame_idx]
	if is_elastic:
		var h_phys: float = float(int(fb[5]) - int(fb[2])) * can_dz
		return Vector3(0.0, 0.0, floor(0.5 * h_phys))
	var cx: float = 0.5 * float(int(fb[0]) + int(fb[3]))
	var cy: float = 0.5 * float(int(fb[1]) + int(fb[4]))
	var cz: float = 0.5 * float(int(fb[2]) + int(fb[5])) * can_dz
	return Vector3(floor(cx - piv.x), floor(cy - piv.y), floor(cz - piv.z * can_dz))


static func build_part_frame_c_loc_array(p: Dictionary, can_dz: float, use_rotor_sweep: bool = false) -> Array[Vector3]:
	var arr: Array[Vector3] = []
	arr.resize(64)
	var fc: int = mini(64, maxi(1, int(p.get("frame_count", 1))))
	for f in range(64):
		arr[f] = compute_part_frame_c_loc(p, can_dz, f, use_rotor_sweep) if f < fc else Vector3.ZERO
	return arr


static func compute_impostor_bounds(p: Dictionary, can_dz: float, rel_yaw_rad: float, elev_rad: float, use_rotor_sweep: bool = false, frame_idx: int = 0, is_elastic: bool = false) -> Dictionary:
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var sin_e: float = sin(elev_rad)
	var cos_e: float = cos(elev_rad)
	if use_rotor_sweep:
		var zs_r: Array[float] = [-piv.z * can_dz, (float(gsz.z) - piv.z) * can_dz]
		var r_sweep: float = compute_part_rotor_sweep_radius(p)
		var z_ext: float = maxf(absf(zs_r[0]), absf(zs_r[1]))
		var half_x_r: float = ceil(r_sweep) + 2.0
		var half_y_r: float = ceil(r_sweep * sin_e + z_ext * cos_e) + 2.0
		return {
			"cell_w": maxi(4, int(half_x_r * 2.0)),
			"cell_h": maxi(4, int(half_y_r * 2.0)),
			"center_x": half_x_r,
			"center_y": half_y_r,
			"c_loc": Vector3.ZERO,
		}
	var fbounds: Array = p.get("frame_bounds", [])
	var fb: Array = [0, 0, 0, gsz.x, gsz.y, gsz.z]
	if frame_idx >= 0 and frame_idx < fbounds.size():
		fb = fbounds[frame_idx]
	var c_loc: Vector3 = compute_part_frame_c_loc(p, can_dz, frame_idx, false, is_elastic)
	var cy: float = cos(rel_yaw_rad)
	var sy: float = sin(rel_yaw_rad)
	var xs: Array[float] = [float(int(fb[0])) - piv.x - c_loc.x, float(int(fb[3])) - piv.x - c_loc.x]
	var ys: Array[float] = [float(int(fb[1])) - piv.y - c_loc.y, float(int(fb[4])) - piv.y - c_loc.y]
	var zs: Array[float] = [(float(int(fb[2])) - piv.z) * can_dz - c_loc.z, (float(int(fb[5])) - piv.z) * can_dz - c_loc.z]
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
	var half_x: float = ceil(maxf(absf(min_x), absf(max_x))) + 2.0
	var half_y: float = ceil(maxf(absf(min_y), absf(max_y))) + 2.0
	var cw: int = maxi(4, int(half_x * 2.0))
	var ch: int = maxi(4, int(half_y * 2.0))
	return {
		"cell_w": cw,
		"cell_h": ch,
		"center_x": half_x,
		"center_y": half_y,
		"c_loc": c_loc,
	}


static func compute_sun_shadow_bounds(p: Dictionary, can_dz: float, sun_rel_yaw_rad: float, sun_elev_rad: float, frame_idx: int = 0) -> Dictionary:
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var fbounds: Array = p.get("frame_bounds", [])
	var fb: Array = [0, 0, 0, gsz.x, gsz.y, gsz.z]
	if frame_idx >= 0 and frame_idx < fbounds.size():
		fb = fbounds[frame_idx]
	var el: float = clampf(sun_elev_rad, deg_to_rad(28.0), deg_to_rad(85.0))
	var cot_el: float = cos(el) / sin(el)
	var cy: float = cos(sun_rel_yaw_rad)
	var sy: float = sin(sun_rel_yaw_rad)
	var xs: Array[float] = [float(int(fb[0])) - piv.x, float(int(fb[3])) - piv.x]
	var ys: Array[float] = [float(int(fb[1])) - piv.y, float(int(fb[4])) - piv.y]
	var zs: Array[float] = [(float(int(fb[2])) - piv.z) * can_dz, (float(int(fb[5])) - piv.z) * can_dz]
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
	mat.set_shader_parameter("env_surf_enabled", _env_surf_enabled)
	mat.set_shader_parameter("env_window_params", _env_window_params)
	if _env_surf_tex != null:
		mat.set_shader_parameter("env_surf_tex", _env_surf_tex)
	if _entity_fx_tex != null:
		mat.set_shader_parameter("has_entity_fx_tex", true)
		mat.set_shader_parameter("entity_fx_tex", _entity_fx_tex)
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
		mat_id.set_shader_parameter("env_surf_enabled", _env_surf_enabled)
		mat_id.set_shader_parameter("env_window_params", _env_window_params)
		if _env_surf_tex != null:
			mat_id.set_shader_parameter("env_surf_tex", _env_surf_tex)
		if _entity_fx_tex != null:
			mat_id.set_shader_parameter("has_entity_fx_tex", true)
			mat_id.set_shader_parameter("entity_fx_tex", _entity_fx_tex)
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


## Copy-on-First-Carve registration: clones `base_asset_id` into isolated mutable `inst_id` sharing
## `skin_tex0`/`skin_tex1`/`sockets`/`material_lut` zero-copy with its own `RGBA8` (`grid_mode = 1`) Texture3D!
func register_destructible_clone(
	base_asset_id: String,
	inst_id: String,
	part_idx: int,
	destr_tex_state: Dictionary,
	fallback_tex3d: Texture3D = null
) -> Dictionary:
	if not _assets.has(base_asset_id):
		return {}
	var src: Dictionary = _assets[base_asset_id]
	var cloned: Dictionary = src.duplicate(false)
	var src_parts: Array = src.get("parts", [])
	var new_parts: Array[Dictionary] = []
	for pi in range(src_parts.size()):
		var pd: Dictionary = (src_parts[pi] as Dictionary).duplicate(false)
		if pi == part_idx:
			pd["grid_mode"] = 1
			if not destr_tex_state.is_empty() and destr_tex_state.has("wrapper"):
				pd["grid_tex3d"] = destr_tex_state["wrapper"]
				pd["destr_tex_state"] = destr_tex_state
			elif fallback_tex3d != null:
				pd["grid_tex3d"] = fallback_tex3d
		new_parts.append(pd)
	cloned["parts"] = new_parts
	cloned["_is_destructible_clone"] = true
	_assets[inst_id] = cloned
	_ensure_obb_batches(inst_id, cloned)
	return cloned


func unregister_destructible_clone(inst_id: String) -> void:
	if not _assets.has(inst_id):
		return
	impostor_lru.invalidate_prefix("imp|%s|" % inst_id)
	shadow_lru.invalidate_prefix("shd|%s|" % inst_id)
	var prefix_b := "%s|" % inst_id
	var drop_b: Array[String] = []
	for bk in _obb_batches.keys():
		if str(bk).begins_with(prefix_b):
			drop_b.append(str(bk))
	for bk in drop_b:
		var rec: Dictionary = _obb_batches[bk]
		for nk in ["mmi", "mmi_id", "mmi_refl"]:
			if rec.get(nk, null) != null and is_instance_valid(rec[nk]):
				(rec[nk] as Node).queue_free()
		_obb_batches.erase(bk)
	_assets.erase(inst_id)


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
	var only_pid: String = str(ent.get("only_part_id", ""))
	if not only_pid.is_empty() and not pset.has(only_pid):
		_warn_once("only_part|%s|%s" % [aid, only_pid], "Unknown only_part_id '%s' for asset '%s' (renders invisible!). Valid part_ids: %s" % [only_pid, aid, valid_str])
	var hidden_arr: Array = ent.get("hidden_parts", [])
	for hp in hidden_arr:
		var hps: String = str(hp)
		if not hps.is_empty() and not pset.has(hps):
			_warn_once("hidden_part|%s|%s" % [aid, hps], "Unknown part_id '%s' in hidden_parts for asset '%s'. Valid part_ids: %s" % [hps, aid, valid_str])
	if ent.has("clip"):
		var cname: String = str(ent.get("clip", ""))
		if not cname.is_empty():
			var cbi: Dictionary = decoded.get("clips_by_id", {})
			if not cbi.has(cname):
				var valid_clips: Array = cbi.keys()
				var fb_label: String = ("'" + str(valid_clips[0]) + "'") if not valid_clips.is_empty() else "frame 0"
				_warn_once("clip|%s|%s" % [aid, cname], "Unknown clip '%s' for asset '%s' (falling back to %s). Valid clips: %s" % [cname, aid, fb_label, str(valid_clips)])


## Lazy collision-free 10-bit fp16-safe Slot Pool (1..1023) + 1-bit Select (bit 10 = 1024).
## O(1) bump + recycle stack (0 prefill loop); ONLY called AFTER a part passes Frustum Culling!
func _acquire_entity_id_code11(ent_id_str: String, selected: bool, overflow_box: Array) -> int:
	var now_t: float = float(handback.get_sim_time())
	var slot: int
	if _eid_slot_by_ent.has(ent_id_str):
		slot = int(_eid_slot_by_ent[ent_id_str])
		_eid_last_seen_t[ent_id_str] = now_t
	elif not _eid_recycled_slots.is_empty():
		slot = int(_eid_recycled_slots.pop_back())
		_eid_slot_by_ent[ent_id_str] = slot
		_eid_ent_by_slot[slot] = ent_id_str
		_eid_last_seen_t[ent_id_str] = now_t
	elif _eid_next_slot <= ENTITY_ID_MAX_SLOTS:
		slot = _eid_next_slot
		_eid_next_slot += 1
		_eid_slot_by_ent[ent_id_str] = slot
		_eid_ent_by_slot[slot] = ent_id_str
		_eid_last_seen_t[ent_id_str] = now_t
	else:
		# Graceful fallback when >1,023 distinct units are simultaneously visible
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
		if str(_eid_ent_by_slot.get(freed_slot, "")) == str(k):
			_eid_ent_by_slot.erase(freed_slot)
		_eid_last_seen_t.erase(k)
		_fx_slot_last_frame.erase(freed_slot)
		_eid_recycled_slots.append(freed_slot)
	return to_erase.size()


func get_entity_id_from_slot(slot10: int) -> String:
	return str(_eid_ent_by_slot.get(slot10, ""))


func get_allocated_eid_count() -> int:
	return _eid_slot_by_ent.size()


func get_entity_id_code11(ent_id_str: String, selected: bool = false) -> int:
	if not _eid_slot_by_ent.has(ent_id_str):
		return 0
	return int(_eid_slot_by_ent[ent_id_str]) | (ENTITY_ID_SELECT_BIT if selected else 0)


## Backward-compatible R-channel byte accessor (identical to G8-VK for slots 1..127!).
func get_entity_id_byte(ent_id_str: String, selected: bool = false) -> int:
	if not _eid_slot_by_ent.has(ent_id_str):
		return 0
	var slot10: int = int(_eid_slot_by_ent[ent_id_str])
	return (slot10 & 127) | (128 if selected else 0)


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
			"frame_count": int(p.get("frame_count", 1)),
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
	var clip_ids: Array[String] = []
	for c in decoded.get("clips", []):
		clip_ids.append(str(c["id"]))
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
		"clip_ids": clip_ids,
		"clips": decoded.get("clips", []),
	}


## Live Hot-Reload for `--watch` 2D-to-3D authoring: bypasses VsvoxLoader cache, invalidates LRU pages,
## clears matching Handback states, and updates ALL THREE OBB materials (`mat`, `mat_id`, `mat_refl`),
## `box.size`, `frame_c_loc`, and `_cached_bounds` with zero stale textures or OOB crashes!
func reload_vsvox_asset(asset_id: String, path: String) -> Dictionary:
	var decoded: Dictionary = _VsvoxLoader.load_vsvox(path, true, false)
	if decoded.is_empty():
		return {}
	_VsvoxLoader.update_cache(path, decoded)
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

	impostor_lru.invalidate_prefix("imp|%s|" % asset_id)
	shadow_lru.invalidate_prefix("shd|%s|" % asset_id)
	var el_pref := "%s|" % asset_id
	for ek in _prewarmed_elastic_keys.keys():
		if str(ek).begins_with(el_pref):
			_prewarmed_elastic_keys.erase(ek)
	# Clear pending miss trackers & handback states for reloaded parts
	var to_drop_miss: Array = []
	var imp_pref := "imp|%s|" % asset_id
	for mk in _imp_miss_first_frame.keys():
		if str(mk).begins_with(imp_pref):
			to_drop_miss.append(mk)
	for mk in to_drop_miss:
		_imp_miss_first_frame.erase(mk)
	for pid in pid_list:
		handback.erase_prefix("|" + pid)

	var parts: Array = decoded.get("parts", [])
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var mat_lut: Array = decoded.get("material_lut", [])

	# Remove extra OBB batches if reloaded asset has fewer parts
	var prefix_b := "%s|" % asset_id
	var stale_keys: Array[String] = []
	for bk in _obb_batches.keys():
		if str(bk).begins_with(prefix_b):
			var p_str: String = str(bk).substr(prefix_b.length())
			if int(p_str) >= parts.size():
				stale_keys.append(str(bk))
	for sk in stale_keys:
		var old_rec: Dictionary = _obb_batches[sk]
		for nk in ["mmi", "mmi_id", "mmi_refl"]:
			if old_rec.get(nk, null) != null and is_instance_valid(old_rec[nk]):
				(old_rec[nk] as Node).queue_free()
		_obb_batches.erase(sk)

	# Refresh all existing OBB batches across ALL THREE materials (`mat`, `mat_id`, `mat_refl`)
	for pi in range(parts.size()):
		var bkey := "%s|%d" % [asset_id, pi]
		if not _obb_batches.has(bkey):
			continue
		var rec: Dictionary = _obb_batches[bkey]
		var p: Dictionary = parts[pi]
		var gsz: Vector3i = p["grid_size"]
		var piv: Vector3 = p["pivot_xyz"]
		var is_z_rotor: bool = is_part_z_rotor(p) or bool(rec.get("is_rotor_sweep", false))
		var r_sweep: float = compute_part_rotor_sweep_radius(p) if is_z_rotor else 0.0
		var box_offset_gd: Vector3
		var box: BoxMesh = rec["box"]
		if is_z_rotor:
			box_offset_gd = Vector3(0.0, (float(gsz.z) * 0.5 - piv.z) * can_dz, 0.0)
			box.size = Vector3(2.0 * r_sweep, maxf(float(gsz.z) * can_dz, 4.0), 2.0 * r_sweep)
		else:
			box_offset_gd = Vector3(
				float(gsz.x) * 0.5 - piv.x,
				(float(gsz.z) * 0.5 - piv.z) * can_dz,
				float(gsz.y) * 0.5 - piv.y
			)
			box.size = Vector3(float(gsz.x), float(gsz.z) * can_dz, float(gsz.y))
		var fc_arr: Array[Vector3] = build_part_frame_c_loc_array(p, can_dz, is_z_rotor)
		var intr_v := Vector3(p["interior_rgb"].r, p["interior_rgb"].g, p["interior_rgb"].b)

		for mkey in ["mat", "mat_refl"]:
			var sm: ShaderMaterial = rec.get(mkey, null)
			if sm == null:
				continue
			sm.set_shader_parameter("grid_tex3d", p["grid_tex3d"])
			sm.set_shader_parameter("skin_tex0", p["skin_tex0"])
			sm.set_shader_parameter("skin_tex1", p["skin_tex1"])
			sm.set_shader_parameter("grid_mode", int(p["grid_mode"]))
			sm.set_shader_parameter("grid_dims", gsz)
			sm.set_shader_parameter("pivot_grid", piv)
			sm.set_shader_parameter("box_center_offset_gd", box_offset_gd)
			sm.set_shader_parameter("canonical_dz", can_dz)
			sm.set_shader_parameter("interior_rgb", intr_v)
			sm.set_shader_parameter("u_rotor_sweep_radius", r_sweep)
			sm.set_shader_parameter("frame_c_loc", fc_arr)
			if mat_lut.size() == 16:
				sm.set_shader_parameter("material_lut", mat_lut)
		var sm_id: ShaderMaterial = rec.get("mat_id", null)
		if sm_id != null:
			sm_id.set_shader_parameter("grid_tex3d", p["grid_tex3d"])
			sm_id.set_shader_parameter("grid_mode", int(p["grid_mode"]))
			sm_id.set_shader_parameter("grid_dims", gsz)
			sm_id.set_shader_parameter("pivot_grid", piv)
			sm_id.set_shader_parameter("box_center_offset_gd", box_offset_gd)
			sm_id.set_shader_parameter("canonical_dz", can_dz)

		rec["part"] = p
		rec["can_dz"] = can_dz
		rec["mat_lut"] = mat_lut
		rec["is_rotor_sweep"] = is_z_rotor
		rec["r_sweep"] = r_sweep

	_ensure_obb_batches(asset_id, decoded)
	return decoded


## Optional pre-warmer for animated clips (bakes requested facings ahead of barracks spawn / cutscenes).
## Accepts `facings` as EITHER an `int` count (evenly strided across `n_fac`) OR an `Array` of facing indices!
func prewarm_clip(asset_id: String, clip_name: String, elev_deg: float = -1.0, facings: Variant = []) -> int:
	if not _assets.has(asset_id):
		_warn_once("prewarm_asset|" + asset_id, "Unknown asset_id '%s' in prewarm_clip(). Registered assets: %s" % [asset_id, str(_assets.keys())])
		return 0
	var decoded: Dictionary = _assets[asset_id]
	var cbi: Dictionary = decoded.get("clips_by_id", {})
	if not cbi.has(clip_name):
		_warn_once("prewarm_clip|%s|%s" % [asset_id, clip_name], "Unknown clip '%s' in prewarm_clip('%s', ...). Valid clips: %s" % [clip_name, asset_id, str(cbi.keys())])
		return 0
	var clip: Dictionary = cbi[clip_name]
	var c_start: int = int(clip["start"])
	var c_cnt: int = maxi(1, int(clip["count"]))
	var use_elev_deg: float = elev_deg if elev_deg > 0.0 else camera_elevation_deg
	var elev_rad: float = deg_to_rad(use_elev_deg)
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var old_cap: int = impostor_lru.max_bake_cells_per_frame
	var old_ms: float = impostor_lru.max_bake_ms_per_frame
	impostor_lru.max_bake_cells_per_frame = 2048
	impostor_lru.max_bake_ms_per_frame = 1000.0
	impostor_lru.begin_frame()
	var baked: int = 0
	for p in decoded.get("parts", []):
		var p_fc: int = maxi(1, int(p.get("frame_count", 1)))
		if p_fc <= 1:
			continue
		var gsz: Vector3i = p["grid_size"]
		var n_fac: int = _VoxelAtlasLRU.resolve_facing_count(Vector2(float(gsz.x), float(gsz.y)).length() * 0.5, false, false, true)
		var f_indices: Array = []
		if facings is int:
			var req_cnt: int = clampi(int(facings), 1, n_fac)
			var seen_fi: Dictionary = {}
			for k in range(req_cnt):
				var idx_k: int = int(round(float(k) * float(n_fac) / float(req_cnt))) % n_fac
				if not seen_fi.has(idx_k):
					seen_fi[idx_k] = true
					f_indices.append(idx_k)
		elif facings is Array and not (facings as Array).is_empty():
			f_indices = facings
		else:
			f_indices = range(n_fac)
		var use_rs: bool = is_part_z_rotor(p)
		for lf in range(c_cnt):
			var f_idx: int = posmod(c_start + lf, p_fc)
			for fi_v in f_indices:
				var f_yaw_idx: int = posmod(int(fi_v), n_fac)
				var snapped_rad: float = float(f_yaw_idx) * (TAU / float(n_fac))
				var imp_key: String = _VoxelAtlasLRU.make_impostor_key(asset_id, str(p["id"]), f_yaw_idx, use_elev_deg, f_idx)
				if impostor_lru.peek(imp_key) != null:
					continue
				var ib: Dictionary = compute_impostor_bounds(p, can_dz, snapped_rad, elev_rad, use_rs, f_idx)
				var acq: Dictionary = impostor_lru.acquire(imp_key, float(ib["cell_w"]), float(ib["cell_h"]))
				if str(acq["status"]) == "bake_now":
					var slot: Dictionary = acq["slot"]
					var c_loc: Vector3 = ib["c_loc"]
					slot["center_offset_x"] = float(ib["center_x"])
					slot["center_offset_y"] = float(ib["center_y"])
					slot["z_min_phys"] = Z_LOCAL_BIAS
					slot["c_loc"] = c_loc
					impostor_lru.record_bake_duration(0.05)
					baked += 1
					if rd_baker != null and rd_baker.is_rd_available() and p["grid_tex3d"] != null:
						var piv_bake: Vector3 = (p["pivot_xyz"] as Vector3) + Vector3(c_loc.x, c_loc.y, c_loc.z / maxf(1e-4, can_dz))
						var page_h: Dictionary = impostor_lru.pages[int(slot["page_id"])]["gpu_handle"]
						rd_baker.queue_impostor_bake({
							"page": page_h,
							"grid_tex3d_rid": (p["grid_tex3d"] as Texture3D).get_rid(),
							"skin0_rid": (p["skin_tex0"] as Texture2D).get_rid(),
							"skin1_rid": (p["skin_tex1"] as Texture2D).get_rid(),
							"grid_size": gsz, "grid_mode": int(p["grid_mode"]),
							"frame_z_offset": f_idx * gsz.z,
							"pivot_xyz": piv_bake, "canonical_dz": can_dz,
							"slot_x": int(slot["x"]), "slot_y": int(slot["y"]),
							"cell_w": int(slot["cell_w"]), "cell_h": int(slot["cell_h"]),
							"center_x": float(ib["center_x"]), "center_y": float(ib["center_y"]),
							"z_min_local": float(slot["z_min_phys"]),
							"elev_rad": elev_rad, "rel_yaw_rad": snapped_rad,
							"interior_rgb": p.get("interior_rgb", Color(0.28, 0.30, 0.33, 1.0)),
						})
	if rd_baker != null and rd_baker.is_rd_available() and baked > 0:
		rd_baker.flush_render_thread()
	impostor_lru.max_bake_cells_per_frame = old_cap
	impostor_lru.max_bake_ms_per_frame = old_ms
	return baked


## Prewarm all 16 facings for an IHES elastic prop (`n_facings = 16`, `c_loc = (0, 0, floor(0.5*H))`)
## so camera rotation never triggers OBB fallback or turn bake misses.
func prewarm_elastic_prop(asset_id: String, elev_deg: float = -1.0, frame_idx: int = 0, flush_immediately: bool = true) -> int:
	if not _assets.has(asset_id):
		return 0
	var decoded: Dictionary = _assets[asset_id]
	var parts: Array = decoded.get("parts", [])
	if parts.size() != 1:
		return 0
	var p: Dictionary = parts[0]
	var gsz: Vector3i = p["grid_size"]
	var p_fc: int = maxi(1, int(p.get("frame_count", 1)))
	var f_idx: int = posmod(frame_idx, p_fc)
	var use_elev_deg: float = elev_deg if elev_deg > 0.0 else camera_elevation_deg
	var elev_rad: float = deg_to_rad(use_elev_deg)
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var old_cap: int = impostor_lru.max_bake_cells_per_frame
	var old_ms: float = impostor_lru.max_bake_ms_per_frame
	var old_baked_cells: int = int(impostor_lru._frame_baked_cells)
	var old_bake_ms: float = float(impostor_lru._frame_bake_ms)
	impostor_lru.max_bake_cells_per_frame = 2048
	impostor_lru.max_bake_ms_per_frame = 1000.0
	var baked: int = 0
	for fi in range(16):
		var snapped_rad: float = float(fi) * (TAU / 16.0)
		var imp_key: String = _VoxelAtlasLRU.make_impostor_key(asset_id, str(p["id"]), fi, use_elev_deg, f_idx) + "|el"
		if impostor_lru.peek(imp_key) != null:
			continue
		var ib: Dictionary = compute_impostor_bounds(p, can_dz, snapped_rad, elev_rad, false, f_idx, true)
		var acq: Dictionary = impostor_lru.acquire(imp_key, float(ib["cell_w"]), float(ib["cell_h"]))
		if str(acq["status"]) == "bake_now":
			var slot: Dictionary = acq["slot"]
			var c_loc: Vector3 = ib["c_loc"]
			slot["center_offset_x"] = float(ib["center_x"])
			slot["center_offset_y"] = float(ib["center_y"])
			slot["z_min_phys"] = Z_LOCAL_BIAS
			slot["c_loc"] = c_loc
			impostor_lru.record_bake_duration(0.05)
			baked += 1
			if rd_baker != null and rd_baker.is_rd_available() and p["grid_tex3d"] != null:
				var piv_bake: Vector3 = (p["pivot_xyz"] as Vector3) + Vector3(c_loc.x, c_loc.y, c_loc.z / maxf(1e-4, can_dz))
				var page_h: Dictionary = impostor_lru.pages[int(slot["page_id"])]["gpu_handle"]
				rd_baker.queue_impostor_bake({
					"page": page_h,
					"grid_tex3d_rid": (p["grid_tex3d"] as Texture3D).get_rid(),
					"skin0_rid": (p["skin_tex0"] as Texture2D).get_rid(),
					"skin1_rid": (p["skin_tex1"] as Texture2D).get_rid(),
					"grid_size": gsz, "grid_mode": int(p["grid_mode"]),
					"frame_z_offset": f_idx * gsz.z,
					"pivot_xyz": piv_bake, "canonical_dz": can_dz,
					"slot_x": int(slot["x"]), "slot_y": int(slot["y"]),
					"cell_w": int(slot["cell_w"]), "cell_h": int(slot["cell_h"]),
					"center_x": float(ib["center_x"]), "center_y": float(ib["center_y"]),
					"z_min_local": float(slot["z_min_phys"]),
					"elev_rad": elev_rad, "rel_yaw_rad": snapped_rad,
					"interior_rgb": p.get("interior_rgb", Color(0.28, 0.30, 0.33, 1.0)),
				})
	if flush_immediately and rd_baker != null and rd_baker.is_rd_available() and baked > 0:
		rd_baker.flush_render_thread()
	impostor_lru.max_bake_cells_per_frame = old_cap
	impostor_lru.max_bake_ms_per_frame = old_ms
	impostor_lru._frame_baked_cells = old_baked_cells
	impostor_lru._frame_bake_ms = old_bake_ms
	return baked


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
	var sd_map: Dictionary = decoded.get("socket_delta_map", {})
	var sockets_arr: Array = decoded.get("sockets", [])
	var out: Array[Dictionary] = []
	for si in range(sockets_arr.size()):
		var s: Dictionary = sockets_arr[si]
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
		var p_frame: int = int(pnode.get("frame_idx", 0))
		var loff_xy: Vector2 = s.get("local_offset_px", Vector2.ZERO)
		var lz_px: float = float(s.get("local_z_px", 0.0))
		var syaw_deg: float = float(s.get("yaw_deg", 0.0))
		if not sd_map.is_empty():
			var sdk: int = (si << 16) | p_frame
			if sd_map.has(sdk):
				var sd: Dictionary = sd_map[sdk]
				loff_xy += sd["delta_offset_px"] as Vector2
				lz_px += float(sd["delta_z_px"])
				syaw_deg += float(sd["delta_yaw_deg"])
		var loff := Vector3(loff_xy.x, loff_xy.y, lz_px) * sc
		var w_pos: Vector3 = p_pos + (p_q * loff)
		var q_s_loc := Quaternion(Vector3(0.0, 0.0, 1.0), deg_to_rad(syaw_deg))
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
		var parts: Array = decoded.get("parts", [])
		var has_anim_part: bool = false
		for p in parts:
			if int(p.get("frame_count", 1)) > 1:
				has_anim_part = true
				break
		if not has_anim_part:
			var bounds: Dictionary = decoded.get("_cached_bounds", _compute_asset_bounds(decoded))
			rad = float(bounds["bounding_radius"]) * sc
			center_z = float(bounds["visual_center_z"]) * sc
			min_z_bot = float(bounds["min_z_bot"]) * sc
			max_z_top = float(bounds["max_z_top"]) * sc
		else:
			# Frame-aware tight pick bounds using active `frame_bounds[f]` (shrinks hitbox cleanly for prone soldiers!)
			var can_dz: float = float(decoded.get("canonical_dz", 1.0))
			var finfo: Dictionary = resolve_entity_frame_info(decoded, entity)
			var ent_f: int = int(finfo["frame_idx"])
			var part_poses: Dictionary = entity.get("part_poses", {})
			var n_p: int = parts.size()
			var max_rad: float = 4.0
			var f_min_z: float = INF
			var f_max_z: float = -INF
			for pi in range(n_p):
				var p: Dictionary = parts[pi]
				var gsz: Vector3i = p["grid_size"]
				var piv: Vector3 = p["pivot_xyz"]
				var p_fc: int = maxi(1, int(p.get("frame_count", 1)))
				var pose: Dictionary = part_poses.get(str(p["id"]), {})
				var pf: int = posmod(int(pose.get("frame_idx", ent_f)), p_fc) if p_fc > 1 else 0
				var fbs: Array = p.get("frame_bounds", [])
				var fb: Array = fbs[pf] if (pf >= 0 and pf < fbs.size()) else [0, 0, 0, gsz.x, gsz.y, gsz.z]
				var acc := Vector3.ZERO
				var cur: int = pi
				var guard: int = 0
				while cur >= 0 and cur < n_p and guard <= n_p:
					acc += parts[cur]["attach_xyz"] as Vector3
					var nxt: int = int(parts[cur].get("parent_idx", -1))
					if nxt == cur:
						break
					cur = nxt
					guard += 1
				var bx0: float = float(int(fb[0])) - piv.x
				var bx1: float = float(int(fb[3])) - piv.x
				var by0: float = float(int(fb[1])) - piv.y
				var by1: float = float(int(fb[4])) - piv.y
				var bz0: float = (float(int(fb[2])) - piv.z) * can_dz
				var bz1: float = (float(int(fb[5])) - piv.z) * can_dz
				var xy_r: float = Vector2(acc.x + 0.5 * (bx0 + bx1), acc.y + 0.5 * (by0 + by1)).length() + 0.5 * Vector2(bx1 - bx0, by1 - by0).length()
				f_min_z = minf(f_min_z, acc.z + bz0)
				f_max_z = maxf(f_max_z, acc.z + bz1)
				max_rad = maxf(max_rad, xy_r)
			if f_min_z > f_max_z:
				f_min_z = 0.0; f_max_z = 16.0
			max_rad = maxf(max_rad, maxf(1.0, f_max_z - f_min_z) * 0.55)
			rad = max_rad * sc
			center_z = 0.5 * (f_min_z + f_max_z) * sc
			min_z_bot = f_min_z * sc
			max_z_top = f_max_z * sc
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
		var is_z_rotor: bool = is_part_z_rotor(p)
		var r_sweep: float = compute_part_rotor_sweep_radius(p) if is_z_rotor else 0.0
		var box_offset_gd: Vector3
		var box := BoxMesh.new()
		if is_z_rotor:
			# Pivot-centered D_sweep BoxMesh so tilted 6-DOF rotor blur discs never clip to a blade strip!
			box_offset_gd = Vector3(0.0, (float(gsz.z) * 0.5 - piv.z) * can_dz, 0.0)
			box.size = Vector3(2.0 * r_sweep, maxf(float(gsz.z) * can_dz, 4.0), 2.0 * r_sweep)
		else:
			box_offset_gd = Vector3(
				float(gsz.x) * 0.5 - piv.x,
				(float(gsz.z) * 0.5 - piv.z) * can_dz,
				float(gsz.y) * 0.5 - piv.y
			)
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
		mat.set_shader_parameter("u_rotor_sweep_radius", r_sweep)
		mat.set_shader_parameter("frame_c_loc", build_part_frame_c_loc_array(p, can_dz, is_z_rotor))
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

		_obb_batches[key] = {
			"mmi": mmi, "mmi_id": mmi_id, "mm": mm, "mat": mat, "mat_id": mat_id,
			"box": box, "is_rotor_sweep": is_z_rotor, "r_sweep": r_sweep,
			"mmi_refl": null, "mm_refl": null, "mat_refl": null,
			"part": p, "can_dz": can_dz, "mat_lut": mat_lut,
		}


## Lazy upgrade if `rotor_blur` is passed dynamically on a part not statically tagged `motion.mode == "spin"`.
func _upgrade_obb_batch_to_rotor_sweep(key: String) -> void:
	if not _obb_batches.has(key):
		return
	var rec: Dictionary = _obb_batches[key]
	if bool(rec.get("is_rotor_sweep", false)):
		return
	var p: Dictionary = rec["part"]
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var can_dz: float = float(rec["can_dz"])
	var r_sweep: float = compute_part_rotor_sweep_radius(p)
	var box_offset_gd := Vector3(0.0, (float(gsz.z) * 0.5 - piv.z) * can_dz, 0.0)
	var box: BoxMesh = rec["box"]
	box.size = Vector3(2.0 * r_sweep, maxf(float(gsz.z) * can_dz, 4.0), 2.0 * r_sweep)
	(rec["mat"] as ShaderMaterial).set_shader_parameter("box_center_offset_gd", box_offset_gd)
	(rec["mat"] as ShaderMaterial).set_shader_parameter("u_rotor_sweep_radius", r_sweep)
	(rec["mat"] as ShaderMaterial).set_shader_parameter("frame_c_loc", build_part_frame_c_loc_array(p, can_dz, true))
	if rec["mat_id"] != null:
		(rec["mat_id"] as ShaderMaterial).set_shader_parameter("box_center_offset_gd", box_offset_gd)
	if rec["mat_refl"] != null:
		(rec["mat_refl"] as ShaderMaterial).set_shader_parameter("box_center_offset_gd", box_offset_gd)
		(rec["mat_refl"] as ShaderMaterial).set_shader_parameter("u_rotor_sweep_radius", r_sweep)
		(rec["mat_refl"] as ShaderMaterial).set_shader_parameter("frame_c_loc", build_part_frame_c_loc_array(p, can_dz, true))
	rec["is_rotor_sweep"] = true
	rec["r_sweep"] = r_sweep


func _ensure_refl_obb_batch(key: String) -> Dictionary:
	var rec: Dictionary = _obb_batches[key]
	if rec["mmi_refl"] != null:
		return rec
	var p: Dictionary = rec["part"]
	var gsz: Vector3i = p["grid_size"]
	var piv: Vector3 = p["pivot_xyz"]
	var can_dz: float = float(rec["can_dz"])
	var mat_lut: Array = rec["mat_lut"]
	var mat_refl := ShaderMaterial.new()
	if _raymarch_shader != null:
		mat_refl.shader = _raymarch_shader
	mat_refl.set_shader_parameter("grid_tex3d", p["grid_tex3d"])
	mat_refl.set_shader_parameter("skin_tex0", p["skin_tex0"])
	mat_refl.set_shader_parameter("skin_tex1", p["skin_tex1"])
	mat_refl.set_shader_parameter("grid_mode", int(p["grid_mode"]))
	mat_refl.set_shader_parameter("grid_dims", gsz)
	mat_refl.set_shader_parameter("pivot_grid", piv)
	mat_refl.set_shader_parameter("box_center_offset_gd", (rec["mat"] as ShaderMaterial).get_shader_parameter("box_center_offset_gd"))
	mat_refl.set_shader_parameter("canonical_dz", can_dz)
	mat_refl.set_shader_parameter("interior_rgb", Vector3(p["interior_rgb"].r, p["interior_rgb"].g, p["interior_rgb"].b))
	mat_refl.set_shader_parameter("u_reversed_z", _is_reversed_z)
	mat_refl.set_shader_parameter("u_reflection_pass", true)
	mat_refl.set_shader_parameter("u_rotor_sweep_radius", float(rec["r_sweep"]))
	mat_refl.set_shader_parameter("frame_c_loc", build_part_frame_c_loc_array(p, can_dz, bool(rec.get("is_rotor_sweep", false))))
	if mat_lut.size() == 16:
		mat_refl.set_shader_parameter("material_lut", mat_lut)

	var mm_refl := MultiMesh.new()
	mm_refl.transform_format = MultiMesh.TRANSFORM_3D
	mm_refl.use_colors = true
	mm_refl.use_custom_data = true
	mm_refl.mesh = rec["box"]
	mm_refl.custom_aabb = AABB(Vector3(-4096.0, -512.0, -4096.0), Vector3(8192.0, 1024.0, 8192.0))
	mm_refl.instance_count = 0

	var mmi_refl := MultiMeshInstance3D.new()
	mmi_refl.name = "OBBRefl_%s" % key.replace("|", "_")
	mmi_refl.layers = WATER_REFLECTION_LAYER_MASK
	mmi_refl.ignore_occlusion_culling = true
	mmi_refl.visible = false
	mmi_refl.multimesh = mm_refl
	mmi_refl.material_override = mat_refl
	add_child(mmi_refl)
	rec["mmi_refl"] = mmi_refl
	rec["mm_refl"] = mm_refl
	rec["mat_refl"] = mat_refl
	return rec


## Phase 5C (8/9 Water Reflections): Populate Layer-3 (`WATER_REFLECTION_LAYER_MASK = 4`) mirror OBBs
## for visible `has_true_underside == 1` parts above `water_level_z` using Water-Proximity Culling!
## Returns real active reflection Draw Call count.
func update_water_reflections(
	entities: Array,
	refl_cam: Dictionary,
	lighting: Dictionary,
	water_level_z: float,
	water_bbox_xy: Rect2 = Rect2(-512.0, -512.0, 1024.0, 1024.0),
	terrain_node: Node = null
) -> int:
	if icon_melt_raw >= 1.0 or water_level_z <= -900.0:
		for rec in _obb_batches.values():
			if rec["mmi_refl"] != null:
				(rec["mmi_refl"] as MultiMeshInstance3D).visible = false
		return 0

	var cam_center_vs: Vector3 = refl_cam.get("center_vs", Vector3.ZERO)
	var cam_yaw_rad: float = float(refl_cam.get("yaw_rad", 0.0))
	var elev_rad: float = float(refl_cam.get("elev_rad", deg_to_rad(camera_elevation_deg)))
	var art_w: int = int(refl_cam.get("art_w", 480))
	var art_h: int = int(refl_cam.get("art_h", 270))
	var depth_range: Vector2 = refl_cam.get("depth_range", Vector2(-2048.0, 1023.0))

	var sin_e: float = maxf(0.15, sin(elev_rad))
	var cos_e: float = cos(elev_rad)
	var cot_e: float = cos_e / sin_e
	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)
	var cam_right_vs := Vector3(cy, -sy, 0.0)
	var cam_horiz_f := Vector2(sy, cy)
	var cam_to_cam_m := Vector3(sy * cos_e, cy * cos_e, -sin_e).normalized()
	var has_flood_fn: bool = terrain_node != null and terrain_node.has_method("is_flooded")
	var sun_az_rad: float = deg_to_rad(float(lighting.get("sun_az_deg", sun_azimuth_deg)))
	var sun_el_rad: float = deg_to_rad(clampf(float(lighting.get("sun_el_deg", sun_elevation_deg)), 28.0, 85.0))
	var sun_vr_az: float = sun_az_rad + cam_yaw_rad
	var sun_dir_vr := Vector3(cos(sun_el_rad) * cos(sun_vr_az), cos(sun_el_rad) * sin(sun_vr_az), sin(sun_el_rad)).normalized()

	var refl_buckets: Dictionary = {}
	var view_hw: float = float(art_w) * 0.5
	var view_hh: float = float(art_h) * 0.5
	var model_scale_mul: float = lerpf(1.0, 0.72, icon_melt_u) if icon_melt_u > 0.001 else 1.0

	for ent in entities:
		var aid: String = str(ent.get("asset_id", "default"))
		if not _assets.has(aid):
			continue
		if not str(ent.get("blueprint_mode", "")).is_empty():
			continue
		var decoded: Dictionary = _assets[aid]
		if not bool(decoded.get("has_true_underside", false)) and not bool(ent.get("force_water_reflection", false)):
			continue
		var can_dz: float = float(decoded.get("canonical_dz", 1.0))
		var sc: float = maxf(0.05, float(ent.get("scale", 1.0))) * model_scale_mul
		var use_team: float = 1.0 if bool(ent.get("use_team", false)) else 0.0
		var team_c: Color = ent.get("team_color", Color(0.18, 0.77, 0.84, 1.0))
		var team_packed := Color(team_c.r, team_c.g, team_c.b, use_team)
		var ent_has_tread: bool = ent.has("tread_phase")
		var ent_tread_ph: float = float(ent.get("tread_phase", 0.0))
		var ent_id_r: String = str(ent.get("id", aid))
		var refl_code11: int = -1

		var hier: Array[Dictionary] = resolve_hierarchy_6dof(decoded, ent)
		for node in hier:
			var p: Dictionary = node["part"]
			var pi: int = int(node["part_idx"])
			var pose: Dictionary = node["pose"]
			var gsz: Vector3i = p["grid_size"]
			var piv: Vector3 = p["pivot_xyz"]
			var w_pos: Vector3 = node["world_pos"]
			var z_top_w: float = w_pos.z + (float(gsz.z) - piv.z) * can_dz * sc
			if z_top_w <= water_level_z + 0.15:
				continue
			# Stage-1 Water-Proximity Culling (fast water bbox + exact O(1) projected-reflection footprint check!)
			var part_r_xy: float = 0.5 * Vector2(float(gsz.x), float(gsz.y)).length() * sc
			var z_mid_above: float = maxf(0.0, 0.5 * (maxf(water_level_z, w_pos.z) + z_top_w) - water_level_z)
			var proj_w: Vector2 = Vector2(w_pos.x, w_pos.y) + cam_horiz_f * (z_mid_above * cot_e)
			if not water_bbox_xy.grow(part_r_xy + 8.0).has_point(proj_w):
				continue
			if has_flood_fn:
				var probe_r: float = maxf(10.0, part_r_xy)
				var touches_water: bool = (
					bool(terrain_node.call("is_flooded", proj_w.x, proj_w.y))
					or bool(terrain_node.call("is_flooded", proj_w.x + probe_r, proj_w.y))
					or bool(terrain_node.call("is_flooded", proj_w.x - probe_r, proj_w.y))
					or bool(terrain_node.call("is_flooded", proj_w.x, proj_w.y + probe_r))
					or bool(terrain_node.call("is_flooded", proj_w.x, proj_w.y - probe_r))
				)
				if not touches_water:
					continue
			# Screen-space cull mirrored point `(x, y, 2*water_z - z)` against main view
			var mirr_pos := Vector3(w_pos.x, w_pos.y, 2.0 * water_level_z - w_pos.z)
			var rad: float = 0.5 * Vector3(float(gsz.x), float(gsz.y), float(gsz.z) * can_dz).length() * sc
			var cull_m: Dictionary = _VoxelAtlasLRU.cull_part_two_stage(
				mirr_pos, rad, rad + 8.0, rad + 8.0,
				Vector2(cam_center_vs.x, cam_center_vs.y), cam_yaw_rad, elev_rad, view_hw, view_hh
			)
			if not bool(cull_m["visible"]):
				continue

			# Ensure even off-screen hovering entities get valid slot10 + FX inside 8/9 water reflections!
			if refl_code11 < 0:
				var ov_r: Array = [0]
				refl_code11 = _acquire_entity_id_code11(ent_id_r, bool(ent.get("selected", false)), ov_r)
				_write_entity_fx_for_slot(refl_code11 & 1023, ent, terrain_node, decoded, sc)

			var bkey := "%s|%d" % [aid, pi]
			if not refl_buckets.has(bkey):
				refl_buckets[bkey] = []
			var r_blur: float = clampf(float(pose.get("rotor_blur", 0.0)), 0.0, 1.0)
			var use_rs_r: bool = r_blur > 0.01 or is_part_z_rotor(p)
			if r_blur > 0.01:
				_upgrade_obb_batch_to_rotor_sweep(bkey)
			var f_idx_r: int = int(node.get("frame_idx", 0))
			var c_loc_r: Vector3 = compute_part_frame_c_loc(p, can_dz, f_idx_r, use_rs_r)
			var p_has_tread: bool = pose.has("tread_phase") or ent_has_tread
			var p_tread_ph: float = float(pose.get("tread_phase", ent_tread_ph))
			var mid_z_rel: float = float(pose.get("tread_mid_z", compute_part_default_tread_mid_z(p, can_dz))) - c_loc_r.z
			var ent_dmg_r: float = clampf(float(ent.get("damage_level", 0.0)), 0.0, 1.0)
			var p_dmg_r: float = clampf(float(pose.get("damage_level", ent_dmg_r)), 0.0, 1.0)
			var cw_w: float = pack_obb_micro_custom_w(1.0, p_has_tread, p_tread_ph, r_blur, mid_z_rel, p_dmg_r, f_idx_r)
			var gd_pos: Vector3 = vsvox_to_godot_pos(w_pos)
			var gd_basis := Basis(vsvox_to_godot_quat(node["world_quat"])).scaled(Vector3.ONE * sc)
			refl_buckets[bkey].append({
				"xform": Transform3D(gd_basis, gd_pos),
				"col": team_packed,
				"custom": Color(float(refl_code11), -1.0, 1.0, cw_w),
			})

	_flush_entity_fx_tex()

	var dc_refl: int = 0
	var dummy_shd := {"k_throw_world": Vector2.ZERO, "uv_xform": Vector4(0.002, 0.003, 0.5, 0.5)}
	for bkey in _obb_batches.keys():
		var arr: Array = refl_buckets.get(bkey, [])
		var cnt: int = arr.size()
		if cnt == 0:
			if _obb_batches[bkey]["mmi_refl"] != null:
				(_obb_batches[bkey]["mmi_refl"] as MultiMeshInstance3D).visible = false
			continue
		var rec: Dictionary = _ensure_refl_obb_batch(bkey)
		var buf := PackedFloat32Array()
		buf.resize(cnt * INSTANCE_STRIDE_FLOATS)
		for i in range(cnt):
			var it: Dictionary = arr[i]
			write_instance_20f(buf, i, it["xform"], it["col"], it["custom"])
		push_multimesh_buffer_20f(rec["mm_refl"], cnt, buf)
		(rec["mmi_refl"] as MultiMeshInstance3D).visible = true
		dc_refl += 1
		var mref: ShaderMaterial = rec["mat_refl"]
		_sync_shader_params(mref, cam_center_vs, cam_right_vs, cam_to_cam_m, cam_yaw_rad, elev_rad, depth_range, sun_dir_vr, lighting, dummy_shd)
		mref.set_shader_parameter("water_level_z", water_level_z)
		mref.set_shader_parameter("u_reflection_pass", true)
		mref.set_shader_parameter("u_water_clip_z", water_level_z)
	return dc_refl


## Full Hybrid Frame Update (v1.4.0 3-Pass):
## Pass 1: Frustum Culling + Hill-Locked Ground Contact AO + Missing-Key Fanout Aggregation
## Pass 2: Age-Boosted Fanout Baking (2 FIFO Anti-Starvation + 6 Top-Fanout)
## Pass 3: Handback + 10-bit fp16-safe EntityID + Bulk 20-Float MultiMesh Push
func update_frame(entities: Array, camera: Dictionary, lighting: Dictionary, dt_sec: float) -> Dictionary:
	var t0_usec: int = Time.get_ticks_usec()
	_frame_counter += 1
	_fx_time_sec += maxf(0.0, dt_sec)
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
	var terrain_node = camera.get("terrain_node", null)
	var has_terr_h: bool = terrain_node != null and is_instance_valid(terrain_node) and terrain_node.has_method("sample_height")
	if terrain_node != null and is_instance_valid(terrain_node):
		var wz_cur = terrain_node.get("water_level_z")
		_last_water_level_z = float(wz_cur) if wz_cur != null else -999.0
	else:
		_last_water_level_z = -999.0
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
	var contact_ao_count: int = 0

	var parts_visible: int = 0
	var parts_impostor: int = 0
	var parts_raymarch: int = 0
	var parts_slew: int = 0
	var culled_s1: int = 0
	var culled_s2: int = 0
	var ease_sum: float = 0.0
	var ease_cnt: int = 0
	var eid_overflow_box: Array = [0]

	# Pass 1 accumulators: visible parts & fanout-aggregated missing bake keys
	var vis_parts: Array[Dictionary] = []
	var missing_imp_map: Dictionary = {} # imp_key -> candidate dict
	var shd_emit_list: Array[Dictionary] = []
	var missing_shd_map: Dictionary = {} # shd_key -> candidate dict
	var kt: Vector2 = shadow_layout["k_throw_world"]
	var sun_exp: Vector2 = shadow_layout["sunward_expand"]
	var inv_p: float = 1.0 / float(_VoxelAtlasLRU.ATLAS_PAGE_SIZE)

	# ==================== PASS 1: COLLECT, CULL & AGGREGATE FANOUT ====================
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
		var ent_eid_code11: int = -1
		var ent_visible_any: bool = false

		var ent_has_tread: bool = ent.has("tread_phase")
		var ent_tread_ph: float = float(ent.get("tread_phase", 0.0))
		var ent_force_rm: bool = bool(ent.get("force_raymarch", false))
		var ent_dmg: float = clampf(float(ent.get("damage_level", 0.0)), 0.0, 1.0)
		var bp_mode: String = str(ent.get("blueprint_mode", "")).to_lower()
		var is_blueprint: bool = (bp_mode == "valid" or bp_mode == "invalid")
		var ent_stealth: float = clampf(float(ent.get("stealth_dither", 0.0)), 0.0, 1.0)
		var hier: Array[Dictionary] = resolve_hierarchy_6dof(decoded, ent)
		var ent_flex_q: int = 0
		var ent_H_q: int = 0
		var ent_H_phys: float = 0.0
		if (not is_blueprint) and ent.has("elastic_flex") and float(ent.get("elastic_flex", 0.0)) > 0.001:
			var valid_elastic: bool = false
			if hier.size() == 1:
				var p0: Dictionary = hier[0]["part"]
				var f0: int = int(hier[0].get("frame_idx", 0))
				var gsz0: Vector3i = p0["grid_size"]
				var piv0: Vector3 = p0["pivot_xyz"]
				var fbs0: Array = p0.get("frame_bounds", [])
				var fb0: Array = fbs0[f0] if (f0 >= 0 and f0 < fbs0.size()) else [0, 0, 0, gsz0.x, gsz0.y, gsz0.z]
				if int(fb0[2]) == 0 and absf(piv0.z) <= 1e-4:
					valid_elastic = true
					ent_flex_q = clampi(int(round(clampf(float(ent["elastic_flex"]), 0.0, 1.0) * 7.0)), 0, 7)
					ent_H_phys = float(int(fb0[5]) - int(fb0[2])) * can_dz
					ent_H_q = clampi(int(round(2.0 * ent_H_phys)), 1, 255)
			if not valid_elastic:
				_warn_once("elastic_flex|" + aid, "elastic_flex on '%s' requires single-part ground-rooted prop (hier.size()==1, fb[2]==0, piv.z==0); treating as rigid." % aid)
				ent_flex_q = 0
				ent_H_q = 0
		var is_elastic_prop: bool = ent_flex_q > 0
		for hi in range(hier.size()):
			var node: Dictionary = hier[hi]
			var p: Dictionary = node["part"]
			var pi: int = int(node["part_idx"])
			var pose: Dictionary = node["pose"]
			var gsz: Vector3i = p["grid_size"]
			var w_pos: Vector3 = node["world_pos"]
			var f_idx: int = int(node.get("frame_idx", 0))
			var sf_idx: int = int(node.get("shadow_frame_idx", f_idx))
			var p_fc: int = maxi(1, int(p.get("frame_count", 1)))
			var r_blur: float = clampf(float(pose.get("rotor_blur", 0.0)), 0.0, 1.0)
			var use_rotor_sweep: bool = r_blur > 0.01 or is_part_z_rotor(p)
			var eff_xy_ext: float = (2.0 * compute_part_rotor_sweep_radius(p)) if use_rotor_sweep else Vector2(float(gsz.x), float(gsz.y)).length()
			var rad: float = 0.5 * Vector3(eff_xy_ext, eff_xy_ext, float(gsz.z) * can_dz).length() * sc
			var cell_hw: float = 0.5 * (eff_xy_ext + 4.0) * sc
			var cell_hh: float = 0.5 * (eff_xy_ext * sin_e + float(gsz.z) * can_dz * cos_e + 6.0) * sc
			if is_elastic_prop:
				rad += 8.0 * sc
				cell_hw += 8.0 * sc
				cell_hh += 8.0 * sc

			# Shadow Pass sunward frustum culling + Sun-Relative R8 Shadow Atlas LRU (skip blueprints & deeply cloaked!)
			var casts_shd: bool = (not is_blueprint) and (ent_stealth <= 0.5) and bool(pose.get("cast_shadow", ent.get("cast_shadow", true)))
			var shd_cull: Dictionary = _VoxelAtlasLRU.cull_part_two_stage(
				w_pos, rad, cell_hw, cell_hh, Vector2(cam_center_vs.x, cam_center_vs.y),
				cam_yaw_rad, elev_rad, view_hw, view_hh, sun_exp.x, sun_exp.x, sun_exp.y, sun_exp.y
			)
			if casts_shd and bool(shd_cull["visible"]):
				var sun_rel_yaw: float = float(node["world_yaw_rad"]) - sun_az_rad
				var shd_n_fac: int = 96 if is_static else ((32 if (maxi(gsz.x, gsz.y) > 20 or p_fc <= 8) else 16) if p_fc > 1 else 48)
				var q_shd: Dictionary = _VoxelAtlasLRU.quantize_facing_rad(sun_rel_yaw, shd_n_fac)
				var shd_key: String = _VoxelAtlasLRU.make_shadow_key(aid, str(p["id"]), int(q_shd["idx"]), sun_el, sf_idx)
				if shadow_lru.peek(shd_key) == null and not suppress_new_bakes:
					if missing_shd_map.has(shd_key):
						missing_shd_map[shd_key]["fanout"] = int(missing_shd_map[shd_key]["fanout"]) + 1
					else:
						missing_shd_map[shd_key] = {
							"key": shd_key, "fanout": 1, "part": p, "can_dz": can_dz, "gsz": gsz,
							"snapped_rad": float(q_shd["snapped_rad"]), "sf_idx": sf_idx,
						}
				shd_emit_list.append({
					"shd_key": shd_key, "w_pos": w_pos, "sc": sc,
				})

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
			ent_visible_any = true
			if ent_eid_code11 < 0:
				if is_blueprint:
					ent_eid_code11 = ENTITY_ID_BLUEPRINT_VALID_SLOT if bp_mode == "valid" else ENTITY_ID_BLUEPRINT_INVALID_SLOT
				else:
					ent_eid_code11 = _acquire_entity_id_code11(ent_id_str, is_selected, eid_overflow_box)
					_write_entity_fx_for_slot(ent_eid_code11 & 1023, ent, terrain_node, decoded, sc, ent_flex_q, ent_H_q)

			var n_facings: int = 16 if is_elastic_prop else _VoxelAtlasLRU.resolve_facing_count(Vector2(float(gsz.x), float(gsz.y)).length() * 0.5 * sc, is_static, false, p_fc > 1)
			var rel_yaw: float = float(node["world_yaw_rad"]) + cam_yaw_rad
			var qf: Dictionary = _VoxelAtlasLRU.quantize_facing_rad(rel_yaw, n_facings)
			var snapped_world_yaw: float = float(qf["snapped_rad"]) - cam_yaw_rad
			var imp_key: String = _VoxelAtlasLRU.make_impostor_key(aid, str(p["id"]), int(qf["idx"]), elev_deg, f_idx)
			if is_elastic_prop:
				imp_key += "|el"
			elif use_rotor_sweep and not is_part_z_rotor(p):
				imp_key += "|rs"

			var cut_active: bool = (cut_z >= 0.0 and cut_z < float(gsz.z))
			var restack_active: bool = restack_sp < 0.999
			var part_force_rm: bool = bool(pose.get("force_raymarch", false))
			var tilt_mag: float = maxf(absf(float(node["world_pitch_rad"])), absf(float(node["world_roll_rad"])))
			var imp_eligible: bool = (not force_raymarch) and (not ent_force_rm) and (not part_force_rm) and (not (cam_turning and (not is_elastic_prop))) and (not cut_active) and (not restack_active) and (tilt_mag <= float(handback.enter_tilt_rad))

			if is_elastic_prop and imp_eligible and not suppress_new_bakes:
				var prewarm_k := "%s|%d|%d" % [aid, f_idx, int(round(elev_deg * 2.0))]
				if (not _prewarmed_elastic_keys.has(prewarm_k)) or impostor_lru.peek(imp_key) == null:
					prewarm_elastic_prop(aid, elev_deg, f_idx, false)
					_prewarmed_elastic_keys[prewarm_k] = true

			if imp_eligible and impostor_lru.peek(imp_key) == null and not suppress_new_bakes:
				if not _imp_miss_first_frame.has(imp_key):
					_imp_miss_first_frame[imp_key] = _frame_counter
				if missing_imp_map.has(imp_key):
					missing_imp_map[imp_key]["fanout"] = int(missing_imp_map[imp_key]["fanout"]) + 1
				else:
					missing_imp_map[imp_key] = {
						"key": imp_key, "fanout": 1,
						"first_frame": int(_imp_miss_first_frame[imp_key]),
						"part": p, "can_dz": can_dz, "gsz": gsz,
						"snapped_rad": float(qf["snapped_rad"]),
						"use_rotor_sweep": use_rotor_sweep, "frame_idx": f_idx,
						"is_elastic": is_elastic_prop,
					}

			vis_parts.append({
				"aid": aid, "pi": pi, "p": p, "pose": pose, "node": node,
				"can_dz": can_dz, "sc": sc, "use_team": use_team, "team_c": team_c, "team_packed": team_packed,
				"ent_id_str": ent_id_str, "eid_code11": float(ent_eid_code11),
				"cut_z": cut_z, "cut_active": cut_active, "restack_sp": restack_sp, "restack_active": restack_active,
				"ent_force_rm": ent_force_rm or part_force_rm, "imp_eligible": imp_eligible, "imp_key": imp_key,
				"qf_snapped_rad": float(qf["snapped_rad"]), "snapped_world_yaw": snapped_world_yaw,
				"frame_idx": f_idx, "r_blur": r_blur, "use_rotor_sweep": use_rotor_sweep,
				"is_elastic_prop": is_elastic_prop, "elastic_h_phys": ent_H_phys,
				"p_has_tread": pose.has("tread_phase") or ent_has_tread,
				"p_tread_ph": float(pose.get("tread_phase", ent_tread_ph)),
				"mid_z_rel": float(pose.get("tread_mid_z", compute_part_default_tread_mid_z(p, can_dz))),
				"p_dmg": clampf(float(pose.get("damage_level", ent_dmg)), 0.0, 1.0),
			})

		# v1.4.0 Hill-Locked Ground Contact AO (skip blueprints, deeply cloaked, & elevated bridge units!)
		if ent_visible_any and not is_blueprint and ent_stealth <= 0.5 and not hier.is_empty():
			var root_n: Dictionary = hier[0]
			var root_p: Dictionary = root_n["part"]
			var is_elev_ent: bool = int(ent.get("caster_layer", root_p["caster_layer_default"])) == 1
			var rp_pos: Vector3 = root_n["world_pos"]
			var above_terrain: bool = bool(ent.get("on_platform", false))
			if (not above_terrain) and (not is_elev_ent) and has_terr_h:
				var th_ao: float = float(terrain_node.call("sample_height", rp_pos.x, rp_pos.y))
				above_terrain = rp_pos.z > th_ao + 4.0
			var want_ao: bool = bool(ent.get("contact_ao", (not is_elev_ent) and (not above_terrain)))
			if want_ao and (not is_elev_ent) and (not above_terrain):
				var rf_idx: int = int(root_n.get("frame_idx", 0))
				var rgsz: Vector3i = root_p["grid_size"]
				var rfb_arr: Array = root_p.get("frame_bounds", [])
				var rfb: Array = rfb_arr[rf_idx] if (rf_idx >= 0 and rf_idx < rfb_arr.size()) else [0, 0, 0, rgsz.x, rgsz.y, rgsz.z]
				var fp_w: float = float(maxi(2, int(rfb[3]) - int(rfb[0])))
				var fp_d: float = float(maxi(2, int(rfb[4]) - int(rfb[1])))
				var rx_ao: float = clampf(0.48 * minf(fp_w, fp_d), 5.0, 42.0) * sc
				var ry_ao: float = maxf(3.2, rx_ao * sin_e)
				var ao_str: float = clampf(float(ent.get("contact_ao_strength", 0.28 if (is_static or fp_w >= 18.0) else 0.36)), 0.0, 0.48)
				var gp_ao_x: float = rp_pos.x + rp_pos.z * kt.x
				var gp_ao_y: float = rp_pos.y + rp_pos.z * kt.y
				var dx_ao: float = gp_ao_x - cam_center_vs.x
				var dy_ao: float = gp_ao_y - cam_center_vs.y
				var sx_ao: float = dx_ao * cy - dy_ao * sy
				var sy_ao: float = -(dx_ao * sy + dy_ao * cy) * sin_e
				shd_quad_floats.append_array([
					sx_ao, sy_ao, rx_ao, ry_ao,
					-1.0, 0.0, -1.0, 0.0,
					0.0, 0.0, 1.0 / sin_e, ao_str
				])
				shd_quad_count += 1
				contact_ao_count += 1

	# ==================== PASS 2: AGE-BOOSTED FANOUT BAKING (2 FIFO + 6 TOP-FANOUT) ====================
	if not missing_shd_map.is_empty() and shadow_lru.has_bake_budget():
		var shd_cands: Array = missing_shd_map.values()
		shd_cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["fanout"]) > int(b["fanout"]))
		for cand in shd_cands:
			if not shadow_lru.has_bake_budget():
				break
			var p: Dictionary = cand["part"]
			var gsz: Vector3i = cand["gsz"]
			var cdz: float = float(cand["can_dz"])
			var s_rad: float = float(cand["snapped_rad"])
			var sf_i: int = int(cand["sf_idx"])
			var sb: Dictionary = compute_sun_shadow_bounds(p, cdz, s_rad, sun_el_rad, sf_i)
			var acq_s: Dictionary = shadow_lru.acquire(str(cand["key"]), float(sb["cell_w"]), float(sb["cell_h"]))
			if str(acq_s["status"]) == "bake_now":
				var ss: Dictionary = acq_s["slot"]
				ss["shd_offset_u"] = float(sb["offset_u"])
				ss["shd_offset_v"] = float(sb["offset_v"])
				shadow_lru.record_bake_duration(0.05)
				if rd_baker != null and rd_baker.is_rd_available() and p["grid_tex3d"] != null:
					var shd_job := {
						"grid_tex3d_rid": (p["grid_tex3d"] as Texture3D).get_rid(),
						"grid_size": gsz, "grid_mode": int(p["grid_mode"]),
						"frame_z_offset": sf_i * gsz.z,
						"pivot_xyz": p["pivot_xyz"], "canonical_dz": cdz,
						"slot_x": int(ss["x"]), "slot_y": int(ss["y"]),
						"cell_w": int(ss["cell_w"]), "cell_h": int(ss["cell_h"]),
						"center_x": float(ss["cell_w"]) * 0.5 - float(sb["offset_u"]),
						"center_y": float(ss["cell_h"]) * 0.5 - float(sb["offset_v"]),
						"sun_rel_yaw_rad": s_rad,
						"sun_elev_rad": sun_el_rad,
					}
					if p.has("destr_tex_state"):
						shd_job["destr_tex_state"] = p["destr_tex_state"]
					rd_baker.queue_shadow_bake(shd_job)

	# Emit all shadow quads now that Pass 2 shadow bakes are resident!
	for se in shd_emit_list:
		var sk: String = str(se["shd_key"])
		var shd_slot = shadow_lru.peek(sk)
		if shd_slot == null:
			continue
		shadow_lru.acquire(sk, float(shd_slot["cell_w"]), float(shd_slot["cell_h"]))
		var wp: Vector3 = se["w_pos"]
		var sc_s: float = float(se["sc"])
		var gp_x: float = wp.x + wp.z * kt.x
		var gp_y: float = wp.y + wp.z * kt.y
		var ou: float = float(shd_slot["shd_offset_u"]) * sc_s
		var ov: float = float(shd_slot["shd_offset_v"]) * sc_s
		var wx: float = gp_x + cos(sun_az_rad) * ou - sin(sun_az_rad) * ov
		var wy: float = gp_y + sin(sun_az_rad) * ou + cos(sun_az_rad) * ov
		var dxg: float = wx - cam_center_vs.x
		var dyg: float = wy - cam_center_vs.y
		var sx_g: float = dxg * cy - dyg * sy
		var sy_g: float = -(dxg * sy + dyg * cy) * sin_e
		shd_quad_floats.append_array([
			sx_g, sy_g, float(shd_slot["cell_w"]) * 0.5 * sc_s, float(shd_slot["cell_h"]) * 0.5 * sc_s,
			float(shd_slot["x"]) * inv_p, float(shd_slot["y"]) * inv_p,
			float(shd_slot["cell_w"]) * inv_p, float(shd_slot["cell_h"]) * inv_p,
			wp.z, sun_az_rad + cam_yaw_rad, 1.0 / sin_e, sc_s
		])
		shd_quad_count += 1

	# Pass 2 Impostor Baking: Reserve 2 oldest FIFO slots (0 starvation for fanout==1 heroes) + remaining Top-Fanout!
	if not missing_imp_map.is_empty() and impostor_lru.has_bake_budget():
		var cands: Array = missing_imp_map.values()
		var fifo_sorted: Array = cands.duplicate()
		fifo_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var fa: int = int(a["first_frame"]); var fb: int = int(b["first_frame"])
			if fa != fb: return fa < fb
			return int(a["fanout"]) > int(b["fanout"])
		)
		var ordered_bakes: Array = []
		var picked_keys: Dictionary = {}
		var fifo_quota: int = mini(2, mini(fifo_sorted.size(), impostor_lru.max_bake_cells_per_frame))
		for fi in range(fifo_quota):
			var c_f: Dictionary = fifo_sorted[fi]
			ordered_bakes.append(c_f)
			picked_keys[str(c_f["key"])] = true
		var fan_rem: Array = []
		for c_r in cands:
			if not picked_keys.has(str(c_r["key"])):
				fan_rem.append(c_r)
		var fc_now: int = _frame_counter
		fan_rem.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var sa: int = int(a["fanout"]) + maxi(0, fc_now - int(a["first_frame"])) * 16
			var sb: int = int(b["fanout"]) + maxi(0, fc_now - int(b["first_frame"])) * 16
			return sa > sb
		)
		ordered_bakes.append_array(fan_rem)

		for cand in ordered_bakes:
			if not impostor_lru.has_bake_budget():
				break
			var ik: String = str(cand["key"])
			var p: Dictionary = cand["part"]
			var gsz: Vector3i = cand["gsz"]
			var cdz: float = float(cand["can_dz"])
			var s_rad: float = float(cand["snapped_rad"])
			var use_rs: bool = bool(cand["use_rotor_sweep"])
			var f_i: int = int(cand["frame_idx"])
			var ib: Dictionary = compute_impostor_bounds(p, cdz, s_rad, elev_rad, use_rs, f_i, bool(cand.get("is_elastic", false)))
			var acq: Dictionary = impostor_lru.acquire(ik, float(ib["cell_w"]), float(ib["cell_h"]))
			if str(acq["status"]) == "bake_now":
				var sl: Dictionary = acq["slot"]
				var c_loc: Vector3 = ib["c_loc"]
				sl["center_offset_x"] = float(ib["center_x"])
				sl["center_offset_y"] = float(ib["center_y"])
				sl["z_min_phys"] = Z_LOCAL_BIAS
				sl["c_loc"] = c_loc
				impostor_lru.record_bake_duration(0.12)
				_imp_miss_first_frame.erase(ik)
				if rd_baker != null and rd_baker.is_rd_available() and p["grid_tex3d"] != null:
					var piv_bake: Vector3 = (p["pivot_xyz"] as Vector3) + Vector3(c_loc.x, c_loc.y, c_loc.z / maxf(1e-4, cdz))
					var page_h: Dictionary = impostor_lru.pages[int(sl["page_id"])]["gpu_handle"]
					var imp_job := {
						"page": page_h,
						"grid_tex3d_rid": (p["grid_tex3d"] as Texture3D).get_rid(),
						"skin0_rid": (p["skin_tex0"] as Texture2D).get_rid(),
						"skin1_rid": (p["skin_tex1"] as Texture2D).get_rid(),
						"grid_size": gsz, "grid_mode": int(p["grid_mode"]),
						"frame_z_offset": f_i * gsz.z,
						"pivot_xyz": piv_bake, "canonical_dz": cdz,
						"slot_x": int(sl["x"]), "slot_y": int(sl["y"]),
						"cell_w": int(sl["cell_w"]), "cell_h": int(sl["cell_h"]),
						"center_x": float(ib["center_x"]), "center_y": float(ib["center_y"]),
						"z_min_local": float(sl["z_min_phys"]),
						"elev_rad": elev_rad, "rel_yaw_rad": s_rad,
						"interior_rgb": p.get("interior_rgb", Color(0.28, 0.30, 0.33, 1.0)),
					}
					if p.has("destr_tex_state"):
						imp_job["destr_tex_state"] = p["destr_tex_state"]
					rd_baker.queue_impostor_bake(imp_job)

	# Prune stale keys from _imp_miss_first_frame that are no longer requested
	if not _imp_miss_first_frame.is_empty():
		var stale_m: Array = []
		for mk in _imp_miss_first_frame.keys():
			if not missing_imp_map.has(mk):
				stale_m.append(mk)
		for mk in stale_m:
			_imp_miss_first_frame.erase(mk)

	# ==================== PASS 3: HANDBACK & BULK EMIT ====================
	for vp in vis_parts:
		var p: Dictionary = vp["p"]
		var node: Dictionary = vp["node"]
		var w_pos: Vector3 = node["world_pos"]
		var sc: float = float(vp["sc"])
		var imp_key: String = str(vp["imp_key"])
		var slot = null
		if bool(vp["imp_eligible"]):
			var ex = impostor_lru.peek(imp_key)
			if ex != null:
				slot = impostor_lru.acquire(imp_key, float(ex["cell_w"]), float(ex["cell_h"]))["slot"]

		var inst_key := "%s|%s" % [str(vp["ent_id_str"]), str(p["id"])]
		var snapped_world_yaw: float = float(vp["snapped_world_yaw"])
		var is_elastic_p: bool = bool(vp["is_elastic_prop"])
		var hb: Dictionary = handback.step(
			inst_key, dt_sec, force_raymarch or bool(vp["ent_force_rm"]) or (cam_turning and (not is_elastic_p)),
			float(node["world_yaw_rad"]), float(node["world_pitch_rad"]), float(node["world_roll_rad"]),
			bool(vp["cut_active"]), bool(vp["restack_active"]), slot != null, snapped_world_yaw, node["world_quat"]
		)
		ease_sum += float(hb["ease"])
		ease_cnt += 1

		var f_idx: int = int(vp["frame_idx"])
		var r_blur: float = float(vp["r_blur"])
		var p_has_tread: bool = bool(vp["p_has_tread"])
		var p_tread_ph: float = float(vp["p_tread_ph"])
		var mid_z_rel: float = float(vp["mid_z_rel"])
		var p_dmg: float = float(vp["p_dmg"])
		var eid_raw: float = float(vp["eid_code11"])
		var c_loc: Vector3 = Vector3(0.0, 0.0, floor(0.5 * float(vp["elastic_h_phys"]))) if is_elastic_p else ((slot.get("c_loc", Vector3.ZERO) as Vector3) if slot != null else compute_part_frame_c_loc(p, float(vp["can_dz"]), f_idx, bool(vp["use_rotor_sweep"])))

		if int(hb["mode"]) == _VoxelHandback.MODE_IMPOSTOR and slot != null:
			parts_impostor += 1
			var page_id: int = int(slot["page_id"])
			if not imp_buckets.has(page_id):
				imp_buckets[page_id] = []
			var rel_yaw_true: float = float(node["world_yaw_rad"]) + cam_yaw_rad
			var k_cns: int = encode_cns384_k(rel_yaw_true, float(vp["qf_snapped_rad"]))
			var tilt12: int = encode_oprt8_tilt12(node["world_quat"] as Quaternion, float(node["world_yaw_rad"]), cam_yaw_rad)
			var c_world: Vector3
			if tilt12 != 0:
				c_world = ((node["world_quat"] as Quaternion) * c_loc) * sc
			else:
				var c_sn: float = cos(snapped_world_yaw)
				var s_sn: float = sin(snapped_world_yaw)
				c_world = Vector3(c_sn * c_loc.x - s_sn * c_loc.y, s_sn * c_loc.x + c_sn * c_loc.y, c_loc.z) * sc
			var gd_pos: Vector3 = vsvox_to_godot_pos(w_pos + c_world)
			var cw_sc: float = float(slot["cell_w"]) * sc
			var ch_sc: float = float(slot["cell_h"]) * sc
			var micro_code: int = pack_impostor_micro_code(float(vp["qf_snapped_rad"]), p_has_tread, p_tread_ph, r_blur, mid_z_rel - c_loc.z, p_dmg)
			var quad_basis := Basis(cam_right_gd * cw_sc, cam_up_gd * ch_sc, cam_fwd_gd * (1.0 + float(micro_code)))
			var signed_uv_w: float = (float(slot["cell_w"]) * inv_p) * (1.0 if float(vp["use_team"]) > 0.5 else -1.0)
			var team_c: Color = vp["team_c"]
			imp_buckets[page_id].append({
				"xform": Transform3D(quad_basis, gd_pos),
				"col": Color(team_c.r, team_c.g, team_c.b, eid_raw),
				"custom": Color(
					float(k_cns) + float(slot["x"]) * inv_p, float(tilt12) + float(slot["y"]) * inv_p,
					signed_uv_w, float(slot["cell_h"]) * inv_p
				),
			})
		else:
			if int(hb["mode"]) == _VoxelHandback.MODE_HANDBACK_SLEW:
				parts_slew += 1
			else:
				parts_raymarch += 1
			var bkey := "%s|%d" % [str(vp["aid"]), int(vp["pi"])]
			if r_blur > 0.01:
				_upgrade_obb_batch_to_rotor_sweep(bkey)
			var gd_pos: Vector3 = vsvox_to_godot_pos(w_pos)
			var rq_vs: Quaternion = hb["render_quat_vs"]
			var gd_basis := Basis(vsvox_to_godot_quat(rq_vs)).scaled(Vector3.ONE * sc)
			var custom_w: float = pack_obb_micro_custom_w(float(hb["ease"]), p_has_tread, p_tread_ph, r_blur, mid_z_rel - c_loc.z, p_dmg, f_idx)
			obb_buckets[bkey].append({
				"xform": Transform3D(gd_basis, gd_pos),
				"col": vp["team_packed"],
				"custom": Color(eid_raw, float(vp["cut_z"]) if bool(vp["cut_active"]) else -1.0, float(vp["restack_sp"]), custom_w),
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

	_flush_entity_fx_tex()
	# Bulk push all MultiMesh buffers via RenderingServer.multimesh_set_buffer (20 floats/inst, Trap #3!)
	var t_pack0: int = Time.get_ticks_usec()
	var dc_obb: int = 0
	var dc_destr: int = 0
	var dc_imp: int = 0
	var dc_icons: int = 0
	# Synchronize exactly with Ortho Camera3D (cam_dist=1024, near=1, far=3072) so GPUParticles3D & terrain match 1:1!
	var depth_range: Vector2 = camera.get("depth_range", Vector2(-2048.0, 1023.0))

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
			var aid_b: String = str(bkey).split("|")[0]
			if _assets.has(aid_b) and bool((_assets[aid_b] as Dictionary).get("_is_destructible_clone", false)):
				dc_destr += 1
			_sync_shader_params(rec["mat"], cam_center_vs, cam_right_vs, cam_to_cam_vs, cam_yaw_rad, elev_rad, depth_range, sun_dir_vr, lighting, shadow_layout)
			if rec["mat_id"] != null:
				_sync_id_params(rec["mat_id"], cam_center_vs, cam_to_cam_vs, elev_rad, depth_range, cam_right_vs, cam_yaw_rad)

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
				_sync_id_params(rec["mat_id"], cam_center_vs, cam_to_cam_vs, elev_rad, depth_range, cam_right_vs, cam_yaw_rad)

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
		"draw_calls_destructible": dc_destr,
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
		"shadow_quads_submitted": shd_quad_count,
		"contact_ao_quads_submitted": contact_ao_count,
		"chatter_count": int(handback.total_chatter_events),
		"eid_slots_used": _eid_slot_by_ent.size(),
		"eid_overflow_count": int(eid_overflow_box[0]),
		"debug_warnings": _warned_keys.size(),
		"pack_ms": pack_ms,
		"frame_cpu_ms": total_ms,
		"shadow_layout": shadow_layout,
	}
	return last_telemetry


## Pack dynamic battle point lights (<=32) into two 32-element Vector4 arrays for .gdshader UBOs.
## v1.4.3: Packs `"hero_shadow": true` lights FIRST (`0..hero_shadow_count-1`, capped <= 8) so surface
## shaders run 2D Amanatides-Woo DDA only on `li < hero_shadow_count` (and <= 4 overlapping lights/px)!
static func pack_point_lights_ubo(lighting: Dictionary) -> Dictionary:
	var raw_lights: Array = lighting.get("point_lights", [])
	var hero_list: Array = []
	var plain_list: Array = []
	for l in raw_lights:
		if bool(l.get("hero_shadow", false)) and hero_list.size() < 8:
			hero_list.append(l)
		else:
			plain_list.append(l)
	var ordered: Array = []
	ordered.append_array(hero_list)
	ordered.append_array(plain_list)
	var cnt: int = mini(32, ordered.size())
	var hero_cnt: int = mini(cnt, hero_list.size())
	var pos_r: Array[Vector4] = []
	var col_i: Array[Vector4] = []
	pos_r.resize(32)
	col_i.resize(32)
	for i in range(32):
		if i < cnt:
			var l: Dictionary = ordered[i]
			var p: Vector3 = l.get("pos_vs", Vector3.ZERO)
			var r: float = maxf(1.0, float(l.get("radius", 48.0)))
			var c_raw = l.get("color", Color(1.0, 0.72, 0.32, 1.0))
			var cr: float = c_raw.r if c_raw is Color else float(c_raw.x)
			var cg: float = c_raw.g if c_raw is Color else float(c_raw.y)
			var cb: float = c_raw.b if c_raw is Color else float(c_raw.z)
			var inten: float = maxf(0.0, float(l.get("intensity", 1.2)))
			pos_r[i] = Vector4(p.x, p.y, p.z, r)
			col_i[i] = Vector4(cr, cg, cb, inten)
		else:
			pos_r[i] = Vector4.ZERO
			col_i[i] = Vector4.ZERO
	return {"count": cnt, "hero_shadow_count": hero_cnt, "pos_r": pos_r, "col_i": col_i}


static func sync_point_lights_to_material(mat: ShaderMaterial, lighting: Dictionary) -> void:
	if mat == null:
		return
	var packed: Dictionary = pack_point_lights_ubo(lighting)
	var h_cnt: int = int(packed["hero_shadow_count"])
	mat.set_shader_parameter("shading_bands", int(lighting.get("shading_bands", 0)))
	mat.set_shader_parameter("hue_shift_strength", clampf(float(lighting.get("hue_shift_strength", 0.0)), 0.0, 1.0))
	mat.set_shader_parameter("point_light_count", int(packed["count"]))
	mat.set_shader_parameter("hero_shadow_count", h_cnt)
	if int(packed["count"]) > 0:
		mat.set_shader_parameter("point_lights_pos_r", packed["pos_r"])
		mat.set_shader_parameter("point_lights_col_i", packed["col_i"])
	var b_tex = lighting.get("_hero_blocker_tex", null)
	if h_cnt > 0 and b_tex != null:
		mat.set_shader_parameter("has_hero_blocker", true)
		mat.set_shader_parameter("hero_blocker_tex", b_tex)
		mat.set_shader_parameter("hero_blocker_params", lighting.get("_hero_blocker_params", Vector4(-384.0, -384.0, 1.0 / 3.0, 256.0)))
	else:
		mat.set_shader_parameter("has_hero_blocker", false)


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
	mat.set_shader_parameter("fx_time_sec", _fx_time_sec)
	mat.set_shader_parameter("water_level_z", _last_water_level_z)
	mat.set_shader_parameter("hdr_emissive_gain", float(lighting.get("hdr_emissive_gain", 0.85)))
	if _entity_fx_tex != null:
		mat.set_shader_parameter("has_entity_fx_tex", true)
		mat.set_shader_parameter("entity_fx_tex", _entity_fx_tex)
	mat.set_shader_parameter("env_surf_enabled", _env_surf_enabled)
	mat.set_shader_parameter("env_window_params", _env_window_params)
	if _env_surf_tex != null:
		mat.set_shader_parameter("env_surf_tex", _env_surf_tex)
	sync_point_lights_to_material(mat, lighting)


func _sync_id_params(mat_id: ShaderMaterial, cam_center_vs: Vector3, cam_to_cam_vs: Vector3, elev_rad: float, depth_range: Vector2, cam_right_vs: Vector3 = Vector3(1.0, 0.0, 0.0), cam_yaw_rad: float = 0.0) -> void:
	mat_id.set_shader_parameter("cam_center_vs", cam_center_vs)
	mat_id.set_shader_parameter("cam_to_cam_vs", cam_to_cam_vs)
	mat_id.set_shader_parameter("elev_rad", elev_rad)
	mat_id.set_shader_parameter("depth_range", depth_range)
	mat_id.set_shader_parameter("cam_right_vs", cam_right_vs)
	mat_id.set_shader_parameter("cam_yaw_rad", cam_yaw_rad)
	if _entity_fx_tex != null:
		mat_id.set_shader_parameter("has_entity_fx_tex", true)
		mat_id.set_shader_parameter("entity_fx_tex", _entity_fx_tex)
	mat_id.set_shader_parameter("env_surf_enabled", _env_surf_enabled)
	mat_id.set_shader_parameter("env_window_params", _env_window_params)
	if _env_surf_tex != null:
		mat_id.set_shader_parameter("env_surf_tex", _env_surf_tex)


## Sync live 1024^2 env_surf Texture2DRD + toroidal origin & wind onto BOTH Impostor AND EntityID materials.
func sync_env_surf_uniforms(env_mod: Node) -> void:
	if env_mod != null and is_instance_valid(env_mod) and env_mod.has_method("is_rd_ready") and bool(env_mod.call("is_rd_ready")):
		var tex = env_mod.call("get_env_surf_texture") if env_mod.has_method("get_env_surf_texture") else null
		var orig: Vector2i = env_mod.call("get_toroidal_origin") if env_mod.has_method("get_toroidal_origin") else Vector2i(-512, -512)
		var wind := Vector2.ZERO
		if env_mod.has_method("get_wind_vector"):
			wind = env_mod.call("get_wind_vector")
		elif not bool(env_mod.get("_env_sleeping")):
			var wdir_v = env_mod.get("grass_wind_dir")
			var wdir: Vector2 = wdir_v if wdir_v is Vector2 else Vector2.ZERO
			if wdir.length_squared() > 1e-8:
				var sim_t: float = float(env_mod.get("_sim_time_sec"))
				wind = wdir.normalized() * (0.65 + 0.35 * sin(sim_t * 2.1))
		_env_surf_tex = tex if tex is Texture2D else null
		_env_surf_enabled = _env_surf_tex != null
		_env_window_params = Vector4(float(orig.x), float(orig.y), wind.x, wind.y)
	else:
		_env_surf_tex = null
		_env_surf_enabled = false
		_env_window_params = Vector4(-512.0, -512.0, 0.0, 0.0)

	for rec in _imp_batches.values():
		for mk in ["mat", "mat_id"]:
			var sm: ShaderMaterial = rec.get(mk, null)
			if sm != null:
				sm.set_shader_parameter("env_surf_enabled", _env_surf_enabled)
				sm.set_shader_parameter("env_window_params", _env_window_params)
				if _env_surf_tex != null:
					sm.set_shader_parameter("env_surf_tex", _env_surf_tex)


## Backward-compatible OBB batching entry point (now powered by bulk 20-float `multimesh_set_buffer`!).
func update_instances(entities: Array) -> int:
	var tel: Dictionary = update_frame(
		entities,
		{"force_raymarch": true, "art_w": 8192, "art_h": 8192},
		{"sun_az_deg": sun_azimuth_deg, "sun_el_deg": sun_elevation_deg},
		0.016
	)
	return int(tel["draw_calls_obb"])
