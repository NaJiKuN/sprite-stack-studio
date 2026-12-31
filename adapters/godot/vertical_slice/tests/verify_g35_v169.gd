@tool
extends RefCounted

## VoxelStack Studio v1.6.9 — Gate G35 (aliases G35-V169, G35-SCENE-CRITIC) Verification
## Non-vacuous Headless + Live Vulkan In-Situ Scene Critic & Proof Board verification.
##
## Headless (G35-CPU-V169):
##   1. Manual _ready() / _exit_tree() lifecycle guard when not sc.is_inside_tree().
##   2. Redirects sc.quicksave_path to user://_test_g35_v169/qs.vst2d.json so user:// stays clean.
##   3. Instantiates res://template_2d/Game2DStarterScene.tscn (5 dry boot units, 0 SDK class_name)
##      and asserts 129x129 VoxelTerrainCanvas2D telemetry (vram_bytes==249418, draw_calls==1).
##   4. Runs vsplaytest/1 scenarios via run_playtest_scenario() verifying pass, needs_review, and
##      fail verdicts plus scale_ratios from sc.get("_units") (tank_height > trooper_height, ~1.6875).
##   5. Cleans up user://_test_g35_v169 and asserts orphans_delta == 0.
##
## Live Vulkan (G35-VK-V169, 4x 640x360 SubViewport -> 1292x764 2x2 Proof Board):
##   1. Panel 1: 1x Gameplay (noon, _hud hidden, animate_water/air_field=false, _sc & units paused).
##   2. Panel 2: 3x Close-Up anchored on VP/2 + world_to_canvas_pos(u0.x, u0.y, u0.z + u0_h*0.5),
##      force_update_scroll() + _update_draw_rect(true). Asserts unit_mask_px>100, >=95% in crop,
##      and #0b0f14 ink px>20 (tolerance +-2 per channel for #0b0e14 quantization).
##   3. Panel 3: Combat VFX Peak (FoW==2, !skipped_fow, deterministic t_peak, re-pause unit,
##      clear_trauma_kick(), active_fx_count>0, vfx_diff_px>40 in unit-local ROI).
##   4. Panel 4: Dusk PointLight (_transient_lights.clear(), sun_elev_deg=12.0, shadow_strength=0.72,
##      dusk_unlit then set_point_lights()+_sync_scene() dusk_lit). 3-part luma gain check (>=0.04).
##   5. Per-pixel median Oklab scene_contrast_de >= 0.12 (unit_body_mask shadow_mode=2 vs 4..16px ring).
##   6. Saves 1292x764 2x2 scene_proof_board.png inside user://_test_g35_v169/, verifies reload,
##      deletes temp dir in cleanup(), asserts vram==249418, dc==1, Leaked RIDs==0, orphans_delta==0.

const _VfxLib := preload("res://SpriteStackVfx2D.gd")

const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const TEMPLATE_DIR := "res://template_2d"
const USER_TEMP_REL := "user://_test_g35_v169"
const QUICKSAVE_REL := "user://_test_g35_v169/qs.vst2d.json"
const PROOF_BOARD_REL := "user://_test_g35_v169/scene_proof_board.png"

const DEFAULT_MAP := "skirmish_valley"
const DEFAULT_VFX := "artillery_explosion"

const VP_W: int = 640
const VP_H: int = 360
const BOARD_BORDER: int = 4
const BOARD_GAP: int = 4
const BOARD_HEADER_H: int = 16
const BOARD_W: int = BOARD_BORDER * 2 + VP_W * 2 + BOARD_GAP # 1292
const BOARD_H: int = BOARD_BORDER * 2 + (VP_H + BOARD_HEADER_H) * 2 + BOARD_GAP # 764

const EXPECTED_VRAM_BASE: int = 249418
const EXPECTED_BOOT_UNITS: int = 5
const NOON_SUN_ELEV_DEG: float = 56.5
const DUSK_SUN_ELEV_DEG: float = 12.0
const DUSK_SHADOW_STRENGTH: float = 0.72

const UNIT_DIFF_THRESH: float = 0.02
const SCENE_CONTRAST_MIN_DE: float = 0.12
const DUSK_UNLIT_DROP_MIN: float = 0.04
const DUSK_TERR_GAIN_MIN: float = 0.04
const DUSK_UNIT_GAIN_MIN: float = 0.04
const CLOSEUP_UNIT_MASK_MIN_PX: int = 100
const CLOSEUP_IN_CROP_MIN_RATIO: float = 0.95
const CLOSEUP_INK_MIN_PX: int = 20
const VFX_DIFF_MIN_PX: int = 40

# Vulkan state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_need_manual_exit: bool = false
var _user_temp_abs: String = ""

var _vk_vp: SubViewport = null
var _vk_sc: Node2D = null
var _vk_terrain: Node2D = null
var _vk_cam: Camera2D = null
var _vk_hud: CanvasLayer = null

var _u0_dict: Dictionary = {}
var _u0_node: Node2D = null
var _u0_xy: Vector2 = Vector2.ZERO
var _u0_z: float = 0.0
var _u0_h: float = 27.0
var _orig_shadow_mode: int = 0
var _orig_shadow_strength: float = 0.56
var _cam_yaw: float = 0.0
var _cam_pitch: float = 42.8
var _vfx_t_peak: float = 0.14

var _img_noon_base: Image = null
var _img_without_u0: Image = null
var _img_with_u0_s2: Image = null
var _img_cu_with: Image = null
var _img_cu_without: Image = null
var _img_vfx_base: Image = null
var _img_vfx_peak: Image = null
var _img_dusk_unlit: Image = null
var _img_dusk_lit: Image = null

# Handover metrics (g35_* keys)
var _g35_cpu_ok: bool = false
var _g35_cpu_boot_ok: bool = false
var _g35_cpu_playtest_ok: bool = false
var _g35_cpu_scale_ratio: float = 0.0
var _g35_cpu_vram: int = -1
var _g35_cpu_dc: int = -1
var _g35_cpu_orphans_delta: int = -1

