@tool
extends RefCounted

## VoxelStack Studio v1.6.4 — Gate G30 (alias G30-V164, G30-WATER) Verification
## Headless:
##   - G30-CPU-BUOYANCY:
##       * BuoyancyBody2D numerical stability: 500 steps varied dt + NaN/Inf/huge-dt stress
##       * Exact 180° heading flip (exact sign flip of pitch/roll, identical heave_z)
##       * Calm water (amp==0.0) exact zero drift & wave parity with VoxelTerrainCanvas2D
##       * View-space deform_shear_xy non-double-squash regression check
##   - G30-CPU-WAKES:
##       * rank_water_wake_sources permutation invariance across 5 shuffles of 16 sources
##       * 2 reserved slots always protected even at zero speed & far distance
##       * Smooth 0.25 s fade progression (0.0 -> 0.5 -> 1.0 -> 0.5 -> 0.0)
##       * Tight 180° U-turn trail fidelity comparing wake_trail_budget=20 vs 128 & spacing clamp [0.20..1.0]
##   - G30-CPU-WATER-STATE:
##       * vst2d/1 "water" round-trip (all 9 keys), default omission, strict invalid payload rejection
##       * Lazy VRAM lifecycle: 249418 idle -> 257610 (<=262144) active -> 249418 cleared & same-map import
##   - G30-CPU-TEMPLATE-2D:
##       * template_2d amphibious crossing on archipelago_straits (set_enhanced_water, spawn_water_patrol_craft,
##         tank_1 water entry/buoyancy/reflection/reserved wake/0 tread marks, dry-land reset, orphans_delta==0)
## Live Vulkan (1280x720):
##   - G30-VK-WATER-6LAYER:
##       * 6-layer enhanced water vs legacy on archipelago_straits (dc==1, diff strictly on water, 0 px on dry land)
##       * All 5 biomes with water_enhanced=true + PointLight2D finite non-degenerate pixels
##   - G30-VK-MIRROR-Z:
##       * Sharp shoreline negative control for BOTH standalone SpriteStack2D & SpriteStackBatch2D:
##         diff_dry_px==0 on pier, diff_fow_px==0 in FoW shroud, diff_water_px>40 on water
##       * Upright-vs-inverted mirror_z orientation check (higher Z reflects BELOW lower Z) for both standalone & batched
##   - G30-VK-TURN-WAKE:
##       * Curved 180° turning wake on archipelago_straits (diff_wake_px>100, diff_dry_px==0, dc==1,
##         active_vram==257610<=262144, freed to 249418, Leaked RIDs==0, orphans_delta==0)

const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")

const ARCHIPELAGO_MAP := "res://rts_template/maps/archipelago_straits.vsmap.json"
const ALL_MAPS: PackedStringArray = [
	"res://rts_template/maps/skirmish_valley.vsmap.json",
	"res://rts_template/maps/desert_canyon.vsmap.json",
	"res://rts_template/maps/arctic_ridge.vsmap.json",
	"res://rts_template/maps/archipelago_straits.vsmap.json",
	"res://rts_template/maps/urban_ruins.vsmap.json",
]
const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const TEMP_ROOT := "/tmp/g30_v164"
const ORIENT_DIR := "/tmp/g30_v164/mirror_orient"

const VP_W: int = 1280
const VP_H: int = 720
const VRAM_BUDGET: int = 262144
const EXPECTED_VRAM_IDLE: int = 249418
const EXPECTED_VRAM_ACTIVE: int = 257610

# Vulkan gate state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_vp: SubViewport = null
var _vk_cam: Camera2D = null
var _vk_terr: Node2D = null
var _vk_batch: Node2D = null
var _vk_tank_batch: Node2D = null
var _vk_tank_solo: Node2D = null
var _vk_orient_batch: Node2D = null
var _vk_orient_solo: Node2D = null
var _orient_manifest: String = ""

# Captured Vulkan frames
var _img_w_legacy: Image = null
var _img_w_enh: Image = null
var _img_solo_off: Image = null
var _img_solo_on: Image = null
var _img_solo_fow_off: Image = null
var _img_solo_fow_on: Image = null
var _img_batch_off: Image = null
var _img_batch_on: Image = null
var _img_batch_fow_off: Image = null
var _img_batch_fow_on: Image = null
var _img_osolo_off: Image = null
var _img_osolo_on: Image = null
var _img_obatch_off: Image = null
var _img_obatch_on: Image = null
var _img_wake_off: Image = null
var _img_wake_on: Image = null
var _vk_biome_idx: int = 0
var _vk_biome_ok_count: int = 0

# Handover metrics (strictly g30_* keys)
var _g30_cpu_ok: bool = false
var _g30_cpu_buoy_ok: bool = false
var _g30_cpu_buoy_max_tilt: float = 0.0
var _g30_cpu_wave_max_diff: float = 0.0
var _g30_cpu_wake_ok: bool = false
var _g30_cpu_wake_pts_20: int = 0
var _g30_cpu_wake_pts_128: int = 0
var _g30_cpu_vram_idle: int = -1
var _g30_cpu_vram_active: int = -1
var _g30_cpu_vram_cleared: int = -1
var _g30_cpu_vram_reimport: int = -1
var _g30_cpu_tpl_ok: bool = false
var _g30_cpu_tpl_water_treads: int = -1
var _g30_cpu_orphans_delta: int = -1

var _g30_vk_ok: bool = false
var _g30_vk_water_diff_px: int = 0
var _g30_vk_water_dry_diff_px: int = -1
var _g30_vk_water_dc: int = -1
var _g30_vk_biomes_ok: int = 0
var _g30_vk_solo_water_px: int = 0
var _g30_vk_solo_dry_px: int = -1
var _g30_vk_solo_fow_px: int = -1
var _g30_vk_batch_water_px: int = 0
var _g30_vk_batch_dry_px: int = -1
var _g30_vk_batch_fow_px: int = -1
var _g30_vk_orient_solo_ok: bool = false
var _g30_vk_orient_batch_ok: bool = false
var _g30_vk_wake_diff_px: int = 0
var _g30_vk_wake_dry_px: int = -1
var _g30_vk_wake_dc: int = -1
var _g30_vk_wake_vram_active: int = -1
var _g30_vk_wake_vram_freed: int = -1
var _g30_vk_orphans_delta: int = -1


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


static func _build_sharp_shore_map(gw: int = 129, gh: int = 129, cs: float = 4.0) -> Dictionary:
	var n: int = gw * gh
	var hb := PackedByteArray()
	hb.resize(n * 4)
	for iy in range(gh):
		var wy: float = float(iy) * cs - float(gh - 1) * cs * 0.5
		# Sharp pier edge: dry high land for wy <= -8.0, deep flooded water for wy >= 0.0
		var h: float = 16.0 if wy <= -8.0 else -10.0
		for ix in range(gw):
			hb.encode_s32((iy * gw + ix) * 4, int(round(h * 1024.0)))
	var s_sz: int = 64
	var sb := PackedByteArray()
	sb.resize(s_sz * s_sz * 4)
	for i in range(s_sz * s_sz):
		sb[i * 4 + 0] = 60
		sb[i * 4 + 1] = 80
		sb[i * 4 + 2] = 115
		sb[i * 4 + 3] = 0
	var hz: PackedByteArray = hb.compress(FileAccess.COMPRESSION_DEFLATE)
	var sz: PackedByteArray = sb.compress(FileAccess.COMPRESSION_DEFLATE)
	return {
		"schema": "vsmap/1",
		"name": "g30_sharp_shore",
		"biome": "archipelago",
		"grid_w": gw,
		"grid_d": gh,
		"cell_size_q10": int(round(cs * 1024.0)),
		"water_level_q10": 0,
		"heights_q10_bytes": hb.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(hz),
		"splat_size": s_sz,
		"splat_rgba8_bytes": sb.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(sz),
	}


