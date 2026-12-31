@tool
extends RefCounted

## VoxelStack Studio v1.6.6 — Gate G32 (alias G32-V166, G32-MOTION) Verification
## Headless (G32-CPU-V166):
##   1. SecondOrderScalar/Vec2: 20/60/144 Hz convergence, underdamped overshoot (z<1),
##      overdamped (z>1, no overshoot), anticipation (r<0), NaN/Inf/dt=0/dt=100 stability.
##   2. ChassisBody2D + 5-Channel World-Space Pose Stack: 20/60/144 Hz closed-form semigroup
##      error < 1e-4, monotonic Lyapunov sleep (< 0.40 s, zero chatter), +X forward axis signs
##      (Squat -X, Dive +X, recoil dpsi=0 -> +pitch/-fwd, broadside dpsi=90 -> -roll/-rgt),
##      differential left/right tread phases, idle rumble output-only (never wakes sleep),
##      360-deg camera orbit invariance on sleeping tilted tank, direct write + Pose Stack
##      coexistence, and 5-channel composition (buoyancy + chassis + impact + organic xy_scale
##      without modifying legacy squash_stretch).
##   3. TurretController2D: +/-180 deg crossing negative control (+178 -> -178 turns +4, never -356),
##      max slew ceiling, hull-local arc clamp, auto-discovery find_part_id_by_motion("turret")
##      == "grizzly-turret", fire_turret_with_recoil() firing descendant grizzly-gun-0 (muzzle_0)
##      + recoil coupling.
##   4. DistanceGait2D & ProceduralWalker2D: exact zero-slip with auto_animate=true
##      (_external_clip_driver), automatic Path A ground_speed read (stride_vox = gs * clip_dur),
##      instant stop plant; 2/4/6/8-leg walker in-place turning (vel==0, yaw_rate!=0), <= N/2
##      mutual-exclusion swing limit, height_fn, stomp events, counter-tilt, odd leg_count norm.
##   5. ChainBody2D (TRAILING anti-flip + TETHERED PBD Verlet + pin_tail + dt==0 freeze),
##      BallisticHopBody2D (+ debris tumble + volume preservation), OrganicWave2D, OrbitPath2D,
##      HoverFloat2D (+ turn bank sign), FixedWingBody2D (+ inward bank sign + audit_kinematics),
##      RotorBlurState, SignalBeacon2D (stack-apex fallback), Actuator2D, trigger_building_collapse,
##      register_brush_parting_source (flutter==0 time-invariant radial push, vram==249418),
##      Child Follow-Through, pixel_snap_motion, @socket sync, static "piston" canonical_dz < 1
##      + child envelope, "scan_pause" dwell, and _compute_pose_sig() dirty detection on every
##      new field individually.
##   6. template_2d live boot: _units.size() == 5, tank_0 turret aligned at spawn (rel == 0) &
##      chassis rocks on fire_artillery_at(), trooper_0 distance gait + brush parting
##      register/cleanup, [H] rotor blur, [B] beacon/jet ON/OFF + same-map quickload() cleanup
##      (orphans_delta == 0).
## Live Vulkan (G32-VK-V166, 1280x720):
##   1. 80% gyro-stabilized turret vs hull shear + zero-gap ring continuity (2-part + gun child).
##   2. 360-deg orbit invariance on sleeping tilted tank (0/90/180/270 deg).
##   3. "piston" full Z-stroke without top clipping (diff_piston_px > 20) OR neighbor wobble (0 px).
##   4. Standalone altitude_vox shadow separation (standalone & batched, diff > 30) + terrain
##      binding negative control (0 px double-lift).
##   5. Actuator2D, trigger_building_collapse, flutter=0 brush-parting (vram==249418, dc==1),
##      Nothke rotor_blur (>40 px), directional signal_arc (>30 px), contrail dots (>10 px),
##      clear_fx() -> 0 px diff, Leaked RIDs == 0, orphans_delta == 0.

const _MotionLib := preload("res://SpriteStackMotion2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")
const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")

const SKIRMISH_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const PINE_MANIFEST := "res://template_2d/assets/pine_tree/metadata.json"
const TEMP_ROOT := "/tmp/g32_v166"

const VP_W: int = 1280
const VP_H: int = 720
const EXPECTED_VRAM_BASE: int = 249418

# Vulkan state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_vp: SubViewport = null
var _vk_cam: Camera2D = null
var _vk_terr: Node2D = null
var _vk_batch: Node2D = null
var _vk_gyro_unit: Node2D = null
var _vk_orbit_unit: Node2D = null
var _vk_piston_unit: Node2D = null
var _vk_alt_unit: Node2D = null
var _vk_batch_unit: Node2D = null
var _vk_fx_unit: Node2D = null
var _vk_act_unit: Node2D = null

var _gyro_manifest: String = ""
var _piston_manifest: String = ""

# Captured frames
var _img_gyro_10: Image = null
var _img_gyro_02: Image = null
var _img_orbit_0: Image = null
var _img_orbit_90: Image = null
var _img_orbit_view90: Image = null
var _img_orbit_360: Image = null
var _img_piston_lo: Image = null
var _img_piston_hi: Image = null
var _img_alt_0: Image = null
var _img_alt_hi: Image = null
var _img_balt_0: Image = null
var _img_balt_hi: Image = null
var _img_talt_0: Image = null
var _img_talt_hi: Image = null
var _img_act_0: Image = null
var _img_act_1: Image = null
var _img_col_0: Image = null
var _img_col_1: Image = null
var _img_fx_base: Image = null
var _img_fx_blur: Image = null
var _img_fx_arc: Image = null
var _img_fx_contrail: Image = null
var _img_fx_clr: Image = null
var _img_brush_calm: Image = null
var _img_brush_on_t0: Image = null
var _img_brush_on_t1: Image = null
var _img_bt_calm: Image = null
var _img_bt_on: Image = null

var _vk_bt_calm_dc: int = -1
var _vk_bt_on_dc: int = -1

# Handover metrics (strictly g32_* keys)
var _g32_cpu_ok: bool = false
var _g32_cpu_so_ok: bool = false
var _g32_cpu_chassis_ok: bool = false
var _g32_cpu_semigroup_err: float = -1.0
var _g32_cpu_sleep_sec: float = -1.0
var _g32_cpu_turret_ok: bool = false
var _g32_cpu_gait_ok: bool = false
var _g32_cpu_prims_ok: bool = false
var _g32_cpu_pose_sig_ok: bool = false
var _g32_cpu_vram_guard: int = -1
var _g32_cpu_tpl_ok: bool = false
var _g32_cpu_orphans_delta: int = -1

var _g32_vk_ok: bool = false
var _g32_vk_gyro_unstab_shift: float = 0.0
var _g32_vk_gyro_stab_shift: float = 0.0
var _g32_vk_gyro_gap_rows: int = -1
var _g32_vk_gyro_seam_dx: float = 999.0
var _g32_vk_orbit_diff_wv90_px: int = 0
var _g32_vk_orbit_diff_360_px: int = -1
var _g32_vk_piston_diff_px: int = 0
var _g32_vk_piston_cap_hi_cnt: int = 0
var _g32_vk_piston_cap_dy: float = 0.0
var _g32_vk_piston_neighbor_diff_px: int = -1
var _g32_vk_alt_sh_diff_px: int = 0
var _g32_vk_batch_alt_diff_px: int = 0
var _g32_vk_terr_alt_diff_px: int = -1
var _g32_vk_act_diff_px: int = 0
var _g32_vk_collapse_diff_px: int = 0
var _g32_vk_brush_grass_diff_px: int = 0
var _g32_vk_brush_flutter_diff_px: int = -1
var _g32_vk_brush_dc: int = -1
var _g32_vk_brush_vram: int = -1
var _g32_vk_brush_tree_diff_px: int = 0
var _g32_vk_blur_diff_px: int = 0
var _g32_vk_arc_diff_px: int = 0
var _g32_vk_contrail_diff_px: int = 0
var _g32_vk_fx_clr_diff_px: int = -1
var _g32_vk_orphans_delta: int = -1


static func _rm_dir_recursive(abs_dir: String) -> void:
	if abs_dir.is_empty() or not DirAccess.dir_exists_absolute(abs_dir):
		return
	var da := DirAccess.open(abs_dir)
	if da == null:
		return
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if fn != "." and fn != "..":
			var p: String = abs_dir.path_join(fn)
			if da.current_is_dir():
				_rm_dir_recursive(p)
			else:
				DirAccess.remove_absolute(p)
		fn = da.get_next()
	da.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


static func _free_sync(node: Node) -> void:
	if node != null and is_instance_valid(node):
		var p: Node = node.get_parent()
		if p != null:
			p.remove_child(node)
		node.free()


static func _count_diff_pixels(a: Image, b: Image, rect: Rect2i, thresh: float = 0.02) -> int:
	if a == null or b == null:
		return -1
	var w: int = mini(a.get_width(), b.get_width())
	var h: int = mini(a.get_height(), b.get_height())
	var x0: int = clampi(rect.position.x, 0, w - 1)
	var y0: int = clampi(rect.position.y, 0, h - 1)
	var x1: int = clampi(rect.end.x, 0, w)
	var y1: int = clampi(rect.end.y, 0, h)
	var cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var ca: Color = a.get_pixel(x, y)
			var cb: Color = b.get_pixel(x, y)
			var d: float = maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b)))
			if d > thresh:
				cnt += 1
	return cnt


static func _make_rect_around(c: Vector2i, hx: int, hy: int) -> Rect2i:
	return Rect2i(c.x - hx, c.y - hy, hx * 2, hy * 2)


static func _world_to_vp_px(terr: Node2D, wpos: Vector3) -> Vector2i:
	var cp: Vector2 = terr.call("world_to_canvas_pos", wpos) as Vector2
	return Vector2i(int(round(float(VP_W) * 0.5 + cp.x)), int(round(float(VP_H) * 0.5 + cp.y)))


static func _build_flat_meadow_map(gw: int = 129, gh: int = 129, cs: float = 4.0) -> Dictionary:
	var n: int = gw * gh
	var hb := PackedByteArray()
	hb.resize(n * 4)
	var h_q10: int = int(round(8.0 * 1024.0))
	for i in range(n):
		hb.encode_s32(i * 4, h_q10)
	var s_sz: int = 128
	var sb := PackedByteArray()
	sb.resize(s_sz * s_sz * 4)
	for i in range(s_sz * s_sz):
		sb[i * 4 + 0] = 255
		sb[i * 4 + 1] = 0
		sb[i * 4 + 2] = 0
		sb[i * 4 + 3] = 0
	return {
		"schema": "vsmap/1",
		"name": "g32_flat_meadow",
		"biome": "valley",
		"grid_w": gw,
		"grid_d": gh,
		"cell_size_q10": int(round(cs * 1024.0)),
		"water_level_q10": -10240,
		"heights_q10_bytes": hb.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(hb.compress(FileAccess.COMPRESSION_DEFLATE)),
		"splat_size": s_sz,
		"splat_rgba8_bytes": sb.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(sb.compress(FileAccess.COMPRESSION_DEFLATE)),
	}


