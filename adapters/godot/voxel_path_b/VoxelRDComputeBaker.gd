@tool
class_name VoxelRDComputeBaker
extends RefCounted

## VoxelStack Studio v1.0 — Godot 4.3+ RenderingDevice Compute Baker & RG16F Shadow Compositor
##
## Implements Trap #1 of the frozen Vertical Slice contract:
## - Single RD Compute pass writes raw bit-exact RGBA8_UNORM (`Tex0`, `Tex1`) & R8_UNORM (`ShadowAtlas`)
##   directly via `imageStore` into `Texture2DRD` (zero sRGB/Tonemap corruption, zero VRAM duplication!).
## - Shares the exact `ImageTexture3D` and `SkinTable` RIDs created by `VsvoxLoader.gd` via
##   `RenderingServer.texture_get_rd_texture(rid)`.
## - Composites all visible Sun-Relative shadow quads into a single `RG16F` Unified Shadow Mask
##   (`Texture2DRD`: R = coverage, G = max elevated altitude; 0.0 for ground units!).
## - Strictly guarded by `if rd != null` so pure-CPU `--headless` tests & `Compatibility` run cleanly.

const ATLAS_PAGE_SIZE := 2048

var _rd: RenderingDevice = null
var _available: bool = false

var _shd_bake_imp: RID = RID()
var _pip_bake_imp: RID = RID()
var _shd_bake_shd: RID = RID()
var _pip_bake_shd: RID = RID()
var _shd_compose_shd: RID = RID()
var _pip_compose_shd: RID = RID()
var _shd_brick_carve: RID = RID()
var _pip_brick_carve: RID = RID()
var _carve_scratch_a: RID = RID()
var _carve_scratch_b: RID = RID()
var _nearest_sampler: RID = RID()

# Allocated 2048^2 atlas pages (each dict: { tex0_rd, tex1_rd, tex0_wrapper, tex1_wrapper })
var _impostor_pages: Array[Dictionary] = []
var _destr_volumes: Array[Dictionary] = []
var _shadow_atlas_rd: RID = RID()
var _shadow_atlas_wrapper: Texture2DRD = null

# Unified RG16F Shadow Mask (dynamically resized with Asymmetric Overscan)
var _shadow_mask_rd: RID = RID()
var _shadow_mask_wrapper: Texture2DRD = null
var _shadow_mask_w: int = 0
var _shadow_mask_h: int = 0
var _shadow_quad_ssbo: RID = RID()
var _shadow_quad_cap: int = 0
var _deferred_free_rids: Array[RID] = []
var _cleaned_up: bool = false
var _rt_owned_rids: Dictionary = {"fixed": [], "shadow_mask": RID(), "shadow_ssbo": RID(), "pages": [], "destr_volumes": [], "deferred": []}

var _pending_carve_jobs: Array[Dictionary] = []
var _pending_impostor_jobs: Array[Dictionary] = []
var _pending_shadow_jobs: Array[Dictionary] = []
var _pending_shadow_compose: Dictionary = {}
var gpu_profiling_enabled: bool = false
var _last_baker_gpu_ms: float = 0.0


func get_last_gpu_time_ms() -> float:
	return _last_baker_gpu_ms


static func read_named_timestamp_delta_ms(rd: RenderingDevice, begin_name: String, end_name: String) -> float:
	if rd == null:
		return 0.0
	var cnt: int = rd.get_captured_timestamps_count()
	var beg_ns: int = -1
	var end_ns: int = -1
	for i in range(cnt):
		var nm: String = rd.get_captured_timestamp_name(i)
		if nm == begin_name:
			beg_ns = rd.get_captured_timestamp_gpu_time(i)
		elif nm == end_name:
			end_ns = rd.get_captured_timestamp_gpu_time(i)
	if beg_ns >= 0 and end_ns >= beg_ns:
		return float(end_ns - beg_ns) / 1000000.0
	return 0.0


func _init() -> void:
	_rd = RenderingServer.get_rendering_device()
	_available = _rd != null


func is_rd_available() -> bool:
	return _available and _rd != null


func initialize(shader_dir: String) -> bool:
	if not is_rd_available():
		return false
	RenderingServer.call_on_render_thread(_init_on_render_thread.bind(shader_dir))
	return true


