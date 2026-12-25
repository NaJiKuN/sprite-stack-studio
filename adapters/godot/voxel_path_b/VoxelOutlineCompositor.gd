@tool
class_name VoxelOutlineCompositor
extends CompositorEffect

## VoxelStack Studio v1.5.0-s3 — Godot 4.3+ POST_OPAQUE CompositorEffect
##
## Single-pass compute compositor running whenever ANY effect is active:
## - #4B Valley Mist (world-locked Bayer, linear FOW, HDR-preserving, incl. particles)
## - OS-HAO (single-radius r=3 symmetric depth AO, 0.00020 grass guard)
## - OSCS (screen-space contact shadows on c_slot > 0) & OPED (same-slot internal creases)
## - 1-DC Depth-Directed EntityID + Selection Outlines (gated strictly on outline_mode > 0)
## - Post-outline negative-alpha HDR tagging (`cur.a = -0.95`) for Bilateral Bloom (`bloom_eff > 0.005`)

@export_range(0, 2, 1) var outline_mode: int = 1:
	set(v):
		outline_mode = v
		_push_rt_if_needed()
@export var outline_color: Color = Color(0.05, 0.06, 0.09, 0.88):
	set(v):
		outline_color = v
		_push_rt_if_needed()
@export var select_color: Color = Color(0.20, 0.94, 0.44, 0.95):
	set(v):
		select_color = v
		_push_rt_if_needed()

@export_range(0.0, 2.0, 0.01) var oshao_eff: float = 0.0:
	set(v):
		oshao_eff = v
		_push_rt_if_needed()
@export_range(0.0, 2.0, 0.01) var oscs_strength: float = 0.0:
	set(v):
		oscs_strength = v
		_push_rt_if_needed()
@export_range(0.0, 2.0, 0.01) var crease_strength: float = 0.0:
	set(v):
		crease_strength = v
		_push_rt_if_needed()
@export_range(0.0, 2.0, 0.01) var mist_density: float = 0.0:
	set(v):
		mist_density = v
		_push_rt_if_needed()
@export var mist_base_z: float = 0.0:
	set(v):
		mist_base_z = v
		_push_rt_if_needed()
@export var mist_falloff_h: float = 18.0:
	set(v):
		mist_falloff_h = v
		_push_rt_if_needed()
@export var mist_color: Color = Color(0.72, 0.80, 0.90, 1.0):
	set(v):
		mist_color = v
		_push_rt_if_needed()
@export_range(0.0, 2.0, 0.01) var bloom_eff: float = 0.0:
	set(v):
		bloom_eff = v
		_push_rt_if_needed()

var entity_id_texture: ViewportTexture = null
var entity_fx_texture: Texture2D = null
var fow_texture: Texture2D = null
var fow_enabled: bool = false
var fow_half_size: Vector2 = Vector2(512.0, 512.0)

var cam_center_vs: Vector3 = Vector3.ZERO
var ortho_world_sz: Vector2 = Vector2(480.0, 270.0)
var cam_yaw_rad: float = 0.0
var elev_rad: float = 0.747
var depth_range: Vector2 = Vector2(-2048.0, 1023.0)
var sun_dir_vr: Vector3 = Vector3(0.4056, 0.4056, 0.8192)

var _rd: RenderingDevice = null
var _shader_rid: RID = RID()
var _pipeline_rid: RID = RID()
var _sampler_rid: RID = RID()
var _linear_sampler_rid: RID = RID()
var _dummy_fx_rd: RID = RID()
var _dummy_fow_rd: RID = RID()
var _dummy_eid_rd: RID = RID()
var _initialized: bool = false
var _in_sync_batch: bool = false
var _rt_state: Dictionary = {}


