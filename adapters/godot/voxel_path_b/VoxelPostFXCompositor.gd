@tool
class_name VoxelPostFXCompositor
extends CompositorEffect

## VoxelStack Studio v1.5.0-s3 — Godot 4.3+ POST_TRANSPARENT Bilateral Bloom CompositorEffect
##
## - Sleeps completely (zero RD dispatches) when bloom_eff <= 0.005
## - Allocates 1 RGBA16F `bloom_a` at half_sz = (sz + 1) / 2 (`discardable = false`) under context &"voxel_postfx"
## - Clears context on viewport resize and frees all owned RD RIDs via static _free_rids_rt in NOTIFICATION_PREDELETE

const _CTX_NAME := &"voxel_postfx"
const _TEX_BLOOM := &"bloom_a"

@export_range(0.0, 2.0, 0.01) var bloom_eff: float = 0.0:
	set(v):
		bloom_eff = v
		_push_rt_if_needed()
@export var depth_span: float = 3071.0:
	set(v):
		depth_span = maxf(1.0, v)
		_push_rt_if_needed()
@export var hdr_threshold: float = 1.02:
	set(v):
		hdr_threshold = v
		_push_rt_if_needed()

var _rd: RenderingDevice = null
var _shd_down: RID = RID()
var _pip_down: RID = RID()
var _shd_comp: RID = RID()
var _pip_comp: RID = RID()
var _nearest_sampler: RID = RID()
var _linear_sampler: RID = RID()
var _initialized: bool = false
var _in_sync_batch: bool = false
var _rt_state: Dictionary = {}


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	_rt_state = _build_snapshot()
	_rd = RenderingServer.get_rendering_device()
	if _rd != null:
		RenderingServer.call_on_render_thread(_init_compute)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null:
		var rids: Array[RID] = [
			_pip_down, _shd_down, _pip_comp, _shd_comp,
			_nearest_sampler, _linear_sampler,
		]
		_pip_down = RID()
		_shd_down = RID()
		_pip_comp = RID()
		_shd_comp = RID()
		_nearest_sampler = RID()
		_linear_sampler = RID()
		RenderingServer.call_on_render_thread(_free_rids_rt.bind(_rd, rids))


static func _free_rids_rt(rd: RenderingDevice, rids: Array[RID]) -> void:
	if rd == null:
		return
	for r in rids:
		if r.is_valid():
			rd.free_rid(r)


func _compile_compute(path: String) -> Array:
	if not FileAccess.file_exists(path):
		return [RID(), RID()]
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = FileAccess.get_file_as_string(path)
	var spirv: RDShaderSPIRV = _rd.shader_compile_spirv_from_source(src)
	if not spirv.compile_error_compute.is_empty():
		push_error("VoxelPostFXCompositor GLSL error (%s):\n%s" % [path, spirv.compile_error_compute])
		return [RID(), RID()]
	var shd: RID = _rd.shader_create_from_spirv(spirv)
	var pip: RID = _rd.compute_pipeline_create(shd)
	return [shd, pip]


func _init_compute() -> void:
	if _rd == null or _initialized:
		return
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	var p1: Array = _compile_compute(base_dir.path_join("rd/voxel_bloom_down.glsl"))
	_shd_down = p1[0]
	_pip_down = p1[1]
	var p2: Array = _compile_compute(base_dir.path_join("rd/voxel_postfx_comp.glsl"))
	_shd_comp = p2[0]
	_pip_comp = p2[1]
	if not _pip_down.is_valid() or not _pip_comp.is_valid():
		return

	var nss := RDSamplerState.new()
	nss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	nss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	nss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	nss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_nearest_sampler = _rd.sampler_create(nss)

	var lss := RDSamplerState.new()
	lss.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	lss.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	lss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	lss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_linear_sampler = _rd.sampler_create(lss)
	_initialized = true