static func _write_mirror_orient_manifest() -> String:
	_rm_dir_recursive(ORIENT_DIR)
	DirAccess.make_dir_recursive_absolute(ORIENT_DIR)
	var sw: int = 16
	var sh: int = 16
	var spf: int = 10
	var cols: int = 5
	var rows: int = 2
	var atlas_w: int = cols * sw
	var atlas_h: int = rows * sh
	var red_img := Image.create(atlas_w, atlas_h, false, Image.FORMAT_RGBA8)
	red_img.fill(Color(0.95, 0.12, 0.12, 1.0))
	var red_path: String = ORIENT_DIR.path_join("hull_red.png")
	red_img.save_png(red_path)

	var blue_img := Image.create(atlas_w, atlas_h, false, Image.FORMAT_RGBA8)
	blue_img.fill(Color(0.10, 0.28, 0.98, 1.0))
	var blue_path: String = ORIENT_DIR.path_join("cap_blue.png")
	blue_img.save_png(blue_path)

	var rects: Array = []
	for _i in range(spf):
		rects.append([0, 0, sw, sh])

	var manifest: Dictionary = {
		"schema_version": "3.0",
		"export_format": "stack",
		"asset_id": "g30_mirror_orient",
		"canonical_size": [sw, sh, 20],
		"working_size": [sw, sh, 20],
		"slice_count": 20,
		"base_slice_count": 10,
		"z_scale": 1.0,
		"canonical_dz": 1.0,
		"scale_used": 1.0,
		"export_scale": 1.0,
		"normal_convention": "opengl",
		"pivot_origin": "center",
		"palette_lock": {"enabled": false, "palette_id": "", "colors": []},
		"sorting": {"base_anchor_xy": [8.0, 8.0], "footprint_xy": [sw, sh], "recommended_sort": "pos_y"},
		"parts": [
			{
				"id": "base_hull",
				"name": "base_hull",
				"motion_type": "static",
				"parent_id": null,
				"local_anchor_xy": [0.0, 0.0],
				"frame_count": 1,
				"slices_per_frame": spf,
				"slice_size": [sw, sh],
				"slice_count": spf,
				"z_start": 0,
				"z_end": 10,
				"z_offset": 0,
				"tight_box_xy": [0, 0, sw, sh],
				"grid_size": [sw, sh],
				"pivot_xy": [8.0, 8.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": {"layout": "grid", "cols": cols, "rows": rows, "width": atlas_w, "height": atlas_h, "cell_padding": 0, "stride_x": sw, "stride_y": sh, "tight_rects": rects},
				"files": {"color": "hull_red.png"},
			},
			{
				"id": "top_cap",
				"name": "top_cap",
				"motion_type": "static",
				"parent_id": "base_hull",
				"local_anchor_xy": [0.0, 0.0],
				"frame_count": 1,
				"slices_per_frame": spf,
				"slice_size": [sw, sh],
				"slice_count": spf,
				"z_start": 10,
				"z_end": 20,
				"z_offset": 10,
				"tight_box_xy": [0, 0, sw, sh],
				"grid_size": [sw, sh],
				"pivot_xy": [8.0, 8.0],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": {"layout": "grid", "cols": cols, "rows": rows, "width": atlas_w, "height": atlas_h, "cell_padding": 0, "stride_x": sw, "stride_y": sh, "tight_rects": rects},
				"files": {"color": "cap_blue.png"},
			},
		],
	}
	var m_path: String = ORIENT_DIR.path_join("metadata.json")
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(manifest, "  "))
		f.close()
	return m_path


static func _read_tread_level(terr: Node2D, tx: int, ty: int) -> int:
	var pw: int = int(terr.get("_tread_packed_w"))
	var buf: PackedByteArray = terr.get("_tread_buf") as PackedByteArray
	var b: int = buf[ty * pw + (tx >> 2)]
	return (b >> ((tx & 3) * 2)) & 3


static func _sum_tread_in_water(terr: Node2D) -> int:
	var tw: int = int(terr.get("_tread_w"))
	var th: int = int(terr.get("_tread_h"))
	var cs_v: Vector2 = terr.call("_tread_cell_sizes") as Vector2
	var hw: float = float(terr.get("_world_half_w"))
	var hd: float = float(terr.get("_world_half_d"))
	var total: int = 0
	for ty in range(th):
		var wy: float = -hd + (float(ty) + 0.5) * cs_v.y
		for tx in range(tw):
			var lvl: int = _read_tread_level(terr, tx, ty)
			if lvl <= 0:
				continue
			var wx: float = -hw + (float(tx) + 0.5) * cs_v.x
			if bool(terr.call("is_flooded", wx, wy)):
				total += lvl
	return total


static func _luma(c: Color) -> float:
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b


static func _measure_luma_stddev(img: Image) -> float:
	if img == null or img.is_empty():
		return 0.0
	var w: int = img.get_width()
	var h: int = img.get_height()
	var vals := PackedFloat32Array()
	var sum: float = 0.0
	var y: int = 0
	while y < h:
		var x: int = 0
		while x < w:
			var l: float = _luma(img.get_pixel(x, y))
			vals.append(l)
			sum += l
			x += 16
		y += 16
	if vals.is_empty():
		return 0.0
	var mean: float = sum / float(vals.size())
	var vs: float = 0.0
	for v in vals:
		var d: float = v - mean
		vs += d * d
	return sqrt(vs / float(vals.size()))


static func _check_all_finite_sampled(img: Image, stride: int = 16) -> bool:
	if img == null or img.is_empty():
		return false
	var w: int = img.get_width()
	var h: int = img.get_height()
	var y: int = 0
	while y < h:
		var x: int = 0
		while x < w:
			var c: Color = img.get_pixel(x, y)
			if not (is_finite(c.r) and is_finite(c.g) and is_finite(c.b) and is_finite(c.a)):
				return false
			x += stride
		y += stride
	return true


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


static func _world_to_vp_px(terr: Node2D, wpos: Vector3) -> Vector2i:
	var cp: Vector2 = terr.call("world_to_canvas_pos", wpos) as Vector2
	return Vector2i(int(round(float(VP_W) * 0.5 + cp.x)), int(round(float(VP_H) * 0.5 + cp.y)))


static func _make_rect_around(c: Vector2i, hx: int, hy: int) -> Rect2i:
	return Rect2i(c.x - hx, c.y - hy, hx * 2, hy * 2)


static func _free_sync(node: Node) -> void:
	if node != null and is_instance_valid(node):
		var p: Node = node.get_parent()
		if p != null:
			p.remove_child(node)
		node.free()


# ---------------------------------------------------------------------------
# Headless Gate: G30-CPU
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)

	var ok_buoy: bool = _test_cpu_buoyancy(assert_cb)
	var ok_wake: bool = _test_cpu_wakes(assert_cb)
	var ok_state: bool = _test_cpu_water_state_and_vram(assert_cb)
	var ok_tpl: bool = _test_cpu_template_2d_amphibious(assert_cb, root_node)

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g30_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G30-CPU orphan leak: delta=%d" % orphans_d)
	_g30_cpu_ok = ok_buoy and ok_wake and ok_state and ok_tpl and orphans_d == 0
	print("PASS G30-CPU-V164: buoy_max_tilt=%.4f wave_diff=%.8f | wake_pts=20:%d,128:%d | vram=%d->%d->%d/%d | water_treads=%d | orphans_delta=%d" % [
		_g30_cpu_buoy_max_tilt, _g30_cpu_wave_max_diff,
		_g30_cpu_wake_pts_20, _g30_cpu_wake_pts_128,
		_g30_cpu_vram_idle, _g30_cpu_vram_active, _g30_cpu_vram_cleared, _g30_cpu_vram_reimport,
		_g30_cpu_tpl_water_treads, orphans_d,
	])


