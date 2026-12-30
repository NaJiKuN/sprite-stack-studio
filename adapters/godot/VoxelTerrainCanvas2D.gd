@tool
class_name VoxelTerrainCanvas2D
extends Node2D

## VoxelStack Studio v1.5.8 — Single-Draw-Call 2D Voxel Terrain Renderer.
## Renders an entire `vsmap/1` heightfield with 360° camera parity to `SpriteStack2D`,
## vertical cliff side-walls with 1-step bisection, rotated `NORMAL` for Godot 4.4
## `PointLight2D`, live craters with local topological river flooding, and foreground
## cliff occlusion sync for `SpriteStack2D` units.
##
## Architecture: `0` child nodes, `0` manual RenderingServer RIDs, `1` Draw Call (`draw_rect`).

const Q10_SCALE: int = 1024
const NO_WATER_Z: float = -900.0
const SHADER_PATH := "res://voxel_terrain_canvas2d.gdshader"

const BIOME_PRESETS: Dictionary = {
	"temperate": {
		"c0": Vector3(0.32, 0.46, 0.24),
		"c1": Vector3(0.46, 0.42, 0.28),
		"c2": Vector3(0.30, 0.31, 0.33),
		"c3": Vector3(0.42, 0.41, 0.39),
		"water_shallow": Vector3(0.20, 0.52, 0.62),
		"water_deep": Vector3(0.07, 0.22, 0.34),
		"foam": Vector3(0.84, 0.91, 0.94),
		"strata_dark": Vector3(0.22, 0.21, 0.20),
		"water_level_z": 0.0,
	},
	"desert": {
		"c0": Vector3(0.64, 0.54, 0.38),
		"c1": Vector3(0.54, 0.43, 0.28),
		"c2": Vector3(0.34, 0.31, 0.28),
		"c3": Vector3(0.48, 0.38, 0.29),
		"water_shallow": Vector3(0.24, 0.54, 0.56),
		"water_deep": Vector3(0.08, 0.24, 0.30),
		"foam": Vector3(0.90, 0.89, 0.82),
		"strata_dark": Vector3(0.30, 0.22, 0.16),
		"water_level_z": 0.0,
	},
	"arctic": {
		"c0": Vector3(0.66, 0.72, 0.78),
		"c1": Vector3(0.46, 0.54, 0.62),
		"c2": Vector3(0.26, 0.29, 0.34),
		"c3": Vector3(0.34, 0.38, 0.44),
		"water_shallow": Vector3(0.26, 0.52, 0.68),
		"water_deep": Vector3(0.08, 0.20, 0.36),
		"foam": Vector3(0.92, 0.96, 1.00),
		"strata_dark": Vector3(0.20, 0.24, 0.30),
		"water_level_z": 0.0,
	},
	"archipelago": {
		"c0": Vector3(0.58, 0.53, 0.38),
		"c1": Vector3(0.28, 0.46, 0.26),
		"c2": Vector3(0.32, 0.32, 0.34),
		"c3": Vector3(0.42, 0.40, 0.38),
		"water_shallow": Vector3(0.18, 0.60, 0.68),
		"water_deep": Vector3(0.05, 0.24, 0.40),
		"foam": Vector3(0.90, 0.96, 0.98),
		"strata_dark": Vector3(0.24, 0.22, 0.20),
		"water_level_z": 0.0,
	},
	"urban_ruins": {
		"c0": Vector3(0.36, 0.37, 0.38),
		"c1": Vector3(0.28, 0.34, 0.25),
		"c2": Vector3(0.22, 0.23, 0.26),
		"c3": Vector3(0.46, 0.44, 0.41),
		"water_shallow": Vector3(0.22, 0.36, 0.40),
		"water_deep": Vector3(0.08, 0.14, 0.20),
		"foam": Vector3(0.76, 0.80, 0.82),
		"strata_dark": Vector3(0.16, 0.16, 0.18),
		"water_level_z": 0.0,
	},
}

@export var camera_center_vs: Vector2 = Vector2.ZERO:
	set(value):
		camera_center_vs = value
		_sync_camera_uniforms()
		_request_redraw()

@export_range(0.0, 360.0, 0.5) var camera_yaw_deg: float = 0.0:
	set(value):
		camera_yaw_deg = value if is_finite(value) else 0.0
		_sync_camera_uniforms()
		_request_redraw()

@export_range(15.0, 80.0, 0.5) var pitch_deg: float = 42.8:
	set(value):
		pitch_deg = clampf(value if is_finite(value) else 42.8, 15.0, 80.0)
		_sync_camera_uniforms()
		_request_redraw()

@export_range(1.0, 8.0, 1.0) var pixel_scale: float = 2.0:
	set(value):
		pixel_scale = clampf(value if is_finite(value) else 2.0, 1.0, 8.0)
		_sync_camera_uniforms()
		_update_draw_rect(true)

