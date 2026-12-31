@tool
extends RefCounted

## VoxelStack Studio v1.6.7 — Gate G33 (alias G33-V167, G33-VFX) Verification
## Zero vacuous assertions.
##
## Headless (G33-CPU-V167):
##   1. SpriteStackVfx2D: all 6 presets compile (vram_bytes==0, extra_dc==0,
##      water_impact has no decal_scorch); bit-exact mulberry32 golden hex vectors
##      (seed=0, 42, 0x1337BEEF, 0xFFFFFFFF, plus -1 == 0xFFFFFFFF); embedded
##      6-palette (144-stop) Oklab lock + unknown palette_id degraded==true &
##      palette_locked==false; JSON.parse_string() float-seed round-trip + invalid
##      seed rejection; 5-stage envelope + synchronous start_s==0 trigger;
##      NaN/Inf/dt=0/dt=100 safety.
##   2. SpriteStack2D & VoxelTerrainCanvas2D: trigger_hit_flash() + trigger_hitstop()
##      freeze _clip_time while step_fx_and_hit_state() decays flash & flips
##      _compute_pose_sig() (including 0.004 -> 0.0 transition!) and pushes uniforms
##      to BOTH fast_material & material; decal_scorch flooded-water negative control
##      (archipelago_straits: flooded cell -> water_treads==0 & _scorch_buf==0;
##      dry cell including small r=4.0 -> _scorch_buf>0); Game2DCameraRig
##      integer-pixel_scale kick (never mutates center_vs, settles cleanly to ZERO).
##   3. template_2d vsplaytest/1: recursive primitive-only audit before JSON.stringify
##      (typeof(parsed.units[0].pos_xy) == TYPE_ARRAY), patrol_0 safe speed,
##      missing_path failure negative control, eq on string/bool (without bool/int
##      conflation), headless play_vfx stepping via step_simulation(), all 4 verdict
##      cases (pass, fail, needs_review via visual_review_required & degraded_vfx,
##      AND fail + visual_review_required: true -> "fail"); [K] preset cycle +
##      load_map()/quickload() FX/kick cleanup (orphans_delta == 0).
##
## Live Vulkan (G33-VK-V167, 1280x720):
##   1. Dual-layer _fx_under_rid vs _fx_rid (Standalone om=0/1, z=-1/0/+2 + water
##      reflection + Batched over VoxelTerrainCanvas2D): center_under_diff==0,
##      refl_over_fx==0, outer ring_annulus_under_diff>80, center_over_diff>40,
##      FoW fow=0 suppression 0 px, clear_fx() -> 0 px full-frame diff.
##   2. 2-frame hit_flash during hitstop (BOTH SINGLE_QUAD_FAST & LEGACY_PER_SLICE):
##      directional RGB distance to hit_flash_rgb drops < 0.35x baseline +
##      mean_luma jump > 0.25, projected shadow ROI diff_shadow_px==0,
##      2nd batched unit diff_other_unit_px==0, _clip_time frozen during hitstop,
##      post-decay 0 px diff.
##   3. Full artillery_explosion + Frame-1 Camera2D.offset kick: separate
##      differential checks for scorch darkening, point-light brightening, blast
##      grass deflection, vram==249418, dc==1, Leaked RIDs==0, orphans_delta==0,
##      plus calibrated Frame-1 add_trauma_kick(Vector2.RIGHT, 12.0, 0.16) check
##      (0 clear-color edge pixels at ps=1 & ps=2, 0 px terrain/unit detach).

const _VfxLib := preload("res://SpriteStackVfx2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")
const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")
const _CameraRigScript := preload("res://template_2d/Game2DCameraRig.gd")

const ARCHIPELAGO_MAP := "res://rts_template/maps/archipelago_straits.vsmap.json"
const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const TEMP_ROOT := "/tmp/g33_v167"

const VP_W: int = 1280
const VP_H: int = 720
const EXPECTED_VRAM_BASE: int = 249418
const CLEAR_MAGENTA := Color(1.0, 0.0, 1.0, 1.0)
const FLASH_RGB := Color(1.0, 0.96, 0.88, 1.0)

const EXPECTED_PRESETS: PackedStringArray = [
	"cannon_muzzle",
	"artillery_explosion",
	"armor_hit_spark",
	"emp_pulse",
	"water_impact",
	"building_collapse_dust",
]

# Vulkan state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_prev_clear_color: Color = Color(0.3, 0.3, 0.3, 1.0)

var _vk_vp: SubViewport = null
var _vk_cam: Camera2D = null
var _vk_bg: ColorRect = null
var _vk_terr: Node2D = null
var _vk_batch: Node2D = null
var _vk_sa_unit: Node2D = null
var _vk_bat_u0: Node2D = null
var _vk_bat_u1: Node2D = null
var _vk_leg_unit: Node2D = null
var _solid_manifest: String = ""

# Standalone dual-layer combo sweep: (om=0/1) x (z=-1/0/+2)
const _SA_COMBOS: Array[Dictionary] = [
	{"om": 0, "z": -1},
	{"om": 0, "z": 0},
	{"om": 0, "z": 2},
	{"om": 1, "z": -1},
	{"om": 1, "z": 0},
	{"om": 1, "z": 2},
]
var _vk_sa_combo_idx: int = 0
var _vk_sa_stage: int = 0
var _img_sa_norefl: Image = null
var _img_sa_refl: Image = null
var _img_sa_under_refl: Image = null
var _img_sa_under_norefl: Image = null
var _img_sa_over: Image = null
var _img_sa_clr: Image = null

# Batched dual-layer + FoW
var _img_bat_base: Image = null
var _img_bat_under: Image = null
var _img_bat_over: Image = null
var _img_bat_fow_base: Image = null
var _img_bat_fow_fx: Image = null
var _img_bat_clr: Image = null

# Hit-flash + hitstop (FAST & LEGACY)
var _img_hf_terr: Image = null
var _img_hf_fast_nosh: Image = null
var _img_hf_fast_base: Image = null
var _img_hf_fast_on: Image = null
var _img_hf_fast_post: Image = null
var _hf_fast_clip_t0: float = 0.0
var _hf_fast_clip_t1: float = 0.0

var _img_hf_leg_nosh: Image = null
var _img_hf_leg_base: Image = null
var _img_hf_leg_on: Image = null
var _img_hf_leg_post: Image = null
var _hf_leg_clip_t0: float = 0.0
var _hf_leg_clip_t1: float = 0.0

# Artillery explosion + Frame-1 camera kick
var _vk_captured_lights: Array = []
var _img_art_base: Image = null
var _img_art_scorch: Image = null
var _img_art_light: Image = null
var _img_art_blast: Image = null
var _img_kick_ps1_base: Image = null
var _img_kick_ps1_on: Image = null
var _img_kick_ps2_base: Image = null
var _img_kick_ps2_on: Image = null
var _vk_kick_ps1_off: Vector2 = Vector2.ZERO
var _vk_kick_ps2_off: Vector2 = Vector2.ZERO

# Handover metrics (strictly g33_* keys)
var _g33_cpu_ok: bool = false
var _g33_cpu_vfx_ok: bool = false
var _g33_cpu_hit_ok: bool = false
var _g33_cpu_scorch_ok: bool = false
var _g33_cpu_cam_ok: bool = false
var _g33_cpu_tpl_ok: bool = false
var _g33_cpu_orphans_delta: int = -1

var _g33_vk_ok: bool = false
var _g33_vk_sa_combos_ok: bool = false
var _g33_vk_sa_min_annulus: int = 999999
var _g33_vk_sa_max_center_under: int = -1
var _g33_vk_sa_max_refl_over_fx: int = -1
var _g33_vk_sa_min_over: int = 999999
var _g33_vk_sa_max_clr: int = -1
var _g33_vk_bat_center_under: int = -1
var _g33_vk_bat_annulus: int = 0
var _g33_vk_bat_over: int = 0
var _g33_vk_bat_fow_diff: int = -1
var _g33_vk_bat_clr: int = -1

var _g33_vk_hf_fast_dist_ratio: float = 99.0
var _g33_vk_hf_fast_luma_jump: float = -99.0
var _g33_vk_hf_fast_shadow_diff: int = -1
var _g33_vk_hf_fast_other_diff: int = -1
var _g33_vk_hf_fast_post_diff: int = -1
var _g33_vk_hf_fast_frozen: bool = false

var _g33_vk_hf_leg_dist_ratio: float = 99.0
var _g33_vk_hf_leg_luma_jump: float = -99.0
var _g33_vk_hf_leg_shadow_diff: int = -1
var _g33_vk_hf_leg_post_diff: int = -1
var _g33_vk_hf_leg_frozen: bool = false

var _g33_vk_scorch_luma_drop: float = 0.0
var _g33_vk_light_luma_rise: float = 0.0
var _g33_vk_blast_grass_diff: int = 0
var _g33_vk_vram: int = -1
var _g33_vk_dc: int = -1
var _g33_vk_kick_ps1_clear_px: int = -1
var _g33_vk_kick_ps1_detach_px: int = -1
var _g33_vk_kick_ps2_clear_px: int = -1
var _g33_vk_kick_ps2_detach_px: int = -1
var _g33_vk_orphans_delta: int = -1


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


static func _luma(c: Color) -> float:
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b


static func _rgb_dist(a: Color, b: Color) -> float:
	var dr: float = a.r - b.r
	var dg: float = a.g - b.g
	var db: float = a.b - b.b
	return sqrt(dr * dr + dg * dg + db * db)


static func _count_diff_pixels(a: Image, b: Image, rect: Rect2i, thresh: float = 0.02) -> int:
	if a == null or b == null:
		return -1
	var w: int = mini(a.get_width(), b.get_width())
	var h: int = mini(a.get_height(), b.get_height())
	var x0: int = clampi(rect.position.x, 0, w)
	var y0: int = clampi(rect.position.y, 0, h)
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


static func _mean_luma_rect(img: Image, rect: Rect2i) -> float:
	if img == null:
		return 0.0
	var w: int = img.get_width()
	var h: int = img.get_height()
	var x0: int = clampi(rect.position.x, 0, w)
	var y0: int = clampi(rect.position.y, 0, h)
	var x1: int = clampi(rect.end.x, 0, w)
	var y1: int = clampi(rect.end.y, 0, h)
	var sum: float = 0.0
	var cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			sum += _luma(img.get_pixel(x, y))
			cnt += 1
	return sum / maxf(1.0, float(cnt))


static func _count_clear_magenta(img: Image) -> int:
	if img == null:
		return -1
	var w: int = img.get_width()
	var h: int = img.get_height()
	var cnt: int = 0
	for y in range(h):
		for x in range(w):
			var c: Color = img.get_pixel(x, y)
			if c.r > 0.85 and c.g < 0.15 and c.b > 0.85:
				cnt += 1
	return cnt


static func _count_shifted_detach(base_img: Image, kicked_img: Image, kick_off: Vector2, margin: int = 28) -> int:
	if base_img == null or kicked_img == null:
		return -1
	var w: int = mini(base_img.get_width(), kicked_img.get_width())
	var h: int = mini(base_img.get_height(), kicked_img.get_height())
	var dx: int = int(roundf(kick_off.x))
	var dy: int = int(roundf(kick_off.y))
	var diff_cnt: int = 0
	for y in range(margin, h - margin):
		var by: int = y + dy
		if by < 0 or by >= h:
			continue
		for x in range(margin, w - margin):
			var bx: int = x + dx
			if bx < 0 or bx >= w:
				continue
			var ca: Color = base_img.get_pixel(bx, by)
			var cb: Color = kicked_img.get_pixel(x, y)
			var d: float = maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b)))
			if d > 0.025:
				diff_cnt += 1
	return diff_cnt