func _compile_compute_file(path: String) -> Array:
	if not FileAccess.file_exists(path):
		push_error("VoxelRDComputeBaker: missing shader file %s" % path)
		return [RID(), RID()]
	var code: String = FileAccess.get_file_as_string(path)
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = code
	var spirv: RDShaderSPIRV = _rd.shader_compile_spirv_from_source(src)
	var err: String = spirv.compile_error_compute
	if not err.is_empty():
		push_error("VoxelRDComputeBaker GLSL compile error (%s):\n%s" % [path, err])
		return [RID(), RID()]
	var shd_rid: RID = _rd.shader_create_from_spirv(spirv)
	var pip_rid: RID = _rd.compute_pipeline_create(shd_rid)
	return [shd_rid, pip_rid]


func _init_on_render_thread(shader_dir: String) -> void:
	if _rd == null or _cleaned_up:
		return
	var samp_state := RDSamplerState.new()
	samp_state.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	samp_state.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	samp_state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	samp_state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	samp_state.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_nearest_sampler = _rd.sampler_create(samp_state)

	var p1: Array = _compile_compute_file(shader_dir.path_join("voxel_bake_impostor.glsl"))
	_shd_bake_imp = p1[0]
	_pip_bake_imp = p1[1]

	var p2: Array = _compile_compute_file(shader_dir.path_join("voxel_bake_shadow.glsl"))
	_shd_bake_shd = p2[0]
	_pip_bake_shd = p2[1]

	var p3: Array = _compile_compute_file(shader_dir.path_join("voxel_shadow_compose.glsl"))
	_shd_compose_shd = p3[0]
	_pip_compose_shd = p3[1]

	var p4: Array = _compile_compute_file(shader_dir.path_join("voxel_brick_carve.glsl"))
	_shd_brick_carve = p4[0]
	_pip_brick_carve = p4[1]

	# Shared 34^3 uint ping-pong scratch SSBOs (157 KB each, 0 shared memory!) for separable brick carving
	var scratch_bytes := PackedByteArray()
	scratch_bytes.resize(34 * 34 * 34 * 4)
	_carve_scratch_a = _rd.storage_buffer_create(scratch_bytes.size(), scratch_bytes)
	_carve_scratch_b = _rd.storage_buffer_create(scratch_bytes.size(), scratch_bytes)

	# Pre-create the single 2048^2 R8 Sun-Relative Surface-Voxel Shadow Atlas
	var tf := RDTextureFormat.new()
	tf.width = ATLAS_PAGE_SIZE
	tf.height = ATLAS_PAGE_SIZE
	tf.format = RenderingDevice.DATA_FORMAT_R8_UNORM
	tf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	_shadow_atlas_rd = _rd.texture_create(tf, RDTextureView.new())
	_rd.texture_clear(_shadow_atlas_rd, Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)
	_shadow_atlas_wrapper = Texture2DRD.new()
	_shadow_atlas_wrapper.texture_rd_rid = _shadow_atlas_rd

	# Pre-create initial valid RG16F Shadow Mask so Texture2DRD is NEVER invalid on Frame 1!
	_ensure_shadow_mask_rt(512, 320)
	_rd.texture_clear(_shadow_mask_rd, Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)
	_rt_owned_rids["fixed"] = [
		_pip_bake_imp, _shd_bake_imp, _pip_bake_shd, _shd_bake_shd,
		_pip_compose_shd, _shd_compose_shd, _pip_brick_carve, _shd_brick_carve,
		_carve_scratch_a, _carve_scratch_b, _nearest_sampler, _shadow_atlas_rd,
	]


## Allocate a new 2048^2 2×RGBA8 Impostor Atlas page backed by Texture2DRD.
func create_impostor_page() -> Dictionary:
	var page := {
		"tex0_rd": RID(),
		"tex1_rd": RID(),
		"tex0": Texture2DRD.new(),
		"tex1": Texture2DRD.new(),
	}
	_impostor_pages.append(page)
	_rt_owned_rids["pages"] = _impostor_pages
	if is_rd_available():
		RenderingServer.call_on_render_thread(_alloc_impostor_page_rt.bind(page))
	return page


func _alloc_impostor_page_rt(page: Dictionary) -> void:
	if _rd == null or _cleaned_up:
		return
	var tf := RDTextureFormat.new()
	tf.width = ATLAS_PAGE_SIZE
	tf.height = ATLAS_PAGE_SIZE
	tf.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	tf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	var t0: RID = _rd.texture_create(tf, RDTextureView.new())
	var t1: RID = _rd.texture_create(tf, RDTextureView.new())
	_rd.texture_clear(t0, Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)
	_rd.texture_clear(t1, Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)
	page["tex0_rd"] = t0
	page["tex1_rd"] = t1
	(page["tex0"] as Texture2DRD).texture_rd_rid = t0
	(page["tex1"] as Texture2DRD).texture_rd_rid = t1


