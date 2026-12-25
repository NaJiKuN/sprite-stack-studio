@tool
class_name SpriteStack2D
extends Node2D

## VoxelStack Studio v0.01 — Godot 4.2+ Sprite-Stack Runtime & @tool Node.
## Renders multi-part articulated sprite stacks with GPU PBR shading (normal sun,
## emissive glow, team color swap, Oklab palette lock), projected directional
## ground shadows without overlap banding, per-instance recoil, and 3D Ray-AABB
## socket projection.

const EPS: float = 1e-6

@export_file("*.json") var manifest_path: String = "":
	set(value):
		if manifest_path == value:
			return
		manifest_path = value
		if is_inside_tree() or Engine.is_editor_hint():
			if not manifest_path.is_empty():
				load_manifest(manifest_path)
			else:
				_clear_loaded_asset()

@export_range(0.0, 360.0, 0.5) var yaw_deg: float = 35.0:
	set(value):
		yaw_deg = value
		_mark_dirty()

@export_range(15.0, 80.0, 0.5) var pitch_deg: float = 45.0:
	set(value):
		pitch_deg = clampf(value, 15.0, 80.0)
		_mark_dirty()

@export_range(1.0, 8.0, 1.0) var pixel_scale: float = 2.0:
	set(value):
		pixel_scale = clampf(value, 1.0, 8.0)
		_mark_dirty()

@export_range(0.25, 3.0, 0.05) var z_scale: float = 1.0:
	set(value):
		z_scale = clampf(value, 0.25, 3.0)
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var restack_spacing: float = 1.0:
	set(value):
		restack_spacing = clampf(value, 0.0, 1.0)
		_mark_dirty()

@export_range(1.0, 4.8, 0.05) var slice_spread: float = 1.0:
	set(value):
		slice_spread = clampf(value, 1.0, 4.8)
		_mark_dirty()

@export var z_cutaway: int = -1:
	set(value):
		z_cutaway = value
		_mark_dirty()

@export_enum("Projected:0", "Oval:1", "Off:2") var shadow_mode: int = 0:
	set(value):
		shadow_mode = value
		_mark_dirty()

@export var shadow_color: Color = Color(0.0, 0.0, 0.0, 0.42):
	set(value):
		shadow_color = value
		_mark_dirty()

@export var dynamic_sun: bool = true:
	set(value):
		dynamic_sun = value
		_update_part_shader_uniforms()

@export_range(0.0, 360.0, 1.0) var sun_az_deg: float = 45.0:
	set(value):
		sun_az_deg = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(5.0, 89.0, 1.0) var sun_elev_deg: float = 55.0:
	set(value):
		sun_elev_deg = clampf(value, 5.0, 89.0)
		_update_part_shader_uniforms()
		_mark_dirty()

@export var use_team_color: bool = false:
	set(value):
		use_team_color = value
		_update_part_shader_uniforms()

@export var team_color: Color = Color(0.18, 0.77, 0.84, 1.0):
	set(value):
		team_color = value
		_update_part_shader_uniforms()

@export var auto_animate: bool = true:
	set(value):
		auto_animate = value
		_mark_dirty()

@export_range(-180.0, 180.0, 0.5) var turret_angle_deg: float = 0.0:
	set(value):
		turret_angle_deg = value
		_mark_dirty()

@export var palette_lock_override: bool = false:
	set(value):
		palette_lock_override = value
		_update_part_shader_uniforms()

@export_range(0, 8, 1) var shading_bands: int = 0:
	set(value):
		shading_bands = clampi(value, 0, 8)
		_update_part_shader_uniforms()

@export_range(0.0, 1.0, 0.01) var hue_shift_strength: float = 0.0:
	set(value):
		hue_shift_strength = clampf(value, 0.0, 1.0)
		_update_part_shader_uniforms()

@export_enum("Off:0", "4-Neighbor:1", "8-Neighbor:2") var outline_mode: int = 0:
	set(value):
		outline_mode = value
		_mark_dirty()

@export var outline_color: Color = Color(0.043, 0.055, 0.078, 1.0):
	set(value):
		outline_color = value
		_mark_dirty()

# Loaded manifest metadata
var _asset_id: String = ""
var _canonical_size: Vector3i = Vector3i(96, 96, 48)
var _working_size: Vector3i = Vector3i(96, 96, 48)
var _max_z: int = 1
var _base_slice_count: int = 36
var _base_z_scale: float = 1.0
var _canonical_dz: float = 0.0
var _scale_used: float = 1.0
var _export_scale: float = 1.0
var _normal_convention: String = "opengl"
var _pivot_origin: String = "center"
var _sorting: Dictionary = {}
var _palette_lock: Dictionary = {"enabled": false, "palette_id": "", "colors": []}
var _palette_rgb: PackedVector3Array = PackedVector3Array()
var _palette_oklab: PackedVector3Array = PackedVector3Array()

var _parts: Array[Dictionary] = []
var _sockets: Array[Dictionary] = []
var _part_visibility: Dictionary = {}
var _part_angles: Dictionary = {}

# Per-instance animation, recoil, and alternating fire state (never shared across nodes)
var _anim_time: float = 0.0
var _recoil_by_part: Dictionary = {}
var _fire_cursor_by_key: Dictionary = {}

# Rendering resources & pooled RenderingServer canvas items
var _shader: Shader = null
var _shadow_shader: Shader = null
var _shadow_material: ShaderMaterial = null
var _empty_tex: ImageTexture = null
var _shadow_group: CanvasGroup = null
var _stack_root_rid: RID
var _oval_shadow_rid: RID
var _slice_rids: Array[RID] = []
var _shadow_rids: Array[RID] = []

var _outline_viewport: SubViewport = null
var _outline_vp_root: Node2D = null
var _outline_sprite: Sprite2D = null
var _outline_material: ShaderMaterial = null

var _dirty: bool = true


func _ready() -> void:
	_ensure_render_scaffolding()
	if not manifest_path.is_empty() and _parts.is_empty():
		load_manifest(manifest_path)
	_mark_dirty()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_free_render_rids()


func _process(delta: float) -> void:
	if _parts.is_empty():
		return
	var needs_update: bool = _dirty
	if auto_animate:
		_anim_time += delta
		needs_update = true
	if not _recoil_by_part.is_empty():
		_step_recoil(delta)
		needs_update = true
	if needs_update:
		_render_stack()


func _mark_dirty() -> void:
	_dirty = true
	if is_inside_tree():
		_render_stack()


func _free_render_rids() -> void:
	for rid in _slice_rids:
		if rid.is_valid():
			RenderingServer.free_rid(rid)
	_slice_rids.clear()
	for rid in _shadow_rids:
		if rid.is_valid():
			RenderingServer.free_rid(rid)
	_shadow_rids.clear()
	if _oval_shadow_rid.is_valid():
		RenderingServer.free_rid(_oval_shadow_rid)
		_oval_shadow_rid = RID()
	if _stack_root_rid.is_valid():
		RenderingServer.free_rid(_stack_root_rid)
		_stack_root_rid = RID()


func _ensure_render_scaffolding() -> void:
	if _empty_tex == null:
		var empty_img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		empty_img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
		_empty_tex = ImageTexture.create_from_image(empty_img)

	if _shader == null:
		_shader = _load_stack_shader()

	if _shadow_shader == null:
		_shadow_shader = Shader.new()
		_shadow_shader.code = """shader_type canvas_item;
uniform vec3 shadow_rgb = vec3(0.0);
void fragment() {
	float a = texture(TEXTURE, UV).a;
	COLOR = vec4(shadow_rgb, (a >= 0.5) ? 1.0 : 0.0);
}
"""
	if _shadow_material == null:
		_shadow_material = ShaderMaterial.new()
		_shadow_material.shader = _shadow_shader

	if _shadow_group == null and is_inside_tree():
		_shadow_group = CanvasGroup.new()
		_shadow_group.name = "_ShadowGroup"
		_shadow_group.z_index = -1
		_shadow_group.z_as_relative = true
		_shadow_group.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(_shadow_group, false, Node.INTERNAL_MODE_FRONT)

	if not _stack_root_rid.is_valid() and is_inside_tree():
		_stack_root_rid = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_parent(_stack_root_rid, get_canvas_item())
		RenderingServer.canvas_item_set_z_index(_stack_root_rid, 0)
		RenderingServer.canvas_item_set_default_texture_filter(
			_stack_root_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)


func _load_stack_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("sprite_stack.gdshader"))
	if not manifest_path.is_empty():
		candidates.append(manifest_path.get_base_dir().path_join("godot/sprite_stack.gdshader"))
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


func _load_texture_path(img_path: String) -> Texture2D:
	if img_path.is_empty():
		return null
	if ResourceLoader.exists(img_path):
		var res := ResourceLoader.load(img_path)
		if res is Texture2D:
			return res
	if FileAccess.file_exists(img_path):
		var img := Image.load_from_file(img_path)
		if img != null and not img.is_empty():
			return ImageTexture.create_from_image(img)
	return null