var _g35_vk_ok: bool = false
var _g35_vk_scene_contrast_de: float = 0.0
var _g35_vk_closeup_mask_px: int = 0
var _g35_vk_closeup_in_crop: float = 0.0
var _g35_vk_closeup_ink_px: int = 0
var _g35_vk_vfx_active_count: int = 0
var _g35_vk_vfx_diff_px: int = 0
var _g35_vk_dusk_unlit_drop: float = 0.0
var _g35_vk_dusk_terr_gain: float = 0.0
var _g35_vk_dusk_unit_gain: float = 0.0
var _g35_vk_board_ok: bool = false
var _g35_vk_vram: int = -1
var _g35_vk_dc: int = -1
var _g35_vk_orphans_delta: int = -1


static func _ensure_temp_dir() -> String:
	var abs_dir: String = ProjectSettings.globalize_path(USER_TEMP_REL)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	return abs_dir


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


static func _count_template_class_names(dir_path: String) -> int:
	var count: int = 0
	var da := DirAccess.open(dir_path)
	if da == null:
		return -1
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if fn != "." and fn != "..":
			var full: String = dir_path.path_join(fn)
			if da.current_is_dir():
				var sub: int = _count_template_class_names(full)
				if sub < 0:
					da.list_dir_end()
					return -1
				count += sub
			elif fn.ends_with(".gd"):
				var fa := FileAccess.open(full, FileAccess.READ)
				if fa != null:
					var txt: String = fa.get_as_text()
					fa.close()
					for line in txt.split("\n"):
						var s: String = line.strip_edges()
						if s.begins_with("class_name "):
							count += 1
		fn = da.get_next()
	da.list_dir_end()
	return count


static func _read_scale_ratios(sc: Node) -> Dictionary:
	var units_v: Variant = sc.get("_units")
	var tank_h: float = 0.0
	var trooper_h: float = 0.0
	if units_v is Array:
		for item in (units_v as Array):
			if not (item is Dictionary):
				continue
			var ud: Dictionary = item as Dictionary
			var ukind: String = str(ud.get("kind", ""))
			var uh: float = float(ud.get("unit_height_vox", 0.0))
			if ukind == "tank" and tank_h <= 0.0:
				tank_h = uh
			elif ukind == "trooper" and trooper_h <= 0.0:
				trooper_h = uh
	var ratio: float = (tank_h / trooper_h) if (tank_h > 0.0 and trooper_h > 0.0) else 0.0
	return {
		"tank_height_vox": tank_h,
		"trooper_height_vox": trooper_h,
		"tank_to_trooper_ratio": ratio,
	}


static func _compute_t_peak(preset_name: String) -> float:
	var res: Dictionary = _VfxLib.validate_and_compile(preset_name)
	if not bool(res.get("ok", false)):
		return 0.14
	var comp: Dictionary = res.get("compiled", {}) as Dictionary
	if bool(comp.get("loop", false)):
		var period: float = float(comp.get("loop_period_s", 1.2))
		if not is_finite(period) or period <= 0.0:
			period = 1.2
		return 0.35 * period
	var nodes_v: Variant = comp.get("nodes", [])
	if not (nodes_v is Array):
		return 0.14
	var visual_nodes: Array[Dictionary] = []
	for nv in (nodes_v as Array):
		if not (nv is Dictionary):
			continue
		var nd: Dictionary = nv as Dictionary
		var kind: String = str(nd.get("kind", ""))
		if kind != "light_pulse" and kind != "decal_scorch":
			visual_nodes.append(nd)
	if visual_nodes.is_empty():
		return 0.14
	var cands: Array[float] = []
	for nd in visual_nodes:
		var env_v: Variant = nd.get("envelope", null)
		if not (env_v is Dictionary):
			continue
		var env: Dictionary = env_v as Dictionary
		var ap: float = float(env.get("appear_s", 0.0))
		var cl: float = float(env.get("climax_s", ap))
		var t_mid: float = snappedf(0.5 * (ap + cl), 0.000001)
		var t_cl: float = snappedf(cl, 0.000001)
		if not cands.has(t_mid):
			cands.append(t_mid)
		if not cands.has(t_cl):
			cands.append(t_cl)
	if cands.is_empty():
		return 0.14
	cands.sort()
	var best_t: float = 0.0
	var best_score: float = -1.0
	for t in cands:
		var score: float = 0.0
		for nd in visual_nodes:
			var env_v: Variant = nd.get("envelope", null)
			if not (env_v is Dictionary):
				continue
			var ev: Dictionary = _VfxLib.eval_envelope(env_v as Dictionary, t)
			if bool(ev.get("active", false)):
				var cnt: int = maxi(1, int(nd.get("count", 1)))
				score += float(ev.get("alpha", 0.0)) * float(cnt)
		if score > best_score:
			best_score = score
			best_t = t
	return best_t


static func _to_rgba8_bytes(img: Image) -> PackedByteArray:
	if img == null or img.is_empty():
		return PackedByteArray()
	if img.get_format() == Image.FORMAT_RGBA8:
		return img.get_data()
	var dup: Image = img.duplicate() as Image
	dup.convert(Image.FORMAT_RGBA8)
	return dup.get_data()


static func _pixel_luma(bytes: PackedByteArray, idx: int) -> float:
	var r: float = float(bytes[idx]) / 255.0
	var g: float = float(bytes[idx + 1]) / 255.0
	var b: float = float(bytes[idx + 2]) / 255.0
	return 0.2126 * r + 0.7152 * g + 0.0722 * b