func get_shadow_mask_texture() -> Texture2DRD:
	if _shadow_mask_wrapper == null:
		_shadow_mask_wrapper = Texture2DRD.new()
	return _shadow_mask_wrapper


func queue_impostor_bake(job: Dictionary) -> void:
	if not is_rd_available():
		return
	_pending_impostor_jobs.append(job)


## Register a mutable RGBA8 Texture3DRD handle for Copy-on-First-Carve destructible volumes.
## Texture creation & upload run strictly inside `_execute_batch_rt()` BEFORE Carve & Bake (0 race!).
func register_destructible_volume(dims: Vector3i, init_rgba8_bytes: PackedByteArray) -> Dictionary:
	var st := {
		"tex3d_rd": RID(),
		"wrapper": Texture3DRD.new(),
		"dims": dims,
		"pending_init_bytes": init_rgba8_bytes,
		"freed": false,
	}
	_destr_volumes.append(st)
	_rt_owned_rids["destr_volumes"] = _destr_volumes
	return st


func free_destructible_volume(st: Dictionary) -> void:
	if st.is_empty() or bool(st.get("freed", false)):
		return
	st["freed"] = true
	var wrap = st.get("wrapper", null)
	if wrap is Texture3DRD:
		(wrap as Texture3DRD).texture_rd_rid = RID()
	if is_rd_available() and not _cleaned_up:
		RenderingServer.call_on_render_thread(_free_single_destr_rt.bind(_rd, st))


static func _free_single_destr_rt(rd: RenderingDevice, st: Dictionary) -> void:
	if rd == null:
		return
	var r = st.get("tex3d_rd", RID())
	if (r is RID) and (r as RID).is_valid() and rd.texture_is_valid(r as RID):
		rd.free_rid(r as RID)
	st["tex3d_rd"] = RID()


## Queue a separable RGBA8 brick carve sub-box (`<= 32^3`) to execute STRICTLY BEFORE Bake in `_execute_batch_rt()`!
func queue_brick_carve(job: Dictionary) -> void:
	if not is_rd_available():
		return
	_pending_carve_jobs.append(job)


## Diagnostic synchronous readback of a destructible RGBA8 Texture3DRD (call strictly inside Gate tests!).
func read_destructible_grid_diagnostic_sync(st: Dictionary) -> PackedByteArray:
	if not is_rd_available() or _cleaned_up or st.is_empty():
		return PackedByteArray()
	var box := {"bytes": PackedByteArray()}
	RenderingServer.call_on_render_thread(_read_destr_grid_rt.bind(st, box))
	RenderingServer.force_sync()
	return box["bytes"]


func _read_destr_grid_rt(st: Dictionary, box: Dictionary) -> void:
	if _rd == null or _cleaned_up:
		return
	var r: RID = st.get("tex3d_rd", RID())
	if r.is_valid() and _rd.texture_is_valid(r):
		box["bytes"] = _rd.texture_get_data(r, 0)


func queue_shadow_bake(job: Dictionary) -> void:
	if not is_rd_available():
		return
	_pending_shadow_jobs.append(job)


func queue_shadow_compose(shadow_w: int, shadow_h: int, uv_xform: Vector4, quad_floats: PackedFloat32Array, quad_count: int) -> void:
	if not is_rd_available():
		return
	_pending_shadow_compose = {
		"w": shadow_w,
		"h": shadow_h,
		"uv_xform": uv_xform,
		"floats": quad_floats,
		"count": quad_count,
	}


## Flush all queued RD Compute bakes & unified RG16F Shadow Mask composition on Godot's render thread.
func flush_render_thread() -> void:
	if not is_rd_available():
		_pending_carve_jobs.clear()
		_pending_impostor_jobs.clear()
		_pending_shadow_jobs.clear()
		_pending_shadow_compose.clear()
		_last_baker_gpu_ms = 0.0
		return
	if _pending_carve_jobs.is_empty() and _pending_impostor_jobs.is_empty() and _pending_shadow_jobs.is_empty() and _pending_shadow_compose.is_empty():
		# Zero stale timer when baker/shadow compose sleeps (e.g. 9/9 Strategic Zoom!)
		_last_baker_gpu_ms = 0.0
		return
	var carve_jobs: Array[Dictionary] = _pending_carve_jobs.duplicate()
	var imp_jobs: Array[Dictionary] = _pending_impostor_jobs.duplicate()
	var shd_jobs: Array[Dictionary] = _pending_shadow_jobs.duplicate()
	var comp_job: Dictionary = _pending_shadow_compose.duplicate()
	_pending_carve_jobs.clear()
	_pending_impostor_jobs.clear()
	_pending_shadow_jobs.clear()
	_pending_shadow_compose.clear()
	RenderingServer.call_on_render_thread(_execute_batch_rt.bind(carve_jobs, imp_jobs, shd_jobs, comp_job, gpu_profiling_enabled))


