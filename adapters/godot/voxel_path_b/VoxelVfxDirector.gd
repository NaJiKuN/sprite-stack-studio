@tool
class_name VoxelVfxDirector
extends Node

## VoxelStack Studio v1.5.0-s3 — Opt-In Unified 1-Shader MultiMesh VFX Director (`rig.enable_vfx()`)
##
## - Renders ALL 5 VFX recipe families (muzzle flashes/orbs, beams/lasers/arcs, shockwave rings,
##   smoke plumes, shield/EMP domes) in <= 2 Draw Calls (1 additive `render_priority=1` + 1 alpha-mix
##   `render_priority=0`) using 1 LUT-free unified shader (`voxel_vfx_unified.gdshader`).
## - Automatically sleeps with `_env_sleeping` (`icon_melt_u >= 0.5`, 0 DCs) so `9/9` <= 4 DCs holds.
## - Respects `VoxelFogOfWar` visibility when FOW is enabled.

const _VoxelWorldBatch3D := preload("VoxelWorldBatch3D.gd")

const MAX_VFX_PER_BATCH := 512
const INSTANCE_STRIDE_FLOATS := 20

const SHAPE_FLASH := 0
const SHAPE_BEAM := 1
const SHAPE_SHOCKWAVE := 2
const SHAPE_SMOKE := 3
const SHAPE_SHIELD := 4

var rig: Control = null

var _add_mmi: MultiMeshInstance3D = null
var _mix_mmi: MultiMeshInstance3D = null
var _add_mm: MultiMesh = null
var _mix_mm: MultiMesh = null
var _add_mat: ShaderMaterial = null
var _mix_mat: ShaderMaterial = null

var _items: Array[Dictionary] = []
var _next_id: int = 1
var _dc_add: int = 0
var _dc_mix: int = 0
var _sleeping: bool = false


func setup(p_rig: Control, _cfg: Dictionary = {}) -> void:
	rig = p_rig
	_ensure_batches()


func _ensure_batches() -> void:
	if rig == null or rig.main_viewport == null:
		return
	if _add_mmi != null:
		return
	var base_dir: String = (get_script() as Script).resource_path.get_base_dir()
	var add_shd: Shader = _VoxelWorldBatch3D._load_shader_safe(base_dir.path_join("voxel_vfx_unified.gdshader"))
	if add_shd == null:
		return
	var mix_shd := Shader.new()
	mix_shd.code = add_shd.code.replace("blend_add", "blend_mix")

	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)

	_add_mat = ShaderMaterial.new()
	_add_mat.shader = add_shd
	_add_mat.set_shader_parameter("is_additive", true)
	_add_mat.render_priority = 1

	_mix_mat = ShaderMaterial.new()
	_mix_mat.shader = mix_shd
	_mix_mat.set_shader_parameter("is_additive", false)
	_mix_mat.render_priority = 0

	_add_mm = _create_multimesh(quad)
	_mix_mm = _create_multimesh(quad)

	_add_mmi = MultiMeshInstance3D.new()
	_add_mmi.name = "VoxelVfxAdditiveBatch"
	_add_mmi.layers = _VoxelWorldBatch3D.MAIN_SCENE_LAYER_MASK
	_add_mmi.ignore_occlusion_culling = true
	_add_mmi.multimesh = _add_mm
	_add_mmi.material_override = _add_mat
	_add_mmi.visible = false
	rig.main_viewport.add_child(_add_mmi)

	_mix_mmi = MultiMeshInstance3D.new()
	_mix_mmi.name = "VoxelVfxMixBatch"
	_mix_mmi.layers = _VoxelWorldBatch3D.MAIN_SCENE_LAYER_MASK
	_mix_mmi.ignore_occlusion_culling = true
	_mix_mmi.multimesh = _mix_mm
	_mix_mmi.material_override = _mix_mat
	_mix_mmi.visible = false
	rig.main_viewport.add_child(_mix_mmi)


static func _create_multimesh(mesh: Mesh) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = 0
	mm.custom_aabb = AABB(Vector3(-4096.0, -512.0, -4096.0), Vector3(8192.0, 1024.0, 8192.0))
	return mm


