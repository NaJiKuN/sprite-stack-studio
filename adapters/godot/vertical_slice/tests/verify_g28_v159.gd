@tool
extends RefCounted

## VoxelStack Studio v1.5.9 — Gate G28-v159 (alias G28) Verification
## Headless:
##   - G28-CPU-SIM (M3-01..M3-07 + 20/60/144 Hz Lockstep parity)
##   - G28-CPU-PATHB (PB-MATH-04..06)
##   - G28-CPU-CANVAS2D-BRIDGE (vst2d/1 save/load/reload/baseline/negative controls)
## Live Vulkan (1280x720):
##   - G28-VK-v159 (export-terrain-2d CLI bundle load, telemetry, luma variance, 0-orphan drain)

const _Terrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Batch3D := preload("res://voxel_path_b/VoxelWorldBatch3D.gd")
const _Handback := preload("res://voxel_path_b/VoxelHandbackController.gd")
const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _FF := preload("res://rts_template/RtsFlowField.gd")
const _Journal := preload("res://rts_template/RtsCommandJournal.gd")
const _FactionDB := preload("res://rts_template/RtsFactionDB.gd")
const _GatesG21 := preload("res://vertical_slice/tests/verify_g21_rts.gd")
const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")

const SKIRMISH_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const TEMP_ROOT := "/tmp/g28_bridge"
const VP_W: int = 1280
const VP_H: int = 720
const INT64_MIN: int = -9223372036854775807 - 1

# Vulkan gate state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_vp: SubViewport = null
var _vk_scene: Node = null

# Handover metrics (strictly g28_* keys — never overwrite G21's lockstep_hash!)
var _g28_sim_lockstep_ok: bool = false
var _g28_sim_lockstep_hash: int = 0
var _g28_atan2_max_err: float = 999.0
var _g28_pb04_geo_deg: float = 999.0
var _g28_pb06_rim_diff: float = 999.0
var _g28_pb06_full_diff: float = 999.0
var _g28_bridge_ok: bool = false
var _g28_vk_ok: bool = false
var _g28_vk_vram_bytes: int = -1
var _g28_vk_luma_stddev: float = 0.0
var _g28_vk_orphans_delta: int = -1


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


static func _repo_root_abs() -> String:
	return ProjectSettings.globalize_path("res://").path_join("../..").simplify_path()


static func _quat_geodesic_deg(q: Quaternion, q2: Quaternion) -> float:
	var dq: Quaternion = q.inverse() * q2
	return rad_to_deg(2.0 * atan2(Vector3(dq.x, dq.y, dq.z).length(), absf(dq.w)))


static func _quat_angle_deg(q: Quaternion) -> float:
	var qn: Quaternion = q.normalized()
	return rad_to_deg(2.0 * atan2(Vector3(qn.x, qn.y, qn.z).length(), absf(qn.w)))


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
			var c: Color = img.get_pixel(x, y)
			var l: float = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			vals.append(l)
			sum += l
			x += 16
		y += 16
	if vals.is_empty():
		return 0.0
	var mean: float = sum / float(vals.size())
	var var_s: float = 0.0
	for v in vals:
		var d: float = v - mean
		var_s += d * d
	return sqrt(var_s / float(vals.size()))


# ---------------------------------------------------------------------------
# Headless Gates Entry Point
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, _root_node_in: Node) -> void:
	_test_g28_cpu_sim(assert_cb)
	_test_g28_cpu_pathb(assert_cb)
	_test_g28_cpu_canvas2d_bridge(assert_cb)
	_rm_dir_recursive(TEMP_ROOT)


# ---------------------------------------------------------------------------
# G28-CPU-SIM (M3-01..M3-07 + Lockstep)
# ---------------------------------------------------------------------------