func _ensure_destr_tex3d_rt(st: Dictionary) -> RID:
	if st.is_empty() or bool(st.get("freed", false)):
		return RID()
	var cur: RID = st.get("tex3d_rd", RID())
	if cur.is_valid() and _rd.texture_is_valid(cur):
		return cur
	var dims: Vector3i = st["dims"]
	var init_b: PackedByteArray = st.get("pending_init_bytes", PackedByteArray())
	var tf := RDTextureFormat.new()
	tf.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	tf.width = dims.x
	tf.height = dims.y
	tf.depth = dims.z
	tf.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	tf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	var data_arr: Array[PackedByteArray] = []
	if init_b.size() == dims.x * dims.y * dims.z * 4:
		data_arr.append(init_b)
	cur = _rd.texture_create(tf, RDTextureView.new(), data_arr)
	st["tex3d_rd"] = cur
	st["pending_init_bytes"] = PackedByteArray()
	var wrap = st.get("wrapper", null)
	if wrap is Texture3DRD:
		(wrap as Texture3DRD).texture_rd_rid = cur
	return cur


func _execute_batch_rt(carve_jobs: Array[Dictionary], imp_jobs: Array[Dictionary], shd_jobs: Array[Dictionary], comp_job: Dictionary, profile_gpu: bool) -> void:
	if _rd == null or _cleaned_up:
		return
	if profile_gpu:
		_last_baker_gpu_ms = read_named_timestamp_delta_ms(_rd, "vs_baker_begin", "vs_baker_end")
		_rd.capture_timestamp("vs_baker_begin")
	# Drain any previously resized textures now that prior frame draws have completed
	if not _deferred_free_rids.is_empty():
		for old_r in _deferred_free_rids:
			if old_r.is_valid() and _rd.texture_is_valid(old_r):
				_rd.free_rid(old_r)
		_deferred_free_rids.clear()

	# 0. STRICTLY BEFORE BAKE: Create/Carve mutable RGBA8 Texture3DRD volumes (4-pass separable L-inf, 0 shared mem!)
	if _pip_brick_carve.is_valid() and _carve_scratch_a.is_valid() and _carve_scratch_b.is_valid() and not carve_jobs.is_empty():
		for cjob in carve_jobs:
			var dst_state: Dictionary = cjob.get("destr_tex_state", {})
			var g_rd: RID = _ensure_destr_tex3d_rt(dst_state)
			if not g_rd.is_valid() or not _rd.texture_is_valid(g_rd):
				continue
			if bool(cjob.get("init_only", false)):
				continue
			var b_min: Vector3i = cjob["box_min"]
			var b_size: Vector3i = cjob["box_size"]
			var dims: Vector3i = cjob["grid_size"]
			var op_mode: int = int(cjob.get("op_mode", 0))
			var fz_off: int = int(cjob.get("frame_z_offset", 0))
			var sa: Vector4 = cjob.get("shape_a", Vector4.ZERO)
			var sb: Vector4 = cjob.get("shape_b", Vector4.ZERO)

			var uc0 := RDUniform.new(); uc0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; uc0.binding = 0; uc0.add_id(g_rd)
			var uc1 := RDUniform.new(); uc1.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; uc1.binding = 1; uc1.add_id(_carve_scratch_a)
			var uc2 := RDUniform.new(); uc2.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; uc2.binding = 2; uc2.add_id(_carve_scratch_b)
			var uset_c: RID = _rd.uniform_set_create([uc0, uc1, uc2], _shd_brick_carve, 0)
			if not uset_c.is_valid():
				continue

			var hx: int = b_size.x + 2
			var hy: int = b_size.y + 2
			var hz: int = b_size.z + 2
			var gx_h: int = int(ceil(float(hx) / 4.0))
			var gy_h: int = int(ceil(float(hy) / 4.0))
			var gz_h: int = int(ceil(float(hz) / 4.0))
			var gx_b: int = int(ceil(float(b_size.x) / 4.0))
			var gy_b: int = int(ceil(float(b_size.y) / 4.0))
			var gz_b: int = int(ceil(float(b_size.z) / 4.0))

			for pass_i in range(4):
				var sp_c := StreamPeerBuffer.new()
				sp_c.put_32(b_min.x); sp_c.put_32(b_min.y); sp_c.put_32(b_min.z); sp_c.put_32(pass_i)
				sp_c.put_32(b_size.x); sp_c.put_32(b_size.y); sp_c.put_32(b_size.z); sp_c.put_32(op_mode)
				sp_c.put_32(dims.x); sp_c.put_32(dims.y); sp_c.put_32(dims.z); sp_c.put_32(fz_off)
				sp_c.put_float(sa.x); sp_c.put_float(sa.y); sp_c.put_float(sa.z); sp_c.put_float(sa.w)
				sp_c.put_float(sb.x); sp_c.put_float(sb.y); sp_c.put_float(sb.z); sp_c.put_float(sb.w)
				var pc_c: PackedByteArray = sp_c.data_array
				var cl_c: int = _rd.compute_list_begin()
				_rd.compute_list_bind_compute_pipeline(cl_c, _pip_brick_carve)
				_rd.compute_list_bind_uniform_set(cl_c, uset_c, 0)
				_rd.compute_list_set_push_constant(cl_c, pc_c, pc_c.size())
				if pass_i < 3:
					_rd.compute_list_dispatch(cl_c, gx_h, gy_h, gz_h)
				else:
					_rd.compute_list_dispatch(cl_c, gx_b, gy_b, gz_b)
				_rd.compute_list_end()

			if _rd.uniform_set_is_valid(uset_c):
				_rd.free_rid(uset_c)

	# 1. Bake dirty 2×RGBA8 Impostor cells
	if _pip_bake_imp.is_valid() and not imp_jobs.is_empty():
		for job in imp_jobs:
			var page: Dictionary = job["page"]
			var t0_rd: RID = page["tex0_rd"]
			var t1_rd: RID = page["tex1_rd"]
			if not t0_rd.is_valid() or not t1_rd.is_valid() or not _rd.texture_is_valid(t0_rd) or not _rd.texture_is_valid(t1_rd):
				continue
			var grid_rd: RID
			if job.has("destr_tex_state"):
				grid_rd = _ensure_destr_tex3d_rt(job["destr_tex_state"])
			else:
				grid_rd = RenderingServer.texture_get_rd_texture(job["grid_tex3d_rid"])
			var s0_rd: RID = RenderingServer.texture_get_rd_texture(job["skin0_rid"])
			var s1_rd: RID = RenderingServer.texture_get_rd_texture(job["skin1_rid"])
			if not grid_rd.is_valid() or not s0_rd.is_valid() or not s1_rd.is_valid():
				continue
			if not _rd.texture_is_valid(grid_rd) or not _rd.texture_is_valid(s0_rd) or not _rd.texture_is_valid(s1_rd):
				continue

			var u0 := RDUniform.new(); u0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; u0.binding = 0; u0.add_id(_nearest_sampler); u0.add_id(grid_rd)
			var u1 := RDUniform.new(); u1.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; u1.binding = 1; u1.add_id(_nearest_sampler); u1.add_id(s0_rd)
			var u2 := RDUniform.new(); u2.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; u2.binding = 2; u2.add_id(_nearest_sampler); u2.add_id(s1_rd)
			var u3 := RDUniform.new(); u3.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; u3.binding = 3; u3.add_id(t0_rd)
			var u4 := RDUniform.new(); u4.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; u4.binding = 4; u4.add_id(t1_rd)
			var uset: RID = _rd.uniform_set_create([u0, u1, u2, u3, u4], _shd_bake_imp, 0)
			if not uset.is_valid():
				continue

			var pc_bytes: PackedByteArray = _pack_impostor_pc(job)
			var gx: int = int(ceil(float(int(job["cell_w"]) + 2) / 8.0))
			var gy: int = int(ceil(float(int(job["cell_h"]) + 2) / 8.0))
			var cl: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl, _pip_bake_imp)
			_rd.compute_list_bind_uniform_set(cl, uset, 0)
			_rd.compute_list_set_push_constant(cl, pc_bytes, pc_bytes.size())
			_rd.compute_list_dispatch(cl, gx, gy, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset):
				_rd.free_rid(uset)

	# 2. Bake dirty Sun-Relative R8 Surface-Voxel Shadow Atlas cells
	if _pip_bake_shd.is_valid() and _shadow_atlas_rd.is_valid() and _rd.texture_is_valid(_shadow_atlas_rd) and not shd_jobs.is_empty():
		for job in shd_jobs:
			var grid_rd: RID
			if job.has("destr_tex_state"):
				grid_rd = _ensure_destr_tex3d_rt(job["destr_tex_state"])
			else:
				grid_rd = RenderingServer.texture_get_rd_texture(job["grid_tex3d_rid"])
			if not grid_rd.is_valid() or not _rd.texture_is_valid(grid_rd):
				continue
			var u0 := RDUniform.new(); u0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; u0.binding = 0; u0.add_id(_nearest_sampler); u0.add_id(grid_rd)
			var u1 := RDUniform.new(); u1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; u1.binding = 1; u1.add_id(_shadow_atlas_rd)
			var uset: RID = _rd.uniform_set_create([u0, u1], _shd_bake_shd, 0)
			if not uset.is_valid():
				continue

			var pc_bytes: PackedByteArray = _pack_shadow_bake_pc(job)
			var gx: int = int(ceil(float(int(job["cell_w"]) + 2) / 8.0))
			var gy: int = int(ceil(float(int(job["cell_h"]) + 2) / 8.0))
			var cl: int = _rd.compute_list_begin()
			_rd.compute_list_bind_compute_pipeline(cl, _pip_bake_shd)
			_rd.compute_list_bind_uniform_set(cl, uset, 0)
			_rd.compute_list_set_push_constant(cl, pc_bytes, pc_bytes.size())
			_rd.compute_list_dispatch(cl, gx, gy, 1)
			_rd.compute_list_end()
			if _rd.uniform_set_is_valid(uset):
				_rd.free_rid(uset)

	# 3. Composite Unified RG16F Shadow Mask
	if _pip_compose_shd.is_valid() and _shadow_atlas_rd.is_valid() and _rd.texture_is_valid(_shadow_atlas_rd) and not comp_job.is_empty():
		var sw: int = maxi(8, int(comp_job["w"]))
		var sh: int = maxi(8, int(comp_job["h"]))
		_ensure_shadow_mask_rt(sw, sh)
		var q_floats: PackedFloat32Array = comp_job["floats"]
		var q_count: int = int(comp_job["count"])
		var byte_data: PackedByteArray = q_floats.to_byte_array() if q_count > 0 else PackedByteArray()
		if byte_data.size() < 48:
			byte_data.resize(48) # Minimum 1 dummy struct so SSBO binding is always valid
		_ensure_shadow_ssbo_rt(byte_data)

		var u0 := RDUniform.new(); u0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; u0.binding = 0; u0.add_id(_nearest_sampler); u0.add_id(_shadow_atlas_rd)
		var u1 := RDUniform.new(); u1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; u1.binding = 1; u1.add_id(_shadow_mask_rd)
		var u2 := RDUniform.new(); u2.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; u2.binding = 2; u2.add_id(_shadow_quad_ssbo)
		var uset: RID = _rd.uniform_set_create([u0, u1, u2], _shd_compose_shd, 0)
		if not uset.is_valid():
			return

		var uvx: Vector4 = comp_job["uv_xform"]
		var sp := StreamPeerBuffer.new()
		sp.put_32(sw); sp.put_32(sh); sp.put_32(q_count); sp.put_32(0)
		sp.put_float(uvx.x); sp.put_float(uvx.y); sp.put_float(uvx.z); sp.put_float(uvx.w)
		var pc_bytes: PackedByteArray = sp.data_array

		var gx: int = int(ceil(float(sw) / 16.0))
		var gy: int = int(ceil(float(sh) / 16.0))
		var cl: int = _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(cl, _pip_compose_shd)
		_rd.compute_list_bind_uniform_set(cl, uset, 0)
		_rd.compute_list_set_push_constant(cl, pc_bytes, pc_bytes.size())
		_rd.compute_list_dispatch(cl, gx, gy, 1)
		_rd.compute_list_end()
		if _rd.uniform_set_is_valid(uset):
			_rd.free_rid(uset)

	if profile_gpu:
		_rd.capture_timestamp("vs_baker_end")


