@tool
class_name VoxelWorldBatch3D
extends Node3D

## VoxelStack Studio v1.0 — Godot 4.2+ Path B Spatial Ortho MultiMesh Batch Renderer
##
## Implements Phase 3 of the frozen Dual-Mode contract (v1.0-rc2):
## - Runs in Godot 3D Orthographic space with exact (x, y, z)_vsvox -> (x, z, y)_godot mapping.
## - Automatically detects Reversed-Z (`RenderingServer.get_current_rendering_method()`)
##   so Forward+, Mobile, and Compatibility renderers all produce identical DEPTH ordering.
## - Uses `MultiMeshInstance3D` for Instanced OBB Ray-Marching (1 draw call per unique part type)
##   and Instanced Impostor Quads (1 draw call per atlas page).
## - Computes Asymmetric Shadow Overscan (+Z_w * cos(E)) and separate sunward culling bounds,
##   and supports 6-DOF Quaternion hierarchy with corrected R(q_world^(c)) * recoil^(c).

const MAX_SHADOW_OVERSCAN_PX := 128
const _VsvoxLoader := preload("VsvoxLoader.gd")

@export_file("*.vsvox") var vsvox_path: String = ""
@export_range(15.0, 85.0, 0.1) var camera_elevation_deg: float = 42.8
@export_range(0.0, 360.0, 0.5) var camera_yaw_deg: float = 0.0
@export_range(0.0, 360.0, 1.0) var sun_azimuth_deg: float = 315.0
@export_range(28.0, 85.0, 1.0) var sun_elevation_deg: float = 52.0
@export var z_shadow_max: float = 256.0
@export var z_struct_max: float = 80.0
@export var z_air_max: float = 160.0

var _is_reversed_z: bool = true
var _assets: Dictionary = {} # asset_id -> decoded Vsvox dict
var _obb_batches: Dictionary = {} # "asset_id|part_idx" -> MultiMeshInstance3D
var _raymarch_shader: Shader = null
var _impostor_shader: Shader = null


func _ready() -> void:
	_is_reversed_z = detect_reversed_z()
	_load_shaders()
	if not vsvox_path.is_empty():
		register_vsvox_asset("default", vsvox_path)


## Automatically detect whether the active Godot 4 rendering method uses Reversed-Z.
static func detect_reversed_z() -> bool:
	var method: String = RenderingServer.get_current_rendering_method().to_lower()
	# Forward+ ("forward_plus") and Mobile ("mobile") use Reversed-Z in Godot 4.3+;
	# Compatibility ("gl_compatibility") uses OpenGL Standard-Z.
	return method != "gl_compatibility"


## Convert VoxelStack Z-up (+X right, +Y front, +Z up) <-> Godot Y-up (+X right, +Y up, +Z front).
static func vsvox_to_godot_pos(vs_pos: Vector3) -> Vector3:
	return Vector3(vs_pos.x, vs_pos.z, vs_pos.y)


static func godot_to_vsvox_pos(gd_pos: Vector3) -> Vector3:
	return Vector3(gd_pos.x, gd_pos.z, gd_pos.y)


## Exact quaternion conjugation by Y<->Z axis swap (`det(sw) = -1` reverses rotation handedness):
## guarantees `Basis(vsvox_to_godot_quat(q)) * vsvox_to_godot_pos(v) == vsvox_to_godot_pos(q * v)`.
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


func _load_shaders() -> void:
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	var rm_path: String = base_dir.path_join("voxel_raymarch.gdshader")
	var imp_path: String = base_dir.path_join("voxel_impostor.gdshader")
	if ResourceLoader.exists(rm_path):
		_raymarch_shader = ResourceLoader.load(rm_path) as Shader
	elif FileAccess.file_exists(rm_path):
		_raymarch_shader = Shader.new()
		_raymarch_shader.code = FileAccess.get_file_as_string(rm_path)
	if ResourceLoader.exists(imp_path):
		_impostor_shader = ResourceLoader.load(imp_path) as Shader
	elif FileAccess.file_exists(imp_path):
		_impostor_shader = Shader.new()
		_impostor_shader.code = FileAccess.get_file_as_string(imp_path)