static func _write_solid_strip_atlas(dir_path: String, file_name: String, sw: int, sh: int, count: int, fill: Color) -> String:
	var stride_x: int = sw + 1
	var img_w: int = maxi(1, count * stride_x - 1)
	var img := Image.create(img_w, sh, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for i in range(count):
		var ox: int = i * stride_x
		for y in range(sh):
			for x in range(sw):
				img.set_pixel(ox + x, y, fill)
	var full_p: String = dir_path.path_join(file_name)
	img.save_png(full_p)
	return file_name


static func _make_strip_atlas_meta(sw: int, sh: int, count: int, img_w: int) -> Dictionary:
	var tr: Array = []
	var lut: Array = []
	for i in range(count):
		tr.append([0, 0, sw, sh])
		lut.append(i)
	return {
		"layout": "horizontal",
		"cols": count,
		"rows": 1,
		"width": img_w,
		"height": sh,
		"cell_padding": 1,
		"stride_x": sw + 1,
		"stride_y": sh + 1,
		"tight_rects": tr,
		"z_remap_lut": lut,
		"unique_slice_count": count,
	}


static func _write_gyro_fixture(base_dir: String) -> String:
	var d: String = base_dir.path_join("gyro_rig")
	DirAccess.make_dir_recursive_absolute(d)
	var hull_f: String = _write_solid_strip_atlas(d, "hull.png", 16, 16, 12, Color(0.28, 0.56, 0.30, 1.0))
	var tur_f: String = _write_solid_strip_atlas(d, "turret.png", 12, 12, 12, Color(0.92, 0.78, 0.18, 1.0))
	var gun_f: String = _write_solid_strip_atlas(d, "gun.png", 4, 10, 3, Color(0.92, 0.30, 0.24, 1.0))
	var norm_f: String = _write_solid_strip_atlas(d, "norm1.png", 1, 1, 1, Color(0.5, 0.5, 1.0, 1.0))
	var meta: Dictionary = {
		"schema_version": "3.0",
		"export_format": "stack",
		"asset_id": "g32_gyro",
		"canonical_size": [20, 20, 24],
		"working_size": [20, 20, 24],
		"slice_count": 24,
		"z_scale": 1.0,
		"canonical_dz": 1.0,
		"parts": [
			{
				"id": "hull",
				"name": "hull",
				"motion_type": "static",
				"parent_id": null,
				"local_anchor_xy": [0.0, 0.0],
				"base_yaw_deg": 0.0,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 12,
				"slice_size": [16, 16],
				"slice_count": 12,
				"z_offset": 0,
				"pivot_xy": [8.0, 8.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": _make_strip_atlas_meta(16, 16, 12, 12 * 17 - 1),
				"files": {"color": hull_f, "normal": norm_f},
			},
			{
				"id": "turret",
				"name": "turret",
				"motion_type": "turret",
				"parent_id": "hull",
				"local_anchor_xy": [0.0, 0.0],
				"base_yaw_deg": 0.0,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 12,
				"slice_size": [12, 12],
				"slice_count": 12,
				"z_offset": 12,
				"pivot_xy": [6.0, 6.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": _make_strip_atlas_meta(12, 12, 12, 12 * 13 - 1),
				"files": {"color": tur_f, "normal": norm_f},
			},
			{
				"id": "gun",
				"name": "gun",
				"motion_type": "static",
				"parent_id": "turret",
				"local_anchor_xy": [0.0, 0.0],
				"base_yaw_deg": 0.0,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 3,
				"slice_size": [4, 10],
				"slice_count": 3,
				"z_offset": 16,
				"pivot_xy": [2.0, 2.0],
				"attach_offset_xy": [0.0, 6.0],
				"atlas": _make_strip_atlas_meta(4, 10, 3, 3 * 5 - 1),
				"files": {"color": gun_f, "normal": norm_f},
			},
		],
		"sockets": [],
		"clips": [],
	}
	var mp: String = d.path_join("metadata.json")
	var fa := FileAccess.open(mp, FileAccess.WRITE)
	fa.store_string(JSON.stringify(meta))
	fa.close()
	return mp


static func _write_piston_fixture(base_dir: String) -> String:
	var d: String = base_dir.path_join("piston_rig")
	DirAccess.make_dir_recursive_absolute(d)
	var base_f: String = _write_solid_strip_atlas(d, "base.png", 8, 8, 2, Color(0.45, 0.48, 0.52, 1.0))
	var pist_f: String = _write_solid_strip_atlas(d, "piston.png", 8, 8, 8, Color(0.95, 0.32, 0.22, 1.0))
	var cap_f: String = _write_solid_strip_atlas(d, "cap.png", 10, 10, 2, Color(0.98, 0.90, 0.25, 1.0))
	var neigh_f: String = _write_solid_strip_atlas(d, "neigh.png", 8, 8, 16, Color(0.24, 0.62, 0.95, 1.0))
	var norm_f: String = _write_solid_strip_atlas(d, "norm1.png", 1, 1, 1, Color(0.5, 0.5, 1.0, 1.0))
	var meta: Dictionary = {
		"schema_version": "3.0",
		"export_format": "stack",
		"asset_id": "g32_piston",
		"canonical_size": [48, 24, 16],
		"working_size": [48, 24, 16],
		"slice_count": 16,
		"z_scale": 1.0,
		"canonical_dz": 0.5,
		"parts": [
			{
				"id": "base",
				"name": "base",
				"motion_type": "static",
				"parent_id": null,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 2,
				"slice_size": [8, 8],
				"slice_count": 2,
				"z_offset": 0,
				"pivot_xy": [4.0, 4.0],
				"attach_offset_xy": [-14.0, 0.0],
				"atlas": _make_strip_atlas_meta(8, 8, 2, 2 * 9 - 1),
				"files": {"color": base_f, "normal": norm_f},
			},
			{
				"id": "piston",
				"name": "piston",
				"motion_type": "static",
				"parent_id": "base",
				"motion": {"mode": "piston", "axis": "z", "direction": 1, "speed_deg_s": 90.0, "sweep_deg": 0.0, "stroke_px": 4.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 8,
				"slice_size": [8, 8],
				"slice_count": 8,
				"z_offset": 2,
				"pivot_xy": [4.0, 4.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": _make_strip_atlas_meta(8, 8, 8, 8 * 9 - 1),
				"files": {"color": pist_f, "normal": norm_f},
			},
			{
				"id": "piston_cap",
				"name": "piston_cap",
				"motion_type": "static",
				"parent_id": "piston",
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 2,
				"slice_size": [10, 10],
				"slice_count": 2,
				"z_offset": 10,
				"pivot_xy": [5.0, 5.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": _make_strip_atlas_meta(10, 10, 2, 2 * 11 - 1),
				"files": {"color": cap_f, "normal": norm_f},
			},
			{
				"id": "neighbor",
				"name": "neighbor",
				"motion_type": "static",
				"parent_id": null,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 16,
				"slice_size": [8, 8],
				"slice_count": 16,
				"z_offset": 0,
				"pivot_xy": [4.0, 4.0],
				"attach_offset_xy": [18.0, 0.0],
				"atlas": _make_strip_atlas_meta(8, 8, 16, 16 * 9 - 1),
				"files": {"color": neigh_f, "normal": norm_f},
			},
		],
		"sockets": [],
		"clips": [],
	}
	var mp: String = d.path_join("metadata.json")
	var fa := FileAccess.open(mp, FileAccess.WRITE)
	fa.store_string(JSON.stringify(meta))
	fa.close()
	return mp


static func _write_gait_scan_fixture(base_dir: String) -> String:
	var d: String = base_dir.path_join("gait_scan")
	DirAccess.make_dir_recursive_absolute(d)
	var body_f: String = _write_solid_strip_atlas(d, "body.png", 8, 8, 8, Color(0.55, 0.65, 0.85, 1.0))
	var rad_f: String = _write_solid_strip_atlas(d, "radar.png", 6, 4, 2, Color(0.95, 0.85, 0.30, 1.0))
	var norm_f: String = _write_solid_strip_atlas(d, "norm1.png", 1, 1, 1, Color(0.5, 0.5, 1.0, 1.0))
	var meta: Dictionary = {
		"schema_version": "3.0",
		"export_format": "stack",
		"asset_id": "g32_gait_scan",
		"canonical_size": [12, 12, 10],
		"working_size": [12, 12, 10],
		"slice_count": 10,
		"z_scale": 1.0,
		"canonical_dz": 1.0,
		"ground_speed": {"walk": 24.0},
		"parts": [
			{
				"id": "body",
				"name": "body",
				"motion_type": "static",
				"parent_id": null,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 4, "symmetry_period": 360},
				"frame_count": 4,
				"slices_per_frame": 2,
				"slice_size": [8, 8],
				"slice_count": 8,
				"z_offset": 0,
				"pivot_xy": [4.0, 4.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": _make_strip_atlas_meta(8, 8, 8, 8 * 9 - 1),
				"files": {"color": body_f, "normal": norm_f},
			},
			{
				"id": "radar",
				"name": "radar",
				"motion_type": "static",
				"parent_id": "body",
				"motion": {"mode": "scan_pause", "axis": "z", "direction": 1, "speed_deg_s": 90.0, "sweep_deg": 45.0, "pause_sec": 0.6, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": 2,
				"slice_size": [6, 4],
				"slice_count": 2,
				"z_offset": 4,
				"pivot_xy": [3.0, 2.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": _make_strip_atlas_meta(6, 4, 2, 2 * 7 - 1),
				"files": {"color": rad_f, "normal": norm_f},
			},
		],
		"sockets": [],
		"clips": [{"id": "walk", "start": 0, "count": 4, "fps": 8.0, "loop": true}],
	}
	var mp: String = d.path_join("metadata.json")
	var fa := FileAccess.open(mp, FileAccess.WRITE)
	fa.store_string(JSON.stringify(meta))
	fa.close()
	return mp


# ---------------------------------------------------------------------------
# Headless Gate: G32-CPU-V166
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)

	var ok_so: bool = _test_cpu_second_order(assert_cb)
	var ok_ch: bool = _test_cpu_chassis_and_pose_stack(assert_cb)
	var ok_tu: bool = _test_cpu_turret(assert_cb)
	var ok_ga: bool = _test_cpu_gait_and_walker(assert_cb)
	var ok_pr: bool = _test_cpu_remaining_primitives(assert_cb)
	var ok_ps: bool = _test_cpu_pose_sig_all_fields(assert_cb)
	var ok_tp: bool = _test_cpu_template_2d_v166(assert_cb, root_node)

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g32_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G32-CPU orphan leak: delta=%d" % orphans_d)
	_g32_cpu_ok = ok_so and ok_ch and ok_tu and ok_ga and ok_pr and ok_ps and ok_tp and orphans_d == 0
	print("PASS G32-CPU-V166: so=%s chassis=%s(sg_err=%.6f,sleep=%.3fs) turret=%s gait=%s prims=%s(vram=%d) pose_sig=%s tpl=%s | orphans_delta=%d" % [
		str(ok_so), str(ok_ch), _g32_cpu_semigroup_err, _g32_cpu_sleep_sec,
		str(ok_tu), str(ok_ga), str(ok_pr), _g32_cpu_vram_guard,
		str(ok_ps), str(ok_tp), orphans_d,
	])


func _test_cpu_second_order(assert_cb: Callable) -> bool:
	var ok: bool = true
	# 20/60/144 Hz convergence
	var final_s: Array[float] = []
	var final_v: Array[Vector2] = []
	for hz in [20.0, 60.0, 144.0]:
		var s := _MotionLib.SecondOrderScalar.new(2.5, 0.7, 0.0, 0.0)
		var v := _MotionLib.SecondOrderVec2.new(2.5, 0.7, 0.0, Vector2.ZERO)
		var dt: float = 1.0 / hz
		var n: int = int(ceil(2.0 * hz))
		for _i in range(n):
			s.step(1.0, dt)
			v.step(Vector2(1.0, -0.5), dt)
		var conv_ok: bool = absf(s.y - 1.0) < 0.02 and v.y.distance_to(Vector2(1.0, -0.5)) < 0.02
		assert_cb.call(conv_ok, "G32-CPU SecondOrder failed to converge at %.0f Hz: s=%.4f v=%s" % [hz, s.y, str(v.y)])
		ok = ok and conv_ok
		final_s.append(s.y)
		final_v.append(v.y)

	# Underdamped overshoot (z < 1)
	var s_under := _MotionLib.SecondOrderScalar.new(3.0, 0.35, 0.0, 0.0)
	var peak_under: float = -10.0
	for _i in range(120):
		peak_under = maxf(peak_under, s_under.step(1.0, 1.0 / 60.0))
	assert_cb.call(peak_under > 1.10, "G32-CPU underdamped must overshoot (peak=%.4f)" % peak_under)
	ok = ok and peak_under > 1.10

	# Overdamped (z > 1, no overshoot)
	var s_over := _MotionLib.SecondOrderScalar.new(3.0, 1.6, 0.0, 0.0)
	var peak_over: float = -10.0
	for _i in range(180):
		peak_over = maxf(peak_over, s_over.step(1.0, 1.0 / 60.0))
	assert_cb.call(peak_over <= 1.0 + 1e-4 and s_over.y > 0.95, "G32-CPU overdamped invalid: peak=%.4f final=%.4f" % [peak_over, s_over.y])
	ok = ok and peak_over <= 1.0 + 1e-4 and s_over.y > 0.95

	# Anticipation (r < 0 dips negative on positive step)
	var s_ant := _MotionLib.SecondOrderScalar.new(2.5, 0.7, -1.5, 0.0)
	var min_ant: float = 10.0
	for _i in range(60):
		min_ant = minf(min_ant, s_ant.step(1.0, 1.0 / 60.0))
	assert_cb.call(min_ant < -0.02, "G32-CPU anticipation (r<0) must dip negative (min=%.4f)" % min_ant)
	ok = ok and min_ant < -0.02

	# NaN / Inf / dt=0 / dt=100 stability
	var s_bad := _MotionLib.SecondOrderScalar.new(3.0, 0.65, 0.5, 0.5)
	var v_bad := _MotionLib.SecondOrderVec2.new(3.0, 0.65, 0.5, Vector2(0.5, -0.5))
	var s0: float = s_bad.step(1.0, 0.0)
	var v0: Vector2 = v_bad.step(Vector2(2.0, 2.0), 0.0)
	assert_cb.call(absf(s0 - 0.5) <= 1e-6 and v0.is_equal_approx(Vector2(0.5, -0.5)), "G32-CPU dt=0 must freeze SecondOrder")
	ok = ok and absf(s0 - 0.5) <= 1e-6
	for _i in range(10):
		var sy: float = s_bad.step(NAN, 100.0)
		var sy2: float = s_bad.step(INF, 0.016)
		var vy: Vector2 = v_bad.step(Vector2(NAN, INF), 100.0)
		var vy2: Vector2 = v_bad.step(Vector2(1.0, 1.0), NAN)
		var fin: bool = is_finite(sy) and is_finite(sy2) and is_finite(vy.x) and is_finite(vy.y) and is_finite(vy2.x) and is_finite(vy2.y)
		if not fin:
			assert_cb.call(false, "G32-CPU SecondOrder produced non-finite value")
			ok = false
			break

	_g32_cpu_so_ok = ok
	return ok


func _test_cpu_chassis_and_pose_stack(assert_cb: Callable) -> bool:
	var ok: bool = true
	# 1. Closed-form semigroup error < 1e-4 across 20/60/144 Hz and all 3 damping regimes
	var max_sg_err: float = 0.0
	for z_val in [0.55, 1.0, 1.45]:
		var wn: float = 18.0
		var ref: Vector2 = _MotionLib.ChassisBody2D._propagate_spring_1d(0.25, -0.8, 0.5, wn, z_val)
		for hz in [20.0, 60.0, 144.0]:
			var dt: float = 1.0 / hz
			var steps: int = int(round(0.5 * hz))
			var st := Vector2(0.25, -0.8)
			for _i in range(steps):
				st = _MotionLib.ChassisBody2D._propagate_spring_1d(st.x, st.y, dt, wn, z_val)
			var err: float = st.distance_to(ref)
			max_sg_err = maxf(max_sg_err, err)
	_g32_cpu_semigroup_err = max_sg_err
	assert_cb.call(max_sg_err < 1e-4, "G32-CPU Chassis semigroup error=%.6f >= 1e-4" % max_sg_err)
	ok = ok and max_sg_err < 1e-4

	# 2. Monotonic Lyapunov sleep (< 0.40 s, zero chatter)
	var ch_s := _MotionLib.ChassisBody2D.new()
	ch_s.reset(Vector2.ZERO, 0.0)
	ch_s.omega_n = 26.0
	ch_s.zeta = 0.72
	ch_s.apply_recoil_impulse(1.8, 0.0, 0.0)
	assert_cb.call(not ch_s.is_sleeping, "G32-CPU Chassis must wake on recoil impulse")
	var slept_at: float = -1.0
	var dt_s: float = 1.0 / 60.0
	for i in range(1, 60):
		var r: Dictionary = ch_s.step(dt_s)
		if bool(r["is_sleeping"]):
			slept_at = float(i) * dt_s
			break
	_g32_cpu_sleep_sec = slept_at
	var sleep_ok: bool = slept_at > 0.0 and slept_at < 0.40
	assert_cb.call(sleep_ok, "G32-CPU Chassis Lyapunov sleep time=%.3fs (expected 0 < t < 0.40)" % slept_at)
	ok = ok and sleep_ok
	# Zero chatter once sleeping (including with output-only idle rumble!)
	var chatter: bool = false
	for _i in range(30):
		var r2: Dictionary = ch_s.step(dt_s)
		if not bool(r2["is_sleeping"]):
			chatter = true
	assert_cb.call(not chatter, "G32-CPU Chassis woke from idle rumble / chattered after sleeping")
	ok = ok and (not chatter)

	# 3. Unified +X forward axis signs
	var ch_sq := _MotionLib.ChassisBody2D.new()
	ch_sq.reset(Vector2.ZERO, 0.0)
	var r_sq: Dictionary = ch_sq.step(0.05, Callable(), 120.0)
	var squat_ok: bool = float(r_sq["pitch_rad"]) > 0.01 and (r_sq["tilt_world_xy"] as Vector2).x < -0.01
	assert_cb.call(squat_ok, "G32-CPU Squat (+accel) must pitch + / tilt -X: %s" % str(r_sq))
	ok = ok and squat_ok

	var ch_dv := _MotionLib.ChassisBody2D.new()
	ch_dv.reset(Vector2.ZERO, 0.0)
	var r_dv: Dictionary = ch_dv.step(0.05, Callable(), -120.0)
	var dive_ok: bool = float(r_dv["pitch_rad"]) < -0.01 and (r_dv["tilt_world_xy"] as Vector2).x > 0.01
	assert_cb.call(dive_ok, "G32-CPU Dive (-accel) must pitch - / tilt +X: %s" % str(r_dv))
	ok = ok and dive_ok

	var ch_rf := _MotionLib.ChassisBody2D.new()
	ch_rf.reset(Vector2.ZERO, 0.0)
	ch_rf.apply_recoil_impulse(2.5, 0.0, 0.0)
	var rf_vel_ok: bool = ch_rf.pitch_vel > 2.0 and absf(ch_rf.roll_vel) < 1e-4
	var r_rf: Dictionary = ch_rf.step(0.04)
	var rf_ok: bool = rf_vel_ok and (r_rf["tilt_world_xy"] as Vector2).x < -0.01
	assert_cb.call(rf_ok, "G32-CPU Forward recoil dpsi=0 must give +pitch/-fwd: %s" % str(r_rf))
	ok = ok and rf_ok

	var ch_rb := _MotionLib.ChassisBody2D.new()
	ch_rb.reset(Vector2.ZERO, 0.0)
	ch_rb.apply_recoil_impulse(2.5, PI * 0.5, 0.0)
	var rb_vel_ok: bool = ch_rb.roll_vel < -2.0 and absf(ch_rb.pitch_vel) < 1e-4
	var r_rb: Dictionary = ch_rb.step(0.04)
	var rb_ok: bool = rb_vel_ok and (r_rb["tilt_world_xy"] as Vector2).y < -0.01
	assert_cb.call(rb_ok, "G32-CPU Broadside recoil dpsi=90 must give -roll/-rgt: %s" % str(r_rb))
	ok = ok and rb_ok

	# 4. Differential left/right tread phases (v_left = fwd + yr*tw, v_right = fwd - yr*tw)
	var ch_tr := _MotionLib.ChassisBody2D.new()
	ch_tr.reset(Vector2.ZERO, 0.0)
	ch_tr.track_half_w = 10.0
	ch_tr.wheel_radius = 4.0
	var r_tr: Dictionary = ch_tr.step(0.1, Callable(), 0.0, 12.0, 0.5)
	var exp_l: float = fposmod((12.0 + 0.5 * 10.0) * 0.1 / 4.0, 4.0)
	var exp_r: float = fposmod((12.0 - 0.5 * 10.0) * 0.1 / 4.0, 4.0)
	var tr_ok: bool = absf(float(r_tr["tread_phase_left"]) - exp_l) < 1e-5 and absf(float(r_tr["tread_phase_right"]) - exp_r) < 1e-5
	assert_cb.call(tr_ok, "G32-CPU differential treads mismatch: L=%.5f(exp %.5f) R=%.5f(exp %.5f)" % [
		float(r_tr["tread_phase_left"]), exp_l, float(r_tr["tread_phase_right"]), exp_r,
	])
	ok = ok and tr_ok

	# 5. 360-deg camera orbit invariance on sleeping tilted tank + Direct write coexistence + 5-channel stack
	var unit := _SpriteStack2D.new()
	unit.yaw_deg = 0.0
	unit.auto_animate = false
	var world_sh := Vector2(3.0, -1.5)
	unit.set_pose_layer("chassis", world_sh, 1.0, 0.0, 0.0, 1.0, false, false)
	var orbit_ok: bool = true
	for ang_d in [0.0, 90.0, 180.0, 270.0, 360.0]:
		unit.yaw_deg = ang_d
		var ar: float = deg_to_rad(ang_d)
		var exp_sh := Vector2(world_sh.x * cos(ar) - world_sh.y * sin(ar), world_sh.x * sin(ar) + world_sh.y * cos(ar))
		if unit.deform_shear_xy.distance_to(exp_sh) > 1e-4:
			assert_cb.call(false, "G32-CPU orbit invariance failed at yaw=%.0f: got=%s exp=%s" % [ang_d, str(unit.deform_shear_xy), str(exp_sh)])
			orbit_ok = false
	ok = ok and orbit_ok

	# Direct write + Pose Stack coexistence
	unit.yaw_deg = 0.0
	unit.clear_all_pose_layers()
	unit.deform_shear_xy = Vector2(1.0, 0.5)
	unit.set_pose_layer("chassis", Vector2(2.0, -0.5), 1.0, 0.0, 0.0, 1.0, false, false)
	var coex_ok: bool = unit.deform_shear_xy.is_equal_approx(Vector2(3.0, 0.0))
	assert_cb.call(coex_ok, "G32-CPU direct write + Pose Stack coexistence failed: %s" % str(unit.deform_shear_xy))
	ok = ok and coex_ok

	# 5-channel composition: buoyancy + chassis + impact + organic xy_scale without touching squash_stretch
	unit.deform_shear_xy = Vector2.ZERO
	unit.clear_all_pose_layers()
	var sq_legacy_before: float = unit.squash_stretch
	unit.set_pose_layer("buoyancy", Vector2(0.5, 0.0), 1.0, 0.0, 2.0, 1.0, false, false)
	unit.set_pose_layer("chassis", Vector2(1.0, 0.5), 0.95, 0.1, 0.0, 1.0, false, false)
	unit.set_pose_layer("impact", Vector2(-0.25, 0.25), 0.90, -0.05, 0.0, 1.0, false, false)
	unit.set_pose_layer("organic", Vector2.ZERO, 0.80, 0.0, 0.0, 1.118, false, false)
	var cp: Dictionary = unit.get_composed_pose()
	var comp_ok: bool = (
		(cp["deform_shear_xy"] as Vector2).is_equal_approx(Vector2(1.25, 0.75))
		and absf(float(cp["deform_squash_z"]) - (0.95 * 0.90 * 0.80)) < 1e-4
		and absf(float(cp["deform_twist_z"]) - 0.05) < 1e-4
		and absf(float(cp["alt_vox"]) - 2.0) < 1e-4
		and absf(float(cp["xy_scale"]) - 1.118) < 1e-4
		and absf(unit.squash_stretch - sq_legacy_before) < 1e-6
		and int(cp["layer_count"]) == 4
	)
	assert_cb.call(comp_ok, "G32-CPU 5-channel pose composition failed: %s legacy_sq=%.4f" % [str(cp), unit.squash_stretch])
	ok = ok and comp_ok

	unit.free()
	_g32_cpu_chassis_ok = ok
	return ok


func _test_cpu_turret(assert_cb: Callable) -> bool:
	var ok: bool = true
	# +/-180 crossing negative control: +178 -> -178 MUST turn +4 deg, NEVER -356 deg!
	var tc := _MotionLib.TurretController2D.new()
	tc.max_slew_deg_s = 120.0
	tc.arc_limited = false
	tc.reset(deg_to_rad(178.0), 0.0)
	var prev_cmd: float = tc.cmd_rel_yaw
	var turned_positive: bool = true
	for _i in range(15):
		tc.step(deg_to_rad(-178.0), 0.0, 1.0 / 60.0)
		var dstep: float = tc.cmd_rel_yaw - prev_cmd
		if dstep < -1e-6 or dstep > deg_to_rad(tc.max_slew_deg_s * (1.0 / 60.0)) + 1e-5:
			turned_positive = false
		prev_cmd = tc.cmd_rel_yaw
	var cross_ok: bool = turned_positive and absf(rad_to_deg(tc.cmd_rel_yaw) - 182.0) < 0.25
	assert_cb.call(cross_ok, "G32-CPU turret +/-180 crossing failed: cmd=%.2f deg (expected +182.0)" % rad_to_deg(tc.cmd_rel_yaw))
	ok = ok and cross_ok

	# Hull-local arc clamp [-45, +45]
	var tc_arc := _MotionLib.TurretController2D.new()
	tc_arc.arc_limited = true
	tc_arc.arc_min_deg = -45.0
	tc_arc.arc_max_deg = 45.0
	tc_arc.max_slew_deg_s = 360.0
	tc_arc.reset(0.0, 0.0)
	for _i in range(60):
		tc_arc.step(deg_to_rad(120.0), 0.0, 1.0 / 60.0)
	var arc_ok: bool = absf(rad_to_deg(tc_arc.cmd_rel_yaw) - 45.0) < 0.2 and absf(rad_to_deg(tc_arc.rel_yaw_rad) - 45.0) < 1.0
	assert_cb.call(arc_ok, "G32-CPU turret arc clamp failed: cmd=%.2f rel=%.2f" % [rad_to_deg(tc_arc.cmd_rel_yaw), rad_to_deg(tc_arc.rel_yaw_rad)])
	ok = ok and arc_ok

	# Auto-discovery & fire_turret_with_recoil on grizzly_v2
	var tank := _SpriteStack2D.new()
	var err: Error = tank.load_manifest(TANK_MANIFEST)
	assert_cb.call(err == OK, "G32-CPU grizzly_v2 load failed: err=%d" % int(err))
	var tid: String = tank.find_part_id_by_motion("turret")
	var disc_ok: bool = tid == "grizzly-turret"
	assert_cb.call(disc_ok, "G32-CPU find_part_id_by_motion('turret')='%s' != 'grizzly-turret'" % tid)
	ok = ok and disc_ok

	var ch: RefCounted = tank.get_chassis_body()
	ch.call("reset", Vector2.ZERO, 0.0)
	var fired: Array[Dictionary] = tank.fire_turret_with_recoil("", "", 2.4, 0.0)
	var hit_muzzle: bool = false
	for fd in fired:
		if str(fd.get("socket_id", "")) == "muzzle_0":
			hit_muzzle = true
	var recoil_ok: bool = hit_muzzle and (not bool(ch.get("is_sleeping"))) and float(ch.get("pitch_vel")) > 1.5
	assert_cb.call(recoil_ok, "G32-CPU fire_turret_with_recoil failed: fired=%s sleep=%s pvel=%.3f" % [
		str(fired), str(ch.get("is_sleeping")), float(ch.get("pitch_vel")),
	])
	ok = ok and recoil_ok

	tank.free()
	_g32_cpu_turret_ok = ok
	return ok


func _test_cpu_gait_and_walker(assert_cb: Callable) -> bool:
	var ok: bool = true
	# DistanceGait2D with automatic Path A ground_speed read + _external_clip_driver + auto_animate=true
	var mp: String = _write_gait_scan_fixture(TEMP_ROOT)
	var unit := _SpriteStack2D.new()
	assert_cb.call(unit.load_manifest(mp) == OK, "G32-CPU gait_scan fixture load failed")
	unit.auto_animate = true
	unit.current_clip = "walk" # 4 frames @ 8 fps => clip_dur = 0.5 s; ground_speed = 24 => stride = 12 vox
	var r1: Dictionary = unit.step_distance_gait(0.1, 3.0, "walk")
	var ct_after: float = float(unit.get("_clip_time"))
	# Calling _process must NOT double-step _clip_time when _external_clip_driver is active
	unit._process(0.125)
	var ct_post_proc: float = float(unit.get("_clip_time"))
	var gs_ok: bool = (
		bool(unit.is_external_clip_driver())
		and absf(unit.get_clip_ground_speed("walk") - 24.0) < 1e-4
		and absf(float(r1["phase"]) - 0.25) < 1e-4
		and absf(ct_after - 0.125) < 1e-4
		and absf(ct_post_proc - ct_after) < 1e-6
	)
	assert_cb.call(gs_ok, "G32-CPU DistanceGait2D failed: phase=%.4f ct=%.4f post_proc=%.4f gs=%.2f" % [
		float(r1["phase"]), ct_after, ct_post_proc, unit.get_clip_ground_speed("walk"),
	])
	ok = ok and gs_ok
	# Instant stop plant
	var r_stop: Dictionary = unit.step_distance_gait(0.05, 0.0, "walk")
	var stop_ok: bool = (
		not bool(r_stop["moving"])
		and float(r_stop["phase"]) == 0.0
		and float(r_stop["clip_time"]) == 0.0
		and float(r_stop["bob_px"]) == 0.0
		and float(r_stop["twist_rad"]) == 0.0
	)
	assert_cb.call(stop_ok, "G32-CPU DistanceGait2D instant stop plant failed: %s" % str(r_stop))
	ok = ok and stop_ok

	# Static "scan_pause" dwell check: hold constant yaw during pause window
	unit.auto_animate = true
	var radar_part: Dictionary = {}
	for p in (unit.get("_parts") as Array):
		if str((p as Dictionary)["id"]) == "radar":
			radar_part = p as Dictionary
	# sweep_deg=45, speed=90 => sw_dur = 90/90 = 1.0 s; pause_sec = 0.6 s => pause is [1.0, 1.6]
	unit.set("_anim_time", 1.15)
	var sp_a: float = float((unit.call("_evaluate_part_motion", radar_part) as Dictionary)["yaw_rad"])
	unit.set("_anim_time", 1.45)
	var sp_b: float = float((unit.call("_evaluate_part_motion", radar_part) as Dictionary)["yaw_rad"])
	var sp_ok: bool = absf(sp_a - sp_b) < 1e-5 and absf(rad_to_deg(sp_a) - 45.0) < 0.2
	assert_cb.call(sp_ok, "G32-CPU scan_pause dwell failed: a=%.2f b=%.2f deg" % [rad_to_deg(sp_a), rad_to_deg(sp_b)])
	ok = ok and sp_ok
	unit.free()

	# ProceduralWalker2D: 2/4/6/8 legs + odd normalization + in-place turn + <= N/2 exclusion + height_fn + stomp + counter-tilt
	var odd_w := _MotionLib.ProceduralWalker2D.new(5, 10.0, 10.0)
	var odd_ok: bool = odd_w.leg_count == 4
	assert_cb.call(odd_ok, "G32-CPU odd leg_count=5 must normalize to 4, got %d" % odd_w.leg_count)
	ok = ok and odd_ok

	var slope_fn := func(x: float, _y: float) -> float: return x * 0.25
	for lc in [2, 4, 6, 8]:
		var wk := _MotionLib.ProceduralWalker2D.new(lc, 12.0, 10.0)
		wk.step_threshold = 4.0
		wk.step_duration = 0.14
		wk.reset(Vector2.ZERO, 0.0, slope_fn)
		var max_sw: int = 0
		var saw_stomp: bool = false
		var saw_tilt: bool = false
		var saw_height: bool = false
		var h_yaw: float = 0.0
		for _s in range(45):
			h_yaw += 1.8 * 0.04 # pure in-place turning (vel == Vector2.ZERO!)
			var wr: Dictionary = wk.step(Vector2.ZERO, h_yaw, Vector2.ZERO, 0.04, slope_fn)
			max_sw = maxi(max_sw, int(wr["swinging_count"]))
			if not (wr["stomp_events"] as Array).is_empty():
				saw_stomp = true
			if absf(float(wr["pitch_rad"])) > 1e-4 or absf(float(wr["roll_rad"])) > 1e-4:
				saw_tilt = true
			for f_v in (wr["feet"] as Array):
				var fd: Dictionary = f_v as Dictionary
				if absf(float(fd["foot_z"])) > 0.2:
					saw_height = true
		var need_tilt: bool = (lc == 2 or lc == 6)
		var lc_ok: bool = max_sw > 0 and max_sw <= int(lc / 2) and saw_stomp and (saw_tilt or not need_tilt) and saw_height
		assert_cb.call(lc_ok, "G32-CPU walker %d-leg in-place turn failed: max_sw=%d stomp=%s tilt=%s h=%s" % [
			lc, max_sw, str(saw_stomp), str(saw_tilt), str(saw_height),
		])
		ok = ok and lc_ok

	# Verify single-leg counter-tilt explicitly on 4-leg walker (symmetric diagonal pairs balance to 0)
	var wk_tilt := _MotionLib.ProceduralWalker2D.new(4, 12.0, 10.0)
	wk_tilt.step_threshold = 4.0
	wk_tilt.step_duration = 0.2
	wk_tilt.reset(Vector2.ZERO, 0.0, slope_fn)
	wk_tilt._feet[0]["stepping"] = true
	wk_tilt._feet[0]["u"] = 0.4
	var wtr: Dictionary = wk_tilt.step(Vector2.ZERO, 0.0, Vector2.ZERO, 0.05, slope_fn)
	var single_tilt_ok: bool = absf(float(wtr["pitch_rad"])) > 1e-3 and absf(float(wtr["roll_rad"])) > 1e-3
	assert_cb.call(single_tilt_ok, "G32-CPU walker single-leg counter-tilt failed: p=%.4f r=%.4f" % [float(wtr["pitch_rad"]), float(wtr["roll_rad"])])
	ok = ok and single_tilt_ok

	_g32_cpu_gait_ok = ok
	return ok


func _test_cpu_remaining_primitives(assert_cb: Callable) -> bool:
	var ok: bool = true

	# ChainBody2D: TRAILING reverse anti-flip
	var ch_tr := _MotionLib.ChainBody2D.new([10.0, 10.0, 10.0], _MotionLib.ChainBody2D.TOPOLOGY_TRAILING)
	ch_tr.reset(Vector2.ZERO, 0.0)
	# Force sudden 180-deg reversal (dot < -0.95)
	ch_tr.positions[1] = Vector2(10.0, 0.0)
	var tr_res: Array[Dictionary] = ch_tr.step(Vector2.ZERO, 0.0, 0.016)
	var d_seg1: float = (tr_res[0]["pos_xy"] as Vector2).distance_to(tr_res[1]["pos_xy"] as Vector2)
	var tr_ok: bool = (
		absf(d_seg1 - 10.0) < 1e-3
		and is_finite(float(tr_res[1]["yaw_rad"]))
		and absf(wrapf(float(tr_res[1]["yaw_rad"]), -PI, PI)) < PI * 0.96
	)
	assert_cb.call(tr_ok, "G32-CPU ChainBody2D TRAILING anti-flip failed: seg1=%.3f yaw=%.3f" % [d_seg1, float(tr_res[1]["yaw_rad"])])
	ok = ok and tr_ok

	# ChainBody2D: TETHERED PBD Verlet + pin_tail + dt==0 freeze
	var ch_te := _MotionLib.ChainBody2D.new([10.0, 10.0, 10.0], _MotionLib.ChainBody2D.TOPOLOGY_TETHERED)
	ch_te.pin_tail = true
	ch_te.tail_pos_xy = Vector2(24.0, 0.0)
	ch_te.reset(Vector2.ZERO, 0.0)
	for _i in range(20):
		ch_te.step(Vector2.ZERO, 0.0, 0.02, Vector2(0.0, 120.0))
	var tail_dist: float = ch_te.positions[3].distance_to(Vector2(24.0, 0.0))
	var mid_snap: Vector2 = ch_te.positions[1]
	ch_te.step(Vector2.ZERO, 0.0, 0.0, Vector2(0.0, 500.0))
	var te_ok: bool = tail_dist < 1e-4 and ch_te.positions[1].is_equal_approx(mid_snap) and mid_snap.y > 0.5
	assert_cb.call(te_ok, "G32-CPU ChainBody2D TETHERED failed: tail_d=%.5f mid_y=%.3f" % [tail_dist, mid_snap.y])
	ok = ok and te_ok

	# BallisticHopBody2D (+ debris tumble + volume preservation)
	var bh := _MotionLib.BallisticHopBody2D.new()
	bh.reset(Vector2.ZERO, 0.0, 0.0)
	bh.launch(Vector2(40.0, 0.0), 80.0, 6.0, false)
	var saw_land: bool = false
	var saw_spin: bool = false
	var vol_ok: bool = true
	for _i in range(120):
		var br: Dictionary = bh.step(0.02)
		if bool(br["landed"]):
			saw_land = true
		if absf(float(br["yaw_rad"])) > 0.5:
			saw_spin = true
		var vol: float = float(br["xy_scale"]) * float(br["xy_scale"]) * float(br["squash_z"])
		if absf(vol - 1.0) > 1e-2:
			vol_ok = false
	assert_cb.call(saw_land and saw_spin and vol_ok, "G32-CPU BallisticHopBody2D failed: land=%s spin=%s vol=%s" % [str(saw_land), str(saw_spin), str(vol_ok)])
	ok = ok and saw_land and saw_spin and vol_ok

	# OrganicWave2D
	var ow := _MotionLib.OrganicWave2D.new()
	ow.impulse_squash(0.64)
	var ow_vol_ok: bool = absf(ow.xy_scale * ow.xy_scale * ow.squash_z - 1.0) < 1e-3
	var ow_slow: Dictionary = ow.step(0.0, 0.016)
	var ow_fast: Dictionary = ow.step(30.0, 0.016)
	var ow_ok: bool = ow_vol_ok and float(ow_fast["wave_amp_xy"]) > float(ow_slow["wave_amp_xy"])
	assert_cb.call(ow_ok, "G32-CPU OrganicWave2D failed: vol=%s slow=%.2f fast=%.2f" % [str(ow_vol_ok), float(ow_slow["wave_amp_xy"]), float(ow_fast["wave_amp_xy"])])
	ok = ok and ow_ok

	# OrbitPath2D
	var op := _MotionLib.OrbitPath2D.new()
	op.reset(Vector2.ZERO)
	var op_r: Dictionary = {}
	for _i in range(30):
		op_r = op.step(Vector2(20.0, 0.0), 0.02)
	var op_ok: bool = (op_r["anchor_xy"] as Vector2).x > 5.0 and (op_r["offset_xy"] as Vector2).length() > 1.0
	assert_cb.call(op_ok, "G32-CPU OrbitPath2D failed: %s" % str(op_r))
	ok = ok and op_ok

	# HoverFloat2D (+ turn bank sign: +yaw_rate -> +roll_rad)
	var hf := _MotionLib.HoverFloat2D.new()
	hf.reset()
	var hf_r: Dictionary = {}
	for _i in range(25):
		hf_r = hf.step(0.02, 20.0, 1.5, 0.0)
	var hf_ok: bool = float(hf_r["roll_rad"]) > 0.01 and absf(float(hf_r["alt_offset_vox"])) > 0.05
	assert_cb.call(hf_ok, "G32-CPU HoverFloat2D failed: %s" % str(hf_r))
	ok = ok and hf_ok

	# FixedWingBody2D (+ inward bank sign + audit_kinematics)
	var fw := _MotionLib.FixedWingBody2D.new()
	fw.reset()
	var fw_samples: Array = []
	for _i in range(40):
		fw_samples.append(fw.step(Vector2(80.0, 0.0), 0.8, 10.0, 0.02))
	var fw_audit_ok: bool = bool(_MotionLib.FixedWingBody2D.audit_kinematics(fw_samples)["ok"])
	var fw_audit_bad: bool = not bool(_MotionLib.FixedWingBody2D.audit_kinematics([{"speed": 999.0, "roll_rad": 2.0, "pitch_rad": 0.0}])["ok"])
	var fw_bank_ok: bool = fw.roll_rad > 0.05 and fw.pitch_rad > 0.02
	var fw_ok: bool = fw_audit_ok and fw_audit_bad and fw_bank_ok
	assert_cb.call(fw_ok, "G32-CPU FixedWingBody2D failed: audit_ok=%s audit_bad=%s roll=%.3f pitch=%.3f" % [
		str(fw_audit_ok), str(fw_audit_bad), fw.roll_rad, fw.pitch_rad,
	])
	ok = ok and fw_ok

	# RotorBlurState
	var rb := _MotionLib.RotorBlurState.new()
	rb.reset(0.0)
	var rb_0: float = rb.blur_alpha
	for _i in range(60):
		rb.step(1.0, 0.02)
	var rb_ok: bool = rb_0 == 0.0 and rb.blur_alpha > 0.99 and rb.solid_blade_alpha < 0.2
	assert_cb.call(rb_ok, "G32-CPU RotorBlurState failed: b0=%.3f b1=%.3f solid=%.3f" % [rb_0, rb.blur_alpha, rb.solid_blade_alpha])
	ok = ok and rb_ok

	# Actuator2D (0 -> 1 -> 0 lock)
	var act := _MotionLib.Actuator2D.new()
	act.open_delta_xyz = Vector3(0.0, 0.0, 8.0)
	act.open_delta_yaw_rad = PI * 0.5
	act.reset(0.0)
	act.set_target(1.0)
	var a_res: Dictionary = {}
	for _i in range(120):
		a_res = act.step(0.02)
	var open_ok: bool = bool(a_res["locked_open"]) and (a_res["delta_xyz"] as Vector3).is_equal_approx(Vector3(0.0, 0.0, 8.0))
	act.set_target(0.0)
	for _i in range(120):
		a_res = act.step(0.02)
	var close_ok: bool = bool(a_res["locked_closed"]) and float(a_res["progress"]) == 0.0
	assert_cb.call(open_ok and close_ok, "G32-CPU Actuator2D failed: open=%s close=%s" % [str(open_ok), str(close_ok)])
	ok = ok and open_ok and close_ok

	# SignalBeacon2D stack-apex fallback + trigger_building_collapse + follow-through + pixel_snap + @socket sync
	var tank := _SpriteStack2D.new()
	assert_cb.call(tank.load_manifest(TANK_MANIFEST) == OK, "G32-CPU tank load for prims failed")
	tank.yaw_deg = 0.0
	tank.pitch_deg = 40.0
	tank.pixel_scale = 2.0
	var sb_res: Dictionary = tank.step_signal_beacon(0.05, "", false)
	var apex_ok: bool = (sb_res["origin_local_px"] as Vector2).y < -5.0
	assert_cb.call(apex_ok, "G32-CPU SignalBeacon apex fallback failed: %s" % str(sb_res["origin_local_px"]))
	ok = ok and apex_ok

	# pixel_snap_motion
	tank.clear_all_pose_layers()
	tank.pixel_snap_motion = true
	tank.pixel_snap_step = 0.5
	tank.set_pose_layer("micro", Vector2(0.31, -0.74), 1.0, 0.0, 0.28, 1.0, true, true)
	var snap_ok: bool = tank.deform_shear_xy.is_equal_approx(Vector2(0.5, -0.5)) and absf(float(tank.get_composed_pose()["alt_vox"]) - 0.5) < 1e-4
	assert_cb.call(snap_ok, "G32-CPU pixel_snap_motion failed: sh=%s alt=%.3f" % [str(tank.deform_shear_xy), float(tank.get_composed_pose()["alt_vox"])])
	ok = ok and snap_ok
	tank.clear_all_pose_layers()

	# @socket sync under standalone altitude_vox & shear (+ gyro part_deform_scale)
	var s0: Dictionary = tank.get_socket_screen_pos("muzzle_0")
	tank.altitude_vox = 12.0
	var lift_exp: float = tank.get_standalone_altitude_lift_px()
	var s_alt: Dictionary = tank.get_socket_screen_pos("muzzle_0")
	var dy_sock: float = (s_alt["local_position"] as Vector2).y - (s0["local_position"] as Vector2).y
	var sock_alt_ok: bool = lift_exp > 5.0 and absf(dy_sock + lift_exp) < 0.25
	assert_cb.call(sock_alt_ok, "G32-CPU @socket altitude sync failed: dy=%.3f lift=%.3f" % [dy_sock, lift_exp])
	tank.altitude_vox = 0.0

	tank.deform_shear_xy = Vector2(6.0, 0.0)
	tank.clear_part_deform_scale()
	var s_sh_full: Dictionary = tank.get_socket_screen_pos("muzzle_0")
	var dx_full: float = (s_sh_full["local_position"] as Vector2).x - (s0["local_position"] as Vector2).x
	tank.set_part_deform_scale("grizzly-turret", 0.20)
	var s_sh_gyro: Dictionary = tank.get_socket_screen_pos("muzzle_0")
	var dx_gyro: float = (s_sh_gyro["local_position"] as Vector2).x - (s0["local_position"] as Vector2).x
	var sock_sh_ok: bool = dx_full > 1.0 and dx_gyro > 0.5 and dx_gyro < dx_full - 0.5
	assert_cb.call(sock_sh_ok, "G32-CPU @socket shear/gyro sync failed: dx_full=%.3f dx_gyro=%.3f" % [dx_full, dx_gyro])
	tank.clear_part_deform_scale()
	tank.deform_shear_xy = Vector2.ZERO
	ok = ok and sock_alt_ok and sock_sh_ok

	# Building collapse + reset (step in 0.1s increments respecting 0.25s clamp)
	tank.trigger_building_collapse(0.5, 4.0)
	for _i in range(6):
		tank.step_building_collapse(0.1)
	var col_sq: float = float(tank.get_composed_pose()["deform_squash_z"])
	var col_ok: bool = col_sq < 0.25
	tank.reset_building_collapse()
	var col_rst_ok: bool = absf(float(tank.get_composed_pose()["deform_squash_z"]) - 1.0) < 1e-4
	assert_cb.call(col_ok and col_rst_ok, "G32-CPU building collapse failed: col_sq=%.3f rst=%s" % [col_sq, str(col_rst_ok)])
	ok = ok and col_ok and col_rst_ok

	# Child Follow-Through lag
	tank.set_part_follow_through("grizzly-gun-0", 4.0, 0.55, 22.0)
	tank.set_part_angle_deg("grizzly-turret", 0.0)
	tank.step_follow_through(0.02)
	tank.set_part_angle_deg("grizzly-turret", 35.0)
	tank.step_follow_through(0.04)
	var ft_lag: float = absf(float((tank.get("_part_follow_through_yaws") as Dictionary).get("grizzly-gun-0", 0.0)))
	assert_cb.call(ft_lag > 0.05, "G32-CPU child follow-through lag too small: %.4f" % ft_lag)
	ok = ok and ft_lag > 0.05
	tank.clear_part_follow_through()
	tank.clear_fx()
	tank.free()

	# Static "piston" canonical_dz < 1 + child envelope
	var pm: String = _write_piston_fixture(TEMP_ROOT)
	var pu := _SpriteStack2D.new()
	assert_cb.call(pu.load_manifest(pm) == OK, "G32-CPU piston fixture load failed")
	var zb: Vector2i = pu.call("_compute_static_z_bounds", pu.get("_parts")) as Vector2i
	# piston z_offset=2, spf=8, stroke_px=4.0, canonical_dz=0.5 => pad=8; piston_cap z_offset=10, spf=2 => 10+2+8 = 20
	var env_ok: bool = zb.y >= 20 and zb.x <= -6
	assert_cb.call(env_ok, "G32-CPU static piston envelope failed: min_z=%d max_z=%d (exp <=-6, >=20)" % [zb.x, zb.y])
	ok = ok and env_ok
	pu.free()

	# register_brush_parting_source: flutter == 0.0 time-invariant radial push & VRAM == 249418
	var terr := _VoxelTerrainCanvas2D.new()
	terr.load_vsmap_dict(_build_flat_meadow_map())
	terr.wind_vec_xy = Vector2.ZERO
	terr.wind_gust_strength = 0.0
	terr.clear_air_field()
	assert_cb.call(terr.register_brush_parting_source("bp0", Vector2.ZERO, 12.0, 3.0), "G32-CPU register_brush_parting_source failed")
	var f0: Vector2 = terr.sample_air_force_xy(Vector2(6.0, 0.0), 0.0, 0.0)
	var f1: Vector2 = terr.sample_air_force_xy(Vector2(6.0, 0.0), 0.37, 0.0)
	var f2: Vector2 = terr.sample_air_force_xy(Vector2(6.0, 0.0), 1.13, 0.0)
	_g32_cpu_vram_guard = int(terr.get_telemetry()["vram_bytes"])
	var bp_ok: bool = (
		f0.x > 0.2
		and f0.is_equal_approx(f1)
		and f0.is_equal_approx(f2)
		and _g32_cpu_vram_guard == EXPECTED_VRAM_BASE
	)
	assert_cb.call(bp_ok, "G32-CPU brush parting flutter=0 failed: f0=%s f1=%s f2=%s vram=%d" % [str(f0), str(f1), str(f2), _g32_cpu_vram_guard])
	ok = ok and bp_ok
	terr.clear_air_field()
	terr.free()

	_g32_cpu_prims_ok = ok
	return ok


func _test_cpu_pose_sig_all_fields(assert_cb: Callable) -> bool:
	var ok: bool = true
	var u := _SpriteStack2D.new()
	assert_cb.call(u.load_manifest(TANK_MANIFEST) == OK, "G32-CPU pose_sig manifest load failed")
	var sig := func() -> int: return int(u.call("_compute_pose_sig"))
	var base: int = sig.call()

	# 1. altitude_vox
	u.altitude_vox = 5.0
	var s1: int = sig.call()
	assert_cb.call(s1 != base, "G32-CPU _compute_pose_sig missed altitude_vox")
	ok = ok and (s1 != base)
	u.altitude_vox = 0.0

	# 2. _pose_alt_vox (via pose layer)
	u.set_pose_layer("sig_alt", Vector2.ZERO, 1.0, 0.0, 4.0, 1.0, false, false)
	var s2: int = sig.call()
	assert_cb.call(s2 != base, "G32-CPU _compute_pose_sig missed _pose_alt_vox")
	ok = ok and (s2 != base)
	u.clear_pose_layer("sig_alt")

	# 3. pixel_snap_motion
	u.pixel_snap_motion = not u.pixel_snap_motion
	var s3: int = sig.call()
	assert_cb.call(s3 != base, "G32-CPU _compute_pose_sig missed pixel_snap_motion")
	ok = ok and (s3 != base)
	u.pixel_snap_motion = not u.pixel_snap_motion

	# 4. pixel_snap_step
	u.pixel_snap_step = 1.0
	var s4: int = sig.call()
	assert_cb.call(s4 != base, "G32-CPU _compute_pose_sig missed pixel_snap_step")
	ok = ok and (s4 != base)
	u.pixel_snap_step = 0.5

	# 5. _pose_xy_scale
	u.set_pose_layer("sig_xys", Vector2.ZERO, 1.0, 0.0, 0.0, 1.25, false, false)
	var s5: int = sig.call()
	assert_cb.call(s5 != base, "G32-CPU _compute_pose_sig missed _pose_xy_scale")
	ok = ok and (s5 != base)
	u.clear_pose_layer("sig_xys")

	# 6. _collapse_active
	u.set("_collapse_active", true)
	var s6: int = sig.call()
	assert_cb.call(s6 != base, "G32-CPU _compute_pose_sig missed _collapse_active")
	ok = ok and (s6 != base)
	u.set("_collapse_active", false)

	# 7. _collapse_elapsed
	u.set("_collapse_elapsed", 0.35)
	var s7: int = sig.call()
	assert_cb.call(s7 != base, "G32-CPU _compute_pose_sig missed _collapse_elapsed")
	ok = ok and (s7 != base)
	u.set("_collapse_elapsed", 0.0)

	# 8. _part_deform_scales
	u.set_part_deform_scale("grizzly-turret", 0.20)
	var s8: int = sig.call()
	assert_cb.call(s8 != base, "G32-CPU _compute_pose_sig missed _part_deform_scales")
	ok = ok and (s8 != base)
	u.clear_part_deform_scale()

	# 9. _part_follow_through_yaws
	(u.get("_part_follow_through_yaws") as Dictionary)["grizzly-gun-0"] = 0.25
	var s9: int = sig.call()
	assert_cb.call(s9 != base, "G32-CPU _compute_pose_sig missed _part_follow_through_yaws")
	ok = ok and (s9 != base)
	(u.get("_part_follow_through_yaws") as Dictionary).clear()

	# 10. _part_actuator_states
	(u.get("_part_actuator_states") as Dictionary)["grizzly-turret"] = 0.65
	var s10: int = sig.call()
	assert_cb.call(s10 != base, "G32-CPU _compute_pose_sig missed _part_actuator_states")
	ok = ok and (s10 != base)
	(u.get("_part_actuator_states") as Dictionary).clear()

	u.free()
	_g32_cpu_pose_sig_ok = ok
	return ok


func _test_cpu_template_2d_v166(assert_cb: Callable, root_node: Node) -> bool:
	var packed: Resource = ResourceLoader.load(TEMPLATE_SCENE, "", ResourceLoader.CACHE_MODE_IGNORE)
	assert_cb.call(packed is PackedScene, "G32-CPU template failed to load Game2DStarterScene.tscn")
	if not (packed is PackedScene):
		return false

	var base_o: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var sc: Node = (packed as PackedScene).instantiate()
	sc.set("quicksave_path", TEMP_ROOT.path_join("g32_qs.vst2d.json"))
	root_node.add_child(sc)
	var need_manual_exit: bool = false
	if not sc.is_inside_tree():
		need_manual_exit = true
		sc.call("_ready")

	var ok: bool = bool(sc.call("load_map", "skirmish_valley"))
	assert_cb.call(ok, "G32-CPU template failed to load skirmish_valley")
	var terr: Node2D = sc.get("_terrain") as Node2D
	var units: Array = sc.get("_units") as Array
	assert_cb.call(units.size() == 5, "G32-CPU template _units.size()=%d != 5" % units.size())
	ok = ok and units.size() == 5

	# tank_0 turret aligned at spawn & chassis rocks on fire_artillery_at()
	var t0: Dictionary = units[0] as Dictionary
	var t0_node: Node2D = t0["node"] as Node2D
	var tc0: RefCounted = t0_node.call("get_turret_controller") as RefCounted
	var ch0: RefCounted = t0_node.call("get_chassis_body") as RefCounted
	var align_ok: bool = absf(float(tc0.get("rel_yaw_rad"))) < 1e-4
	assert_cb.call(align_ok, "G32-CPU tank_0 turret not aligned at spawn: rel=%.4f" % float(tc0.get("rel_yaw_rad")))
	ok = ok and align_ok

	var t0_xy: Vector2 = t0["world_xy"] as Vector2
	var art_res: Dictionary = sc.call("fire_artillery_at", t0_xy + Vector2(60.0, 0.0)) as Dictionary
	sc.call("step_simulation", 0.04)
	var rock_ok: bool = bool(art_res.get("ok", false)) and (not bool(ch0.get("is_sleeping")) or absf(float(ch0.get("pitch_rad"))) > 1e-3)
	assert_cb.call(rock_ok, "G32-CPU tank_0 chassis did not rock on fire_artillery_at(): sleep=%s pitch=%.4f" % [
		str(ch0.get("is_sleeping")), float(ch0.get("pitch_rad")),
	])
	ok = ok and rock_ok

	# trooper_0 distance gait + brush parting register/cleanup
	var tr0_idx: int = -1
	for i in range(units.size()):
		if str((units[i] as Dictionary)["kind"]) == "trooper":
			tr0_idx = i
			break
	assert_cb.call(tr0_idx >= 0, "G32-CPU template missing trooper unit")
	if tr0_idx >= 0:
		var tr0: Dictionary = units[tr0_idx] as Dictionary
		var tr0_node: Node2D = tr0["node"] as Node2D
		var tr0_ext: bool = bool(tr0_node.call("is_external_clip_driver"))
		sc.call("set_foliage_wind_enabled", true)
		sc.call("select_unit_by_id", str(tr0["id"]), false)
		sc.call("issue_move_order", (tr0["world_xy"] as Vector2) + Vector2(32.0, 0.0))
		sc.call("step_simulation", 0.05)
		var r_cnt_move: int = int((terr.call("get_air_field_stats") as Dictionary)["rotor_count"])
		assert_cb.call(tr0_ext and r_cnt_move >= 1, "G32-CPU trooper_0 gait/brush failed: ext=%s rotors=%d" % [str(tr0_ext), r_cnt_move])
		ok = ok and tr0_ext and r_cnt_move >= 1

	# [H] rotor blur spin-up
	var hr: Dictionary = sc.call("spawn_rotor_demo_craft") as Dictionary
	for _i in range(25):
		sc.call("step_simulation", 0.04)
	var r_demo: Variant = sc.get("_rotor_demo")
	var r_blur_a: float = 0.0
	if r_demo is Dictionary:
		var rn: Node2D = (r_demo as Dictionary).get("node", null) as Node2D
		if rn != null and is_instance_valid(rn):
			r_blur_a = float((rn.call("get_rotor_blur_state") as RefCounted).get("blur_alpha"))
	assert_cb.call(bool(hr.get("ok", false)) and r_blur_a > 0.5, "G32-CPU [H] rotor blur failed: blur_alpha=%.3f" % r_blur_a)
	ok = ok and bool(hr.get("ok", false)) and r_blur_a > 0.5
	sc.call("despawn_rotor_demo_craft")

	# [B] beacon/jet ON/OFF + same-map quickload cleanup
	sc.call("set_beacon_jet_demo_enabled", true)
	var sum_on: Dictionary = sc.call("get_state_summary") as Dictionary
	var on_ok: bool = bool(sum_on["beacon_jet_enabled"]) and bool(sum_on["fixed_wing_active"]) and int(sum_on["unit_count"]) == 5
	for _i in range(8):
		sc.call("step_simulation", 0.05)
	sc.call("set_beacon_jet_demo_enabled", false)
	var sum_off: Dictionary = sc.call("get_state_summary") as Dictionary
	var off_ok: bool = (not bool(sum_off["beacon_jet_enabled"])) and (not bool(sum_off["fixed_wing_active"]))
	assert_cb.call(on_ok and off_ok, "G32-CPU [B] beacon/jet ON/OFF failed: on=%s off=%s" % [str(on_ok), str(off_ok)])
	ok = ok and on_ok and off_ok

	# Same-map quicksave/quickload with [B] active clears demo craft & brush cleanly
	sc.call("set_beacon_jet_demo_enabled", true)
	assert_cb.call(bool((sc.call("quicksave") as Dictionary).get("ok", false)), "G32-CPU quicksave failed")
	var ql_res: Dictionary = sc.call("quickload") as Dictionary
	var st_ql: Dictionary = terr.call("get_air_field_stats") as Dictionary
	var sum_ql: Dictionary = sc.call("get_state_summary") as Dictionary
	var ql_ok: bool = (
		bool(ql_res.get("ok", false))
		and not bool(sum_ql["fixed_wing_active"])
		and int(sum_ql["unit_count"]) == 5
		and int(st_ql["rotor_count"]) == 0
	)
	assert_cb.call(ql_ok, "G32-CPU same-map quickload cleanup failed: sum=%s air=%s" % [str(sum_ql), str(st_ql)])
	ok = ok and ql_ok

	if need_manual_exit and sc.has_method("_exit_tree"):
		sc.call("_exit_tree")
	_free_sync(sc)
	var o_end: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	assert_cb.call(o_end <= base_o, "G32-CPU template orphan leak: %d -> %d" % [base_o, o_end])
	ok = ok and (o_end <= base_o)
	_g32_cpu_tpl_ok = ok
	return ok


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G32-VK-V166 (1280x720)
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_orphans_before = 0


func _setup_vk_rig() -> void:
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)
	_gyro_manifest = _write_gyro_fixture(TEMP_ROOT)
	_piston_manifest = _write_piston_fixture(TEMP_ROOT)

	_vk_vp = SubViewport.new()
	_vk_vp.size = Vector2i(VP_W, VP_H)
	_vk_vp.disable_3d = true
	_vk_vp.transparent_bg = false
	_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vk_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_root_node.add_child(_vk_vp)

	_vk_cam = Camera2D.new()
	_vk_cam.position = Vector2.ZERO
	_vk_cam.enabled = true
	_vk_vp.add_child(_vk_cam)

	_vk_terr = _VoxelTerrainCanvas2D.new()
	_vk_terr.name = "G32Terrain"
	_vk_terr.z_index = -2
	_vk_terr.visible = false
	_vk_vp.add_child(_vk_terr)
	_vk_terr.load_vsmap_dict(_build_flat_meadow_map())
	_vk_terr.set("animate_water", false)
	_vk_terr.set("animate_air_field", false)
	_vk_terr.set("water_enhanced", false)
	_vk_terr.set_fow_enabled(false)
	_vk_terr.clear_point_lights()
	_vk_terr.clear_air_field()

	_vk_gyro_unit = _SpriteStack2D.new()
	_vk_gyro_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_gyro_unit.use_shared_outline_batch = false
	_vk_gyro_unit.outline_mode = 0
	_vk_gyro_unit.shadow_mode = 2
	_vk_gyro_unit.auto_animate = false
	_vk_gyro_unit.pixel_scale = 3.0
	_vk_gyro_unit.yaw_deg = 0.0
	_vk_gyro_unit.pitch_deg = 40.0
	_vk_gyro_unit.visible = false
	_vk_vp.add_child(_vk_gyro_unit)
	_vk_gyro_unit.load_manifest(_gyro_manifest)

	_vk_orbit_unit = _SpriteStack2D.new()
	_vk_orbit_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_orbit_unit.use_shared_outline_batch = false
	_vk_orbit_unit.outline_mode = 0
	_vk_orbit_unit.shadow_mode = 2
	_vk_orbit_unit.auto_animate = false
	_vk_orbit_unit.pixel_scale = 2.0
	_vk_orbit_unit.yaw_deg = 0.0
	_vk_orbit_unit.pitch_deg = 40.0
	_vk_orbit_unit.visible = false
	_vk_vp.add_child(_vk_orbit_unit)
	_vk_orbit_unit.load_manifest(TANK_MANIFEST)

	_vk_piston_unit = _SpriteStack2D.new()
	_vk_piston_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_piston_unit.use_shared_outline_batch = false
	_vk_piston_unit.outline_mode = 0
	_vk_piston_unit.shadow_mode = 2
	_vk_piston_unit.auto_animate = true
	_vk_piston_unit.pixel_scale = 3.0
	_vk_piston_unit.yaw_deg = 0.0
	_vk_piston_unit.pitch_deg = 40.0
	_vk_piston_unit.visible = false
	_vk_vp.add_child(_vk_piston_unit)
	_vk_piston_unit.load_manifest(_piston_manifest)

	_vk_alt_unit = _SpriteStack2D.new()
	_vk_alt_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_alt_unit.use_shared_outline_batch = false
	_vk_alt_unit.outline_mode = 2
	_vk_alt_unit.shadow_mode = 0
	_vk_alt_unit.auto_animate = false
	_vk_alt_unit.pixel_scale = 2.0
	_vk_alt_unit.yaw_deg = 0.0
	_vk_alt_unit.pitch_deg = 40.0
	_vk_alt_unit.sun_az_deg = 225.0
	_vk_alt_unit.sun_elev_deg = 32.0
	_vk_alt_unit.visible = false
	_vk_vp.add_child(_vk_alt_unit)
	_vk_alt_unit.load_manifest(TANK_MANIFEST)

	_vk_batch = _SpriteStackBatch2D.new()
	_vk_batch.y_band_height = 0
	_vk_batch.outline_mode = 2
	_vk_batch.visible = false
	_vk_vp.add_child(_vk_batch)

	_vk_batch_unit = _SpriteStack2D.new()
	_vk_batch_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_batch_unit.use_shared_outline_batch = true
	_vk_batch_unit.shadow_mode = 0
	_vk_batch_unit.auto_animate = false
	_vk_batch_unit.pixel_scale = 2.0
	_vk_batch_unit.yaw_deg = 0.0
	_vk_batch_unit.pitch_deg = 40.0
	_vk_batch_unit.sun_az_deg = 225.0
	_vk_batch_unit.sun_elev_deg = 32.0
	_vk_batch.add_child(_vk_batch_unit)
	_vk_batch_unit.load_manifest(TANK_MANIFEST)

	_vk_act_unit = _SpriteStack2D.new()
	_vk_act_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_act_unit.use_shared_outline_batch = false
	_vk_act_unit.outline_mode = 0
	_vk_act_unit.shadow_mode = 2
	_vk_act_unit.auto_animate = false
	_vk_act_unit.pixel_scale = 3.0
	_vk_act_unit.yaw_deg = 0.0
	_vk_act_unit.pitch_deg = 40.0
	_vk_act_unit.visible = false
	_vk_vp.add_child(_vk_act_unit)
	_vk_act_unit.load_manifest(_gyro_manifest)

	_vk_fx_unit = _SpriteStack2D.new()
	_vk_fx_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_fx_unit.use_shared_outline_batch = false
	_vk_fx_unit.outline_mode = 0
	_vk_fx_unit.shadow_mode = 2
	_vk_fx_unit.auto_animate = false
	_vk_fx_unit.pixel_scale = 2.0
	_vk_fx_unit.yaw_deg = 0.0
	_vk_fx_unit.pitch_deg = 40.0
	_vk_fx_unit.visible = false
	_vk_vp.add_child(_vk_fx_unit)
	_vk_fx_unit.load_manifest(TANK_MANIFEST)


func _grab_vp() -> Image:
	return _vk_vp.get_texture().get_image()


static func _turret_top_centroid_x(img: Image) -> float:
	# Yellow turret pixels (high R, high G, low B) in the upper half of the center stack
	var sum_x: float = 0.0
	var cnt: int = 0
	var cx: int = int(VP_W * 0.5)
	var cy: int = int(VP_H * 0.5)
	for y in range(cy - 120, cy - 35):
		for x in range(cx - 100, cx + 100):
			var c: Color = img.get_pixel(x, y)
			if c.r > 0.65 and c.g > 0.55 and c.b < 0.35:
				sum_x += float(x - cx)
				cnt += 1
	return (sum_x / float(cnt)) if cnt > 0 else 0.0


static func _inspect_gyro_ring(img_stab: Image, img_unstab: Image) -> Dictionary:
	# Screen Y grows downward (turret sits above hull => smaller Y).
	var cx: int = int(VP_W * 0.5)
	var cy: int = int(VP_H * 0.5)
	var top_hull_y: int = -1
	var bot_tur_y: int = -1
	for y in range(cy - 120, cy + 40):
		var has_hull: bool = false
		var has_tur: bool = false
		for x in range(cx - 100, cx + 100):
			var c: Color = img_stab.get_pixel(x, y)
			if c.g > 0.38 and c.r < 0.45 and c.b < 0.45:
				has_hull = true
			if c.r > 0.65 and c.g > 0.55 and c.b < 0.35:
				has_tur = true
		if has_hull and top_hull_y == -1:
			top_hull_y = y
		if has_tur:
			bot_tur_y = y
	if top_hull_y == -1 or bot_tur_y == -1:
		return {"gap_rows": -1, "seam_dx": 999.0}

	var gaps: int = 0
	if bot_tur_y < top_hull_y - 1:
		gaps = (top_hull_y - 1) - bot_tur_y
	elif bot_tur_y >= top_hull_y:
		for y in range(top_hull_y, bot_tur_y + 1):
			var any_body: bool = false
			for x in range(cx - 100, cx + 100):
				var c: Color = img_stab.get_pixel(x, y)
				if (c.g > 0.38 and c.r < 0.45 and c.b < 0.45) or (c.r > 0.65 and c.g > 0.55 and c.b < 0.35):
					any_body = true
					break
			if not any_body:
				gaps += 1

	# Compare the turret-ring base band [bot_tur_y - 4, bot_tur_y] between stabilized (0.20)
	# and unstabilized (1.0): exact part_deform_base_offset_xy keeps the ring locked together.
	var mean_tur_base_x := func(im: Image) -> float:
		var sx: float = 0.0
		var cnt: int = 0
		for y in range(bot_tur_y - 4, bot_tur_y + 1):
			for x in range(cx - 100, cx + 100):
				var c: Color = im.get_pixel(x, y)
				if c.r > 0.65 and c.g > 0.55 and c.b < 0.35:
					sx += float(x - cx)
					cnt += 1
		return (sx / float(cnt)) if cnt > 0 else 999.0

	var bx_stab: float = float(mean_tur_base_x.call(img_stab))
	var bx_unstab: float = float(mean_tur_base_x.call(img_unstab))
	var seam_dx: float = 999.0
	if bx_stab < 500.0 and bx_unstab < 500.0:
		seam_dx = absf(bx_stab - bx_unstab)
	return {"gap_rows": gaps, "seam_dx": seam_dx}


static func _yellow_cap_stats(img: Image, roi: Rect2i) -> Dictionary:
	var x0: int = clampi(roi.position.x, 0, img.get_width() - 1)
	var y0: int = clampi(roi.position.y, 0, img.get_height() - 1)
	var x1: int = clampi(roi.end.x, 0, img.get_width())
	var y1: int = clampi(roi.end.y, 0, img.get_height())
	var sum_y: float = 0.0
	var cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var c: Color = img.get_pixel(x, y)
			if c.r > 0.75 and c.g > 0.70 and c.b < 0.45:
				sum_y += float(y)
				cnt += 1
	return {"count": cnt, "mean_y": (sum_y / float(cnt)) if cnt > 0 else -1.0}


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	# Phase 1: 80% Gyro-Stabilized Turret vs Hull Shear + Zero-Gap Ring Continuity
	if _vk_tick == 1:
		_setup_vk_rig()
		_vk_gyro_unit.visible = true
		_vk_gyro_unit.position = Vector2.ZERO
		_vk_gyro_unit.set_pose_layer("chassis", Vector2(10.0, 0.0), 1.0, 0.0, 0.0, 1.0, false, false)
		_vk_gyro_unit.set_part_deform_scale("turret", 1.0)
		return false

	if _vk_tick == 4:
		_img_gyro_10 = _grab_vp()
		_vk_gyro_unit.set_part_deform_scale("turret", 0.20)
		return false

	if _vk_tick == 7:
		_img_gyro_02 = _grab_vp()
		_g32_vk_gyro_unstab_shift = _turret_top_centroid_x(_img_gyro_10)
		_g32_vk_gyro_stab_shift = _turret_top_centroid_x(_img_gyro_02)
		var ring_info: Dictionary = _inspect_gyro_ring(_img_gyro_02, _img_gyro_10)
		_g32_vk_gyro_gap_rows = int(ring_info["gap_rows"])
		_g32_vk_gyro_seam_dx = float(ring_info["seam_dx"])
		assert_cb.call(_g32_vk_gyro_unstab_shift > 8.0 and _g32_vk_gyro_stab_shift > 12.0 and _g32_vk_gyro_stab_shift < _g32_vk_gyro_unstab_shift * 0.72, "G32-VK gyro turret stabilization insufficient: unstab=%.2f stab=%.2f" % [
			_g32_vk_gyro_unstab_shift, _g32_vk_gyro_stab_shift,
		])
		assert_cb.call(_g32_vk_gyro_gap_rows == 0 and _g32_vk_gyro_seam_dx <= 3.0, "G32-VK gyro turret ring discontinuity: gaps=%d seam_dx=%.2f" % [
			_g32_vk_gyro_gap_rows, _g32_vk_gyro_seam_dx,
		])

		# Phase 2: 360-deg Orbit Invariance on Sleeping Tilted Tank (+ same-yaw view-space negative control)
		_vk_gyro_unit.visible = false
		_vk_orbit_unit.visible = true
		_vk_orbit_unit.position = Vector2.ZERO
		_vk_orbit_unit.set_pose_layer("chassis", Vector2(8.0, 0.0), 1.0, 0.0, 0.0, 1.0, false, false)
		_vk_orbit_unit.yaw_deg = 0.0
		return false

	if _vk_tick == 10:
		_img_orbit_0 = _grab_vp()
		_vk_orbit_unit.yaw_deg = 90.0
		assert_cb.call(_vk_orbit_unit.deform_shear_xy.distance_to(Vector2(0.0, 8.0)) < 1e-4, "G32-VK orbit yaw=90 shear mismatch: %s" % str(_vk_orbit_unit.deform_shear_xy))
		return false
	if _vk_tick == 13:
		_img_orbit_90 = _grab_vp()
		# Negative control at same yaw=90: unrotated view-space shear (8,0) must differ sharply from world-locked (0,8)
		_vk_orbit_unit.set_pose_layer("chassis", Vector2(8.0, 0.0), 1.0, 0.0, 0.0, 1.0, true, false)
		return false
	if _vk_tick == 16:
		_img_orbit_view90 = _grab_vp()
		_vk_orbit_unit.set_pose_layer("chassis", Vector2(8.0, 0.0), 1.0, 0.0, 0.0, 1.0, false, false)
		_vk_orbit_unit.yaw_deg = 180.0
		assert_cb.call(_vk_orbit_unit.deform_shear_xy.distance_to(Vector2(-8.0, 0.0)) < 1e-4, "G32-VK orbit yaw=180 shear mismatch: %s" % str(_vk_orbit_unit.deform_shear_xy))
		return false
	if _vk_tick == 19:
		_vk_orbit_unit.yaw_deg = 270.0
		assert_cb.call(_vk_orbit_unit.deform_shear_xy.distance_to(Vector2(0.0, -8.0)) < 1e-4, "G32-VK orbit yaw=270 shear mismatch: %s" % str(_vk_orbit_unit.deform_shear_xy))
		_vk_orbit_unit.yaw_deg = 360.0
		assert_cb.call(_vk_orbit_unit.deform_shear_xy.distance_to(Vector2(8.0, 0.0)) < 1e-4, "G32-VK orbit yaw=360 shear mismatch: %s" % str(_vk_orbit_unit.deform_shear_xy))
		return false
	if _vk_tick == 22:
		_img_orbit_360 = _grab_vp()
		var center_r := _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 120, 120)
		_g32_vk_orbit_diff_wv90_px = _count_diff_pixels(_img_orbit_90, _img_orbit_view90, center_r, 0.02)
		_g32_vk_orbit_diff_360_px = _count_diff_pixels(_img_orbit_0, _img_orbit_360, center_r, 0.01)
		assert_cb.call(_g32_vk_orbit_diff_wv90_px > 100, "G32-VK orbit yaw=90 world vs view negative control diff=%d <= 100" % _g32_vk_orbit_diff_wv90_px)
		assert_cb.call(_g32_vk_orbit_diff_360_px == 0, "G32-VK orbit 0 vs 360 diff=%d != 0" % _g32_vk_orbit_diff_360_px)

		# Phase 3: "piston" full Z-stroke without top clipping OR neighbor wobble
		_vk_orbit_unit.visible = false
		_vk_piston_unit.visible = true
		_vk_piston_unit.position = Vector2.ZERO
		_vk_piston_unit.auto_animate = true
		_vk_piston_unit.deform_shear_xy = Vector2(6.0, 0.0)
		_vk_piston_unit.set("_anim_time", 0.0) # sin(0) = 0
		_vk_piston_unit.call("_mark_dirty")
		return false

	if _vk_tick == 25:
		_img_piston_lo = _grab_vp()
		_vk_piston_unit.set("_anim_time", 1.0) # sin(90 deg) = 1.0 -> full +4 px stroke!
		_vk_piston_unit.call("_mark_dirty")
		return false

	if _vk_tick == 28:
		_img_piston_hi = _grab_vp()
		var cx_p: int = int(VP_W * 0.5)
		var cy_p: int = int(VP_H * 0.5)
		# Left ROI: piston & yellow cap; Right ROI: blue static tilted neighbor
		var piston_roi := Rect2i(cx_p - 120, cy_p - 120, 120, 160)
		var neighbor_roi := Rect2i(cx_p + 10, cy_p - 120, 140, 160)
		var cap_lo: Dictionary = _yellow_cap_stats(_img_piston_lo, piston_roi)
		var cap_hi: Dictionary = _yellow_cap_stats(_img_piston_hi, piston_roi)
		_g32_vk_piston_cap_hi_cnt = int(cap_hi["count"])
		_g32_vk_piston_cap_dy = float(cap_hi["mean_y"]) - float(cap_lo["mean_y"])
		_g32_vk_piston_diff_px = _count_diff_pixels(_img_piston_lo, _img_piston_hi, piston_roi, 0.02)
		_g32_vk_piston_neighbor_diff_px = _count_diff_pixels(_img_piston_lo, _img_piston_hi, neighbor_roi, 0.005)
		assert_cb.call(_g32_vk_piston_diff_px > 20, "G32-VK piston top stroke diff=%d <= 20" % _g32_vk_piston_diff_px)
		assert_cb.call(_g32_vk_piston_cap_hi_cnt >= 20 and _g32_vk_piston_cap_dy < -4.0, "G32-VK piston cap clipped or failed to rise: hi_cnt=%d dy=%.2f" % [
			_g32_vk_piston_cap_hi_cnt, _g32_vk_piston_cap_dy,
		])
		assert_cb.call(_g32_vk_piston_neighbor_diff_px == 0, "G32-VK static neighbor wobbled %d px during piston stroke" % _g32_vk_piston_neighbor_diff_px)

		# Phase 4: Standalone altitude_vox shadow separation (standalone & batched + terrain negative control)
		_vk_piston_unit.visible = false
		_vk_alt_unit.visible = true
		_vk_alt_unit.position = Vector2.ZERO
		_vk_alt_unit.altitude_vox = 0.0
		return false

	if _vk_tick == 31:
		_img_alt_0 = _grab_vp()
		_vk_alt_unit.altitude_vox = 14.0
		return false

	if _vk_tick == 34:
		_img_alt_hi = _grab_vp()
		_g32_vk_alt_sh_diff_px = _count_diff_pixels(_img_alt_0, _img_alt_hi, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 160, 140), 0.02)
		assert_cb.call(_g32_vk_alt_sh_diff_px > 30, "G32-VK standalone altitude_vox shadow sep diff=%d <= 30" % _g32_vk_alt_sh_diff_px)

		# Batched altitude_vox
		_vk_alt_unit.visible = false
		_vk_batch.visible = true
		_vk_batch_unit.visible = true
		_vk_batch_unit.position = Vector2.ZERO
		_vk_batch_unit.altitude_vox = 0.0
		return false

	if _vk_tick == 37:
		_img_balt_0 = _grab_vp()
		_vk_batch_unit.altitude_vox = 14.0
		return false

	if _vk_tick == 40:
		_img_balt_hi = _grab_vp()
		_g32_vk_batch_alt_diff_px = _count_diff_pixels(_img_balt_0, _img_balt_hi, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 160, 140), 0.02)
		assert_cb.call(_g32_vk_batch_alt_diff_px > 30, "G32-VK batched altitude_vox diff=%d <= 30" % _g32_vk_batch_alt_diff_px)

		# Terrain negative control: zero double-lift when terrain_binding_enabled == true
		_vk_batch.visible = false
		_vk_alt_unit.visible = true
		_vk_alt_unit.set_terrain_binding(_vk_terr.get_terrain_shader_binding())
		_vk_alt_unit.set_unit_world_pos(Vector3(0.0, 0.0, 8.0))
		_vk_alt_unit.position = _vk_terr.world_to_canvas_pos(Vector3(0.0, 0.0, 8.0))
		_vk_alt_unit.altitude_vox = 0.0
		return false

	if _vk_tick == 43:
		_img_talt_0 = _grab_vp()
		_vk_alt_unit.altitude_vox = 14.0
		assert_cb.call(_vk_alt_unit.get_standalone_altitude_lift_px() == 0.0, "G32-VK terrain-bound lift_px must be 0.0")
		return false

	if _vk_tick == 46:
		_img_talt_hi = _grab_vp()
		_g32_vk_terr_alt_diff_px = _count_diff_pixels(_img_talt_0, _img_talt_hi, Rect2i(0, 0, VP_W, VP_H), 0.005)
		assert_cb.call(_g32_vk_terr_alt_diff_px == 0, "G32-VK terrain-bound altitude_vox double-lifted %d px" % _g32_vk_terr_alt_diff_px)

		# Phase 5a: Actuator2D & Building Collapse
		_vk_alt_unit.visible = false
		_vk_act_unit.visible = true
		_vk_act_unit.position = Vector2.ZERO
		_vk_act_unit.set_part_actuator("turret", 0.0, Vector3(10.0, 0.0, 8.0), 45.0, 6.0, 0.9)
		_vk_act_unit.step_actuators(0.0)
		return false

	if _vk_tick == 49:
		_img_act_0 = _grab_vp()
		_vk_act_unit.set_part_actuator("turret", 1.0, Vector3(10.0, 0.0, 8.0), 45.0, 6.0, 0.9)
		for _i in range(40):
			_vk_act_unit.step_actuators(0.04)
		return false

	if _vk_tick == 52:
		_img_act_1 = _grab_vp()
		_g32_vk_act_diff_px = _count_diff_pixels(_img_act_0, _img_act_1, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 140, 140), 0.02)
		assert_cb.call(_g32_vk_act_diff_px > 20, "G32-VK Actuator2D diff=%d <= 20" % _g32_vk_act_diff_px)

		_vk_act_unit.set_part_actuator("turret", 0.0, Vector3.ZERO, 0.0, 10.0, 0.9)
		for _i in range(40):
			_vk_act_unit.step_actuators(0.04)
		_vk_act_unit.clear_fx()
		_vk_act_unit.reset_building_collapse()
		return false

	if _vk_tick == 55:
		_img_col_0 = _grab_vp()
		_vk_act_unit.trigger_building_collapse(0.5, 5.0)
		_vk_act_unit.step_building_collapse(0.35)
		return false

	if _vk_tick == 58:
		_img_col_1 = _grab_vp()
		_g32_vk_collapse_diff_px = _count_diff_pixels(_img_col_0, _img_col_1, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 150, 150), 0.02)
		assert_cb.call(_g32_vk_collapse_diff_px > 50, "G32-VK trigger_building_collapse diff=%d <= 50" % _g32_vk_collapse_diff_px)
		_vk_act_unit.reset_building_collapse()
		_vk_act_unit.clear_fx()

		# Phase 5b: Pixel FX (_fx_rid): Nothke rotor_blur, directional signal_arc, contrail dots, clear_fx()
		_vk_act_unit.visible = false
		_vk_fx_unit.visible = true
		_vk_fx_unit.position = Vector2.ZERO
		_vk_fx_unit.clear_fx()
		return false

	if _vk_tick == 61:
		_img_fx_base = _grab_vp()
		_vk_fx_unit.set_rotor_blur_visual(1.0, 0.4, 24.0, Vector2(0.0, -14.0), 2)
		return false

	if _vk_tick == 64:
		_img_fx_blur = _grab_vp()
		_g32_vk_blur_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_blur, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 120, 120), 0.02)
		assert_cb.call(_g32_vk_blur_diff_px > 40, "G32-VK rotor_blur diff=%d <= 40" % _g32_vk_blur_diff_px)
		_vk_fx_unit.clear_fx()
		_vk_fx_unit.emit_signal_pulse(Vector2(0.0, -18.0), 0.0, 28.0, Color(0.28, 0.90, 1.0, 1.0), 1.2, 0.6)
		_vk_fx_unit.call("_step_fx_specks", 0.22)
		return false

	if _vk_tick == 67:
		_img_fx_arc = _grab_vp()
		_g32_vk_arc_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_arc, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 140, 140), 0.02)
		assert_cb.call(_g32_vk_arc_diff_px > 30, "G32-VK signal_arc diff=%d <= 30" % _g32_vk_arc_diff_px)
		_vk_fx_unit.clear_fx()
		for i in range(6):
			_vk_fx_unit.emit_contrail_dot(Vector2(-24.0 + float(i * 6), -20.0), Color(0.95, 0.98, 1.0, 1.0), 3.0, 1.0)
		return false

	if _vk_tick == 70:
		_img_fx_contrail = _grab_vp()
		_g32_vk_contrail_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_contrail, _make_rect_around(Vector2i(int(VP_W * 0.5), int(VP_H * 0.5)), 140, 140), 0.02)
		assert_cb.call(_g32_vk_contrail_diff_px > 10, "G32-VK contrail diff=%d <= 10" % _g32_vk_contrail_diff_px)
		_vk_fx_unit.clear_fx()
		return false

	if _vk_tick == 73:
		_img_fx_clr = _grab_vp()
		_g32_vk_fx_clr_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_clr, Rect2i(0, 0, VP_W, VP_H), 0.005)
		assert_cb.call(_g32_vk_fx_clr_diff_px == 0, "G32-VK clear_fx left %d px diff" % _g32_vk_fx_clr_diff_px)

		# Phase 5c: flutter=0 brush-parting on interactive grass + flexible foliage MultiMesh
		_vk_fx_unit.visible = false
		_vk_terr.visible = true
		_vk_terr.camera_center_vs = Vector2.ZERO
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 40.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.grass_enhanced = true
		_vk_terr.grass_density = 0.92
		_vk_terr.grass_blade_height_px = 4.5
		_vk_terr.grass_bend_gain = 1.8
		_vk_terr.wind_vec_xy = Vector2.ZERO
		_vk_terr.wind_gust_strength = 0.0
		_vk_terr.clear_air_field()
		return false

	if _vk_tick == 76:
		_img_brush_calm = _grab_vp()
		_vk_terr.register_brush_parting_source("g32_bp", Vector2.ZERO, 28.0, 8.0)
		_vk_terr.step_air_field(0.0)
		return false

	if _vk_tick == 79:
		_img_brush_on_t0 = _grab_vp()
		_g32_vk_brush_dc = int(_vk_terr.get_telemetry()["draw_calls"])
		_g32_vk_brush_vram = int(_vk_terr.get_telemetry()["vram_bytes"])
		_g32_vk_brush_grass_diff_px = _count_diff_pixels(_img_brush_calm, _img_brush_on_t0, _make_rect_around(_world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0)), 64, 48), 0.02)
		assert_cb.call(_g32_vk_brush_grass_diff_px > 40, "G32-VK brush-parting grass diff=%d <= 40" % _g32_vk_brush_grass_diff_px)
		assert_cb.call(_g32_vk_brush_dc == 1 and _g32_vk_brush_vram == EXPECTED_VRAM_BASE, "G32-VK brush-parting dc=%d vram=%d" % [_g32_vk_brush_dc, _g32_vk_brush_vram])
		# Advance air_time_sec to prove flutter=0 is strictly time-invariant (0 px diff!)
		_vk_terr.step_air_field(0.73)
		return false

	if _vk_tick == 82:
		_img_brush_on_t1 = _grab_vp()
		_g32_vk_brush_flutter_diff_px = _count_diff_pixels(_img_brush_on_t0, _img_brush_on_t1, Rect2i(0, 0, VP_W, VP_H), 0.005)
		assert_cb.call(_g32_vk_brush_flutter_diff_px == 0, "G32-VK flutter=0 brush parting wobbled %d px over time" % _g32_vk_brush_flutter_diff_px)

		# Flexible pine_tree MultiMesh brush-parting
		_vk_terr.grass_enhanced = false
		_vk_terr.clear_air_field()
		_vk_batch_unit.visible = false
		_vk_batch.visible = true
		var reg_err: Error = _vk_batch.register_swarm_asset("pine_tree", PINE_MANIFEST, {
			"pixel_scale": 2.0,
			"yaw_deg": 0.0,
			"pitch_deg": 40.0,
			"sun_az_deg": 225.0,
			"sun_elev_deg": 32.0,
			"cast_shadow": true,
			"flexible_foliage": true,
			"max_bend_px": 14.0,
			"flex_gain": 1.8,
		})
		assert_cb.call(reg_err == OK, "G32-VK pine_tree swarm register failed: err=%d" % int(reg_err))
		_vk_terr.sync_batch_2d(_vk_batch, [], {"pine_tree": [{"world_xy": Vector2(12.0, 0.0), "world_z": 8.0, "flags": 6}]})
		return false

	if _vk_tick == 85:
		_img_bt_calm = _grab_vp()
		_vk_bt_calm_dc = int(_vk_batch.get_swarm_draw_call_count("pine_tree"))
		_vk_terr.register_brush_parting_source("g32_bpt", Vector2.ZERO, 32.0, 12.0)
		_vk_terr.step_air_field(0.1)
		_vk_terr.sync_batch_2d(_vk_batch, [], {"pine_tree": [{"world_xy": Vector2(12.0, 0.0), "world_z": 8.0, "flags": 6}]})
		return false

	if _vk_tick == 88:
		_img_bt_on = _grab_vp()
		_vk_bt_on_dc = int(_vk_batch.get_swarm_draw_call_count("pine_tree"))
		var tb: Vector2i = _world_to_vp_px(_vk_terr, Vector3(12.0, 0.0, 8.0))
		_g32_vk_brush_tree_diff_px = _count_diff_pixels(_img_bt_calm, _img_bt_on, Rect2i(tb.x - 48, tb.y - 120, 96, 120), 0.02)
		assert_cb.call(_g32_vk_brush_tree_diff_px > 20, "G32-VK brush-parting flexible tree diff=%d <= 20" % _g32_vk_brush_tree_diff_px)
		assert_cb.call(_vk_bt_on_dc == _vk_bt_calm_dc and _vk_bt_on_dc > 0, "G32-VK brush-parting tree added DC: %d -> %d" % [_vk_bt_calm_dc, _vk_bt_on_dc])
		_dispose_vk_nodes()
		return false

	if _vk_tick == 89:
		return false

	if _vk_tick >= 90:
		var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		_g32_vk_orphans_delta = maxi(0, orphans_after - _vk_orphans_before)
		assert_cb.call(orphans_after <= _vk_orphans_before, "G32-VK orphan leak after 2-frame drain: before=%d after=%d" % [_vk_orphans_before, orphans_after])
		_g32_vk_ok = (
			_g32_vk_gyro_gap_rows == 0
			and _g32_vk_gyro_seam_dx <= 3.0
			and _g32_vk_gyro_stab_shift > 12.0
			and _g32_vk_orbit_diff_wv90_px > 100
			and _g32_vk_orbit_diff_360_px == 0
			and _g32_vk_piston_diff_px > 20
			and _g32_vk_piston_cap_hi_cnt >= 20
			and _g32_vk_piston_cap_dy < -4.0
			and _g32_vk_piston_neighbor_diff_px == 0
			and _g32_vk_alt_sh_diff_px > 30
			and _g32_vk_batch_alt_diff_px > 30
			and _g32_vk_terr_alt_diff_px == 0
			and _g32_vk_act_diff_px > 20
			and _g32_vk_collapse_diff_px > 50
			and _g32_vk_brush_grass_diff_px > 40
			and _g32_vk_brush_flutter_diff_px == 0
			and _g32_vk_brush_dc == 1
			and _g32_vk_brush_vram == EXPECTED_VRAM_BASE
			and _g32_vk_brush_tree_diff_px > 20
			and _g32_vk_blur_diff_px > 40
			and _g32_vk_arc_diff_px > 30
			and _g32_vk_contrail_diff_px > 10
			and _g32_vk_fx_clr_diff_px == 0
			and _g32_vk_orphans_delta == 0
		)
		print("PASS G32-VK-V166: gyro=(unstab=%.2f->stab=%.2f,gaps=%d,seam=%.2f) orbit=(wv90=%d,360=%d) piston=(top=%d,cap=%d,dy=%.1f,neigh=%d) alt=(sa=%d,bat=%d,terr=%d) act=%d col=%d brush=(grass=%d,flut=%d,tree=%d,dc=%d,vram=%d) fx=(blur=%d,arc=%d,con=%d,clr=%d) | orphans=%d" % [
			_g32_vk_gyro_unstab_shift, _g32_vk_gyro_stab_shift, _g32_vk_gyro_gap_rows, _g32_vk_gyro_seam_dx,
			_g32_vk_orbit_diff_wv90_px, _g32_vk_orbit_diff_360_px,
			_g32_vk_piston_diff_px, _g32_vk_piston_cap_hi_cnt, _g32_vk_piston_cap_dy, _g32_vk_piston_neighbor_diff_px,
			_g32_vk_alt_sh_diff_px, _g32_vk_batch_alt_diff_px, _g32_vk_terr_alt_diff_px,
			_g32_vk_act_diff_px, _g32_vk_collapse_diff_px,
			_g32_vk_brush_grass_diff_px, _g32_vk_brush_flutter_diff_px, _g32_vk_brush_tree_diff_px,
			_g32_vk_brush_dc, _g32_vk_brush_vram,
			_g32_vk_blur_diff_px, _g32_vk_arc_diff_px, _g32_vk_contrail_diff_px, _g32_vk_fx_clr_diff_px,
			_g32_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func _dispose_vk_nodes() -> void:
	for u in [_vk_gyro_unit, _vk_orbit_unit, _vk_piston_unit, _vk_alt_unit, _vk_batch_unit, _vk_act_unit, _vk_fx_unit]:
		if u != null and is_instance_valid(u):
			u.clear_fx()
	if _vk_batch != null and is_instance_valid(_vk_batch):
		_vk_batch.clear_swarm_batch()
	_vk_gyro_unit = null
	_vk_orbit_unit = null
	_vk_piston_unit = null
	_vk_alt_unit = null
	_vk_batch_unit = null
	_vk_act_unit = null
	_vk_fx_unit = null
	_vk_batch = null
	_vk_terr = null
	_vk_cam = null
	_free_sync(_vk_vp)
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g32_cpu_ok": _g32_cpu_ok,
		"g32_cpu_so_ok": _g32_cpu_so_ok,
		"g32_cpu_chassis_ok": _g32_cpu_chassis_ok,
		"g32_cpu_semigroup_err": _g32_cpu_semigroup_err,
		"g32_cpu_sleep_sec": _g32_cpu_sleep_sec,
		"g32_cpu_turret_ok": _g32_cpu_turret_ok,
		"g32_cpu_gait_ok": _g32_cpu_gait_ok,
		"g32_cpu_prims_ok": _g32_cpu_prims_ok,
		"g32_cpu_pose_sig_ok": _g32_cpu_pose_sig_ok,
		"g32_cpu_vram_guard": _g32_cpu_vram_guard,
		"g32_cpu_tpl_ok": _g32_cpu_tpl_ok,
		"g32_cpu_orphans_delta": _g32_cpu_orphans_delta,
		"g32_vk_ok": _g32_vk_ok,
		"g32_vk_gyro_unstab_shift": _g32_vk_gyro_unstab_shift,
		"g32_vk_gyro_stab_shift": _g32_vk_gyro_stab_shift,
		"g32_vk_gyro_gap_rows": _g32_vk_gyro_gap_rows,
		"g32_vk_gyro_seam_dx": _g32_vk_gyro_seam_dx,
		"g32_vk_orbit_diff_wv90_px": _g32_vk_orbit_diff_wv90_px,
		"g32_vk_orbit_diff_360_px": _g32_vk_orbit_diff_360_px,
		"g32_vk_piston_diff_px": _g32_vk_piston_diff_px,
		"g32_vk_piston_cap_hi_cnt": _g32_vk_piston_cap_hi_cnt,
		"g32_vk_piston_cap_dy": _g32_vk_piston_cap_dy,
		"g32_vk_piston_neighbor_diff_px": _g32_vk_piston_neighbor_diff_px,
		"g32_vk_alt_sh_diff_px": _g32_vk_alt_sh_diff_px,
		"g32_vk_batch_alt_diff_px": _g32_vk_batch_alt_diff_px,
		"g32_vk_terr_alt_diff_px": _g32_vk_terr_alt_diff_px,
		"g32_vk_act_diff_px": _g32_vk_act_diff_px,
		"g32_vk_collapse_diff_px": _g32_vk_collapse_diff_px,
		"g32_vk_brush_grass_diff_px": _g32_vk_brush_grass_diff_px,
		"g32_vk_brush_flutter_diff_px": _g32_vk_brush_flutter_diff_px,
		"g32_vk_brush_dc": _g32_vk_brush_dc,
		"g32_vk_brush_vram": _g32_vk_brush_vram,
		"g32_vk_brush_tree_diff_px": _g32_vk_brush_tree_diff_px,
		"g32_vk_blur_diff_px": _g32_vk_blur_diff_px,
		"g32_vk_arc_diff_px": _g32_vk_arc_diff_px,
		"g32_vk_contrail_diff_px": _g32_vk_contrail_diff_px,
		"g32_vk_fx_clr_diff_px": _g32_vk_fx_clr_diff_px,
		"g32_vk_orphans_delta": _g32_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_img_gyro_10 = null
	_img_gyro_02 = null
	_img_orbit_0 = null
	_img_orbit_90 = null
	_img_orbit_view90 = null
	_img_orbit_360 = null
	_img_piston_lo = null
	_img_piston_hi = null
	_img_alt_0 = null
	_img_alt_hi = null
	_img_balt_0 = null
	_img_balt_hi = null
	_img_talt_0 = null
	_img_talt_hi = null
	_img_act_0 = null
	_img_act_1 = null
	_img_col_0 = null
	_img_col_1 = null
	_img_fx_base = null
	_img_fx_blur = null
	_img_fx_arc = null
	_img_fx_contrail = null
	_img_fx_clr = null
	_img_brush_calm = null
	_img_brush_on_t0 = null
	_img_brush_on_t1 = null
	_img_bt_calm = null
	_img_bt_on = null
	_rm_dir_recursive(TEMP_ROOT)
	_root_node = null