func _test_g28_cpu_sim(assert_cb: Callable) -> void:
	var terr := _Terrain.new()
	var lr: Dictionary = terr.load_map(SKIRMISH_MAP)
	assert_cb.call(bool(lr.get("ok", false)), "G28-CPU-SIM failed to load skirmish_valley map")
	var sim := _Sim.new()
	sim.init_empty_sim(terr, lr.get("map", {}))

	# --- M3-01: L1 bridge hazard decay + VSRS round-trip parity ---
	var bridge_cidx: int = -1
	for ci in range(sim.flow.bridge_cell_lut_u16.size()):
		if sim.flow.bridge_cell_lut_u16[ci] >= 0:
			bridge_cidx = ci
			break
	assert_cb.call(bridge_cidx >= 0, "G28-M3-01 expected at least one L1 bridge cell in skirmish_valley")
	if bridge_cidx >= 0:
		sim.flow.vis_mask[0][bridge_cidx] = 1
		var fidx: int = sim.flow.flat_node_idx(1, bridge_cidx)
		sim.flow._stamp_cbo_hazard_fow(1, bridge_cidx, 100 << 9)
		var hz0: int = (sim.flow.faction_intel_u16[0][fidx] >> 8) & 255
		assert_cb.call(hz0 == 100, "G28-M3-01 expected L1 hazard=100 after stamp, got %d" % hz0)
		assert_cb.call(sim.flow.hazard_sector_mask_u64[0] != 0, "G28-M3-01 hazard_sector_mask_u64[0] must be non-zero after L1 stamp")

		# VSRS round-trip parity of L1 bridge hazard
		var snap_bytes: PackedByteArray = _Journal.encode_snapshot(sim, terr)
		var terr_rt := _Terrain.new()
		var lr_rt: Dictionary = terr_rt.load_map(SKIRMISH_MAP)
		var sim_rt := _Sim.new()
		sim_rt.init_empty_sim(terr_rt, lr_rt.get("map", {}))
		var dec_res: Dictionary = _Journal.decode_snapshot(sim_rt, snap_bytes, terr_rt)
		assert_cb.call(bool(dec_res.get("ok", false)), "G28-M3-01 VSRS decode failed: %s" % str(dec_res.get("error", "")))
		var hz_rt: int = (sim_rt.flow.faction_intel_u16[0][fidx] >> 8) & 255
		assert_cb.call(hz_rt == 100 and sim_rt.flow.hazard_sector_mask_u64[0] == sim.flow.hazard_sector_mask_u64[0], "G28-M3-01 VSRS L1 hazard parity failed (hz_rt=%d)" % hz_rt)
		terr_rt.free()

		for _i in range(40):
			sim.flow.decay_cbo_hazards_tick()
		var hz_after: int = (sim.flow.faction_intel_u16[0][fidx] >> 8) & 255
		assert_cb.call(hz_after == 0, "G28-M3-01 L1 hazard did not decay to 0 after 40 ticks (got %d)" % hz_after)
		assert_cb.call(sim.flow.hazard_sector_mask_u64[0] == 0, "G28-M3-01 hazard_sector_mask_u64[0] must be 0 after 40 ticks (got %d)" % sim.flow.hazard_sector_mask_u64[0])

	# --- M3-02 + M3-06: Radial OPRT-8 clamp (ceil isqrt) & flat-cell settle ---
	var flat_x: int = 0
	var flat_y: int = 0
	var found_flat: bool = false
	for gy in range(2, sim.flow.cd - 2):
		for gx in range(2, sim.flow.cw - 2):
			var cidx_f: int = gy * sim.flow.cw + gx
			if sim.flow.bridge_cell_lut_u16[cidx_f] >= 0:
				continue
			var cx_q: int = sim.flow.cell_center_x_q10(gx)
			var cy_q: int = sim.flow.cell_center_y_q10(gy)
			if sim.flow.sample_terrain_slope_q10(cx_q, cy_q) == Vector2i.ZERO:
				flat_x = cx_q
				flat_y = cy_q
				found_flat = true
				break
		if found_flat:
			break
	assert_cb.call(found_flat, "G28-M3-06 failed to find an explicitly flat cell (slp == Vector2i.ZERO)")

	var u_id: int = sim.spawn_unit_q10({
		"asset_id": "grizzly", "faction": 0,
		"x_q10": flat_x, "y_q10": flat_y, "yaw_bam": 0,
		"speed_q10": 43008, "hp_q10": 327680,
	})
	var u: Dictionary = sim._find_unit_by_uid(u_id)
	assert_cb.call(not u.is_empty(), "G28-M3-02 failed to spawn test unit")
	if not u.is_empty():
		for pair in [[88, 88], [63, 62]]:
			u["tilt_pitch_bam"] = int(pair[0])
			u["tilt_roll_bam"] = int(pair[1])
			u["tilt_vp_q10"] = 0
			u["tilt_vr_q10"] = 0
			sim._step_unit_oprt8_spring_q10(u)
			var tp: int = int(u["tilt_pitch_bam"])
			var tr: int = int(u["tilt_roll_bam"])
			var mag_sq: int = tp * tp + tr * tr
			assert_cb.call(mag_sq <= 7744, "G28-M3-02 pair (%d,%d) clamped to (%d,%d) mag_sq=%d > 7744" % [pair[0], pair[1], tp, tr, mag_sq])
			var q_ent: Quaternion = sim._unit_to_batch_entity(u)["quat_vs"]
			var ang_deg: float = _quat_angle_deg(q_ent)
			assert_cb.call(ang_deg <= 7.8 and ang_deg < 8.0, "G28-M3-02 pair (%d,%d) quat_angle_deg=%.4f > 7.8°" % [pair[0], pair[1], ang_deg])

		# Also verify _unit_to_batch_entity directly clamps raw (63, 62)
		u["tilt_pitch_bam"] = 63
		u["tilt_roll_bam"] = 62
		var q_raw_clamp: Quaternion = sim._unit_to_batch_entity(u)["quat_vs"]
		assert_cb.call(_quat_angle_deg(q_raw_clamp) <= 7.8, "G28-M3-02 _unit_to_batch_entity raw (63,62) exceeded 7.8°")

		# M3-06: settle from (p=-1, vp=0) and (vp=-1, p=0) within 120 ticks on flat cell
		for init_case in [[-1, 0], [0, -1]]:
			u["tilt_pitch_bam"] = int(init_case[0])
			u["tilt_roll_bam"] = 0
			u["tilt_vp_q10"] = int(init_case[1])
			u["tilt_vr_q10"] = 0
			for _tk in range(120):
				sim._step_unit_oprt8_spring_q10(u)
			var settled: bool = (
				int(u["tilt_pitch_bam"]) == 0
				and int(u["tilt_roll_bam"]) == 0
				and int(u["tilt_vp_q10"]) == 0
				and int(u["tilt_vr_q10"]) == 0
			)
			assert_cb.call(settled, "G28-M3-06 init=%s did not settle to (0,0,0,0) in 120 ticks: (%d,%d,%d,%d)" % [
				str(init_case), int(u["tilt_pitch_bam"]), int(u["tilt_roll_bam"]), int(u["tilt_vp_q10"]), int(u["tilt_vr_q10"]),
			])

	# --- M3-03: WEAPON_AA_HOMING anti-stall & no 1.732x explosion ---
	var homing_cases: Array[Dictionary] = [
		{"name": "180_blend512", "v": Vector3i(-2457, 0, 0), "d": Vector3i(65536, 0, 0), "spd": 2457, "blend": 512, "ortho": true},
		{"name": "posX_spd256_b511", "v": Vector3i(256, 0, 0), "d": Vector3i(-65536, 0, 0), "spd": 256, "blend": 511, "ortho": true},
		{"name": "negX_spd256_b511", "v": Vector3i(-256, 0, 0), "d": Vector3i(65536, 0, 0), "spd": 256, "blend": 511, "ortho": true},
		{"name": "sam_prod_b260", "v": Vector3i(-2457, 0, 0), "d": Vector3i(65536, 0, 0), "spd": 2457, "blend": 260, "ortho": true},
		{"name": "diag_near180", "v": Vector3i(-1418, -1418, -1418), "d": Vector3i(65536, 65536, 65700), "spd": 2457, "blend": 512, "ortho": false},
		{"name": "pure_vert_b512", "v": Vector3i(0, 0, -2457), "d": Vector3i(0, 0, 65536), "spd": 2457, "blend": 512, "ortho": true},
		{"name": "pure_vert_b260", "v": Vector3i(0, 0, -2457), "d": Vector3i(0, 0, 65536), "spd": 2457, "blend": 260, "ortho": true},
	]
	for hc in homing_cases:
		sim.projectiles.clear()
		var hv: Vector3i = hc["v"]
		var hd: Vector3i = hc["d"]
		var hspd: int = int(hc["spd"])
		var hblend: int = int(hc["blend"])
		sim._spawn_projectile_q10({
			"kind": _FactionDB.WEAPON_AA_HOMING, "faction": 0, "shooter_uid": u_id, "target_uid": -1,
			"x0_q10": 0, "y0_q10": 0, "z0_q10": 32768,
			"x_q10": 0, "y_q10": 0, "z_q10": 32768,
			"tx_q10": hd.x, "ty_q10": hd.y, "tz_q10": 32768 + hd.z,
			"vx_q10": hv.x, "vy_q10": hv.y, "vz_q10": hv.z,
			"speed_q10": hspd, "turn_blend_q10": hblend, "ttl_ticks": 60,
		})
		sim._step_projectiles_q10()
		assert_cb.call(sim.projectiles.size() == 1, "G28-M3-03 %s disappeared on tick 1" % str(hc["name"]))
		if sim.projectiles.size() == 1:
			var pr: Dictionary = sim.projectiles[0]
			var nvx: int = int(pr["vx_q10"])
			var nvy: int = int(pr["vy_q10"])
			var nvz: int = int(pr["vz_q10"])
			var nmag: float = sqrt(float(nvx * nvx + nvy * nvy + nvz * nvz))
			assert_cb.call(nmag >= 0.95 * float(hspd) and nmag <= 1.05 * float(hspd), "G28-M3-03 %s |nv|=%.2f outside [%.2f, %.2f]" % [str(hc["name"]), nmag, 0.95 * float(hspd), 1.05 * float(hspd)])
			var moved: int = absi(int(pr["x_q10"])) + absi(int(pr["y_q10"])) + absi(int(pr["z_q10"]) - 32768)
			assert_cb.call(moved > 0, "G28-M3-03 %s stalled at origin" % str(hc["name"]))
			if bool(hc["ortho"]):
				var lat_ok: bool = (nvx != 0 or nvy != 0) if (hd.x == 0 and hd.y == 0) else (nvy != 0 or nvz != 0)
				assert_cb.call(lat_ok, "G28-M3-03 %s failed to inject lateral turn (nv=(%d,%d,%d))" % [str(hc["name"]), nvx, nvy, nvz])
			else:
				assert_cb.call(nvz != hv.z or nvx != hv.x, "G28-M3-03 %s did not turn toward target" % str(hc["name"]))
	sim.projectiles.clear()

	# --- M3-04: Upper 32-bit FNV-1a folding ---
	var h_base_step: int = _FF.fnv1a_step(1469598103934665603 & 0x3FFFFFFFFFFFFFFF, 0x12345678)
	var h_flip_step: int = _FF.fnv1a_step(1469598103934665603 & 0x3FFFFFFFFFFFFFFF, 0x12345678 ^ (1 << 32))
	assert_cb.call(h_base_step != h_flip_step, "G28-M3-04 fnv1a_step ignored bit-32 flip")
	var rng_orig: int = sim.rng_state_u64
	var sh_rng0: int = sim.compute_sim_lockstep_hash()
	sim.rng_state_u64 = rng_orig ^ (1 << 32)
	var sh_rng1: int = sim.compute_sim_lockstep_hash()
	sim.rng_state_u64 = rng_orig
	assert_cb.call(sh_rng0 != sh_rng1, "G28-M3-04 bit-32 flip in rng_state_u64 did not change sim hash")

	# --- M3-05: Length-prefixed build_queue hashing ---
	if not u.is_empty():
		var bq_saved: Array = (u["build_queue"] as Array).duplicate()
		u["build_queue"] = ["trooper"] as Array[String]
		var h_tr: int = sim.compute_sim_lockstep_hash()
		u["build_queue"] = ["grizzly"] as Array[String]
		var h_gr: int = sim.compute_sim_lockstep_hash()
		u["build_queue"] = ["a", "bc"] as Array[String]
		var h_abc1: int = sim.compute_sim_lockstep_hash()
		u["build_queue"] = ["ab", "c"] as Array[String]
		var h_abc2: int = sim.compute_sim_lockstep_hash()
		u["build_queue"] = [] as Array[String]
		var h_empty: int = sim.compute_sim_lockstep_hash()
		u["build_queue"] = [""] as Array[String]
		var h_emptystr: int = sim.compute_sim_lockstep_hash()
		u["build_queue"] = bq_saved
		assert_cb.call(h_tr != h_gr, "G28-M3-05 ['trooper'] collided with ['grizzly']")
		assert_cb.call(h_abc1 != h_abc2, "G28-M3-05 ['a','bc'] collided with ['ab','c']")
		assert_cb.call(h_empty != h_emptystr, "G28-M3-05 [] collided with ['']")

	# --- M3-07: atan2_bam 3,600-angle sweep, monotonicity, octants, INT64_MIN ---
	var max_err: float = 0.0
	var reversals: int = 0
	var prev_bam: int = -1
	for i in range(3600):
		var rad: float = deg_to_rad(float(i) * 0.1)
		var dx_a: int = int(round(100000.0 * cos(rad)))
		var dy_a: int = int(round(100000.0 * sin(rad)))
		var got: int = _FF.atan2_bam(dy_a, dx_a)
		var exact_bam: float = fposmod(atan2(float(dy_a), float(dx_a)), TAU) * (4096.0 / TAU)
		var err: float = absf(fposmod(float(got) - exact_bam + 2048.0, 4096.0) - 2048.0)
		if err > max_err:
			max_err = err
		if prev_bam >= 0:
			var step_fwd: int = (got - prev_bam) & 4095
			if step_fwd >= 2048:
				reversals += 1
		prev_bam = got
	_g28_atan2_max_err = max_err
	assert_cb.call(max_err <= 1.0, "G28-M3-07 atan2_bam max_err=%.4f > 1.0 BAM" % max_err)
	assert_cb.call(reversals == 0, "G28-M3-07 atan2_bam had %d monotonicity reversals" % reversals)
	assert_cb.call(_FF.atan2_bam(8625, -5060) == 1370, "G28-M3-07 atan2_bam(8625, -5060) != 1370 (got %d)" % _FF.atan2_bam(8625, -5060))
	var octants: Array = [
		[0, 1000, 0], [1000, 1000, 512], [1000, 0, 1024], [1000, -1000, 1536],
		[0, -1000, 2048], [-1000, -1000, 2560], [-1000, 0, 3072], [-1000, 1000, 3584],
		[0, 0, 0],
	]
	for oc in octants:
		var og: int = _FF.atan2_bam(int(oc[0]), int(oc[1]))
		assert_cb.call(og == int(oc[2]), "G28-M3-07 octant atan2_bam(%d,%d) got %d expected %d" % [oc[0], oc[1], og, oc[2]])
	assert_cb.call(_FF.atan2_bam(INT64_MIN, 0) == 3072, "G28-M3-07 atan2_bam(INT64_MIN, 0) != 3072")
	assert_cb.call(_FF.atan2_bam(0, INT64_MIN) == 2048, "G28-M3-07 atan2_bam(0, INT64_MIN) != 2048")
	assert_cb.call(_FF.atan2_bam(INT64_MIN, INT64_MIN) == 2560, "G28-M3-07 atan2_bam(INT64_MIN, INT64_MIN) != 2560")

	terr.free()

	# --- Deterministic lockstep parity (20 / 60 / 144 Hz + Repeat) ---
	var h20: int = _GatesG21._run_lockstep_hash(360)
	var h60: int = _GatesG21._run_lockstep_hash(120)
	var h144: int = _GatesG21._run_lockstep_hash(50)
	var hrep: int = _GatesG21._run_lockstep_hash(120)
	_g28_sim_lockstep_ok = (h20 == h60 and h60 == h144 and h60 == hrep and h60 != 0)
	_g28_sim_lockstep_hash = h60
	assert_cb.call(_g28_sim_lockstep_ok, "G28-CPU-SIM lockstep mismatch: 20=%d 60=%d 144=%d rep=%d" % [h20, h60, h144, hrep])
	print("PASS G28-CPU-SIM: M3-01..07=OK | atan2_max_err=%.3f BAM | lockstep_hash=%d (20/60/144/rep MATCH)" % [max_err, h60])