static func _resolve_shape(kind_raw: Variant) -> int:
	if kind_raw is int:
		return clampi(int(kind_raw), 0, 4)
	var k: String = str(kind_raw).to_lower()
	if k in ["beam", "laser", "rail", "arc", "ribbon"]:
		return SHAPE_BEAM
	if k in ["shockwave", "ring", "blast_ring"]:
		return SHAPE_SHOCKWAVE
	if k in ["smoke", "plume", "steam", "dust"]:
		return SHAPE_SMOKE
	if k in ["shield", "dome", "emp", "halo"]:
		return SHAPE_SHIELD
	return SHAPE_FLASH


## Spawn a 5-axis VFX recipe. Returns positive integer ID (0 if cap reached).
func spawn_vfx(recipe: Dictionary) -> int:
	var shape: int = _resolve_shape(recipe.get("kind", recipe.get("shape", SHAPE_FLASH)))
	var default_add: bool = (shape == SHAPE_FLASH or shape == SHAPE_BEAM or shape == SHAPE_SHOCKWAVE)
	var is_add: bool = default_add
	if recipe.has("additive"):
		is_add = bool(recipe["additive"])
	elif recipe.has("blend"):
		is_add = str(recipe["blend"]).to_lower() in ["add", "additive", "blend_add"]

	var dur: float = maxf(0.02, float(recipe.get("duration", recipe.get("life", 0.25))))
	var col: Color = recipe.get("color", Color(1.0, 0.82, 0.48, 1.0))
	var default_hdr: float = 0.75 if shape == SHAPE_SMOKE else (1.8 if is_add else 1.45)
	var hdr: float = maxf(0.05, float(recipe.get("hdr", recipe.get("intensity", default_hdr))))
	var alpha: float = clampf(float(recipe.get("alpha", col.a if col.a < 0.99 else 0.78)), 0.55, 1.0)
	var radius: float = maxf(0.5, float(recipe.get("radius", recipe.get("width", 8.0))))
	var thick_default: float = 0.22 if shape == SHAPE_SHOCKWAVE else (0.45 if shape == SHAPE_BEAM else (0.16 if shape == SHAPE_SHIELD else 0.35))
	var thick: float = clampf(float(recipe.get("thickness", recipe.get("rim", thick_default))), 0.04, 0.90)
	var freq: float = maxf(0.0, float(recipe.get("freq", 8.0 if shape == SHAPE_SHIELD else 0.0)))

	var pos_vs: Vector3 = recipe.get("pos_vs", Vector3.ZERO)
	var start_vs: Vector3 = recipe.get("start_vs", pos_vs)
	var end_vs: Vector3 = recipe.get("end_vs", pos_vs + Vector3(0.0, 16.0, 0.0))
	if shape == SHAPE_BEAM and not recipe.has("pos_vs"):
		pos_vs = 0.5 * (start_vs + end_vs)

	var vel_vs: Vector3 = recipe.get("vel_vs", Vector3(0.0, 0.0, 6.0 if shape == SHAPE_SMOKE else 0.0))
	var vid: int = _next_id
	_next_id += 1
	_items.append({
		"id": vid,
		"shape": shape,
		"additive": is_add,
		"pos_vs": pos_vs,
		"start_vs": start_vs,
		"end_vs": end_vs,
		"vel_vs": vel_vs,
		"radius": radius,
		"color": Color(col.r * hdr, col.g * hdr, col.b * hdr, 1.0 if is_add else alpha),
		"age": 0.0,
		"born": true,
		"r_vis_cap": -1.0,
		"duration": dur,
		"thickness": thick,
		"freq": freq,
	})
	return vid


func spawn_muzzle_flash(pos_vs: Vector3, color: Color = Color(1.0, 0.82, 0.48), radius: float = 7.0, hdr: float = 2.0, duration: float = 0.11) -> int:
	return spawn_vfx({"kind": "muzzle_flash", "pos_vs": pos_vs, "color": color, "radius": radius, "hdr": hdr, "duration": duration})


func spawn_beam(start_vs: Vector3, end_vs: Vector3, color: Color = Color(0.22, 0.91, 1.0), width: float = 3.0, hdr: float = 2.4, duration: float = 0.25, freq: float = 12.0) -> int:
	return spawn_vfx({"kind": "beam", "start_vs": start_vs, "end_vs": end_vs, "color": color, "width": width, "hdr": hdr, "duration": duration, "freq": freq})