@export_range(0.5, 8.0, 0.5) var voxel_snap_xy: float = 2.0:
	set(value):
		voxel_snap_xy = clampf(value if is_finite(value) else 2.0, 0.5, 8.0)
		_sync_camera_uniforms()
		_request_redraw()

@export_range(0.5, 8.0, 0.25) var voxel_step_z: float = 1.5:
	set(value):
		voxel_step_z = clampf(value if is_finite(value) else 1.5, 0.5, 8.0)
		_sync_camera_uniforms()
		_request_redraw()

@export_range(0.0, 360.0, 1.0) var sun_az_deg: float = 315.0:
	set(value):
		sun_az_deg = value if is_finite(value) else 315.0
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(5.0, 89.0, 1.0) var sun_elev_deg: float = 56.5:
	set(value):
		sun_elev_deg = clampf(value if is_finite(value) else 56.5, 5.0, 89.0)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var shadow_strength: float = 0.56:
	set(value):
		shadow_strength = clampf(value if is_finite(value) else 0.56, 0.0, 1.0)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0, 8, 1) var shading_bands: int = 5:
	set(value):
		shading_bands = clampi(value, 0, 8)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var hue_shift_strength: float = 0.34:
	set(value):
		hue_shift_strength = clampf(value if is_finite(value) else 0.34, 0.0, 1.0)
		_sync_lighting_uniforms()
		_request_redraw()

@export var animate_water: bool = true:
	set(value):
		animate_water = value
		_sync_lighting_uniforms()
		_request_redraw()

@export var unit_occlusion_enabled: bool = true
@export_range(0.0, 1.0, 0.01) var unit_occlusion_alpha: float = 0.28

# Map state (CPU source of truth)
var _loaded: bool = false
var _biome: String = "temperate"
var _grid_w: int = 0
var _grid_h: int = 0
var _splat_size: int = 0
var _cell_size: float = 8.0
var _world_half_w: float = 0.0
var _world_half_d: float = 0.0
var _water_level_z: float = 0.0
var _z_min_vox: float = -32.0
var _z_max_vox: float = 64.0
var _crater_count: int = 0
var _vram_bytes: int = 0

var _heights: PackedFloat32Array = PackedFloat32Array()
var _wet_mask: PackedByteArray = PackedByteArray()
var _height_wet_buf: PackedFloat32Array = PackedFloat32Array()
var _scorch_buf: PackedByteArray = PackedByteArray()

var _height_wet_img: Image = null
var _height_wet_tex: ImageTexture = null
var _splat_img: Image = null
var _splat_tex: ImageTexture = null
var _scorch_img: Image = null
var _scorch_tex: ImageTexture = null

var _shader: Shader = null
var _material: ShaderMaterial = null
var _draw_rect: Rect2 = Rect2(-640.0, -360.0, 1280.0, 720.0)
var _has_draw_rect: bool = false
var _time_sec: float = 0.0


func _init() -> void:
	z_index = -2
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_ensure_material()


func _enter_tree() -> void:
	_ensure_material()
	_sync_all_uniforms()
	_update_draw_rect(true)
	set_process(true)


func _ready() -> void:
	_ensure_material()
	_sync_all_uniforms()
	_update_draw_rect(true)


func _process(delta: float) -> void:
	if animate_water and _loaded:
		_time_sec += delta
		if _material != null:
			_material.set_shader_parameter("time_sec", _time_sec)
	_update_draw_rect(false)


func _draw() -> void:
	if not _loaded:
		return
	if not _has_draw_rect:
		_draw_rect = _compute_visible_local_rect()
		_has_draw_rect = true
	draw_rect(_draw_rect, Color.WHITE)


func _load_terrain_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("voxel_terrain_canvas2d.gdshader"))
	candidates.append(SHADER_PATH)
	candidates.append("res://adapters/godot/voxel_terrain_canvas2d.gdshader")
	for cand in candidates:
		if ResourceLoader.exists(cand):
			var res: Resource = ResourceLoader.load(cand)
			if res is Shader:
				return res as Shader
		if FileAccess.file_exists(cand):
			var code: String = FileAccess.get_file_as_string(cand)
			if not code.is_empty():
				var sh := Shader.new()
				sh.code = code
				return sh
	return null


func _ensure_material() -> void:
	if _shader == null:
		_shader = _load_terrain_shader()
	if _material == null:
		_material = ShaderMaterial.new()
		if _shader != null:
			_material.shader = _shader
		material = _material
	elif material != _material:
		material = _material