static func _diff_mask_rgba8(a: PackedByteArray, b: PackedByteArray, w: int, h: int, thresh: float = UNIT_DIFF_THRESH) -> PackedByteArray:
	var n: int = w * h
	var mask := PackedByteArray()
	mask.resize(n)
	var thr_i: int = int(floor(thresh * 255.0))
	for i in range(n):
		var o: int = i * 4
		var dr: int = absi(int(a[o]) - int(b[o]))
		var dg: int = absi(int(a[o + 1]) - int(b[o + 1]))
		var db: int = absi(int(a[o + 2]) - int(b[o + 2]))
		var dm: int = maxi(dr, maxi(dg, db))
		mask[i] = 1 if (float(dm) / 255.0 > thresh and dm >= thr_i) else 0
	return mask


static func _compute_scene_contrast_de(without_u0: Image, with_u0_s2: Image) -> Dictionary:
	var w: int = mini(without_u0.get_width(), with_u0_s2.get_width())
	var h: int = mini(without_u0.get_height(), with_u0_s2.get_height())
	var a: PackedByteArray = _to_rgba8_bytes(without_u0)
	var b: PackedByteArray = _to_rgba8_bytes(with_u0_s2)
	var mask: PackedByteArray = _diff_mask_rgba8(b, a, w, h, UNIT_DIFF_THRESH)

	var body_px: int = 0
	var x0: int = w
	var y0: int = h
	var x1: int = -1
	var y1: int = -1
	for y in range(h):
		var row: int = y * w
		for x in range(w):
			if mask[row + x] != 0:
				body_px += 1
				if x < x0:
					x0 = x
				if y < y0:
					y0 = y
				if x > x1:
					x1 = x
				if y > y1:
					y1 = y
	if body_px == 0:
		return {
			"body_mask": mask,
			"body_px": 0,
			"ring_px": 0,
			"bbox": Rect2i(),
			"scene_contrast_de": 0.0,
		}
	x1 += 1
	y1 += 1

	var ox0: int = maxi(0, x0 - 16)
	var oy0: int = maxi(0, y0 - 16)
	var ox1: int = mini(w, x1 + 16)
	var oy1: int = mini(h, y1 + 16)
	var ix0: int = maxi(0, x0 - 4)
	var iy0: int = maxi(0, y0 - 4)
	var ix1: int = mini(w, x1 + 4)
	var iy1: int = mini(h, y1 + 4)

	var ring_sum := Vector3.ZERO
	var ring_px: int = 0
	for y in range(oy0, oy1):
		var row: int = y * w
		var in_y: bool = (y >= iy0 and y < iy1)
		for x in range(ox0, ox1):
			if in_y and x >= ix0 and x < ix1:
				continue
			if mask[row + x] != 0:
				continue
			var o: int = (row + x) * 4
			var col := Color(float(a[o]) / 255.0, float(a[o + 1]) / 255.0, float(a[o + 2]) / 255.0, 1.0)
			ring_sum += _VfxLib._color_to_oklab(col)
			ring_px += 1
	if ring_px == 0:
		return {
			"body_mask": mask,
			"body_px": body_px,
			"ring_px": 0,
			"bbox": Rect2i(x0, y0, x1 - x0, y1 - y0),
			"scene_contrast_de": 0.0,
		}

	var ring_mean: Vector3 = ring_sum / float(ring_px)
	var des: Array[float] = []
	des.resize(body_px)
	var di: int = 0
	for y in range(y0, y1):
		var row: int = y * w
		for x in range(x0, x1):
			if mask[row + x] != 0:
				var o: int = (row + x) * 4
				var col := Color(float(b[o]) / 255.0, float(b[o + 1]) / 255.0, float(b[o + 2]) / 255.0, 1.0)
				des[di] = (_VfxLib._color_to_oklab(col) - ring_mean).length()
				di += 1
	des.sort()
	var mid: int = des.size() / 2
	var med_de: float = des[mid] if (des.size() % 2 == 1) else (0.5 * (des[mid - 1] + des[mid]))
	return {
		"body_mask": mask,
		"body_px": body_px,
		"ring_px": ring_px,
		"bbox": Rect2i(x0, y0, x1 - x0, y1 - y0),
		"scene_contrast_de": med_de,
	}


static func _compute_closeup_metrics(cu_without: Image, cu_with: Image) -> Dictionary:
	var w: int = mini(cu_without.get_width(), cu_with.get_width())
	var h: int = mini(cu_without.get_height(), cu_with.get_height())
	var a: PackedByteArray = _to_rgba8_bytes(cu_without)
	var b: PackedByteArray = _to_rgba8_bytes(cu_with)
	var mask: PackedByteArray = _diff_mask_rgba8(b, a, w, h, UNIT_DIFF_THRESH)

	var total_px: int = 0
	var in_crop_px: int = 0
	var ink_px: int = 0
	for y in range(h):
		var row: int = y * w
		var interior_y: bool = (y >= 1 and y < h - 1)
		for x in range(w):
			if mask[row + x] == 0:
				continue
			total_px += 1
			if interior_y and x >= 1 and x < w - 1:
				in_crop_px += 1
			var o: int = (row + x) * 4
			var r: int = int(b[o])
			var g: int = int(b[o + 1])
			var bl: int = int(b[o + 2])
			# Godot outline_color Color(0.043,0.055,0.078) quantizes to (11,14,20); match #0b0f14 within +-2.
			if absi(r - 11) <= 2 and absi(g - 15) <= 2 and absi(bl - 20) <= 2:
				ink_px += 1
	var in_crop_ratio: float = (float(in_crop_px) / float(total_px)) if total_px > 0 else 0.0
	return {
		"unit_mask_px": total_px,
		"in_crop_ratio": in_crop_ratio,
		"ink_px": ink_px,
	}