static func _sum_scorch_buf(terr: Node2D) -> int:
	var buf: PackedByteArray = terr.get("_scorch_buf") as PackedByteArray
	var total: int = 0
	for i in range(buf.size()):
		total += int(buf[i])
	return total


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
		"name": "g33_flat_meadow",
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
	img.save_png(dir_path.path_join(file_name))
	return file_name


static func _write_solid_block_fixture(base_dir: String) -> String:
	var d: String = base_dir.path_join("solid_block")
	DirAccess.make_dir_recursive_absolute(d)
	var sw: int = 24
	var sh: int = 24
	var slices: int = 16
	var col_f: String = _write_solid_strip_atlas(d, "body.png", sw, sh, slices, Color(0.18, 0.42, 0.36, 1.0))
	var norm_f: String = _write_solid_strip_atlas(d, "norm1.png", 1, 1, 1, Color(0.5, 0.5, 1.0, 1.0))
	var tr: Array = []
	var lut: Array = []
	for i in range(slices):
		tr.append([0, 0, sw, sh])
		lut.append(i)
	var meta: Dictionary = {
		"schema_version": "3.0",
		"export_format": "stack",
		"asset_id": "g33_solid_block",
		"canonical_size": [sw, sh, slices],
		"working_size": [sw, sh, slices],
		"slice_count": slices,
		"z_scale": 1.0,
		"canonical_dz": 1.0,
		"parts": [
			{
				"id": "body",
				"name": "body",
				"motion_type": "static",
				"parent_id": null,
				"local_anchor_xy": [0.0, 0.0],
				"base_yaw_deg": 0.0,
				"motion": {"mode": "static", "axis": "z", "direction": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0, "frame_count": 1, "symmetry_period": 360},
				"frame_count": 1,
				"slices_per_frame": slices,
				"slice_size": [sw, sh],
				"slice_count": slices,
				"z_offset": 0,
				"pivot_xy": [float(sw) * 0.5, float(sh) * 0.5],
				"attach_offset_xy": [0.0, 0.0],
				"atlas": {
					"layout": "horizontal",
					"cols": slices,
					"rows": 1,
					"width": slices * (sw + 1) - 1,
					"height": sh,
					"cell_padding": 1,
					"stride_x": sw + 1,
					"stride_y": sh + 1,
					"tight_rects": tr,
					"z_remap_lut": lut,
					"unique_slice_count": slices,
				},
				"files": {"color": col_f, "normal": norm_f},
			}
		],
		"sockets": [],
		"clips": [],
	}
	var mp: String = d.path_join("metadata.json")
	var fa := FileAccess.open(mp, FileAccess.WRITE)
	fa.store_string(JSON.stringify(meta))
	fa.close()
	return mp


static func _make_ground_ring_and_flash_spec() -> Dictionary:
	return {
		"schema": "vsvfx/1",
		"id": "g33_ground_test",
		"role": "aura_ring",
		"seed": 42,
		"palette_id": "pico8",
		"nodes": [
			{
				"id": "g_center",
				"kind": "flash",
				"z_layer": "ground",
				"radius_px": 10.0,
				"pixel_size": 2,
				"outline_px": 0,
				"ramp": ["#ff004d", "#ffec27"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.1, "sustain_s": 1.2, "dissipate_s": 1.5},
			},
			{
				"id": "g_ring",
				"kind": "ring",
				"z_layer": "ground",
				"radius_px": 46.0,
				"pixel_size": 4,
				"outline_px": 0,
				"ramp": ["#ffec27", "#ff004d"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.1, "sustain_s": 1.2, "dissipate_s": 1.5},
			},
		],
	}


static func _make_over_flash_spec() -> Dictionary:
	return {
		"schema": "vsvfx/1",
		"id": "g33_over_test",
		"role": "muzzle_flash",
		"seed": 7,
		"palette_id": "pico8",
		"nodes": [
			{
				"id": "o_flash",
				"kind": "flash",
				"z_layer": "over",
				"radius_px": 14.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ramp": ["#fff1e8", "#ffa300"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.1, "sustain_s": 1.2, "dissipate_s": 1.5},
			},
		],
	}


static func _check_json_primitives_only(v: Variant, path: String, errs: Array[String]) -> void:
	var t: int = typeof(v)
	if t == TYPE_NIL or t == TYPE_BOOL or t == TYPE_INT or t == TYPE_STRING:
		return
	if t == TYPE_FLOAT:
		if not is_finite(float(v)):
			errs.append("non-finite float at %s: %s" % [path, str(v)])
		return
	if t == TYPE_ARRAY:
		var arr: Array = v as Array
		for i in range(arr.size()):
			_check_json_primitives_only(arr[i], "%s[%d]" % [path, i], errs)
		return
	if t == TYPE_DICTIONARY:
		var d: Dictionary = v as Dictionary
		for k in d.keys():
			if typeof(k) != TYPE_STRING:
				errs.append("non-string dict key at %s: %s" % [path, str(k)])
			_check_json_primitives_only(d[k], "%s.%s" % [path, str(k)], errs)
		return
	errs.append("forbidden non-JSON type %d at %s" % [t, path])


static func _world_to_vp_px(terr: Node2D, wpos: Vector3) -> Vector2i:
	var cp: Vector2 = terr.call("world_to_canvas_pos", wpos) as Vector2
	return Vector2i(int(round(float(VP_W) * 0.5 + cp.x)), int(round(float(VP_H) * 0.5 + cp.y)))


# ---------------------------------------------------------------------------
# Headless Gate: G33-CPU-V167
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)

	var ok_vfx: bool = _test_cpu_vfx_lib(assert_cb)
	var ok_hit: bool = _test_cpu_hit_flash_and_hitstop(assert_cb)
	var ok_sco: bool = _test_cpu_scorch_water_control(assert_cb)
	var ok_cam: bool = _test_cpu_camera_kick(assert_cb)
	var ok_tpl: bool = _test_cpu_template_playtest(assert_cb, root_node)

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g33_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G33-CPU orphan leak: delta=%d" % orphans_d)
	_g33_cpu_ok = ok_vfx and ok_hit and ok_sco and ok_cam and ok_tpl and orphans_d == 0
	print("PASS G33-CPU-V167: vfx=%s hit=%s scorch=%s cam=%s tpl=%s | orphans_delta=%d" % [
		str(ok_vfx), str(ok_hit), str(ok_sco), str(ok_cam), str(ok_tpl), orphans_d,
	])