func _compute_visible_local_rect() -> Rect2:
	var vp_size := Vector2(1280.0, 720.0)
	var inv_canvas := Transform2D.IDENTITY
	if is_inside_tree():
		var vp: Viewport = get_viewport()
		if vp != null:
			var vs: Vector2 = vp.get_visible_rect().size
			if vs.x > 1.0 and vs.y > 1.0:
				vp_size = vs
		inv_canvas = get_canvas_transform().affine_inverse()
	var inv_local: Transform2D = get_global_transform().affine_inverse() * inv_canvas
	var p0: Vector2 = inv_local * Vector2.ZERO
	var p1: Vector2 = inv_local * Vector2(vp_size.x, 0.0)
	var p2: Vector2 = inv_local * Vector2(0.0, vp_size.y)
	var p3: Vector2 = inv_local * vp_size
	var min_p := Vector2(
		minf(minf(p0.x, p1.x), minf(p2.x, p3.x)),
		minf(minf(p0.y, p1.y), minf(p2.y, p3.y))
	)
	var max_p := Vector2(
		maxf(maxf(p0.x, p1.x), maxf(p2.x, p3.x)),
		maxf(maxf(p0.y, p1.y), maxf(p2.y, p3.y))
	)
	var ps: float = maxf(1.0, pixel_scale)
	var margin: float = ps * 4.0
	min_p = ((min_p - Vector2(margin, margin)) / ps).floor() * ps
	max_p = ((max_p + Vector2(margin, margin)) / ps).ceil() * ps
	return Rect2(min_p, (max_p - min_p).max(Vector2(ps, ps)))


func _update_draw_rect(force: bool) -> void:
	var new_rect: Rect2 = _compute_visible_local_rect()
	if force or not _has_draw_rect or not new_rect.is_equal_approx(_draw_rect):
		_draw_rect = new_rect
		_has_draw_rect = true
		queue_redraw()


func _request_redraw() -> void:
	if is_inside_tree():
		_update_draw_rect(true)
	else:
		queue_redraw()


static func _arr_to_vec3(v: Variant, fallback: Vector3) -> Vector3:
	if v is Array and (v as Array).size() >= 3:
		var a: Array = v as Array
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return fallback


func _compute_sun_dir_world() -> Vector3:
	var az_rad: float = deg_to_rad(sun_az_deg)
	var el_rad: float = deg_to_rad(sun_elev_deg)
	return Vector3(
		cos(el_rad) * cos(az_rad),
		cos(el_rad) * sin(az_rad),
		sin(el_rad)
	)


func _sync_camera_uniforms() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("cam_center_xy", camera_center_vs)
	_material.set_shader_parameter("cam_yaw_rad", deg_to_rad(camera_yaw_deg))
	_material.set_shader_parameter("pitch_rad", deg_to_rad(clampf(pitch_deg, 15.0, 80.0)))
	_material.set_shader_parameter("pixel_scale", maxf(1.0, pixel_scale))
	_material.set_shader_parameter("voxel_snap_xy", voxel_snap_xy)
	_material.set_shader_parameter("voxel_step_z", voxel_step_z)


func _sync_lighting_uniforms() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("sun_dir_world", _compute_sun_dir_world())
	_material.set_shader_parameter("shadow_strength", shadow_strength)
	_material.set_shader_parameter("shading_bands", shading_bands)
	_material.set_shader_parameter("hue_shift_strength", hue_shift_strength)
	_material.set_shader_parameter("animate_water", animate_water)
	_material.set_shader_parameter("time_sec", _time_sec)


func _sync_biome_uniforms(bcols: Dictionary) -> void:
	if _material == null:
		return
	var preset: Dictionary = BIOME_PRESETS.get(_biome, BIOME_PRESETS["temperate"])
	_material.set_shader_parameter("biome_c0", _arr_to_vec3(bcols.get("c0", null), preset["c0"]))
	_material.set_shader_parameter("biome_c1", _arr_to_vec3(bcols.get("c1", null), preset["c1"]))
	_material.set_shader_parameter("biome_c2", _arr_to_vec3(bcols.get("c2", null), preset["c2"]))
	_material.set_shader_parameter("biome_c3", _arr_to_vec3(bcols.get("c3", null), preset["c3"]))
	_material.set_shader_parameter("water_shallow_rgb", preset["water_shallow"])
	_material.set_shader_parameter("water_deep_rgb", preset["water_deep"])
	_material.set_shader_parameter("foam_rgb", preset["foam"])
	_material.set_shader_parameter("strata_dark_rgb", preset["strata_dark"])


