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
		outline_mode = value
		if _outline_material != null:
			_outline_material.set_shader_parameter("outline_mode", outline_mode)

@export var outline_color: Color = Color(0.043, 0.055, 0.078, 1.0):
	set(value):
		outline_color = value
		if _outline_material != null:
			_outline_material.set_shader_parameter("outline_color", outline_color)

@export_range(1.0, 8.0, 1.0) var default_pixel_scale: float = 2.0:
	set(value):
		default_pixel_scale = clampf(value, 1.0, 8.0)

@export_range(0.0, 1.0, 0.01) var shadow_alpha: float = 0.42:
	set(value):
		shadow_alpha = clampf(value, 0.0, 1.0)
		if _batch_shadow_group != null:
			_batch_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_alpha)

@export_range(256, 4096, 64) var max_viewport_dim: int = 2048

var _batch_viewport: SubViewport = null
var _batch_vp_root: Node2D = null
var _batch_sprite: Sprite2D = null
var _batch_shadow_group: CanvasGroup = null
var _outline_shader: Shader = null
var _outline_material: ShaderMaterial = null
var _empty_tex: ImageTexture = null

var _eff_scale: float = 2.0
var _bound_units: Dictionary = {}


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
	_bound_units.clear()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_bound_units.clear()
		_outline_material = null
		_outline_shader = null
		_empty_tex = null
		_batch_sprite = null
		_batch_vp_root = null
		_batch_viewport = null
		_batch_shadow_group = null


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
	if not (node is _SpriteStack2D) or _batch_vp_root == null or _batch_shadow_group == null:
		return
	var unit := node as Node2D
	var key: int = unit.get_instance_id()
	if bool(unit.get("use_shared_outline_batch")):
		_eff_scale = _compute_base_eff_scale()
		_bound_units[key] = unit
		unit.set_external_batch_targets(
			_batch_vp_root.get_canvas_item(),
			_batch_shadow_group.get_canvas_item(),
			_eff_scale,
			true
		)
	elif _bound_units.has(key):
		_bound_units.erase(key)
		unit.set_external_batch_targets(RID(), RID(), 1.0, true)


func _on_child_entered_tree(node: Node) -> void:
	_sync_child_batch_binding(node)


func _on_child_exiting_tree(node: Node) -> void:
	if node is _SpriteStack2D:
		_bound_units.erase(node.get_instance_id())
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
	var max_dim_f: float = float(maxi(256, max_viewport_dim - 4))
	if world_span.x / eff_scale > max_dim_f or world_span.y / eff_scale > max_dim_f:
		eff_scale = maxf(eff_scale, maxf(world_span.x / max_dim_f, world_span.y / max_dim_f))
	_eff_scale = eff_scale

	var snapped_origin := (min_pt / eff_scale).floor() * eff_scale
	var needed_w: int = clampi(int(ceilf((max_pt.x - snapped_origin.x) / eff_scale)) + 4, 16, max_viewport_dim)
	var needed_h: int = clampi(int(ceilf((max_pt.y - snapped_origin.y) / eff_scale)) + 4, 16, max_viewport_dim)
	var target_vp_size := Vector2i(needed_w, needed_h)
	if _batch_viewport.size != target_vp_size:
		_batch_viewport.size = target_vp_size

	_batch_vp_root.position = Vector2.ZERO
	_batch_sprite.centered = false
	_batch_sprite.global_position = snapped_origin
	_batch_sprite.global_rotation = 0.0
	_batch_sprite.global_scale = Vector2(eff_scale, eff_scale)
	_batch_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_alpha)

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

		var vis: bool = unit.is_visible_in_tree()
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