func spawn_shockwave(pos_vs: Vector3, max_radius: float = 28.0, color: Color = Color(1.0, 0.67, 0.27), rim: float = 0.22, hdr: float = 1.45, duration: float = 0.42) -> int:
	return spawn_vfx({"kind": "shockwave", "pos_vs": pos_vs, "radius": max_radius, "color": color, "rim": rim, "hdr": hdr, "duration": duration})


func spawn_smoke_plume(pos_vs: Vector3, radius: float = 10.0, color: Color = Color(0.34, 0.37, 0.41), duration: float = 1.2, alpha: float = 0.72) -> int:
	return spawn_vfx({"kind": "smoke", "pos_vs": pos_vs, "radius": radius, "color": color, "hdr": 0.78, "duration": duration, "alpha": alpha})


func spawn_shield_pulse(pos_vs: Vector3, radius: float = 18.0, color: Color = Color(0.38, 0.65, 0.98), hdr: float = 1.55, duration: float = 0.38, freq: float = 9.0) -> int:
	return spawn_vfx({"kind": "shield", "pos_vs": pos_vs, "radius": radius, "color": color, "hdr": hdr, "duration": duration, "freq": freq})


func clear() -> void:
	_items.clear()
	_dc_add = 0
	_dc_mix = 0
	if _add_mm != null:
		_add_mm.instance_count = 0
	if _mix_mm != null:
		_mix_mm.instance_count = 0
	if _add_mmi != null:
		_add_mmi.visible = false
	if _mix_mmi != null:
		_mix_mmi.visible = false