func _init() -> void:
	# POST_OPAQUE: all world shaders (terrain, water, grass, impostors, OBB, particles) are Opaque,
	# while transparent VFX & strategic icons render AFTER outlines with full opaque DEPTH testing!
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_OPAQUE
	_rt_state = _build_snapshot()
	_rd = RenderingServer.get_rendering_device()
	if _rd != null:
		RenderingServer.call_on_render_thread(_init_compute)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null:
		var rids: Array[RID] = [
			_pipeline_rid, _shader_rid, _sampler_rid, _linear_sampler_rid,
			_dummy_fx_rd, _dummy_fow_rd, _dummy_eid_rd,
		]
		_shader_rid = RID()
		_pipeline_rid = RID()
		_sampler_rid = RID()
		_linear_sampler_rid = RID()
		_dummy_fx_rd = RID()
		_dummy_fow_rd = RID()
		_dummy_eid_rd = RID()
		# Static Callable avoids capturing dying `self` inside NOTIFICATION_PREDELETE!
		RenderingServer.call_on_render_thread(_free_rids_rt.bind(_rd, rids))


static func _free_rids_rt(rd: RenderingDevice, rids: Array[RID]) -> void:
	if rd == null:
		return
	for r in rids:
		if r.is_valid():
			rd.free_rid(r)


func _init_compute() -> void:
	if _rd == null or _initialized:
		return
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	var shd_path: String = base_dir.path_join("rd/voxel_outline_comp.glsl")
	if not FileAccess.file_exists(shd_path):
		return
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = FileAccess.get_file_as_string(shd_path)
	var spirv: RDShaderSPIRV = _rd.shader_compile_spirv_from_source(src)
	if not spirv.compile_error_compute.is_empty():
		push_error("VoxelOutlineCompositor GLSL error:\n" + spirv.compile_error_compute)
		return
	_shader_rid = _rd.shader_create_from_spirv(spirv)
	_pipeline_rid = _rd.compute_pipeline_create(_shader_rid)

	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_sampler_rid = _rd.sampler_create(ss)

	var lss := RDSamplerState.new()
	lss.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	lss.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	lss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	lss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_linear_sampler_rid = _rd.sampler_create(lss)

	var dtf := RDTextureFormat.new()
	dtf.width = 1
	dtf.height = 1
	dtf.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	dtf.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	_dummy_fx_rd = _rd.texture_create(dtf, RDTextureView.new(), [PackedByteArray([0, 0, 0, 0])])
	_dummy_eid_rd = _rd.texture_create(dtf, RDTextureView.new(), [PackedByteArray([0, 0, 0, 0])])
	_dummy_fow_rd = _rd.texture_create(dtf, RDTextureView.new(), [PackedByteArray([255, 255, 0, 255])])
	_initialized = true


func _build_snapshot() -> Dictionary:
	return {
		"outline_mode": outline_mode,
		"outline_color": outline_color,
		"select_color": select_color,
		"oshao_eff": oshao_eff,
		"oscs_strength": oscs_strength,
		"crease_strength": crease_strength,
		"mist_density": mist_density,
		"mist_base_z": mist_base_z,
		"mist_falloff_h": mist_falloff_h,
		"mist_color": mist_color,
		"bloom_eff": bloom_eff,
		"entity_id_texture": entity_id_texture,
		"entity_fx_texture": entity_fx_texture,
		"fow_texture": fow_texture,
		"fow_enabled": fow_enabled,
		"fow_half_size": fow_half_size,
		"cam_center_vs": cam_center_vs,
		"ortho_world_sz": ortho_world_sz,
		"cam_yaw_rad": cam_yaw_rad,
		"elev_rad": elev_rad,
		"depth_range": depth_range,
		"sun_dir_vr": sun_dir_vr,
	}


func _push_rt_if_needed() -> void:
	if _in_sync_batch:
		return
	var snap: Dictionary = _build_snapshot()
	if _rd != null:
		RenderingServer.call_on_render_thread(_apply_rt_state.bind(snap))
	else:
		_rt_state = snap


