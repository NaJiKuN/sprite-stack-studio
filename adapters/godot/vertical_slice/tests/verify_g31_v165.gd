@tool
extends RefCounted

## VoxelStack Studio v1.6.5 — Gate G31 (alias G31-V165, G31-FOLIAGE) Verification
## Headless (G31-CPU):
##   - Ground-effect law negative control:
##       * compute_rotor_ground_effect(0.0, 28.0) == 1.0
##       * strictly decreasing over alt = 0, 10, 28, 56, 120
##       * finite guard when ge_height <= 0.0 or NaN/Inf
##   - Rotor axis singularity guard (dist -> 0) & FlexiblePropBody2D stability:
##       * sample_air_force_xy(rotor_pos) returns exact Vector2.ZERO (no NaN, no spike)
##       * deterministic top-4 rotor ranking across 4 shuffled permutations + unregister promotion + empty-ID reject
##       * FlexiblePropBody2D finite & bounded (<= max_bend_px) across 500 steps at dist = 0, 0.01, 1.0, 15.0,
##         plus high damping (c = 120) + huge dt = 100
##   - Blast shockwave causality:
##       * t_near < t_far peak arrival (d_near = 25 vs d_far = 75 vox), cap-8 FIFO eviction, auto expiry -> blast_count == 0
##   - RotorcraftBody2D + audit_kinematics + water wake coupling:
##       * 300-step takeoff -> cruise -> sharp turn -> hover -> landing passes audit_kinematics
##       * ground level alt=0 => tilt <= 0.02; forward accel pitches nose down (pitch < 0, shear +fwd);
##         braking flares (pitch > 0, shear -fwd)
##       * audit_kinematics rejects negative controls (NaN, excess tilt, ground tilt, accel spike)
##       * low hover over flooded water registers wake (active_count >= 1), climb/dry clears to active_count == 0
##   - vst2d/1 "foliage" & zero-VRAM guard:
##       * 7-key round-trip, default omission, invalid payload rejections (atomic no-mutate)
##       * Phase 2 reset + clear_air_field(), vram_bytes == 249418 unchanged with grass + wind + 4 rotors + 8 blasts
##   - template_2d wind/grass/rotor/artillery:
##       * set_foliage_wind_enabled(true) flips tree flags 2 -> 6
##       * fire_artillery_at() triggers blast_count >= 1
##       * spawn_rotor_demo_craft() registers rotor_count == 1 keeping units == 5
##       * despawn_rotor_demo_craft() & load_map() clean up with orphans_delta == 0
## Live Vulkan (G31-VK, 1280x720):
##   - Interactive grass + tread crushing + downwash/blast + non-grass negative control:
##       * !grass_enhanced with active air field -> 0 px diff vs baseline (dc == 1, vram == 249418)
##       * grass_enhanced=true -> diff_grass_px > 100, diff_water_px == 0, diff_cliff_px == 0, diff_road_px == 0
##       * tread crushing (diff_tread_px > 50), rotor downwash (diff_rotor_px > 50), blast shockwave (diff_blast_px > 50)
##   - GPU MultiMesh flexible trees + shadows (+0 DC):
##       * bit 2 == 0 rigid trees show 0 px diff under full rotor downwash + blast shockwave
##       * bit 2 == 1 flexible trees show main (diff_tree_px > 80) AND shadow (diff_shadow_px > 20) deflection
##   - Ramp-quantized _fx_rid dust & shockwave rings:
##       * emit_rotor_dust_ring (diff_dust_px > 30) and emit_shockwave_ring (diff_sw_px > 30), clear back to 0 px diff
##       * Leaked RIDs == 0, orphans_delta == 0

const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")

const ARCHIPELAGO_MAP := "res://rts_template/maps/archipelago_straits.vsmap.json"
const SKIRMISH_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const PINE_MANIFEST := "res://template_2d/assets/pine_tree/metadata.json"
const TEMP_ROOT := "/tmp/g31_v165"

const VP_W: int = 1280
const VP_H: int = 720
const EXPECTED_VRAM_BASE: int = 249418

# Vulkan gate state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_vp: SubViewport = null
var _vk_cam: Camera2D = null
var _vk_terr: Node2D = null
var _vk_batch: Node2D = null
var _vk_fx_unit: Node2D = null

# Captured Vulkan frames
var _img_g_base: Image = null
var _img_g_off_air: Image = null
var _img_g_on_calm: Image = null
var _img_g_tread: Image = null
var _img_g_rotor: Image = null
var _img_g_blast: Image = null
var _img_t_rigid_calm: Image = null
var _img_t_rigid_wind: Image = null
var _img_t_flex_calm: Image = null
var _img_t_flex_wind: Image = null
var _img_fx_base: Image = null
var _img_fx_dust: Image = null
var _img_fx_clear1: Image = null
var _img_fx_sw: Image = null
var _img_fx_clear2: Image = null

# Saved tree swarm DC for +0 DC check
var _vk_rigid_swarm_dc: int = -1
var _vk_flex_swarm_dc: int = -1

# Handover metrics (strictly g31_* keys)
var _g31_cpu_ok: bool = false
var _g31_cpu_ge_ok: bool = false
var _g31_cpu_sing_ok: bool = false
var _g31_cpu_blast_t_near: float = -1.0
var _g31_cpu_blast_t_far: float = -1.0
var _g31_cpu_blast_ok: bool = false
var _g31_cpu_rotor_ok: bool = false
var _g31_cpu_vram_guard: int = -1
var _g31_cpu_state_ok: bool = false
var _g31_cpu_tpl_ok: bool = false
var _g31_cpu_orphans_delta: int = -1

var _g31_vk_ok: bool = false
var _g31_vk_off_air_diff_px: int = -1
var _g31_vk_grass_diff_px: int = 0
var _g31_vk_water_diff_px: int = -1
var _g31_vk_cliff_diff_px: int = -1
var _g31_vk_road_diff_px: int = -1
var _g31_vk_tread_diff_px: int = 0
var _g31_vk_rotor_diff_px: int = 0
var _g31_vk_blast_diff_px: int = 0
var _g31_vk_grass_dc: int = -1
var _g31_vk_grass_vram: int = -1
var _g31_vk_rigid_tree_diff_px: int = -1
var _g31_vk_flex_tree_diff_px: int = 0
var _g31_vk_flex_shadow_diff_px: int = 0
var _g31_vk_tree_dc: int = -1
var _g31_vk_fx_dust_diff_px: int = 0
var _g31_vk_fx_sw_diff_px: int = 0
var _g31_vk_fx_clear1_diff_px: int = -1
var _g31_vk_fx_clear2_diff_px: int = -1
var _g31_vk_orphans_delta: int = -1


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


static func _world_to_vp_px(terr: Node2D, wpos: Vector3) -> Vector2i:
	var cp: Vector2 = terr.call("world_to_canvas_pos", wpos) as Vector2
	return Vector2i(int(round(float(VP_W) * 0.5 + cp.x)), int(round(float(VP_H) * 0.5 + cp.y)))


static func _make_rect_around(c: Vector2i, hx: int, hy: int) -> Rect2i:
	return Rect2i(c.x - hx, c.y - hy, hx * 2, hy * 2)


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