func step_and_upload(
	dt_sec: float,
	icon_melt_u: float,
	cam_to_cam_vs: Vector3,
	fow: RefCounted = null
) -> int:
	_ensure_batches()
	_sleeping = icon_melt_u >= 0.5

	var add_list: Array[Dictionary] = []
	var mix_list: Array[Dictionary] = []
	var alive_items: Array[Dictionary] = []
	var dt: float = maxf(0.0, dt_sec)

	for it in _items:
		var is_born: bool = bool(it.get("born", false))
		if is_born:
			it["born"] = false
		var dur: float = float(it["duration"])
		var age: float = float(it["age"]) + dt
		var vel: Vector3 = it["vel_vs"]
		if age >= dur:
			if not is_born:
				continue
			# Render 1 birth frame at u = 0.0 (even for 0.04s flash at 20 Hz dt = 0.05s), then expire next frame!
			age = 0.0
			it["age"] = dur
		else:
			it["age"] = age
			if vel.length_squared() > 1e-6:
				it["pos_vs"] = (it["pos_vs"] as Vector3) + vel * dt
		alive_items.append(it)
		if _sleeping:
			continue
		var p: Vector3 = it["pos_vs"]
		var u: float = clampf(age / maxf(1e-4, dur), 0.0, 1.0)
		var shape: int = int(it["shape"])
		var xf: Transform3D
		if shape == SHAPE_BEAM:
			var svs: Vector3 = it["start_vs"]
			var evs: Vector3 = it["end_vs"]
			if fow != null:
				var seg_vs: Vector3 = evs - svs
				var seg_xy_len: float = Vector2(seg_vs.x, seg_vs.y).length()
				var cell_w: float = maxf(4.0, (float(fow.get("world_half_w")) * 2.0) / float(maxi(32, int(fow.get("grid_size")))))
				var steps: int = clampi(int(ceil(seg_xy_len / cell_w)), 1, 16)
				var best_len: int = 0
				var best_a: int = -1
				var best_b: int = -1
				var run_a: int = -1
				for si in range(steps + 1):
					var tf: float = float(si) / float(steps)
					var sp: Vector3 = svs.lerp(evs, tf)
					if bool(fow.call("is_visible", sp.x, sp.y)):
						if run_a < 0:
							run_a = si
						var cur_len: int = si - run_a + 1
						if cur_len > best_len:
							best_len = cur_len
							best_a = run_a
							best_b = si
					else:
						run_a = -1
				if best_len <= 0:
					continue
				var t0: float = float(best_a) / float(steps)
				var t1: float = float(best_b) / float(steps)
				if t1 <= t0 + 1e-4:
					t1 = minf(1.0, t0 + (0.5 / float(steps)))
				var ns: Vector3 = svs.lerp(evs, t0)
				var ne: Vector3 = svs.lerp(evs, t1)
				svs = ns
				evs = ne
			var s_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(svs)
			var e_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(evs)
			var mid_gd: Vector3 = 0.5 * (s_gd + e_gd)
			var seg_gd: Vector3 = e_gd - s_gd
			var seg_len: float = maxf(0.1, seg_gd.length())
			var seg_dir: Vector3 = seg_gd / seg_len
			var view_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(cam_to_cam_vs).normalized()
			var perp_gd: Vector3 = view_gd.cross(seg_dir)
			if perp_gd.length_squared() < 1e-5:
				perp_gd = Vector3(1.0, 0.0, 0.0)
			else:
				perp_gd = perp_gd.normalized()
			var hw: float = float(it["radius"]) * 0.5
			xf = Transform3D(Basis(seg_dir * (seg_len * 0.5), perp_gd * hw, view_gd), mid_gd + view_gd * 0.35)
		else:
			if fow != null and not bool(fow.call("is_visible", p.x, p.y)):
				continue
			if shape == SHAPE_SHOCKWAVE:
				var max_r: float = float(it["radius"])
				if fow != null:
					var cap_r: float = float(it.get("r_vis_cap", -1.0))
					if cap_r < 0.0:
						cap_r = max_r
						const DIRS8 := [
							Vector2(1.0, 0.0), Vector2(-1.0, 0.0), Vector2(0.0, 1.0), Vector2(0.0, -1.0),
							Vector2(0.7071, 0.7071), Vector2(-0.7071, 0.7071), Vector2(0.7071, -0.7071), Vector2(-0.7071, -0.7071),
						]
						for d8 in DIRS8:
							for k8 in range(1, 5):
								var dk: float = float(k8) * 8.0
								if dk >= cap_r:
									break
								if not bool(fow.call("is_visible", p.x + d8.x * dk, p.y + d8.y * dk)):
									cap_r = minf(cap_r, maxf(4.0, dk - 2.0))
									break
						it["r_vis_cap"] = cap_r
					max_r = minf(max_r, cap_r)
				var r_cur: float = max_r * maxf(0.12, pow(u, 0.6))
				var p_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(p) + Vector3(0.0, 0.6, 0.0)
				xf = Transform3D(Basis(Vector3(r_cur, 0.0, 0.0), Vector3(0.0, 0.0, r_cur), Vector3(0.0, 1.0, 0.0)), p_gd)
			else:
				var r_cur: float = float(it["radius"]) * (1.0 + 0.45 * u if shape == SHAPE_SMOKE else 1.0)
				var p_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(p)
				xf = Transform3D(Basis.IDENTITY.scaled(Vector3(r_cur, r_cur, 1.0)), p_gd)

		var rec := {
			"xform": xf,
			"col": it["color"],
			"custom": Color(float(shape), u, float(it["thickness"]), float(it["freq"])),
		}
		if bool(it["additive"]):
			if add_list.size() < MAX_VFX_PER_BATCH:
				add_list.append(rec)
		else:
			if mix_list.size() < MAX_VFX_PER_BATCH:
				mix_list.append(rec)

	_items = alive_items
	_dc_add = _upload_batch(_add_mm, _add_mmi, add_list)
	_dc_mix = _upload_batch(_mix_mm, _mix_mmi, mix_list)
	return _dc_add + _dc_mix


static func _upload_batch(mm: MultiMesh, mmi: MultiMeshInstance3D, items: Array[Dictionary]) -> int:
	if mm == null or mmi == null:
		return 0
	var cnt: int = items.size()
	if cnt <= 0:
		mm.instance_count = 0
		mmi.visible = false
		return 0
	var buf := PackedFloat32Array()
	buf.resize(cnt * INSTANCE_STRIDE_FLOATS)
	for i in range(cnt):
		var it: Dictionary = items[i]
		_VoxelWorldBatch3D.write_instance_20f(buf, i, it["xform"], it["col"], it["custom"])
	_VoxelWorldBatch3D.push_multimesh_buffer_20f(mm, cnt, buf)
	mmi.visible = true
	return 1


func get_active_draw_calls() -> int:
	if _sleeping:
		return 0
	return _dc_add + _dc_mix


func get_active_count() -> int:
	return _items.size()


func get_telemetry() -> Dictionary:
	return {
		"sleeping_9_9": _sleeping,
		"active_count": _items.size(),
		"dc_add": _dc_add,
		"dc_mix": _dc_mix,
		"draw_calls_vfx": get_active_draw_calls(),
	}