func _apply_rt_state(snap: Dictionary) -> void:
	_rt_state = snap


## Atomically update compositor properties and deliver ONE snapshot to the render thread.
func sync_frame_state(params: Dictionary = {}) -> void:
	_in_sync_batch = true
	if params.has("outline_mode"): outline_mode = int(params["outline_mode"])
	if params.has("outline_color"): outline_color = params["outline_color"]
	if params.has("select_color"): select_color = params["select_color"]
	if params.has("oshao_eff"): oshao_eff = float(params["oshao_eff"])
	if params.has("oscs_strength"): oscs_strength = float(params["oscs_strength"])
	if params.has("crease_strength"): crease_strength = float(params["crease_strength"])
	if params.has("mist_density"): mist_density = float(params["mist_density"])
	if params.has("mist_base_z"): mist_base_z = float(params["mist_base_z"])
	if params.has("mist_falloff_h"): mist_falloff_h = float(params["mist_falloff_h"])
	if params.has("mist_color"): mist_color = params["mist_color"]
	if params.has("bloom_eff"): bloom_eff = float(params["bloom_eff"])
	if params.has("entity_id_texture"): entity_id_texture = params["entity_id_texture"]
	if params.has("entity_fx_texture"): entity_fx_texture = params["entity_fx_texture"]
	if params.has("fow_texture"): fow_texture = params["fow_texture"]
	if params.has("fow_enabled"): fow_enabled = bool(params["fow_enabled"])
	if params.has("fow_half_size"):
		fow_half_size = params["fow_half_size"]
	elif params.has("fow_bounds"):
		var fb: Vector4 = params["fow_bounds"]
		fow_half_size = Vector2(fb.x, fb.y)
	if params.has("cam_center_vs"): cam_center_vs = params["cam_center_vs"]
	if params.has("ortho_world_sz"): ortho_world_sz = params["ortho_world_sz"]
	if params.has("cam_yaw_rad"): cam_yaw_rad = float(params["cam_yaw_rad"])
	if params.has("elev_rad"): elev_rad = float(params["elev_rad"])
	if params.has("depth_range"): depth_range = params["depth_range"]
	if params.has("sun_dir_vr"): sun_dir_vr = params["sun_dir_vr"]
	_in_sync_batch = false

	var snap: Dictionary = _build_snapshot()
	if params.has("is_reversed_z"):
		snap["is_reversed_z"] = bool(params["is_reversed_z"])
	if _rd != null:
		RenderingServer.call_on_render_thread(_apply_rt_state.bind(snap))
	else:
		_rt_state = snap