func _test_cpu_vfx_lib(assert_cb: Callable) -> bool:
	var ok: bool = true

	# 1. All 6 built-in presets compile cleanly with zero VRAM/DC
	var pnames: PackedStringArray = _VfxLib.get_preset_names()
	assert_cb.call(pnames.size() == 6, "G33-CPU expected 6 VFX presets, got %d" % pnames.size())
	ok = ok and pnames.size() == 6
	for pname in EXPECTED_PRESETS:
		var res: Dictionary = _VfxLib.validate_and_compile(pname)
		var rep: Dictionary = res.get("report", {}) as Dictionary
		var bud: Dictionary = rep.get("budget", {}) as Dictionary
		var p_ok: bool = (
			bool(res.get("ok", false))
			and not bool(rep.get("degraded", true))
			and bool(rep.get("palette_locked", false))
			and int(bud.get("vram_bytes", -1)) == 0
			and int(bud.get("extra_dc", -1)) == 0
		)
		assert_cb.call(p_ok, "G33-CPU preset '%s' compile failed: %s" % [pname, str(rep)])
		ok = ok and p_ok
		if pname == "water_impact":
			var nodes: Array = (res.get("compiled", {}) as Dictionary).get("nodes", []) as Array
			var has_scorch: bool = false
			for nv in nodes:
				if str((nv as Dictionary).get("kind", "")) == "decal_scorch":
					has_scorch = true
			assert_cb.call(not has_scorch, "G33-CPU water_impact must NOT contain decal_scorch")
			ok = ok and (not has_scorch)

	# 2. Bit-exact mulberry32 golden vectors + -1 == 0xFFFFFFFF
	var goldens: Array[Dictionary] = [
		{"seed": 0, "seq": [1144304738, 1416247, 958946056]},
		{"seed": 42, "seq": [0x99E1EF7C, 0x72C32B8A, 0xDA3B32C0, 0xAB73B0AD]},
		{"seed": 0x1337BEEF, "seq": [0x469D145E, 0xDD56A8C5, 0x117735C1, 0x36365668]},
		{"seed": 0xFFFFFFFF, "seq": [3850105811, 813802916, 3073704848]},
	]
	for gd in goldens:
		var st: int = int(gd["seed"])
		var seq: Array = gd["seq"] as Array
		for idx in range(seq.size()):
			var step_r: Dictionary = _VfxLib.mulberry32_step(st)
			var got_u: int = int(step_r["u32"])
			var exp_u: int = int(seq[idx])
			var match_u: bool = got_u == exp_u
			assert_cb.call(match_u, "G33-CPU mulberry32 mismatch seed=%d[%d]: got=%d exp=%d" % [int(gd["seed"]), idx, got_u, exp_u])
			ok = ok and match_u
			st = int(step_r["state"])
	var r_neg: Dictionary = _VfxLib.mulberry32_step(-1)
	var r_max: Dictionary = _VfxLib.mulberry32_step(0xFFFFFFFF)
	var neg_ok: bool = int(r_neg["u32"]) == int(r_max["u32"]) and int(r_neg["state"]) == int(r_max["state"])
	assert_cb.call(neg_ok, "G33-CPU mulberry32(-1) must match 0xFFFFFFFF")
	ok = ok and neg_ok

	# 3. Embedded 6-palette (144-stop) Oklab lock + unknown palette_id degraded
	var pal_dict: Dictionary = _VfxLib.BUILTIN_PALETTES
	assert_cb.call(pal_dict.size() == 6, "G33-CPU expected 6 embedded palettes, got %d" % pal_dict.size())
	var total_stops: int = 0
	for pk in pal_dict.keys():
		total_stops += (pal_dict[pk] as Array).size()
	assert_cb.call(total_stops == 144, "G33-CPU expected 144 palette stops, got %d" % total_stops)
	ok = ok and pal_dict.size() == 6 and total_stops == 144

	var locked_res: Dictionary = _VfxLib.validate_and_compile({
		"schema": "vsvfx/1",
		"role": "hit_spark",
		"palette_id": "desert_armor",
		"nodes": [{
			"id": "s0",
			"kind": "burst",
			"count": 4,
			"ramp": ["#ff004d", "#2ce8f5"],
			"envelope": {"start_s": 0.0, "appear_s": 0.05, "climax_s": 0.1, "sustain_s": 0.15, "dissipate_s": 0.3},
		}],
	})
	var da_stops: Array = pal_dict["desert_armor"] as Array
	var lock_ok: bool = bool(locked_res["ok"]) and bool(locked_res["report"]["palette_locked"]) and not bool(locked_res["report"]["degraded"])
	if lock_ok:
		var ramp_hex: Array = ((locked_res["compiled"]["nodes"][0] as Dictionary).get("ramp_hex", []) as Array)
		for hx in ramp_hex:
			if not da_stops.has(String(hx).to_lower()):
				lock_ok = false
	assert_cb.call(lock_ok, "G33-CPU Oklab lock to desert_armor failed")
	ok = ok and lock_ok

	var unk_res: Dictionary = _VfxLib.validate_and_compile({
		"schema": "vsvfx/1",
		"role": "hit_spark",
		"palette_id": "no_such_palette_xyz",
		"nodes": [{
			"id": "u0",
			"kind": "burst",
			"count": 3,
			"ramp": ["#ffaa00", "#ff3300"],
			"envelope": {"start_s": 0.0, "appear_s": 0.05, "climax_s": 0.1, "sustain_s": 0.15, "dissipate_s": 0.25},
		}],
	})
	var unk_rep: Dictionary = unk_res.get("report", {}) as Dictionary
	var unk_ok: bool = (
		bool(unk_res.get("ok", false))
		and bool(unk_rep.get("degraded", false))
		and not bool(unk_rep.get("palette_locked", true))
		and (unk_rep.get("schema_notes", []) as Array).size() > 0
	)
	assert_cb.call(unk_ok, "G33-CPU unknown palette_id must report degraded==true, palette_locked==false: %s" % str(unk_rep))
	ok = ok and unk_ok

	# 4. JSON.parse_string() float-seed round-trip + invalid seed rejection
	var parsed_spec: Variant = JSON.parse_string('{"extends":"cannon_muzzle","seed":42}')
	var jp_ok: bool = false
	if parsed_spec is Dictionary:
		assert_cb.call(typeof((parsed_spec as Dictionary)["seed"]) == TYPE_FLOAT, "G33-CPU expected JSON seed as TYPE_FLOAT")
		var jr: Dictionary = _VfxLib.validate_and_compile(parsed_spec)
		jp_ok = bool(jr.get("ok", false)) and int((jr.get("compiled", {}) as Dictionary).get("seed", -1)) == 42
	assert_cb.call(jp_ok, "G33-CPU JSON float-seed round-trip failed")
	ok = ok and jp_ok

	for bad_seed in [42.5, true, "42", NAN, INF]:
		var br: Dictionary = _VfxLib.validate_and_compile({"extends": "cannon_muzzle", "seed": bad_seed})
		var rej: bool = not bool(br.get("ok", true))
		assert_cb.call(rej, "G33-CPU invalid seed %s must be rejected" % str(bad_seed))
		ok = ok and rej

	# 5. 5-stage envelope + synchronous start_s==0 trigger
	var env := {"start_s": 0.1, "appear_s": 0.2, "climax_s": 0.3, "sustain_s": 0.5, "dissipate_s": 0.7}
	var e_pre: Dictionary = _VfxLib.eval_envelope(env, 0.05)
	var e_app: Dictionary = _VfxLib.eval_envelope(env, 0.15)
	var e_cli: Dictionary = _VfxLib.eval_envelope(env, 0.30)
	var e_sus: Dictionary = _VfxLib.eval_envelope(env, 0.40)
	var e_end: Dictionary = _VfxLib.eval_envelope(env, 0.75)
	var env_ok: bool = (
		not bool(e_pre["active"]) and float(e_pre["alpha"]) == 0.0
		and bool(e_app["active"]) and float(e_app["alpha"]) > 0.0 and float(e_app["alpha"]) < 1.0
		and bool(e_cli["active"]) and absf(float(e_cli["alpha"]) - 1.0) < 0.01
		and bool(e_sus["active"]) and float(e_sus["alpha"]) > 0.8
		and not bool(e_end["active"]) and float(e_end["alpha"]) == 0.0
	)
	assert_cb.call(env_ok, "G33-CPU 5-stage envelope check failed")
	ok = ok and env_ok

	var art_res: Dictionary = _VfxLib.validate_and_compile("artillery_explosion")
	var inst: RefCounted = _VfxLib.create_instance(art_res["compiled"] as Dictionary, Vector2.ZERO, 0.0, Vector2.ZERO)
	var evs0: Array = inst.call("pop_due_events", 0.0) as Array
	var got_kinds: Array[String] = []
	for ev in evs0:
		got_kinds.append(str((ev as Dictionary).get("kind", "")))
	var sync_ok: bool = got_kinds.has("shockwave") and got_kinds.has("decal_scorch") and got_kinds.has("light_pulse")
	assert_cb.call(sync_ok, "G33-CPU artillery_explosion start_s==0 must fire shockwave/decal_scorch/light_pulse synchronously, got=%s" % str(got_kinds))
	ok = ok and sync_ok

	# 6. NaN / Inf / dt=0 / dt=100 safety
	var before_cnt: int = int(inst.call("get_active_count"))
	inst.call("step", NAN)
	inst.call("step", INF)
	inst.call("step", 0.0)
	var after_zero_cnt: int = int(inst.call("get_active_count"))
	inst.call("step", 100.0)
	var safe_ok: bool = (after_zero_cnt == before_cnt) and bool(inst.call("is_finished")) and int(inst.call("get_active_count")) == 0
	assert_cb.call(safe_ok, "G33-CPU VfxInstance NaN/Inf/dt=0/dt=100 safety failed")
	ok = ok and safe_ok

	var bad_nan_res: Dictionary = _VfxLib.validate_and_compile({
		"schema": "vsvfx/1",
		"role": "hit_spark",
		"nodes": [{
			"id": "n0",
			"kind": "burst",
			"radius_px": NAN,
			"envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.2, "sustain_s": 0.3, "dissipate_s": 0.4},
		}],
	})
	assert_cb.call(not bool(bad_nan_res.get("ok", true)), "G33-CPU NaN radius_px must fail validation")
	ok = ok and (not bool(bad_nan_res.get("ok", true)))

	_g33_cpu_vfx_ok = ok
	return ok


func _test_cpu_hit_flash_and_hitstop(assert_cb: Callable) -> bool:
	var ok: bool = true
	var unit := _SpriteStack2D.new()
	var err: Error = unit.load_manifest(TANK_MANIFEST)
	assert_cb.call(err == OK, "G33-CPU failed to load grizzly_v2: err=%d" % int(err))
	ok = ok and err == OK

	unit.auto_animate = false
	unit.set("_clip_time", 0.25)
	var clip_before: float = float(unit.get("_clip_time"))
	var sig_idle: int = int(unit.call("_compute_pose_sig"))

	var fl_col := Color(1.0, 0.90, 0.60, 1.0)
	unit.trigger_hit_flash(0.10, fl_col)
	unit.trigger_hitstop(0.05)

	var sig_fl1: int = int(unit.call("_compute_pose_sig"))
	var parts: Array = unit.get("_parts") as Array
	var checked_mats: int = 0
	var mats_ok: bool = not parts.is_empty()
	for pv in parts:
		var p: Dictionary = pv as Dictionary
		var mat: ShaderMaterial = p.get("material", null) as ShaderMaterial
		var fmat: ShaderMaterial = p.get("fast_material", null) as ShaderMaterial
		if mat != null:
			checked_mats += 1
			if absf(float(mat.get_shader_parameter("hit_flash_amount")) - 1.0) > 1e-4:
				mats_ok = false
		if fmat != null:
			checked_mats += 1
			if absf(float(fmat.get_shader_parameter("hit_flash_amount")) - 1.0) > 1e-4:
				mats_ok = false
	var start_ok: bool = (
		absf(unit.get_hit_flash_amount() - 1.0) < 1e-4
		and unit.is_in_hitstop()
		and sig_fl1 != sig_idle
		and checked_mats > 0
		and mats_ok
	)
	assert_cb.call(start_ok, "G33-CPU hit_flash/hitstop init failed: amt=%.3f hs=%s mats=%d mats_ok=%s sig=%d/%d" % [
		unit.get_hit_flash_amount(), str(unit.is_in_hitstop()), checked_mats, str(mats_ok), sig_idle, sig_fl1,
	])
	ok = ok and start_ok

	# Step during hitstop: _clip_time stays frozen while flash decays & pose_sig flips
	unit.step_fx_and_hit_state(0.025)
	var clip_mid: float = float(unit.get("_clip_time"))
	var amt_mid: float = unit.get_hit_flash_amount()
	var mid_mats_ok: bool = true
	for pv in parts:
		var p: Dictionary = pv as Dictionary
		var mat: ShaderMaterial = p.get("material", null) as ShaderMaterial
		var fmat: ShaderMaterial = p.get("fast_material", null) as ShaderMaterial
		if mat != null and absf(float(mat.get_shader_parameter("hit_flash_amount")) - amt_mid) > 1e-4:
			mid_mats_ok = false
		if fmat != null and absf(float(fmat.get_shader_parameter("hit_flash_amount")) - amt_mid) > 1e-4:
			mid_mats_ok = false
	var mid_ok: bool = absf(clip_mid - clip_before) < 1e-6 and amt_mid > 0.6 and amt_mid < 0.85 and unit.is_in_hitstop() and mid_mats_ok
	assert_cb.call(mid_ok, "G33-CPU hitstop freeze/decay failed: clip=%.4f/%.4f amt=%.4f hs=%s" % [clip_before, clip_mid, amt_mid, str(unit.is_in_hitstop())])
	ok = ok and mid_ok

	# Exact 0.004 -> 0.0 pose_sig transition check (prevents roundi(0.004*100)==0 freeze bug)
	unit.set("_hit_flash_duration", 1.0)
	unit.set("_hit_flash_timer", 0.004)
	unit.set("_hit_flash_amount", 0.004)
	unit.call("_sync_hit_flash_uniforms")
	var sig_004: int = int(unit.call("_compute_pose_sig"))
	unit.step_fx_and_hit_state(0.01)
	var sig_zero: int = int(unit.call("_compute_pose_sig"))
	var trans_ok: bool = unit.get_hit_flash_amount() == 0.0 and sig_004 != sig_zero
	assert_cb.call(trans_ok, "G33-CPU 0.004 -> 0.0 pose_sig transition failed: amt=%.6f sig=%d/%d" % [unit.get_hit_flash_amount(), sig_004, sig_zero])
	ok = ok and trans_ok

	# Verify both materials reset to 0.0
	var zero_mats_ok: bool = true
	for pv in parts:
		var p: Dictionary = pv as Dictionary
		var mat: ShaderMaterial = p.get("material", null) as ShaderMaterial
		var fmat: ShaderMaterial = p.get("fast_material", null) as ShaderMaterial
		if mat != null and absf(float(mat.get_shader_parameter("hit_flash_amount"))) > 1e-6:
			zero_mats_ok = false
		if fmat != null and absf(float(fmat.get_shader_parameter("hit_flash_amount"))) > 1e-6:
			zero_mats_ok = false
	assert_cb.call(zero_mats_ok, "G33-CPU materials must reset hit_flash_amount to 0.0")
	ok = ok and zero_mats_ok

	unit.free()
	_g33_cpu_hit_ok = ok
	return ok