func _ensure_shadow_mask_rt(sw: int, sh: int) -> void:
	if _shadow_mask_rd.is_valid() and _shadow_mask_w == sw and _shadow_mask_h == sh:
		return
	var old_rd: RID = _shadow_mask_rd
	var tf := RDTextureFormat.new()
	tf.width = sw
	tf.height = sh
	tf.format = RenderingDevice.DATA_FORMAT_R16G16_SFLOAT
	tf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	_shadow_mask_rd = _rd.texture_create(tf, RDTextureView.new())
	_rt_owned_rids["shadow_mask"] = _shadow_mask_rd
	_shadow_mask_w = sw
	_shadow_mask_h = sh
	if _shadow_mask_wrapper == null:
		_shadow_mask_wrapper = Texture2DRD.new()
	# Swap Texture2DRD to new valid RID BEFORE deferring free of old RID!
	_shadow_mask_wrapper.texture_rd_rid = _shadow_mask_rd
	if old_rd.is_valid():
		_deferred_free_rids.append(old_rd)
		_rt_owned_rids["deferred"] = _deferred_free_rids


func _ensure_shadow_ssbo_rt(byte_data: PackedByteArray) -> void:
	if _shadow_quad_ssbo.is_valid() and byte_data.size() <= _shadow_quad_cap:
		_rd.buffer_update(_shadow_quad_ssbo, 0, byte_data.size(), byte_data)
		return
	if _shadow_quad_ssbo.is_valid():
		_rd.free_rid(_shadow_quad_ssbo)
	var cap: int = maxi(byte_data.size(), 4096 * 48)
	var init_buf := PackedByteArray()
	init_buf.resize(cap)
	_shadow_quad_ssbo = _rd.storage_buffer_create(cap, init_buf)
	_rt_owned_rids["shadow_ssbo"] = _shadow_quad_ssbo
	_shadow_quad_cap = cap
	_rd.buffer_update(_shadow_quad_ssbo, 0, byte_data.size(), byte_data)