static func _build_quadrant_map(gw: int = 129, gh: int = 129, cs: float = 4.0) -> Dictionary:
	## 4 isolated quadrants for grass / road / water / steep-cliff negative controls:
	##   Top-left  (wx < -24, wy < -16): flat grass plateau (h=8.0, splat.r=255)
	##   Top-right (wx > +24, wy < -16): flat paved road    (h=8.0, splat.b=255)
	##   Bot-left  (wx < -24, wy > +16): flooded basin      (h=-8.0, water_level=0.0)
	##   Bot-right (wx > +24, wy > +44): camera-facing steep cliff ramp (wy 56..104 -> h 68..8, slope=1.25, splat.r=255)
	var n: int = gw * gh
	var hb := PackedByteArray()
	hb.resize(n * 4)
	var half_w: float = float(gw - 1) * cs * 0.5
	var half_h: float = float(gh - 1) * cs * 0.5
	for iy in range(gh):
		var wy: float = float(iy) * cs - half_h
		for ix in range(gw):
			var wx: float = float(ix) * cs - half_w
			var h: float = 8.0
			if wx < -8.0 and wy > 8.0:
				h = -8.0
			elif wx > 8.0 and wy >= 44.0:
				if wy <= 56.0:
					h = 68.0
				elif wy <= 104.0:
					h = lerpf(68.0, 8.0, (wy - 56.0) / 48.0)
				else:
					h = 8.0
			hb.encode_s32((iy * gw + ix) * 4, int(round(h * 1024.0)))
	var s_sz: int = 128
	var sb := PackedByteArray()
	sb.resize(s_sz * s_sz * 4)
	for sy in range(s_sz):
		var wy: float = (float(sy) + 0.5) / float(s_sz) * (half_h * 2.0) - half_h
		for sx in range(s_sz):
			var wx: float = (float(sx) + 0.5) / float(s_sz) * (half_w * 2.0) - half_w
			var idx: int = (sy * s_sz + sx) * 4
			if wx > 0.0 and wy < 0.0:
				# Road quadrant
				sb[idx + 0] = 0
				sb[idx + 1] = 0
				sb[idx + 2] = 255
				sb[idx + 3] = 0
			elif wx < 0.0 and wy > 0.0:
				# Water basin bed
				sb[idx + 0] = 0
				sb[idx + 1] = 40
				sb[idx + 2] = 0
				sb[idx + 3] = 0
			elif wx > 0.0 and wy > 0.0:
				# Steep cliff quadrant: intentionally set splat.r=255 to prove !is_cliff_face guards grass
				sb[idx + 0] = 255
				sb[idx + 1] = 0
				sb[idx + 2] = 0
				sb[idx + 3] = 255
			else:
				# Grass quadrant
				sb[idx + 0] = 255
				sb[idx + 1] = 0
				sb[idx + 2] = 0
				sb[idx + 3] = 0
	var hz: PackedByteArray = hb.compress(FileAccess.COMPRESSION_DEFLATE)
	var sz: PackedByteArray = sb.compress(FileAccess.COMPRESSION_DEFLATE)
	return {
		"schema": "vsmap/1",
		"name": "g31_quadrants",
		"biome": "valley",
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
		sb[i * 4 + 0] = 180
		sb[i * 4 + 1] = 60
		sb[i * 4 + 2] = 0
		sb[i * 4 + 3] = 0
	var hz: PackedByteArray = hb.compress(FileAccess.COMPRESSION_DEFLATE)
	var sz: PackedByteArray = sb.compress(FileAccess.COMPRESSION_DEFLATE)
	return {
		"schema": "vsmap/1",
		"name": "g31_flat_meadow",
		"biome": "valley",
		"grid_w": gw,
		"grid_d": gh,
		"cell_size_q10": int(round(cs * 1024.0)),
		"water_level_q10": -10240,
		"heights_q10_bytes": hb.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(hz),
		"splat_size": s_sz,
		"splat_rgba8_bytes": sb.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(sz),
	}


# ---------------------------------------------------------------------------
# Headless Gate: G31-CPU
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)

	var ok_ge: bool = _test_cpu_ground_effect(assert_cb)
	var ok_sing: bool = _test_cpu_singularity_and_flex_prop(assert_cb)
	var ok_blast: bool = _test_cpu_blast_causality(assert_cb)
	var ok_rotor: bool = _test_cpu_rotorcraft_and_audit(assert_cb)
	var ok_state: bool = _test_cpu_foliage_state_and_vram(assert_cb)
	var ok_tpl: bool = _test_cpu_template_2d_foliage(assert_cb, root_node)

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g31_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G31-CPU orphan leak: delta=%d" % orphans_d)
	_g31_cpu_ok = ok_ge and ok_sing and ok_blast and ok_rotor and ok_state and ok_tpl and orphans_d == 0
	print("PASS G31-CPU-V165: ge=%s sing=%s blast=(t_near=%.3f<t_far=%.3f) rotor=%s state=%s(vram=%d) tpl=%s | orphans_delta=%d" % [
		str(ok_ge), str(ok_sing),
		_g31_cpu_blast_t_near, _g31_cpu_blast_t_far,
		str(ok_rotor), str(ok_state), _g31_cpu_vram_guard,
		str(ok_tpl), orphans_d,
	])


func _test_cpu_ground_effect(assert_cb: Callable) -> bool:
	var ok: bool = true
	var g0: float = _VoxelTerrainCanvas2D.compute_rotor_ground_effect(0.0, 28.0)
	var g_neg: float = _VoxelTerrainCanvas2D.compute_rotor_ground_effect(-5.0, 28.0)
	assert_cb.call(g0 == 1.0, "G31-CPU GE at alt=0 must be exact 1.0, got %.8f" % g0)
	assert_cb.call(g_neg == 1.0, "G31-CPU GE at negative alt must clamp to 1.0, got %.8f" % g_neg)
	ok = ok and g0 == 1.0 and g_neg == 1.0

	var alts: Array[float] = [0.0, 10.0, 28.0, 56.0, 120.0]
	var prev: float = 2.0
	for a in alts:
		var gv: float = _VoxelTerrainCanvas2D.compute_rotor_ground_effect(a, 28.0)
		var step_ok: bool = is_finite(gv) and gv > 0.0 and gv < prev
		assert_cb.call(step_ok, "G31-CPU GE not strictly decreasing at alt=%.1f: gv=%.6f prev=%.6f" % [a, gv, prev])
		ok = ok and step_ok
		prev = gv

	var bad_cases: Array = [
		[10.0, 0.0],
		[10.0, -15.0],
		[NAN, 28.0],
		[INF, 28.0],
		[-INF, 28.0],
		[10.0, NAN],
		[10.0, INF],
		[10.0, -INF],
		[NAN, NAN],
	]
	for bc in bad_cases:
		var bv: float = _VoxelTerrainCanvas2D.compute_rotor_ground_effect(float(bc[0]), float(bc[1]))
		var fin_ok: bool = is_finite(bv) and bv > 0.0 and bv <= 1.0
		assert_cb.call(fin_ok, "G31-CPU GE finite guard failed for %s -> %.6f" % [str(bc), bv])
		ok = ok and fin_ok

	_g31_cpu_ge_ok = ok
	return ok