func _sync_grid_uniforms() -> void:
	if _material == null or not _loaded:
		return
	_material.set_shader_parameter("heights_wet_tex", _height_wet_tex)
	_material.set_shader_parameter("splat_tex", _splat_tex)
	_material.set_shader_parameter("scorch_tex", _scorch_tex)
	_material.set_shader_parameter("map_min_xy", Vector2(-_world_half_w, -_world_half_d))
	_material.set_shader_parameter("map_size_xy", Vector2(float(_grid_w - 1) * _cell_size, float(_grid_h - 1) * _cell_size))
	_material.set_shader_parameter("grid_dims", Vector2(float(_grid_w), float(_grid_h)))
	_material.set_shader_parameter("cell_size_vox", _cell_size)
	_material.set_shader_parameter("z_min_vox", _z_min_vox)
	_material.set_shader_parameter("z_max_vox", _z_max_vox)
	_material.set_shader_parameter("water_level_z", _water_level_z)


func _sync_all_uniforms() -> void:
	_sync_camera_uniforms()
	_sync_lighting_uniforms()
	if _loaded:
		_sync_grid_uniforms()


## Load a `vsmap/1` JSON file with strict RFC-1950 validation.
func load_vsmap(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {"ok": false, "error": "Map file not found: %s" % path}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "Failed to open map file: %s" % path}
	var txt: String = f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "Invalid JSON object in map file: %s" % path}
	return load_vsmap_dict(parsed as Dictionary)