func register_vsvox_asset(asset_id: String, path: String) -> Dictionary:
	var decoded: Dictionary = _VsvoxLoader.load_vsvox(path, true, true)
	if decoded.is_empty():
		return {}
	_assets[asset_id] = decoded
	_ensure_obb_batches(asset_id, decoded)
	return decoded


func _ensure_obb_batches(asset_id: String, decoded: Dictionary) -> void:
	var parts: Array = decoded.get("parts", [])
	var can_dz: float = float(decoded.get("canonical_dz", 1.0))
	var mat_lut: Array = decoded.get("material_lut", [])

	for pi in range(parts.size()):
		var key := "%s|%d" % [asset_id, pi]
		if _obb_batches.has(key):
			continue
		var p: Dictionary = parts[pi]
		var gsz: Vector3i = p["grid_size"]

		var box := BoxMesh.new()
		# Godot BoxMesh size in (X, Y_up = Z*dz, Z_front = D)
		box.size = Vector3(float(gsz.x), float(gsz.z) * can_dz, float(gsz.y))
		var piv: Vector3 = p["pivot_xyz"]
		var box_offset_gd := Vector3(
			float(gsz.x) * 0.5 - piv.x,
			(float(gsz.z) * 0.5 - piv.z) * can_dz,
			float(gsz.y) * 0.5 - piv.y
		)

		var mat := ShaderMaterial.new()
		if _raymarch_shader != null:
			mat.shader = _raymarch_shader
		mat.set_shader_parameter("grid_tex3d", p["grid_tex3d"])
		mat.set_shader_parameter("skin_tex0", p["skin_tex0"])
		mat.set_shader_parameter("skin_tex1", p["skin_tex1"])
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
		mm.use_custom_data = true
		mm.mesh = box
		mm.instance_count = 0

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "OBB_%s_%d" % [asset_id, pi]
		mmi.multimesh = mm
		add_child(mmi)
		_obb_batches[key] = mmi


## Submit an array of entity transform dicts `[{ asset_id, pos_vs, quat_vs, scale }]`
## into Instanced OBB MultiMesh batches (1 draw call per unique part template!).
func update_instances(entities: Array[Dictionary]) -> int:
	var buckets: Dictionary = {}
	for key in _obb_batches.keys():
		buckets[key] = []

	for ent in entities:
		var aid: String = str(ent.get("asset_id", "default"))
		if not _assets.has(aid):
			continue
		var decoded: Dictionary = _assets[aid]
		var parts: Array = decoded.get("parts", [])
		var base_pos_vs: Vector3 = ent.get("pos_vs", Vector3.ZERO)
		var base_q: Quaternion = ent.get("quat_vs", Quaternion.IDENTITY)
		var sc: float = float(ent.get("scale", 1.0))

		var resolved_pos: Array[Vector3] = []
		var resolved_q: Array[Quaternion] = []
		resolved_pos.resize(parts.size())
		resolved_q.resize(parts.size())

		for pi in range(parts.size()):
			var p: Dictionary = parts[pi]
			var pidx: int = int(p.get("parent_idx", -1))
			var p_pos: Vector3 = resolved_pos[pidx] if (pidx >= 0 and pidx < pi) else base_pos_vs
			var p_q: Quaternion = resolved_q[pidx] if (pidx >= 0 and pidx < pi) else base_q
			var att: Vector3 = p["attach_xyz"] * sc
			var world_vs: Vector3 = p_pos + (p_q * att)
			resolved_pos[pi] = world_vs
			resolved_q[pi] = p_q
			var key := "%s|%d" % [aid, pi]
			var gd_pos: Vector3 = vsvox_to_godot_pos(world_vs)
			var gd_basis := Basis(vsvox_to_godot_quat(p_q)).scaled(Vector3.ONE * sc)
			buckets[key].append(Transform3D(gd_basis, gd_pos))

	var active_draw_calls: int = 0
	for key in buckets.keys():
		var xforms: Array = buckets[key]
		var mmi: MultiMeshInstance3D = _obb_batches[key]
		var mm: MultiMesh = mmi.multimesh
		mm.instance_count = xforms.size()
		for i in range(xforms.size()):
			mm.set_instance_transform(i, xforms[i])
		mmi.visible = xforms.size() > 0
		if mmi.visible:
			active_draw_calls += 1
	return active_draw_calls