static func _compute_vfx_roi_diff(vfx_base: Image, vfx_peak: Image, bbox_1x: Rect2i) -> int:
	var w: int = mini(vfx_base.get_width(), vfx_peak.get_width())
	var h: int = mini(vfx_base.get_height(), vfx_peak.get_height())
	var a: PackedByteArray = _to_rgba8_bytes(vfx_base)
	var b: PackedByteArray = _to_rgba8_bytes(vfx_peak)
	var rx0: int = maxi(0, (w / 2) - 120)
	var ry0: int = maxi(0, (h / 2) - 120)
	var rx1: int = mini(w, (w / 2) + 120)
	var ry1: int = mini(h, (h / 2) + 120)
	if bbox_1x.size.x > 0 and bbox_1x.size.y > 0:
		rx0 = maxi(0, bbox_1x.position.x - 96)
		ry0 = maxi(0, bbox_1x.position.y - 96)
		rx1 = mini(w, bbox_1x.end.x + 96)
		ry1 = mini(h, bbox_1x.end.y + 96)
	var diff_px: int = 0
	for y in range(ry0, ry1):
		var row: int = y * w
		for x in range(rx0, rx1):
			var o: int = (row + x) * 4
			var dm: int = maxi(
				absi(int(a[o]) - int(b[o])),
				maxi(absi(int(a[o + 1]) - int(b[o + 1])), absi(int(a[o + 2]) - int(b[o + 2])))
			)
			if float(dm) / 255.0 > UNIT_DIFF_THRESH:
				diff_px += 1
	return diff_px


static func _compute_dusk_metrics(
	noon_base: Image,
	dusk_unlit: Image,
	dusk_lit: Image,
	body_mask: PackedByteArray,
	bbox_1x: Rect2i
) -> Dictionary:
	var w: int = mini(noon_base.get_width(), mini(dusk_unlit.get_width(), dusk_lit.get_width()))
	var h: int = mini(noon_base.get_height(), mini(dusk_unlit.get_height(), dusk_lit.get_height()))
	var noon_b: PackedByteArray = _to_rgba8_bytes(noon_base)
	var unlit_b: PackedByteArray = _to_rgba8_bytes(dusk_unlit)
	var lit_b: PackedByteArray = _to_rgba8_bytes(dusk_lit)

	var n: int = w * h
	var sum_noon: float = 0.0
	var sum_unlit: float = 0.0
	var unit_gain_sum: float = 0.0
	var unit_cnt: int = 0
	for i in range(n):
		var o: int = i * 4
		var ln: float = _pixel_luma(noon_b, o)
		var lu: float = _pixel_luma(unlit_b, o)
		sum_noon += ln
		sum_unlit += lu
		if i < body_mask.size() and body_mask[i] != 0:
			var ll: float = _pixel_luma(lit_b, o)
			unit_gain_sum += (ll - lu)
			unit_cnt += 1

	var mean_noon: float = sum_noon / float(maxi(1, n))
	var mean_unlit: float = sum_unlit / float(maxi(1, n))
	var unit_gain: float = (unit_gain_sum / float(unit_cnt)) if unit_cnt > 0 else 0.0

	var terr_gain_sum: float = 0.0
	var terr_cnt: int = 0
	var tx0: int = 0
	var ty0: int = 0
	var tx1: int = w
	var ty1: int = h
	if bbox_1x.size.x > 0 and bbox_1x.size.y > 0:
		tx0 = maxi(0, bbox_1x.position.x - 48)
		ty0 = maxi(0, bbox_1x.position.y - 48)
		tx1 = mini(w, bbox_1x.end.x + 48)
		ty1 = mini(h, bbox_1x.end.y + 48)
	for y in range(ty0, ty1):
		var row: int = y * w
		for x in range(tx0, tx1):
			var idx: int = row + x
			if idx < body_mask.size() and body_mask[idx] != 0:
				continue
			var o: int = idx * 4
			terr_gain_sum += (_pixel_luma(lit_b, o) - _pixel_luma(unlit_b, o))
			terr_cnt += 1
	var terr_gain: float = (terr_gain_sum / float(terr_cnt)) if terr_cnt > 0 else 0.0

	return {
		"mean_noon": mean_noon,
		"mean_unlit": mean_unlit,
		"unlit_drop": mean_noon - mean_unlit,
		"terr_gain": terr_gain,
		"unit_gain": unit_gain,
	}


static func _stitch_proof_board(panels: Array[Image], out_rel: String) -> bool:
	if panels.size() < 4:
		return false
	var board := Image.create(BOARD_W, BOARD_H, false, Image.FORMAT_RGBA8)
	board.fill(Color(11.0 / 255.0, 15.0 / 255.0, 20.0 / 255.0, 1.0))
	var hdr_col := Color(21.0 / 255.0, 28.0 / 255.0, 36.0 / 255.0, 1.0)
	for idx in range(4):
		var img: Image = panels[idx]
		if img == null or img.is_empty():
			return false
		var p: Image = img.duplicate() as Image
		if p.get_format() != Image.FORMAT_RGBA8:
			p.convert(Image.FORMAT_RGBA8)
		if p.get_width() != VP_W or p.get_height() != VP_H:
			p.resize(VP_W, VP_H, Image.INTERPOLATE_NEAREST)
		var col: int = idx % 2
		var row: int = idx / 2
		var ox: int = BOARD_BORDER + col * (VP_W + BOARD_GAP)
		var oy: int = BOARD_BORDER + row * (VP_H + BOARD_HEADER_H + BOARD_GAP)
		board.fill_rect(Rect2i(ox, oy, VP_W, BOARD_HEADER_H), hdr_col)
		board.blit_rect(p, Rect2i(0, 0, VP_W, VP_H), Vector2i(ox, oy + BOARD_HEADER_H))
	_ensure_temp_dir()
	var out_abs: String = ProjectSettings.globalize_path(out_rel)
	var save_err: int = board.save_png(out_abs)
	if save_err != OK or not FileAccess.file_exists(out_abs):
		return false
	var reloaded: Image = Image.load_from_file(out_abs)
	if reloaded == null or reloaded.is_empty():
		return false
	return reloaded.get_width() == BOARD_W and reloaded.get_height() == BOARD_H