func _test_cpu_scorch_water_control(assert_cb: Callable) -> bool:
	var ok: bool = true
	var terr := _VoxelTerrainCanvas2D.new()
	var lres: Dictionary = terr.load_vsmap(ARCHIPELAGO_MAP)
	assert_cb.call(bool(lres.get("ok", false)), "G33-CPU failed to load archipelago_straits")
	ok = ok and bool(lres.get("ok", false))

	var water_xy := Vector2.ZERO
	var dry_xy := Vector2(-96.0, -96.0)
	var is_w: bool = bool(terr.call("is_flooded", water_xy.x, water_xy.y))
	var is_d: bool = bool(terr.call("is_flooded", dry_xy.x, dry_xy.y))
	assert_cb.call(is_w and not is_d, "G33-CPU archipelago_straits flooded/dry probe invalid: w=%s d=%s" % [str(is_w), str(is_d)])
	ok = ok and is_w and (not is_d)

	terr.call("clear_tread_marks")
	terr.call("clear_scorch_marks")
	terr.call("stamp_tread_mark", water_xy, 6.0, 0.9, true)
	var wt: int = _sum_tread_in_water(terr)
	var sc_w_ok: bool = bool(terr.call("stamp_scorch_mark", water_xy, 10.0, 0.85))
	var sc_w_sum: int = _sum_scorch_buf(terr)
	var flood_neg_ok: bool = wt == 0 and (not sc_w_ok) and sc_w_sum == 0
	assert_cb.call(flood_neg_ok, "G33-CPU flooded negative control failed: water_treads=%d sc_ok=%s sc_sum=%d" % [wt, str(sc_w_ok), sc_w_sum])
	ok = ok and flood_neg_ok

	# Dry cell with small radius r=4.0 (< 5.66 on cs=8.0) MUST hit nearest-dry-vertex fallback!
	var sc_d_ok: bool = bool(terr.call("stamp_scorch_mark", dry_xy, 4.0, 0.85))
	var sc_d_sum: int = _sum_scorch_buf(terr)
	var dry_ok: bool = sc_d_ok and sc_d_sum > 0
	assert_cb.call(dry_ok, "G33-CPU dry small-radius scorch (r=4.0) failed: sc_ok=%s sc_sum=%d" % [str(sc_d_ok), sc_d_sum])
	ok = ok and dry_ok

	terr.call("clear_scorch_marks")
	assert_cb.call(_sum_scorch_buf(terr) == 0, "G33-CPU clear_scorch_marks must zero _scorch_buf")
	ok = ok and (_sum_scorch_buf(terr) == 0)

	terr.free()
	_g33_cpu_scorch_ok = ok
	return ok


func _test_cpu_camera_kick(assert_cb: Callable) -> bool:
	var ok: bool = true
	var rig: Camera2D = _CameraRigScript.new() as Camera2D
	for ps in [1.0, 2.0, 3.0]:
		rig.set_camera_state(Vector2(17.5, -9.25), 25.0, 42.0, ps)
		var c0: Vector2 = rig.get("center_vs") as Vector2
		rig.call("add_trauma_kick", Vector2(0.8, 0.6), 7.5, 0.16)
		var off1: Vector2 = rig.offset
		var snap_ok: bool = (
			off1.length() > 0.0
			and absf(off1.x - roundf(off1.x / ps) * ps) < 1e-4
			and absf(off1.y - roundf(off1.y / ps) * ps) < 1e-4
			and (rig.get("center_vs") as Vector2).is_equal_approx(c0)
		)
		assert_cb.call(snap_ok, "G33-CPU camera kick ps=%.0f snap failed: off=%s c=%s/%s" % [ps, str(off1), str(rig.get("center_vs")), str(c0)])
		ok = ok and snap_ok

		for _i in range(6):
			rig.call("step_trauma", 0.05)
		var off_end: Vector2 = rig.offset
		var settle_ok: bool = (
			off_end == Vector2.ZERO
			and (rig.call("get_kick_offset_px") as Vector2) == Vector2.ZERO
			and (rig.get("center_vs") as Vector2).is_equal_approx(c0)
		)
		assert_cb.call(settle_ok, "G33-CPU camera kick ps=%.0f did not settle cleanly: off=%s" % [ps, str(off_end)])
		ok = ok and settle_ok

	rig.free()
	_g33_cpu_cam_ok = ok
	return ok