func _test_cpu_buoyancy(assert_cb: Callable) -> bool:
	var ok: bool = true

	# 1) Exact wave parity between SpriteStack2D and VoxelTerrainCanvas2D
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(ARCHIPELAGO_MAP).get("ok", false)), "G30-CPU buoy failed to load archipelago_straits")
	var max_diff: float = 0.0
	var test_pts: Array[Vector2] = [Vector2(0, 0), Vector2(12.5, -33.2), Vector2(-120.7, 88.4), Vector2(215.0, -140.0)]
	for amp_v in [0.0, 0.45, 1.8]:
		terr.water_wave_amp = float(amp_v)
		for t_v in [0.0, 1.37, 7.89]:
			for pt in test_pts:
				var w_t: float = _VoxelTerrainCanvas2D.compute_water_wave_offset(pt, float(t_v), float(amp_v))
				var w_t_full: float = terr.sample_water_wave_z(pt, float(t_v))
				var w_s: float = _SpriteStack2D.sample_default_water_wave_z(pt, float(t_v), float(amp_v), float(terr.get("_water_level_z")))
				max_diff = maxf(max_diff, absf(w_t_full - w_s))
				max_diff = maxf(max_diff, absf((float(terr.get("_water_level_z")) + w_t) - w_s))
	_g30_cpu_wave_max_diff = max_diff
	assert_cb.call(max_diff <= 1e-6, "G30-CPU wave parity mismatch: max_diff=%.8f > 1e-6" % max_diff)
	ok = ok and max_diff <= 1e-6
	terr.free()

	# 2) 500-step stability + NaN/Inf/huge-dt stress
	var bb: RefCounted = _SpriteStack2D.BuoyancyBody2D.new()
	bb.radius = 8.0
	bb.tilt_gain = 1.0
	bb.ease_rate = 6.0
	bb.bank_gain = 0.25
	bb.bow_rise_gain = 0.12
	bb.max_tilt_rad = 0.55
	var dts: Array[float] = [0.001, 0.008, 0.016, 0.033, 0.05, 0.1, 0.25, 0.0, 999.0, -1.0, NAN, INF]
	var max_tilt: float = 0.0
	var bad_nonfinite: int = 0
	for step_i in range(500):
		var dt: float = dts[step_i % dts.size()]
		var t_cur: float = float(step_i) * 0.07
		var sampler: Callable
		if step_i % 29 == 0:
			sampler = func(_p: Vector2) -> float: return NAN
		elif step_i % 37 == 0:
			sampler = func(_p: Vector2) -> float: return INF
		else:
			sampler = func(p: Vector2) -> float: return _SpriteStack2D.sample_default_water_wave_z(p, t_cur, 2.5, 0.0)
		var xy := Vector2(NAN, 12.0) if (step_i % 41 == 0) else Vector2(cos(t_cur) * 40.0, sin(t_cur) * 35.0)
		var hdg: float = INF if (step_i % 43 == 0) else t_cur * 0.7
		var spd: float = NAN if (step_i % 47 == 0) else 0.8
		var yr: float = -INF if (step_i % 53 == 0) else 1.5
		var r: Dictionary = bb.step(xy, hdg, dt, sampler, spd, yr, 0.0)
		var hz: float = float(r["heave_z"])
		var pr: float = float(r["pitch_rad"])
		var rr: float = float(r["roll_rad"])
		if not (is_finite(hz) and is_finite(pr) and is_finite(rr)):
			bad_nonfinite += 1
		var tl: float = Vector2(pr, rr).length()
		max_tilt = maxf(max_tilt, tl)
	_g30_cpu_buoy_max_tilt = max_tilt
	assert_cb.call(bad_nonfinite == 0, "G30-CPU buoyancy produced %d NaN/Inf steps" % bad_nonfinite)
	assert_cb.call(max_tilt <= bb.max_tilt_rad + 1e-6, "G30-CPU buoyancy radial tilt=%.6f > max=%.6f" % [max_tilt, bb.max_tilt_rad])
	ok = ok and bad_nonfinite == 0 and max_tilt <= bb.max_tilt_rad + 1e-6

	# 3) Exact 180° heading flip -> exact sign flip of pitch_rad & roll_rad with identical heave_z
	var b_a: RefCounted = _SpriteStack2D.BuoyancyBody2D.new()
	var b_b: RefCounted = _SpriteStack2D.BuoyancyBody2D.new()
	var flip_sampler := func(p: Vector2) -> float: return _SpriteStack2D.sample_default_water_wave_z(p, 2.31, 0.8, 1.5)
	var ra: Dictionary = b_a.step(Vector2(18.0, -22.0), 0.65, 0.1, flip_sampler, 0.0, 0.0, 1.5)
	var rb: Dictionary = b_b.step(Vector2(18.0, -22.0), 0.65 + PI, 0.1, flip_sampler, 0.0, 0.0, 1.5)
	var h_eq: bool = absf(float(ra["heave_z"]) - float(rb["heave_z"])) <= 1e-5
	var p_flip: bool = absf(float(ra["pitch_rad"]) + float(rb["pitch_rad"])) <= 1e-5 and absf(float(ra["pitch_rad"])) > 1e-4
	var r_flip: bool = absf(float(ra["roll_rad"]) + float(rb["roll_rad"])) <= 1e-5 and absf(float(ra["roll_rad"])) > 1e-4
	assert_cb.call(h_eq and p_flip and r_flip, "G30-CPU 180° flip mismatch: a=%s b=%s" % [str(ra), str(rb)])
	ok = ok and h_eq and p_flip and r_flip

	# 4) Calm water (amp == 0.0) -> exact zero drift
	var b_calm: RefCounted = _SpriteStack2D.BuoyancyBody2D.new()
	var calm_sampler := func(p: Vector2) -> float: return _SpriteStack2D.sample_default_water_wave_z(p, 4.2, 0.0, 2.0)
	var calm_bad: int = 0
	for _i in range(50):
		var rc: Dictionary = b_calm.step(Vector2(10.0, -5.0), 0.3, 0.05, calm_sampler, 0.0, 0.0, 2.0)
		if float(rc["heave_z"]) != 0.0 or float(rc["pitch_rad"]) != 0.0 or float(rc["roll_rad"]) != 0.0:
			calm_bad += 1
	assert_cb.call(calm_bad == 0, "G30-CPU calm water drifted on %d/50 steps" % calm_bad)
	ok = ok and calm_bad == 0

	# 5) Regression: step_buoyancy deform_shear_xy must NOT double-squash Y by sin(pitch_deg)
	var unit := _SpriteStack2D.new()
	unit.buoyancy_enabled = true
	unit.yaw_deg = 0.0
	unit.pitch_deg = 30.0
	unit.buoyancy_tilt = 1.0
	unit.buoyancy_bank_gain = 0.0
	unit.buoyancy_bow_rise_gain = 0.0
	unit.buoyancy_ease = 30.0
	var slope_terr := _VoxelTerrainCanvas2D.new()
	slope_terr.load_vsmap(ARCHIPELAGO_MAP)
	slope_terr.water_wave_amp = 0.0
	# Use direct bow rise along heading=45 deg with zero roll for exact |shear.y / shear.x| == 1.0
	unit.buoyancy_bow_rise_gain = 0.5
	unit.step_buoyancy(0.25, Vector2.ZERO, deg_to_rad(45.0), slope_terr, 1.0, 0.0, 0.0)
	var sh_xy: Vector2 = unit.deform_shear_xy
	var ratio_yx: float = absf(sh_xy.y) / maxf(1e-5, absf(sh_xy.x))
	assert_cb.call(absf(sh_xy.x) > 0.1 and absf(ratio_yx - 1.0) <= 0.05, "G30-CPU step_buoyancy double-squash detected: shear=%s ratio_yx=%.3f" % [str(sh_xy), ratio_yx])
	ok = ok and absf(ratio_yx - 1.0) <= 0.05
	slope_terr.free()
	unit.free()

	_g30_cpu_buoy_ok = ok
	return ok