## Load a `vsmap/1` Dictionary with strict RFC-1950 `decompress_dynamic(expected + 1)` guards.
func load_vsmap_dict(data: Dictionary) -> Dictionary:
	if str(data.get("schema", "")) != "vsmap/1":
		return {"ok": false, "error": "Unsupported map schema: %s" % str(data.get("schema", ""))}
	var gw: int = int(data.get("grid_w", 0))
	var gd: int = int(data.get("grid_d", 0))
	if gw < 2 or gd < 2 or gw > 513 or gd > 513:
		return {"ok": false, "error": "grid_w/grid_d out of bounds [2..513]: %dx%d" % [gw, gd]}
	var c_q10: int = int(data.get("cell_size_q10", 0))
	if c_q10 <= 0:
		return {"ok": false, "error": "Invalid cell_size_q10: %d" % c_q10}
	var s_sz: int = int(data.get("splat_size", 0))
	if s_sz < 16 or s_sz > 512:
		return {"ok": false, "error": "splat_size out of bounds [16..512]: %d" % s_sz}

	var expected_h: int = gw * gd * 4
	if int(data.get("heights_q10_bytes", -1)) != expected_h:
		return {"ok": false, "error": "heights_q10_bytes mismatch"}
	var h_b64: String = str(data.get("heights_q10_i32_zlib_b64", ""))
	var max_zlib_h: int = expected_h + (expected_h >> 12) + (expected_h >> 14) + 32
	var max_b64_h: int = ((max_zlib_h + 2) / 3) * 4 + 16
	if h_b64.is_empty() or h_b64.length() > max_b64_h:
		return {"ok": false, "error": "heights Base64 length exceeds RFC-1950 cap"}
	var comp_h: PackedByteArray = Marshalls.base64_to_raw(h_b64)
	if comp_h.is_empty() or comp_h.size() > max_zlib_h:
		return {"ok": false, "error": "Compressed heights size invalid"}
	var raw_h: PackedByteArray = comp_h.decompress_dynamic(expected_h + 1, FileAccess.COMPRESSION_DEFLATE)
	if raw_h.size() != expected_h:
		return {"ok": false, "error": "Decompressed heights byte count mismatch (got %d, expected %d)" % [raw_h.size(), expected_h]}

	var expected_s: int = s_sz * s_sz * 4
	if int(data.get("splat_rgba8_bytes", -1)) != expected_s:
		return {"ok": false, "error": "splat_rgba8_bytes mismatch"}
	var s_b64: String = str(data.get("splat_rgba8_zlib_b64", ""))
	var max_zlib_s: int = expected_s + (expected_s >> 12) + (expected_s >> 14) + 32
	var max_b64_s: int = ((max_zlib_s + 2) / 3) * 4 + 16
	if s_b64.is_empty() or s_b64.length() > max_b64_s:
		return {"ok": false, "error": "splat Base64 length exceeds RFC-1950 cap"}
	var comp_s: PackedByteArray = Marshalls.base64_to_raw(s_b64)
	if comp_s.is_empty() or comp_s.size() > max_zlib_s:
		return {"ok": false, "error": "Compressed splat size invalid"}
	var raw_s: PackedByteArray = comp_s.decompress_dynamic(expected_s + 1, FileAccess.COMPRESSION_DEFLATE)
	if raw_s.size() != expected_s:
		return {"ok": false, "error": "Decompressed splat byte count mismatch (got %d, expected %d)" % [raw_s.size(), expected_s]}

	# Atomic commit after all checks pass
	_ensure_material()
	var n: int = gw * gd
	var inv_q10: float = 1.0 / float(Q10_SCALE)
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	spb.data_array = raw_h

	var new_heights := PackedFloat32Array()
	new_heights.resize(n)
	var h_min: float = INF
	var h_max: float = -INF
	for i in range(n):
		var hv: float = float(spb.get_32()) * inv_q10
		new_heights[i] = hv
		if hv < h_min:
			h_min = hv
		if hv > h_max:
			h_max = hv

	var biome_key: String = str(data.get("biome", "temperate")).to_lower()
	if not BIOME_PRESETS.has(biome_key):
		biome_key = "temperate"
	var preset: Dictionary = BIOME_PRESETS[biome_key]
	var wl_q10: int = int(data.get("water_level_q10", int(round(float(preset["water_level_z"]) * float(Q10_SCALE)))))
	var wl_z: float = float(wl_q10) * inv_q10

	var new_wet := PackedByteArray()
	new_wet.resize(n)
	var new_hw := PackedFloat32Array()
	new_hw.resize(n * 2)
	var has_water: bool = wl_z > NO_WATER_Z
	for i in range(n):
		var hv: float = new_heights[i]
		var wv: int = 1 if (has_water and hv < wl_z) else 0
		new_wet[i] = wv
		new_hw[i * 2] = hv
		new_hw[i * 2 + 1] = float(wv)

	var new_scorch := PackedByteArray()
	new_scorch.resize(n)
	new_scorch.fill(0)

	var same_grid: bool = (_loaded and _grid_w == gw and _grid_h == gd and _height_wet_tex != null and _scorch_tex != null)
	var same_splat: bool = (_loaded and _splat_size == s_sz and _splat_tex != null)

	_biome = biome_key
	_grid_w = gw
	_grid_h = gd
	_splat_size = s_sz
	_cell_size = float(c_q10) * inv_q10
	_world_half_w = float(_grid_w - 1) * _cell_size * 0.5
	_world_half_d = float(_grid_h - 1) * _cell_size * 0.5
	_water_level_z = wl_z
	_z_min_vox = minf(h_min - 8.0, (wl_z - 8.0) if has_water else (h_min - 8.0))
	_z_max_vox = maxf(h_max + 4.0, (wl_z + 8.0) if has_water else (h_max + 4.0))
	_heights = new_heights
	_wet_mask = new_wet
	_height_wet_buf = new_hw
	_scorch_buf = new_scorch
	_crater_count = 0

	var hw_bytes: PackedByteArray = _height_wet_buf.to_byte_array()
	var splat_bytes: PackedByteArray = raw_s.duplicate()
	if same_grid:
		_height_wet_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, hw_bytes)
		_height_wet_tex.update(_height_wet_img)
		_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
		_scorch_tex.update(_scorch_img)
	else:
		_height_wet_img = Image.create_from_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, hw_bytes)
		_height_wet_tex = ImageTexture.create_from_image(_height_wet_img)
		_scorch_img = Image.create_from_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
		_scorch_tex = ImageTexture.create_from_image(_scorch_img)

	if same_splat:
		_splat_img.set_data(_splat_size, _splat_size, false, Image.FORMAT_RGBA8, splat_bytes)
		_splat_tex.update(_splat_img)
	else:
		_splat_img = Image.create_from_data(_splat_size, _splat_size, false, Image.FORMAT_RGBA8, splat_bytes)
		_splat_tex = ImageTexture.create_from_image(_splat_img)

	_vram_bytes = hw_bytes.size() + splat_bytes.size() + _scorch_buf.size()

	var lighting_raw: Variant = data.get("lighting", {})
	if lighting_raw is Dictionary:
		var ld: Dictionary = lighting_raw as Dictionary
		if ld.has("sun_az_deg"):
			sun_az_deg = float(ld["sun_az_deg"])
		if ld.has("sun_el_deg"):
			sun_elev_deg = float(ld["sun_el_deg"])
		if ld.has("shadow_strength"):
			shadow_strength = float(ld["shadow_strength"])
		if ld.has("shading_bands"):
			shading_bands = int(ld["shading_bands"])
		if ld.has("hue_shift_strength"):
			hue_shift_strength = float(ld["hue_shift_strength"])

	var bcols: Dictionary = {}
	var bcols_raw: Variant = data.get("biome_colors", {})
	if bcols_raw is Dictionary:
		bcols = bcols_raw as Dictionary

	_loaded = true
	_sync_grid_uniforms()
	_sync_biome_uniforms(bcols)
	_sync_lighting_uniforms()
	_sync_camera_uniforms()
	_request_redraw()
	return {
		"ok": true,
		"biome": _biome,
		"grid_w": _grid_w,
		"grid_h": _grid_h,
		"vram_bytes": _vram_bytes,
		"water_level_z": _water_level_z,
	}


func _is_world_in_bounds(world_xy: Vector2) -> bool:
	return (
		world_xy.x >= -_world_half_w
		and world_xy.x <= _world_half_w
		and world_xy.y >= -_world_half_d
		and world_xy.y <= _world_half_d
	)


