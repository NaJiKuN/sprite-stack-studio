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

@export_range(256, 4096, 64) var max_viewport_dim: int = 2048
@export var enable_frustum_culling: bool = true
@export_range(0.0, 512.0, 8.0) var cull_margin_px: float = 128.0
@export var zoom_adaptive_z_stride: bool = true
@export_range(0, 2048, 32) var y_band_height: int = 0

var _batch_viewport: SubViewport = null
var _batch_vp_root: Node2D = null
var _batch_sprite: Sprite2D = null
var _batch_shadow_group: CanvasGroup = null
var _outline_shader: Shader = null
var _fast_shader: Shader = null
var _outline_material: ShaderMaterial = null
var _empty_tex: ImageTexture = null

var _eff_scale: float = 2.0
var _last_snapped_origin: Vector2 = Vector2.ZERO
var _bound_units: Dictionary = {}
var _swarm_batches: Dictionary = {}
var _point_light_count: int = 0
var _point_light_pos_rad: PackedVector4Array = PackedVector4Array()
var _point_light_col_int: PackedVector4Array = PackedVector4Array()


func _init() -> void:
	_point_light_pos_rad.resize(16)
	_point_light_pos_rad.fill(Vector4.ZERO)
	_point_light_col_int.resize(16)
	_point_light_col_int.fill(Vector4.ZERO)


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
			child.set_external_batch_targets(RID(), RID(), 1.0, false)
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
	return chosen if chosen > 0.0 else default_pixel_scale


func _sync_child_batch_binding(node: Node) -> void:
	if not (node is _SpriteStack2D):
		return
	node.call("set_unified_point_lights", _point_light_count, _point_light_pos_rad, _point_light_col_int)
	if _batch_vp_root == null or _batch_shadow_group == null:
		return
	var unit := node as Node2D
	var key: int = unit.get_instance_id()
	if bool(unit.get("use_shared_outline_batch")):
		_eff_scale = _compute_base_eff_scale()
		_bound_units[key] = unit
		var enc: bool = _should_encode_batch_id()
		var uid: int = _assign_spatial_unit_id_5b(unit.global_position) if enc else 0
		unit.call("set_batch_id_encoding", enc, uid)
		unit.set_external_batch_targets(
			_batch_vp_root.get_canvas_item(),
			_batch_shadow_group.get_canvas_item(),
			_eff_scale,
			true
		)
	elif _bound_units.has(key):
		_bound_units.erase(key)
		unit.call("set_batch_id_encoding", false, 0)
		unit.set_external_batch_targets(RID(), RID(), 1.0, true)


func _on_child_entered_tree(node: Node) -> void:
	_sync_child_batch_binding(node)