# ---------------------------------------------------------------------------
# G28-CPU-PATHB (PB-MATH-04..06)
# ---------------------------------------------------------------------------

func _test_g28_cpu_pathb(assert_cb: Callable) -> void:
	# --- PB-MATH-04: Exact quat_to_zyx_vs decomposition ---
	var max_ypr_err: float = 0.0
	var max_geo_deg: float = 0.0
	var ypr_cases: Array[Vector3] = [
		Vector3(0.0, deg_to_rad(-25.0), deg_to_rad(-25.0)),
		Vector3(deg_to_rad(179.9982), 0.0, 0.0),
		Vector3(deg_to_rad(179.9982), deg_to_rad(-15.0), deg_to_rad(12.0)),
		Vector3(deg_to_rad(37.0), deg_to_rad(6.5), deg_to_rad(-4.0)),
	]
	for ypr in ypr_cases:
		var q_pos: Quaternion = _Handback.quat_from_zyx_vs(ypr.x, ypr.y, ypr.z)
		for sgn in [1.0, -1.0]:
			var q_in: Quaternion = q_pos * sgn
			var dec: Vector3 = _Batch3D.quat_to_zyx_vs(q_in)
			var dy: float = absf(wrapf(dec.x - ypr.x, -PI, PI))
			var dp: float = absf(dec.y - ypr.y)
			var dr: float = absf(dec.z - ypr.z)
			max_ypr_err = maxf(max_ypr_err, maxf(dy, maxf(dp, dr)))
			var q_rec: Quaternion = _Handback.quat_from_zyx_vs(dec.x, dec.y, dec.z)
			var gd: float = _quat_geodesic_deg(q_in, q_rec)
			max_geo_deg = maxf(max_geo_deg, gd)
			assert_cb.call(maxf(dy, maxf(dp, dr)) < 1e-4, "G28-PB-MATH-04 ypr err exceeded 1e-4 rad on %s (sgn=%.0f): dec=%s" % [str(ypr), sgn, str(dec)])
			assert_cb.call(gd < 0.001, "G28-PB-MATH-04 geodesic err %.6f° >= 0.001° on %s" % [gd, str(ypr)])

	# Composed rotating turret on tilted hull: p_q * q_loc
	var p_q: Quaternion = _Handback.quat_from_zyx_vs(deg_to_rad(37.0), deg_to_rad(-18.0), deg_to_rad(14.0))
	var q_loc: Quaternion = _Handback.quat_from_zyx_vs(deg_to_rad(125.0), 0.0, 0.0)
	var q_comp: Quaternion = (p_q * q_loc).normalized()
	var comp_ypr: Vector3 = _Batch3D.quat_to_zyx_vs(q_comp)
	var q_comp_rec: Quaternion = _Handback.quat_from_zyx_vs(comp_ypr.x, comp_ypr.y, comp_ypr.z)
	var comp_gd: float = _quat_geodesic_deg(q_comp, q_comp_rec)
	max_geo_deg = maxf(max_geo_deg, comp_gd)
	assert_cb.call(comp_gd < 0.001, "G28-PB-MATH-04 p_q*q_loc geodesic err %.6f° >= 0.001°" % comp_gd)

	# Zero quaternion guard
	var z_out: Vector3 = _Batch3D.quat_to_zyx_vs(Quaternion(0.0, 0.0, 0.0, 0.0))
	assert_cb.call(z_out == Vector3.ZERO and not is_nan(z_out.x) and not is_nan(z_out.y) and not is_nan(z_out.z), "G28-PB-MATH-04 zero quat must return Vector3.ZERO")
	_g28_pb04_geo_deg = max_geo_deg

	# --- PB-MATH-05: CNS-384 centered at k=64 ([32..96], 0.0 ULP) ---
	assert_cb.call(_Batch3D.encode_cns384_k(0.0, 0.0) == 64, "G28-PB-MATH-05 k(0,0) != 64")
	assert_cb.call(_Batch3D.encode_cns384_k(deg_to_rad(11.25), 0.0) == 96, "G28-PB-MATH-05 k(+11.25,0) != 96")
	assert_cb.call(_Batch3D.encode_cns384_k(deg_to_rad(-11.25), 0.0) == 32, "G28-PB-MATH-05 k(-11.25,0) != 32")
	var inv_p: float = 1.0 / 2048.0
	var fbuf := PackedFloat32Array()
	fbuf.resize(2047)
	var cns_errs: int = 0
	var k_list: Array[int] = [0]
	for k in range(32, 97):
		k_list.append(k)
	for k in k_list:
		for sx in range(1, 2048):
			fbuf[sx - 1] = float(k) + float(sx) * inv_p
		for sx in range(1, 2048):
			var v: float = fbuf[sx - 1]
			if int(floor(v)) != k or int(round((v - floor(v)) * 2048.0)) != sx:
				cns_errs += 1
	assert_cb.call(cns_errs == 0, "G28-PB-MATH-05 CNS-384 0.0 ULP failed with %d errors" % cns_errs)

	# --- PB-MATH-06: stamp_crater vs stamp_crater_q10 rim parity (129x129, cell=8.0) ---
	var t_f := _Terrain.new()
	var t_q := _Terrain.new()
	var flat_buf := PackedFloat32Array()
	flat_buf.resize(129 * 129)
	flat_buf.fill(0.0)
	t_f.set_height_grid(129, 129, 8.0, flat_buf)
	t_q.set_height_grid(129, 129, 8.0, flat_buf.duplicate())
	t_f.stamp_crater(Vector2(10.0, 20.0), 30.0, 8.0, 2.0)
	t_q.stamp_crater_q10(10 * 1024, 20 * 1024, 30 * 1024, 8 * 1024, 2 * 1024)
	var rim_max_diff: float = 0.0
	var full_max_diff: float = 0.0
	for iy in range(129):
		var wy: float = float(iy) * 8.0 - t_f.world_half_d
		var dy: float = wy - 20.0
		for ix in range(129):
			var wx: float = float(ix) * 8.0 - t_f.world_half_w
			var dx: float = wx - 10.0
			var dist: float = sqrt(dx * dx + dy * dy)
			var idx: int = iy * 129 + ix
			var diff: float = absf(t_f.heights[idx] - t_q.heights[idx])
			if diff > full_max_diff:
				full_max_diff = diff
			if dist >= 30.0 and dist < 30.0 * 1.35 and diff > rim_max_diff:
				rim_max_diff = diff
	_g28_pb06_rim_diff = rim_max_diff
	_g28_pb06_full_diff = full_max_diff
	t_f.free()
	t_q.free()
	assert_cb.call(rim_max_diff <= 0.010, "G28-PB-MATH-06 rim_max_diff=%.5f > 0.010 vox" % rim_max_diff)
	assert_cb.call(full_max_diff <= 0.012, "G28-PB-MATH-06 full_max_diff=%.5f > 0.012 vox" % full_max_diff)
	print("PASS G28-CPU-PATHB: PB-MATH-04 max_geo=%.6f° ypr_err=%.6f | PB-MATH-05 0ULP OK | PB-MATH-06 rim=%.5f full=%.5f" % [
		max_geo_deg, max_ypr_err, rim_max_diff, full_max_diff,
	])