static func _pack_impostor_pc(job: Dictionary) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	var gs: Vector3i = job["grid_size"]
	var piv: Vector3 = job["pivot_xyz"]
	var mode_z: int = (int(job["grid_mode"]) & 1) | (int(job.get("frame_z_offset", 0)) << 1)
	sp.put_32(int(job["slot_x"])); sp.put_32(int(job["slot_y"])); sp.put_32(int(job["cell_w"])); sp.put_32(int(job["cell_h"]))
	sp.put_32(gs.x); sp.put_32(gs.y); sp.put_32(gs.z); sp.put_32(mode_z)
	sp.put_float(piv.x); sp.put_float(piv.y); sp.put_float(piv.z); sp.put_float(float(job["canonical_dz"]))
	sp.put_float(float(job["center_x"])); sp.put_float(float(job["center_y"])); sp.put_float(float(job["z_min_local"])); sp.put_float(float(job["elev_rad"]))
	var intr: Color = job.get("interior_rgb", Color(0.28, 0.30, 0.33, 1.0))
	sp.put_float(float(job["rel_yaw_rad"])); sp.put_float(intr.r); sp.put_float(intr.g); sp.put_float(intr.b)
	return sp.data_array


static func _pack_shadow_bake_pc(job: Dictionary) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	var gs: Vector3i = job["grid_size"]
	var piv: Vector3 = job["pivot_xyz"]
	var mode_z: int = (int(job["grid_mode"]) & 1) | (int(job.get("frame_z_offset", 0)) << 1)
	sp.put_32(int(job["slot_x"])); sp.put_32(int(job["slot_y"])); sp.put_32(int(job["cell_w"])); sp.put_32(int(job["cell_h"]))
	sp.put_32(gs.x); sp.put_32(gs.y); sp.put_32(gs.z); sp.put_32(mode_z)
	sp.put_float(piv.x); sp.put_float(piv.y); sp.put_float(piv.z); sp.put_float(float(job["canonical_dz"]))
	sp.put_float(float(job["center_x"])); sp.put_float(float(job["center_y"])); sp.put_float(float(job["sun_rel_yaw_rad"])); sp.put_float(float(job["sun_elev_rad"]))
	return sp.data_array