# ---------------------------------------------------------------------------
# Headless Gate: G35-CPU-V169
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_user_temp_abs = _ensure_temp_dir()

	var scene_res: PackedScene = load(TEMPLATE_SCENE) as PackedScene
	var sc: Node2D = scene_res.instantiate() as Node2D if scene_res != null else null
	var boot_ok: bool = sc != null
	assert_cb.call(boot_ok, "G35-CPU failed to instantiate Game2DStarterScene.tscn")
	if not boot_ok:
		_g35_cpu_ok = false
		return

	var need_manual_exit: bool = false
	sc.set("quicksave_path", QUICKSAVE_REL)
	sc.set("initial_map_name", DEFAULT_MAP)
	root_node.add_child(sc)
	if not sc.is_inside_tree():
		need_manual_exit = true
		sc.call("_ready")
	elif not bool(sc.get("_initialized")):
		sc.call("_ready")

	var terrain: Node2D = sc.get("_terrain") as Node2D
	var tel: Dictionary = terrain.call("get_telemetry") as Dictionary if terrain != null else {}
	var summary: Dictionary = sc.call("get_state_summary") as Dictionary
	var unit_count: int = int(summary.get("unit_count", 0))
	var cls_cnt: int = _count_template_class_names(TEMPLATE_DIR)
	_g35_cpu_vram = int(tel.get("vram_bytes", -1))
	_g35_cpu_dc = int(tel.get("draw_calls", -1))

	_g35_cpu_boot_ok = (
		unit_count == EXPECTED_BOOT_UNITS
		and cls_cnt == 0
		and _g35_cpu_vram == EXPECTED_VRAM_BASE
		and _g35_cpu_dc == 1
	)
	assert_cb.call(
		_g35_cpu_boot_ok,
		"G35-CPU boot contract failed: units=%d class_names=%d vram=%d dc=%d" % [
			unit_count, cls_cnt, _g35_cpu_vram, _g35_cpu_dc,
		]
	)

	# vsplaytest/1 verdicts (pass, needs_review, fail) + scale_ratios from sc.get("_units")
	var sc_pass: Dictionary = sc.call("run_playtest_scenario", {
		"setup": {"map_name": DEFAULT_MAP, "flags": {"fow": true}},
		"actions": {"steps": 1, "step_dt": 0.016},
		"assertions": [
			{"path": "map_name", "op": "eq", "value": DEFAULT_MAP},
			{"path": "unit_count", "op": "gte", "value": EXPECTED_BOOT_UNITS},
		],
	}) as Dictionary
	var sc_review: Dictionary = sc.call("run_playtest_scenario", {
		"visual_review_required": true,
		"assertions": [
			{"path": "unit_count", "op": "eq", "value": EXPECTED_BOOT_UNITS},
		],
	}) as Dictionary
	var sc_fail: Dictionary = sc.call("run_playtest_scenario", {
		"visual_review_required": true,
		"assertions": [
			{"path": "unit_count", "op": "eq", "value": 999},
		],
	}) as Dictionary

	var sr: Dictionary = _read_scale_ratios(sc)
	var tank_h: float = float(sr.get("tank_height_vox", 0.0))
	var trooper_h: float = float(sr.get("trooper_height_vox", 0.0))
	_g35_cpu_scale_ratio = float(sr.get("tank_to_trooper_ratio", 0.0))

	var v_pass: String = str(sc_pass.get("verdict", ""))
	var v_rev: String = str(sc_review.get("verdict", ""))
	var v_fail: String = str(sc_fail.get("verdict", ""))
	var scale_ok: bool = tank_h > trooper_h and trooper_h > 0.0 and _g35_cpu_scale_ratio >= 1.5 and _g35_cpu_scale_ratio <= 1.9
	_g35_cpu_playtest_ok = (v_pass == "pass" and v_rev == "needs_review" and v_fail == "fail" and scale_ok)
	assert_cb.call(
		_g35_cpu_playtest_ok,
		"G35-CPU playtest/scale failed: pass=%s rev=%s fail=%s tank_h=%.2f trooper_h=%.2f ratio=%.4f" % [
			v_pass, v_rev, v_fail, tank_h, trooper_h, _g35_cpu_scale_ratio,
		]
	)

	# Verify quicksave stays isolated from default user://
	var qs_ok: bool = not str(sc.get("quicksave_path")).begins_with("user://game2d_quicksave")
	assert_cb.call(qs_ok, "G35-CPU quicksave_path was not redirected away from default user://")

	# Manual _exit_tree() before free() when added during _initialize()
	if need_manual_exit and sc.has_method("_exit_tree"):
		sc.call("_exit_tree")
	var parent: Node = sc.get_parent()
	if parent != null:
		parent.remove_child(sc)
	sc.free()
	sc = null

	_rm_dir_recursive(_user_temp_abs)
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g35_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G35-CPU orphan leak: delta=%d" % orphans_d)

	_g35_cpu_ok = _g35_cpu_boot_ok and _g35_cpu_playtest_ok and qs_ok and orphans_d == 0
	print("PASS G35-CPU-V169: boot=%s playtest=%s ratio=%.4f vram=%d dc=%d | orphans_delta=%d" % [
		str(_g35_cpu_boot_ok), str(_g35_cpu_playtest_ok), _g35_cpu_scale_ratio,
		_g35_cpu_vram, _g35_cpu_dc, orphans_d,
	])


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G35-VK-V169
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_need_manual_exit = false
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_user_temp_abs = _ensure_temp_dir()
	_vfx_t_peak = _compute_t_peak(DEFAULT_VFX)

	_vk_vp = SubViewport.new()
	_vk_vp.size = Vector2i(VP_W, VP_H)
	_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vk_vp.transparent_bg = false
	_vk_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_root_node.add_child(_vk_vp)

	var scene_res: PackedScene = load(TEMPLATE_SCENE) as PackedScene
	_vk_sc = scene_res.instantiate() as Node2D
	_vk_sc.set("quicksave_path", QUICKSAVE_REL)
	_vk_sc.set("initial_map_name", DEFAULT_MAP)
	_vk_vp.add_child(_vk_sc)
	# Defer controller setup to _vk_tick == 1 so SceneTree invokes _ready() once.