# ---------------------------------------------------------------------------
# G28-CPU-CANVAS2D-BRIDGE (vst2d/1 save/load/reload/baseline/negative guards)
# ---------------------------------------------------------------------------

func _test_g28_cpu_canvas2d_bridge(assert_cb: Callable) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	var mk_rc: Error = DirAccess.make_dir_recursive_absolute(TEMP_ROOT)
	assert_cb.call(mk_rc == OK, "G28-CPU-CANVAS2D-BRIDGE mkdir failed: %s" % TEMP_ROOT)

	var terr1 := _VoxelTerrainCanvas2D.new()
	var lres: Dictionary = terr1.load_vsmap(SKIRMISH_MAP)
	assert_cb.call(bool(lres.get("ok", false)), "G28-CPU-CANVAS2D-BRIDGE load skirmish_valley failed")
	terr1.camera_yaw_deg = 135.0
	terr1.pitch_deg = 42.8
	terr1.pixel_scale = 2.0

	var c_flood: Dictionary = terr1.carve_crater(Vector2(-56.0, 0.0), 24.0, 28.0, 1.5)
	var c_dry: Dictionary = terr1.carve_crater(Vector2(-88.0, 0.0), 18.0, 10.0, 1.5)
	assert_cb.call(bool(c_flood.get("ok", false)) and bool(c_dry.get("ok", false)), "G28-CPU-CANVAS2D-BRIDGE failed to carve 2 overlapping craters")
	assert_cb.call(bool(c_flood.get("breached_water", false)) and terr1.is_flooded(-56.0, 0.0), "G28-CPU-CANVAS2D-BRIDGE river-breach crater must flood")
	assert_cb.call(not bool(c_dry.get("breached_water", true)) and not terr1.is_flooded(-88.0, 0.0), "G28-CPU-CANVAS2D-BRIDGE overlapping dry plateau crater must stay dry")

	var state_path: String = TEMP_ROOT.path_join("state.vst2d.json")
	var sres: Dictionary = terr1.save_state_json(state_path)
	assert_cb.call(bool(sres.get("ok", false)) and FileAccess.file_exists(state_path), "G28-CPU-CANVAS2D-BRIDGE save_state_json failed")

	# Fresh node: load_state_json TWICE (must not double-apply craters)
	var terr2 := _VoxelTerrainCanvas2D.new()
	var ld1: Dictionary = terr2.load_state_json(state_path)
	var ld2: Dictionary = terr2.load_state_json(state_path)
	assert_cb.call(bool(ld1.get("ok", false)) and bool(ld2.get("ok", false)), "G28-CPU-CANVAS2D-BRIDGE load_state_json failed")
	assert_cb.call(int(terr2.get_telemetry()["crater_count"]) == 2, "G28-CPU-CANVAS2D-BRIDGE expected crater_count==2 after double load, got %d" % int(terr2.get_telemetry()["crater_count"]))
	assert_cb.call(is_equal_approx(terr2.camera_yaw_deg, 135.0), "G28-CPU-CANVAS2D-BRIDGE camera_yaw_deg=%.2f != 135.0" % terr2.camera_yaw_deg)
	assert_cb.call(is_equal_approx(terr2.pitch_deg, 42.8) and is_equal_approx(terr2.pixel_scale, 2.0), "G28-CPU-CANVAS2D-BRIDGE pitch/pixel_scale mismatch")

	var max_h_diff: float = 0.0
	var flood_mismatch: int = 0
	for py in [-128.0, -56.0, 0.0, 56.0, 128.0]:
		for px in [-128.0, -88.0, -56.0, 0.0, 56.0, 128.0]:
			var hd: float = absf(terr1.sample_height(px, py) - terr2.sample_height(px, py))
			if hd > max_h_diff:
				max_h_diff = hd
			if terr1.is_flooded(px, py) != terr2.is_flooded(px, py):
				flood_mismatch += 1
	assert_cb.call(max_h_diff <= 1e-4, "G28-CPU-CANVAS2D-BRIDGE sample_height diff=%.6f > 1e-4" % max_h_diff)
	assert_cb.call(flood_mismatch == 0, "G28-CPU-CANVAS2D-BRIDGE is_flooded mismatch count=%d" % flood_mismatch)

	# Reload with craters: [] -> verify CPU + GPU _height_wet_buf/_height_wet_img restored to baseline with 0 desync
	var clr_res: Dictionary = terr2.import_scene_state_dict({"schema": "vst2d/1", "craters": []})
	assert_cb.call(bool(clr_res.get("ok", false)) and int(terr2.get_telemetry()["crater_count"]) == 0, "G28-CPU-CANVAS2D-BRIDGE empty craters reload failed")
	var base_desync: int = 0
	for i in range(terr2._heights.size()):
		if terr2._heights[i] != terr2._base_heights[i] or terr2._wet_mask[i] != terr2._base_wet_mask[i]:
			base_desync += 1
		if terr2._height_wet_buf[i * 2] != terr2._heights[i] or terr2._height_wet_buf[i * 2 + 1] != float(terr2._wet_mask[i]):
			base_desync += 1
	var gpu_bytes_mismatch: bool = (terr2._height_wet_img.get_data() != terr2._height_wet_buf.to_byte_array())
	assert_cb.call(base_desync == 0 and not gpu_bytes_mismatch, "G28-CPU-CANVAS2D-BRIDGE baseline/GPU desync: cells=%d img_mismatch=%s" % [base_desync, str(gpu_bytes_mismatch)])

	# Test reload over load_vsmap_dict (no _source_map_path)
	var f_map := FileAccess.open(SKIRMISH_MAP, FileAccess.READ)
	var map_dict: Dictionary = JSON.parse_string(f_map.get_as_text()) as Dictionary
	f_map.close()
	var terr3 := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr3.load_vsmap_dict(map_dict).get("ok", false)), "G28-CPU-CANVAS2D-BRIDGE load_vsmap_dict failed")
	terr3.carve_crater(Vector2(-56.0, 0.0), 20.0, 20.0, 1.5)
	var dict_h_saved: float = terr3.sample_height(-56.0, 0.0)
	var dict_state: Dictionary = terr3.export_scene_state_dict()
	assert_cb.call(bool(terr3.import_scene_state_dict({"schema": "vst2d/1", "craters": []}).get("ok", false)) and int(terr3.get_telemetry()["crater_count"]) == 0, "G28-CPU-CANVAS2D-BRIDGE dict baseline reset failed")
	assert_cb.call(bool(terr3.import_scene_state_dict(dict_state).get("ok", false)) and int(terr3.get_telemetry()["crater_count"]) == 1, "G28-CPU-CANVAS2D-BRIDGE dict replay failed")
	var dict_h_err: float = absf(terr3.sample_height(-56.0, 0.0) - dict_h_saved)
	assert_cb.call(dict_h_err <= 1e-4, "G28-CPU-CANVAS2D-BRIDGE dict state replay height diff=%.6f > 1e-4" % dict_h_err)

	# Negative controls: reject invalid/malicious vst2d/1 without mutating existing state
	var yaw_before: float = terr3.camera_yaw_deg
	var ps_before: float = terr3.pixel_scale
	var cc_before: int = int(terr3.get_telemetry()["crater_count"])
	var h_before: float = terr3.sample_height(-56.0, 0.0)

	var bad_radius: Dictionary = terr3.import_scene_state_dict({
		"schema": "vst2d/1",
		"camera": {"yaw_deg": 222.0},
		"craters": [{"xy": [0.0, 0.0], "radius_vox": 1e308, "depth_vox": 10.0, "rim_vox": 1.0}],
	})
	var bad_ps: Dictionary = terr3.import_scene_state_dict({
		"schema": "vst2d/1",
		"camera": {"yaw_deg": 222.0, "pixel_scale": 0.5},
	})
	var many_units: Array[Dictionary] = []
	for ui in range(129):
		many_units.append({"name": "Unit_%d" % ui, "world_xy": [0.0, 0.0], "unit_height_vox": 12.0})
	var bad_units: Dictionary = terr3.import_scene_state_dict({
		"schema": "vst2d/1",
		"camera": {"yaw_deg": 222.0},
		"units": many_units,
	})
	assert_cb.call(not bool(bad_radius.get("ok", true)), "G28-CPU-CANVAS2D-BRIDGE radius_vox=1e308 must be rejected")
	assert_cb.call(not bool(bad_ps.get("ok", true)), "G28-CPU-CANVAS2D-BRIDGE pixel_scale=0.5 must be rejected")
	assert_cb.call(not bool(bad_units.get("ok", true)), "G28-CPU-CANVAS2D-BRIDGE units>128 must be rejected")
	assert_cb.call(
		is_equal_approx(terr3.camera_yaw_deg, yaw_before)
		and is_equal_approx(terr3.pixel_scale, ps_before)
		and int(terr3.get_telemetry()["crater_count"]) == cc_before
		and is_equal_approx(terr3.sample_height(-56.0, 0.0), h_before),
		"G28-CPU-CANVAS2D-BRIDGE rejected state mutated existing node"
	)

	terr3.free()
	terr2.free()
	terr1.free()
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	assert_cb.call(orphans_d == 0, "G28-CPU-CANVAS2D-BRIDGE orphan leak: delta=%d" % orphans_d)
	_g28_bridge_ok = true
	print("PASS G28-CPU-CANVAS2D-BRIDGE: double_load=OK | h_diff=%.6f | flood_mismatch=%d | gpu_desync=0 | neg_guards=OK | orphans=%d" % [
		max_h_diff, flood_mismatch, orphans_d,
	])


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G28-VK-v159 (1280x720)
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_orphans_before = 0
	_vk_vp = null
	_vk_scene = null


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	if _vk_tick == 1:
		var repo_root: String = _repo_root_abs()
		var bundle_dir: String = TEMP_ROOT.path_join("bundle")
		_rm_dir_recursive(TEMP_ROOT)
		DirAccess.make_dir_recursive_absolute(bundle_dir)
		var out: Array = []
		var rc: int = OS.execute("python3", [
			repo_root.path_join("cli.py"),
			"export-terrain-2d",
			repo_root.path_join("adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"),
			"--out", bundle_dir,
			"--yaw-deg", "135",
			"--pitch-deg", "42.8",
			"--pixel-scale", "2.0",
		], out, true)
		var tscn_path: String = bundle_dir.path_join("skirmish_valley_canvas2d.tscn")
		assert_cb.call(rc == 0 and FileAccess.file_exists(tscn_path), "G28-VK-v159 export-terrain-2d failed (rc=%d): %s" % [rc, "\n".join(out)])
		if rc != 0 or not FileAccess.file_exists(tscn_path):
			_rm_dir_recursive(TEMP_ROOT)
			_vk_done = true
			return true

		_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		var sc_res: Resource = ResourceLoader.load(tscn_path, "", ResourceLoader.CACHE_MODE_IGNORE)
		assert_cb.call(sc_res is PackedScene, "G28-VK-v159 failed to load exported PackedScene: %s" % tscn_path)
		if not (sc_res is PackedScene):
			_rm_dir_recursive(TEMP_ROOT)
			_vk_done = true
			return true

		_vk_vp = SubViewport.new()
		_vk_vp.size = Vector2i(VP_W, VP_H)
		_vk_vp.disable_3d = true
		_vk_vp.transparent_bg = false
		_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_vk_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		_root_node.add_child(_vk_vp)

		_vk_scene = (sc_res as PackedScene).instantiate()
		_vk_vp.add_child(_vk_scene)
		return false

	if _vk_tick == 2 or _vk_tick == 3:
		return false

	if _vk_tick == 4:
		var terr_node: Node = _vk_scene.get_node_or_null("TerrainCanvas") if (_vk_scene != null and is_instance_valid(_vk_scene)) else null
		assert_cb.call(terr_node != null, "G28-VK-v159 exported scene missing TerrainCanvas node")
		var tel_ok: bool = false
		if terr_node != null:
			var tel: Dictionary = terr_node.call("get_telemetry") as Dictionary
			var loaded: bool = bool(tel.get("loaded", false))
			var dc: int = int(tel.get("draw_calls", -1))
			var cc: int = int(tel.get("child_count", -1))
			var vram: int = int(tel.get("vram_bytes", 9999999))
			_g28_vk_vram_bytes = vram
			tel_ok = (loaded and dc == 1 and cc == 0 and vram > 0 and vram <= 262144)
			assert_cb.call(loaded, "G28-VK-v159 TerrainCanvas loaded != true")
			assert_cb.call(dc == 1, "G28-VK-v159 TerrainCanvas draw_calls=%d != 1" % dc)
			assert_cb.call(cc == 0, "G28-VK-v159 TerrainCanvas child_count=%d != 0" % cc)
			assert_cb.call(vram > 0 and vram <= 262144, "G28-VK-v159 TerrainCanvas vram_bytes=%d > 262144" % vram)

		var img: Image = _vk_vp.get_texture().get_image() if (_vk_vp != null and is_instance_valid(_vk_vp)) else null
		var stddev: float = _measure_luma_stddev(img)
		_g28_vk_luma_stddev = stddev
		assert_cb.call(img != null and not img.is_empty() and stddev > 0.005, "G28-VK-v159 rendered frame luma stddev=%.5f <= 0.005" % stddev)
		_g28_vk_ok = (tel_ok and stddev > 0.005)
		return false

	if _vk_tick == 5:
		_dispose_vk_nodes()
		return false

	if _vk_tick == 6:
		return false

	if _vk_tick >= 7:
		var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		var delta: int = maxi(0, orphans_after - _vk_orphans_before)
		_g28_vk_orphans_delta = delta
		assert_cb.call(orphans_after <= _vk_orphans_before, "G28-VK-v159 orphan leak after 2-frame drain: before=%d after=%d" % [_vk_orphans_before, orphans_after])
		_rm_dir_recursive(TEMP_ROOT)
		print("PASS G28-VK-v159: bundle_1280x720=OK | vram=%d<=262144 | luma_stddev=%.4f | orphans_delta=%d" % [
			_g28_vk_vram_bytes, _g28_vk_luma_stddev, delta,
		])
		_vk_done = true
		return true

	return false


func _dispose_vk_nodes() -> void:
	_vk_scene = null
	if _vk_vp != null and is_instance_valid(_vk_vp):
		if _vk_vp.get_parent() != null:
			_vk_vp.get_parent().remove_child(_vk_vp)
		_vk_vp.free()
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g28_sim_lockstep_ok": _g28_sim_lockstep_ok,
		"g28_sim_lockstep_hash": _g28_sim_lockstep_hash,
		"g28_atan2_max_err": _g28_atan2_max_err,
		"g28_pb04_geo_deg": _g28_pb04_geo_deg,
		"g28_pb06_rim_diff": _g28_pb06_rim_diff,
		"g28_pb06_full_diff": _g28_pb06_full_diff,
		"g28_bridge_ok": _g28_bridge_ok,
		"g28_vk_ok": _g28_vk_ok,
		"g28_vk_vram_bytes": _g28_vk_vram_bytes,
		"g28_vk_luma_stddev": _g28_vk_luma_stddev,
		"g28_vk_orphans_delta": _g28_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_rm_dir_recursive(TEMP_ROOT)
	_root_node = null