func _clear_loaded_asset() -> void:
	_parts.clear()
	_sockets.clear()
	_recoil_by_part.clear()
	_fire_cursor_by_key.clear()
	_part_visibility.clear()
	_part_angles.clear()
	_palette_rgb = PackedVector3Array()
	_palette_oklab = PackedVector3Array()
	_hide_unused_rids(0, 0)
	if _oval_shadow_rid.is_valid():
		RenderingServer.canvas_item_clear(_oval_shadow_rid)


func _resolve_atlas_origin(
	img_w: int,
	img_h: int,
	cols: int,
	rows: int,
	sw: int,
	sh: int,
	pad: int
) -> Vector2i:
	var expected_inner_w: int = cols * sw + maxi(0, cols - 1) * pad
	var expected_outer_w: int = cols * sw + (cols + 1) * pad
	var ox: int = pad if (img_w == expected_outer_w and img_w != expected_inner_w) else 0

	var expected_inner_h: int = rows * sh + maxi(0, rows - 1) * pad
	var expected_outer_h: int = rows * sh + (rows + 1) * pad
	var oy: int = pad if (img_h == expected_outer_h and img_h != expected_inner_h) else 0
	return Vector2i(ox, oy)


static func _srgb_to_linear(c: float) -> float:
	var cc: float = clampf(c, 0.0, 1.0)
	return (cc / 12.92) if (cc <= 0.04045) else pow((cc + 0.055) / 1.055, 2.4)


static func _rgb_to_oklab(rgb: Vector3) -> Vector3:
	var r: float = _srgb_to_linear(rgb.x)
	var g: float = _srgb_to_linear(rgb.y)
	var b: float = _srgb_to_linear(rgb.z)

	var l_lin: float = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
	var m_lin: float = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
	var s_lin: float = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

	var l: float = pow(maxf(l_lin, 0.0), 1.0 / 3.0)
	var m: float = pow(maxf(m_lin, 0.0), 1.0 / 3.0)
	var s: float = pow(maxf(s_lin, 0.0), 1.0 / 3.0)

	return Vector3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	)


func _build_palette_arrays(colors_raw: Array) -> void:
	_palette_rgb = PackedVector3Array()
	_palette_oklab = PackedVector3Array()
	for raw_item in colors_raw:
		if _palette_rgb.size() >= 64:
			break
		var hex_str: String = str(raw_item).strip_edges()
		if not hex_str.is_valid_html_color():
			continue
		var col := Color.html(hex_str)
		var v_rgb := Vector3(col.r, col.g, col.b)
		_palette_rgb.append(v_rgb)
		_palette_oklab.append(_rgb_to_oklab(v_rgb))


static func _normalize_motion_spec(raw_motion: Variant, legacy_type: String) -> Dictionary:
	var leg: String = legacy_type.strip_edges().to_lower()
	var defaults: Dictionary = {
		"mode": "static",
		"axis": "z",
		"direction": 1,
		"speed_deg_s": 0.0,
		"sweep_deg": 60.0,
		"frame_count": 1,
		"symmetry_period": 360,
	}
	if leg == "turret":
		defaults = {"mode": "sweep", "axis": "z", "direction": 1, "speed_deg_s": 83.0, "sweep_deg": 60.0, "frame_count": 1, "symmetry_period": 360}
	elif leg == "rotor":
		defaults = {"mode": "spin", "axis": "z", "direction": 1, "speed_deg_s": 470.0, "sweep_deg": 60.0, "frame_count": 1, "symmetry_period": 360}
	elif leg == "radar":
		defaults = {"mode": "spin", "axis": "z", "direction": 1, "speed_deg_s": 106.0, "sweep_deg": 60.0, "frame_count": 1, "symmetry_period": 360}

	if typeof(raw_motion) != TYPE_DICTIONARY:
		return defaults
	var m: Dictionary = raw_motion
	var mode_str: String = str(m.get("mode", defaults["mode"])).strip_edges().to_lower()
	if mode_str != "static" and mode_str != "spin" and mode_str != "sweep":
		mode_str = defaults["mode"]
	var axis_str: String = str(m.get("axis", defaults["axis"])).strip_edges().to_lower()
	if axis_str != "z" and axis_str != "x" and axis_str != "y":
		axis_str = defaults["axis"]
	var dir_val: int = -1 if int(m.get("direction", defaults["direction"])) < 0 else 1
	var sym_raw: int = int(m.get("symmetry_period", defaults["symmetry_period"]))
	var sym_val: int = sym_raw if (sym_raw == 90 or sym_raw == 180 or sym_raw == 360) else 360
	return {
		"mode": mode_str,
		"axis": axis_str,
		"direction": dir_val,
		"speed_deg_s": float(m.get("speed_deg_s", defaults["speed_deg_s"])),
		"sweep_deg": float(m.get("sweep_deg", defaults["sweep_deg"])),
		"frame_count": maxi(1, int(m.get("frame_count", defaults["frame_count"]))),
		"symmetry_period": sym_val,
	}


static func _normalize_recoil_spec(raw_recoil: Variant) -> Dictionary:
	if typeof(raw_recoil) != TYPE_DICTIONARY:
		return {"enabled": false, "distance_px": 6.0, "duration_ms": 180, "fire_mode": "alternate", "rpm": 120}
	var r: Dictionary = raw_recoil
	var fm: String = str(r.get("fire_mode", "alternate")).strip_edges().to_lower()
	return {
		"enabled": bool(r.get("enabled", false)),
		"distance_px": clampf(float(r.get("distance_px", 6.0)), 0.0, 64.0),
		"duration_ms": clampi(int(r.get("duration_ms", 180)), 40, 2000),
		"fire_mode": "simultaneous" if fm == "simultaneous" else "alternate",
		"rpm": clampi(int(r.get("rpm", 120)), 10, 2400),
	}