func _test_cpu_template_playtest(assert_cb: Callable, root_node: Node) -> bool:
	var ok: bool = true
	var packed: Resource = ResourceLoader.load(TEMPLATE_SCENE, "", ResourceLoader.CACHE_MODE_IGNORE)
	assert_cb.call(packed is PackedScene, "G33-CPU failed to load Game2DStarterScene.tscn")
	if not (packed is PackedScene):
		_g33_cpu_tpl_ok = false
		return false
	var sc: Node = (packed as PackedScene).instantiate()
	sc.set("quicksave_path", TEMP_ROOT.path_join("g33_qs.vst2d.json"))
	root_node.add_child(sc)
	var need_manual_exit: bool = false
	if not sc.is_inside_tree():
		need_manual_exit = true
		sc.call("_ready")

	# 1. Recursive primitive-only audit before JSON.stringify
	var st0: Dictionary = sc.call("get_test_state") as Dictionary
	var prim_errs: Array[String] = []
	_check_json_primitives_only(st0, "root", prim_errs)
	assert_cb.call(prim_errs.is_empty(), "G33-CPU get_test_state non-primitive entries: %s" % str(prim_errs))
	var js0: String = JSON.stringify(st0)
	var parsed0: Variant = JSON.parse_string(js0)
	var p0_ok: bool = (
		prim_errs.is_empty()
		and parsed0 is Dictionary
		and str((parsed0 as Dictionary).get("schema", "")) == "vsplaytest/1"
		and int((parsed0 as Dictionary).get("unit_count", -1)) == 5
		and typeof((((parsed0 as Dictionary)["units"] as Array)[0] as Dictionary)["pos_xy"]) == TYPE_ARRAY
	)
	assert_cb.call(p0_ok, "G33-CPU vsplaytest/1 JSON round-trip failed")
	ok = ok and p0_ok

	# 2. patrol_0 safe speed on archipelago_straits
	var arch_ok: bool = bool(sc.call("load_map", "archipelago_straits"))
	assert_cb.call(arch_ok, "G33-CPU template failed to load archipelago_straits")
	var patrol_res: Dictionary = sc.call("spawn_water_patrol_craft") as Dictionary
	var st_pat: Dictionary = sc.call("get_test_state") as Dictionary
	var pat_errs: Array[String] = []
	_check_json_primitives_only(st_pat, "patrol", pat_errs)
	var found_patrol: bool = false
	var pat_spd: float = -1.0
	for u_v in (st_pat.get("units", []) as Array):
		var u: Dictionary = u_v as Dictionary
		if str(u.get("id", "")) == "patrol_0":
			found_patrol = true
			pat_spd = float(u.get("speed", -1.0))
	var pat_ok: bool = arch_ok and bool(patrol_res.get("ok", false)) and pat_errs.is_empty() and found_patrol and is_finite(pat_spd) and pat_spd >= 0.0
	assert_cb.call(pat_ok, "G33-CPU patrol_0 safe speed failed: found=%s spd=%.3f errs=%s" % [str(found_patrol), pat_spd, str(pat_errs)])
	ok = ok and pat_ok

	# Switch back to skirmish_valley for deterministic playtest scenarios
	assert_cb.call(bool(sc.call("load_map", "skirmish_valley")), "G33-CPU failed to reload skirmish_valley")
	var first_uid: String = str((((sc.call("get_test_state") as Dictionary)["units"] as Array)[0] as Dictionary)["id"])

	# 3. Headless play_vfx stepping via step_simulation() (wrapper dict per X3 contract!)
	var app_vfx: Dictionary = sc.call("apply_test_state", {
		"play_vfx": {"preset_or_spec": "armor_hit_spark", "unit_id": first_uid},
	}) as Dictionary
	var fx_on: int = int(((app_vfx.get("state", {}) as Dictionary).get("active_fx_total", 0)))
	for _i in range(40):
		sc.call("step_simulation", 0.05, true)
	var fx_off: int = int(((sc.call("get_test_state") as Dictionary).get("active_fx_total", -1)))
	var step_ok: bool = bool(app_vfx.get("ok", false)) and fx_on > 0 and fx_off == 0
	assert_cb.call(step_ok, "G33-CPU headless play_vfx stepping failed: on=%d off=%d" % [fx_on, fx_off])
	ok = ok and step_ok

	# 4. All 4 verdict cases + eq string/bool (no bool/int conflation) + missing_path negative control
	var sc_pass: Dictionary = sc.call("run_playtest_scenario", {
		"setup": {"map_name": "skirmish_valley", "flags": {"fow": true}},
		"actions": {"steps": 1, "step_dt": 0.016},
		"assertions": [
			{"path": "map_name", "op": "eq", "value": "skirmish_valley"},
			{"path": "flags.fow", "op": "eq", "value": true},
			{"path": "unit_count", "op": "gte", "value": 5},
		],
	}) as Dictionary
	assert_cb.call(str(sc_pass.get("verdict", "")) == "pass", "G33-CPU expected verdict=='pass', got %s" % str(sc_pass.get("verdict", "")))
	ok = ok and str(sc_pass.get("verdict", "")) == "pass"

	var sc_bool_int: Dictionary = sc.call("run_playtest_scenario", {
		"setup": {"flags": {"fow": true}},
		"assertions": [
			{"path": "flags.fow", "op": "eq", "value": 1},
		],
	}) as Dictionary
	assert_cb.call(str(sc_bool_int.get("verdict", "")) == "fail", "G33-CPU bool/int eq must NOT conflate true == 1")
	ok = ok and str(sc_bool_int.get("verdict", "")) == "fail"

	var sc_miss: Dictionary = sc.call("run_playtest_scenario", {
		"assertions": [
			{"path": "units.nonexistent_99.pos_xy", "op": "delta_dist_gte", "value": 1.0},
		],
	}) as Dictionary
	var miss_reason: String = ""
	var miss_checks: Array = sc_miss.get("checks", []) as Array
	if not miss_checks.is_empty():
		miss_reason = str((miss_checks[0] as Dictionary).get("reason", ""))
	var miss_ok: bool = str(sc_miss.get("verdict", "")) == "fail" and miss_reason == "missing_path"
	assert_cb.call(miss_ok, "G33-CPU missing_path negative control failed: verdict=%s reason=%s" % [str(sc_miss.get("verdict", "")), miss_reason])
	ok = ok and miss_ok

	var sc_rev_flag: Dictionary = sc.call("run_playtest_scenario", {
		"visual_review_required": true,
		"assertions": [
			{"path": "unit_count", "op": "eq", "value": 5},
		],
	}) as Dictionary
	assert_cb.call(str(sc_rev_flag.get("verdict", "")) == "needs_review", "G33-CPU visual_review_required must yield needs_review")
	ok = ok and str(sc_rev_flag.get("verdict", "")) == "needs_review"

	var sc_rev_deg: Dictionary = sc.call("run_playtest_scenario", {
		"actions": {
			"play_vfx": {
				"unit_id": first_uid,
				"spec": {
					"schema": "vsvfx/1",
					"role": "hit_spark",
					"palette_id": "unknown_deg_pal",
					"nodes": [{
						"id": "d0",
						"kind": "burst",
						"count": 3,
						"ramp": ["#ffaa00", "#ff4400"],
						"envelope": {"start_s": 0.0, "appear_s": 0.05, "climax_s": 0.1, "sustain_s": 0.2, "dissipate_s": 0.3},
					}],
				},
			},
		},
		"assertions": [
			{"path": "unit_count", "op": "eq", "value": 5},
		],
	}) as Dictionary
	assert_cb.call(str(sc_rev_deg.get("verdict", "")) == "needs_review", "G33-CPU degraded_vfx must yield needs_review, got %s" % str(sc_rev_deg.get("verdict", "")))
	ok = ok and str(sc_rev_deg.get("verdict", "")) == "needs_review"

	var sc_prec: Dictionary = sc.call("run_playtest_scenario", {
		"visual_review_required": true,
		"assertions": [
			{"path": "unit_count", "op": "eq", "value": 999},
		],
	}) as Dictionary
	assert_cb.call(str(sc_prec.get("verdict", "")) == "fail", "G33-CPU fail + visual_review_required MUST remain 'fail', got %s" % str(sc_prec.get("verdict", "")))
	ok = ok and str(sc_prec.get("verdict", "")) == "fail"

	# 5. [K] VFX preset cycle (5 presets + wrap)
	var seen_presets: Array[String] = []
	for _ki in range(5):
		var kr: Dictionary = sc.call("trigger_vfx_preset_cycle") as Dictionary
		var pn: String = str(kr.get("preset", ""))
		if not pn.is_empty() and not seen_presets.has(pn):
			seen_presets.append(pn)
	var kr_wrap: Dictionary = sc.call("trigger_vfx_preset_cycle") as Dictionary
	var cycle_ok: bool = seen_presets.size() == 5 and str(kr_wrap.get("preset", "")) == seen_presets[0]
	assert_cb.call(cycle_ok, "G33-CPU [K] preset cycle failed: seen=%s wrap=%s" % [str(seen_presets), str(kr_wrap.get("preset", ""))])
	ok = ok and cycle_ok

	# 6. quickload() & load_map() FX / camera kick cleanup
	var qs_path: String = TEMP_ROOT.path_join("g33_qs.json")
	var qs_res: Dictionary = sc.call("quicksave", qs_path) as Dictionary
	var cam_rig: Node = sc.get("_camera_rig") as Node
	if cam_rig != null:
		cam_rig.call("add_trauma_kick", Vector2.RIGHT, 8.0, 0.25)
	sc.call("trigger_vfx_preset_cycle")
	var st_dirty: Dictionary = sc.call("get_test_state") as Dictionary
	var ql_res: Dictionary = sc.call("quickload", qs_path) as Dictionary
	var st_ql: Dictionary = sc.call("get_test_state") as Dictionary
	var ql_kick: Array = ((st_ql.get("camera", {}) as Dictionary).get("kick_offset_px", [99, 99])) as Array
	var ql_ok: bool = (
		bool(qs_res.get("ok", false))
		and bool(ql_res.get("ok", false))
		and int(st_dirty.get("active_fx_total", 0)) > 0
		and int(st_ql.get("active_fx_total", -1)) == 0
		and float(ql_kick[0]) == 0.0 and float(ql_kick[1]) == 0.0
	)
	assert_cb.call(ql_ok, "G33-CPU quickload FX/kick cleanup failed: dirty_fx=%s ql_fx=%s ql_kick=%s" % [
		str(st_dirty.get("active_fx_total", -1)), str(st_ql.get("active_fx_total", -1)), str(ql_kick),
	])
	ok = ok and ql_ok

	if cam_rig != null:
		cam_rig.call("add_trauma_kick", Vector2.LEFT, 8.0, 0.25)
	sc.call("trigger_vfx_preset_cycle")
	assert_cb.call(bool(sc.call("load_map", "skirmish_valley")), "G33-CPU load_map cleanup call failed")
	var st_lm: Dictionary = sc.call("get_test_state") as Dictionary
	var lm_kick: Array = ((st_lm.get("camera", {}) as Dictionary).get("kick_offset_px", [99, 99])) as Array
	var lm_ok: bool = int(st_lm.get("active_fx_total", -1)) == 0 and float(lm_kick[0]) == 0.0 and float(lm_kick[1]) == 0.0
	assert_cb.call(lm_ok, "G33-CPU load_map FX/kick cleanup failed: lm_fx=%s lm_kick=%s" % [str(st_lm.get("active_fx_total", -1)), str(lm_kick)])
	ok = ok and lm_ok

	if need_manual_exit:
		sc.call("_exit_tree")
	_free_sync(sc)
	_g33_cpu_tpl_ok = ok
	return ok


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G33-VK-V167
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_sa_combo_idx = 0
	_vk_sa_stage = 0
	_vk_captured_lights.clear()
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_vk_prev_clear_color = ProjectSettings.get_setting("rendering/environment/defaults/default_clear_color", Color(0.3, 0.3, 0.3, 1.0))

	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)
	_solid_manifest = _write_solid_block_fixture(TEMP_ROOT)

	_vk_vp = SubViewport.new()
	_vk_vp.name = "G33VulkanVP"
	_vk_vp.size = Vector2i(VP_W, VP_H)
	_vk_vp.disable_3d = true
	_vk_vp.transparent_bg = false
	_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vk_vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	_root_node.add_child(_vk_vp)

	_vk_cam = _CameraRigScript.new() as Camera2D
	_vk_cam.position = Vector2.ZERO
	_vk_cam.offset = Vector2.ZERO
	_vk_cam.enabled = true
	_vk_vp.add_child(_vk_cam)

	_vk_bg = ColorRect.new()
	_vk_bg.color = Color(0.08, 0.16, 0.24, 1.0)
	_vk_bg.position = Vector2(-VP_W, -VP_H)
	_vk_bg.size = Vector2(VP_W * 2, VP_H * 2)
	_vk_bg.z_index = -10
	_vk_bg.visible = true
	_vk_vp.add_child(_vk_bg)

	_vk_terr = _VoxelTerrainCanvas2D.new()
	_vk_terr.name = "G33Terrain"
	_vk_terr.z_index = -2
	_vk_terr.visible = false
	_vk_vp.add_child(_vk_terr)
	_vk_terr.load_vsmap_dict(_build_flat_meadow_map())
	_vk_terr.set("animate_water", false)
	_vk_terr.set("animate_air_field", false)
	_vk_terr.set("water_enhanced", false)
	_vk_terr.set("grass_enhanced", false)
	_vk_terr.set_fow_enabled(false)
	_vk_terr.clear_point_lights()
	_vk_terr.clear_air_field()
	_vk_cam.call("setup", _vk_terr)

	_vk_sa_unit = _SpriteStack2D.new()
	_vk_sa_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_sa_unit.use_shared_outline_batch = false
	_vk_sa_unit.shadow_mode = 2
	_vk_sa_unit.auto_animate = false
	_vk_sa_unit.pixel_scale = 2.0
	_vk_sa_unit.yaw_deg = 0.0
	_vk_sa_unit.pitch_deg = 40.0
	_vk_sa_unit.water_reflection_enabled = false
	_vk_sa_unit.water_reflection_alpha = 0.85
	_vk_sa_unit.water_reflection_ripple_px = 0.0
	_vk_sa_unit.water_level_z = 0.0
	_vk_sa_unit.position = Vector2.ZERO
	_vk_sa_unit.visible = true
	_vk_vp.add_child(_vk_sa_unit)
	_vk_sa_unit.load_manifest(_solid_manifest)

	_vk_batch = _SpriteStackBatch2D.new()
	_vk_batch.y_band_height = 0
	_vk_batch.outline_mode = 2
	_vk_batch.visible = false
	_vk_vp.add_child(_vk_batch)

	_vk_bat_u0 = _SpriteStack2D.new()
	_vk_bat_u0.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_bat_u0.use_shared_outline_batch = true
	_vk_bat_u0.shadow_mode = 0
	_vk_bat_u0.auto_animate = false
	_vk_bat_u0.pixel_scale = 2.0
	_vk_bat_u0.yaw_deg = 0.0
	_vk_bat_u0.pitch_deg = 40.0
	_vk_bat_u0.sun_az_deg = 225.0
	_vk_bat_u0.sun_elev_deg = 32.0
	_vk_batch.add_child(_vk_bat_u0)
	_vk_bat_u0.load_manifest(_solid_manifest)

	_vk_bat_u1 = _SpriteStack2D.new()
	_vk_bat_u1.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_bat_u1.use_shared_outline_batch = true
	_vk_bat_u1.shadow_mode = 0
	_vk_bat_u1.auto_animate = false
	_vk_bat_u1.pixel_scale = 2.0
	_vk_bat_u1.yaw_deg = 0.0
	_vk_bat_u1.pitch_deg = 40.0
	_vk_bat_u1.sun_az_deg = 225.0
	_vk_bat_u1.sun_elev_deg = 32.0
	_vk_batch.add_child(_vk_bat_u1)
	_vk_bat_u1.load_manifest(TANK_MANIFEST)

	_vk_leg_unit = _SpriteStack2D.new()
	_vk_leg_unit.render_mode = _SpriteStack2D.RenderMode.LEGACY_PER_SLICE
	_vk_leg_unit.use_shared_outline_batch = false
	_vk_leg_unit.outline_mode = 1
	_vk_leg_unit.shadow_mode = 0
	_vk_leg_unit.auto_animate = false
	_vk_leg_unit.pixel_scale = 2.0
	_vk_leg_unit.yaw_deg = 0.0
	_vk_leg_unit.pitch_deg = 40.0
	_vk_leg_unit.sun_az_deg = 225.0
	_vk_leg_unit.sun_elev_deg = 32.0
	_vk_leg_unit.visible = false
	_vk_vp.add_child(_vk_leg_unit)
	_vk_leg_unit.load_manifest(_solid_manifest)


func _capture_vp() -> Image:
	return _vk_vp.get_texture().get_image()


func _on_vk_light(world_xy: Vector2, world_z: float, col: Color, radius_vox: float, intensity: float, _duration_s: float) -> void:
	_vk_captured_lights.append({
		"pos_vs": [world_xy.x, world_xy.y, world_z],
		"radius_vox": radius_vox,
		"color": [clampf(col.r, 0.0, 1.0), clampf(col.g, 0.0, 1.0), clampf(col.b, 0.0, 1.0)],
		"intensity": intensity,
	})