## Safe diagnostic readback of the RG16F Shadow+ContactAO mask (call strictly OUTSIDE GPU benchmark frames!).
func read_shadow_mask_diagnostic_sync() -> Image:
	if not is_rd_available() or _cleaned_up:
		return null
	var box := {"bytes": PackedByteArray(), "w": 0, "h": 0}
	RenderingServer.call_on_render_thread(_read_shadow_mask_rt.bind(box))
	# Ensure render thread executes the readback before returning
	RenderingServer.force_sync()
	var raw: PackedByteArray = box["bytes"]
	var w: int = int(box["w"])
	var h: int = int(box["h"])
	if w <= 0 or h <= 0 or raw.size() < w * h * 4:
		return null
	return Image.create_from_data(w, h, false, Image.FORMAT_RGH, raw)


func _read_shadow_mask_rt(box: Dictionary) -> void:
	if _rd == null or _cleaned_up or not _shadow_mask_rd.is_valid() or not _rd.texture_is_valid(_shadow_mask_rd):
		return
	box["w"] = _shadow_mask_w
	box["h"] = _shadow_mask_h
	box["bytes"] = _rd.texture_get_data(_shadow_mask_rd, 0)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null and not _cleaned_up:
		_cleaned_up = true
		_rt_owned_rids["pages"] = _impostor_pages
		_rt_owned_rids["destr_volumes"] = _destr_volumes
		_rt_owned_rids["deferred"] = _deferred_free_rids
		RenderingServer.call_on_render_thread(_free_owned_state_rt.bind(_rd, _rt_owned_rids))