func _on_child_exiting_tree(node: Node) -> void:
	if node is _SpriteStack2D:
		_bound_units.erase(node.get_instance_id())
		node.call("set_batch_id_encoding", false, 0)
		node.set_external_batch_targets(RID(), RID(), 1.0, false)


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
			RenderingServer.canvas_item_set_visible(st_rid, vis)
			RenderingServer.canvas_item_set_transform(
				st_rid,
				Transform2D(0.0, (unit.global_position - snapped_origin) / eff_scale)
			)
		var sh_rid: RID = unit.get("_shadow_root_rid")
		if sh_rid.is_valid():
			RenderingServer.canvas_item_set_visible(sh_rid, vis and bool(unit.get("_has_active_shadow")))
			RenderingServer.canvas_item_set_transform(
				sh_rid,
				Transform2D(0.0, unit.global_position - sh_group_gpos)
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

	var bounds: Dictionary = _SpriteStack2D.compute_quad_bounds_for_part(
		int(p["slice_w"]),
		int(p["slice_h"]),
		p["pivot_xy"],
		Vector2.ZERO,
		1.0,
		squash_y,
		z0_e,
		z1_e,
		native_eff_step,
		world_dz_per_slice,
		1.0,
		k_x,
		k_y
	)
	var main_mesh: ArrayMesh = _make_quad_array_mesh(bounds["main_rect"])
	var shadow_mesh: ArrayMesh = _make_quad_array_mesh(bounds["shadow_rect"])

	var main_mat: ShaderMaterial = (p["fast_material"] as ShaderMaterial).duplicate() as ShaderMaterial
	var shadow_mat: ShaderMaterial = (p["fast_shadow_material"] as ShaderMaterial).duplicate() as ShaderMaterial
	var enc_id: bool = _should_encode_batch_id()
	for fm in [main_mat, shadow_mat]:
		fm.set_shader_parameter("is_multimesh_swarm", true)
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
	main_mat.set_shader_parameter("unit_id_5b", 1 if enc_id else 0)
	main_mat.set_shader_parameter("u_point_light_count", _point_light_count)
	main_mat.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
	main_mat.set_shader_parameter("u_point_light_col_int", _point_light_col_int)
	shadow_mat.set_shader_parameter("shadow_only_pass", true)
	shadow_mat.set_shader_parameter("encode_batch_id_alpha", false)
	shadow_mat.set_shader_parameter("unit_id_5b", 0)

	# Keep strong refs to textures/LUT so freeing loader cannot drop them
	var tex_refs: Array = [p["color_tex"], p["normal_tex"], p["emissive_tex"], p["team_tex"], p["slice_lut_tex"]]
	var ps: float = loader.pixel_scale
	loader.free()

	_swarm_batches[swarm_key] = {
		"main_mesh": main_mesh,
		"shadow_mesh": shadow_mesh,
		"main_material": main_mat,
		"shadow_material": shadow_mat,
		"tex_refs": tex_refs,
		"bands": {},
		"pixel_scale": ps,
		"bounds": bounds,
		"squash_y": squash_y,
		"sh_pad": float(bounds["sh_pad"]),
		"cast_shadow": bool(config.get("cast_shadow", true)),
	}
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
		if raw_inst is Vector2:
			pos = raw_inst
		elif typeof(raw_inst) == TYPE_DICTIONARY:
			var d: Dictionary = raw_inst
			pos = d.get("pos", Vector2.ZERO)
			var c: Color = d.get("team_rgb", Color(0.18, 0.77, 0.84, 1.0))
			use_team = bool(d.get("use_team", false))
			team_rgb = Color(c.r, c.g, c.b, 1.0 if use_team else 0.0)
			if d.has("pixel_scale"):
				inst_ps = clampf(float(d["pixel_scale"]), 1.0, 8.0)
		var band_idx: int = 0 if y_band_height <= 0 else int(floor(pos.y / float(y_band_height)))
		if not grouped.has(band_idx):
			grouped[band_idx] = []
		(grouped[band_idx] as Array).append({"pos": pos, "color": team_rgb, "pixel_scale": inst_ps})

	var bands: Dictionary = batch["bands"]
	var stale_keys: Array = []
	for bk in bands.keys():
		if not grouped.has(bk):
			stale_keys.append(bk)
	for bk in stale_keys:
		_free_swarm_band(bands[bk], not is_inside_tree())
		bands.erase(bk)

	var cast_sh: bool = bool(batch.get("cast_shadow", true))
	var main_mesh: ArrayMesh = batch["main_mesh"]
	var shadow_mesh: ArrayMesh = batch["shadow_mesh"]
	var main_mat: ShaderMaterial = batch["main_material"]
	var shadow_mat: ShaderMaterial = batch["shadow_material"]
	var sh_group_gpos: Vector2 = _batch_shadow_group.global_position if is_inside_tree() else _batch_shadow_group.position
	var eff_scale: float = maxf(0.05, _eff_scale)

	for bk in grouped.keys():
		var band_idx: int = int(bk)
		var list: Array = grouped[bk]
		var band_origin_world := Vector2.ZERO if y_band_height <= 0 else Vector2(0.0, float(band_idx * y_band_height))
		var band: Dictionary = bands.get(bk, {})
		if band.is_empty():
			var mmi_main := MultiMeshInstance2D.new()
			mmi_main.name = "_SwarmMain_%s_%d" % [swarm_key, band_idx]
			mmi_main.material = main_mat
			mmi_main.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
			mmi_main.z_index = -1 if y_band_height <= 0 else 0
			var mm_main := MultiMesh.new()
			mm_main.transform_format = MultiMesh.TRANSFORM_2D
			mm_main.use_colors = true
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
				mm_sh.mesh = shadow_mesh
				mmi_shadow.multimesh = mm_sh
				_batch_shadow_group.add_child(mmi_shadow)

			band = {"mmi_main": mmi_main, "mmi_shadow": mmi_shadow, "band_origin": band_origin_world, "count": 0}
			bands[bk] = band

		var mmi_m: MultiMeshInstance2D = band["mmi_main"]
		var mmi_s: MultiMeshInstance2D = band.get("mmi_shadow", null)
		var mm_m: MultiMesh = mmi_m.multimesh
		var cnt: int = list.size()
		mm_m.instance_count = cnt
		var mm_s: MultiMesh = mmi_s.multimesh if mmi_s != null else null
		if mm_s != null:
			mm_s.instance_count = cnt
		for i in range(cnt):
			var item: Dictionary = list[i]
			var inst_world_pos: Vector2 = item["pos"]
			var inst_ps: float = float(item["pixel_scale"])
			var xform := Transform2D(0.0, Vector2(inst_ps, inst_ps), 0.0, inst_world_pos - band_origin_world)
			mm_m.set_instance_transform_2d(i, xform)
			mm_m.set_instance_color(i, item["color"])
			if mm_s != null:
				mm_s.set_instance_transform_2d(i, xform)
		band["band_origin"] = band_origin_world
		band["count"] = cnt
		mmi_m.z_index = -1 if y_band_height <= 0 else 0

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


func _free_swarm_band(band: Dictionary, immediate: bool) -> void:
	for k in ["mmi_main", "mmi_shadow"]:
		var node: Node = band.get(k, null)
		if node != null and is_instance_valid(node):
			var p: Node = node.get_parent()
			if p != null:
				p.remove_child(node)
			if immediate:
				node.free()
			else:
				node.queue_free()


func clear_swarm_batch(swarm_key: String = "") -> void:
	if swarm_key.is_empty():
		_clear_all_swarm_batches(not is_inside_tree())
		return
	if not _swarm_batches.has(swarm_key):
		return
	var bands: Dictionary = _swarm_batches[swarm_key]["bands"]
	for bk in bands.keys():
		_free_swarm_band(bands[bk], not is_inside_tree())
	_swarm_batches.erase(swarm_key)


func _clear_all_swarm_batches(immediate: bool) -> void:
	for sk in _swarm_batches.keys():
		var bands: Dictionary = _swarm_batches[sk]["bands"]
		for bk in bands.keys():
			_free_swarm_band(bands[bk], immediate)
		bands.clear()
	_swarm_batches.clear()