func _test_cpu_wakes(assert_cb: Callable) -> bool:
	var ok: bool = true

	# 1) rank_water_wake_sources determinism across 5 shuffled permutations of 16 sources + 2 reserved slots
	var base_sources: Array[Dictionary] = []
	for i in range(16):
		var is_res: bool = (i == 12 or i == 13 or i == 14 or i == 15)
		var spd: float = 0.0 if is_res else float((i * 3) % 14) + 1.0
		var flx: float = 0.0 if is_res else float(i % 4) * 0.5
		base_sources.append({
			"id": "src_%02d" % i,
			"world_xy": Vector2(float(i * 15 - 100), float((i % 5) * 20 - 40)),
			"speed": spd,
			"flux": flx,
			"reserved": is_res,
		})
	var ref_ranked: Array[Dictionary] = _VoxelTerrainCanvas2D.rank_water_wake_sources(base_sources, Vector2.ZERO, 8, 2)
	var ref_ids: Array[String] = []
	for e in ref_ranked:
		ref_ids.append(str(e["id"]))
	assert_cb.call(ref_ids.size() == 8, "G30-CPU wake rank size=%d != 8" % ref_ids.size())
	var res_protected: int = 0
	for rid in ref_ids:
		if rid == "src_12" or rid == "src_13" or rid == "src_14" or rid == "src_15":
			res_protected += 1
	assert_cb.call(res_protected >= 2, "G30-CPU wake ranking failed to protect 2 reserved slots (got %d: %s)" % [res_protected, str(ref_ids)])
	ok = ok and ref_ids.size() == 8 and res_protected >= 2

	var rng := RandomNumberGenerator.new()
	rng.seed = 16400
	for perm_i in range(5):
		var shuf: Array[Dictionary] = base_sources.duplicate()
		for j in range(shuf.size() - 1, 0, -1):
			var k: int = rng.randi_range(0, j)
			var tmp: Dictionary = shuf[j]
			shuf[j] = shuf[k]
			shuf[k] = tmp
		var r_perm: Array[Dictionary] = _VoxelTerrainCanvas2D.rank_water_wake_sources(shuf, Vector2.ZERO, 8, 2)
		var perm_ids: Array[String] = []
		for e in r_perm:
			perm_ids.append(str(e["id"]))
		if perm_ids != ref_ids:
			assert_cb.call(false, "G30-CPU wake ranking perm %d mismatch: %s != %s" % [perm_i, str(perm_ids), str(ref_ids)])
			ok = false

	# 2) Smooth 0.25 s fade progression (0.0 -> 0.5 -> 1.0 -> 0.5 -> 0.0)
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(ARCHIPELAGO_MAP).get("ok", false)), "G30-CPU wake fade failed to load map")
	assert_cb.call(terr.register_water_wake_source("fader", Vector2.ZERO, Vector2.RIGHT, 10.0, 8.0, 4.0, true), "G30-CPU register wake failed")
	var f0: float = float((terr.get("_wake_sources") as Dictionary)["fader"]["fade_alpha"])
	terr.step_water_wakes(0.125)
	var f1: float = float((terr.get("_wake_sources") as Dictionary)["fader"]["fade_alpha"])
	terr.step_water_wakes(0.125)
	var f2: float = float((terr.get("_wake_sources") as Dictionary)["fader"]["fade_alpha"])
	terr.unregister_water_wake_source("fader")
	terr.step_water_wakes(0.125)
	var f3: float = float((terr.get("_wake_sources") as Dictionary)["fader"]["fade_alpha"])
	terr.step_water_wakes(0.125)
	var has_after: bool = (terr.get("_wake_sources") as Dictionary).has("fader")
	var st_end: Dictionary = terr.get_water_wake_stats()
	var fade_ok: bool = (
		absf(f0 - 0.0) <= 1e-4
		and absf(f1 - 0.5) <= 1e-4
		and absf(f2 - 1.0) <= 1e-4
		and absf(f3 - 0.5) <= 1e-4
		and not has_after
		and int(st_end["active_count"]) == 0
	)
	assert_cb.call(fade_ok, "G30-CPU wake fade progression bad: %.2f->%.2f->%.2f->%.2f has_after=%s" % [f0, f1, f2, f3, str(has_after)])
	ok = ok and fade_ok

	# 3) Spacing clamp [0.20..1.0] & tight 180° U-turn trail fidelity (budget 20 vs 128)
	terr.wake_trail_spacing_vox = 0.02
	assert_cb.call(absf(float(terr.wake_trail_spacing_vox) - 0.20) <= 1e-5, "G30-CPU wake spacing lower clamp failed: %.3f" % float(terr.wake_trail_spacing_vox))
	terr.wake_trail_spacing_vox = 4.5
	assert_cb.call(absf(float(terr.wake_trail_spacing_vox) - 1.00) <= 1e-5, "G30-CPU wake spacing upper clamp failed: %.3f" % float(terr.wake_trail_spacing_vox))

	var run_uturn := func(budget: int) -> Dictionary:
		terr.clear_water_wakes(true)
		terr.wake_trail_spacing_vox = 0.5
		terr.wake_trail_budget = budget
		var r: float = 20.0
		var steps: int = 120
		for s in range(steps + 1):
			var ang: float = PI * float(s) / float(steps)
			var pos := Vector2(cos(ang) * r, sin(ang) * r)
			var tangent := Vector2(-sin(ang), cos(ang)).normalized()
			terr.register_water_wake_source("uturn", pos, tangent, 12.0, 8.0, 4.0, true)
			terr.step_water_wakes(0.05)
		var trail: Array = (terr.get("_wake_sources") as Dictionary)["uturn"]["trail"] as Array
		var arc_len: float = 0.0
		for k in range(1, trail.size()):
			var p0: Vector2 = (trail[k - 1] as Dictionary)["xy"] as Vector2
			var p1: Vector2 = (trail[k] as Dictionary)["xy"] as Vector2
			arc_len += p0.distance_to(p1)
		return {"pts": trail.size(), "arc_len": arc_len}

	var u20: Dictionary = run_uturn.call(20)
	var u128: Dictionary = run_uturn.call(128)
	_g30_cpu_wake_pts_20 = int(u20["pts"])
	_g30_cpu_wake_pts_128 = int(u128["pts"])
	var arc20: float = float(u20["arc_len"])
	var arc128: float = float(u128["arc_len"])
	var uturn_ok: bool = (
		_g30_cpu_wake_pts_20 == 20
		and _g30_cpu_wake_pts_128 <= 128
		and _g30_cpu_wake_pts_128 > _g30_cpu_wake_pts_20 * 3
		and arc128 > arc20 * 3.0
	)
	assert_cb.call(uturn_ok, "G30-CPU 180° U-turn trail fidelity failed: b20=(%d pts, %.1f vox) b128=(%d pts, %.1f vox)" % [
		_g30_cpu_wake_pts_20, arc20, _g30_cpu_wake_pts_128, arc128,
	])
	ok = ok and uturn_ok
	terr.clear_water_wakes(true)
	terr.free()

	_g30_cpu_wake_ok = ok
	return ok


func _test_cpu_water_state_and_vram(assert_cb: Callable) -> bool:
	var ok: bool = true
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(ARCHIPELAGO_MAP).get("ok", false)), "G30-CPU water state failed to load archipelago_straits")

	# Default omission & idle VRAM
	var st_def: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(not st_def.has("water"), "G30-CPU default state must omit 'water'")
	_g30_cpu_vram_idle = int(terr.get_telemetry()["vram_bytes"])
	assert_cb.call(_g30_cpu_vram_idle == EXPECTED_VRAM_IDLE, "G30-CPU idle vram=%d != %d" % [_g30_cpu_vram_idle, EXPECTED_VRAM_IDLE])
	ok = ok and (not st_def.has("water")) and _g30_cpu_vram_idle == EXPECTED_VRAM_IDLE

	# Mutate all 9 fields -> export -> JSON round-trip -> import into fresh instance
	terr.water_enhanced = true
	terr.water_layers_mask = 45
	terr.water_quantize_levels = 4.0
	terr.caustics_strength = 0.61
	terr.ripple_strength = 0.72
	terr.shore_foam_rings = 5.0
	terr.bed_refraction_strength = 0.83
	terr.water_wave_amp = 1.35
	terr.wake_trail_budget = 96

	var st_mut: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(st_mut.has("water"), "G30-CPU mutated state must include 'water'")
	var json_txt: String = JSON.stringify(st_mut)
	var parsed: Variant = JSON.parse_string(json_txt)
	assert_cb.call(parsed is Dictionary, "G30-CPU water JSON round-trip parse failed")

	var terr_rt := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr_rt.load_vsmap(ARCHIPELAGO_MAP).get("ok", false)), "G30-CPU water rt load failed")
	var imp_ok: Dictionary = terr_rt.import_scene_state_dict(parsed as Dictionary, false)
	assert_cb.call(bool(imp_ok.get("ok", false)), "G30-CPU water import failed: %s" % str(imp_ok))
	var rt_match: bool = (
		terr_rt.water_enhanced == true
		and terr_rt.water_layers_mask == 45
		and absf(terr_rt.water_quantize_levels - 4.0) <= 1e-5
		and absf(terr_rt.caustics_strength - 0.61) <= 1e-5
		and absf(terr_rt.ripple_strength - 0.72) <= 1e-5
		and absf(terr_rt.shore_foam_rings - 5.0) <= 1e-5
		and absf(terr_rt.bed_refraction_strength - 0.83) <= 1e-5
		and absf(terr_rt.water_wave_amp - 1.35) <= 1e-5
		and terr_rt.wake_trail_budget == 96
	)
	assert_cb.call(rt_match, "G30-CPU water round-trip values mismatched")
	ok = ok and rt_match

	# Invalid payload rejections must fail atomically without mutating state
	var bad_payloads: Array[Dictionary] = [
		{"unknown_key": 1},
		{"layers_mask": true},
		{"trail_budget": false},
		{"quantize_levels": true},
		{"enhanced": 1},
		{"quantize_levels": NAN},
		{"wave_amp": INF},
		{"layers_mask": 64},
		{"layers_mask": -1},
		{"layers_mask": 12.5},
		{"trail_budget": 19},
		{"trail_budget": 129},
		{"trail_budget": 32.5},
		{"wave_amp": 3.1},
		{"caustics_strength": -0.1},
		{"shore_foam_rings": 6.5},
		{"bed_refraction_strength": 1.2},
		{"ripple_strength": 1.5},
		{"quantize_levels": 17.0},
	]
	for bad_w in bad_payloads:
		var r_bad: Dictionary = terr_rt.import_scene_state_dict({"schema": "vst2d/1", "water": bad_w}, false)
		if bool(r_bad.get("ok", true)):
			assert_cb.call(false, "G30-CPU water import failed to reject invalid payload: %s" % str(bad_w))
			ok = false
	var unchanged: bool = (terr_rt.water_enhanced == true and terr_rt.water_layers_mask == 45 and terr_rt.wake_trail_budget == 96)
	assert_cb.call(unchanged, "G30-CPU rejected water payload mutated existing state")
	ok = ok and unchanged

	# Lazy VRAM check: active -> clear_water_wakes(true) -> active -> same-map import_scene_state_dict
	terr_rt.register_water_wake_source("vram_boat", Vector2.ZERO, Vector2.RIGHT, 10.0, 8.0, 4.0, true)
	terr_rt.step_water_wakes(0.05)
	_g30_cpu_vram_active = int(terr_rt.get_telemetry()["vram_bytes"])
	assert_cb.call(_g30_cpu_vram_active == EXPECTED_VRAM_ACTIVE and _g30_cpu_vram_active <= VRAM_BUDGET, "G30-CPU active vram=%d != %d <= %d" % [_g30_cpu_vram_active, EXPECTED_VRAM_ACTIVE, VRAM_BUDGET])

	terr_rt.clear_water_wakes(true)
	_g30_cpu_vram_cleared = int(terr_rt.get_telemetry()["vram_bytes"])
	assert_cb.call(_g30_cpu_vram_cleared == EXPECTED_VRAM_IDLE, "G30-CPU cleared vram=%d != %d" % [_g30_cpu_vram_cleared, EXPECTED_VRAM_IDLE])

	terr_rt.register_water_wake_source("vram_boat_2", Vector2(8.0, 0.0), Vector2.RIGHT, 10.0, 8.0, 4.0, true)
	terr_rt.step_water_wakes(0.05)
	var vram_react: int = int(terr_rt.get_telemetry()["vram_bytes"])
	assert_cb.call(vram_react == EXPECTED_VRAM_ACTIVE, "G30-CPU reactivated vram=%d != %d" % [vram_react, EXPECTED_VRAM_ACTIVE])

	var imp_clean: Dictionary = terr_rt.import_scene_state_dict({"schema": "vst2d/1", "craters": []}, false)
	assert_cb.call(bool(imp_clean.get("ok", false)), "G30-CPU clean same-map import failed")
	_g30_cpu_vram_reimport = int(terr_rt.get_telemetry()["vram_bytes"])
	var w_stats_post: Dictionary = terr_rt.get_water_wake_stats()
	assert_cb.call(_g30_cpu_vram_reimport == EXPECTED_VRAM_IDLE and int(w_stats_post["active_count"]) == 0 and not terr_rt.export_scene_state_dict().has("water"), "G30-CPU same-map import did not release wake VRAM/reset water: vram=%d stats=%s" % [_g30_cpu_vram_reimport, str(w_stats_post)])
	ok = ok and _g30_cpu_vram_active == EXPECTED_VRAM_ACTIVE and _g30_cpu_vram_cleared == EXPECTED_VRAM_IDLE and _g30_cpu_vram_reimport == EXPECTED_VRAM_IDLE

	terr_rt.free()
	terr.free()
	return ok