## Load an exported VoxelStack `metadata.json` manifest and all part atlases.
func load_manifest(path: String) -> Error:
	if path.is_empty() or not FileAccess.file_exists(path):
		push_error("SpriteStack2D: manifest file not found: %s" % path)
		return ERR_FILE_NOT_FOUND

	var json_text: String = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(json_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("SpriteStack2D: invalid JSON in manifest: %s" % path)
		return ERR_PARSE_ERROR

	_ensure_render_scaffolding()
	_clear_loaded_asset()
	manifest_path = path

	var meta: Dictionary = parsed
	var base_dir: String = path.get_base_dir()

	_asset_id = str(meta.get("asset_id", "stacked_asset"))
	var cs_arr: Array = meta.get("canonical_size", [96, 96, 48])
	_canonical_size = Vector3i(
		int(cs_arr[0]) if cs_arr.size() > 0 else 96,
		int(cs_arr[1]) if cs_arr.size() > 1 else 96,
		int(cs_arr[2]) if cs_arr.size() > 2 else 48
	)
	var ws_arr: Array = meta.get("working_size", cs_arr)
	_working_size = Vector3i(
		int(ws_arr[0]) if ws_arr.size() > 0 else _canonical_size.x,
		int(ws_arr[1]) if ws_arr.size() > 1 else _canonical_size.y,
		int(ws_arr[2]) if ws_arr.size() > 2 else _canonical_size.z
	)

	_max_z = maxi(1, int(meta.get("slice_count", 1)))
	_base_slice_count = maxi(1, int(meta.get("base_slice_count", _max_z)))
	_base_z_scale = maxf(0.1, float(meta.get("base_z_scale", meta.get("z_scale", 1.0))))
	_canonical_dz = float(meta.get("canonical_dz", 0.0))
	_scale_used = float(meta.get("scale_used", 1.0))
	if _scale_used <= 0.0:
		_scale_used = 1.0
	_export_scale = float(meta.get("export_scale", 1.0))
	if _export_scale <= 0.0:
		_export_scale = 1.0
	_normal_convention = str(meta.get("normal_convention", "opengl")).strip_edges().to_lower()
	_pivot_origin = str(meta.get("pivot_origin", "center")).strip_edges().to_lower()
	_sorting = meta.get("sorting", {}) if typeof(meta.get("sorting", {})) == TYPE_DICTIONARY else {}

	var raw_pl: Variant = meta.get("palette_lock", {})
	if typeof(raw_pl) == TYPE_DICTIONARY:
		var pl_dict: Dictionary = raw_pl
		var colors_arr: Array = pl_dict.get("colors", []) if typeof(pl_dict.get("colors", [])) == TYPE_ARRAY else []
		_palette_lock = {
			"enabled": bool(pl_dict.get("enabled", false)),
			"palette_id": str(pl_dict.get("palette_id", "")),
			"colors": colors_arr.duplicate(),
		}
		_build_palette_arrays(colors_arr)
		palette_lock_override = bool(_palette_lock["enabled"])
	else:
		_palette_lock = {"enabled": false, "palette_id": "", "colors": []}
		palette_lock_override = false

	var raw_parts: Variant = meta.get("parts", [])
	if typeof(raw_parts) == TYPE_ARRAY:
		for raw_p in raw_parts:
			if typeof(raw_p) != TYPE_DICTIONARY:
				continue
			var p: Dictionary = raw_p
			var pid: String = str(p.get("id", "base_hull"))
			var files_dict: Dictionary = p.get("files", {}) if typeof(p.get("files", {})) == TYPE_DICTIONARY else {}
			var color_rel: Variant = files_dict.get("color", null)
			var normal_rel: Variant = files_dict.get("normal", null)
			var emissive_rel: Variant = files_dict.get("emissive", null)
			var team_rel: Variant = files_dict.get("team_mask", null)

			var color_tex: Texture2D = _load_texture_path(base_dir.path_join(str(color_rel))) if color_rel != null else null
			var normal_tex: Texture2D = _load_texture_path(base_dir.path_join(str(normal_rel))) if normal_rel != null else null
			var emissive_tex: Texture2D = _load_texture_path(base_dir.path_join(str(emissive_rel))) if emissive_rel != null else null
			var team_tex: Texture2D = _load_texture_path(base_dir.path_join(str(team_rel))) if team_rel != null else null

			var ss_arr: Array = p.get("slice_size", [64, 64])
			var sw: int = maxi(1, int(ss_arr[0]) if ss_arr.size() > 0 else 64)
			var sh: int = maxi(1, int(ss_arr[1]) if ss_arr.size() > 1 else 64)
			var slice_count: int = maxi(1, int(p.get("slice_count", 1)))
			var motion: Dictionary = _normalize_motion_spec(p.get("motion", null), str(p.get("motion_type", "static")))
			var fc: int = maxi(1, int(p.get("frame_count", motion.get("frame_count", 1))))
			var spf: int = maxi(1, int(p.get("slices_per_frame", slice_count / fc)))

			var atlas_dict: Dictionary = p.get("atlas", {}) if typeof(p.get("atlas", {})) == TYPE_DICTIONARY else {}
			var cols: int = maxi(1, int(atlas_dict.get("cols", 1)))
			var rows: int = maxi(1, int(atlas_dict.get("rows", 1)))
			var pad: int = maxi(0, int(atlas_dict.get("cell_padding", 0)))
			var stride_x: int = maxi(sw, int(atlas_dict.get("stride_x", sw + pad)))
			var stride_y: int = maxi(sh, int(atlas_dict.get("stride_y", sh + pad)))
			var tex_w: int = int(color_tex.get_width()) if color_tex != null else int(atlas_dict.get("width", cols * sw))
			var tex_h: int = int(color_tex.get_height()) if color_tex != null else int(atlas_dict.get("height", rows * sh))
			var origin: Vector2i = _resolve_atlas_origin(tex_w, tex_h, cols, rows, sw, sh, pad)

			var piv_arr: Array = p.get("pivot_xy", [sw * 0.5, sh * 0.5])
			var att_arr: Array = p.get("attach_offset_xy", [0.0, 0.0])
			var anc_arr: Array = p.get("local_anchor_xy", [0.0, 0.0])
			var raw_parent: Variant = p.get("parent_id", null)
			var parent_id: String = ""
			if raw_parent != null and str(raw_parent) != "":
				parent_id = str(raw_parent)
			elif pid != "base_hull":
				parent_id = "base_hull"

			var z_offset: int = int(p.get("z_offset", p.get("z_start", 0)))
			_max_z = maxi(_max_z, z_offset + spf)

			var mat := ShaderMaterial.new()
			if _shader != null:
				mat.shader = _shader
			mat.set_shader_parameter("normal_tex", normal_tex if normal_tex != null else _empty_tex)
			mat.set_shader_parameter("emissive_tex", emissive_tex if emissive_tex != null else _empty_tex)
			mat.set_shader_parameter("team_tex", team_tex if team_tex != null else _empty_tex)

			var gs_arr: Array = p.get("grid_size", [_working_size.x, _working_size.y])
			var tb_arr: Array = p.get("tight_box_xy", [0, 0, sw, sh])

			var part_entry: Dictionary = {
				"id": pid,
				"name": str(p.get("name", pid)),
				"motion_type": str(p.get("motion_type", "static")),
				"parent_id": parent_id,
				"local_anchor_xy": Vector2(
					float(anc_arr[0]) if anc_arr.size() > 0 else 0.0,
					float(anc_arr[1]) if anc_arr.size() > 1 else 0.0
				),
				"base_yaw_deg": float(p.get("base_yaw_deg", 0.0)),
				"motion": motion,
				"frame_count": fc,
				"slices_per_frame": spf,
				"source_kind": str(p.get("source_kind", "cut_part")),
				"slice_w": sw,
				"slice_h": sh,
				"slice_count": slice_count,
				"z_start": int(p.get("z_start", z_offset)),
				"z_end": int(p.get("z_end", z_offset + spf)),
				"z_offset": z_offset,
				"tight_box_xy": tb_arr,
				"grid_size": Vector2i(
					int(gs_arr[0]) if gs_arr.size() > 0 else _working_size.x,
					int(gs_arr[1]) if gs_arr.size() > 1 else _working_size.y
				),
				"baked_layer_scale": float(p.get("baked_layer_scale", 1.0)) if float(p.get("baked_layer_scale", 1.0)) != 0.0 else 1.0,
				"pivot_z_local": float(p.get("pivot_z_local", float(spf) * 0.5)),
				"z_base_local": float(p.get("z_base_local", 0.0)),
				"pivot_xy": Vector2(
					float(piv_arr[0]) if piv_arr.size() > 0 else sw * 0.5,
					float(piv_arr[1]) if piv_arr.size() > 1 else sh * 0.5
				),
				"attach_offset_xy": Vector2(
					float(att_arr[0]) if att_arr.size() > 0 else 0.0,
					float(att_arr[1]) if att_arr.size() > 1 else 0.0
				),
				"recoil": _normalize_recoil_spec(p.get("recoil", null)),
				"atlas": {
					"layout": str(atlas_dict.get("layout", "grid")),
					"cols": cols,
					"rows": rows,
					"width": tex_w,
					"height": tex_h,
					"cell_padding": pad,
					"stride_x": stride_x,
					"stride_y": stride_y,
					"origin_x": origin.x,
					"origin_y": origin.y,
				},
				"color_tex": color_tex,
				"normal_tex": normal_tex,
				"emissive_tex": emissive_tex,
				"team_tex": team_tex,
				"material": mat,
			}
			_parts.append(part_entry)
			_part_visibility[pid] = true

	var raw_sockets: Variant = meta.get("sockets", [])
	if typeof(raw_sockets) == TYPE_ARRAY:
		var idx: int = 0
		for raw_s in raw_sockets:
			if typeof(raw_s) != TYPE_DICTIONARY:
				continue
			var s: Dictionary = raw_s
			var off1x: Array = s.get("offset_1x_px", [0.0, 0.0])
			var loc_off: Variant = s.get("local_offset_px", null)
			var sock_entry: Dictionary = {
				"id": str(s.get("id", "sock_%d" % idx)),
				"name": str(s.get("name", s.get("id", "sock_%d" % idx))),
				"kind": str(s.get("kind", "muzzle")).strip_edges().to_lower(),
				"parent_id": str(s.get("parent_id", "base_hull")),
				"offset_1x_px": Vector2(
					float(off1x[0]) if off1x.size() > 0 else 0.0,
					float(off1x[1]) if off1x.size() > 1 else 0.0
				),
				"has_local_offset": typeof(loc_off) == TYPE_ARRAY and (loc_off as Array).size() >= 2,
				"local_offset_px": Vector2(
					float(loc_off[0]) if typeof(loc_off) == TYPE_ARRAY and (loc_off as Array).size() > 0 else 0.0,
					float(loc_off[1]) if typeof(loc_off) == TYPE_ARRAY and (loc_off as Array).size() > 1 else 0.0
				),
				"z_1x_px": float(s.get("z_1x_px", 0.0)),
				"local_z_px": float(s.get("local_z_px", 0.0)),
				"has_local_z_slice": s.has("local_z_slice") and s.get("local_z_slice") != null,
				"local_z_slice": float(s.get("local_z_slice", 0.0)) if s.get("local_z_slice") != null else 0.0,
				"z_slice": float(s.get("z_slice", 0.0)),
				"yaw_deg": float(s.get("yaw_deg", 0.0)),
				"color": str(s.get("color", "#38e8ff")),
				"fire_group": str(s.get("fire_group", "main")),
				"fire_order": int(s.get("fire_order", idx)),
				"draw_layer": str(s.get("draw_layer", "auto")).strip_edges().to_lower(),
			}
			_sockets.append(sock_entry)
			idx += 1

	_update_part_shader_uniforms()
	_mark_dirty()
	return OK


func set_part_visible(part_id: String, is_visible: bool) -> void:
	_part_visibility[part_id] = is_visible
	_mark_dirty()


func set_part_angle_deg(part_id: String, angle_deg: float) -> void:
	_part_angles[part_id] = deg_to_rad(angle_deg)
	_mark_dirty()


func clear_part_angle(part_id: String) -> void:
	_part_angles.erase(part_id)
	_mark_dirty()


func _compute_sun_dir() -> Vector3:
	var az_rad: float = deg_to_rad(sun_az_deg)
	var el_rad: float = deg_to_rad(sun_elev_deg)
	return Vector3(
		cos(el_rad) * cos(az_rad),
		cos(el_rad) * sin(az_rad),
		sin(el_rad)
	)


## Compute directional ground shadow throw vector `(kX, kY) = (-lx/lz, -ly/lz)`
## matching runtime `computeShadowThrowVector`.
func compute_shadow_throw_vector() -> Dictionary:
	var el_deg: float = clampf(sun_elev_deg, 28.0, 85.0)
	var az_rad: float = deg_to_rad(sun_az_deg)
	var el_rad: float = deg_to_rad(el_deg)
	var lx: float = cos(el_rad) * cos(az_rad)
	var ly: float = cos(el_rad) * sin(az_rad)
	var lz: float = sin(el_rad)
	return {
		"kX": -lx / lz,
		"kY": -ly / lz,
		"lx": lx,
		"ly": ly,
		"lz": lz,
		"elev_deg": el_deg,
	}


func _update_part_shader_uniforms() -> void:
	var sun_v: Vector3 = _compute_sun_dir()
	var flip_y: bool = _normal_convention == "directx"
	var team_v := Vector3(team_color.r, team_color.g, team_color.b)
	var pal_count: int = mini(64, _palette_rgb.size())
	var pal_active: bool = palette_lock_override and pal_count >= 2

	for p in _parts:
		var mat: ShaderMaterial = p["material"]
		if mat == null:
			continue
		mat.set_shader_parameter("use_normal_sun", dynamic_sun and p["normal_tex"] != null)
		mat.set_shader_parameter("flip_normal_y", flip_y)
		mat.set_shader_parameter("sun_dir", sun_v)
		mat.set_shader_parameter("use_team_color", use_team_color and p["team_tex"] != null)
		mat.set_shader_parameter("team_rgb", team_v)
		mat.set_shader_parameter("use_emissive", p["emissive_tex"] != null)
		mat.set_shader_parameter("emissive_boost", 0.34)
		mat.set_shader_parameter("palette_lock_enabled", pal_active)
		mat.set_shader_parameter("palette_count", pal_count)
		if pal_count > 0:
			mat.set_shader_parameter("palette_rgb", _palette_rgb)
			mat.set_shader_parameter("palette_oklab", _palette_oklab)
		mat.set_shader_parameter("outline_mode", 0)
		mat.set_shader_parameter("cell_uv_bounds", Vector4(0.0, 0.0, 1.0, 1.0))
		mat.set_shader_parameter("shading_bands", shading_bands)
		mat.set_shader_parameter("hue_shift_strength", hue_shift_strength)


func _resolve_world_dz_per_slice() -> float:
	var wh: float = float(_working_size.z if _working_size.z > 0 else 48)
	var base_n: int = maxi(1, _base_slice_count if _base_slice_count > 0 else _max_z)
	if _canonical_dz > 0.0:
		return _canonical_dz * (z_scale / maxf(0.1, _base_z_scale))
	return (wh / float(base_n)) * z_scale


static func _ease_in_out_cubic(t: float) -> float:
	var u: float = clampf(t, 0.0, 1.0)
	if u < 0.5:
		return 4.0 * u * u * u
	var f: float = -2.0 * u + 2.0
	return 1.0 - (f * f * f) * 0.5


static func _evaluate_recoil_curve(u: float) -> float:
	if u <= 0.0 or u >= 1.0:
		return 0.0
	if u < 0.16:
		var k: float = 1.0 - u / 0.16
		return 1.0 - k * k
	return 1.0 - _ease_in_out_cubic((u - 0.16) / 0.84)


func _step_recoil(dt_sec: float) -> void:
	var dt_ms: float = maxf(0.0, dt_sec) * 1000.0
	var done_ids: Array[String] = []
	for pid in _recoil_by_part.keys():
		var rec: Dictionary = _recoil_by_part[pid]
		rec["elapsed_ms"] = float(rec.get("elapsed_ms", 0.0)) + dt_ms
		var dur: float = maxf(1.0, float(rec.get("duration_ms", 180.0)))
		if float(rec["elapsed_ms"]) >= dur:
			done_ids.append(str(pid))
	for pid in done_ids:
		_recoil_by_part.erase(pid)


func _evaluate_part_recoil(part_id: String) -> Dictionary:
	if not _recoil_by_part.has(part_id):
		return {"offset_px": 0.0, "aim_yaw_rad": 0.0}
	var rec: Dictionary = _recoil_by_part[part_id]
	var dur: float = maxf(1.0, float(rec.get("duration_ms", 180.0)))
	var u: float = float(rec.get("elapsed_ms", 0.0)) / dur
	var offset_px: float = float(rec.get("distance_px", 0.0)) * _evaluate_recoil_curve(u)
	return {
		"offset_px": offset_px,
		"aim_yaw_rad": float(rec.get("aim_yaw_rad", 0.0)),
	}


static func _compute_frame_idx_from_deg(angle_deg: float, sym_period: int, frame_count: int) -> int:
	var fc: int = maxi(1, frame_count)
	if fc <= 1:
		return 0
	var sym: float = float(sym_period if (sym_period == 90 or sym_period == 180) else 360)
	var wrapped: float = fposmod(angle_deg, sym)
	return int(floor((wrapped / sym) * float(fc))) % fc


static func _quantize_xy_angle_rad(angle_deg: float, sym_period: int, frame_count: int) -> float:
	var fc: int = maxi(1, frame_count)
	var sym: float = float(sym_period if (sym_period == 90 or sym_period == 180) else 360)
	var step_deg: float = sym / float(fc)
	var full360: float = fposmod(angle_deg, 360.0)
	var snapped_deg: float = floor(full360 / step_deg) * step_deg
	return deg_to_rad(snapped_deg)


func _evaluate_part_motion(part: Dictionary) -> Dictionary:
	var pid: String = str(part["id"])
	var motion: Dictionary = part["motion"]
	var fc: int = maxi(1, int(part["frame_count"]))
	var axis: String = str(motion["axis"])
	var sym: int = int(motion["symmetry_period"])
	var is_xy: bool = axis == "x" or axis == "y"

	if _part_angles.has(pid):
		var ang_rad: float = float(_part_angles[pid])
		if is_xy:
			var ang_deg: float = rad_to_deg(ang_rad)
			return {
				"yaw_rad": 0.0,
				"frame_idx": _compute_frame_idx_from_deg(ang_deg, sym, fc),
				"xy_axis": axis,
				"xy_angle_rad": _quantize_xy_angle_rad(ang_deg, sym, fc),
			}
		return {"yaw_rad": ang_rad, "frame_idx": 0, "xy_axis": "", "xy_angle_rad": 0.0}

	var mode: String = str(motion["mode"])
	if mode == "static":
		return {"yaw_rad": 0.0, "frame_idx": 0, "xy_axis": axis if is_xy else "", "xy_angle_rad": 0.0}

	var manual_deg: float = turret_angle_deg
	var manual_rad: float = deg_to_rad(manual_deg)
	var dir_s: float = -1.0 if int(motion["direction"]) < 0 else 1.0
	var speed_deg_s: float = float(motion["speed_deg_s"])
	var sweep_deg: float = float(motion["sweep_deg"])
	var speed_rad: float = deg_to_rad(speed_deg_s)
	var sweep_rad: float = deg_to_rad(sweep_deg)
	var omega: float = speed_rad / maxf(0.15, sweep_rad)

	if is_xy:
		var angle_deg: float = manual_deg
		if mode == "spin":
			angle_deg = (dir_s * speed_deg_s * _anim_time) if auto_animate else manual_deg
		elif mode == "sweep":
			angle_deg = (manual_deg + dir_s * sin(_anim_time * omega) * sweep_deg) if auto_animate else manual_deg
		return {
			"yaw_rad": 0.0,
			"frame_idx": _compute_frame_idx_from_deg(angle_deg, sym, fc),
			"xy_axis": axis,
			"xy_angle_rad": _quantize_xy_angle_rad(angle_deg, sym, fc),
		}

	var out_yaw: float = 0.0
	if mode == "spin":
		out_yaw = (dir_s * speed_rad * _anim_time) if auto_animate else manual_rad
	elif mode == "sweep":
		out_yaw = (manual_rad + dir_s * sin(_anim_time * omega) * sweep_rad) if auto_animate else manual_rad
	return {"yaw_rad": out_yaw, "frame_idx": 0, "xy_axis": "", "xy_angle_rad": 0.0}


func _resolve_part_hierarchy_transforms() -> Dictionary:
	var by_id: Dictionary = {}
	for p in _parts:
		by_id[str(p["id"])] = p

	var resolved: Dictionary = {}
	var visiting: Dictionary = {}

	for p in _parts:
		_resolve_one_part(str(p["id"]), by_id, resolved, visiting)
	return resolved


func _resolve_one_part(
	part_id: String,
	by_id: Dictionary,
	resolved: Dictionary,
	visiting: Dictionary
) -> Dictionary:
	if resolved.has(part_id):
		return resolved[part_id]
	if not by_id.has(part_id):
		return {}

	var part: Dictionary = by_id[part_id]
	var eff_z_offset: int = int(part["z_offset"])
	var spf: int = maxi(1, int(part["slices_per_frame"]))

	if visiting.has(part_id):
		var fallback: Dictionary = {
			"part": part,
			"parent_id": "",
			"world_x": 0.0,
			"world_y": 0.0,
			"world_yaw": 0.0,
			"anchor_world_x": 0.0,
			"anchor_world_y": 0.0,
			"eff_z_offset": eff_z_offset,
			"frame_idx": 0,
			"slices_per_frame": spf,
			"xy_axis": "",
			"xy_angle_rad": 0.0,
			"scale_ratio": 1.0,
			"local_yaw": 0.0,
		}
		resolved[part_id] = fallback
		return fallback

	visiting[part_id] = true
	var raw_pid: String = str(part["parent_id"])
	var eff_pid: String = raw_pid if (not raw_pid.is_empty() and raw_pid != part_id and by_id.has(raw_pid)) else ""

	var p_world_x: float = 0.0
	var p_world_y: float = 0.0
	var p_yaw: float = 0.0
	if not eff_pid.is_empty():
		var p_node: Dictionary = _resolve_one_part(eff_pid, by_id, resolved, visiting)
		if not p_node.is_empty():
			p_world_x = float(p_node["world_x"])
			p_world_y = float(p_node["world_y"])
			p_yaw = float(p_node["world_yaw"])

	var att: Vector2 = part["attach_offset_xy"]
	var anc: Vector2 = part["local_anchor_xy"]
	var cos_p: float = cos(p_yaw)
	var sin_p: float = sin(p_yaw)

	var world_x: float = p_world_x + att.x * cos_p - att.y * sin_p
	var world_y: float = p_world_y + att.x * sin_p + att.y * cos_p
	var anchor_world_x: float = p_world_x + anc.x * cos_p - anc.y * sin_p
	var anchor_world_y: float = p_world_y + anc.x * sin_p + anc.y * cos_p

	var eval_res: Dictionary = _evaluate_part_motion(part)
	var local_yaw: float = deg_to_rad(float(part["base_yaw_deg"])) + float(eval_res["yaw_rad"])
	var world_yaw: float = p_yaw + local_yaw

	# Per-instance horizontal recoil along negative aim vector before child/socket inheritance
	var rec: Dictionary = _evaluate_part_recoil(part_id)
	var rec_off: float = float(rec["offset_px"])
	if rec_off != 0.0:
		var rec_ang: float = world_yaw + float(rec["aim_yaw_rad"])
		world_x += sin(rec_ang) * rec_off
		world_y -= cos(rec_ang) * rec_off

	visiting.erase(part_id)
	var node: Dictionary = {
		"part": part,
		"parent_id": eff_pid,
		"world_x": world_x,
		"world_y": world_y,
		"world_yaw": world_yaw,
		"anchor_world_x": anchor_world_x,
		"anchor_world_y": anchor_world_y,
		"eff_z_offset": eff_z_offset,
		"frame_idx": int(eval_res["frame_idx"]),
		"slices_per_frame": spf,
		"xy_axis": str(eval_res["xy_axis"]),
		"xy_angle_rad": float(eval_res["xy_angle_rad"]),
		"scale_ratio": 1.0,
		"local_yaw": local_yaw,
	}
	resolved[part_id] = node
	return node


static func _is_ancestor(anc_id: String, desc_id: String, resolved_by_id: Dictionary) -> bool:
	var seen: Dictionary = {}
	var cur: Dictionary = resolved_by_id.get(desc_id, {})
	while not cur.is_empty():
		var pid: String = str(cur.get("parent_id", ""))
		if pid.is_empty() or seen.has(pid):
			break
		if pid == anc_id:
			return true
		seen[pid] = true
		cur = resolved_by_id.get(pid, {})
	return false


func _sort_entries_ancestor_aware(entries: Array[Dictionary], resolved_by_id: Dictionary) -> Array[Dictionary]:
	var n: int = entries.size()
	if n <= 1:
		return entries.duplicate()

	var adj: Array[Array] = []
	var in_deg: PackedInt32Array = PackedInt32Array()
	adj.resize(n)
	in_deg.resize(n)
	for i in range(n):
		adj[i] = []
		in_deg[i] = 0

	for i in range(n):
		for j in range(i + 1, n):
			var ei: Dictionary = entries[i]
			var ej: Dictionary = entries[j]
			var id_i: String = str(ei["part"]["id"])
			var id_j: String = str(ej["part"]["id"])
			if _is_ancestor(id_i, id_j, resolved_by_id):
				if float(ej["sort_y"]) >= float(ej["anchor_sort_y"]) - EPS:
					adj[i].append(j)
					in_deg[j] += 1
				else:
					adj[j].append(i)
					in_deg[i] += 1
			elif _is_ancestor(id_j, id_i, resolved_by_id):
				if float(ei["sort_y"]) >= float(ei["anchor_sort_y"]) - EPS:
					adj[j].append(i)
					in_deg[i] += 1
				else:
					adj[i].append(j)
					in_deg[j] += 1

	var placed: PackedByteArray = PackedByteArray()
	placed.resize(n)
	placed.fill(0)
	var ordered: Array[Dictionary] = []

	for _step in range(n):
		var best: int = -1
		for i in range(n):
			if placed[i] != 0 or in_deg[i] > 0:
				continue
			if best == -1:
				best = i
			else:
				var a: Dictionary = entries[i]
				var b: Dictionary = entries[best]
				var ay: float = float(a["sort_y"])
				var by: float = float(b["sort_y"])
				var az: int = int(a["eff_z_offset"])
				var bz: int = int(b["eff_z_offset"])
				if ay < by - EPS or (absf(ay - by) <= EPS and (az < bz or (az == bz and i < best))):
					best = i

		if best == -1:
			for i in range(n):
				if placed[i] == 0 and (best == -1 or float(entries[i]["sort_y"]) < float(entries[best]["sort_y"])):
					best = i

		placed[best] = 1
		ordered.append(entries[best])
		for nxt in adj[best]:
			in_deg[int(nxt)] -= 1

	return ordered


func _acquire_slice_rid(idx: int, parent_rid: RID) -> RID:
	while _slice_rids.size() <= idx:
		var r: RID = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(r, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
		_slice_rids.append(r)
	var rid: RID = _slice_rids[idx]
	RenderingServer.canvas_item_set_parent(rid, parent_rid)
	RenderingServer.canvas_item_set_visible(rid, true)
	RenderingServer.canvas_item_set_draw_index(rid, idx)
	RenderingServer.canvas_item_clear(rid)
	return rid


func _acquire_shadow_rid(idx: int, parent_rid: RID) -> RID:
	while _shadow_rids.size() <= idx:
		var r: RID = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(r, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
		_shadow_rids.append(r)
	var rid: RID = _shadow_rids[idx]
	RenderingServer.canvas_item_set_parent(rid, parent_rid)
	RenderingServer.canvas_item_set_visible(rid, true)
	RenderingServer.canvas_item_set_draw_index(rid, idx)
	RenderingServer.canvas_item_clear(rid)
	return rid


func _hide_unused_rids(used_slices: int, used_shadows: int) -> void:
	for i in range(used_slices, _slice_rids.size()):
		if _slice_rids[i].is_valid():
			RenderingServer.canvas_item_set_visible(_slice_rids[i], false)
	for i in range(used_shadows, _shadow_rids.size()):
		if _shadow_rids[i].is_valid():
			RenderingServer.canvas_item_set_visible(_shadow_rids[i], false)


static func _make_slice_xform(draw_x: float, draw_y: float, sc: float, squash_y: float, angle: float, sr: float) -> Transform2D:
	var c: float = cos(angle) * sr * sc
	var s: float = sin(angle) * sr * sc
	var x_axis := Vector2(c, s * squash_y)
	var y_axis := Vector2(-sin(angle) * sr * sc, cos(angle) * sr * sc * squash_y)
	return Transform2D(x_axis, y_axis, Vector2(draw_x * sc, draw_y * sc))


func _ensure_outline_pipeline(buf_w: int, buf_h: int, buf_cx: int, buf_cy: int) -> void:
	if _outline_viewport == null:
		_outline_viewport = SubViewport.new()
		_outline_viewport.name = "_OutlineViewport"
		_outline_viewport.transparent_bg = true
		_outline_viewport.snap_2d_transforms_to_pixel = true
		_outline_viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		_outline_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		add_child(_outline_viewport, false, Node.INTERNAL_MODE_FRONT)

		_outline_vp_root = Node2D.new()
		_outline_vp_root.name = "_OutlineVPRoot"
		_outline_viewport.add_child(_outline_vp_root)

		_outline_material = ShaderMaterial.new()
		if _shader != null:
			_outline_material.shader = _shader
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

		_outline_sprite = Sprite2D.new()
		_outline_sprite.name = "_OutlineSprite"
		_outline_sprite.centered = false
		_outline_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_outline_sprite.material = _outline_material
		_outline_sprite.texture = _outline_viewport.get_texture()
		add_child(_outline_sprite, false, Node.INTERNAL_MODE_FRONT)

	_outline_viewport.size = Vector2i(maxi(16, buf_w), maxi(16, buf_h))
	_outline_vp_root.position = Vector2(float(buf_cx), float(buf_cy))
	_outline_sprite.visible = true
	_outline_sprite.offset = -Vector2(float(buf_cx), float(buf_cy))
	_outline_sprite.scale = Vector2(pixel_scale, pixel_scale)
	_outline_material.set_shader_parameter("outline_mode", outline_mode)
	_outline_material.set_shader_parameter("outline_color", outline_color)


func _render_stack() -> void:
	_dirty = false
	if not is_inside_tree() or _parts.is_empty():
		return
	_ensure_render_scaffolding()

	var yaw_rad: float = deg_to_rad(yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)

	var world_dz_per_slice: float = _resolve_world_dz_per_slice()
	var native_full_step: float = world_dz_per_slice * cos_p
	var native_eff_step: float = native_full_step * restack_spacing * slice_spread

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
	var raw_entries: Array[Dictionary] = []

	for p in _parts:
		var pid: String = str(p["id"])
		if not bool(_part_visibility.get(pid, true)) or p["color_tex"] == null:
			continue
		var node: Dictionary = resolved_by_id.get(pid, {})
		var wx: float = float(node.get("world_x", 0.0))
		var wy: float = float(node.get("world_y", 0.0))
		var w_yaw: float = float(node.get("world_yaw", 0.0))
		var ax: float = float(node.get("anchor_world_x", 0.0))
		var ay: float = float(node.get("anchor_world_y", 0.0))

		var rx: float = wx * cos_y - wy * sin_y
		var ry: float = wx * sin_y + wy * cos_y
		var anchor_sort_y: float = ax * sin_y + ay * cos_y

		raw_entries.append({
			"part": p,
			"world_x": wx,
			"world_y": wy,
			"rx": rx,
			"ry": ry,
			"sort_y": ry,
			"anchor_sort_y": anchor_sort_y,
			"world_yaw": w_yaw,
			"angle": yaw_rad + w_yaw,
			"eff_z_offset": int(node.get("eff_z_offset", p["z_offset"])),
			"frame_idx": int(node.get("frame_idx", 0)),
			"slices_per_frame": int(node.get("slices_per_frame", p["slices_per_frame"])),
			"scale_ratio": float(node.get("scale_ratio", 1.0)),
		})

	if raw_entries.is_empty():
		_hide_unused_rids(0, 0)
		if _shadow_group != null:
			_shadow_group.visible = false
		return

	var part_cache: Array[Dictionary] = _sort_entries_ancestor_aware(raw_entries, resolved_by_id)
	var min_z: int = 0
	for entry in part_cache:
		min_z = mini(min_z, int(entry["eff_z_offset"]))

	var draw_max_z: int = _max_z if z_cutaway < 0 else mini(_max_z, z_cutaway)
	draw_max_z = maxi(min_z + 1, draw_max_z)

	# 1. Ground Shadow Pass (Projected via CanvasGroup for zero double-darkening, Oval, or Off)
	var used_shadows: int = 0
	if _shadow_group != null:
		if shadow_mode == 2 or shadow_color.a <= 0.001:
			_shadow_group.visible = false
			if _oval_shadow_rid.is_valid():
				RenderingServer.canvas_item_set_visible(_oval_shadow_rid, false)
		elif shadow_mode == 1:
			_shadow_group.visible = true
			_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_color.a)
			if not _oval_shadow_rid.is_valid():
				_oval_shadow_rid = RenderingServer.canvas_item_create()
			RenderingServer.canvas_item_set_parent(_oval_shadow_rid, _shadow_group.get_canvas_item())
			RenderingServer.canvas_item_set_visible(_oval_shadow_rid, true)
			RenderingServer.canvas_item_clear(_oval_shadow_rid)

			var rad_x: float = float(_working_size.x) * 0.46 * pixel_scale
			var rad_y: float = float(_working_size.y) * 0.46 * pixel_scale
			var pts := PackedVector2Array()
			var segs: int = 28
			for si in range(segs):
				var th: float = (float(si) / float(segs)) * TAU
				var lx_p: float = cos(th) * rad_x
				var ly_p: float = sin(th) * rad_y
				var rx_p: float = lx_p * cos_y - ly_p * sin_y
				var ry_p: float = (lx_p * sin_y + ly_p * cos_y) * squash_y
				pts.append(Vector2(rx_p, ry_p + 2.0 * pixel_scale * 0.5))
			var solid_sh := Color(shadow_color.r, shadow_color.g, shadow_color.b, 1.0)
			RenderingServer.canvas_item_add_polygon(_oval_shadow_rid, pts, PackedColorArray([solid_sh]))
		else:
			_shadow_group.visible = true
			_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_color.a)
			if _oval_shadow_rid.is_valid():
				RenderingServer.canvas_item_set_visible(_oval_shadow_rid, false)
			_shadow_material.set_shader_parameter("shadow_rgb", Vector3(shadow_color.r, shadow_color.g, shadow_color.b))

			var throw_v: Dictionary = compute_shadow_throw_vector()
			var k_x: float = float(throw_v["kX"])
			var k_y: float = float(throw_v["kY"])
			var sh_parent: RID = _shadow_group.get_canvas_item()

			for z in range(min_z, draw_max_z):
				var z_phys: float = float(z) * world_dz_per_slice * restack_spacing * slice_spread
				for entry in part_cache:
					var p: Dictionary = entry["part"]
					var local_z: int = z - int(entry["eff_z_offset"])
					var spf: int = int(entry["slices_per_frame"])
					if local_z < 0 or local_z >= spf:
						continue
					var atlas_idx: int = int(entry["frame_idx"]) * spf + local_z
					var atlas: Dictionary = p["atlas"]
					var cols: int = int(atlas["cols"])
					var col: int = atlas_idx % cols
					var row: int = atlas_idx / cols
					var sw: int = int(p["slice_w"])
					var sh: int = int(p["slice_h"])
					var src_rect := Rect2(
						float(int(atlas["origin_x"]) + col * int(atlas["stride_x"])),
						float(int(atlas["origin_y"]) + row * int(atlas["stride_y"])),
						float(sw),
						float(sh)
					)
					var dst_rect := Rect2(-Vector2(p["pivot_xy"]), Vector2(float(sw), float(sh)))

					var sh_wx: float = float(entry["world_x"]) + z_phys * k_x
					var sh_wy: float = float(entry["world_y"]) + z_phys * k_y
					var sh_rx: float = sh_wx * cos_y - sh_wy * sin_y
					var sh_ry: float = sh_wx * sin_y + sh_wy * cos_y

					var s_rid: RID = _acquire_shadow_rid(used_shadows, sh_parent)
					used_shadows += 1
					RenderingServer.canvas_item_set_material(s_rid, _shadow_material.get_rid())
					RenderingServer.canvas_item_set_transform(
						s_rid,
						_make_slice_xform(
							roundf(sh_rx),
							roundf(sh_ry * squash_y),
							pixel_scale,
							squash_y,
							float(entry["angle"]),
							float(entry["scale_ratio"])
						)
					)
					RenderingServer.canvas_item_add_texture_rect_region(
						s_rid,
						dst_rect,
						(p["color_tex"] as Texture2D).get_rid(),
						src_rect
					)

	# 2. Configure either direct RenderingServer stack or post-stack SubViewport outline pass
	var draw_scale: float = pixel_scale
	var stack_parent: RID = get_canvas_item()
	if outline_mode > 0:
		var max_r: float = Vector2(float(_working_size.x), float(_working_size.y)).length() * 0.5
		for entry in part_cache:
			var p: Dictionary = entry["part"]
			var piv: Vector2 = p["pivot_xy"]
			var sw_f: float = float(p["slice_w"])
			var sh_f: float = float(p["slice_h"])
			var corner_r: float = Vector2(maxf(piv.x, sw_f - piv.x), maxf(piv.y, sh_f - piv.y)).length() * float(entry["scale_ratio"])
			var total_r: float = Vector2(float(entry["world_x"]), float(entry["world_y"])).length() + corner_r
			max_r = maxf(max_r, total_r)
		var margin: int = 6
		var half_w: int = int(ceilf(max_r)) + margin
		var down_h: int = int(ceilf(max_r * squash_y + maxf(0.0, float(-min_z)) * native_eff_step)) + margin
		var stack_span: float = maxf(0.0, float(draw_max_z - 1) * native_eff_step)
		var up_h: int = int(ceilf(max_r * squash_y + stack_span)) + margin
		_ensure_outline_pipeline(half_w * 2, up_h + down_h, half_w, up_h)
		draw_scale = 1.0
		stack_parent = _outline_vp_root.get_canvas_item()
	elif _outline_sprite != null:
		_outline_sprite.visible = false

	RenderingServer.canvas_item_set_parent(_stack_root_rid, stack_parent)

	# 3. Sub-slice fill prevents Venetian-blind gaps at low pitch; detaches smoothly during slice_spread
	var spread_detach: float = clampf((slice_spread - 1.0) / 0.22, 0.0, 1.0)
	var sub_fill_span: float = native_full_step * minf(1.0, restack_spacing) * (1.0 - spread_detach)
	var sub_draws: int = clampi(int(ceilf(sub_fill_span / 0.85)), 1, 4) if sub_fill_span > 0.001 else 1

	var used_slices: int = 0
	for z in range(min_z, draw_max_z):
		var z_y: float = float(z) * native_eff_step
		for entry in part_cache:
			var p: Dictionary = entry["part"]
			var local_z: int = z - int(entry["eff_z_offset"])
			var spf: int = int(entry["slices_per_frame"])
			if local_z < 0 or local_z >= spf:
				continue

			var atlas_idx: int = int(entry["frame_idx"]) * spf + local_z
			var atlas: Dictionary = p["atlas"]
			var cols: int = int(atlas["cols"])
			var col: int = atlas_idx % cols
			var row: int = atlas_idx / cols
			var sw: int = int(p["slice_w"])
			var sh: int = int(p["slice_h"])
			var src_rect := Rect2(
				float(int(atlas["origin_x"]) + col * int(atlas["stride_x"])),
				float(int(atlas["origin_y"]) + row * int(atlas["stride_y"])),
				float(sw),
				float(sh)
			)
			var dst_rect := Rect2(-Vector2(p["pivot_xy"]), Vector2(float(sw), float(sh)))
			var draw_x: float = roundf(float(entry["rx"]))
			var by_base: float = float(entry["ry"]) * squash_y
			var last_draw_y: float = INF

			for s in range(sub_draws):
				var sub_offset: float = (float(s) / float(sub_draws)) * sub_fill_span
				var draw_y: float = roundf(by_base - z_y - sub_offset)
				if draw_y == last_draw_y:
					continue
				last_draw_y = draw_y

				var rid: RID = _acquire_slice_rid(used_slices, _stack_root_rid)
				used_slices += 1
				RenderingServer.canvas_item_set_material(rid, (p["material"] as ShaderMaterial).get_rid())
				RenderingServer.canvas_item_set_transform(
					rid,
					_make_slice_xform(
						draw_x,
						draw_y,
						draw_scale,
						squash_y,
						float(entry["angle"]),
						float(entry["scale_ratio"])
					)
				)
				RenderingServer.canvas_item_add_texture_rect_region(
					rid,
					dst_rect,
					(p["color_tex"] as Texture2D).get_rid(),
					src_rect
				)

	_hide_unused_rids(used_slices, used_shadows)


func _resolve_socket_world_pos(socket: Dictionary, resolved_by_id: Dictionary) -> Dictionary:
	var req_pid: String = str(socket.get("parent_id", "base_hull"))
	var parent_node: Dictionary = resolved_by_id.get(req_pid, {})
	if parent_node.is_empty():
		parent_node = resolved_by_id.get("base_hull", {})
	if parent_node.is_empty() and not resolved_by_id.is_empty():
		var first_key: Variant = resolved_by_id.keys()[0]
		parent_node = resolved_by_id[first_key]

	var socket_yaw_rad: float = deg_to_rad(float(socket.get("yaw_deg", 0.0)))
	var aim_lx: float = -sin(socket_yaw_rad)
	var aim_ly: float = cos(socket_yaw_rad)
	var aim_lz: float = 0.0

	if parent_node.is_empty():
		return {
			"socket": socket,
			"parent_id": req_pid,
			"world_x": 0.0,
			"world_y": 0.0,
			"z_slice": 0.0,
			"aim_world_x": aim_lx,
			"aim_world_y": aim_ly,
			"aim_world_z": aim_lz,
			"aim_yaw_rad": socket_yaw_rad,
		}

	var world_dz_per_slice: float = maxf(1e-4, _resolve_world_dz_per_slice())
	var dz_ref: float = _canonical_dz if _canonical_dz > 0.0 else world_dz_per_slice
	var parent_part: Dictionary = parent_node["part"]

	var lx: float = 0.0
	var ly: float = 0.0
	var z_local: float = 0.0

	if bool(socket.get("has_local_offset", false)):
		var loc_off: Vector2 = socket["local_offset_px"]
		lx = loc_off.x
		ly = loc_off.y
		if bool(socket.get("has_local_z_slice", false)):
			z_local = float(socket["local_z_slice"])
		else:
			var z_base: float = float(parent_part.get("z_base_local", 0.0))
			z_local = z_base + (float(socket.get("local_z_px", 0.0)) * z_scale) / maxf(1e-4, dz_ref)
	else:
		var off1x: Vector2 = socket["offset_1x_px"]
		var part_baked_scale: float = float(parent_part.get("baked_layer_scale", 1.0))
		var eff_layer_scale: float = part_baked_scale * _export_scale
		lx = off1x.x * _scale_used * eff_layer_scale
		ly = off1x.y * _scale_used * eff_layer_scale
		var z_base: float = float(parent_part.get("z_base_local", 0.0))
		z_local = z_base + (float(socket.get("z_1x_px", 0.0)) * _scale_used * part_baked_scale * z_scale) / maxf(1e-4, dz_ref)

	# Exact 3D X/Y rotation around local Z pivot in isotropic dz space
	var xy_axis: String = str(parent_node.get("xy_axis", ""))
	if xy_axis == "x" or xy_axis == "y":
		var z_piv: float = float(parent_part.get("pivot_z_local", float(parent_node["slices_per_frame"]) * 0.5))
		var dz_phys: float = (z_local - z_piv) * world_dz_per_slice
		var ang: float = float(parent_node.get("xy_angle_rad", 0.0))
		var c: float = cos(ang)
		var s: float = sin(ang)
		if xy_axis == "x":
			var ry: float = ly * c - dz_phys * s
			var rz: float = ly * s + dz_phys * c
			ly = ry
			z_local = z_piv + rz / world_dz_per_slice
			var ary: float = aim_ly * c - aim_lz * s
			var arz: float = aim_ly * s + aim_lz * c
			aim_ly = ary
			aim_lz = arz
		else:
			var rx: float = lx * c + dz_phys * s
			var rz: float = -lx * s + dz_phys * c
			lx = rx
			z_local = z_piv + rz / world_dz_per_slice
			var arx: float = aim_lx * c + aim_lz * s
			var arz: float = -aim_lx * s + aim_lz * c
			aim_lx = arx
			aim_lz = arz

	var p_yaw: float = float(parent_node["world_yaw"])
	var cos_w: float = cos(p_yaw)
	var sin_w: float = sin(p_yaw)
	var world_x: float = float(parent_node["world_x"]) + (lx * cos_w - ly * sin_w)
	var world_y: float = float(parent_node["world_y"]) + (lx * sin_w + ly * cos_w)
	var z_slice: float = float(parent_node["eff_z_offset"]) + z_local

	return {
		"socket": socket,
		"parent_id": str(parent_part.get("id", req_pid)),
		"world_x": world_x,
		"world_y": world_y,
		"z_slice": z_slice,
		"aim_world_x": aim_lx * cos_w - aim_ly * sin_w,
		"aim_world_y": aim_lx * sin_w + aim_ly * cos_w,
		"aim_world_z": aim_lz,
		"aim_yaw_rad": p_yaw + socket_yaw_rad,
	}


func _compute_socket_occlusion_ray_aabb(
	socket_world: Dictionary,
	resolved_by_id: Dictionary,
	yaw_rad: float,
	pitch_rad: float,
	world_dz_per_slice: float
) -> bool:
	var socket: Dictionary = socket_world["socket"]
	var draw_layer: String = str(socket.get("draw_layer", "auto")).strip_edges().to_lower()
	if draw_layer == "front":
		return false
	if draw_layer == "back":
		return true
	if resolved_by_id.is_empty():
		return false

	var candidates: Array[String] = []
	if resolved_by_id.has("base_hull"):
		candidates.append("base_hull")
	var parent_id: String = str(socket_world.get("parent_id", ""))
	if not parent_id.is_empty() and parent_id != "base_hull":
		candidates.append(parent_id)

	var sin_p: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var px_scale: float = maxf(0.05, _scale_used * _export_scale)
	var eps_hit: float = 3.5 * px_scale
	var ins: float = 2.0 * px_scale

	for cid in candidates:
		if not resolved_by_id.has(cid):
			continue
		var occ: Dictionary = resolved_by_id[cid]
		var occ_part: Dictionary = occ.get("part", {})
		if occ_part.is_empty():
			continue

		# Skip union boxes of X/Y multi-frame parts
		var m: Dictionary = occ_part.get("motion", {})
		var axis: String = str(m.get("axis", "z")).strip_edges().to_lower()
		var fc: int = maxi(1, int(occ_part.get("frame_count", m.get("frame_count", 1))))
		if (axis == "x" or axis == "y") and fc > 1:
			continue

		var sw: float = float(occ_part.get("slice_w", 0))
		var sh: float = float(occ_part.get("slice_h", 0))
		if sw <= 0.0 or sh <= 0.0:
			continue

		var piv: Vector2 = occ_part.get("pivot_xy", Vector2(sw * 0.5, sh * 0.5))
		var sr: float = float(occ.get("scale_ratio", 1.0))
		var spf: float = float(occ.get("slices_per_frame", 1))
		var eff_z: float = float(occ.get("eff_z_offset", 0))

		var ins_z: float = minf(ins, 0.25 * spf * world_dz_per_slice)
		var x_min: float = -piv.x * sr + ins
		var x_max: float = (sw - piv.x) * sr - ins
		var y_min: float = -piv.y * sr + ins
		var y_max: float = (sh - piv.y) * sr - ins
		var z_min: float = eff_z * world_dz_per_slice + ins_z
		var z_max: float = (eff_z + spf) * world_dz_per_slice - ins_z
		if x_max <= x_min or y_max <= y_min or z_max <= z_min:
			continue

		var dx: float = float(socket_world["world_x"]) - float(occ["world_x"])
		var dy: float = float(socket_world["world_y"]) - float(occ["world_y"])
		var occ_yaw: float = float(occ["world_yaw"])
		var cos_o: float = cos(occ_yaw)
		var sin_o: float = sin(occ_yaw)
		var ox: float = dx * cos_o + dy * sin_o
		var oy: float = -dx * sin_o + dy * cos_o
		var oz: float = float(socket_world["z_slice"]) * world_dz_per_slice

		var a: float = yaw_rad + occ_yaw
		var dir_x: float = sin(a) * cos_p
		var dir_y: float = cos(a) * cos_p
		var dir_z: float = sin_p

		var t_enter: float = -INF
		var t_exit: float = INF
		var hit: bool = true
		var axes: Array = [
			[ox, dir_x, x_min, x_max],
			[oy, dir_y, y_min, y_max],
			[oz, dir_z, z_min, z_max],
		]

		for ax_data in axes:
			var o: float = float(ax_data[0])
			var d: float = float(ax_data[1])
			var b_min: float = float(ax_data[2])
			var b_max: float = float(ax_data[3])
			if absf(d) < 1e-9:
				if o < b_min or o > b_max:
					hit = false
					break
			else:
				var t1: float = (b_min - o) / d
				var t2: float = (b_max - o) / d
				if t1 > t2:
					var tmp: float = t1
					t1 = t2
					t2 = tmp
				if t1 > t_enter:
					t_enter = t1
				if t2 < t_exit:
					t_exit = t2
				if t_enter > t_exit:
					hit = false
					break

		if hit:
			var t_start: float = maxf(t_enter, 0.0)
			if t_exit >= t_start and (t_exit - t_start) > eps_hit:
				return true

	return false


func _project_socket_dict(socket_world: Dictionary, resolved_by_id: Dictionary) -> Dictionary:
	var yaw_rad: float = deg_to_rad(yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var sin_p: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)

	var world_dz_per_slice: float = maxf(1e-4, _resolve_world_dz_per_slice())
	var native_eff_step: float = world_dz_per_slice * cos_p * restack_spacing * slice_spread

	var wx: float = float(socket_world["world_x"])
	var wy: float = float(socket_world["world_y"])
	var zs: float = float(socket_world["z_slice"])
	var rx: float = wx * cos_y - wy * sin_y
	var ry: float = wx * sin_y + wy * cos_y

	var local_pos := Vector2(
		rx * pixel_scale,
		(ry * sin_p - zs * native_eff_step) * pixel_scale
	)
	var screen_pos: Vector2 = to_global(local_pos) if is_inside_tree() else (position + local_pos)

	var awx: float = float(socket_world["aim_world_x"])
	var awy: float = float(socket_world["aim_world_y"])
	var awz: float = float(socket_world["aim_world_z"])
	var fx: float = awx * cos_y - awy * sin_y
	var fy: float = awx * sin_y + awy * cos_y
	var fz: float = awz
	var screen_angle: float = atan2(fy * sin_p - fz * cos_p, fx)
	var depth: float = ry * cos_p + zs * world_dz_per_slice * sin_p

	var occluded: bool = _compute_socket_occlusion_ray_aabb(
		socket_world,
		resolved_by_id,
		yaw_rad,
		pitch_rad,
		world_dz_per_slice
	)

	var sock: Dictionary = socket_world["socket"]
	return {
		"socket_id": str(sock["id"]),
		"id": str(sock["id"]),
		"parent_id": str(socket_world["parent_id"]),
		"position": screen_pos,
		"local_position": local_pos,
		"screen_angle": screen_angle,
		"depth": depth,
		"occluded": occluded,
		"world_pos": Vector3(wx, wy, zs),
		"aim_yaw_rad": float(socket_world["aim_yaw_rad"]),
	}


## Resolve projected 2D position, `screen_angle`, `depth`, and `occluded` state for `socket_id`.
func get_socket_screen_pos(socket_id: String) -> Dictionary:
	var target_sock: Dictionary = {}
	for s in _sockets:
		if str(s["id"]) == socket_id:
			target_sock = s
			break
	if target_sock.is_empty():
		return {}

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
	var sw: Dictionary = _resolve_socket_world_pos(target_sock, resolved_by_id)
	return _project_socket_dict(sw, resolved_by_id)


## Trigger muzzle fire & per-instance part recoil, advancing alternating cursors.
## Returns projected socket dictionaries for every muzzle that fired.
func trigger_fire(part_id: String = "", fire_group: String = "") -> Array[Dictionary]:
	var fired: Array[Dictionary] = []
	if _sockets.is_empty():
		return fired

	var muzzles: Array[Dictionary] = []
	for s in _sockets:
		if str(s.get("kind", "muzzle")) != "muzzle":
			continue
		var pid: String = str(s.get("parent_id", "base_hull"))
		if not part_id.is_empty() and pid != part_id:
			continue
		var fg: String = str(s.get("fire_group", "main"))
		if not fire_group.is_empty() and fg != fire_group:
			continue
		muzzles.append(s)

	if muzzles.is_empty():
		return fired

	var by_parent: Dictionary = {}
	for s in muzzles:
		var pid: String = str(s.get("parent_id", "base_hull"))
		if not by_parent.has(pid):
			by_parent[pid] = []
		(by_parent[pid] as Array).append(s)

	var part_map: Dictionary = {}
	for p in _parts:
		part_map[str(p["id"])] = p

	var chosen_sockets: Array[Dictionary] = []
	for pid_key in by_parent.keys():
		var pid: String = str(pid_key)
		var group: Array = by_parent[pid]
		group.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var oa: int = int(a.get("fire_order", 0))
			var ob: int = int(b.get("fire_order", 0))
			if oa != ob:
				return oa < ob
			return str(a.get("id", "")) < str(b.get("id", ""))
		)

		var parent_part: Dictionary = part_map.get(pid, {})
		var rec: Dictionary = parent_part.get("recoil", {"enabled": false, "distance_px": 6.0, "duration_ms": 180, "fire_mode": "alternate"})
		var fire_mode: String = str(rec.get("fire_mode", "alternate"))

		var fired_group: Array = []
		if fire_mode == "simultaneous":
			fired_group = group
		else:
			var cursor_key: String = "%s:%s" % [pid, fire_group if not fire_group.is_empty() else "all"]
			var cur_idx: int = int(_fire_cursor_by_key.get(cursor_key, 0)) % group.size()
			fired_group = [group[cur_idx]]
			_fire_cursor_by_key[cursor_key] = (cur_idx + 1) % group.size()

		for ms in fired_group:
			chosen_sockets.append(ms)

		if bool(rec.get("enabled", false)):
			var dist: float = float(rec.get("distance_px", 0.0))
			var dur: float = float(rec.get("duration_ms", 180))
			if dist > 0.0:
				var sin_sum: float = 0.0
				var cos_sum: float = 0.0
				for ms in fired_group:
					var rad: float = deg_to_rad(float(ms.get("yaw_deg", 0.0)))
					sin_sum += sin(rad)
					cos_sum += cos(rad)
				_recoil_by_part[pid] = {
					"elapsed_ms": 0.0,
					"duration_ms": dur,
					"distance_px": dist,
					"aim_yaw_rad": atan2(sin_sum, cos_sum),
				}

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
	for sock in chosen_sockets:
		var sw: Dictionary = _resolve_socket_world_pos(sock, resolved_by_id)
		fired.append(_project_socket_dict(sw, resolved_by_id))

	_mark_dirty()
	return fired