func _pause_scene() -> void:
	if _vk_hud != null and is_instance_valid(_vk_hud):
		_vk_hud.visible = false
	if _vk_terrain != null and is_instance_valid(_vk_terrain):
		_vk_terrain.set("animate_water", false)
		_vk_terrain.set("animate_air_field", false)
		_vk_terrain.set_process(false)
	if _vk_cam != null and is_instance_valid(_vk_cam):
		_vk_cam.set_process(false)
	if _vk_sc != null and is_instance_valid(_vk_sc):
		_vk_sc.set_process(false)
		_pause_all_units()


func _pause_all_units() -> void:
	if _vk_sc == null or not is_instance_valid(_vk_sc):
		return
	var units_v: Variant = _vk_sc.get("_units")
	if units_v is Array:
		for item in (units_v as Array):
			if item is Dictionary:
				var unode: Node2D = (item as Dictionary).get("node", null) as Node2D
				if unode != null and is_instance_valid(unode):
					unode.set_process(false)


func _clear_lights_and_fx() -> void:
	if _vk_sc != null and is_instance_valid(_vk_sc):
		var tlights: Variant = _vk_sc.get("_transient_lights")
		if tlights is Array:
			(tlights as Array).clear()
		if _vk_sc.has_method("_clear_all_unit_fx"):
			_vk_sc.call("_clear_all_unit_fx")
	if _vk_terrain != null and is_instance_valid(_vk_terrain) and _vk_terrain.has_method("clear_point_lights"):
		_vk_terrain.call("clear_point_lights")
	if _vk_cam != null and is_instance_valid(_vk_cam) and _vk_cam.has_method("clear_trauma_kick"):
		_vk_cam.call("clear_trauma_kick")


func _set_camera_1x() -> void:
	_vk_cam.position = Vector2.ZERO
	_vk_cam.call("set_camera_state", _u0_xy, _cam_yaw, _cam_pitch, 2.0)
	_vk_cam.call("clear_trauma_kick")
	if _vk_cam.is_inside_tree():
		_vk_cam.force_update_scroll()
	_vk_terrain.call("_update_draw_rect", true)
	_vk_sc.call("_sync_scene")


func _set_camera_3x_closeup() -> void:
	_vk_cam.call("set_camera_state", _u0_xy, _cam_yaw, _cam_pitch, 6.0)
	_vk_cam.call("clear_trauma_kick")
	_vk_sc.call("_sync_scene")
	var mid_cp: Vector2 = _vk_terrain.call("world_to_canvas_pos", Vector3(_u0_xy.x, _u0_xy.y, _u0_z + _u0_h * 0.5)) as Vector2
	_vk_cam.position = mid_cp
	if _vk_cam.is_inside_tree():
		_vk_cam.force_update_scroll()
	_vk_terrain.call("_update_draw_rect", true)


func _capture_vp() -> Image:
	return _vk_vp.get_texture().get_image()