func _find_unit_entry(sc: Node, uid: String) -> Dictionary:
	var units: Array = sc.get("_units") as Array
	for u_v in units:
		var ud: Dictionary = u_v as Dictionary
		if str(ud.get("id", "")) == uid:
			return ud
	return {}


func _test_cpu_template_2d_amphibious(assert_cb: Callable, root_node: Node) -> bool:
	var packed: Resource = ResourceLoader.load(TEMPLATE_SCENE, "", ResourceLoader.CACHE_MODE_IGNORE)
	assert_cb.call(packed is PackedScene, "G30-CPU template failed to load Game2DStarterScene.tscn")
	if not (packed is PackedScene):
		return false

	var base_o: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var sc: Node = (packed as PackedScene).instantiate()
	sc.set("quicksave_path", TEMP_ROOT.path_join("g30_qs.vst2d.json"))
	root_node.add_child(sc)
	var need_manual_exit: bool = false
	if not sc.is_inside_tree():
		need_manual_exit = true
		sc.call("_ready")

	var ok: bool = bool(sc.call("load_map", "archipelago_straits"))
	assert_cb.call(ok, "G30-CPU template failed to load archipelago_straits")
	sc.call("set_enhanced_water", true)
	var sum0: Dictionary = sc.call("get_state_summary") as Dictionary
	assert_cb.call(bool(sum0.get("enhanced_water", false)), "G30-CPU template enhanced_water must be true")

	var patrol_res: Dictionary = sc.call("spawn_water_patrol_craft") as Dictionary
	assert_cb.call(bool(patrol_res.get("ok", false)), "G30-CPU template spawn_water_patrol_craft failed: %s" % str(patrol_res))

	var terr: Node2D = sc.get("_terrain") as Node2D
	var tank1_d: Dictionary = _find_unit_entry(sc, "tank_1")
	assert_cb.call(not tank1_d.is_empty() and bool(tank1_d.get("amphibious", false)), "G30-CPU template tank_1 must exist and be amphibious")
	var start_dry_xy: Vector2 = tank1_d["world_xy"] as Vector2
	var tank1_node: Node2D = tank1_d["node"] as Node2D

	# Pick a deep flooded cell in the cross-channel straight south of tank_1
	var water_target := Vector2(start_dry_xy.x, 0.0)
	if not bool(terr.call("is_flooded", water_target.x, water_target.y)):
		water_target = Vector2(0.0, 0.0)

	# Clear treads, drive tank_1 INTO water, verify buoyancy + reflection + reserved wake + 0 water tread marks
	if terr.has_method("clear_tread_marks"):
		terr.call("clear_tread_marks")
	sc.call("select_unit_by_id", "tank_1", false)
	sc.call("issue_move_order", water_target)
	var saw_water_state: bool = false
	for _t in range(160):
		sc.call("step_simulation", 0.05)
		var ud_cur: Dictionary = _find_unit_entry(sc, "tank_1")
		var cxy: Vector2 = ud_cur["world_xy"] as Vector2
		if bool(ud_cur.get("on_water", false)) and bool(terr.call("is_flooded", cxy.x, cxy.y)):
			saw_water_state = true
			if cxy.distance_to(water_target) <= 4.0:
				break
	var ud_w: Dictionary = _find_unit_entry(sc, "tank_1")
	var w_stats: Dictionary = terr.call("get_water_wake_stats") as Dictionary
	var ranked_ids: Array = w_stats.get("ranked_ids", []) as Array
	var water_treads: int = _sum_tread_in_water(terr)
	_g30_cpu_tpl_water_treads = water_treads
	var in_water_ok: bool = (
		saw_water_state
		and bool(ud_w.get("on_water", false))
		and bool(tank1_node.get("buoyancy_enabled"))
		and bool(tank1_node.get("water_reflection_enabled"))
		and ranked_ids.has("tank_1")
		and water_treads == 0
	)
	assert_cb.call(in_water_ok, "G30-CPU tank_1 water state failed: saw=%s on_w=%s buoy=%s refl=%s ranked=%s treads=%d" % [
		str(saw_water_state), str(ud_w.get("on_water", false)),
		str(tank1_node.get("buoyancy_enabled")), str(tank1_node.get("water_reflection_enabled")),
		str(ranked_ids), water_treads,
	])
	ok = ok and in_water_ok

	# Drive tank_1 BACK onto dry land and verify clean water-state reset
	sc.call("issue_move_order", start_dry_xy)
	for _t in range(200):
		sc.call("step_simulation", 0.05)
		var ud_ret: Dictionary = _find_unit_entry(sc, "tank_1")
		if (ud_ret["world_xy"] as Vector2).distance_to(start_dry_xy) <= 3.0:
			break
	var ud_dry: Dictionary = _find_unit_entry(sc, "tank_1")
	var dry_xy: Vector2 = ud_dry["world_xy"] as Vector2
	var dry_reset_ok: bool = (
		not bool(terr.call("is_flooded", dry_xy.x, dry_xy.y))
		and not bool(ud_dry.get("on_water", true))
		and not bool(tank1_node.get("water_reflection_enabled"))
		and not bool(tank1_node.get("buoyancy_enabled"))
		and (tank1_node.get("deform_shear_xy") as Vector2).is_equal_approx(Vector2.ZERO)
		and absf(float(tank1_node.get("deform_squash_z")) - 1.0) <= 1e-5
		and absf(float(tank1_node.call("get_buoyancy_heave_z"))) <= 1e-5
	)
	assert_cb.call(dry_reset_ok, "G30-CPU tank_1 dry-land reset failed: on_w=%s refl=%s buoy=%s shear=%s squash=%.3f heave=%.3f" % [
		str(ud_dry.get("on_water", true)), str(tank1_node.get("water_reflection_enabled")),
		str(tank1_node.get("buoyancy_enabled")), str(tank1_node.get("deform_shear_xy")),
		float(tank1_node.get("deform_squash_z")), float(tank1_node.call("get_buoyancy_heave_z")),
	])
	ok = ok and dry_reset_ok

	if need_manual_exit and sc.has_method("_exit_tree"):
		sc.call("_exit_tree")
	_free_sync(sc)
	var o_end: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	assert_cb.call(o_end <= base_o, "G30-CPU template orphan leak: %d -> %d" % [base_o, o_end])
	ok = ok and (o_end <= base_o)
	_g30_cpu_tpl_ok = ok
	return ok


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G30-VK (1280x720)
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_orphans_before = 0
	_vk_biome_idx = 0
	_vk_biome_ok_count = 0
	_orient_manifest = _write_mirror_orient_manifest()