func _test_cpu_singularity_and_flex_prop(assert_cb: Callable) -> bool:
	var ok: bool = true
	var terr := _VoxelTerrainCanvas2D.new()
	terr.load_vsmap_dict(_build_flat_meadow_map())
	terr.wind_vec_xy = Vector2.ZERO
	terr.wind_gust_strength = 0.0
	terr.clear_air_field()

	# Reject empty/whitespace ID & non-finite inputs
	assert_cb.call(not terr.register_rotor_downwash_source("", Vector2.ZERO, 4.0, 5.0), "G31-CPU empty rotor id must be rejected")
	assert_cb.call(not terr.register_rotor_downwash_source("   ", Vector2.ZERO, 4.0, 5.0), "G31-CPU whitespace rotor id must be rejected")
	assert_cb.call(not terr.register_rotor_downwash_source("nan_r", Vector2(NAN, 0.0), 4.0, 5.0), "G31-CPU NaN rotor pos must be rejected")
	assert_cb.call(not terr.register_rotor_downwash_source("inf_r", Vector2.ZERO, INF, 5.0), "G31-CPU Inf rotor alt must be rejected")

	# Rotor hub singularity guard: exact Vector2.ZERO at rotor_pos
	var rpos := Vector2(12.0, -8.0)
	assert_cb.call(terr.register_rotor_downwash_source("hub", rpos, 4.0, 8.0, 42.0, 28.0), "G31-CPU register hub rotor failed")
	var f_hub: Vector2 = terr.sample_air_force_xy(rpos, 0.5, 0.0)
	var hub_ok: bool = is_finite(f_hub.x) and is_finite(f_hub.y) and f_hub == Vector2.ZERO
	assert_cb.call(hub_ok, "G31-CPU rotor axis singularity failed: f_hub=%s" % str(f_hub))
	ok = ok and hub_ok

	var f_out: Vector2 = terr.sample_air_force_xy(rpos + Vector2(16.0, 0.0), 0.5, 0.0)
	var out_ok: bool = is_finite(f_out.x) and is_finite(f_out.y) and f_out.x > 0.1
	assert_cb.call(out_ok, "G31-CPU off-center rotor force invalid: %s" % str(f_out))
	ok = ok and out_ok

	# Blast center singularity guard
	terr.trigger_blast_shockwave(rpos, 8.0, 95.0, 14.0, 1.5)
	terr.step_air_field(0.2)
	var f_bhub: Vector2 = terr.sample_air_force_xy(rpos, -1.0, 0.0)
	assert_cb.call(f_bhub == Vector2.ZERO, "G31-CPU blast center singularity failed: %s" % str(f_bhub))
	ok = ok and (f_bhub == Vector2.ZERO)

	# Deterministic top-4 ranking across 4 shuffled permutations of 10 rotors
	var specs: Array[Dictionary] = []
	for i in range(10):
		specs.append({
			"id": "r_%02d" % i,
			"pos": Vector2(float(i * 11 - 40), float((i % 3) * 14)),
			"alt": float((i % 4) * 9),
			"strength": float(1 + (i * 7) % 10),
		})
	var fill_rotors := func(list: Array[Dictionary]) -> Array:
		terr.clear_air_field()
		for sp in list:
			terr.register_rotor_downwash_source(str(sp["id"]), sp["pos"] as Vector2, float(sp["alt"]), float(sp["strength"]), 42.0, 28.0)
		return (terr.get_air_field_stats()["ranked_rotor_ids"] as Array).duplicate()

	var ref_ids: Array = fill_rotors.call(specs)
	assert_cb.call(ref_ids.size() == 4, "G31-CPU top-4 rotor rank size=%d != 4" % ref_ids.size())
	ok = ok and ref_ids.size() == 4

	var rng := RandomNumberGenerator.new()
	rng.seed = 16501
	for pi in range(4):
		var shuf: Array[Dictionary] = specs.duplicate()
		for j in range(shuf.size() - 1, 0, -1):
			var k: int = rng.randi_range(0, j)
			var tmp: Dictionary = shuf[j]
			shuf[j] = shuf[k]
			shuf[k] = tmp
		var ids_p: Array = fill_rotors.call(shuf)
		if ids_p != ref_ids:
			assert_cb.call(false, "G31-CPU rotor ranking perm %d mismatch: %s != %s" % [pi, str(ids_p), str(ref_ids)])
			ok = false

	# Unregister top-1 -> promotes #5
	var old_top: String = str(ref_ids[0])
	terr.unregister_rotor_downwash_source(old_top)
	var after_unreg: Array = terr.get_air_field_stats()["ranked_rotor_ids"] as Array
	var promo_ok: bool = after_unreg.size() == 4 and not after_unreg.has(old_top)
	assert_cb.call(promo_ok, "G31-CPU rotor unregister promotion failed: old_top=%s after=%s" % [old_top, str(after_unreg)])
	ok = ok and promo_ok

	# FlexiblePropBody2D: 500 steps at dist = 0, 0.01, 1.0, 15.0 + high damping (c=120) + huge dt=100
	terr.clear_air_field()
	terr.wind_vec_xy = Vector2.ZERO
	terr.wind_gust_strength = 0.0
	terr.register_rotor_downwash_source("prop_r", Vector2.ZERO, 2.0, 9.0, 42.0, 28.0)
	var dists: Array[float] = [0.0, 0.01, 1.0, 15.0]
	for d_val in dists:
		var fp: RefCounted = _SpriteStack2D.FlexiblePropBody2D.new()
		fp.stiffness = 48.0
		fp.damping = 6.5
		fp.max_bend_px = 10.0
		var bad_fp: int = 0
		var max_b: float = 0.0
		for si in range(500):
			var f_xy: Vector2 = terr.sample_air_force_xy(Vector2(d_val, 0.0), float(si) * 0.016, 0.0)
			var res: Dictionary = fp.step(f_xy, 0.016)
			var b: Vector2 = res["bend_xy"]
			var v: Vector2 = res["vel_xy"]
			var sq: float = float(res["squash_z"])
			if not (is_finite(b.x) and is_finite(b.y) and is_finite(v.x) and is_finite(v.y) and is_finite(sq)):
				bad_fp += 1
			max_b = maxf(max_b, b.length())
		var dist_ok: bool = bad_fp == 0 and max_b <= fp.max_bend_px + 1e-5
		if d_val == 0.0:
			dist_ok = dist_ok and max_b == 0.0
		assert_cb.call(dist_ok, "G31-CPU FlexiblePropBody2D failed at dist=%.2f: bad=%d max_b=%.4f" % [d_val, bad_fp, max_b])
		ok = ok and dist_ok

	# High damping + huge dt stress + NaN/Inf injection
	var fp_hi: RefCounted = _SpriteStack2D.FlexiblePropBody2D.new()
	fp_hi.stiffness = 200.0
	fp_hi.damping = 120.0
	fp_hi.max_bend_px = 10.0
	var hi_bad: int = 0
	var hi_max_b: float = 0.0
	for si in range(60):
		var f_in := Vector2(NAN, INF) if (si % 11 == 0) else Vector2(25.0, -18.0)
		var dt_in: float = 100.0 if (si % 3 == 0) else 0.016
		var r_hi: Dictionary = fp_hi.step(f_in, dt_in)
		var bh: Vector2 = r_hi["bend_xy"]
		var vh: Vector2 = r_hi["vel_xy"]
		var sqh: float = float(r_hi["squash_z"])
		if not (is_finite(bh.x) and is_finite(bh.y) and is_finite(vh.x) and is_finite(vh.y) and is_finite(sqh)):
			hi_bad += 1
		hi_max_b = maxf(hi_max_b, bh.length())
	var hi_ok: bool = hi_bad == 0 and hi_max_b <= fp_hi.max_bend_px + 1e-5
	assert_cb.call(hi_ok, "G31-CPU FlexiblePropBody2D high-damping/huge-dt failed: bad=%d max_b=%.4f" % [hi_bad, hi_max_b])
	ok = ok and hi_ok

	terr.clear_air_field()
	terr.free()
	_g31_cpu_sing_ok = ok
	return ok


func _test_cpu_blast_causality(assert_cb: Callable) -> bool:
	var ok: bool = true
	var terr := _VoxelTerrainCanvas2D.new()
	terr.load_vsmap_dict(_build_flat_meadow_map())
	terr.wind_vec_xy = Vector2.ZERO
	terr.wind_gust_strength = 0.0
	terr.clear_air_field()

	# Causality: d_near = 25 vs d_far = 75 vox
	assert_cb.call(terr.trigger_blast_shockwave(Vector2.ZERO, 6.0, 95.0, 14.0, 1.65), "G31-CPU trigger_blast_shockwave failed")
	var peak_near: float = -1.0
	var peak_far: float = -1.0
	var t_near: float = -1.0
	var t_far: float = -1.0
	var dt: float = 0.02
	for s in range(100):
		var t_cur: float = float(s) * dt
		var fn: float = terr.sample_air_force_xy(Vector2(25.0, 0.0), -1.0, 0.0).length()
		var ff: float = terr.sample_air_force_xy(Vector2(75.0, 0.0), -1.0, 0.0).length()
		if fn > peak_near:
			peak_near = fn
			t_near = t_cur
		if ff > peak_far:
			peak_far = ff
			t_far = t_cur
		terr.step_air_field(dt)
	_g31_cpu_blast_t_near = t_near
	_g31_cpu_blast_t_far = t_far
	var causal_ok: bool = peak_near > 0.5 and peak_far > 0.1 and t_near >= 0.0 and t_near < t_far and peak_near > peak_far
	assert_cb.call(causal_ok, "G31-CPU blast causality failed: t_near=%.3f(%.3f) t_far=%.3f(%.3f)" % [t_near, peak_near, t_far, peak_far])
	ok = ok and causal_ok

	# Cap-8 FIFO eviction
	terr.clear_air_field()
	for i in range(11):
		terr.trigger_blast_shockwave(Vector2(float(i * 20), 0.0), 4.0, 95.0, 14.0, 1.65)
	var b_stats: Dictionary = terr.get_air_field_stats()
	var waves: Array = terr.get("_blast_waves") as Array
	var first_x: float = (waves[0]["world_xy"] as Vector2).x if not waves.is_empty() else -1.0
	var last_x: float = (waves[waves.size() - 1]["world_xy"] as Vector2).x if not waves.is_empty() else -1.0
	var fifo_ok: bool = int(b_stats["blast_count"]) == 8 and absf(first_x - 60.0) <= 1e-4 and absf(last_x - 200.0) <= 1e-4
	assert_cb.call(fifo_ok, "G31-CPU blast cap-8 FIFO failed: count=%d first_x=%.1f last_x=%.1f" % [int(b_stats["blast_count"]), first_x, last_x])
	ok = ok and fifo_ok

	# Automatic expiry back to blast_count == 0
	for _s in range(40):
		terr.step_air_field(0.25)
	var exp_cnt: int = int(terr.get_air_field_stats()["blast_count"])
	assert_cb.call(exp_cnt == 0, "G31-CPU blast expiry failed: blast_count=%d != 0" % exp_cnt)
	ok = ok and exp_cnt == 0

	terr.free()
	_g31_cpu_blast_ok = ok
	return ok