static func _pack_outline_pc(p: Dictionary) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	var sz: Vector2i = p.get("size", Vector2i(1, 1))
	var mode: int = int(p.get("outline_mode", 1))
	var rev_z: bool = bool(p.get("is_reversed_z", true))
	var fow_en: bool = bool(p.get("fow_enabled", false))
	var bloom_v: float = float(p.get("bloom_eff", 0.0))
	var tag_hdr: bool = bloom_v > 0.005
	var flags: int = (1 if rev_z else 0) | (2 if fow_en else 0) | (4 if tag_hdr else 0)

	sp.put_32(sz.x)
	sp.put_32(sz.y)
	sp.put_32(mode)
	sp.put_32(flags)

	var oc: Color = p.get("outline_color", Color(0.05, 0.06, 0.09, 0.88))
	sp.put_float(oc.r); sp.put_float(oc.g); sp.put_float(oc.b); sp.put_float(oc.a)

	var sc: Color = p.get("select_color", Color(0.20, 0.94, 0.44, 0.95))
	sp.put_float(sc.r); sp.put_float(sc.g); sp.put_float(sc.b); sp.put_float(sc.a)

	var cam_c: Vector3 = p.get("cam_center_vs", Vector3.ZERO)
	var ortho_sz: Vector2 = p.get("ortho_world_sz", Vector2(480.0, 270.0))
	sp.put_float(cam_c.x); sp.put_float(cam_c.y); sp.put_float(cam_c.z); sp.put_float(ortho_sz.x)

	var dr: Vector2 = p.get("depth_range", Vector2(-2048.0, 1023.0))
	var d_span: float = maxf(1e-4, dr.y - dr.x)
	sp.put_float(ortho_sz.y)
	sp.put_float(float(p.get("cam_yaw_rad", 0.0)))
	sp.put_float(float(p.get("elev_rad", 0.747)))
	sp.put_float(d_span)

	var fow_hs: Vector2 = p.get("fow_half_size", Vector2(512.0, 512.0))
	var sun_v: Vector3 = (p.get("sun_dir_vr", Vector3(0.4056, 0.4056, 0.8192)) as Vector3).normalized()
	var sx_s16: int = clampi(int(round(clampf(sun_v.x, -1.0, 1.0) * 32767.0)), -32767, 32767) & 0xFFFF
	var sy_s16: int = clampi(int(round(clampf(sun_v.y, -1.0, 1.0) * 32767.0)), -32767, 32767) & 0xFFFF
	sp.put_float(dr.y)
	sp.put_float(maxf(1.0, fow_hs.x))
	sp.put_float(maxf(1.0, fow_hs.y))
	sp.put_u32(sx_s16 | (sy_s16 << 16))

	var oshao_u16: int = clampi(int(round(clampf(float(p.get("oshao_eff", 0.0)) * 0.5, 0.0, 1.0) * 65535.0)), 0, 65535)
	var oscs_u16: int = clampi(int(round(clampf(float(p.get("oscs_strength", 0.0)) * 0.5, 0.0, 1.0) * 65535.0)), 0, 65535)
	var oped_u16: int = clampi(int(round(clampf(float(p.get("crease_strength", 0.0)) * 0.5, 0.0, 1.0) * 65535.0)), 0, 65535)
	var mist_u16: int = clampi(int(round(clampf(float(p.get("mist_density", 0.0)) * 0.5, 0.0, 1.0) * 65535.0)), 0, 65535)
	var base_s16: int = clampi(int(round(clampf(float(p.get("mist_base_z", 0.0)), -2047.0, 2047.0) * 16.0)), -32767, 32767) & 0xFFFF
	var fall_u16: int = clampi(int(round(clampf(float(p.get("mist_falloff_h", 18.0)), 0.0, 4095.0) * 16.0)), 0, 65535)
	var mc: Color = p.get("mist_color", Color(0.72, 0.80, 0.90, 1.0))
	var mr8: int = clampi(int(round(mc.r * 255.0)), 0, 255)
	var mg8: int = clampi(int(round(mc.g * 255.0)), 0, 255)
	var mb8: int = clampi(int(round(mc.b * 255.0)), 0, 255)
	var sun_neg_z: int = 1 if sun_v.z < 0.0 else 0
	sp.put_u32(oshao_u16 | (oscs_u16 << 16))
	sp.put_u32(oped_u16 | (mist_u16 << 16))
	sp.put_u32(base_s16 | (fall_u16 << 16))
	sp.put_u32(mr8 | (mg8 << 8) | (mb8 << 16) | (sun_neg_z << 24))
	return sp.data_array


