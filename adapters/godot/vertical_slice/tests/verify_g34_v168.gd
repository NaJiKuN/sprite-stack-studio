@tool
extends RefCounted

## VoxelStack Studio v1.6.8 — Gate G34 (alias G34-V168, G34-PIXELFX) Verification
## Mutation-hardened Headless + Live Vulkan PixelFX craft verification.
##
## Headless (G34-CPU-V168):
##   1. 25 VFX_RAMPS + integer half-up fit_ramp() + extends+ramp_preset override & invalid fallback.
##   2. 24 presets (6 core + 18 extended): exact counts, ok, !degraded, palette_locked,
##      zero Oklab stop collapse, vram==0, extra_dc==0, extends on extended presets.
##   3. BAYER4 grid (+ negative ints), 6 ease curves (endpoints, inBack, outExpo, outBounce),
##      non-commutative flip_x+angle_deg=90, signed arc spread reflection (det==-1).
##   4. Anti-blink loop: true + loop_noise periodicity + exact primitive parity at
##      (0.0 vs period) and (0.35*period vs 1.35*period) + seam continuity + midpoint stop().
##   5. act choreography precedence (suppresses inherited t=0 game_feel), 0 hits at 0.0/0.06,
##      exact 1 act_hit + flash + hitstop + integer-snapped cam.offset at 0.12, 0 dupes at 0.18,
##      late hit > nodes_duration_s, and FoW < 2 suppression of delayed act_hit.
##   6. Negative controls (malformed act, loop+act, loop_period_s<=0), clean-room stripped
##      class_name parse of SpriteStackVfx2D.gd, and orphans_delta == 0.
##
## Live Vulkan (G34-VK-V168, 1280x720):
##   1. Bayer 4x4 bimodal cutout & exterior #0b0f14 ink (Kills Mutation A).
##   2. Behind-ink additive _fx_glow_rid & ground _fx_under_glow_rid (Kills Mutation B & bleed).
##   3. Live GPU loop periodicity (0 px diff at 0.35/1.35/2.35*period, >20 px vs 0.85*period)
##      + stop(0.15) full decay to 0 px diff (Kills Mutation C).
##   4. Baked vsvfx/1 transparent SpriteSheet end-to-end load via cli.py export-spritesheet +
##      SpriteStack2D.load_spritesheet_as_spriteframes() + LINEAR-default SubViewport magenta check
##      (Kills Mutation E).
##   5. Track B 129x129 terrain telemetry (vram==249418, dc==1, Leaked RIDs==0, orphans_delta==0).

const _VfxLib := preload("res://SpriteStackVfx2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")
const _CameraRigScript := preload("res://template_2d/Game2DCameraRig.gd")

const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const USER_TEMP_REL := "user://_test_g34_v168"

const VP_W: int = 1280
const VP_H: int = 720
const EXPECTED_VRAM_BASE: int = 249418
const INK_OUTLINE := Color(11.0 / 255.0, 15.0 / 255.0, 20.0 / 255.0, 1.0)
const BAYER_BG := Color(0.10, 0.25, 0.55, 1.0)
const GLOW_BG := Color(0.45, 0.45, 0.45, 1.0)
const CLEAR_MAGENTA := Color(1.0, 0.0, 1.0, 1.0)

const EXPECTED_RAMPS: PackedStringArray = [
	"fire", "ember", "lava", "smoke", "dust",
	"ice", "water", "electric", "volt", "poison",
	"holy", "heal", "arcane", "shadow", "blood",
	"earth", "stone", "gold", "leaf", "neon",
	"cyber", "plasma", "frost", "acid", "steam",
]

const EXPECTED_BAYER4: Array[int] = [
	0, 8, 2, 10,
	12, 4, 14, 6,
	3, 11, 1, 9,
	15, 7, 13, 5,
]

const EXPECTED_EASE_MODES: PackedStringArray = [
	"linear", "outQuad", "outQuart", "outExpo", "inBack", "outBounce",
]

# Vulkan state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _solid_manifest: String = ""
var _user_temp_abs: String = ""

var _vk_vp: SubViewport = null
var _vk_cam: Camera2D = null
var _vk_bg: ColorRect = null
var _vk_terr: Node2D = null
var _vk_unit: Node2D = null
var _vk_fresh_unit: Node2D = null

var _vk_sheet_vp: SubViewport = null
var _vk_sheet_bg: ColorRect = null
var _vk_sheet_sprite: AnimatedSprite2D = null
var _vk_sheet_ok_meta: bool = false

# Captured images
var _img_bayer_base: Image = null
var _img_bayer_on: Image = null
var _img_glow_base: Image = null
var _img_glow_on: Image = null
var _img_uglow_base: Image = null
var _img_uglow_on: Image = null
var _img_uglow_clr: Image = null
var _img_loop_clean: Image = null
var _img_loop_a: Image = null
var _img_loop_mid: Image = null
var _img_loop_b: Image = null
var _img_loop_c: Image = null
var _img_loop_end: Image = null
var _img_sheet_on: Image = null
var _loop_inst_id: int = -1

# Handover metrics (g34_* keys)
var _g34_cpu_ok: bool = false
var _g34_cpu_ramps_ok: bool = false
var _g34_cpu_presets_ok: bool = false
var _g34_cpu_math_ok: bool = false
var _g34_cpu_loop_ok: bool = false
var _g34_cpu_act_ok: bool = false
var _g34_cpu_neg_ok: bool = false
var _g34_cpu_orphans_delta: int = -1

var _g34_vk_ok: bool = false
var _g34_vk_bayer_ok: bool = false
var _g34_vk_glow_ok: bool = false
var _g34_vk_loop_ok: bool = false
var _g34_vk_sheet_ok: bool = false
var _g34_vk_vram: int = -1
var _g34_vk_dc: int = -1
var _g34_vk_orphans_delta: int = -1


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
		"name": "g34_flat_meadow",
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
		"asset_id": "g34_solid_block",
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