func _setup_vk_rig() -> void:
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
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
	_vk_terr.name = "G30Terrain"
	_vk_terr.z_index = -2
	_vk_vp.add_child(_vk_terr)
	_vk_terr.load_vsmap(ARCHIPELAGO_MAP)
	_vk_terr.set("animate_water", false)

	_vk_batch = _SpriteStackBatch2D.new()
	_vk_batch.name = "G30Batch"
	_vk_batch.y_band_height = 48
	_vk_batch.outline_mode = 2
	_vk_batch.z_index = 0
	_vk_vp.add_child(_vk_batch)

	_vk_tank_batch = _SpriteStack2D.new()
	_vk_tank_batch.name = "BatchTank"
	_vk_tank_batch.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_tank_batch.use_shared_outline_batch = true
	_vk_tank_batch.auto_animate = false
	_vk_tank_batch.shadow_mode = 2
	_vk_batch.add_child(_vk_tank_batch)
	_vk_tank_batch.load_manifest(TANK_MANIFEST)

	_vk_tank_solo = _SpriteStack2D.new()
	_vk_tank_solo.name = "SoloTank"
	_vk_tank_solo.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_tank_solo.use_shared_outline_batch = false
	_vk_tank_solo.auto_animate = false
	_vk_tank_solo.shadow_mode = 2
	_vk_tank_solo.z_index = 0
	_vk_vp.add_child(_vk_tank_solo)
	_vk_tank_solo.load_manifest(TANK_MANIFEST)

	_vk_orient_batch = _SpriteStack2D.new()
	_vk_orient_batch.name = "OrientBatch"
	_vk_orient_batch.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_orient_batch.use_shared_outline_batch = true
	_vk_orient_batch.auto_animate = false
	_vk_orient_batch.shadow_mode = 2
	_vk_batch.add_child(_vk_orient_batch)
	_vk_orient_batch.load_manifest(_orient_manifest)

	_vk_orient_solo = _SpriteStack2D.new()
	_vk_orient_solo.name = "OrientSolo"
	_vk_orient_solo.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_orient_solo.use_shared_outline_batch = false
	_vk_orient_solo.auto_animate = false
	_vk_orient_solo.shadow_mode = 2
	_vk_orient_solo.z_index = 0
	_vk_vp.add_child(_vk_orient_solo)
	_vk_orient_solo.load_manifest(_orient_manifest)

	_hide_all_units()


func _hide_all_units() -> void:
	for u in [_vk_tank_batch, _vk_tank_solo, _vk_orient_batch, _vk_orient_solo]:
		if u != null and is_instance_valid(u):
			u.visible = false
			u.water_reflection_enabled = false


func _place_solo_unit(unit: Node2D, wxy: Vector2, wz: float, refl_on: bool, ripple_px: float = 0.0) -> void:
	unit.visible = true
	unit.pixel_scale = float(_vk_terr.pixel_scale)
	unit.yaw_deg = float(_vk_terr.camera_yaw_deg)
	unit.pitch_deg = float(_vk_terr.pitch_deg)
	unit.sun_az_deg = float(_vk_terr.sun_az_deg)
	unit.sun_elev_deg = float(_vk_terr.sun_elev_deg)
	unit.water_reflection_ripple_px = ripple_px
	unit.water_reflection_alpha = 0.72
	unit.water_level_z = float(_vk_terr.get("_water_level_z"))
	unit.set_terrain_binding(_vk_terr.get_terrain_shader_binding())
	unit.set_unit_world_pos(Vector3(wxy.x, wxy.y, wz))
	unit.position = _vk_terr.world_to_canvas_pos(Vector3(wxy.x, wxy.y, wz))
	unit.water_reflection_enabled = refl_on


func _place_batch_unit(unit: Node2D, wxy: Vector2, wz: float, refl_on: bool, ripple_px: float = 0.0, unit_h: float = 27.0) -> void:
	_vk_batch.visible = true
	unit.visible = true
	unit.water_reflection_ripple_px = ripple_px
	unit.water_reflection_alpha = 0.72
	unit.water_level_z = float(_vk_terr.get("_water_level_z"))
	unit.water_reflection_enabled = refl_on
	_vk_terr.sync_batch_2d(_vk_batch, [{"node": unit, "world_xy": wxy, "world_z": wz, "unit_height_vox": unit_h}], {})
	unit.set_unit_world_pos(Vector3(wxy.x, wxy.y, wz))
	unit.position = _vk_terr.world_to_canvas_pos(Vector3(wxy.x, wxy.y, wz))


func _grab_vp() -> Image:
	return _vk_vp.get_texture().get_image()


