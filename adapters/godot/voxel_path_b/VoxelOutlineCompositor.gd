@tool
class_name VoxelOutlineCompositor
extends CompositorEffect

## VoxelStack Studio v1.0 — Godot 4.3+ CompositorEffect for 1-DC EntityID + Depth Outline (Gate V7)
##
## Runs inside the Low-Res 1:1 Art-Pixel SubViewport after opaque/transparent passes, reading
## the paired Low-Res EntityID SubViewport texture (`entity_id_texture`) so every unit gets:
## - Full Z=0 ground contact outline
## - 0 seam lines between articulated parts of the same unit
## - 0 interior stepped-building lines
## - Bright green highlight on selected units (7-bit slot 1..127 + bit 7 = 128 select flag)
## - Depth-directed separation (`buffers.get_depth_layer`) never eats front units or selected halos!

@export_range(0, 2, 1) var outline_mode: int = 1 # 0=Off, 1=4-neighbor, 2=8-neighbor
@export var outline_color: Color = Color(0.05, 0.06, 0.09, 0.88)
@export var select_color: Color = Color(0.20, 0.94, 0.44, 0.95)

var entity_id_texture: ViewportTexture = null
var entity_fx_texture: Texture2D = null

var _rd: RenderingDevice = null
var _shader_rid: RID = RID()
var _pipeline_rid: RID = RID()
var _sampler_rid: RID = RID()
var _dummy_fx_rd: RID = RID()
var _initialized: bool = false


func _init() -> void:
	# POST_OPAQUE: all 7 world shaders (terrain, water, grass, impostors, OBB, particles) are Opaque,
	# while transparent VFX & strategic icons render AFTER outlines with full opaque DEPTH testing!
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_OPAQUE
	_rd = RenderingServer.get_rendering_device()
	if _rd != null:
		RenderingServer.call_on_render_thread(_init_compute)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null:
		var rids: Array[RID] = [_pipeline_rid, _shader_rid, _sampler_rid, _dummy_fx_rd]
		_shader_rid = RID()
		_pipeline_rid = RID()
		_sampler_rid = RID()
		_dummy_fx_rd = RID()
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

	var dtf := RDTextureFormat.new()
	dtf.width = 1
	dtf.height = 1
	dtf.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	dtf.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	_dummy_fx_rd = _rd.texture_create(dtf, RDTextureView.new(), [PackedByteArray([0, 0, 0, 0])])
	_initialized = true


func _render_callback(p_effect_callback_type: int, p_render_data: RenderData) -> void:
	if p_effect_callback_type != EFFECT_CALLBACK_TYPE_POST_OPAQUE:
		return
	if _rd == null or not _initialized or not _pipeline_rid.is_valid() or outline_mode <= 0:
		return
	if entity_id_texture == null:
		return

	var eid_rd: RID = RenderingServer.texture_get_rd_texture(entity_id_texture.get_rid())
	if not eid_rd.is_valid():
		return
	var fx_rd: RID = _dummy_fx_rd
	if entity_fx_texture != null:
		var cand_fx: RID = RenderingServer.texture_get_rd_texture(entity_fx_texture.get_rid())
		if cand_fx.is_valid():
			fx_rd = cand_fx
	if not fx_rd.is_valid():
		return

	var buffers: RenderSceneBuffersRD = p_render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return

	var sz: Vector2i = buffers.get_internal_size()
	if sz.x <= 0 or sz.y <= 0:
		return

	var view_count: int = buffers.get_view_count()
	var is_rev_z: int = 1 if RenderingServer.get_current_rendering_method().to_lower() != "gl_compatibility" else 0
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

		var uset: RID = _rd.uniform_set_create([u0, u1, u2, u3], _shader_rid, 0)

		var sp := StreamPeerBuffer.new()
		sp.put_32(sz.x); sp.put_32(sz.y); sp.put_32(outline_mode); sp.put_32(is_rev_z)
		sp.put_float(outline_color.r); sp.put_float(outline_color.g); sp.put_float(outline_color.b); sp.put_float(outline_color.a)
		sp.put_float(select_color.r); sp.put_float(select_color.g); sp.put_float(select_color.b); sp.put_float(select_color.a)
		var pc_bytes: PackedByteArray = sp.data_array

		var gx: int = int(ceil(float(sz.x) / 8.0))
		var gy: int = int(ceil(float(sz.y) / 8.0))
		var cl: int = _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(cl, _pipeline_rid)
		_rd.compute_list_bind_uniform_set(cl, uset, 0)
		_rd.compute_list_set_push_constant(cl, pc_bytes, pc_bytes.size())
		_rd.compute_list_dispatch(cl, gx, gy, 1)
		_rd.compute_list_end()
		_rd.free_rid(uset)