static func _prims_exact_equal(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in range(a.size()):
		var pa: Dictionary = a[i] as Dictionary
		var pb: Dictionary = b[i] as Dictionary
		if str(pa.get("kind", "")) != str(pb.get("kind", "")):
			return false
		if int(pa.get("x", 0)) != int(pb.get("x", 0)) or int(pa.get("y", 0)) != int(pb.get("y", 0)):
			return false
		if int(pa.get("size", 0)) != int(pb.get("size", 0)) or int(pa.get("radius", 0)) != int(pb.get("radius", 0)):
			return false
		if absf(float(pa.get("alpha", 0.0)) - float(pb.get("alpha", 0.0))) > 1e-6:
			return false
		var ca: Color = pa.get("color", Color.BLACK) as Color
		var cb: Color = pb.get("color", Color.BLACK) as Color
		if _rgb_dist(ca, cb) > 1e-5:
			return false
	return true


static func _mean_prim_alpha(inst: RefCounted) -> float:
	var sum_a: float = 0.0
	var cnt: int = 0
	for layer in ["ground", "over"]:
		var arr: Array = inst.call("get_draw_primitives", layer) as Array
		for pv in arr:
			sum_a += float((pv as Dictionary).get("alpha", 0.0))
			cnt += 1
	return (sum_a / float(cnt)) if cnt > 0 else 0.0


static func _prim_coord_set(inst: RefCounted) -> Dictionary:
	var s: Dictionary = {}
	for layer in ["ground", "over"]:
		var arr: Array = inst.call("get_draw_primitives", layer) as Array
		for pv in arr:
			var d: Dictionary = pv as Dictionary
			var key: String = "%s:%d:%d:%d" % [str(d.get("kind", "")), int(d.get("x", 0)), int(d.get("y", 0)), int(d.get("speck_index", -1))]
			s[key] = true
	return s


static func _snap_to_ps(v: float, ps: float) -> bool:
	return absf(v - roundf(v / ps) * ps) < 1e-4


static func _make_bayer_burst_spec() -> Dictionary:
	# At t=1.233, dissipation stage evaluates 0.85 * (1 - 0.233)^2 == 0.500 exact.
	return {
		"schema": "vsvfx/1",
		"id": "g34_bayer_probe",
		"role": "hit_spark",
		"seed": 11,
		"fade_mode": "bayer4",
		"nodes": [{
			"id": "b0",
			"kind": "burst",
			"z_layer": "over",
			"count": 1,
			"pixel_size": 8,
			"outline_px": 1,
			"speed_px_s": 0.0,
			"gravity_px_s2": 0.0,
			"ramp": ["#feae34", "#feae34"],
			"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.0, "sustain_s": 1.0, "dissipate_s": 2.0},
		}],
	}


static func _make_glow_over_spec() -> Dictionary:
	# climax_s=1.0 holds exact alpha=1.0 at t=0.20 so #0b0f14 ink outline is 100% opaque.
	return {
		"schema": "vsvfx/1",
		"id": "g34_glow_over",
		"role": "hit_spark",
		"seed": 23,
		"glow_k": 0.55,
		"nodes": [{
			"id": "g0",
			"kind": "burst",
			"z_layer": "over",
			"count": 1,
			"pixel_size": 6,
			"outline_px": 1,
			"speed_px_s": 0.0,
			"gravity_px_s2": 0.0,
			"ramp": ["#a6a6a6", "#a6a6a6"],
			"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 1.0, "sustain_s": 1.5, "dissipate_s": 2.0},
		}],
	}


static func _make_glow_ground_spec() -> Dictionary:
	return {
		"schema": "vsvfx/1",
		"id": "g34_glow_ground",
		"role": "aura_ring",
		"seed": 29,
		"glow_k": 0.65,
		"nodes": [
			{
				"id": "ug_center",
				"kind": "flash",
				"z_layer": "ground",
				"radius_px": 8.0,
				"pixel_size": 2,
				"outline_px": 0,
				"ramp": ["#a6a6a6", "#a6a6a6"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 1.0, "sustain_s": 1.5, "dissipate_s": 2.0},
			},
			{
				"id": "ug_ring",
				"kind": "ring",
				"z_layer": "ground",
				"radius_px": 42.0,
				"pixel_size": 4,
				"outline_px": 0,
				"ramp": ["#a6a6a6", "#a6a6a6"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 1.0, "sustain_s": 1.5, "dissipate_s": 2.0},
			},
		],
	}


# ---------------------------------------------------------------------------
# Headless Gate: G34-CPU-V168
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, _root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	var ok_ramps: bool = _test_cpu_ramps_and_fit_ramp(assert_cb)
	var ok_presets: bool = _test_cpu_presets_24(assert_cb)
	var ok_math: bool = _test_cpu_bayer_ease_transform(assert_cb)
	var ok_loop: bool = _test_cpu_loop_and_stop(assert_cb)
	var ok_act: bool = _test_cpu_act_precedence_hitstop_fow(assert_cb)
	var ok_neg: bool = _test_cpu_negative_controls_and_stripped_parse(assert_cb)

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g34_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G34-CPU orphan leak: delta=%d" % orphans_d)
	_g34_cpu_ok = ok_ramps and ok_presets and ok_math and ok_loop and ok_act and ok_neg and orphans_d == 0
	print("PASS G34-CPU-V168: ramps=%s presets24=%s math=%s loop=%s act=%s neg=%s | orphans_delta=%d" % [
		str(ok_ramps), str(ok_presets), str(ok_math), str(ok_loop), str(ok_act), str(ok_neg), orphans_d,
	])


func _test_cpu_ramps_and_fit_ramp(assert_cb: Callable) -> bool:
	var ok: bool = true
	var ramps: Dictionary = _VfxLib.VFX_RAMPS
	var exact_size: bool = ramps.size() == 25
	assert_cb.call(exact_size, "G34-CPU expected 25 VFX_RAMPS, got %d" % ramps.size())
	ok = ok and exact_size
	for rn in EXPECTED_RAMPS:
		var has_r: bool = ramps.has(rn)
		assert_cb.call(has_r, "G34-CPU missing VFX_RAMPS['%s']" % rn)
		ok = ok and has_r

	# Pure integer half-up fit_ramp() golden indices
	var r6 := ["c0", "c1", "c2", "c3", "c4", "c5"]
	var r4 := ["c0", "c1", "c2", "c3"]
	var f_6_3: Array[String] = _VfxLib.fit_ramp(r6, 3)
	var f_6_5: Array[String] = _VfxLib.fit_ramp(r6, 5)
	var f_4_7: Array[String] = _VfxLib.fit_ramp(r4, 7)
	var idx_ok: bool = (
		Array(f_6_3) == ["c0", "c3", "c5"]
		and Array(f_6_5) == ["c0", "c1", "c3", "c4", "c5"]
		and Array(f_4_7) == ["c0", "c1", "c1", "c2", "c2", "c3", "c3"]
		and _VfxLib.fit_ramp(r4, 0).is_empty()
		and Array(_VfxLib.fit_ramp(r4, 1)) == ["c0"]
		and Array(_VfxLib.fit_ramp(["solo"], 4)) == ["solo", "solo", "solo", "solo"]
	)
	assert_cb.call(idx_ok, "G34-CPU fit_ramp half-up mismatch: 6->3=%s 6->5=%s 4->7=%s" % [str(f_6_3), str(f_6_5), str(f_4_7)])
	ok = ok and idx_ok

	# extends + valid ramp_preset -> true-hue override (clears inherited palette_id)
	var ext_valid: Dictionary = _VfxLib.validate_and_compile({
		"schema": "vsvfx/1",
		"extends": "cannon_muzzle",
		"ramp_preset": "ice",
	})
	var ev_rep: Dictionary = ext_valid.get("report", {}) as Dictionary
	var ev_comp: Dictionary = ext_valid.get("compiled", {}) as Dictionary
	var ev_ok: bool = (
		bool(ext_valid.get("ok", false))
		and not bool(ev_rep.get("degraded", true))
		and not bool(ev_rep.get("palette_locked", true))
		and str(ev_comp.get("palette_id", "stale")) == ""
	)
	var found_ice_true_hue: bool = false
	for nv in (ev_comp.get("nodes", []) as Array):
		var nd: Dictionary = nv as Dictionary
		if str(nd.get("id", "")) == "core_flash":
			var rh: Array = nd.get("ramp", []) as Array
			# core_flash has 3 stops; fit_ramp(ice[5], 3) -> indices [0,2,4] = ["#ffffff","#2ce8f5","#124e89"]
			if rh.size() == 3 and str(rh[0]).to_lower() == "#ffffff" and str(rh[1]).to_lower() == "#2ce8f5" and str(rh[2]).to_lower() == "#124e89":
				found_ice_true_hue = true
	ev_ok = ev_ok and found_ice_true_hue
	assert_cb.call(ev_ok, "G34-CPU extends+ramp_preset true-hue override failed: rep=%s ice=%s" % [str(ev_rep), str(found_ice_true_hue)])
	ok = ok and ev_ok

	# extends + invalid ramp_preset -> preserves inherited palette_id + sets degraded==true
	var ext_inv: Dictionary = _VfxLib.validate_and_compile({
		"schema": "vsvfx/1",
		"extends": "cannon_muzzle",
		"ramp_preset": "does_not_exist_ramp",
	})
	var ei_rep: Dictionary = ext_inv.get("report", {}) as Dictionary
	var ei_comp: Dictionary = ext_inv.get("compiled", {}) as Dictionary
	var ei_ok: bool = (
		bool(ext_inv.get("ok", false))
		and bool(ei_rep.get("degraded", false))
		and str(ei_comp.get("palette_id", "")) == "endesga32"
		and bool(ei_rep.get("palette_locked", false))
		and (ei_rep.get("schema_notes", []) as Array).size() > 0
	)
	assert_cb.call(ei_ok, "G34-CPU extends+invalid ramp_preset failed: rep=%s" % str(ei_rep))
	ok = ok and ei_ok

	_g34_cpu_ramps_ok = ok
	return ok


func _test_cpu_presets_24(assert_cb: Callable) -> bool:
	var ok: bool = true
	var core_names: PackedStringArray = _VfxLib.get_preset_names()
	var all_names: PackedStringArray = _VfxLib.get_all_preset_names()
	var counts_ok: bool = core_names.size() == 6 and all_names.size() == 24
	assert_cb.call(counts_ok, "G34-CPU preset counts failed: core=%d all=%d" % [core_names.size(), all_names.size()])
	ok = ok and counts_ok

	for pname in all_names:
		var res: Dictionary = _VfxLib.validate_and_compile(pname)
		var rep: Dictionary = res.get("report", {}) as Dictionary
		var bud: Dictionary = rep.get("budget", {}) as Dictionary
		var comp: Dictionary = res.get("compiled", {}) as Dictionary
		var collapse_err: String = ""
		for nv in (comp.get("nodes", []) as Array):
			var nd: Dictionary = nv as Dictionary
			var rh: Array = nd.get("ramp", []) as Array
			if rh.size() >= 2:
				var uniq: Dictionary = {}
				for hx in rh:
					uniq[str(hx).to_lower()] = true
				if uniq.size() != rh.size():
					collapse_err = "node '%s' collapsed %d->%d" % [str(nd.get("id", "")), rh.size(), uniq.size()]
					break
		var p_ok: bool = (
			bool(res.get("ok", false))
			and not bool(rep.get("degraded", true))
			and bool(rep.get("palette_locked", false))
			and collapse_err.is_empty()
			and int(bud.get("vram_bytes", -1)) == 0
			and int(bud.get("extra_dc", -1)) == 0
		)
		assert_cb.call(p_ok, "G34-CPU preset '%s' failed: collapse='%s' rep=%s" % [pname, collapse_err, str(rep)])
		ok = ok and p_ok

	# extends works on extended presets (both loop & one-shot)
	for ext_name in ["fire_torch", "melee_slash"]:
		var er: Dictionary = _VfxLib.validate_and_compile({"schema": "vsvfx/1", "extends": ext_name, "seed": 77})
		var e_ok: bool = bool(er.get("ok", false)) and not bool((er.get("report", {}) as Dictionary).get("degraded", true)) and int((er.get("compiled", {}) as Dictionary).get("seed", -1)) == 77
		assert_cb.call(e_ok, "G34-CPU extends on extended preset '%s' failed" % ext_name)
		ok = ok and e_ok

	_g34_cpu_presets_ok = ok
	return ok


func _test_cpu_bayer_ease_transform(assert_cb: Callable) -> bool:
	var ok: bool = true

	# 1. Exact BAYER4 grid + negative coordinate wrap
	var b_arr: Array[int] = []
	for i in range(_VfxLib.BAYER4.size()):
		b_arr.append(int(_VfxLib.BAYER4[i]))
	var b_ok: bool = b_arr == EXPECTED_BAYER4
	for neg_pair in [[-1, 3], [-4, 0], [-3, 1], [-2, 2]]:
		var nx: int = int(neg_pair[0])
		var wx: int = int(neg_pair[1])
		for a_step in [0.1, 0.25, 0.5, 0.75, 0.9]:
			if _VfxLib.bayer4_keep(nx, nx, a_step) != _VfxLib.bayer4_keep(wx, wx, a_step):
				b_ok = false
	assert_cb.call(b_ok, "G34-CPU BAYER4 grid or negative wrap mismatch")
	ok = ok and b_ok

	# 2. 6 ease curves endpoints + key shapes
	var e_ok: bool = true
	for em in EXPECTED_EASE_MODES:
		if _VfxLib.eval_ease(em, 0.0) != 0.0 or _VfxLib.eval_ease(em, 1.0) != 1.0:
			e_ok = false
		if _VfxLib.eval_ease(em, NAN) != 0.0 or _VfxLib.eval_ease(em, -0.5) != 0.0 or _VfxLib.eval_ease(em, 2.0) != 1.0:
			e_ok = false
	if _VfxLib.eval_ease("inBack", 0.42) >= -0.09:
		e_ok = false
	if _VfxLib.eval_ease("outExpo", 1.0) != 1.0:
		e_ok = false
	for si in range(21):
		var ob: float = _VfxLib.eval_ease("outBounce", float(si) / 20.0)
		if ob < 0.0 or ob > 1.0:
			e_ok = false
	assert_cb.call(e_ok, "G34-CPU ease curve check failed (inBack(0.42)=%.4f)" % _VfxLib.eval_ease("inBack", 0.42))
	ok = ok and e_ok

	# 3. Non-commutative flip_x + angle_deg=90: (1, 0) -> (-1, 0) -> (0, -1)
	var tx_v: Vector2 = _VfxLib.transform_local_xy(1.0, 0.0, true, false, deg_to_rad(90.0))
	var tx_ok: bool = absf(tx_v.x - 0.0) < 1e-6 and absf(tx_v.y - (-1.0)) < 1e-6
	assert_cb.call(tx_ok, "G34-CPU flip_x+rot90 expected (0,-1), got %s" % str(tx_v))
	ok = ok and tx_ok

	# 4. Signed arc spread reflection (det == -1)
	var arc_base := {
		"schema": "vsvfx/1",
		"role": "melee_slash",
		"seed": 5,
		"flip_x": false,
		"nodes": [{
			"id": "a0",
			"kind": "arc",
			"count": 4,
			"radius_px": 14.0,
			"spread_deg": 90.0,
			"ramp": ["#ffffff", "#2ce8f5"],
			"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.05, "sustain_s": 0.20, "dissipate_s": 0.30},
		}],
	}
	var arc_flip := arc_base.duplicate(true)
	arc_flip["flip_x"] = true
	var c0: Dictionary = _VfxLib.validate_and_compile(arc_base)
	var c1: Dictionary = _VfxLib.validate_and_compile(arc_flip)
	var i0: RefCounted = _VfxLib.create_instance(c0["compiled"] as Dictionary)
	var i1: RefCounted = _VfxLib.create_instance(c1["compiled"] as Dictionary)
	i0.call("step", 0.10)
	i1.call("step", 0.10)
	var p0: Array = i0.call("get_draw_primitives", "over") as Array
	var p1: Array = i1.call("get_draw_primitives", "over") as Array
	var arc_ok: bool = false
	if not p0.is_empty() and not p1.is_empty():
		var s0: float = float((p0[0] as Dictionary).get("spread", 0.0))
		var s1: float = float((p1[0] as Dictionary).get("spread", 0.0))
		arc_ok = s0 > 0.0 and absf(s1 + s0) < 1e-5
	assert_cb.call(arc_ok, "G34-CPU signed arc spread reflection (det==-1) failed")
	ok = ok and arc_ok

	_g34_cpu_math_ok = ok
	return ok


func _test_cpu_loop_and_stop(assert_cb: Callable) -> bool:
	var ok: bool = true

	# 1. loop_noise exact periodicity |f(0) - f(1)| < 1e-12
	var ln_ok: bool = true
	for sd in [0, 42, 7001]:
		var n0: float = _VfxLib.loop_noise(3.5, -2.25, 0.0, sd)
		var n1: float = _VfxLib.loop_noise(3.5, -2.25, 1.0, sd)
		if absf(n0 - n1) >= 1e-12:
			ln_ok = false
	assert_cb.call(ln_ok, "G34-CPU loop_noise periodicity failed")
	ok = ok and ln_ok

	# 2. fire_torch exact primitive parity at (0.0 vs period) and (0.35*p vs 1.35*p)
	var ft_res: Dictionary = _VfxLib.validate_and_compile("fire_torch")
	var ft_comp: Dictionary = ft_res["compiled"] as Dictionary
	var period: float = float(ft_comp.get("loop_period_s", 1.2))

	var i_t0: RefCounted = _VfxLib.create_instance(ft_comp)
	var i_tp: RefCounted = _VfxLib.create_instance(ft_comp)
	i_tp.call("step", period)
	var par0_ok: bool = (
		int(i_t0.call("get_active_count")) > 0
		and _prims_exact_equal(i_t0.call("get_draw_primitives", "over") as Array, i_tp.call("get_draw_primitives", "over") as Array)
		and _prims_exact_equal(i_t0.call("get_draw_primitives", "ground") as Array, i_tp.call("get_draw_primitives", "ground") as Array)
	)

	var i_p35: RefCounted = _VfxLib.create_instance(ft_comp)
	i_p35.call("step", 0.35 * period)
	var i_p135: RefCounted = _VfxLib.create_instance(ft_comp)
	i_p135.call("step", 1.35 * period)
	var par35_ok: bool = (
		int(i_p35.call("get_active_count")) > 0
		and _prims_exact_equal(i_p35.call("get_draw_primitives", "over") as Array, i_p135.call("get_draw_primitives", "over") as Array)
		and _prims_exact_equal(i_p35.call("get_draw_primitives", "ground") as Array, i_p135.call("get_draw_primitives", "ground") as Array)
	)
	assert_cb.call(par0_ok and par35_ok, "G34-CPU loop parity failed: par0=%s par35=%s" % [str(par0_ok), str(par35_ok)])
	ok = ok and par0_ok and par35_ok

	# 3. Seam continuity: period - 0.02 vs period (non-empty, zero bulk reset)
	var i_seam_pre: RefCounted = _VfxLib.create_instance(ft_comp)
	i_seam_pre.call("step", period - 0.02)
	var c_pre: int = int(i_seam_pre.call("get_active_count"))
	var c_end: int = int(i_tp.call("get_active_count"))
	var set_pre: Dictionary = _prim_coord_set(i_seam_pre)
	var set_end: Dictionary = _prim_coord_set(i_tp)
	var shared: int = 0
	for k in set_pre.keys():
		if set_end.has(k):
			shared += 1
	var seam_ok: bool = c_pre > 0 and c_end > 0 and shared >= maxi(1, int(floor(float(mini(c_pre, c_end)) * 0.5)))
	assert_cb.call(seam_ok, "G34-CPU loop seam continuity failed: pre=%d end=%d shared=%d" % [c_pre, c_end, shared])
	ok = ok and seam_ok

	# 4. Midpoint stop(0.20) at 0.10s -> stopping, not finished, 0 < alpha_mid < alpha_pre; finished at 0.25s
	var i_stop: RefCounted = _VfxLib.create_instance(ft_comp)
	i_stop.call("step", 0.35 * period)
	var alpha_pre: float = _mean_prim_alpha(i_stop)
	i_stop.call("stop", 0.20)
	i_stop.call("step", 0.10)
	var alpha_mid: float = _mean_prim_alpha(i_stop)
	var mid_ok: bool = bool(i_stop.call("is_stopping")) and (not bool(i_stop.call("is_finished"))) and alpha_mid > 0.0 and alpha_mid < alpha_pre
	i_stop.call("step", 0.15)
	var end_ok: bool = bool(i_stop.call("is_finished")) and int(i_stop.call("get_active_count")) == 0
	assert_cb.call(mid_ok and end_ok, "G34-CPU stop(0.20) continuity failed: a_pre=%.3f a_mid=%.3f mid_ok=%s end_ok=%s" % [alpha_pre, alpha_mid, str(mid_ok), str(end_ok)])
	ok = ok and mid_ok and end_ok

	_g34_cpu_loop_ok = ok
	return ok


func _test_cpu_act_precedence_hitstop_fow(assert_cb: Callable) -> bool:
	var ok: bool = true

	# Spec extending cannon_muzzle (which has root game_feel.camera_kick_px == 2.5)
	# with act.hits at t_s = 0.10 -> MUST suppress inherited t=0 game_feel!
	var act_spec := {
		"schema": "vsvfx/1",
		"extends": "cannon_muzzle",
		"act": {
			"windup_s": 0.08,
			"release_s": 0.12,
			"recovery_s": 0.18,
			"hits": [
				{
					"t_s": 0.10,
					"tag": "slash_impact",
					"flash_s": 0.15,
					"freeze_s": 0.08,
					"kick_px": 6.0,
					"kick_s": 0.16,
				}
			],
		},
	}

	# A. VfxInstance event timing check (0 at t=0, 0 at t=0.06, 1 at t=0.12, 0 dupes at t=0.18)
	var comp_r: Dictionary = _VfxLib.validate_and_compile(act_spec)
	var inst: RefCounted = _VfxLib.create_instance(comp_r["compiled"] as Dictionary)
	var e0: Array = inst.call("pop_due_events", 0.0) as Array
	var e06: Array = inst.call("pop_due_events", 0.06) as Array
	var e12: Array = inst.call("pop_due_events", 0.12) as Array
	var e18: Array = inst.call("pop_due_events", 0.18) as Array
	var cnt_hit := func(evs: Array) -> int:
		var c: int = 0
		for ev in evs:
			var k: String = str((ev as Dictionary).get("kind", ""))
			if k == "game_feel" or k == "act_hit":
				c += 1
		return c
	var ev_ok: bool = (
		cnt_hit.call(e0) == 0
		and cnt_hit.call(e06) == 0
		and cnt_hit.call(e12) == 1
		and str((e12[0] as Dictionary).get("kind", "")) == "act_hit"
		and cnt_hit.call(e18) == 0
	)
	assert_cb.call(ev_ok, "G34-CPU act event timing failed: e0=%d e06=%d e12=%d e18=%d" % [
		cnt_hit.call(e0), cnt_hit.call(e06), cnt_hit.call(e12), cnt_hit.call(e18),
	])
	ok = ok and ev_ok

	# B. Live unit + camera zero-lag hitstop & integer-snapped kick check
	var unit := _SpriteStack2D.new()
	var err: Error = unit.load_manifest(TANK_MANIFEST)
	assert_cb.call(err == OK, "G34-CPU act test failed to load grizzly_v2")
	var cam: Camera2D = _CameraRigScript.new() as Camera2D
	cam.set_camera_state(Vector2.ZERO, 0.0, 40.0, 2.0)
	unit.play_vfx_tree(act_spec, Vector2.ZERO, null, cam, 0.0)
	var idle0: bool = (not unit.is_in_hitstop()) and unit.get_hit_flash_amount() == 0.0 and cam.offset == Vector2.ZERO
	unit.step_fx_and_hit_state(0.06)
	var idle06: bool = (not unit.is_in_hitstop()) and unit.get_hit_flash_amount() == 0.0 and cam.offset == Vector2.ZERO
	unit.step_fx_and_hit_state(0.06) # t = 0.12
	var active12: bool = (
		unit.is_in_hitstop()
		and unit.get_hit_flash_amount() > 0.0
		and cam.offset.length() > 0.0
		and _snap_to_ps(cam.offset.x, 2.0)
		and _snap_to_ps(cam.offset.y, 2.0)
	)
	assert_cb.call(idle0 and idle06 and active12, "G34-CPU act unit/cam check failed: t0=%s t06=%s t12=%s off=%s" % [
		str(idle0), str(idle06), str(active12), str(cam.offset),
	])
	ok = ok and idle0 and idle06 and active12
	unit.clear_fx()

	# C. Late hit (hit.t_s > nodes_duration_s) fires cleanly even on terminal step
	var late_spec := {
		"schema": "vsvfx/1",
		"role": "melee_slash",
		"act": {
			"windup_s": 0.05,
			"release_s": 0.10,
			"recovery_s": 0.25,
			"hits": [{"t_s": 0.30, "tag": "late_hit", "flash_s": 0.12, "freeze_s": 0.05, "kick_px": 4.0}],
		},
		"nodes": [{
			"id": "short_node",
			"kind": "flash",
			"radius_px": 6.0,
			"ramp": ["#ffffff", "#fee761"],
			"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.05, "sustain_s": 0.08, "dissipate_s": 0.10},
		}],
	}
	var late_r: Dictionary = _VfxLib.validate_and_compile(late_spec)
	var late_bud: Dictionary = (late_r.get("report", {}) as Dictionary).get("budget", {}) as Dictionary
	var late_inst: RefCounted = _VfxLib.create_instance(late_r["compiled"] as Dictionary)
	var late_fired: bool = false
	for _i in range(8):
		late_inst.call("step", 0.05)
		var levs: Array = late_inst.call("pop_due_events") as Array
		for lv in levs:
			if str((lv as Dictionary).get("kind", "")) == "act_hit" and absf(float((lv as Dictionary).get("t", -1.0)) - 0.30) < 1e-4:
				late_fired = true
	var late_ok: bool = bool(late_r.get("ok", false)) and float(late_bud.get("duration_s", 0.0)) >= 0.30 and late_fired
	assert_cb.call(late_ok, "G34-CPU late act_hit failed: dur=%.3f fired=%s" % [float(late_bud.get("duration_s", 0.0)), str(late_fired)])
	ok = ok and late_ok

	# D. FoW < 2 suppresses delayed act_hit even after play_vfx_tree() succeeded while visible
	var terr := _VoxelTerrainCanvas2D.new()
	terr.load_vsmap_dict(_build_flat_meadow_map())
	terr.set_fow_enabled(true)
	terr.clear_fow(0)
	terr.reveal_fow_circle(Vector2.ZERO, 40.0, 255)
	unit.trigger_hitstop(0.0)
	unit.set("_hit_flash_timer", 0.0)
	unit.set("_hit_flash_amount", 0.0)
	cam.call("clear_trauma_kick")
	var play_r: Dictionary = unit.play_vfx_tree(act_spec, Vector2.ZERO, terr, cam, 0.0, Callable(), Vector3.ZERO, true)
	terr.clear_fow(0) # Now FoW == 0 before t = 0.10!
	unit.step_fx_and_hit_state(0.12)
	var fow_ok: bool = (
		not bool(play_r.get("skipped_fow", true))
		and not unit.is_in_hitstop()
		and unit.get_hit_flash_amount() == 0.0
		and cam.offset == Vector2.ZERO
	)
	assert_cb.call(fow_ok, "G34-CPU FoW < 2 failed to suppress delayed act_hit: skipped=%s hs=%s fl=%.3f off=%s" % [
		str(play_r.get("skipped_fow", true)), str(unit.is_in_hitstop()), unit.get_hit_flash_amount(), str(cam.offset),
	])
	ok = ok and fow_ok

	unit.clear_fx()
	terr.free()
	cam.free()
	unit.free()
	_g34_cpu_act_ok = ok
	return ok


func _test_cpu_negative_controls_and_stripped_parse(assert_cb: Callable) -> bool:
	var ok: bool = true
	var base_node := {
		"id": "n0",
		"kind": "flash",
		"radius_px": 6.0,
		"ramp": ["#ffffff", "#fee761"],
		"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.05, "sustain_s": 0.10, "dissipate_s": 0.20},
	}

	var nine_hits: Array = []
	for hi in range(9):
		nine_hits.append({"t_s": float(hi) * 0.05, "flash_s": 0.05})

	var bad_specs: Array[Dictionary] = [
		{"name": "neg_windup", "spec": {"schema": "vsvfx/1", "role": "melee_slash", "act": {"windup_s": -0.05, "release_s": 0.1, "recovery_s": 0.1, "hits": []}, "nodes": [base_node]}},
		{"name": "rel_lt_windup", "spec": {"schema": "vsvfx/1", "role": "melee_slash", "act": {"windup_s": 0.20, "release_s": 0.10, "recovery_s": 0.1, "hits": []}, "nodes": [base_node]}},
		{"name": "too_many_hits", "spec": {"schema": "vsvfx/1", "role": "melee_slash", "act": {"windup_s": 0.05, "release_s": 0.10, "recovery_s": 0.5, "hits": nine_hits}, "nodes": [base_node]}},
		{"name": "loop_with_act", "spec": {"schema": "vsvfx/1", "role": "loop_ambient", "loop": true, "loop_period_s": 1.0, "act": {"windup_s": 0.05, "release_s": 0.1, "recovery_s": 0.1, "hits": []}, "nodes": [base_node]}},
		{"name": "loop_period_zero", "spec": {"schema": "vsvfx/1", "role": "loop_ambient", "loop": true, "loop_period_s": 0.0, "nodes": [base_node]}},
		{"name": "loop_period_neg", "spec": {"schema": "vsvfx/1", "role": "loop_ambient", "loop": true, "loop_period_s": -1.0, "nodes": [base_node]}},
	]
	for bs in bad_specs:
		var r: Dictionary = _VfxLib.validate_and_compile(bs["spec"])
		var rej: bool = not bool(r.get("ok", true))
		assert_cb.call(rej, "G34-CPU negative control '%s' must hard-reject" % str(bs["name"]))
		ok = ok and rej

	# Clean-room stripped class_name parse of SpriteStackVfx2D.gd
	var raw_src: String = FileAccess.get_file_as_string("res://SpriteStackVfx2D.gd")
	var stripped_src: String = raw_src.replace("class_name SpriteStackVfx2D\n", "")
	var gd := GDScript.new()
	gd.source_code = stripped_src
	var r_err: Error = gd.reload()
	var strip_ok: bool = r_err == OK
	if strip_ok:
		var cr: Dictionary = gd.call("validate_and_compile", "fire_torch") as Dictionary
		var ci: RefCounted = gd.call("create_instance", cr.get("compiled", {}) as Dictionary) as RefCounted
		strip_ok = bool(cr.get("ok", false)) and ci != null and bool(ci.call("is_looping")) and int(ci.call("get_active_count")) > 0
	assert_cb.call(strip_ok, "G34-CPU stripped SpriteStackVfx2D parse/compile failed: err=%d" % int(r_err))
	ok = ok and strip_ok

	_g34_cpu_neg_ok = ok
	return ok


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G34-VK-V168
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	_user_temp_abs = ProjectSettings.globalize_path(USER_TEMP_REL)
	_rm_dir_recursive(_user_temp_abs)
	DirAccess.make_dir_recursive_absolute(_user_temp_abs)
	_solid_manifest = _write_solid_block_fixture(_user_temp_abs)

	_vk_vp = SubViewport.new()
	_vk_vp.name = "G34VulkanVP"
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
	_vk_bg.color = BAYER_BG
	_vk_bg.position = Vector2(-VP_W, -VP_H)
	_vk_bg.size = Vector2(VP_W * 2, VP_H * 2)
	_vk_bg.z_index = -10
	_vk_bg.visible = true
	_vk_vp.add_child(_vk_bg)

	_vk_terr = _VoxelTerrainCanvas2D.new()
	_vk_terr.name = "G34Terrain"
	_vk_terr.z_index = -2
	_vk_terr.visible = false
	_vk_vp.add_child(_vk_terr)
	_vk_terr.load_vsmap_dict(_build_flat_meadow_map())
	_vk_terr.set("animate_water", false)
	_vk_terr.set("animate_air_field", false)
	_vk_terr.set("water_enhanced", false)
	_vk_terr.set("grass_enhanced", false)
	_vk_terr.set_fow_enabled(false)
	_vk_cam.call("setup", _vk_terr)

	_vk_unit = _SpriteStack2D.new()
	_vk_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_unit.use_shared_outline_batch = false
	_vk_unit.shadow_mode = 2
	_vk_unit.auto_animate = false
	_vk_unit.pixel_scale = 2.0
	_vk_unit.yaw_deg = 0.0
	_vk_unit.pitch_deg = 40.0
	_vk_unit.water_reflection_enabled = false
	_vk_unit.position = Vector2.ZERO
	_vk_unit.visible = true
	_vk_vp.add_child(_vk_unit)
	_vk_unit.load_manifest(_solid_manifest)


func _capture_vp() -> Image:
	return _vk_vp.get_texture().get_image()


func _measure_bayer_cutout(assert_cb: Callable) -> bool:
	# burst size=8, ps=2.0 -> interior 16x16 screen px centered at (VP_W/2, VP_H/2)
	# With outline_px=1, exterior border occupies 2px outside that interior square.
	var c := Vector2i(VP_W / 2, VP_H / 2)
	var roi := Rect2i(c.x - 16, c.y - 16, 32, 32)
	var fg_c := Color(0xFE / 255.0, 0xAE / 255.0, 0x34 / 255.0, 1.0)
	var fg_px: int = 0
	var bg_px: int = 0
	var mid_px: int = 0
	var ink_px: int = 0
	var interior_mask: Dictionary = {}
	for y in range(roi.position.y, roi.end.y):
		for x in range(roi.position.x, roi.end.x):
			var col: Color = _img_bayer_on.get_pixel(x, y)
			var base: Color = _img_bayer_base.get_pixel(x, y)
			var d_bg: float = _rgb_dist(col, base)
			var d_fg: float = _rgb_dist(col, fg_c)
			var d_ink: float = _rgb_dist(col, INK_OUTLINE)
			if d_ink < 0.02:
				ink_px += 1
			elif d_fg < 0.05:
				fg_px += 1
				interior_mask[Vector2i(x, y)] = 1
			elif d_bg < 0.02:
				bg_px += 1
				interior_mask[Vector2i(x, y)] = 0
			else:
				mid_px += 1
	# Count adjacent checkerboard transitions inside the burst interior (inner 16x16)
	var inner := Rect2i(c.x - 8, c.y - 8, 16, 16)
	var checker_pairs: int = 0
	for y in range(inner.position.y, inner.end.y):
		for x in range(inner.position.x, inner.end.x):
			var cur: int = int(interior_mask.get(Vector2i(x, y), -1))
			if cur < 0:
				continue
			if x + 1 < inner.end.x:
				var rgt: int = int(interior_mask.get(Vector2i(x + 1, y), -1))
				if rgt >= 0 and rgt != cur:
					checker_pairs += 1
			if y + 1 < inner.end.y:
				var dwn: int = int(interior_mask.get(Vector2i(x, y + 1), -1))
				if dwn >= 0 and dwn != cur:
					checker_pairs += 1
	var ok: bool = fg_px > 0 and bg_px > 0 and mid_px == 0 and checker_pairs >= 32 and ink_px > 0
	assert_cb.call(ok, "G34-VK Bayer4 cutout failed: fg=%d bg=%d mid=%d pairs=%d ink=%d" % [fg_px, bg_px, mid_px, checker_pairs, ink_px])
	return ok


func _measure_behind_ink_glow(assert_cb: Callable) -> bool:
	var c := Vector2i(VP_W / 2, VP_H / 2)
	var roi := Rect2i(c.x - 24, c.y - 24, 48, 48)
	# base_c = #a6a6a6 (~0.651), glow_k = 0.55, alpha = 1.0 -> G_c = 0.651 * 0.55 = 0.358
	# BG_c = 0.45 -> max(BG_c, G_c) + 0.08 = 0.53; additive = 0.45 + 0.358 = 0.808!
	var min_add_thresh: float = maxf(0.45, 0.651 * 0.55) + 0.08
	var add_halo_px: int = 0
	var exact_ink_px: int = 0
	for y in range(roi.position.y, roi.end.y):
		for x in range(roi.position.x, roi.end.x):
			var col: Color = _img_glow_on.get_pixel(x, y)
			if _rgb_dist(col, INK_OUTLINE) < 0.02:
				exact_ink_px += 1
			if col.r > min_add_thresh and col.g > min_add_thresh and col.b > min_add_thresh:
				add_halo_px += 1
	# Ground layer glow over unit body vs outside annulus
	var center_roi := Rect2i(c.x - 10, c.y - 16, 20, 14)
	var center_under_diff: int = _count_diff_pixels(_img_uglow_on, _img_uglow_base, center_roi, 0.02)
	var outer_roi := Rect2i(c.x - 120, c.y - 90, 240, 180)
	var body_excl := Rect2i(c.x - 32, c.y - 44, 64, 64)
	var bright_out_px: int = 0
	for y in range(outer_roi.position.y, outer_roi.end.y):
		for x in range(outer_roi.position.x, outer_roi.end.x):
			if body_excl.has_point(Vector2i(x, y)):
				continue
			var ca: Color = _img_uglow_on.get_pixel(x, y)
			var cb: Color = _img_uglow_base.get_pixel(x, y)
			if ca.r > cb.r + 0.08 and ca.g > cb.g + 0.08 and ca.b > cb.b + 0.08:
				bright_out_px += 1
	var clr_diff: int = _count_diff_pixels(_img_uglow_clr, _img_uglow_base, Rect2i(0, 0, VP_W, VP_H), 0.01)
	var ok: bool = add_halo_px > 16 and exact_ink_px > 0 and center_under_diff == 0 and bright_out_px > 40 and clr_diff == 0
	assert_cb.call(ok, "G34-VK behind-ink glow failed: halo=%d ink=%d cu=%d out_bright=%d clr=%d" % [
		add_halo_px, exact_ink_px, center_under_diff, bright_out_px, clr_diff,
	])
	return ok


func _build_and_load_spritesheet_test(assert_cb: Callable) -> bool:
	var spec_path: String = _user_temp_abs.path_join("fire_torch.vsvfx.json")
	var sheet_dir: String = _user_temp_abs.path_join("sheet_out")
	DirAccess.make_dir_recursive_absolute(sheet_dir)
	var fa := FileAccess.open(spec_path, FileAccess.WRITE)
	if fa == null:
		assert_cb.call(false, "G34-VK failed to write %s" % spec_path)
		return false
	fa.store_string(JSON.stringify({"schema": "vsvfx/1", "extends": "fire_torch"}))
	fa.close()

	var cli_py: String = ProjectSettings.globalize_path("res://").path_join("../../cli.py").simplify_path()
	var output: Array = []
	var exit_code: int = OS.execute("python3", [
		cli_py, "export-spritesheet", spec_path, "--out", sheet_dir, "--fps", "12", "--cell-size", "64",
	], output, true)
	if exit_code != 0:
		assert_cb.call(false, "G34-VK cli.py export-spritesheet failed (%d): %s" % [exit_code, str(output)])
		return false

	var sheet_json: String = ""
	var da := DirAccess.open(sheet_dir)
	if da != null:
		da.list_dir_begin()
		var fn: String = da.get_next()
		while not fn.is_empty():
			if fn.ends_with("_sheet.json"):
				sheet_json = sheet_dir.path_join(fn)
				break
			fn = da.get_next()
		da.list_dir_end()
	if sheet_json.is_empty():
		assert_cb.call(false, "G34-VK missing *_sheet.json in %s" % sheet_dir)
		return false

	var sf: SpriteFrames = _SpriteStack2D.load_spritesheet_as_spriteframes(sheet_json)
	var frame_count: int = sf.get_frame_count(&"default") if sf.has_animation(&"default") else 0
	var meta_ok: bool = frame_count >= 4
	var corners_ok: bool = meta_ok
	var cached_img: Image = null
	for fi in range(frame_count):
		var tx: Texture2D = sf.get_frame_texture(&"default", fi)
		if not (tx is AtlasTexture):
			meta_ok = false
			corners_ok = false
			break
		var at: AtlasTexture = tx as AtlasTexture
		if not (at.atlas is CanvasTexture):
			meta_ok = false
			corners_ok = false
			break
		var ct: CanvasTexture = at.atlas as CanvasTexture
		if ct.texture_filter != CanvasItem.TEXTURE_FILTER_NEAREST:
			meta_ok = false
		if cached_img == null:
			var raw_img: Image = ct.get_image()
			if raw_img == null and ct.diffuse_texture != null:
				raw_img = ct.diffuse_texture.get_image()
			cached_img = raw_img
		if cached_img == null or cached_img.is_empty():
			corners_ok = false
			break
		var reg := Rect2i(at.region)
		var pts: Array[Vector2i] = [
			Vector2i(reg.position.x, reg.position.y),
			Vector2i(reg.end.x - 1, reg.position.y),
			Vector2i(reg.position.x, reg.end.y - 1),
			Vector2i(reg.end.x - 1, reg.end.y - 1),
		]
		for pt in pts:
			if cached_img.get_pixelv(pt).a8 != 0:
				corners_ok = false
				break
		if not corners_ok:
			break
	assert_cb.call(meta_ok and corners_ok, "G34-VK SpriteSheet meta/corners failed: frames=%d meta_ok=%s corners_ok=%s" % [frame_count, str(meta_ok), str(corners_ok)])

	# Setup LINEAR-default SubViewport over opaque magenta for live quad corner test
	_vk_sheet_vp = SubViewport.new()
	_vk_sheet_vp.name = "G34SheetVP"
	_vk_sheet_vp.size = Vector2i(128, 128)
	_vk_sheet_vp.disable_3d = true
	_vk_sheet_vp.transparent_bg = false
	_vk_sheet_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_LINEAR
	_vk_sheet_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vk_sheet_vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	_root_node.add_child(_vk_sheet_vp)

	_vk_sheet_bg = ColorRect.new()
	_vk_sheet_bg.color = CLEAR_MAGENTA
	_vk_sheet_bg.position = Vector2.ZERO
	_vk_sheet_bg.size = Vector2(128, 128)
	_vk_sheet_vp.add_child(_vk_sheet_bg)

	_vk_sheet_sprite = AnimatedSprite2D.new()
	_vk_sheet_sprite.sprite_frames = sf
	_vk_sheet_sprite.animation = &"default"
	_vk_sheet_sprite.frame = 0
	_vk_sheet_sprite.centered = true
	_vk_sheet_sprite.position = Vector2(64, 64)
	_vk_sheet_vp.add_child(_vk_sheet_sprite)

	_vk_sheet_ok_meta = meta_ok and corners_ok
	return _vk_sheet_ok_meta


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	# Phase 1: Bayer 4x4 bimodal cutout & exterior ink (unit hidden, solid contrast BG)
	if _vk_tick == 2:
		_vk_bg.color = BAYER_BG
		_vk_unit.visible = true
		# Hide solid body via scale or use a fresh unit with no manifest? Use empty fresh unit!
		_vk_unit.visible = false
		_vk_fresh_unit = _SpriteStack2D.new()
		_vk_fresh_unit.pixel_scale = 2.0
		_vk_fresh_unit.auto_animate = false
		_vk_fresh_unit.position = Vector2.ZERO
		_vk_vp.add_child(_vk_fresh_unit)
		return false
	if _vk_tick == 4:
		_img_bayer_base = _capture_vp()
		var glow_pre_valid: bool = (_vk_fresh_unit.get("_fx_glow_rid") as RID).is_valid()
		var uglow_pre_valid: bool = (_vk_fresh_unit.get("_fx_under_glow_rid") as RID).is_valid()
		assert_cb.call(not glow_pre_valid and not uglow_pre_valid, "G34-VK glow RIDs must be invalid before glow_k > 0")
		_g34_vk_glow_ok = (not glow_pre_valid) and (not uglow_pre_valid)
		_vk_fresh_unit.play_vfx_tree(_make_bayer_burst_spec(), Vector2.ZERO, null, null, 0.0, Callable(), null, false)
		_vk_fresh_unit.step_fx_and_hit_state(1.233)
		_vk_fresh_unit.set_process(false)
		return false
	if _vk_tick == 6:
		_img_bayer_on = _capture_vp()
		_g34_vk_bayer_ok = _measure_bayer_cutout(assert_cb)
		_vk_fresh_unit.clear_fx()
		# Phase 2a: Behind-ink additive _fx_glow_rid over mid-gray BG=(0.45,0.45,0.45)
		_vk_bg.color = GLOW_BG
		return false
	if _vk_tick == 8:
		_img_glow_base = _capture_vp()
		_vk_fresh_unit.play_vfx_tree(_make_glow_over_spec(), Vector2.ZERO, null, null, 0.0, Callable(), null, false)
		_vk_fresh_unit.step_fx_and_hit_state(0.20)
		_vk_fresh_unit.set_process(false)
		var glow_on_valid: bool = (_vk_fresh_unit.get("_fx_glow_rid") as RID).is_valid()
		assert_cb.call(glow_on_valid, "G34-VK _fx_glow_rid must be valid when glow_k > 0")
		_g34_vk_glow_ok = _g34_vk_glow_ok and glow_on_valid
		return false
	if _vk_tick == 10:
		_img_glow_on = _capture_vp()
		_vk_fresh_unit.clear_fx()
		# Phase 2b: Ground-layer _fx_under_glow_rid behind solid unit body
		_vk_unit.visible = true
		_vk_fresh_unit.visible = false
		return false
	if _vk_tick == 12:
		_img_uglow_base = _capture_vp()
		_vk_unit.play_vfx_tree(_make_glow_ground_spec(), Vector2.ZERO, null, null, 0.0, Callable(), null, false)
		_vk_unit.step_fx_and_hit_state(0.20)
		_vk_unit.set_process(false)
		var uglow_on_valid: bool = (_vk_unit.get("_fx_under_glow_rid") as RID).is_valid()
		assert_cb.call(uglow_on_valid, "G34-VK _fx_under_glow_rid must be valid for ground glow_k > 0")
		_g34_vk_glow_ok = _g34_vk_glow_ok and uglow_on_valid
		return false
	if _vk_tick == 14:
		_img_uglow_on = _capture_vp()
		_vk_unit.stop_vfx_tree(-1, 0.0)
		_vk_unit.clear_fx()
		return false
	if _vk_tick == 16:
		_img_uglow_clr = _capture_vp()
		_g34_vk_glow_ok = _g34_vk_glow_ok and _measure_behind_ink_glow(assert_cb)
		# Phase 3: Live GPU loop periodicity & stop() full decay
		_vk_bg.color = BAYER_BG
		_vk_unit.visible = false
		_vk_fresh_unit.visible = true
		_vk_fresh_unit.clear_fx()
		return false
	if _vk_tick == 18:
		_img_loop_clean = _capture_vp()
		var pr: Dictionary = _vk_fresh_unit.play_vfx_tree("fire_torch", Vector2.ZERO, null, null, 0.0, Callable(), null, false)
		_loop_inst_id = int(pr.get("instance_id", -1))
		_vk_fresh_unit.step_fx_and_hit_state(0.35 * 1.2)
		_vk_fresh_unit.set_process(false)
		return false
	if _vk_tick == 20:
		_img_loop_a = _capture_vp()
		_vk_fresh_unit.step_fx_and_hit_state(0.50 * 1.2) # 0.85 * period
		_vk_fresh_unit.set_process(false)
		return false
	if _vk_tick == 22:
		_img_loop_mid = _capture_vp()
		_vk_fresh_unit.step_fx_and_hit_state(0.50 * 1.2) # 1.35 * period
		_vk_fresh_unit.set_process(false)
		return false
	if _vk_tick == 24:
		_img_loop_b = _capture_vp()
		_vk_fresh_unit.step_fx_and_hit_state(1.0 * 1.2) # 2.35 * period
		_vk_fresh_unit.set_process(false)
		return false
	if _vk_tick == 26:
		_img_loop_c = _capture_vp()
		_vk_fresh_unit.stop_vfx_tree(_loop_inst_id, 0.15)
		_vk_fresh_unit.step_fx_and_hit_state(0.25)
		_vk_fresh_unit.set_process(false)
		return false
	if _vk_tick == 28:
		_img_loop_end = _capture_vp()
		var full := Rect2i(0, 0, VP_W, VP_H)
		var d_ab: int = _count_diff_pixels(_img_loop_a, _img_loop_b, full, 0.01)
		var d_ac: int = _count_diff_pixels(_img_loop_a, _img_loop_c, full, 0.01)
		var d_amid: int = _count_diff_pixels(_img_loop_a, _img_loop_mid, full, 0.02)
		var d_end: int = _count_diff_pixels(_img_loop_end, _img_loop_clean, full, 0.01)
		_g34_vk_loop_ok = d_ab == 0 and d_ac == 0 and d_amid > 20 and d_end == 0
		assert_cb.call(_g34_vk_loop_ok, "G34-VK loop periodicity/stop failed: ab=%d ac=%d amid=%d end=%d" % [d_ab, d_ac, d_amid, d_end])

		# Phase 4: Baked vsvfx/1 transparent SpriteSheet end-to-end load
		_build_and_load_spritesheet_test(assert_cb)
		return false
	if _vk_tick == 30:
		if _vk_sheet_vp != null:
			_img_sheet_on = _vk_sheet_vp.get_texture().get_image()
			# Quad occupies [32..95]x[32..95] centered at (64,64)
			var q_corners: Array[Vector2i] = [
				Vector2i(32, 32), Vector2i(95, 32), Vector2i(32, 95), Vector2i(95, 95),
			]
			var q_corners_ok: bool = true
			for pt in q_corners:
				if _rgb_dist(_img_sheet_on.get_pixelv(pt), CLEAR_MAGENTA) >= 0.02:
					q_corners_ok = false
			var inner_diff: int = 0
			for y in range(32, 96):
				for x in range(32, 96):
					if _rgb_dist(_img_sheet_on.get_pixel(x, y), CLEAR_MAGENTA) > 0.04:
						inner_diff += 1
			_g34_vk_sheet_ok = _vk_sheet_ok_meta and q_corners_ok and inner_diff > 20
			assert_cb.call(_g34_vk_sheet_ok, "G34-VK SpriteSheet quad render failed: meta=%s corners=%s inner=%d" % [
				str(_vk_sheet_ok_meta), str(q_corners_ok), inner_diff,
			])
		else:
			_g34_vk_sheet_ok = false

		# Phase 5: Track B 129x129 terrain telemetry & zero-leak guard
		_vk_fresh_unit.visible = false
		_vk_fresh_unit.clear_fx()
		_vk_bg.visible = false
		_vk_terr.visible = true
		_vk_cam.call("set_camera_state", Vector2.ZERO, 0.0, 40.0, 2.0)
		_vk_unit.set_terrain_binding(_vk_terr.get_terrain_shader_binding())
		_vk_unit.set_unit_world_pos(Vector3(0.0, 0.0, 8.0))
		_vk_unit.position = _vk_terr.call("world_to_canvas_pos", Vector3(0.0, 0.0, 8.0)) as Vector2
		_vk_unit.visible = true
		_vk_unit.play_vfx_tree("fire_torch", Vector2.ZERO, _vk_terr, _vk_cam, 0.0)
		_vk_unit.play_vfx_tree("melee_slash", Vector2.ZERO, _vk_terr, _vk_cam, 0.0)
		return false
	if _vk_tick == 32:
		var tel: Dictionary = _vk_terr.call("get_telemetry") as Dictionary
		_g34_vk_vram = int(tel.get("vram_bytes", -1))
		_g34_vk_dc = int(tel.get("draw_calls", -1))
		assert_cb.call(_g34_vk_vram == EXPECTED_VRAM_BASE, "G34-VK VRAM=%d != %d" % [_g34_vk_vram, EXPECTED_VRAM_BASE])
		assert_cb.call(_g34_vk_dc == 1, "G34-VK DC=%d != 1" % _g34_vk_dc)

		_dispose_vk_nodes()
		_g34_vk_orphans_delta = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_orphans_before)
		assert_cb.call(_g34_vk_orphans_delta == 0, "G34-VK orphan leak: delta=%d" % _g34_vk_orphans_delta)

		_g34_vk_ok = (
			_g34_vk_bayer_ok
			and _g34_vk_glow_ok
			and _g34_vk_loop_ok
			and _g34_vk_sheet_ok
			and _g34_vk_vram == EXPECTED_VRAM_BASE
			and _g34_vk_dc == 1
			and _g34_vk_orphans_delta == 0
		)
		print("PASS G34-VK-V168: bayer=%s glow=%s loop=%s sheet=%s vram=%d dc=%d | orphans_delta=%d" % [
			str(_g34_vk_bayer_ok), str(_g34_vk_glow_ok), str(_g34_vk_loop_ok),
			str(_g34_vk_sheet_ok), _g34_vk_vram, _g34_vk_dc, _g34_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func _dispose_vk_nodes() -> void:
	for u in [_vk_unit, _vk_fresh_unit]:
		if u != null and is_instance_valid(u):
			u.clear_fx()
	_vk_unit = null
	_vk_fresh_unit = null
	_vk_terr = null
	_vk_bg = null
	_vk_cam = null
	_vk_sheet_sprite = null
	_vk_sheet_bg = null
	_free_sync(_vk_sheet_vp)
	_vk_sheet_vp = null
	_free_sync(_vk_vp)
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g34_cpu_ok": _g34_cpu_ok,
		"g34_cpu_ramps_ok": _g34_cpu_ramps_ok,
		"g34_cpu_presets_ok": _g34_cpu_presets_ok,
		"g34_cpu_math_ok": _g34_cpu_math_ok,
		"g34_cpu_loop_ok": _g34_cpu_loop_ok,
		"g34_cpu_act_ok": _g34_cpu_act_ok,
		"g34_cpu_neg_ok": _g34_cpu_neg_ok,
		"g34_cpu_orphans_delta": _g34_cpu_orphans_delta,
		"g34_vk_ok": _g34_vk_ok,
		"g34_vk_bayer_ok": _g34_vk_bayer_ok,
		"g34_vk_glow_ok": _g34_vk_glow_ok,
		"g34_vk_loop_ok": _g34_vk_loop_ok,
		"g34_vk_sheet_ok": _g34_vk_sheet_ok,
		"g34_vk_vram": _g34_vk_vram,
		"g34_vk_dc": _g34_vk_dc,
		"g34_vk_orphans_delta": _g34_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_img_bayer_base = null
	_img_bayer_on = null
	_img_glow_base = null
	_img_glow_on = null
	_img_uglow_base = null
	_img_uglow_on = null
	_img_uglow_clr = null
	_img_loop_clean = null
	_img_loop_a = null
	_img_loop_mid = null
	_img_loop_b = null
	_img_loop_c = null
	_img_loop_end = null
	_img_sheet_on = null
	if _user_temp_abs.is_empty():
		_user_temp_abs = ProjectSettings.globalize_path(USER_TEMP_REL)
	_rm_dir_recursive(_user_temp_abs)
	_root_node = null