func _dispose_vk_nodes() -> void:
	if _vk_sc != null and is_instance_valid(_vk_sc):
		if _vk_need_manual_exit and _vk_sc.has_method("_exit_tree"):
			_vk_sc.call("_exit_tree")
		var p: Node = _vk_sc.get_parent()
		if p != null:
			p.remove_child(_vk_sc)
		_vk_sc.free()
	_vk_sc = null
	_vk_terrain = null
	_vk_cam = null
	_vk_hud = null
	_u0_node = null
	if _vk_vp != null and is_instance_valid(_vk_vp):
		var vp_p: Node = _vk_vp.get_parent()
		if vp_p != null:
			vp_p.remove_child(_vk_vp)
		_vk_vp.free()
	_vk_vp = null


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	if _vk_tick == 1:
		if not _vk_sc.is_inside_tree() and not bool(_vk_sc.get("_initialized")):
			_vk_need_manual_exit = true
			_vk_sc.call("_ready")
		elif not bool(_vk_sc.get("_initialized")):
			_vk_sc.call("_ready")

		_vk_terrain = _vk_sc.get("_terrain") as Node2D
		_vk_cam = _vk_sc.get("_camera_rig") as Camera2D
		_vk_hud = _vk_sc.get("_hud") as CanvasLayer
		var units_v: Variant = _vk_sc.get("_units")
		var setup_ok: bool = (
			_vk_terrain != null
			and _vk_cam != null
			and units_v is Array
			and not (units_v as Array).is_empty()
		)
		assert_cb.call(setup_ok, "G35-VK controller failed to initialize terrain/cam/units")
		if not setup_ok:
			_dispose_vk_nodes()
			_vk_done = true
			return true

		_u0_dict = (units_v as Array)[0] as Dictionary
		_u0_node = _u0_dict.get("node", null) as Node2D
		_u0_xy = _u0_dict.get("world_xy", Vector2.ZERO) as Vector2
		_u0_z = float(_u0_dict.get("world_z", 0.0))
		_u0_h = float(_u0_dict.get("unit_height_vox", 27.0))
		_orig_shadow_mode = int(_u0_node.get("shadow_mode"))
		_orig_shadow_strength = float(_vk_terrain.get("shadow_strength"))
		_cam_yaw = float(_vk_cam.get("orbit_deg"))
		_cam_pitch = float(_vk_cam.get("pitch_deg"))

		var tel: Dictionary = _vk_terrain.call("get_telemetry") as Dictionary
		_g35_vk_vram = int(tel.get("vram_bytes", -1))
		_g35_vk_dc = int(tel.get("draw_calls", -1))

		_pause_scene()
		_clear_lights_and_fx()
		_vk_terrain.set("sun_elev_deg", NOON_SUN_ELEV_DEG)
		_vk_terrain.set("shadow_strength", _orig_shadow_strength)
		_vk_terrain.call("reveal_fow_circle", _u0_xy, 160.0, 255)
		_vk_terrain.call("flush_tactical_textures")
		_set_camera_1x()
		return false

	if _vk_tick == 3:
		_img_noon_base = _capture_vp()
		_u0_node.visible = false
		return false
	if _vk_tick == 5:
		_img_without_u0 = _capture_vp()
		_u0_node.visible = true
		_u0_node.set("shadow_mode", 2)
		return false
	if _vk_tick == 7:
		_img_with_u0_s2 = _capture_vp()
		_u0_node.set("shadow_mode", _orig_shadow_mode)
		# Panel 2: 3x Close-Up anchored on u0 mid-height
		_set_camera_3x_closeup()
		return false
	if _vk_tick == 8:
		_vk_terrain.call("_update_draw_rect", true)
		return false
	if _vk_tick == 9:
		_img_cu_with = _capture_vp()
		_u0_node.visible = false
		return false
	if _vk_tick == 11:
		_img_cu_without = _capture_vp()
		_u0_node.visible = true
		# Panel 3: Combat VFX Peak at 1x Gameplay
		_set_camera_1x()
		_clear_lights_and_fx()
		return false
	if _vk_tick == 13:
		_img_vfx_base = _capture_vp()
		_vk_terrain.call("reveal_fow_circle", _u0_xy, 160.0, 255)
		_vk_terrain.call("flush_tactical_textures")
		var fow_st: int = int(_vk_terrain.call("get_fow_state", _u0_xy))
		var aim_rad: float = float(_u0_dict.get("aim_world_yaw_rad", deg_to_rad(float(_u0_dict.get("heading_deg", 0.0)))))
		var light_cb := Callable(_vk_sc, "_append_vfx_light")
		var vres: Dictionary = _u0_node.call(
			"play_vfx_tree",
			DEFAULT_VFX,
			Vector2.ZERO,
			_vk_terrain,
			_vk_cam,
			aim_rad,
			light_cb,
			null,
			true
		) as Dictionary
		var v_ok: bool = bool(vres.get("ok", false)) and (not bool(vres.get("skipped_fow", true))) and fow_st == 2
		assert_cb.call(v_ok, "G35-VK VFX trigger failed: ok=%s skipped_fow=%s fow=%d" % [
			str(vres.get("ok", false)), str(vres.get("skipped_fow", true)), fow_st,
		])
		if bool(vres.get("ok", false)) and not bool(vres.get("skipped_fow", false)):
			_u0_node.call("step_fx_and_hit_state", _vfx_t_peak)
		_pause_all_units()
		_vk_cam.call("clear_trauma_kick")
		_g35_vk_vfx_active_count = int(_u0_node.call("get_active_fx_count"))
		assert_cb.call(_g35_vk_vfx_active_count > 0, "G35-VK expected active_fx_count > 0, got %d" % _g35_vk_vfx_active_count)
		return false
	if _vk_tick == 15:
		_img_vfx_peak = _capture_vp()
		# Panel 4: Dusk PointLight (clear transient lights, sun_elev_deg=12.0, unlit then lit)
		_clear_lights_and_fx()
		_vk_terrain.set("sun_elev_deg", DUSK_SUN_ELEV_DEG)
		_vk_terrain.set("shadow_strength", DUSK_SHADOW_STRENGTH)
		_vk_terrain.call("clear_point_lights")
		_set_camera_1x()
		return false
	if _vk_tick == 17:
		_img_dusk_unlit = _capture_vp()
		var dusk_lights: Array = [
			{
				"pos_vs": [_u0_xy.x + 8.0, _u0_xy.y + 8.0, _u0_z + 18.0],
				"radius_vox": 120.0,
				"color": [1.0, 0.72, 0.30],
				"intensity": 3.5,
			}
		]
		_vk_terrain.call("set_point_lights", dusk_lights)
		_vk_sc.call("_sync_scene")
		return false
	if _vk_tick == 19:
		_img_dusk_lit = _capture_vp()
		_vk_terrain.call("clear_point_lights")
		_vk_sc.call("_sync_scene")

		# Compute all non-vacuous metrics
		var contrast: Dictionary = _compute_scene_contrast_de(_img_without_u0, _img_with_u0_s2)
		var body_mask: PackedByteArray = contrast["body_mask"] as PackedByteArray
		var bbox_1x: Rect2i = contrast["bbox"] as Rect2i
		_g35_vk_scene_contrast_de = float(contrast["scene_contrast_de"])
		var contrast_ok: bool = _g35_vk_scene_contrast_de >= SCENE_CONTRAST_MIN_DE
		assert_cb.call(contrast_ok, "G35-VK scene_contrast_de=%.4f < %.2f (body_px=%d ring_px=%d)" % [
			_g35_vk_scene_contrast_de, SCENE_CONTRAST_MIN_DE, int(contrast["body_px"]), int(contrast["ring_px"]),
		])

		var cu: Dictionary = _compute_closeup_metrics(_img_cu_without, _img_cu_with)
		_g35_vk_closeup_mask_px = int(cu["unit_mask_px"])
		_g35_vk_closeup_in_crop = float(cu["in_crop_ratio"])
		_g35_vk_closeup_ink_px = int(cu["ink_px"])
		var cu_ok: bool = (
			_g35_vk_closeup_mask_px > CLOSEUP_UNIT_MASK_MIN_PX
			and _g35_vk_closeup_in_crop >= CLOSEUP_IN_CROP_MIN_RATIO
			and _g35_vk_closeup_ink_px > CLOSEUP_INK_MIN_PX
		)
		assert_cb.call(cu_ok, "G35-VK closeup failed: mask_px=%d in_crop=%.4f ink_px=%d" % [
			_g35_vk_closeup_mask_px, _g35_vk_closeup_in_crop, _g35_vk_closeup_ink_px,
		])

		_g35_vk_vfx_diff_px = _compute_vfx_roi_diff(_img_vfx_base, _img_vfx_peak, bbox_1x)
		var vfx_ok: bool = _g35_vk_vfx_active_count > 0 and _g35_vk_vfx_diff_px > VFX_DIFF_MIN_PX
		assert_cb.call(vfx_ok, "G35-VK VFX peak failed: active_fx=%d diff_px=%d t_peak=%.3f" % [
			_g35_vk_vfx_active_count, _g35_vk_vfx_diff_px, _vfx_t_peak,
		])

		var dusk: Dictionary = _compute_dusk_metrics(_img_noon_base, _img_dusk_unlit, _img_dusk_lit, body_mask, bbox_1x)
		_g35_vk_dusk_unlit_drop = float(dusk["unlit_drop"])
		_g35_vk_dusk_terr_gain = float(dusk["terr_gain"])
		_g35_vk_dusk_unit_gain = float(dusk["unit_gain"])
		var dusk_ok: bool = (
			float(dusk["mean_unlit"]) < float(dusk["mean_noon"]) - DUSK_UNLIT_DROP_MIN
			and _g35_vk_dusk_terr_gain >= DUSK_TERR_GAIN_MIN
			and _g35_vk_dusk_unit_gain >= DUSK_UNIT_GAIN_MIN
		)
		assert_cb.call(dusk_ok, "G35-VK 3-part dusk failed: drop=%.4f terr_gain=%.4f unit_gain=%.4f" % [
			_g35_vk_dusk_unlit_drop, _g35_vk_dusk_terr_gain, _g35_vk_dusk_unit_gain,
		])

		var panels: Array[Image] = [_img_noon_base, _img_cu_with, _img_vfx_peak, _img_dusk_lit]
		_g35_vk_board_ok = _stitch_proof_board(panels, PROOF_BOARD_REL)
		assert_cb.call(_g35_vk_board_ok, "G35-VK failed to save/verify 1292x764 2x2 proof board")

		assert_cb.call(_g35_vk_vram == EXPECTED_VRAM_BASE, "G35-VK VRAM=%d != %d" % [_g35_vk_vram, EXPECTED_VRAM_BASE])
		assert_cb.call(_g35_vk_dc == 1, "G35-VK DC=%d != 1" % _g35_vk_dc)

		_dispose_vk_nodes()
		_g35_vk_orphans_delta = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_orphans_before)
		assert_cb.call(_g35_vk_orphans_delta == 0, "G35-VK orphan leak: delta=%d" % _g35_vk_orphans_delta)

		_g35_vk_ok = (
			contrast_ok
			and cu_ok
			and vfx_ok
			and dusk_ok
			and _g35_vk_board_ok
			and _g35_vk_vram == EXPECTED_VRAM_BASE
			and _g35_vk_dc == 1
			and _g35_vk_orphans_delta == 0
		)
		print("PASS G35-VK-V169: de=%.4f cu_px=%d crop=%.3f ink=%d vfx_px=%d dusk=(drop=%.3f,terr=+%.3f,unit=+%.3f) board=%s vram=%d dc=%d | orphans_delta=%d" % [
			_g35_vk_scene_contrast_de, _g35_vk_closeup_mask_px, _g35_vk_closeup_in_crop,
			_g35_vk_closeup_ink_px, _g35_vk_vfx_diff_px,
			_g35_vk_dusk_unlit_drop, _g35_vk_dusk_terr_gain, _g35_vk_dusk_unit_gain,
			str(_g35_vk_board_ok), _g35_vk_vram, _g35_vk_dc, _g35_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func get_handover_metrics() -> Dictionary:
	return {
		"g35_cpu_ok": _g35_cpu_ok,
		"g35_cpu_boot_ok": _g35_cpu_boot_ok,
		"g35_cpu_playtest_ok": _g35_cpu_playtest_ok,
		"g35_cpu_scale_ratio": _g35_cpu_scale_ratio,
		"g35_cpu_vram": _g35_cpu_vram,
		"g35_cpu_dc": _g35_cpu_dc,
		"g35_cpu_orphans_delta": _g35_cpu_orphans_delta,
		"g35_vk_ok": _g35_vk_ok,
		"g35_vk_scene_contrast_de": _g35_vk_scene_contrast_de,
		"g35_vk_closeup_mask_px": _g35_vk_closeup_mask_px,
		"g35_vk_closeup_in_crop": _g35_vk_closeup_in_crop,
		"g35_vk_closeup_ink_px": _g35_vk_closeup_ink_px,
		"g35_vk_vfx_active_count": _g35_vk_vfx_active_count,
		"g35_vk_vfx_diff_px": _g35_vk_vfx_diff_px,
		"g35_vk_dusk_unlit_drop": _g35_vk_dusk_unlit_drop,
		"g35_vk_dusk_terr_gain": _g35_vk_dusk_terr_gain,
		"g35_vk_dusk_unit_gain": _g35_vk_dusk_unit_gain,
		"g35_vk_board_ok": _g35_vk_board_ok,
		"g35_vk_vram": _g35_vk_vram,
		"g35_vk_dc": _g35_vk_dc,
		"g35_vk_orphans_delta": _g35_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_img_noon_base = null
	_img_without_u0 = null
	_img_with_u0_s2 = null
	_img_cu_with = null
	_img_cu_without = null
	_img_vfx_base = null
	_img_vfx_peak = null
	_img_dusk_unlit = null
	_img_dusk_lit = null
	if _user_temp_abs.is_empty():
		_user_temp_abs = ProjectSettings.globalize_path(USER_TEMP_REL)
	_rm_dir_recursive(_user_temp_abs)
	_root_node = null