func _test_cpu_rotorcraft_and_audit(assert_cb: Callable) -> bool:
	var ok: bool = true
	var heli := _SpriteStack2D.new()
	heli.yaw_deg = 0.0
	heli.pitch_deg = 40.0
	var body: RefCounted = heli.get_rotorcraft_body()
	body.reset(Vector2.ZERO, 0.0, 0.0)

	var samples: Array[Dictionary] = []
	var dt: float = 0.05
	var t_cur: float = 0.0
	var saw_accel_pitch_down: bool = false
	var saw_brake_flare: bool = false
	var ground_tilt_ok: bool = true

	for step_i in range(300):
		var tv := Vector2.ZERO
		var ta: float = 0.0
		if step_i < 50:
			# Takeoff
			tv = Vector2.ZERO
			ta = 18.0
		elif step_i < 120:
			# Forward accel & cruise
			tv = Vector2(60.0, 0.0)
			ta = 18.0
		elif step_i < 180:
			# Sharp turn
			tv = Vector2(0.0, 55.0)
			ta = 18.0
		elif step_i < 240:
			# Braking & hover
			tv = Vector2.ZERO
			ta = 18.0
		else:
			# Landing
			tv = Vector2.ZERO
			ta = 0.0

		if step_i == 0:
			# Check initial grounded state before stepping off ground
			var r0: Dictionary = heli.step_rotorcraft(0.0, Vector2.ZERO, 0.0, null, "")
			if Vector2(float(r0["pitch_rad"]), float(r0["roll_rad"])).length() > 0.02:
				ground_tilt_ok = false

		var r: Dictionary = heli.step_rotorcraft(dt, tv, ta, null, "")
		var sh: Vector2 = heli.deform_shear_xy
		var pr: float = float(r["pitch_rad"])
		var alt_c: float = float(r["alt_vox"])
		if alt_c <= 0.01 and Vector2(pr, float(r["roll_rad"])).length() > 0.02:
			ground_tilt_ok = false
		if step_i >= 52 and step_i <= 65 and pr < -0.01 and sh.x > 0.05:
			saw_accel_pitch_down = true
		if step_i >= 182 and step_i <= 198:
			var h_rad: float = float(r["heading_rad"])
			var fwd := Vector2(cos(h_rad), sin(h_rad))
			if pr > 0.01 and sh.dot(fwd) < -0.05:
				saw_brake_flare = true

		t_cur += dt
		samples.append({
			"pos_xy": r["pos_xy"],
			"vel_xy": r["vel_xy"],
			"alt_vox": alt_c,
			"pitch_rad": pr,
			"roll_rad": float(r["roll_rad"]),
			"heading_rad": float(r["heading_rad"]),
			"time_sec": t_cur,
			"dt": dt,
		})

	var audit_ok_res: Dictionary = _SpriteStack2D.RotorcraftBody2D.audit_kinematics(samples)
	var traj_ok: bool = (
		bool(audit_ok_res.get("ok", false))
		and (audit_ok_res.get("violations", []) as Array).is_empty()
		and ground_tilt_ok
		and saw_accel_pitch_down
		and saw_brake_flare
	)
	assert_cb.call(traj_ok, "G31-CPU rotorcraft trajectory failed: audit=%s g_ok=%s accel_dn=%s brake_fl=%s" % [
		str(audit_ok_res), str(ground_tilt_ok), str(saw_accel_pitch_down), str(saw_brake_flare),
	])
	ok = ok and traj_ok

	# audit_kinematics negative controls
	var base_s: Dictionary = {
		"pos_xy": Vector2.ZERO, "vel_xy": Vector2.ZERO, "alt_vox": 10.0,
		"pitch_rad": 0.0, "roll_rad": 0.0, "heading_rad": 0.0, "time_sec": 0.0, "dt": 0.05,
	}
	var nc_nan: Array[Dictionary] = [{"pos_xy": Vector2(NAN, 0.0), "vel_xy": Vector2.ZERO, "alt_vox": 10.0, "pitch_rad": 0.0, "roll_rad": 0.0, "heading_rad": 0.0}]
	var nc_tilt: Array[Dictionary] = [{"pos_xy": Vector2.ZERO, "vel_xy": Vector2.ZERO, "alt_vox": 10.0, "pitch_rad": 0.90, "roll_rad": 0.0, "heading_rad": 0.0}]
	var nc_ground: Array[Dictionary] = [{"pos_xy": Vector2.ZERO, "vel_xy": Vector2.ZERO, "alt_vox": 0.0, "pitch_rad": 0.25, "roll_rad": 0.0, "heading_rad": 0.0}]
	var nc_accel: Array[Dictionary] = [
		base_s,
		{"pos_xy": Vector2(5.0, 0.0), "vel_xy": Vector2(100.0, 0.0), "alt_vox": 10.0, "pitch_rad": 0.0, "roll_rad": 0.0, "heading_rad": 0.0, "time_sec": 0.05, "dt": 0.05},
	]
	for pair in [["nan", nc_nan], ["tilt", nc_tilt], ["ground", nc_ground], ["accel", nc_accel]]:
		var nc_res: Dictionary = _SpriteStack2D.RotorcraftBody2D.audit_kinematics(pair[1] as Array[Dictionary])
		var rejected: bool = not bool(nc_res.get("ok", true)) and not (nc_res.get("violations", []) as Array).is_empty()
		assert_cb.call(rejected, "G31-CPU audit_kinematics failed to reject %s negative control: %s" % [str(pair[0]), str(nc_res)])
		ok = ok and rejected

	# Low hover over flooded water registers wake; climb/dry unregisters wake
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(ARCHIPELAGO_MAP).get("ok", false)), "G31-CPU archipelago load failed for rotor wake test")
	var water_xy := Vector2.ZERO
	var dry_xy := Vector2(-96.0, -96.0)
	assert_cb.call(bool(terr.call("is_flooded", water_xy.x, water_xy.y)), "G31-CPU expected flooded cell at (0,0) on archipelago_straits")
	assert_cb.call(not bool(terr.call("is_flooded", dry_xy.x, dry_xy.y)), "G31-CPU expected dry cell at (-96,-96) on archipelago_straits")

	var heli_w := _SpriteStack2D.new()
	var hw_body: RefCounted = heli_w.get_rotorcraft_body()
	hw_body.reset(water_xy, 8.0, 0.0)
	heli_w.step_rotorcraft(0.05, Vector2.ZERO, 8.0, terr, "g31_hw")
	terr.step_water_wakes(0.05)
	var wake_low: int = int(terr.get_water_wake_stats()["active_count"])
	assert_cb.call(wake_low >= 1, "G31-CPU low hover over water must register wake (got %d)" % wake_low)
	ok = ok and wake_low >= 1

	# Climb high above water (ge_height_vox * 1.5 = 42.0) -> unregisters wake
	hw_body.reset(water_xy, 80.0, 0.0)
	heli_w.step_rotorcraft(0.05, Vector2.ZERO, 80.0, terr, "g31_hw")
	for _i in range(10):
		terr.step_water_wakes(0.05)
	var wake_high: int = int(terr.get_water_wake_stats()["active_count"])
	assert_cb.call(wake_high == 0, "G31-CPU high climb over water must clear wake (got %d)" % wake_high)
	ok = ok and wake_high == 0

	# Low hover over dry land -> active_count == 0
	hw_body.reset(dry_xy, 6.0, 0.0)
	heli_w.step_rotorcraft(0.05, Vector2.ZERO, 6.0, terr, "g31_hw")
	terr.step_water_wakes(0.05)
	var wake_dry: int = int(terr.get_water_wake_stats()["active_count"])
	assert_cb.call(wake_dry == 0, "G31-CPU low hover over dry land must NOT register wake (got %d)" % wake_dry)
	ok = ok and wake_dry == 0

	terr.clear_water_wakes(true)
	terr.clear_air_field()
	heli_w.free()
	heli.free()
	terr.free()

	_g31_cpu_rotor_ok = ok
	return ok