## Bilinear height sample in voxel units.
func sample_height(wx: float, wy: float) -> float:
	if not _loaded or _heights.is_empty():
		return 0.0
	var gx: float = clampf((wx + _world_half_w) / _cell_size, 0.0, float(_grid_w - 1))
	var gy: float = clampf((wy + _world_half_d) / _cell_size, 0.0, float(_grid_h - 1))
	var ix0: int = clampi(int(floor(gx)), 0, _grid_w - 1)
	var iy0: int = clampi(int(floor(gy)), 0, _grid_h - 1)
	var ix1: int = mini(ix0 + 1, _grid_w - 1)
	var iy1: int = mini(iy0 + 1, _grid_h - 1)
	var tx: float = gx - float(ix0)
	var ty: float = gy - float(iy0)
	var h00: float = _heights[iy0 * _grid_w + ix0]
	var h10: float = _heights[iy0 * _grid_w + ix1]
	var h01: float = _heights[iy1 * _grid_w + ix0]
	var h11: float = _heights[iy1 * _grid_w + ix1]
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), ty)


## Returns true if the cell at `(wx, wy)` is connected to the river/water basin and submerged.
func is_flooded(wx: float, wy: float) -> bool:
	if not _loaded or _wet_mask.is_empty() or _water_level_z <= NO_WATER_Z:
		return false
	var ix: int = clampi(int(round((wx + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy: int = clampi(int(round((wy + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var idx: int = iy * _grid_w + ix
	return _wet_mask[idx] != 0 and _heights[idx] < _water_level_z


## Deform terrain in-place with a crater bowl, subtle rim, scorch mark, and local river BFS flood.
func carve_crater(world_xy: Vector2, radius_vox: float, depth_vox: float, rim_vox: float = 1.5) -> Dictionary:
	if not _loaded or _heights.is_empty() or radius_vox <= 0.0 or depth_vox <= 0.0:
		return {"ok": false, "breached_water": false, "flooded_cells": 0, "dirty_rect": Rect2i(), "update_ms": 0.0}

	var outer_r: float = radius_vox * 1.35
	var ix0: int = clampi(int(floor((world_xy.x - outer_r + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + outer_r + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - outer_r + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + outer_r + _world_half_d) / _cell_size)), 0, _grid_h - 1)

	var inv_r: float = 1.0 / maxf(1e-4, radius_vox)
	var has_water: bool = _water_level_z > NO_WATER_Z
	var z_min_changed: bool = false
	var z_max_changed: bool = false
	var touched: int = 0

	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * _cell_size - _world_half_d
		var dy: float = wy - world_xy.y
		var row_off: int = iy * _grid_w
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * _cell_size - _world_half_w
			var dx: float = wx - world_xy.x
			var rn: float = sqrt(dx * dx + dy * dy) * inv_r
			if rn >= 1.35:
				continue
			var idx: int = row_off + ix
			touched += 1
			if rn < 1.0:
				var bowl: float = pow(1.0 - rn * rn, 1.5)
				var nh: float = maxf(-56.0, _heights[idx] - depth_vox * bowl)
				_heights[idx] = nh
				_height_wet_buf[idx * 2] = nh
				if nh - 4.0 < _z_min_vox:
					_z_min_vox = nh - 4.0
					z_min_changed = true
			elif rim_vox > 0.001:
				var rim_u: float = (rn - 1.0) / 0.35
				var nh: float = minf(180.0, _heights[idx] + rim_vox * sin(PI * rim_u))
				_heights[idx] = nh
				_height_wet_buf[idx * 2] = nh
				if nh + 4.0 > _z_max_vox:
					_z_max_vox = nh + 4.0
					z_max_changed = true
				if has_water and nh >= _water_level_z:
					_wet_mask[idx] = 0
					_height_wet_buf[idx * 2 + 1] = 0.0
			if rn < 1.25:
				var sc_val: int = clampi(int(round(255.0 * (1.0 - rn / 1.25))), 0, 255)
				if sc_val > _scorch_buf[idx]:
					_scorch_buf[idx] = sc_val

	# Local topological BFS flood propagation from existing neighboring wet cells only.
	var breached_water: bool = false
	var flooded_cells: int = 0
	if has_water:
		var bx0: int = maxi(0, ix0 - 1)
		var bx1: int = mini(_grid_w - 1, ix1 + 1)
		var by0: int = maxi(0, iy0 - 1)
		var by1: int = mini(_grid_h - 1, iy1 + 1)
		var queue: Array[Vector2i] = []
		for iy in range(by0, by1 + 1):
			var row_off: int = iy * _grid_w
			for ix in range(bx0, bx1 + 1):
				var idx: int = row_off + ix
				if _wet_mask[idx] != 0 and _heights[idx] < _water_level_z:
					queue.append(Vector2i(ix, iy))
		const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		var head: int = 0
		while head < queue.size():
			var cur: Vector2i = queue[head]
			head += 1
			for d4 in DIRS:
				var nx: int = cur.x + d4.x
				var ny: int = cur.y + d4.y
				if nx < 0 or nx >= _grid_w or ny < 0 or ny >= _grid_h:
					continue
				var nidx: int = ny * _grid_w + nx
				if _wet_mask[nidx] == 0 and _heights[nidx] < _water_level_z:
					_wet_mask[nidx] = 1
					_height_wet_buf[nidx * 2 + 1] = 1.0
					breached_water = true
					flooded_cells += 1
					queue.append(Vector2i(nx, ny))

	var t0: int = Time.get_ticks_usec()
	_height_wet_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, _height_wet_buf.to_byte_array())
	_height_wet_tex.update(_height_wet_img)
	_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
	_scorch_tex.update(_scorch_img)
	if z_min_changed and _material != null:
		_material.set_shader_parameter("z_min_vox", _z_min_vox)
	if z_max_changed and _material != null:
		_material.set_shader_parameter("z_max_vox", _z_max_vox)
	var update_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0

	_crater_count += 1
	return {
		"ok": touched > 0,
		"breached_water": breached_water,
		"flooded_cells": flooded_cells,
		"dirty_rect": Rect2i(ix0, iy0, ix1 - ix0 + 1, iy1 - iy0 + 1),
		"update_ms": update_ms,
		"crater_count": _crater_count,
	}


## Forward projection matching `SpriteStack2D.gd` identically.
func world_to_canvas_pos(world_vs: Vector3) -> Vector2:
	var yaw_rad: float = deg_to_rad(camera_yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var dx: float = world_vs.x - camera_center_vs.x
	var dy: float = world_vs.y - camera_center_vs.y
	var rx: float = dx * cos_y - dy * sin_y
	var ry: float = dx * sin_y + dy * cos_y
	var sy: float = ry * squash_y - world_vs.z * cos_p
	return Vector2(rx, sy) * maxf(0.001, pixel_scale)


func _art_px_to_world_xy_at_z(art_px: Vector2, z: float, cos_y: float, sin_y: float, squash_y: float, cos_p: float) -> Vector2:
	var ry: float = (art_px.y + z * cos_p) / maxf(0.15, squash_y)
	return Vector2(
		camera_center_vs.x + (art_px.x * cos_y + ry * sin_y),
		camera_center_vs.y + (-art_px.x * sin_y + ry * cos_y)
	)


## Inverse top-down raymarch with binary bisection matching `voxel_terrain_canvas2d.gdshader`.
func canvas_to_world_pos(canvas_pos: Vector2) -> Vector3:
	var yaw_rad: float = deg_to_rad(camera_yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var art_px: Vector2 = canvas_pos / maxf(0.001, pixel_scale)

	if not _loaded:
		var w0: Vector2 = _art_px_to_world_xy_at_z(art_px, 0.0, cos_y, sin_y, squash_y, cos_p)
		return Vector3(w0.x, w0.y, 0.0)

	var z_hi: float = _z_max_vox
	var z_lo: float = _z_min_vox
	var steps: int = 160
	var dz: float = (z_hi - z_lo) / float(steps)
	var z_prev: float = z_hi

	for i in range(steps + 1):
		var z_curr: float = z_hi - float(i) * dz
		var w_curr: Vector2 = _art_px_to_world_xy_at_z(art_px, z_curr, cos_y, sin_y, squash_y, cos_p)
		if _is_world_in_bounds(w_curr):
			var h_curr: float = sample_height(w_curr.x, w_curr.y)
			if h_curr >= z_curr:
				# Refine hit crossing with binary bisection (exact for both top surfaces and cliff walls).
				var lo: float = z_curr
				var hi: float = z_prev
				for _b in range(6):
					var mid: float = 0.5 * (lo + hi)
					var w_mid: Vector2 = _art_px_to_world_xy_at_z(art_px, mid, cos_y, sin_y, squash_y, cos_p)
					if _is_world_in_bounds(w_mid) and sample_height(w_mid.x, w_mid.y) >= mid:
						lo = mid
					else:
						hi = mid
				var hit_z: float = 0.5 * (lo + hi)
				var hit_w: Vector2 = _art_px_to_world_xy_at_z(art_px, hit_z, cos_y, sin_y, squash_y, cos_p)
				return Vector3(hit_w.x, hit_w.y, hit_z)
		z_prev = z_curr

	var fallback_z: float = _water_level_z if _water_level_z > NO_WATER_Z else 0.0
	var wf: Vector2 = _art_px_to_world_xy_at_z(art_px, fallback_z, cos_y, sin_y, squash_y, cos_p)
	return Vector3(wf.x, wf.y, fallback_z)


## March along the exact 360° camera sightline from `world_vs` toward the camera
## to detect foreground cliff occlusion blocking a unit of height `unit_height_vox`.
func compute_unit_occlusion(world_vs: Vector3, unit_height_vox: float = 12.0) -> Dictionary:
	if not _loaded:
		return {
			"occluded": false,
			"occluded_ratio": 0.0,
			"occluded_z_vox": 0.0,
			"blocker_height_vox": 0.0,
		}
	var yaw_rad: float = deg_to_rad(camera_yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_p: float = cos(pitch_rad)
	var sin_p: float = sin(pitch_rad)
	var step_xy := Vector2(sin(yaw_rad) * cos_p, cos(yaw_rad) * cos_p)
	var step_z: float = sin_p
	var ds: float = maxf(2.0, _cell_size * 0.5)
	var max_steps: int = 24
	var origin_xy := Vector2(world_vs.x, world_vs.y)

	var max_block_h: float = 0.0
	var blocker_h: float = 0.0
	for i in range(1, max_steps + 1):
		var s: float = float(i) * ds
		var p_xy: Vector2 = origin_xy + step_xy * s
		if not _is_world_in_bounds(p_xy):
			break
		var ray_z: float = world_vs.z + step_z * s
		var h: float = sample_height(p_xy.x, p_xy.y)
		var block_h: float = h - ray_z
		if block_h > max_block_h:
			max_block_h = block_h
			blocker_h = h

	var occluded: bool = max_block_h > 0.5
	var occluded_z: float = max_block_h if occluded else 0.0
	var ratio: float = clampf(occluded_z / maxf(1.0, unit_height_vox), 0.0, 1.0)
	return {
		"occluded": occluded,
		"occluded_ratio": ratio,
		"occluded_z_vox": occluded_z,
		"blocker_height_vox": blocker_h if occluded else 0.0,
	}


## Project, align, and apply foreground cliff occlusion to a list of `SpriteStack2D` units.
## Each entry expects `{"node": Node2D, "world_pos": Vector3}` (or `"world_xy": Vector2`)
## with optional `"unit_height_vox": float`.
func sync_sprite_stack_units(units: Array[Dictionary]) -> Array[Dictionary]:
	var results: Array[Dictionary] = []
	var terrain_xform: Transform2D = get_global_transform() if is_inside_tree() else Transform2D.IDENTITY
	for entry in units:
		var node_v: Variant = entry.get("node", null)
		if node_v == null or not (node_v is Node2D):
			continue
		var node := node_v as Node2D
		var wpos: Vector3
		if entry.has("world_pos") and entry["world_pos"] is Vector3:
			wpos = entry["world_pos"] as Vector3
		elif entry.has("world_xy") and entry["world_xy"] is Vector2:
			var wxy: Vector2 = entry["world_xy"] as Vector2
			var wz: float = sample_height(wxy.x, wxy.y)
			if _water_level_z > NO_WATER_Z and is_flooded(wxy.x, wxy.y):
				wz = _water_level_z
			wpos = Vector3(wxy.x, wxy.y, wz)
		else:
			wpos = Vector3.ZERO

		var unit_h: float = float(entry.get("unit_height_vox", 12.0))
		var cpos: Vector2 = world_to_canvas_pos(wpos)
		if is_inside_tree():
			node.global_position = terrain_xform * cpos
		else:
			node.position = cpos

		node.set("yaw_deg", camera_yaw_deg)
		node.set("pitch_deg", pitch_deg)
		node.set("sun_az_deg", sun_az_deg)
		node.set("sun_elev_deg", sun_elev_deg)
		node.set("pixel_scale", pixel_scale)

		var occ: Dictionary = compute_unit_occlusion(wpos, unit_h) if unit_occlusion_enabled else {
			"occluded": false,
			"occluded_ratio": 0.0,
			"occluded_z_vox": 0.0,
			"blocker_height_vox": 0.0,
		}
		node.set("terrain_occlusion_alpha", unit_occlusion_alpha)
		node.set("terrain_occlude_z_vox", float(occ["occluded_z_vox"]))

		results.append({
			"node": node,
			"world_pos": wpos,
			"canvas_pos": cpos,
			"occluded": bool(occ["occluded"]),
			"occluded_ratio": float(occ["occluded_ratio"]),
			"occluded_z_vox": float(occ["occluded_z_vox"]),
			"blocker_height_vox": float(occ["blocker_height_vox"]),
		})
	return results


func get_telemetry() -> Dictionary:
	return {
		"draw_calls": 1,
		"child_count": get_child_count(),
		"vram_bytes": _vram_bytes,
		"crater_count": _crater_count,
		"grid_w": _grid_w,
		"grid_h": _grid_h,
		"biome": _biome,
		"loaded": _loaded,
	}