func _render_callback(p_effect_callback_type: int, p_render_data: RenderData) -> void:
	if p_effect_callback_type != EFFECT_CALLBACK_TYPE_POST_OPAQUE:
		return
	if _rd == null or not _initialized or not _pipeline_rid.is_valid():
		return

	var st: Dictionary = _rt_state
	var eff_mode: int = int(st.get("outline_mode", outline_mode))
	var eff_mist: float = float(st.get("mist_density", mist_density))
	var eff_oped: float = float(st.get("crease_strength", crease_strength))
	var eff_oscs: float = float(st.get("oscs_strength", oscs_strength))
	var eff_oshao: float = float(st.get("oshao_eff", oshao_eff))
	var eff_bloom: float = float(st.get("bloom_eff", bloom_eff))
	if eff_mode <= 0 and eff_mist <= 0.001 and eff_oped <= 0.001 and eff_oscs <= 0.001 and eff_oshao <= 0.001 and eff_bloom <= 0.005:
		return

	var eid_tex: Texture2D = st.get("entity_id_texture", entity_id_texture)
	var eid_rd: RID = _dummy_eid_rd
	if eid_tex != null:
		var cand_eid: RID = RenderingServer.texture_get_rd_texture(eid_tex.get_rid())
		if cand_eid.is_valid():
			eid_rd = cand_eid
	if not eid_rd.is_valid():
		return

	var fx_tex: Texture2D = st.get("entity_fx_texture", entity_fx_texture)
	var fx_rd: RID = _dummy_fx_rd
	if fx_tex != null:
		var cand_fx: RID = RenderingServer.texture_get_rd_texture(fx_tex.get_rid())
		if cand_fx.is_valid():
			fx_rd = cand_fx
	if not fx_rd.is_valid():
		return

	var f_tex: Texture2D = st.get("fow_texture", fow_texture)
	var fow_rd: RID = _dummy_fow_rd
	var eff_fow_en: bool = bool(st.get("fow_enabled", fow_enabled)) and f_tex != null
	if eff_fow_en:
		var cand_fow: RID = RenderingServer.texture_get_rd_texture(f_tex.get_rid())
		if cand_fow.is_valid():
			fow_rd = cand_fow
		else:
			eff_fow_en = false

	var buffers: RenderSceneBuffersRD = p_render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return
	var sz: Vector2i = buffers.get_internal_size()
	if sz.x <= 0 or sz.y <= 0:
		return

	var is_rev_z: bool = bool(st.get("is_reversed_z", RenderingServer.get_current_rendering_method().to_lower() != "gl_compatibility"))
	var pc_dict := st.duplicate(false)
	pc_dict["size"] = sz
	pc_dict["is_reversed_z"] = is_rev_z
	pc_dict["fow_enabled"] = eff_fow_en
	var pc_bytes: PackedByteArray = _pack_outline_pc(pc_dict)

	var gx: int = (sz.x + 7) / 8
	var gy: int = (sz.y + 7) / 8
	var view_count: int = buffers.get_view_count()
	for view in range(view_count):
		var color_img: RID = buffers.get_color_layer(view)
		var depth_img: RID = buffers.get_depth_layer(view)
		if not color_img.is_valid() or not depth_img.is_valid():
			continue

		var u0 := RDUniform.new()
		u0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u0.binding = 0
		u0.add_id(color_img)

		var u1 := RDUniform.new()
		u1.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u1.binding = 1
		u1.add_id(_sampler_rid)
		u1.add_id(eid_rd)

		var u2 := RDUniform.new()
		u2.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u2.binding = 2
		u2.add_id(_sampler_rid)
		u2.add_id(depth_img)

		var u3 := RDUniform.new()
		u3.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u3.binding = 3
		u3.add_id(_sampler_rid)
		u3.add_id(fx_rd)

		var u4 := RDUniform.new()
		u4.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u4.binding = 4
		u4.add_id(_linear_sampler_rid)
		u4.add_id(fow_rd)

		var uset: RID = _rd.uniform_set_create([u0, u1, u2, u3, u4], _shader_rid, 0)
		if not uset.is_valid():
			continue

		var cl: int = _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(cl, _pipeline_rid)
		_rd.compute_list_bind_uniform_set(cl, uset, 0)
		_rd.compute_list_set_push_constant(cl, pc_bytes, pc_bytes.size())
		_rd.compute_list_dispatch(cl, gx, gy, 1)
		_rd.compute_list_end()
		if _rd.uniform_set_is_valid(uset):
			_rd.free_rid(uset)