func cleanup() -> void:
	if not is_rd_available() or _cleaned_up:
		return
	_cleaned_up = true
	_pending_carve_jobs.clear()
	_pending_impostor_jobs.clear()
	_pending_shadow_jobs.clear()
	_pending_shadow_compose.clear()
	if _shadow_mask_wrapper != null:
		_shadow_mask_wrapper.texture_rd_rid = RID()
	if _shadow_atlas_wrapper != null:
		_shadow_atlas_wrapper.texture_rd_rid = RID()
	for page in _impostor_pages:
		(page["tex0"] as Texture2DRD).texture_rd_rid = RID()
		(page["tex1"] as Texture2DRD).texture_rd_rid = RID()
	for dv in _destr_volumes:
		var w = dv.get("wrapper", null)
		if w is Texture3DRD:
			(w as Texture3DRD).texture_rd_rid = RID()
		dv["freed"] = true
	_rt_owned_rids["pages"] = _impostor_pages
	_rt_owned_rids["destr_volumes"] = _destr_volumes
	_rt_owned_rids["deferred"] = _deferred_free_rids
	_pip_bake_imp = RID(); _shd_bake_imp = RID()
	_pip_bake_shd = RID(); _shd_bake_shd = RID()
	_pip_compose_shd = RID(); _shd_compose_shd = RID()
	_pip_brick_carve = RID(); _shd_brick_carve = RID()
	_carve_scratch_a = RID(); _carve_scratch_b = RID()
	_nearest_sampler = RID(); _shadow_atlas_rd = RID()
	_shadow_mask_rd = RID(); _shadow_quad_ssbo = RID()
	# Static FIFO render-thread cleanup: safe even when triggered from NOTIFICATION_PREDELETE!
	RenderingServer.call_on_render_thread(_free_owned_state_rt.bind(_rd, _rt_owned_rids))


static func _free_owned_state_rt(rd: RenderingDevice, state: Dictionary) -> void:
	if rd == null:
		return
	var rids: Array[RID] = []
	for r in (state.get("fixed", []) as Array):
		if r is RID:
			rids.append(r as RID)
	var sm = state.get("shadow_mask", RID())
	if sm is RID:
		rids.append(sm as RID)
	var ss = state.get("shadow_ssbo", RID())
	if ss is RID:
		rids.append(ss as RID)
	for old_r in (state.get("deferred", []) as Array):
		if old_r is RID:
			rids.append(old_r as RID)
	for page in (state.get("pages", []) as Array):
		if page is Dictionary:
			var t0 = page.get("tex0_rd", RID())
			var t1 = page.get("tex1_rd", RID())
			if t0 is RID: rids.append(t0 as RID)
			if t1 is RID: rids.append(t1 as RID)
			page["tex0_rd"] = RID()
			page["tex1_rd"] = RID()
	for dv in (state.get("destr_volumes", []) as Array):
		if dv is Dictionary:
			var t3 = dv.get("tex3d_rd", RID())
			if t3 is RID: rids.append(t3 as RID)
			dv["tex3d_rd"] = RID()
	state["fixed"] = []
	state["shadow_mask"] = RID()
	state["shadow_ssbo"] = RID()
	(state.get("deferred", []) as Array).clear()
	(state.get("pages", []) as Array).clear()
	(state.get("destr_volumes", []) as Array).clear()
	for rid in rids:
		if rid.is_valid():
			rd.free_rid(rid)