func _measure_sa_combo(assert_cb: Callable, om: int, z_idx: int) -> bool:
	var c := Vector2i(VP_W / 2, VP_H / 2)
	var center_roi := Rect2i(c.x - 10, c.y - 16, 20, 14)
	var outer_roi := Rect2i(c.x - 120, c.y - 90, 240, 180)
	var refl_mask_pts: Array[Vector2i] = []
	for y in range(c.y - 60, c.y + 80):
		for x in range(c.x - 80, c.x + 80):
			var ca: Color = _img_sa_refl.get_pixel(x, y)
			var cb: Color = _img_sa_norefl.get_pixel(x, y)
			if maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b))) > 0.025:
				refl_mask_pts.append(Vector2i(x, y))

	var center_under_diff: int = _count_diff_pixels(_img_sa_under_refl, _img_sa_refl, center_roi, 0.02)
	# Exclude unit body center rect so only outer ground ring annulus is counted
	var annulus_diff: int = 0
	var unit_body_excl := Rect2i(c.x - 32, c.y - 44, 64, 64)
	for y in range(outer_roi.position.y, outer_roi.end.y):
		for x in range(outer_roi.position.x, outer_roi.end.x):
			if unit_body_excl.has_point(Vector2i(x, y)):
				continue
			var ca: Color = _img_sa_under_refl.get_pixel(x, y)
			var cb: Color = _img_sa_refl.get_pixel(x, y)
			if maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b))) > 0.025:
				annulus_diff += 1

	# refl_over_fx: where ground FX drew when reflection is OFF, reflection MUST NOT overwrite it when ON
	var refl_over_fx: int = 0
	for y in range(outer_roi.position.y, outer_roi.end.y):
		for x in range(outer_roi.position.x, outer_roi.end.x):
			var f_off: Color = _img_sa_under_norefl.get_pixel(x, y)
			var b_off: Color = _img_sa_norefl.get_pixel(x, y)
			var is_fx_px: bool = maxf(absf(f_off.r - b_off.r), maxf(absf(f_off.g - b_off.g), absf(f_off.b - b_off.b))) > 0.05
			if not is_fx_px:
				continue
			var f_on: Color = _img_sa_under_refl.get_pixel(x, y)
			if maxf(absf(f_on.r - f_off.r), maxf(absf(f_on.g - f_off.g), absf(f_on.b - f_off.b))) > 0.03:
				refl_over_fx += 1

	var center_over_diff: int = _count_diff_pixels(_img_sa_over, _img_sa_refl, center_roi, 0.025)
	var clr_diff: int = _count_diff_pixels(_img_sa_clr, _img_sa_refl, Rect2i(0, 0, VP_W, VP_H), 0.01)

	_g33_vk_sa_max_center_under = maxi(_g33_vk_sa_max_center_under, center_under_diff)
	_g33_vk_sa_min_annulus = mini(_g33_vk_sa_min_annulus, annulus_diff)
	_g33_vk_sa_max_refl_over_fx = maxi(_g33_vk_sa_max_refl_over_fx, refl_over_fx)
	_g33_vk_sa_min_over = mini(_g33_vk_sa_min_over, center_over_diff)
	_g33_vk_sa_max_clr = maxi(_g33_vk_sa_max_clr, clr_diff)

	var ok: bool = (
		center_under_diff == 0
		and refl_over_fx == 0
		and annulus_diff > 80
		and center_over_diff > 40
		and clr_diff == 0
	)
	assert_cb.call(ok, "G33-VK SA om=%d z=%d failed: center_under=%d refl_over_fx=%d annulus=%d over=%d clr=%d (refl_px=%d)" % [
		om, z_idx, center_under_diff, refl_over_fx, annulus_diff, center_over_diff, clr_diff, refl_mask_pts.size(),
	])
	return ok