static func _check_mirror_orientation(img_off: Image, img_on: Image, roi: Rect2i) -> Dictionary:
	# Upright: higher Z (BLUE) renders ABOVE lower Z (RED) -> mean_y(BLUE) < mean_y(RED)
	var up_red_y: float = 0.0
	var up_red_n: int = 0
	var up_blue_y: float = 0.0
	var up_blue_n: int = 0
	# Reflection (diff ON - OFF): higher Z (BLUE) reflects BELOW lower Z (RED) -> mean_y(BLUE) > mean_y(RED)
	var rf_red_y: float = 0.0
	var rf_red_n: int = 0
	var rf_blue_y: float = 0.0
	var rf_blue_n: int = 0
	var w: int = mini(img_off.get_width(), img_on.get_width())
	var h: int = mini(img_off.get_height(), img_on.get_height())
	for y in range(maxi(0, roi.position.y), mini(h, roi.end.y)):
		for x in range(maxi(0, roi.position.x), mini(w, roi.end.x)):
			var co: Color = img_off.get_pixel(x, y)
			var cn: Color = img_on.get_pixel(x, y)
			if co.r > co.b + 0.35 and co.r > 0.55:
				up_red_y += float(y)
				up_red_n += 1
			elif co.b > co.r + 0.35 and co.b > 0.55:
				up_blue_y += float(y)
				up_blue_n += 1
			var dr: float = cn.r - co.r
			var db: float = cn.b - co.b
			if maxf(absf(dr), absf(db)) > 0.06:
				if dr > db + 0.05:
					rf_red_y += float(y)
					rf_red_n += 1
				elif db > dr + 0.05:
					rf_blue_y += float(y)
					rf_blue_n += 1
	var up_ok: bool = up_red_n >= 20 and up_blue_n >= 20 and (up_blue_y / float(up_blue_n)) < (up_red_y / float(up_red_n))
	var rf_ok: bool = rf_red_n >= 10 and rf_blue_n >= 10 and (rf_blue_y / float(rf_blue_n)) > (rf_red_y / float(rf_red_n))
	return {
		"ok": up_ok and rf_ok,
		"up_red_y": up_red_y / maxf(1.0, float(up_red_n)),
		"up_blue_y": up_blue_y / maxf(1.0, float(up_blue_n)),
		"rf_red_y": rf_red_y / maxf(1.0, float(rf_red_n)),
		"rf_blue_y": rf_blue_y / maxf(1.0, float(rf_blue_n)),
		"rf_red_n": rf_red_n,
		"rf_blue_n": rf_blue_n,
	}


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	# ---- Phase 1: 6-Layer Enhanced Water vs Legacy on archipelago_straits ----
	if _vk_tick == 1:
		_setup_vk_rig()
		_vk_terr.camera_center_vs = Vector2(-50.0, -40.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 38.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.sun_az_deg = 225.0
		_vk_terr.sun_elev_deg = 32.0
		_vk_terr.set_fow_enabled(false)
		_vk_terr.clear_point_lights()
		_vk_terr.clear_water_wakes(true)
		_vk_terr.water_enhanced = false
		return false

	if _vk_tick == 4:
		_img_w_legacy = _grab_vp()
		_vk_water_dc_check(assert_cb, "legacy")
		_vk_terr.water_enhanced = true
		return false

	if _vk_tick == 7:
		_img_w_enh = _grab_vp()
		_g30_vk_water_dc = int(_vk_terr.get_telemetry()["draw_calls"])
		assert_cb.call(_g30_vk_water_dc == 1, "G30-VK enhanced water dc=%d != 1" % _g30_vk_water_dc)
		var p_water: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-20.0, 0.0, 0.0))
		var p_dry: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -96.0, 18.0))
		_g30_vk_water_diff_px = _count_diff_pixels(_img_w_legacy, _img_w_enh, _make_rect_around(p_water, 100, 60), 0.015)
		_g30_vk_water_dry_diff_px = _count_diff_pixels(_img_w_legacy, _img_w_enh, _make_rect_around(p_dry, 56, 36), 0.005)
		assert_cb.call(_g30_vk_water_diff_px > 500, "G30-VK enhanced water diff_px=%d <= 500" % _g30_vk_water_diff_px)
		assert_cb.call(_g30_vk_water_dry_diff_px == 0, "G30-VK enhanced water leaked %d px onto dry land" % _g30_vk_water_dry_diff_px)
		_vk_biome_idx = 0
		_vk_biome_ok_count = 0
		return false

	# ---- Phase 1b: All 5 biomes with water_enhanced=true + PointLight2D (ticks 8..27) ----
	if _vk_tick >= 8 and _vk_tick <= 27:
		var rel: int = _vk_tick - 8
		var slot: int = rel / 4
		var phase: int = rel % 4
		if slot < ALL_MAPS.size():
			if phase == 0:
				_vk_terr.load_vsmap(ALL_MAPS[slot])
				_vk_terr.set("animate_water", false)
				_vk_terr.water_enhanced = true
				_vk_terr.camera_center_vs = Vector2.ZERO
				_vk_terr.camera_yaw_deg = 25.0
				_vk_terr.pitch_deg = 38.0
				_vk_terr.pixel_scale = 2.0
				_vk_terr.set_point_lights([{"pos_vs": Vector3(0.0, 0.0, 24.0), "radius_vox": 110.0, "color": Color(1.0, 0.6, 0.25), "intensity": 2.4}])
			elif phase == 2:
				var bimg: Image = _grab_vp()
				var fin: bool = _check_all_finite_sampled(bimg, 16)
				var sd: float = _measure_luma_stddev(bimg)
				assert_cb.call(fin and sd > 0.01, "G30-VK biome %s failed: finite=%s stddev=%.4f" % [ALL_MAPS[slot].get_file(), str(fin), sd])
				if fin and sd > 0.01:
					_vk_biome_ok_count += 1
				_vk_biome_idx += 1
		return false

	# ---- Phase 2: mirror_z Negative Controls on Sharp Shoreline (Standalone & Batched) ----
	if _vk_tick == 28:
		_g30_vk_biomes_ok = _vk_biome_ok_count
		_vk_terr.load_vsmap_dict(_build_sharp_shore_map(129, 129, 4.0))
		_vk_terr.set("animate_water", false)
		_vk_terr.water_enhanced = true
		_vk_terr.clear_point_lights()
		_vk_terr.clear_water_wakes(true)
		_vk_terr.set_fow_enabled(false)
		_vk_terr.camera_center_vs = Vector2(0.0, 4.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 38.0
		_vk_terr.pixel_scale = 2.0
		_hide_all_units()
		_vk_batch.visible = false
		_place_solo_unit(_vk_tank_solo, Vector2(0.0, 8.0), 2.0, false, 0.0)
		return false

	if _vk_tick == 31:
		_img_solo_off = _grab_vp()
		_place_solo_unit(_vk_tank_solo, Vector2(0.0, 8.0), 2.0, true, 0.0)
		return false

	if _vk_tick == 34:
		_img_solo_on = _grab_vp()
		_vk_terr.set_fow_enabled(true)
		_vk_terr.clear_fow(0)
		_place_solo_unit(_vk_tank_solo, Vector2(0.0, 8.0), 2.0, false, 0.0)
		return false

	if _vk_tick == 37:
		_img_solo_fow_off = _grab_vp()
		_place_solo_unit(_vk_tank_solo, Vector2(0.0, 8.0), 2.0, true, 0.0)
		return false

	if _vk_tick == 40:
		_img_solo_fow_on = _grab_vp()
		var p_pier: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, -34.0, 16.0))
		var p_sub: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 18.0, 0.0))
		_g30_vk_solo_dry_px = _count_diff_pixels(_img_solo_off, _img_solo_on, _make_rect_around(p_pier, 60, 18), 0.01)
		_g30_vk_solo_water_px = _count_diff_pixels(_img_solo_off, _img_solo_on, _make_rect_around(p_sub, 48, 34), 0.02)
		_g30_vk_solo_fow_px = _count_diff_pixels(_img_solo_fow_off, _img_solo_fow_on, _make_rect_around(p_sub, 64, 48), 0.01)
		assert_cb.call(_g30_vk_solo_dry_px == 0, "G30-VK standalone mirror_z leaked %d px on dry pier" % _g30_vk_solo_dry_px)
		assert_cb.call(_g30_vk_solo_fow_px == 0, "G30-VK standalone mirror_z leaked %d px in FoW shroud" % _g30_vk_solo_fow_px)
		assert_cb.call(_g30_vk_solo_water_px > 40, "G30-VK standalone mirror_z water diff=%d <= 40" % _g30_vk_solo_water_px)

		# Batched shoreline check
		_hide_all_units()
		_vk_terr.set_fow_enabled(false)
		_place_batch_unit(_vk_tank_batch, Vector2(0.0, 8.0), 2.0, false, 0.0)
		return false

	if _vk_tick == 43:
		_img_batch_off = _grab_vp()
		_place_batch_unit(_vk_tank_batch, Vector2(0.0, 8.0), 2.0, true, 0.0)
		return false

	if _vk_tick == 46:
		_img_batch_on = _grab_vp()
		_vk_terr.set_fow_enabled(true)
		_vk_terr.clear_fow(0)
		_place_batch_unit(_vk_tank_batch, Vector2(0.0, 8.0), 2.0, false, 0.0)
		return false

	if _vk_tick == 49:
		_img_batch_fow_off = _grab_vp()
		_place_batch_unit(_vk_tank_batch, Vector2(0.0, 8.0), 2.0, true, 0.0)
		return false

	if _vk_tick == 52:
		_img_batch_fow_on = _grab_vp()
		var p_pier_b: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, -34.0, 16.0))
		var p_sub_b: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 18.0, 0.0))
		_g30_vk_batch_dry_px = _count_diff_pixels(_img_batch_off, _img_batch_on, _make_rect_around(p_pier_b, 60, 18), 0.01)
		_g30_vk_batch_water_px = _count_diff_pixels(_img_batch_off, _img_batch_on, _make_rect_around(p_sub_b, 48, 34), 0.02)
		_g30_vk_batch_fow_px = _count_diff_pixels(_img_batch_fow_off, _img_batch_fow_on, _make_rect_around(p_sub_b, 64, 48), 0.01)
		assert_cb.call(_g30_vk_batch_dry_px == 0, "G30-VK batched mirror_z leaked %d px on dry pier" % _g30_vk_batch_dry_px)
		assert_cb.call(_g30_vk_batch_fow_px == 0, "G30-VK batched mirror_z leaked %d px in FoW shroud" % _g30_vk_batch_fow_px)
		assert_cb.call(_g30_vk_batch_water_px > 40, "G30-VK batched mirror_z water diff=%d <= 40" % _g30_vk_batch_water_px)

		# Upright-vs-inverted mirror_z orientation check (RED bottom z=0..9, BLUE top z=10..19)
		_hide_all_units()
		_vk_batch.visible = false
		_vk_terr.set_fow_enabled(false)
		_vk_terr.camera_center_vs = Vector2(0.0, 28.0)
		_place_solo_unit(_vk_orient_solo, Vector2(0.0, 28.0), 2.0, false, 0.0)
		return false

	if _vk_tick == 55:
		_img_osolo_off = _grab_vp()
		_place_solo_unit(_vk_orient_solo, Vector2(0.0, 28.0), 2.0, true, 0.0)
		return false

	if _vk_tick == 58:
		_img_osolo_on = _grab_vp()
		var p_os: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 28.0, 2.0))
		var os_res: Dictionary = _check_mirror_orientation(_img_osolo_off, _img_osolo_on, _make_rect_around(p_os, 60, 96))
		_g30_vk_orient_solo_ok = bool(os_res["ok"])
		assert_cb.call(_g30_vk_orient_solo_ok, "G30-VK standalone mirror_z orientation failed: %s" % str(os_res))

		_hide_all_units()
		_place_batch_unit(_vk_orient_batch, Vector2(0.0, 28.0), 2.0, false, 0.0, 20.0)
		return false

	if _vk_tick == 61:
		_img_obatch_off = _grab_vp()
		_place_batch_unit(_vk_orient_batch, Vector2(0.0, 28.0), 2.0, true, 0.0, 20.0)
		return false

	if _vk_tick == 64:
		_img_obatch_on = _grab_vp()
		var p_ob: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 28.0, 2.0))
		var ob_res: Dictionary = _check_mirror_orientation(_img_obatch_off, _img_obatch_on, _make_rect_around(p_ob, 60, 96))
		_g30_vk_orient_batch_ok = bool(ob_res["ok"])
		assert_cb.call(_g30_vk_orient_batch_ok, "G30-VK batched mirror_z orientation failed: %s" % str(ob_res))

		# ---- Phase 3: Curved 180° Turning Wake Live Vulkan Render ----
		_hide_all_units()
		_vk_batch.visible = false
		_vk_terr.load_vsmap(ARCHIPELAGO_MAP)
		_vk_terr.set("animate_water", false)
		_vk_terr.water_enhanced = true
		_vk_terr.wake_trail_budget = 64
		_vk_terr.wake_trail_spacing_vox = 0.5
		_vk_terr.camera_center_vs = Vector2(-24.0, -24.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 38.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.set_fow_enabled(false)
		_vk_terr.clear_point_lights()
		_vk_terr.clear_water_wakes(true)
		return false

	if _vk_tick == 67:
		_img_wake_off = _grab_vp()
		var r_turn: float = 20.0
		var steps: int = 100
		for s in range(steps + 1):
			var ang: float = PI * float(s) / float(steps)
			var pos := Vector2(cos(ang) * r_turn, sin(ang) * r_turn - 2.0)
			var tan_d := Vector2(-sin(ang), cos(ang)).normalized()
			_vk_terr.register_water_wake_source("vk_turn", pos, tan_d, 14.0, 8.0, 4.0, true)
			_vk_terr.step_water_wakes(0.05)
		_g30_vk_wake_vram_active = int(_vk_terr.get_telemetry()["vram_bytes"])
		_g30_vk_wake_dc = int(_vk_terr.get_telemetry()["draw_calls"])
		assert_cb.call(_g30_vk_wake_vram_active == EXPECTED_VRAM_ACTIVE and _g30_vk_wake_vram_active <= VRAM_BUDGET, "G30-VK wake active vram=%d != %d <= %d" % [_g30_vk_wake_vram_active, EXPECTED_VRAM_ACTIVE, VRAM_BUDGET])
		assert_cb.call(_g30_vk_wake_dc == 1, "G30-VK wake terrain dc=%d != 1" % _g30_vk_wake_dc)
		return false

	if _vk_tick == 70:
		_img_wake_on = _grab_vp()
		var p_arc: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 4.0, 0.0))
		var p_isl: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -96.0, 18.0))
		_g30_vk_wake_diff_px = _count_diff_pixels(_img_wake_off, _img_wake_on, _make_rect_around(p_arc, 96, 80), 0.02)
		_g30_vk_wake_dry_px = _count_diff_pixels(_img_wake_off, _img_wake_on, _make_rect_around(p_isl, 56, 36), 0.005)
		assert_cb.call(_g30_vk_wake_diff_px > 100, "G30-VK curved 180° wake diff_px=%d <= 100" % _g30_vk_wake_diff_px)
		assert_cb.call(_g30_vk_wake_dry_px == 0, "G30-VK curved 180° wake leaked %d px onto dry island" % _g30_vk_wake_dry_px)

		_vk_terr.clear_water_wakes(true)
		_g30_vk_wake_vram_freed = int(_vk_terr.get_telemetry()["vram_bytes"])
		assert_cb.call(_g30_vk_wake_vram_freed == EXPECTED_VRAM_IDLE, "G30-VK wake freed vram=%d != %d" % [_g30_vk_wake_vram_freed, EXPECTED_VRAM_IDLE])
		_dispose_vk_nodes()
		return false

	if _vk_tick == 71:
		return false

	if _vk_tick >= 72:
		var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		_g30_vk_orphans_delta = maxi(0, orphans_after - _vk_orphans_before)
		assert_cb.call(orphans_after <= _vk_orphans_before, "G30-VK orphan leak after 2-frame drain: before=%d after=%d" % [_vk_orphans_before, orphans_after])
		_g30_vk_ok = (
			_g30_vk_water_diff_px > 500
			and _g30_vk_water_dry_diff_px == 0
			and _g30_vk_water_dc == 1
			and _g30_vk_biomes_ok == ALL_MAPS.size()
			and _g30_vk_solo_water_px > 40 and _g30_vk_solo_dry_px == 0 and _g30_vk_solo_fow_px == 0
			and _g30_vk_batch_water_px > 40 and _g30_vk_batch_dry_px == 0 and _g30_vk_batch_fow_px == 0
			and _g30_vk_orient_solo_ok and _g30_vk_orient_batch_ok
			and _g30_vk_wake_diff_px > 100 and _g30_vk_wake_dry_px == 0
			and _g30_vk_wake_dc == 1
			and _g30_vk_wake_vram_active == EXPECTED_VRAM_ACTIVE
			and _g30_vk_wake_vram_freed == EXPECTED_VRAM_IDLE
			and _g30_vk_orphans_delta == 0
		)
		print("PASS G30-VK-V164: water=%d(dry=%d,dc=%d) biomes=%d/%d | mirror_solo=%d(dry=%d,fow=%d,orient=%s) mirror_batch=%d(dry=%d,fow=%d,orient=%s) | wake=%d(dry=%d,dc=%d,vram=%d->%d) | orphans=%d" % [
			_g30_vk_water_diff_px, _g30_vk_water_dry_diff_px, _g30_vk_water_dc,
			_g30_vk_biomes_ok, ALL_MAPS.size(),
			_g30_vk_solo_water_px, _g30_vk_solo_dry_px, _g30_vk_solo_fow_px, str(_g30_vk_orient_solo_ok),
			_g30_vk_batch_water_px, _g30_vk_batch_dry_px, _g30_vk_batch_fow_px, str(_g30_vk_orient_batch_ok),
			_g30_vk_wake_diff_px, _g30_vk_wake_dry_px, _g30_vk_wake_dc,
			_g30_vk_wake_vram_active, _g30_vk_wake_vram_freed,
			_g30_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func _vk_water_dc_check(assert_cb: Callable, label: String) -> void:
	var dc: int = int(_vk_terr.get_telemetry()["draw_calls"])
	assert_cb.call(dc == 1, "G30-VK %s water dc=%d != 1" % [label, dc])


func _dispose_vk_nodes() -> void:
	_vk_tank_batch = null
	_vk_orient_batch = null
	_vk_tank_solo = null
	_vk_orient_solo = null
	_vk_batch = null
	_vk_terr = null
	_vk_cam = null
	_free_sync(_vk_vp)
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g30_cpu_ok": _g30_cpu_ok,
		"g30_cpu_buoy_ok": _g30_cpu_buoy_ok,
		"g30_cpu_buoy_max_tilt": _g30_cpu_buoy_max_tilt,
		"g30_cpu_wave_max_diff": _g30_cpu_wave_max_diff,
		"g30_cpu_wake_ok": _g30_cpu_wake_ok,
		"g30_cpu_wake_pts_20": _g30_cpu_wake_pts_20,
		"g30_cpu_wake_pts_128": _g30_cpu_wake_pts_128,
		"g30_cpu_vram_idle": _g30_cpu_vram_idle,
		"g30_cpu_vram_active": _g30_cpu_vram_active,
		"g30_cpu_vram_cleared": _g30_cpu_vram_cleared,
		"g30_cpu_vram_reimport": _g30_cpu_vram_reimport,
		"g30_cpu_tpl_ok": _g30_cpu_tpl_ok,
		"g30_cpu_tpl_water_treads": _g30_cpu_tpl_water_treads,
		"g30_cpu_orphans_delta": _g30_cpu_orphans_delta,
		"g30_vk_ok": _g30_vk_ok,
		"g30_vk_water_diff_px": _g30_vk_water_diff_px,
		"g30_vk_water_dry_diff_px": _g30_vk_water_dry_diff_px,
		"g30_vk_water_dc": _g30_vk_water_dc,
		"g30_vk_biomes_ok": _g30_vk_biomes_ok,
		"g30_vk_solo_water_px": _g30_vk_solo_water_px,
		"g30_vk_solo_dry_px": _g30_vk_solo_dry_px,
		"g30_vk_solo_fow_px": _g30_vk_solo_fow_px,
		"g30_vk_batch_water_px": _g30_vk_batch_water_px,
		"g30_vk_batch_dry_px": _g30_vk_batch_dry_px,
		"g30_vk_batch_fow_px": _g30_vk_batch_fow_px,
		"g30_vk_orient_solo_ok": _g30_vk_orient_solo_ok,
		"g30_vk_orient_batch_ok": _g30_vk_orient_batch_ok,
		"g30_vk_wake_diff_px": _g30_vk_wake_diff_px,
		"g30_vk_wake_dry_px": _g30_vk_wake_dry_px,
		"g30_vk_wake_dc": _g30_vk_wake_dc,
		"g30_vk_wake_vram_active": _g30_vk_wake_vram_active,
		"g30_vk_wake_vram_freed": _g30_vk_wake_vram_freed,
		"g30_vk_orphans_delta": _g30_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_img_w_legacy = null
	_img_w_enh = null
	_img_solo_off = null
	_img_solo_on = null
	_img_solo_fow_off = null
	_img_solo_fow_on = null
	_img_batch_off = null
	_img_batch_on = null
	_img_batch_fow_off = null
	_img_batch_fow_on = null
	_img_osolo_off = null
	_img_osolo_on = null
	_img_obatch_off = null
	_img_obatch_on = null
	_img_wake_off = null
	_img_wake_on = null
	_rm_dir_recursive(TEMP_ROOT)
	_root_node = null