func _test_cpu_foliage_state_and_vram(assert_cb: Callable) -> bool:
	var ok: bool = true
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(SKIRMISH_MAP).get("ok", false)), "G31-CPU foliage state load failed")

	# Default omission & baseline VRAM
	var st_def: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(not st_def.has("foliage"), "G31-CPU default state must omit 'foliage'")
	var vram_idle: int = int(terr.get_telemetry()["vram_bytes"])
	assert_cb.call(vram_idle == EXPECTED_VRAM_BASE, "G31-CPU idle vram=%d != %d" % [vram_idle, EXPECTED_VRAM_BASE])
	ok = ok and (not st_def.has("foliage")) and vram_idle == EXPECTED_VRAM_BASE

	# Mutate all 7 foliage keys -> JSON round-trip into fresh instance
	terr.grass_enhanced = true
	terr.grass_density = 0.88
	terr.grass_blade_height_px = 4.5
	terr.grass_bend_gain = 1.75
	terr.wind_vec_xy = Vector2(3.5, -2.25)
	terr.wind_gust_strength = 1.4
	terr.wind_gust_freq = 1.2

	var st_mut: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(st_mut.has("foliage"), "G31-CPU mutated state must include 'foliage'")
	var parsed: Variant = JSON.parse_string(JSON.stringify(st_mut))
	assert_cb.call(parsed is Dictionary, "G31-CPU foliage JSON round-trip parse failed")

	var terr_rt := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr_rt.load_vsmap(SKIRMISH_MAP).get("ok", false)), "G31-CPU foliage rt load failed")
	var imp_ok: Dictionary = terr_rt.import_scene_state_dict(parsed as Dictionary, false)
	assert_cb.call(bool(imp_ok.get("ok", false)), "G31-CPU foliage import failed: %s" % str(imp_ok))
	var rt_match: bool = (
		terr_rt.grass_enhanced == true
		and absf(terr_rt.grass_density - 0.88) <= 1e-5
		and absf(terr_rt.grass_blade_height_px - 4.5) <= 1e-5
		and absf(terr_rt.grass_bend_gain - 1.75) <= 1e-5
		and terr_rt.wind_vec_xy.is_equal_approx(Vector2(3.5, -2.25))
		and absf(terr_rt.wind_gust_strength - 1.4) <= 1e-5
		and absf(terr_rt.wind_gust_freq - 1.2) <= 1e-5
	)
	assert_cb.call(rt_match, "G31-CPU foliage 7-key round-trip mismatch")
	ok = ok and rt_match

	# Invalid payload rejections (must fail atomically without mutating state)
	var bad_fol_values: Array = [
		"not_a_dict",
		[],
		42,
		true,
		{"unknown_key": 1},
		{"grass_enhanced": 1},
		{"grass_enhanced": "true"},
		{"grass_density": true},
		{"grass_density": NAN},
		{"grass_density": -0.1},
		{"grass_density": 1.1},
		{"grass_blade_height_px": 0.9},
		{"grass_blade_height_px": 6.1},
		{"grass_bend_gain": -0.1},
		{"grass_bend_gain": 3.1},
		{"wind_vec_xy": [1.0]},
		{"wind_vec_xy": [1.0, 2.0, 3.0]},
		{"wind_vec_xy": "1,2"},
		{"wind_vec_xy": [NAN, 0.0]},
		{"wind_vec_xy": [12.5, 0.0]},
		{"wind_vec_xy": [0.0, -12.5]},
		{"wind_gust_strength": INF},
		{"wind_gust_strength": -0.1},
		{"wind_gust_strength": 3.1},
		{"wind_gust_freq": 0.04},
		{"wind_gust_freq": 4.1},
	]
	for bad_f in bad_fol_values:
		var r_bad: Dictionary = terr_rt.import_scene_state_dict({"schema": "vst2d/1", "foliage": bad_f}, false)
		if bool(r_bad.get("ok", true)):
			assert_cb.call(false, "G31-CPU foliage import failed to reject invalid payload: %s" % str(bad_f))
			ok = false
	var intact: bool = terr_rt.grass_enhanced == true and absf(terr_rt.grass_density - 0.88) <= 1e-5
	assert_cb.call(intact, "G31-CPU rejected foliage payload mutated existing state")
	ok = ok and intact

	# Zero-VRAM guard: grass + wind + 4 rotors + 8 blasts all active simultaneously!
	for i in range(4):
		terr_rt.register_rotor_downwash_source("vr_%d" % i, Vector2(float(i * 20 - 30), 0.0), 4.0, 6.0, 40.0, 28.0)
	for j in range(8):
		terr_rt.trigger_blast_shockwave(Vector2(float(j * 15 - 50), 12.0), 5.0, 95.0, 14.0, 1.65)
	terr_rt.step_air_field(0.05)
	var st_full: Dictionary = terr_rt.get_air_field_stats()
	_g31_cpu_vram_guard = int(terr_rt.get_telemetry()["vram_bytes"])
	var vram_ok: bool = (
		int(st_full["rotor_count"]) == 4
		and int(st_full["blast_count"]) == 8
		and _g31_cpu_vram_guard == EXPECTED_VRAM_BASE
	)
	assert_cb.call(vram_ok, "G31-CPU zero-VRAM guard failed: rotors=%d blasts=%d vram=%d != %d" % [
		int(st_full["rotor_count"]), int(st_full["blast_count"]), _g31_cpu_vram_guard, EXPECTED_VRAM_BASE,
	])
	ok = ok and vram_ok

	# clear_air_field() resets rotors, blasts, and air_time_sec
	terr_rt.clear_air_field()
	var st_clr: Dictionary = terr_rt.get_air_field_stats()
	var clr_ok: bool = int(st_clr["rotor_count"]) == 0 and int(st_clr["blast_count"]) == 0 and float(st_clr["air_time_sec"]) == 0.0
	assert_cb.call(clr_ok, "G31-CPU clear_air_field failed: %s" % str(st_clr))
	ok = ok and clr_ok

	# Phase 2 reset: re-activate air field, then import same-map state without "foliage"
	terr_rt.register_rotor_downwash_source("vr_p2", Vector2.ZERO, 4.0, 6.0, 40.0, 28.0)
	terr_rt.trigger_blast_shockwave(Vector2.ZERO, 5.0, 95.0, 14.0, 1.65)
	var imp_clean: Dictionary = terr_rt.import_scene_state_dict({"schema": "vst2d/1", "craters": []}, false)
	assert_cb.call(bool(imp_clean.get("ok", false)), "G31-CPU Phase 2 clean import failed")
	var st_p2: Dictionary = terr_rt.get_air_field_stats()
	var p2_ok: bool = (
		not terr_rt.export_scene_state_dict().has("foliage")
		and not terr_rt.grass_enhanced
		and int(st_p2["rotor_count"]) == 0
		and int(st_p2["blast_count"]) == 0
		and int(terr_rt.get_telemetry()["vram_bytes"]) == EXPECTED_VRAM_BASE
	)
	assert_cb.call(p2_ok, "G31-CPU Phase 2 foliage/air reset failed: %s" % str(st_p2))
	ok = ok and p2_ok

	terr_rt.free()
	terr.free()
	_g31_cpu_state_ok = ok
	return ok


func _test_cpu_template_2d_foliage(assert_cb: Callable, root_node: Node) -> bool:
	var packed: Resource = ResourceLoader.load(TEMPLATE_SCENE, "", ResourceLoader.CACHE_MODE_IGNORE)
	assert_cb.call(packed is PackedScene, "G31-CPU template failed to load Game2DStarterScene.tscn")
	if not (packed is PackedScene):
		return false

	var base_o: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var sc: Node = (packed as PackedScene).instantiate()
	sc.set("quicksave_path", TEMP_ROOT.path_join("g31_qs.vst2d.json"))
	root_node.add_child(sc)
	var need_manual_exit: bool = false
	if not sc.is_inside_tree():
		need_manual_exit = true
		sc.call("_ready")

	var ok: bool = bool(sc.call("load_map", "skirmish_valley"))
	assert_cb.call(ok, "G31-CPU template failed to load skirmish_valley")
	var terr: Node2D = sc.get("_terrain") as Node2D

	var trees0: Array = sc.get("_trees") as Array
	var init_flags_ok: bool = not trees0.is_empty()
	for t in trees0:
		if int((t as Dictionary).get("flags", -1)) != 2:
			init_flags_ok = false
	assert_cb.call(init_flags_ok, "G31-CPU template initial tree flags must all be 2")
	ok = ok and init_flags_ok

	# Toggle wind/grass ON -> tree flags flip 2 -> 6
	sc.call("set_foliage_wind_enabled", true)
	var trees1: Array = sc.get("_trees") as Array
	var flex_flags_ok: bool = not trees1.is_empty()
	for t in trees1:
		if int((t as Dictionary).get("flags", -1)) != 6:
			flex_flags_ok = false
	var grass_on: bool = bool(terr.get("grass_enhanced"))
	assert_cb.call(flex_flags_ok and grass_on, "G31-CPU set_foliage_wind_enabled(true) failed: flex_flags=%s grass=%s" % [str(flex_flags_ok), str(grass_on)])
	ok = ok and flex_flags_ok and grass_on

	# Fire artillery -> blast_count >= 1
	var art_res: Dictionary = sc.call("fire_artillery_at", Vector2(24.0, 0.0)) as Dictionary
	var b_after: int = int((terr.call("get_air_field_stats") as Dictionary)["blast_count"])
	assert_cb.call(bool(art_res.get("ok", false)) and b_after >= 1, "G31-CPU fire_artillery_at blast_count=%d < 1" % b_after)
	ok = ok and bool(art_res.get("ok", false)) and b_after >= 1

	# Spawn rotor demo craft -> rotor_count == 1, unit_count == 5 unchanged
	var r_res: Dictionary = sc.call("spawn_rotor_demo_craft") as Dictionary
	var sum_r: Dictionary = sc.call("get_state_summary") as Dictionary
	var r_after: int = int((terr.call("get_air_field_stats") as Dictionary)["rotor_count"])
	var spawn_ok: bool = bool(r_res.get("ok", false)) and r_after == 1 and int(sum_r["unit_count"]) == 5 and bool(sum_r["rotor_demo_active"])
	assert_cb.call(spawn_ok, "G31-CPU spawn_rotor_demo_craft failed: res=%s rotors=%d units=%d" % [str(r_res), r_after, int(sum_r["unit_count"])])
	ok = ok and spawn_ok

	for _i in range(8):
		sc.call("step_simulation", 0.05)

	# Despawn rotor demo craft -> rotor_count == 0
	sc.call("despawn_rotor_demo_craft")
	var r_desp: int = int((terr.call("get_air_field_stats") as Dictionary)["rotor_count"])
	var sum_d: Dictionary = sc.call("get_state_summary") as Dictionary
	var desp_ok: bool = r_desp == 0 and not bool(sum_d["rotor_demo_active"])
	assert_cb.call(desp_ok, "G31-CPU despawn_rotor_demo_craft failed: rotors=%d" % r_desp)
	ok = ok and desp_ok

	# Re-spawn then load_map to confirm clean map-switch disposal
	sc.call("spawn_rotor_demo_craft")
	sc.call("fire_artillery_at", Vector2(12.0, -12.0))
	assert_cb.call(bool(sc.call("load_map", "desert_canyon")), "G31-CPU template map switch failed")
	var st_sw: Dictionary = terr.call("get_air_field_stats") as Dictionary
	var sw_ok: bool = int(st_sw["rotor_count"]) == 0 and int(st_sw["blast_count"]) == 0
	assert_cb.call(sw_ok, "G31-CPU template load_map did not clear air field: %s" % str(st_sw))
	ok = ok and sw_ok

	if need_manual_exit and sc.has_method("_exit_tree"):
		sc.call("_exit_tree")
	_free_sync(sc)
	var o_end: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	assert_cb.call(o_end <= base_o, "G31-CPU template orphan leak: %d -> %d" % [base_o, o_end])
	ok = ok and (o_end <= base_o)
	_g31_cpu_tpl_ok = ok
	return ok


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G31-VK (1280x720)
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_orphans_before = 0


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
	_vk_terr.name = "G31Terrain"
	_vk_terr.z_index = -2
	_vk_vp.add_child(_vk_terr)
	_vk_terr.load_vsmap_dict(_build_quadrant_map())
	_vk_terr.set("animate_water", false)
	_vk_terr.set("animate_air_field", false)
	_vk_terr.set("water_enhanced", false)
	_vk_terr.set("tread_enabled", true)
	_vk_terr.set_fow_enabled(false)
	_vk_terr.clear_point_lights()
	_vk_terr.clear_air_field()
	_vk_terr.clear_tread_marks()

	_vk_batch = _SpriteStackBatch2D.new()
	_vk_batch.name = "G31Batch"
	_vk_batch.y_band_height = 0
	_vk_batch.outline_mode = 2
	_vk_batch.z_index = 0
	_vk_batch.visible = false
	_vk_vp.add_child(_vk_batch)

	_vk_fx_unit = _SpriteStack2D.new()
	_vk_fx_unit.name = "G31FxUnit"
	_vk_fx_unit.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_fx_unit.use_shared_outline_batch = false
	_vk_fx_unit.auto_animate = false
	_vk_fx_unit.shadow_mode = 2
	_vk_fx_unit.z_index = 0
	_vk_fx_unit.visible = false
	_vk_vp.add_child(_vk_fx_unit)
	_vk_fx_unit.load_manifest(TANK_MANIFEST)