func _measure_hit_flash_roi(img_terr: Image, img_nosh: Image, img_base: Image, img_on: Image, img_post: Image, unit_center: Vector2i, label: String, assert_cb: Callable) -> Dictionary:
	var roi := Rect2i(unit_center.x - 90, unit_center.y - 90, 180, 180)
	var d_base_sum: float = 0.0
	var d_on_sum: float = 0.0
	var l_base_sum: float = 0.0
	var l_on_sum: float = 0.0
	var body_px: int = 0
	var sh_px: int = 0
	var sh_diff: int = 0
	var tgt_col := FLASH_RGB
	for y in range(maxi(0, roi.position.y), mini(VP_H, roi.end.y)):
		for x in range(maxi(0, roi.position.x), mini(VP_W, roi.end.x)):
			var ct: Color = img_terr.get_pixel(x, y)
			var cns: Color = img_nosh.get_pixel(x, y)
			var cb: Color = img_base.get_pixel(x, y)
			var co: Color = img_on.get_pixel(x, y)
			var is_body: bool = maxf(absf(cns.r - ct.r), maxf(absf(cns.g - ct.g), absf(cns.b - ct.b))) > 0.04
			if is_body:
				# Exclude 1px outline dark edge pixels so silhouette flash metric measures lit solid fill
				if _luma(cns) > 0.14:
					d_base_sum += _rgb_dist(cb, tgt_col)
					d_on_sum += _rgb_dist(co, tgt_col)
					l_base_sum += _luma(cb)
					l_on_sum += _luma(co)
					body_px += 1
			else:
				var is_sh: bool = maxf(absf(cb.r - cns.r), maxf(absf(cb.g - cns.g), absf(cb.b - cns.b))) > 0.03
				if is_sh:
					sh_px += 1
					if maxf(absf(co.r - cb.r), maxf(absf(co.g - cb.g), absf(co.b - cb.b))) > 0.02:
						sh_diff += 1
	var dist_ratio: float = (d_on_sum / maxf(1e-4, d_base_sum)) if body_px > 0 else 99.0
	var luma_jump: float = ((l_on_sum - l_base_sum) / maxf(1.0, float(body_px))) if body_px > 0 else -99.0
	var post_diff: int = _count_diff_pixels(img_post, img_base, roi, 0.015)
	var ok: bool = (
		body_px >= 60
		and sh_px >= 10
		and dist_ratio < 0.35
		and luma_jump > 0.25
		and sh_diff == 0
		and post_diff == 0
	)
	assert_cb.call(ok, "G33-VK hit_flash[%s] failed: body=%d sh=%d ratio=%.3f luma_jump=%.3f sh_diff=%d post_diff=%d" % [
		label, body_px, sh_px, dist_ratio, luma_jump, sh_diff, post_diff,
	])
	return {"ok": ok, "dist_ratio": dist_ratio, "luma_jump": luma_jump, "sh_diff": sh_diff, "post_diff": post_diff}


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	# Phase 1: Standalone dual-layer sweep (om=0/1 x z=-1/0/+2) with water reflection
	if _vk_sa_combo_idx < _SA_COMBOS.size():
		if _vk_tick < 2:
			return false
		var combo: Dictionary = _SA_COMBOS[_vk_sa_combo_idx]
		var om: int = int(combo["om"])
		var z_idx: int = int(combo["z"])
		if _vk_sa_stage == 0:
			_vk_sa_unit.clear_fx()
			_vk_sa_unit.outline_mode = om
			_vk_sa_unit.z_index = z_idx
			_vk_sa_unit.water_reflection_enabled = false
			_vk_sa_stage = 1
			_vk_tick = 0
			return false
		elif _vk_sa_stage == 1:
			_img_sa_norefl = _capture_vp()
			_vk_sa_unit.water_reflection_enabled = true
			_vk_sa_stage = 2
			_vk_tick = 0
			return false
		elif _vk_sa_stage == 2:
			_img_sa_refl = _capture_vp()
			_vk_sa_unit.play_vfx_tree(_make_ground_ring_and_flash_spec(), Vector2.ZERO, null, null, 0.0, Callable(), null, false)
			_vk_sa_unit.step_fx_and_hit_state(0.95)
			_vk_sa_unit.set_process(false)
			_vk_sa_stage = 3
			_vk_tick = 0
			return false
		elif _vk_sa_stage == 3:
			_img_sa_under_refl = _capture_vp()
			_vk_sa_unit.water_reflection_enabled = false
			_vk_sa_unit.set_process(false)
			_vk_sa_stage = 4
			_vk_tick = 0
			return false
		elif _vk_sa_stage == 4:
			_img_sa_under_norefl = _capture_vp()
			_vk_sa_unit.clear_fx()
			_vk_sa_unit.water_reflection_enabled = true
			_vk_sa_unit.play_vfx_tree(_make_over_flash_spec(), Vector2.ZERO, null, null, 0.0, Callable(), null, false)
			_vk_sa_unit.step_fx_and_hit_state(0.15)
			_vk_sa_unit.set_process(false)
			_vk_sa_stage = 5
			_vk_tick = 0
			return false
		elif _vk_sa_stage == 5:
			_img_sa_over = _capture_vp()
			_vk_sa_unit.clear_fx()
			_vk_sa_stage = 6
			_vk_tick = 0
			return false
		elif _vk_sa_stage == 6:
			_img_sa_clr = _capture_vp()
			var ok_c: bool = _measure_sa_combo(assert_cb, om, z_idx)
			if _vk_sa_combo_idx == 0:
				_g33_vk_sa_combos_ok = ok_c
			else:
				_g33_vk_sa_combos_ok = _g33_vk_sa_combos_ok and ok_c
			_vk_sa_combo_idx += 1
			_vk_sa_stage = 0
			_vk_tick = 0
			return false

	# Transition from Phase 1 to Phase 2 (Batched over VoxelTerrainCanvas2D + FoW)
	if _vk_tick == 1:
		_vk_sa_unit.clear_fx()
		_vk_sa_unit.visible = false
		_vk_bg.visible = false
		_vk_terr.visible = true
		_vk_terr.set_fow_enabled(false)
		_vk_cam.call("set_camera_state", Vector2.ZERO, 0.0, 40.0, 2.0)
		var bind_d: Dictionary = _vk_terr.get_terrain_shader_binding()
		_vk_bat_u0.set_terrain_binding(bind_d)
		_vk_bat_u1.set_terrain_binding(bind_d)
		_vk_bat_u0.set_unit_world_pos(Vector3(0.0, 0.0, 8.0))
		_vk_bat_u1.set_unit_world_pos(Vector3(140.0, 0.0, 8.0))
		_vk_bat_u0.position = _vk_terr.call("world_to_canvas_pos", Vector3(0.0, 0.0, 8.0)) as Vector2
		_vk_bat_u1.position = _vk_terr.call("world_to_canvas_pos", Vector3(140.0, 0.0, 8.0)) as Vector2
		_vk_bat_u0.shadow_mode = 0
		_vk_bat_u1.shadow_mode = 0
		_vk_batch.visible = true
		return false
	if _vk_tick == 3:
		_img_bat_base = _capture_vp()
		_vk_bat_u0.play_vfx_tree(_make_ground_ring_and_flash_spec(), Vector2.ZERO, _vk_terr, null, 0.0, Callable(), null, false)
		_vk_bat_u0.step_fx_and_hit_state(0.95)
		_vk_bat_u0.set_process(false)
		return false
	if _vk_tick == 5:
		_img_bat_under = _capture_vp()
		_vk_bat_u0.clear_fx()
		_vk_bat_u0.play_vfx_tree(_make_over_flash_spec(), Vector2.ZERO, _vk_terr, null, 0.0, Callable(), null, false)
		_vk_bat_u0.step_fx_and_hit_state(0.15)
		_vk_bat_u0.set_process(false)
		return false
	if _vk_tick == 7:
		_img_bat_over = _capture_vp()
		_vk_bat_u0.clear_fx()
		return false
	if _vk_tick == 9:
		_img_bat_clr = _capture_vp()
		_vk_terr.set_fow_enabled(true)
		_vk_terr.call("reveal_fow_circle", Vector2(140.0, 0.0), 40.0, 255)
		return false
	if _vk_tick == 11:
		_img_bat_fow_base = _capture_vp()
		var fow_res: Dictionary = _vk_bat_u0.play_vfx_tree(_make_over_flash_spec(), Vector2.ZERO, _vk_terr, null, 0.0, Callable(), null, false)
		assert_cb.call(bool(fow_res.get("skipped_fow", false)), "G33-VK FoW fow=0 must set skipped_fow==true")
		return false
	if _vk_tick == 13:
		_img_bat_fow_fx = _capture_vp()
		var u0_px: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0))
		var center_roi := Rect2i(u0_px.x - 10, u0_px.y - 16, 20, 14)
		var outer_roi := Rect2i(u0_px.x - 120, u0_px.y - 90, 240, 180)
		var excl_roi := Rect2i(u0_px.x - 32, u0_px.y - 44, 64, 64)
		_g33_vk_bat_center_under = _count_diff_pixels(_img_bat_under, _img_bat_base, center_roi, 0.02)
		var ann: int = 0
		for y in range(outer_roi.position.y, outer_roi.end.y):
			for x in range(outer_roi.position.x, outer_roi.end.x):
				if excl_roi.has_point(Vector2i(x, y)):
					continue
				var ca: Color = _img_bat_under.get_pixel(x, y)
				var cb: Color = _img_bat_base.get_pixel(x, y)
				if maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b))) > 0.025:
					ann += 1
		_g33_vk_bat_annulus = ann
		_g33_vk_bat_over = _count_diff_pixels(_img_bat_over, _img_bat_base, center_roi, 0.025)
		_g33_vk_bat_fow_diff = _count_diff_pixels(_img_bat_fow_fx, _img_bat_fow_base, Rect2i(0, 0, VP_W, VP_H), 0.015)
		_g33_vk_bat_clr = _count_diff_pixels(_img_bat_clr, _img_bat_base, Rect2i(0, 0, VP_W, VP_H), 0.01)
		assert_cb.call(_g33_vk_bat_center_under == 0, "G33-VK batched center_under_diff=%d != 0" % _g33_vk_bat_center_under)
		assert_cb.call(_g33_vk_bat_annulus > 80, "G33-VK batched ring_annulus_under_diff=%d <= 80" % _g33_vk_bat_annulus)
		assert_cb.call(_g33_vk_bat_over > 40, "G33-VK batched center_over_diff=%d <= 40" % _g33_vk_bat_over)
		assert_cb.call(_g33_vk_bat_fow_diff == 0, "G33-VK batched FoW suppression diff=%d != 0" % _g33_vk_bat_fow_diff)
		assert_cb.call(_g33_vk_bat_clr == 0, "G33-VK batched clear_fx diff=%d != 0" % _g33_vk_bat_clr)

		# Phase 3a: 2-frame hit_flash during hitstop (SINGLE_QUAD_FAST + 2nd batched unit)
		_vk_terr.set_fow_enabled(false)
		_vk_batch.visible = false
		return false
	if _vk_tick == 15:
		_img_hf_terr = _capture_vp()
		_vk_batch.visible = true
		_vk_bat_u0.shadow_mode = 2
		return false
	if _vk_tick == 17:
		_img_hf_fast_nosh = _capture_vp()
		_vk_bat_u0.shadow_mode = 0
		return false
	if _vk_tick == 19:
		_img_hf_fast_base = _capture_vp()
		_vk_bat_u0.set("_clip_time", 0.33)
		_hf_fast_clip_t0 = float(_vk_bat_u0.get("_clip_time"))
		_vk_bat_u0.trigger_hit_flash(0.50, FLASH_RGB)
		_vk_bat_u0.trigger_hitstop(0.50)
		_vk_bat_u0.set_process(false)
		return false
	if _vk_tick == 21:
		_img_hf_fast_on = _capture_vp()
		_hf_fast_clip_t1 = float(_vk_bat_u0.get("_clip_time"))
		_g33_vk_hf_fast_frozen = absf(_hf_fast_clip_t1 - _hf_fast_clip_t0) < 1e-6 and _vk_bat_u0.is_in_hitstop()
		assert_cb.call(_g33_vk_hf_fast_frozen, "G33-VK FAST _clip_time must stay frozen during hitstop")
		_vk_bat_u0.step_fx_and_hit_state(0.60)
		return false
	if _vk_tick == 23:
		_img_hf_fast_post = _capture_vp()
		var u0_px: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0))
		var u1_px: Vector2i = _world_to_vp_px(_vk_terr, Vector3(140.0, 0.0, 8.0))
		var fast_m: Dictionary = _measure_hit_flash_roi(_img_hf_terr, _img_hf_fast_nosh, _img_hf_fast_base, _img_hf_fast_on, _img_hf_fast_post, u0_px, "FAST", assert_cb)
		_g33_vk_hf_fast_dist_ratio = float(fast_m["dist_ratio"])
		_g33_vk_hf_fast_luma_jump = float(fast_m["luma_jump"])
		_g33_vk_hf_fast_shadow_diff = int(fast_m["sh_diff"])
		_g33_vk_hf_fast_post_diff = int(fast_m["post_diff"])
		_g33_vk_hf_fast_other_diff = _count_diff_pixels(_img_hf_fast_on, _img_hf_fast_base, Rect2i(u1_px.x - 80, u1_px.y - 80, 160, 160), 0.02)
		assert_cb.call(_g33_vk_hf_fast_other_diff == 0, "G33-VK FAST 2nd batched unit bleed=%d != 0" % _g33_vk_hf_fast_other_diff)

		# Phase 3b: 2-frame hit_flash during hitstop (LEGACY_PER_SLICE)
		_vk_batch.visible = false
		_vk_leg_unit.set_terrain_binding(_vk_terr.get_terrain_shader_binding())
		_vk_leg_unit.set_unit_world_pos(Vector3(0.0, 0.0, 8.0))
		_vk_leg_unit.position = _vk_terr.call("world_to_canvas_pos", Vector3(0.0, 0.0, 8.0)) as Vector2
		_vk_leg_unit.shadow_mode = 2
		_vk_leg_unit.visible = true
		return false
	if _vk_tick == 25:
		_img_hf_leg_nosh = _capture_vp()
		_vk_leg_unit.shadow_mode = 0
		return false
	if _vk_tick == 27:
		_img_hf_leg_base = _capture_vp()
		_vk_leg_unit.set("_clip_time", 0.44)
		_hf_leg_clip_t0 = float(_vk_leg_unit.get("_clip_time"))
		_vk_leg_unit.trigger_hit_flash(0.50, FLASH_RGB)
		_vk_leg_unit.trigger_hitstop(0.50)
		_vk_leg_unit.set_process(false)
		return false
	if _vk_tick == 29:
		_img_hf_leg_on = _capture_vp()
		_hf_leg_clip_t1 = float(_vk_leg_unit.get("_clip_time"))
		_g33_vk_hf_leg_frozen = absf(_hf_leg_clip_t1 - _hf_leg_clip_t0) < 1e-6 and _vk_leg_unit.is_in_hitstop()
		assert_cb.call(_g33_vk_hf_leg_frozen, "G33-VK LEGACY _clip_time must stay frozen during hitstop")
		_vk_leg_unit.step_fx_and_hit_state(0.60)
		return false
	if _vk_tick == 31:
		_img_hf_leg_post = _capture_vp()
		var u0_px_l: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0))
		var leg_m: Dictionary = _measure_hit_flash_roi(_img_hf_terr, _img_hf_leg_nosh, _img_hf_leg_base, _img_hf_leg_on, _img_hf_leg_post, u0_px_l, "LEGACY", assert_cb)
		_g33_vk_hf_leg_dist_ratio = float(leg_m["dist_ratio"])
		_g33_vk_hf_leg_luma_jump = float(leg_m["luma_jump"])
		_g33_vk_hf_leg_shadow_diff = int(leg_m["sh_diff"])
		_g33_vk_hf_leg_post_diff = int(leg_m["post_diff"])

		# Phase 4: Full artillery_explosion (scorch, point light, grass blast) + Frame-1 Camera2D.offset kick
		_vk_leg_unit.visible = false
		_vk_batch.visible = true
		_vk_bat_u0.set_unit_world_pos(Vector3(-160.0, 0.0, 8.0))
		_vk_bat_u0.position = _vk_terr.call("world_to_canvas_pos", Vector3(-160.0, 0.0, 8.0)) as Vector2
		_vk_bat_u1.set_unit_world_pos(Vector3(160.0, 0.0, 8.0))
		_vk_bat_u1.position = _vk_terr.call("world_to_canvas_pos", Vector3(160.0, 0.0, 8.0)) as Vector2
		_vk_terr.set("grass_enhanced", true)
		_vk_terr.set("grass_density", 0.90)
		_vk_terr.set("animate_air_field", false)
		_vk_terr.clear_scorch_marks()
		_vk_terr.clear_point_lights()
		_vk_terr.clear_air_field()
		return false
	if _vk_tick == 33:
		_img_art_base = _capture_vp()
		var tel: Dictionary = _vk_terr.call("get_telemetry") as Dictionary
		_g33_vk_vram = int(tel.get("vram_bytes", -1))
		_g33_vk_dc = int(tel.get("draw_calls", -1))
		assert_cb.call(_g33_vk_vram == EXPECTED_VRAM_BASE, "G33-VK VRAM=%d != %d" % [_g33_vk_vram, EXPECTED_VRAM_BASE])
		assert_cb.call(_g33_vk_dc == 1, "G33-VK DC=%d != 1" % _g33_vk_dc)

		_vk_captured_lights.clear()
		_vk_bat_u0.play_vfx_tree(
			"artillery_explosion",
			Vector2.ZERO,
			_vk_terr,
			null,
			0.0,
			Callable(self, "_on_vk_light"),
			Vector3(0.0, 0.0, 8.0),
			false
		)
		# Check 4a: scorch darkening only
		_vk_bat_u0.clear_fx()
		_vk_terr.clear_point_lights()
		_vk_terr.clear_air_field()
		return false
	if _vk_tick == 35:
		_img_art_scorch = _capture_vp()
		# Check 4b: point-light brightening only
		_vk_terr.clear_scorch_marks()
		_vk_terr.set_point_lights(_vk_captured_lights)
		return false
	if _vk_tick == 37:
		_img_art_light = _capture_vp()
		# Check 4c: blast grass deflection only
		_vk_terr.clear_point_lights()
		_vk_bat_u0.play_vfx_tree(
			"artillery_explosion",
			Vector2.ZERO,
			_vk_terr,
			null,
			0.0,
			Callable(),
			Vector3(0.0, 0.0, 8.0),
			false
		)
		_vk_bat_u0.clear_fx()
		_vk_terr.clear_scorch_marks()
		_vk_terr.step_air_field(0.18)
		return false
	if _vk_tick == 39:
		_img_art_blast = _capture_vp()
		var sc_c: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0))
		var sc_roi := Rect2i(sc_c.x - 24, sc_c.y - 18, 48, 36)
		var bl_roi := Rect2i(sc_c.x - 90, sc_c.y - 70, 180, 140)
		_g33_vk_scorch_luma_drop = _mean_luma_rect(_img_art_base, sc_roi) - _mean_luma_rect(_img_art_scorch, sc_roi)
		_g33_vk_light_luma_rise = _mean_luma_rect(_img_art_light, sc_roi) - _mean_luma_rect(_img_art_base, sc_roi)
		_g33_vk_blast_grass_diff = _count_diff_pixels(_img_art_blast, _img_art_base, bl_roi, 0.025)
		assert_cb.call(_g33_vk_scorch_luma_drop > 0.03, "G33-VK scorch darkening too small: %.4f" % _g33_vk_scorch_luma_drop)
		assert_cb.call(_g33_vk_light_luma_rise > 0.03, "G33-VK point-light brightening too small: %.4f (lights=%d)" % [_g33_vk_light_luma_rise, _vk_captured_lights.size()])
		assert_cb.call(_g33_vk_blast_grass_diff > 40, "G33-VK blast grass deflection=%d <= 40" % _g33_vk_blast_grass_diff)

		# Phase 4d: Calibrated Frame-1 Camera2D.offset kick at ps=1 & ps=2
		# Resize SubViewport to 440x240 so 516x516 (cs=4, 129x129) meadow fills 100% of frame at both ps=1 & ps=2
		_vk_terr.clear_air_field()
		_vk_terr.clear_point_lights()
		_vk_terr.clear_scorch_marks()
		_vk_terr.set("grass_enhanced", false)
		_vk_vp.size = Vector2i(440, 240)
		RenderingServer.set_default_clear_color(CLEAR_MAGENTA)
		_vk_cam.call("clear_trauma_kick")
		_vk_cam.call("set_camera_state", Vector2.ZERO, 0.0, 40.0, 1.0)
		return false
	if _vk_tick == 41:
		_img_kick_ps1_base = _capture_vp()
		_vk_cam.call("add_trauma_kick", Vector2.RIGHT, 12.0, 0.16)
		_vk_kick_ps1_off = _vk_cam.offset
		return false
	if _vk_tick == 42:
		_img_kick_ps1_on = _capture_vp()
		_vk_cam.call("clear_trauma_kick")
		_vk_cam.call("set_camera_state", Vector2.ZERO, 0.0, 40.0, 2.0)
		return false
	if _vk_tick == 44:
		_img_kick_ps2_base = _capture_vp()
		_vk_cam.call("add_trauma_kick", Vector2.RIGHT, 12.0, 0.16)
		_vk_kick_ps2_off = _vk_cam.offset
		return false
	if _vk_tick == 45:
		_img_kick_ps2_on = _capture_vp()
		RenderingServer.set_default_clear_color(_vk_prev_clear_color)

		_g33_vk_kick_ps1_clear_px = _count_clear_magenta(_img_kick_ps1_on)
		_g33_vk_kick_ps1_detach_px = _count_shifted_detach(_img_kick_ps1_base, _img_kick_ps1_on, _vk_kick_ps1_off, 28)
		_g33_vk_kick_ps2_clear_px = _count_clear_magenta(_img_kick_ps2_on)
		_g33_vk_kick_ps2_detach_px = _count_shifted_detach(_img_kick_ps2_base, _img_kick_ps2_on, _vk_kick_ps2_off, 28)
		assert_cb.call(_g33_vk_kick_ps1_clear_px == 0 and _g33_vk_kick_ps1_detach_px == 0, "G33-VK kick ps=1 failed: clear=%d detach=%d off=%s" % [
			_g33_vk_kick_ps1_clear_px, _g33_vk_kick_ps1_detach_px, str(_vk_kick_ps1_off),
		])
		assert_cb.call(_g33_vk_kick_ps2_clear_px == 0 and _g33_vk_kick_ps2_detach_px == 0, "G33-VK kick ps=2 failed: clear=%d detach=%d off=%s" % [
			_g33_vk_kick_ps2_clear_px, _g33_vk_kick_ps2_detach_px, str(_vk_kick_ps2_off),
		])

		_dispose_vk_nodes()
		_g33_vk_orphans_delta = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_orphans_before)
		assert_cb.call(_g33_vk_orphans_delta == 0, "G33-VK orphan leak: delta=%d" % _g33_vk_orphans_delta)

		_g33_vk_ok = (
			_g33_vk_sa_combos_ok
			and _g33_vk_bat_center_under == 0
			and _g33_vk_bat_annulus > 80
			and _g33_vk_bat_over > 40
			and _g33_vk_bat_fow_diff == 0
			and _g33_vk_bat_clr == 0
			and _g33_vk_hf_fast_frozen
			and _g33_vk_hf_fast_dist_ratio < 0.35
			and _g33_vk_hf_fast_luma_jump > 0.25
			and _g33_vk_hf_fast_shadow_diff == 0
			and _g33_vk_hf_fast_other_diff == 0
			and _g33_vk_hf_fast_post_diff == 0
			and _g33_vk_hf_leg_frozen
			and _g33_vk_hf_leg_dist_ratio < 0.35
			and _g33_vk_hf_leg_luma_jump > 0.25
			and _g33_vk_hf_leg_shadow_diff == 0
			and _g33_vk_hf_leg_post_diff == 0
			and _g33_vk_scorch_luma_drop > 0.03
			and _g33_vk_light_luma_rise > 0.03
			and _g33_vk_blast_grass_diff > 40
			and _g33_vk_vram == EXPECTED_VRAM_BASE
			and _g33_vk_dc == 1
			and _g33_vk_kick_ps1_clear_px == 0
			and _g33_vk_kick_ps1_detach_px == 0
			and _g33_vk_kick_ps2_clear_px == 0
			and _g33_vk_kick_ps2_detach_px == 0
			and _g33_vk_orphans_delta == 0
		)
		print("PASS G33-VK-V167: sa=(ok=%s,min_ann=%d,max_cu=%d,max_rofx=%d,min_ov=%d,clr=%d) bat=(cu=%d,ann=%d,ov=%d,fow=%d,clr=%d) hf_fast=(r=%.3f,lj=%.3f,sh=%d,u1=%d,post=%d) hf_leg=(r=%.3f,lj=%.3f,sh=%d,post=%d) art=(sc=-%.3f,lt=+%.3f,bl=%d,vram=%d,dc=%d) kick=(ps1=%d/%d,ps2=%d/%d) | orphans=%d" % [
			str(_g33_vk_sa_combos_ok), _g33_vk_sa_min_annulus, _g33_vk_sa_max_center_under,
			_g33_vk_sa_max_refl_over_fx, _g33_vk_sa_min_over, _g33_vk_sa_max_clr,
			_g33_vk_bat_center_under, _g33_vk_bat_annulus, _g33_vk_bat_over,
			_g33_vk_bat_fow_diff, _g33_vk_bat_clr,
			_g33_vk_hf_fast_dist_ratio, _g33_vk_hf_fast_luma_jump, _g33_vk_hf_fast_shadow_diff,
			_g33_vk_hf_fast_other_diff, _g33_vk_hf_fast_post_diff,
			_g33_vk_hf_leg_dist_ratio, _g33_vk_hf_leg_luma_jump, _g33_vk_hf_leg_shadow_diff, _g33_vk_hf_leg_post_diff,
			_g33_vk_scorch_luma_drop, _g33_vk_light_luma_rise, _g33_vk_blast_grass_diff,
			_g33_vk_vram, _g33_vk_dc,
			_g33_vk_kick_ps1_clear_px, _g33_vk_kick_ps1_detach_px,
			_g33_vk_kick_ps2_clear_px, _g33_vk_kick_ps2_detach_px,
			_g33_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func _dispose_vk_nodes() -> void:
	for u in [_vk_sa_unit, _vk_bat_u0, _vk_bat_u1, _vk_leg_unit]:
		if u != null and is_instance_valid(u):
			u.clear_fx()
	if _vk_batch != null and is_instance_valid(_vk_batch):
		_vk_batch.clear_swarm_batch()
	_vk_sa_unit = null
	_vk_bat_u0 = null
	_vk_bat_u1 = null
	_vk_leg_unit = null
	_vk_batch = null
	_vk_terr = null
	_vk_bg = null
	_vk_cam = null
	_free_sync(_vk_vp)
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g33_cpu_ok": _g33_cpu_ok,
		"g33_cpu_vfx_ok": _g33_cpu_vfx_ok,
		"g33_cpu_hit_ok": _g33_cpu_hit_ok,
		"g33_cpu_scorch_ok": _g33_cpu_scorch_ok,
		"g33_cpu_cam_ok": _g33_cpu_cam_ok,
		"g33_cpu_tpl_ok": _g33_cpu_tpl_ok,
		"g33_cpu_orphans_delta": _g33_cpu_orphans_delta,
		"g33_vk_ok": _g33_vk_ok,
		"g33_vk_sa_combos_ok": _g33_vk_sa_combos_ok,
		"g33_vk_sa_min_annulus": _g33_vk_sa_min_annulus,
		"g33_vk_sa_max_center_under": _g33_vk_sa_max_center_under,
		"g33_vk_sa_max_refl_over_fx": _g33_vk_sa_max_refl_over_fx,
		"g33_vk_sa_min_over": _g33_vk_sa_min_over,
		"g33_vk_sa_max_clr": _g33_vk_sa_max_clr,
		"g33_vk_bat_center_under": _g33_vk_bat_center_under,
		"g33_vk_bat_annulus": _g33_vk_bat_annulus,
		"g33_vk_bat_over": _g33_vk_bat_over,
		"g33_vk_bat_fow_diff": _g33_vk_bat_fow_diff,
		"g33_vk_bat_clr": _g33_vk_bat_clr,
		"g33_vk_hf_fast_dist_ratio": _g33_vk_hf_fast_dist_ratio,
		"g33_vk_hf_fast_luma_jump": _g33_vk_hf_fast_luma_jump,
		"g33_vk_hf_fast_shadow_diff": _g33_vk_hf_fast_shadow_diff,
		"g33_vk_hf_fast_other_diff": _g33_vk_hf_fast_other_diff,
		"g33_vk_hf_fast_post_diff": _g33_vk_hf_fast_post_diff,
		"g33_vk_hf_fast_frozen": _g33_vk_hf_fast_frozen,
		"g33_vk_hf_leg_dist_ratio": _g33_vk_hf_leg_dist_ratio,
		"g33_vk_hf_leg_luma_jump": _g33_vk_hf_leg_luma_jump,
		"g33_vk_hf_leg_shadow_diff": _g33_vk_hf_leg_shadow_diff,
		"g33_vk_hf_leg_post_diff": _g33_vk_hf_leg_post_diff,
		"g33_vk_hf_leg_frozen": _g33_vk_hf_leg_frozen,
		"g33_vk_scorch_luma_drop": _g33_vk_scorch_luma_drop,
		"g33_vk_light_luma_rise": _g33_vk_light_luma_rise,
		"g33_vk_blast_grass_diff": _g33_vk_blast_grass_diff,
		"g33_vk_vram": _g33_vk_vram,
		"g33_vk_dc": _g33_vk_dc,
		"g33_vk_kick_ps1_clear_px": _g33_vk_kick_ps1_clear_px,
		"g33_vk_kick_ps1_detach_px": _g33_vk_kick_ps1_detach_px,
		"g33_vk_kick_ps2_clear_px": _g33_vk_kick_ps2_clear_px,
		"g33_vk_kick_ps2_detach_px": _g33_vk_kick_ps2_detach_px,
		"g33_vk_orphans_delta": _g33_vk_orphans_delta,
	}


func cleanup() -> void:
	RenderingServer.set_default_clear_color(_vk_prev_clear_color)
	_dispose_vk_nodes()
	_img_sa_norefl = null
	_img_sa_refl = null
	_img_sa_under_refl = null
	_img_sa_under_norefl = null
	_img_sa_over = null
	_img_sa_clr = null
	_img_bat_base = null
	_img_bat_under = null
	_img_bat_over = null
	_img_bat_fow_base = null
	_img_bat_fow_fx = null
	_img_bat_clr = null
	_img_hf_terr = null
	_img_hf_fast_nosh = null
	_img_hf_fast_base = null
	_img_hf_fast_on = null
	_img_hf_fast_post = null
	_img_hf_leg_nosh = null
	_img_hf_leg_base = null
	_img_hf_leg_on = null
	_img_hf_leg_post = null
	_img_art_base = null
	_img_art_scorch = null
	_img_art_light = null
	_img_art_blast = null
	_img_kick_ps1_base = null
	_img_kick_ps1_on = null
	_img_kick_ps2_base = null
	_img_kick_ps2_on = null
	_rm_dir_recursive(TEMP_ROOT)
	_root_node = null