func _build_snapshot() -> Dictionary:
	return {
		"bloom_eff": bloom_eff,
		"depth_span": depth_span,
		"hdr_threshold": hdr_threshold,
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


func sync_frame_state(params: Dictionary = {}) -> void:
	_in_sync_batch = true
	if params.has("bloom_eff"): bloom_eff = float(params["bloom_eff"])
	if params.has("depth_span"):
		depth_span = maxf(1.0, float(params["depth_span"]))
	elif params.has("depth_range"):
		var dr: Vector2 = params["depth_range"]
		depth_span = maxf(1.0, dr.y - dr.x)
	if params.has("hdr_threshold"): hdr_threshold = float(params["hdr_threshold"])
	_in_sync_batch = false

	var snap: Dictionary = _build_snapshot()
	if params.has("is_reversed_z"):
		snap["is_reversed_z"] = bool(params["is_reversed_z"])
	if _rd != null:
		RenderingServer.call_on_render_thread(_apply_rt_state.bind(snap))
	else:
		_rt_state = snap


static func _pack_postfx_pc(p: Dictionary) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	var sz: Vector2i = p.get("size", Vector2i(1, 1))
	var half_sz := Vector2i((sz.x + 1) / 2, (sz.y + 1) / 2)
	var eff_bloom: float = float(p.get("bloom_eff", 0.0))
	var d_span: float = maxf(1.0, float(p.get("depth_span", 3071.0)))
	var rev_z: float = 1.0 if bool(p.get("is_reversed_z", true)) else 0.0
	var thresh: float = float(p.get("hdr_threshold", 1.02))
	sp.put_32(sz.x)
	sp.put_32(sz.y)
	sp.put_32(half_sz.x)
	sp.put_32(half_sz.y)
	sp.put_float(eff_bloom)
	sp.put_float(d_span)
	sp.put_float(rev_z)
	sp.put_float(thresh)
	return sp.data_array


func _render_callback(p_effect_callback_type: int, p_render_data: RenderData) -> void:
	if p_effect_callback_type != EFFECT_CALLBACK_TYPE_POST_TRANSPARENT:
		return
	if _rd == null or not _initialized or not _pip_down.is_valid() or not _pip_comp.is_valid():
		return

	var st: Dictionary = _rt_state
	var eff_bloom: float = float(st.get("bloom_eff", bloom_eff))
	if eff_bloom <= 0.005:
		return

	var buffers: RenderSceneBuffersRD = p_render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return
	var sz: Vector2i = buffers.get_internal_size()
	if sz.x <= 0 or sz.y <= 0:
		return

	var half_sz := Vector2i((sz.x + 1) / 2, (sz.y + 1) / 2)
	var bloom_a: RID = RID()
	if buffers.has_texture(_CTX_NAME, _TEX_BLOOM):
		bloom_a = buffers.get_texture(_CTX_NAME, _TEX_BLOOM)
		if bloom_a.is_valid() and _rd.texture_is_valid(bloom_a):
			var fmt: RDTextureFormat = _rd.texture_get_format(bloom_a)
			if fmt.width != half_sz.x or fmt.height != half_sz.y:
				buffers.clear_context(_CTX_NAME)
				bloom_a = RID()
		else:
			buffers.clear_context(_CTX_NAME)
			bloom_a = RID()

	if not bloom_a.is_valid():
		bloom_a = buffers.create_texture(
			_CTX_NAME,
			_TEX_BLOOM,
			RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT,
			RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT,
			RenderingDevice.TEXTURE_SAMPLES_1,
			half_sz,
			1,
			1,
			true,
			false
		)
	if not bloom_a.is_valid():
		return

	var is_rev_z: bool = bool(st.get("is_reversed_z", RenderingServer.get_current_rendering_method().to_lower() != "gl_compatibility"))
	var pc_bytes: PackedByteArray = _pack_postfx_pc({
		"size": sz,
		"bloom_eff": eff_bloom,
		"depth_span": float(st.get("depth_span", depth_span)),
		"is_reversed_z": is_rev_z,
		"hdr_threshold": float(st.get("hdr_threshold", hdr_threshold)),
	})

	var gx_half: int = (half_sz.x + 7) / 8
	var gy_half: int = (half_sz.y + 7) / 8
	var gx_full: int = (sz.x + 7) / 8
	var gy_full: int = (sz.y + 7) / 8

	var view_count: int = buffers.get_view_count()
	for view in range(view_count):
		var color_img: RID = buffers.get_color_layer(view)
		var depth_img: RID = buffers.get_depth_layer(view)
		if not color_img.is_valid() or not depth_img.is_valid():
			continue

		# Pass 1: Odd-safe 2x2 downsample + chroma-preserving HDR threshold + depth classification
		var ud0 := RDUniform.new()
		ud0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		ud0.binding = 0
		ud0.add_id(_nearest_sampler)
		ud0.add_id(color_img)

		var ud1 := RDUniform.new()
		ud1.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		ud1.binding = 1
		ud1.add_id(_nearest_sampler)
		ud1.add_id(depth_img)

		var ud2 := RDUniform.new()
		ud2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		ud2.binding = 2
		ud2.add_id(bloom_a)

		var uset_down: RID = _rd.uniform_set_create([ud0, ud1, ud2], _shd_down, 0)
		if uset_down.is_valid():
			var cl1: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl1, _pip_down)
			_rd.compute_list_bind_uniform_set(cl1, uset_down, 0)
			_rd.compute_list_set_push_constant(cl1, pc_bytes, pc_bytes.size())
			_rd.compute_list_dispatch(cl1, gx_half, gy_half, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset_down):
				_rd.free_rid(uset_down)

		# Pass 2: Odd-exact 9-tap circular LINEAR + textureGather min depth occlusion + Screen Blend
		var uc0 := RDUniform.new()
		uc0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		uc0.binding = 0
		uc0.add_id(color_img)

		var uc1 := RDUniform.new()
		uc1.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		uc1.binding = 1
		uc1.add_id(_linear_sampler)
		uc1.add_id(bloom_a)

		var uc2 := RDUniform.new()
		uc2.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		uc2.binding = 2
		uc2.add_id(_nearest_sampler)
		uc2.add_id(depth_img)

		var uset_comp: RID = _rd.uniform_set_create([uc0, uc1, uc2], _shd_comp, 0)
		if uset_comp.is_valid():
			var cl2: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl2, _pip_comp)
			_rd.compute_list_bind_uniform_set(cl2, uset_comp, 0)
			_rd.compute_list_set_push_constant(cl2, pc_bytes, pc_bytes.size())
			_rd.compute_list_dispatch(cl2, gx_full, gy_full, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset_comp):
				_rd.free_rid(uset_comp)