func _grab_vp() -> Image:
	return _vk_vp.get_texture().get_image()


func _sync_trees(flags: int) -> void:
	var tree_list: Array = [
		{"world_xy": Vector2(-90.0, 0.0), "world_z": 8.0, "flags": flags},
		{"world_xy": Vector2(60.0, 0.0), "world_z": 8.0, "flags": flags},
	]
	_vk_terr.sync_batch_2d(_vk_batch, [], {"pine_tree": tree_list})


func _measure_trees_diff(a: Image, b: Image) -> Dictionary:
	# sun_az_deg=225 -> sun from SW -> shadow throws +X/+Y (down-right); canopy grows -Y (up)
	var b0: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-90.0, 0.0, 8.0))
	var b1: Vector2i = _world_to_vp_px(_vk_terr, Vector3(60.0, 0.0, 8.0))
	var main_d: int = (
		_count_diff_pixels(a, b, Rect2i(b0.x - 42, b0.y - 120, 84, 112), 0.02)
		+ _count_diff_pixels(a, b, Rect2i(b1.x - 42, b1.y - 120, 84, 112), 0.02)
	)
	var sh_d: int = (
		_count_diff_pixels(a, b, Rect2i(b0.x + 8, b0.y + 4, 124, 92), 0.015)
		+ _count_diff_pixels(a, b, Rect2i(b1.x + 8, b1.y + 4, 124, 92), 0.015)
	)
	return {"main": main_d, "shadow": sh_d}


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	# ---- Phase 1: Interactive Grass + Tread + Downwash + Blast + Non-Grass Negative Control ----
	if _vk_tick == 1:
		_setup_vk_rig()
		_vk_terr.camera_center_vs = Vector2.ZERO
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 40.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.sun_az_deg = 225.0
		_vk_terr.sun_elev_deg = 32.0
		_vk_terr.grass_enhanced = false
		_vk_terr.grass_density = 0.92
		_vk_terr.grass_blade_height_px = 4.0
		_vk_terr.grass_bend_gain = 1.6
		_vk_terr.wind_vec_xy = Vector2.ZERO
		_vk_terr.wind_gust_strength = 0.0
		return false

	if _vk_tick == 4:
		_img_g_base = _grab_vp()
		var dc0: int = int(_vk_terr.get_telemetry()["draw_calls"])
		var vr0: int = int(_vk_terr.get_telemetry()["vram_bytes"])
		assert_cb.call(dc0 == 1 and vr0 == EXPECTED_VRAM_BASE, "G31-VK base grass dc=%d vram=%d" % [dc0, vr0])
		# Negative control: !grass_enhanced with active air field must produce 0 px diff
		_vk_terr.wind_vec_xy = Vector2(4.0, 1.5)
		_vk_terr.register_rotor_downwash_source("nc_r", Vector2(-96.0, -64.0), 2.0, 10.0, 48.0, 28.0)
		_vk_terr.trigger_blast_shockwave(Vector2(-96.0, -64.0), 10.0, 95.0, 16.0, 1.0)
		_vk_terr.step_air_field(0.18)
		return false

	if _vk_tick == 7:
		_img_g_off_air = _grab_vp()
		_g31_vk_off_air_diff_px = _count_diff_pixels(_img_g_base, _img_g_off_air, Rect2i(0, 0, VP_W, VP_H), 0.004)
		assert_cb.call(_g31_vk_off_air_diff_px == 0, "G31-VK !grass_enhanced with active air field leaked %d px" % _g31_vk_off_air_diff_px)

		# Calm interactive grass ON
		_vk_terr.clear_air_field()
		_vk_terr.wind_vec_xy = Vector2.ZERO
		_vk_terr.wind_gust_strength = 0.0
		_vk_terr.grass_enhanced = true
		return false

	if _vk_tick == 10:
		_img_g_on_calm = _grab_vp()
		_g31_vk_grass_dc = int(_vk_terr.get_telemetry()["draw_calls"])
		_g31_vk_grass_vram = int(_vk_terr.get_telemetry()["vram_bytes"])
		assert_cb.call(_g31_vk_grass_dc == 1, "G31-VK grass dc=%d != 1" % _g31_vk_grass_dc)
		assert_cb.call(_g31_vk_grass_vram == EXPECTED_VRAM_BASE, "G31-VK grass vram=%d != %d" % [_g31_vk_grass_vram, EXPECTED_VRAM_BASE])

		var p_grass: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -64.0, 8.0))
		var p_road: Vector2i = _world_to_vp_px(_vk_terr, Vector3(96.0, -104.0, 8.0))
		var p_water: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, 64.0, 0.0))
		var p_cliff: Vector2i = _world_to_vp_px(_vk_terr, Vector3(96.0, 80.0, 38.0))
		_g31_vk_grass_diff_px = _count_diff_pixels(_img_g_base, _img_g_on_calm, _make_rect_around(p_grass, 44, 30), 0.015)
		_g31_vk_road_diff_px = _count_diff_pixels(_img_g_base, _img_g_on_calm, _make_rect_around(p_road, 36, 24), 0.005)
		_g31_vk_water_diff_px = _count_diff_pixels(_img_g_base, _img_g_on_calm, _make_rect_around(p_water, 36, 24), 0.005)
		_g31_vk_cliff_diff_px = _count_diff_pixels(_img_g_base, _img_g_on_calm, _make_rect_around(p_cliff, 32, 24), 0.005)
		assert_cb.call(_g31_vk_grass_diff_px > 100, "G31-VK grass diff_px=%d <= 100" % _g31_vk_grass_diff_px)
		assert_cb.call(_g31_vk_water_diff_px == 0, "G31-VK grass leaked %d px onto water" % _g31_vk_water_diff_px)
		assert_cb.call(_g31_vk_cliff_diff_px == 0, "G31-VK grass leaked %d px onto steep cliff" % _g31_vk_cliff_diff_px)
		assert_cb.call(_g31_vk_road_diff_px == 0, "G31-VK grass leaked %d px onto road" % _g31_vk_road_diff_px)

		# Tread crushing across grass
		_vk_terr.stamp_tread_segment(Vector2(-132.0, -64.0), Vector2(-60.0, -64.0), 5.0, 1.0)
		return false

	if _vk_tick == 13:
		_img_g_tread = _grab_vp()
		var p_grass_t: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -64.0, 8.0))
		_g31_vk_tread_diff_px = _count_diff_pixels(_img_g_on_calm, _img_g_tread, _make_rect_around(p_grass_t, 52, 32), 0.02)
		assert_cb.call(_g31_vk_tread_diff_px > 50, "G31-VK tread crushing diff_px=%d <= 50" % _g31_vk_tread_diff_px)
		assert_cb.call(int(_vk_terr.get_telemetry()["draw_calls"]) == 1, "G31-VK tread dc != 1")
		assert_cb.call(int(_vk_terr.get_telemetry()["vram_bytes"]) == EXPECTED_VRAM_BASE, "G31-VK tread vram changed")

		# Rotor downwash deflection
		_vk_terr.clear_tread_marks()
		_vk_terr.clear_air_field()
		_vk_terr.register_rotor_downwash_source("vk_r", Vector2(-96.0, -64.0), 2.0, 12.0, 52.0, 28.0)
		_vk_terr.step_air_field(0.0)
		return false

	if _vk_tick == 16:
		_img_g_rotor = _grab_vp()
		var p_grass_r: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -64.0, 8.0))
		var p_road_r: Vector2i = _world_to_vp_px(_vk_terr, Vector3(96.0, -104.0, 8.0))
		var p_water_r: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, 64.0, 0.0))
		var p_cliff_r: Vector2i = _world_to_vp_px(_vk_terr, Vector3(96.0, 80.0, 38.0))
		_g31_vk_rotor_diff_px = _count_diff_pixels(_img_g_on_calm, _img_g_rotor, _make_rect_around(p_grass_r, 52, 34), 0.02)
		assert_cb.call(_g31_vk_rotor_diff_px > 50, "G31-VK rotor downwash diff_px=%d <= 50" % _g31_vk_rotor_diff_px)
		assert_cb.call(_count_diff_pixels(_img_g_on_calm, _img_g_rotor, _make_rect_around(p_water_r, 36, 24), 0.005) == 0, "G31-VK rotor downwash leaked onto water")
		assert_cb.call(_count_diff_pixels(_img_g_on_calm, _img_g_rotor, _make_rect_around(p_road_r, 36, 24), 0.005) == 0, "G31-VK rotor downwash leaked onto road")
		assert_cb.call(_count_diff_pixels(_img_g_on_calm, _img_g_rotor, _make_rect_around(p_cliff_r, 32, 24), 0.005) == 0, "G31-VK rotor downwash leaked onto cliff")

		# Blast shockwave deflection
		_vk_terr.clear_air_field()
		_vk_terr.trigger_blast_shockwave(Vector2(-96.0, -64.0), 14.0, 95.0, 16.0, 0.8)
		_vk_terr.step_air_field(0.22)
		return false

	if _vk_tick == 19:
		_img_g_blast = _grab_vp()
		var p_grass_b: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -64.0, 8.0))
		_g31_vk_blast_diff_px = _count_diff_pixels(_img_g_on_calm, _img_g_blast, _make_rect_around(p_grass_b, 56, 36), 0.02)
		assert_cb.call(_g31_vk_blast_diff_px > 50, "G31-VK blast grass diff_px=%d <= 50" % _g31_vk_blast_diff_px)
		assert_cb.call(int(_vk_terr.get_telemetry()["draw_calls"]) == 1, "G31-VK blast dc != 1")
		assert_cb.call(int(_vk_terr.get_telemetry()["vram_bytes"]) == EXPECTED_VRAM_BASE, "G31-VK blast vram changed")

		# ---- Phase 2: GPU MultiMesh Flexible Trees + Shadows (+0 DC) ----
		_vk_terr.load_vsmap_dict(_build_flat_meadow_map())
		_vk_terr.grass_enhanced = false
		_vk_terr.set("animate_water", false)
		_vk_terr.set("animate_air_field", false)
		_vk_terr.clear_air_field()
		_vk_terr.wind_vec_xy = Vector2.ZERO
		_vk_terr.wind_gust_strength = 0.0
		_vk_terr.camera_center_vs = Vector2(0.0, 0.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 40.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.sun_az_deg = 225.0
		_vk_terr.sun_elev_deg = 32.0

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
			"flex_gain": 1.6,
		})
		assert_cb.call(reg_err == OK, "G31-VK register pine_tree swarm failed: err=%d" % int(reg_err))
		_sync_trees(2) # bit 2 == 0 -> rigid negative control
		return false

	if _vk_tick == 22:
		_img_t_rigid_calm = _grab_vp()
		_vk_rigid_swarm_dc = int(_vk_batch.get_swarm_draw_call_count("pine_tree"))
		# Apply strong wind + rotor downwash + blast shockwave to rigid trees (must produce 0 px diff!)
		_vk_terr.wind_vec_xy = Vector2(6.5, 1.5)
		_vk_terr.register_rotor_downwash_source("t_r", Vector2(-80.0, 0.0), 2.0, 12.0, 90.0, 28.0)
		_vk_terr.register_rotor_downwash_source("t_r2", Vector2(50.0, 0.0), 2.0, 12.0, 90.0, 28.0)
		_vk_terr.trigger_blast_shockwave(Vector2(-15.0, 0.0), 14.0, 95.0, 28.0, 0.6)
		_vk_terr.step_air_field(0.35)
		_sync_trees(2)
		return false

	if _vk_tick == 25:
		_img_t_rigid_wind = _grab_vp()
		_g31_vk_rigid_tree_diff_px = _count_diff_pixels(_img_t_rigid_calm, _img_t_rigid_wind, Rect2i(0, 0, VP_W, VP_H), 0.005)
		assert_cb.call(_g31_vk_rigid_tree_diff_px == 0, "G31-VK rigid trees (bit2==0) moved %d px under air field" % _g31_vk_rigid_tree_diff_px)

		# Switch to calm flexible trees (bit 2 == 1 -> flags = 6)
		_vk_terr.clear_air_field()
		_vk_terr.wind_vec_xy = Vector2.ZERO
		_vk_terr.wind_gust_strength = 0.0
		_sync_trees(6)
		return false

	if _vk_tick == 28:
		_img_t_flex_calm = _grab_vp()
		# Apply full wind + rotor downwash + blast shockwave to flexible trees
		_vk_terr.wind_vec_xy = Vector2(6.5, 1.5)
		_vk_terr.register_rotor_downwash_source("t_r", Vector2(-80.0, 0.0), 2.0, 12.0, 90.0, 28.0)
		_vk_terr.register_rotor_downwash_source("t_r2", Vector2(50.0, 0.0), 2.0, 12.0, 90.0, 28.0)
		_vk_terr.trigger_blast_shockwave(Vector2(-15.0, 0.0), 14.0, 95.0, 28.0, 0.6)
		_vk_terr.step_air_field(0.35)
		_sync_trees(6)
		return false

	if _vk_tick == 31:
		_img_t_flex_wind = _grab_vp()
		_vk_flex_swarm_dc = int(_vk_batch.get_swarm_draw_call_count("pine_tree"))
		_g31_vk_tree_dc = int(_vk_terr.get_telemetry()["draw_calls"])
		var td: Dictionary = _measure_trees_diff(_img_t_flex_calm, _img_t_flex_wind)
		_g31_vk_flex_tree_diff_px = int(td["main"])
		_g31_vk_flex_shadow_diff_px = int(td["shadow"])
		assert_cb.call(_g31_vk_tree_dc == 1, "G31-VK tree terrain dc=%d != 1" % _g31_vk_tree_dc)
		assert_cb.call(_vk_flex_swarm_dc == _vk_rigid_swarm_dc and _vk_flex_swarm_dc > 0, "G31-VK flexible trees added DC: rigid=%d flex=%d" % [_vk_rigid_swarm_dc, _vk_flex_swarm_dc])
		assert_cb.call(_g31_vk_flex_tree_diff_px > 80, "G31-VK flexible trees main diff=%d <= 80" % _g31_vk_flex_tree_diff_px)
		assert_cb.call(_g31_vk_flex_shadow_diff_px > 20, "G31-VK flexible trees shadow diff=%d <= 20" % _g31_vk_flex_shadow_diff_px)

		# ---- Phase 3: Ramp-Quantized _fx_rid Dust & Shockwave Rings ----
		_vk_batch.clear_swarm_batch()
		_vk_batch.visible = false
		_vk_terr.clear_air_field()
		_vk_terr.wind_vec_xy = Vector2.ZERO
		_vk_terr.camera_center_vs = Vector2.ZERO
		_vk_fx_unit.visible = true
		_vk_fx_unit.pixel_scale = 2.0
		_vk_fx_unit.yaw_deg = 0.0
		_vk_fx_unit.pitch_deg = 40.0
		_vk_fx_unit.sun_az_deg = 225.0
		_vk_fx_unit.sun_elev_deg = 32.0
		_vk_fx_unit.set_terrain_binding(_vk_terr.get_terrain_shader_binding())
		_vk_fx_unit.set_unit_world_pos(Vector3(0.0, 0.0, 8.0))
		_vk_fx_unit.position = _vk_terr.world_to_canvas_pos(Vector3(0.0, 0.0, 8.0))
		_vk_fx_unit.clear_fx()
		return false

	if _vk_tick == 34:
		_img_fx_base = _grab_vp()
		_vk_fx_unit.emit_rotor_dust_ring(Vector2.ZERO, 20.0, PackedColorArray(), 10, 32.0, 1.0)
		return false

	if _vk_tick == 37:
		_img_fx_dust = _grab_vp()
		var p_fx: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0))
		_g31_vk_fx_dust_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_dust, _make_rect_around(p_fx, 110, 90), 0.02)
		assert_cb.call(_g31_vk_fx_dust_diff_px > 30, "G31-VK emit_rotor_dust_ring diff=%d <= 30" % _g31_vk_fx_dust_diff_px)
		_vk_fx_unit.clear_fx()
		return false

	if _vk_tick == 40:
		_img_fx_clear1 = _grab_vp()
		_g31_vk_fx_clear1_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_clear1, Rect2i(0, 0, VP_W, VP_H), 0.005)
		assert_cb.call(_g31_vk_fx_clear1_diff_px == 0, "G31-VK clear_fx after dust ring left %d px diff" % _g31_vk_fx_clear1_diff_px)
		_vk_fx_unit.emit_shockwave_ring(Vector2.ZERO, 40.0, PackedColorArray(), 1.0)
		_vk_fx_unit.call("_step_fx_specks", 0.25)
		return false

	if _vk_tick == 43:
		_img_fx_sw = _grab_vp()
		var p_fx2: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 8.0))
		_g31_vk_fx_sw_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_sw, _make_rect_around(p_fx2, 120, 96), 0.02)
		assert_cb.call(_g31_vk_fx_sw_diff_px > 30, "G31-VK emit_shockwave_ring diff=%d <= 30" % _g31_vk_fx_sw_diff_px)
		_vk_fx_unit.clear_fx()
		return false

	if _vk_tick == 46:
		_img_fx_clear2 = _grab_vp()
		_g31_vk_fx_clear2_diff_px = _count_diff_pixels(_img_fx_base, _img_fx_clear2, Rect2i(0, 0, VP_W, VP_H), 0.005)
		assert_cb.call(_g31_vk_fx_clear2_diff_px == 0, "G31-VK clear_fx after shockwave ring left %d px diff" % _g31_vk_fx_clear2_diff_px)
		_dispose_vk_nodes()
		return false

	if _vk_tick == 47:
		return false

	if _vk_tick >= 48:
		var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		_g31_vk_orphans_delta = maxi(0, orphans_after - _vk_orphans_before)
		assert_cb.call(orphans_after <= _vk_orphans_before, "G31-VK orphan leak after 2-frame drain: before=%d after=%d" % [_vk_orphans_before, orphans_after])
		_g31_vk_ok = (
			_g31_vk_off_air_diff_px == 0
			and _g31_vk_grass_diff_px > 100
			and _g31_vk_water_diff_px == 0
			and _g31_vk_cliff_diff_px == 0
			and _g31_vk_road_diff_px == 0
			and _g31_vk_tread_diff_px > 50
			and _g31_vk_rotor_diff_px > 50
			and _g31_vk_blast_diff_px > 50
			and _g31_vk_grass_dc == 1
			and _g31_vk_grass_vram == EXPECTED_VRAM_BASE
			and _g31_vk_rigid_tree_diff_px == 0
			and _g31_vk_flex_tree_diff_px > 80
			and _g31_vk_flex_shadow_diff_px > 20
			and _g31_vk_tree_dc == 1
			and _vk_flex_swarm_dc == _vk_rigid_swarm_dc
			and _g31_vk_fx_dust_diff_px > 30
			and _g31_vk_fx_sw_diff_px > 30
			and _g31_vk_fx_clear1_diff_px == 0
			and _g31_vk_fx_clear2_diff_px == 0
			and _g31_vk_orphans_delta == 0
		)
		print("PASS G31-VK-V165: off_air=%d grass=%d(water=%d,cliff=%d,road=%d,tread=%d,rotor=%d,blast=%d,dc=%d,vram=%d) | trees_rigid=%d trees_flex=%d(sh=%d,dc=%d,swarm_dc=%d->%d) | fx_dust=%d(clr=%d) fx_sw=%d(clr=%d) | orphans=%d" % [
			_g31_vk_off_air_diff_px, _g31_vk_grass_diff_px,
			_g31_vk_water_diff_px, _g31_vk_cliff_diff_px, _g31_vk_road_diff_px,
			_g31_vk_tread_diff_px, _g31_vk_rotor_diff_px, _g31_vk_blast_diff_px,
			_g31_vk_grass_dc, _g31_vk_grass_vram,
			_g31_vk_rigid_tree_diff_px, _g31_vk_flex_tree_diff_px, _g31_vk_flex_shadow_diff_px,
			_g31_vk_tree_dc, _vk_rigid_swarm_dc, _vk_flex_swarm_dc,
			_g31_vk_fx_dust_diff_px, _g31_vk_fx_clear1_diff_px,
			_g31_vk_fx_sw_diff_px, _g31_vk_fx_clear2_diff_px,
			_g31_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func _dispose_vk_nodes() -> void:
	if _vk_fx_unit != null and is_instance_valid(_vk_fx_unit):
		_vk_fx_unit.clear_fx()
	if _vk_batch != null and is_instance_valid(_vk_batch):
		_vk_batch.clear_swarm_batch()
	_vk_fx_unit = null
	_vk_batch = null
	_vk_terr = null
	_vk_cam = null
	_free_sync(_vk_vp)
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g31_cpu_ok": _g31_cpu_ok,
		"g31_cpu_ge_ok": _g31_cpu_ge_ok,
		"g31_cpu_sing_ok": _g31_cpu_sing_ok,
		"g31_cpu_blast_t_near": _g31_cpu_blast_t_near,
		"g31_cpu_blast_t_far": _g31_cpu_blast_t_far,
		"g31_cpu_blast_ok": _g31_cpu_blast_ok,
		"g31_cpu_rotor_ok": _g31_cpu_rotor_ok,
		"g31_cpu_vram_guard": _g31_cpu_vram_guard,
		"g31_cpu_state_ok": _g31_cpu_state_ok,
		"g31_cpu_tpl_ok": _g31_cpu_tpl_ok,
		"g31_cpu_orphans_delta": _g31_cpu_orphans_delta,
		"g31_vk_ok": _g31_vk_ok,
		"g31_vk_off_air_diff_px": _g31_vk_off_air_diff_px,
		"g31_vk_grass_diff_px": _g31_vk_grass_diff_px,
		"g31_vk_water_diff_px": _g31_vk_water_diff_px,
		"g31_vk_cliff_diff_px": _g31_vk_cliff_diff_px,
		"g31_vk_road_diff_px": _g31_vk_road_diff_px,
		"g31_vk_tread_diff_px": _g31_vk_tread_diff_px,
		"g31_vk_rotor_diff_px": _g31_vk_rotor_diff_px,
		"g31_vk_blast_diff_px": _g31_vk_blast_diff_px,
		"g31_vk_grass_dc": _g31_vk_grass_dc,
		"g31_vk_grass_vram": _g31_vk_grass_vram,
		"g31_vk_rigid_tree_diff_px": _g31_vk_rigid_tree_diff_px,
		"g31_vk_flex_tree_diff_px": _g31_vk_flex_tree_diff_px,
		"g31_vk_flex_shadow_diff_px": _g31_vk_flex_shadow_diff_px,
		"g31_vk_tree_dc": _g31_vk_tree_dc,
		"g31_vk_fx_dust_diff_px": _g31_vk_fx_dust_diff_px,
		"g31_vk_fx_sw_diff_px": _g31_vk_fx_sw_diff_px,
		"g31_vk_fx_clear1_diff_px": _g31_vk_fx_clear1_diff_px,
		"g31_vk_fx_clear2_diff_px": _g31_vk_fx_clear2_diff_px,
		"g31_vk_orphans_delta": _g31_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_img_g_base = null
	_img_g_off_air = null
	_img_g_on_calm = null
	_img_g_tread = null
	_img_g_rotor = null
	_img_g_blast = null
	_img_t_rigid_calm = null
	_img_t_rigid_wind = null
	_img_t_flex_calm = null
	_img_t_flex_wind = null
	_img_fx_base = null
	_img_fx_dust = null
	_img_fx_clear1 = null
	_img_fx_sw = null
	_img_fx_clear2 = null
	_rm_dir_recursive(TEMP_ROOT)
	_root_node = null
