@tool
extends RefCounted

## VoxelStack Studio v1.5.2 — Gate G21-RTS + G21-HBF + G21-CBO + G21-VSC Verification Module (<= 400 lines)
## Drives production `RtsUnitSim.gd` & `RtsFlowField.gd` directly across 312 entities in headless & live Vulkan!

const _Rig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _Terrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Vfx := preload("res://voxel_path_b/VoxelVfxDirector.gd")
const _Fow := preload("res://voxel_path_b/VoxelFogOfWar.gd")
const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _FF := preload("res://rts_template/RtsFlowField.gd")

const MAP_PATH := "res://rts_template/maps/skirmish_valley.vsmap.json"
const DIAG_OUT := "/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v152_g21_rts_diagnostic.png"

var _vk_rig: Control = null
var _vk_terr: MeshInstance3D = null
var _vk_env: Node = null
var _vk_fow: RefCounted = null
var _vk_vfx: Node = null
var _vk_sim: RefCounted = null
var _vk_lighting: Dictionary = {}
var _vk_tick: int = 0
var _vk_combat_dc: int = 999
var _vk_combat_rm: int = 999
var _vk_audit_ok: bool = false
var _vk_min_a: int = 0
var _vk_strat_dc: int = 999
var _vk_strat_vfx_dc: int = 999
var _vk_strat_env_dc: int = 999
var _vk_ent_count: int = 0
var _last_sim_ms_avg: float = 0.0
var _last_lockstep_hash: int = 0


static func _build_312_sim(terr: MeshInstance3D) -> RefCounted:
	var lr: Dictionary = terr.load_map(MAP_PATH)
	var sim := _Sim.new()
	sim.init_empty_sim(terr, lr.get("map", {}))
	# Keep exact 2 bridge_arch + 2 pine_tree = 4 static props (+ 308 units = exact 312 entities!)
	while sim.static_props.size() > 4:
		sim.static_props.pop_back()
	# 4 power_factory (2 ally, 2 enemy)
	for fp in [[-240, 140, 0], [-240, -140, 0], [240, 140, 1], [240, -140, 1]]:
		sim.spawn_unit_q10({"asset_id": "power_factory", "faction": fp[2], "x_q10": fp[0] * 1024, "y_q10": fp[1] * 1024, "is_static_building": true, "hp_q10": 1024000, "vision_r_q10": 163840})
	# 160 trooper (80 ally, 80 enemy crossing open south meadow -> tests Q10-ACL lanes + H-SFA!)
	for i in range(80):
		var r: int = i / 10; var c: int = i % 10
		var a_id: int = sim.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": (-340 + c * 16) * 1024, "y_q10": (-240 + r * 14) * 1024, "speed_q10": 26624, "hp_q10": 92160, "range_r_q10": 49152})
		sim.command_move_unit_q10(a_id, (-120 + c * 16) * 1024, (-240 + r * 14) * 1024)
		var e_id: int = sim.spawn_unit_q10({"asset_id": "trooper", "faction": 1, "x_q10": (180 + c * 16) * 1024, "y_q10": (-240 + r * 14) * 1024, "speed_q10": 26624, "hp_q10": 92160, "range_r_q10": 49152})
		sim.command_move_unit_q10(e_id, (-40 + c * 16) * 1024, (-240 + r * 14) * 1024)
	# 80 grizzly (40 ally crossing span_1 y=-28 + 40 enemy crossing span_0 y=+28 -> >=10 over!)
	for i in range(40):
		var lane_a: int = -28 if i < 24 else 28
		var ax: int = -84 - (i % 24) * 14 if i < 24 else -108 - (i - 24) * 18
		var ta: int = sim.spawn_unit_q10({"asset_id": "grizzly", "faction": 0, "x_q10": ax * 1024, "y_q10": lane_a * 1024, "yaw_bam": 3072, "speed_q10": 43008, "hp_q10": 327680, "range_r_q10": 65536})
		sim.command_move_unit_q10(ta, 180 * 1024, lane_a * 1024)
		var lane_e: int = 28 if i < 24 else -28
		var ex: int = 84 + (i % 24) * 14 if i < 24 else 108 + (i - 24) * 18
		var te: int = sim.spawn_unit_q10({"asset_id": "grizzly", "faction": 1, "x_q10": ex * 1024, "y_q10": lane_e * 1024, "yaw_bam": 1024, "speed_q10": 43008, "hp_q10": 327680, "range_r_q10": 65536})
		sim.command_move_unit_q10(te, -180 * 1024, lane_e * 1024)
	# 36 hover_skiff (20x30x7 cruising N/S along X=0 under-bridge 50-vox arch channel!)
	for i in range(18):
		var sx_a: int = -10 + (i % 3) * 10
		var sa: int = sim.spawn_unit_q10({"asset_id": "hover_skiff", "faction": 0, "domain": _FF.DOMAIN_AMPHIBIOUS, "x_q10": sx_a * 1024, "y_q10": (-74 - i * 16) * 1024, "yaw_bam": 0, "speed_q10": 49152, "hp_q10": 204800, "range_r_q10": 57344})
		sim.command_move_unit_q10(sa, sx_a * 1024, 220 * 1024)
		var sx_e: int = -10 + ((i + 1) % 3) * 10
		var se: int = sim.spawn_unit_q10({"asset_id": "hover_skiff", "faction": 1, "domain": _FF.DOMAIN_AMPHIBIOUS, "x_q10": sx_e * 1024, "y_q10": (74 + i * 16) * 1024, "yaw_bam": 2048, "speed_q10": 49152, "hp_q10": 204800, "range_r_q10": 57344})
		sim.command_move_unit_q10(se, sx_e * 1024, -220 * 1024)
	# 16 mech_walker + 12 gunship (total units=308 + 4 props = 312 entities!)
	for i in range(8):
		sim.spawn_unit_q10({"asset_id": "mech_walker", "faction": 0, "x_q10": (-160 - i * 18) * 1024, "y_q10": 100 * 1024, "speed_q10": 26624, "hp_q10": 430080})
		sim.spawn_unit_q10({"asset_id": "mech_walker", "faction": 1, "x_q10": (160 + i * 18) * 1024, "y_q10": 100 * 1024, "speed_q10": 26624, "hp_q10": 430080})
	for i in range(6):
		sim.spawn_unit_q10({"asset_id": "gunship", "faction": 0, "domain": _FF.DOMAIN_AIR, "caster_layer": 1, "x_q10": (-140 + i * 24) * 1024, "y_q10": 180 * 1024, "z_q10": 49152})
		sim.spawn_unit_q10({"asset_id": "gunship", "faction": 1, "domain": _FF.DOMAIN_AIR, "caster_layer": 1, "x_q10": (140 - i * 24) * 1024, "y_q10": 180 * 1024, "z_q10": 49152})
	sim.refresh_all_vision_now()
	return sim


static func _run_lockstep_hash(dt_units: int) -> int:
	var terr := _Terrain.new()
	var sim: RefCounted = _build_312_sim(terr)
	var wall_gx: int = sim.flow.world_to_cell_x(-160 * 1024)
	var wall_gy: int = sim.flow.world_to_cell_y(160 * 1024)
	sim.flow.register_destructible_bricks_q10(wall_gx, wall_gy - 2, wall_gx + 1, wall_gy + 2, 0x01FF)
	var total_u: int = 180 * _Sim.FIXED_TICK_UNITS # 21,600 LCM units == exact 180 ticks!
	var cur_u: int = 0
	var did_c: bool = false; var did_cr: bool = false; var did_bl: bool = false
	while cur_u < total_u:
		var step_u: int = mini(dt_units, total_u - cur_u)
		sim.step_fixed_units(step_u)
		cur_u += step_u
		if not did_c and sim.sim_tick >= 30:
			did_c = true
			var wz: int = sim.flow.cell_h_q10[wall_gy * sim.flow.cw + wall_gx]
			sim.carve_brick_sphere_q10(-156 * 1024, 160 * 1024, wz + 16384, 18432)
		if not did_cr and sim.sim_tick >= 45:
			did_cr = true
			sim.stamp_crater_q10(-180 * 1024, -100 * 1024, 18432, 6144, 2048, 0)
		if not did_bl and sim.sim_tick >= 60:
			did_bl = true
			sim.detonate_blast_q10(0, 28 * 1024, 0, 102400, 6, 0)
	var h: int = sim.compute_sim_lockstep_hash()
	terr.free()
	return h


func run_headless_gates(assert_fn: Callable, _root_node: Node = null) -> void:
	# 1. Exact LCM=7200 Lockstep (20 / 60 / 144 Hz + Repeat) over 180 ticks on 312 entities
	var h20: int = _run_lockstep_hash(360)
	var h60: int = _run_lockstep_hash(120)
	var h144: int = _run_lockstep_hash(50)
	var hrep: int = _run_lockstep_hash(120)
	_last_lockstep_hash = h60
	assert_fn.call(h20 == h60 and h60 == h144 and h60 == hrep, "G21-RTS Lockstep hash mismatch: 20=%d 60=%d 144=%d rep=%d" % [h20, h60, h144, hrep])

	# 2. Watertight 312-unit Bridge + Q10-FIM + Q10-ACL + OPRT-8 + H-SFA check
	var terr := _Terrain.new()
	var sim: RefCounted = _build_312_sim(terr)
	var ents_312: Array[Dictionary] = sim.build_batch_entities()
	assert_fn.call(ents_312.size() == 312, "G21-RTS expected 312 entities, got %d" % ents_312.size())
	var fim_chk: Dictionary = sim.flow.eval_q10_fim_anisotropy_and_d4_check()
	assert_fn.call(float(fim_chk["open_anisotropy_pct"]) < 0.9 and float(fim_chk["corner_err_pct"]) < 1.5 and int(fim_chk["d4_max_diff"]) == 0, "G21-RTS Q10-FIM failed: %s" % str(fim_chk))

	var water_viol: int = 0; var parapet_viol: int = 0; var spin_viol: int = 0; var pier_viol: int = 0; var tilt_viol: int = 0
	var tanks_over := {}; var skiffs_under := {}
	var t_sim0: int = Time.get_ticks_usec()
	for _t in range(240):
		sim.step_fixed_tick()
		for u in sim.units:
			if not bool(u["alive"]): continue
			var ux: int = int(u["x_q10"]); var uy: int = int(u["y_q10"]); var uz: int = int(u["z_q10"])
			var lay: int = int(u["layer_id"]); var dom: int = int(u["domain"])
			if absi(int(u["tilt_pitch_bam"])) > _Sim.MAX_TILT_BAM or absi(int(u["tilt_roll_bam"])) > _Sim.MAX_TILT_BAM:
				tilt_viol += 1
			if dom == _FF.DOMAIN_GROUND and lay == 0 and uz < sim.flow.water_level_q10 - 1024:
				water_viol += 1
			if lay == 1:
				var sid: int = int(u["span_id"])
				if sid >= 0 and sid < sim.flow.platforms_q10.size():
					var clat: int = int(sim.flow.platforms_q10[sid]["center_lat_q10"])
					if absi(uy - clat) > 2560: parapet_viol += 1
					var dyaw: int = mini(absi(_FF.angle_diff_bam(3072, int(u["yaw_bam"]))), absi(_FF.angle_diff_bam(1024, int(u["yaw_bam"]))))
					if dyaw > 140: spin_viol += 1 # <= ~12.3 deg from span axis
					if str(u["asset_id"]) == "grizzly" and uz == 24576:
						tanks_over[int(u["uid"])] = true
			if str(u["asset_id"]) == "hover_skiff":
				var scidx: int = sim.flow.world_to_cell_y(uy) * sim.flow.cw + sim.flow.world_to_cell_x(ux)
				if sim.flow.pier_blocked_u8[scidx] != 0: pier_viol += 1
				if absi(ux) <= 25600 and ((uy >= 8192 and uy <= 49152) or (uy >= -49152 and uy <= -8192)) and uz <= 1024:
					skiffs_under[int(u["uid"])] = true
	var sim_ms_avg: float = float(Time.get_ticks_usec() - t_sim0) / (240.0 * 1000.0)
	_last_sim_ms_avg = sim_ms_avg
	var acl_nonzero: int = 0
	for b in sim.flow.cell_flow_u8[0]:
		if b != 0: acl_nonzero += 1
	assert_fn.call(water_viol == 0 and parapet_viol == 0 and spin_viol == 0 and pier_viol == 0 and tilt_viol == 0, "G21-RTS bridge/domain viols: w=%d par=%d sp=%d pr=%d tilt=%d" % [water_viol, parapet_viol, spin_viol, pier_viol, tilt_viol])
	assert_fn.call(tanks_over.size() >= 10 and skiffs_under.size() >= 5, "G21-RTS multi-layer traffic low: tanks_over=%d skiffs_under=%d" % [tanks_over.size(), skiffs_under.size()])
	assert_fn.call(acl_nonzero > 0, "G21-RTS Q10-ACL cell_flow_u8 remained zero")

	# 3. G21-HBF + G21-CBO + G21-VSC isolated precision falsification on clean skirmish_valley
	var t2 := _Terrain.new()
	var lr2: Dictionary = t2.load_map(MAP_PATH)
	var s2 := _Sim.new()
	s2.init_empty_sim(t2, lr2.get("map", {}))
	var fl: _FF = s2.flow

	# 3a. 25° ridge 3D Shadowcasting occlusion vs elevated scout
	var rgx: int = fl.world_to_cell_x(-200 * 1024); var rgy: int = fl.world_to_cell_y(-160 * 1024)
	for dy in range(-4, 5):
		var c_r: int = (rgy + dy) * fl.cw + rgx
		fl.cell_h_q10[c_r] = fl.cell_h_q10[c_r] + 28672 # +28 vox ridge!
		fl.slab_floor_q10[c_r] = fl.cell_h_q10[c_r]
	var low_sc: int = s2.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": (-224 * 1024), "y_q10": (-160 * 1024), "vision_r_q10": 131072})
	s2.refresh_all_vision_now()
	var behind_c: int = rgy * fl.cw + (rgx + 3)
	assert_fn.call(not fl.is_cell_visible_q10(0, behind_c), "G21-HBF 25° ridge failed to occlude valley scout")
	var hi_sc: int = s2.spawn_unit_q10({"asset_id": "gunship", "faction": 0, "domain": _FF.DOMAIN_AIR, "x_q10": (-224 * 1024), "y_q10": (-160 * 1024), "z_q10": fl.cell_h_q10[rgy * fl.cw + rgx] + 16384, "vision_r_q10": 131072})
	s2.refresh_all_vision_now()
	assert_fn.call(fl.is_cell_visible_q10(0, behind_c), "G21-HBF elevated scout failed to see over ridge")
	s2._find_unit_by_uid(low_sc)["alive"] = false; s2._find_unit_by_uid(hi_sc)["alive"] = false

	# 3b. Bridge SLAB_ROOF LOS block + Air strike == 0 + CBO T_vert == 0 + p_arch >= 2.20*p_open + VSC under-arch 0x07 & air cap <= 24576
	var br_tk: int = s2.spawn_unit_q10({"asset_id": "grizzly", "faction": 0, "layer_id": 1, "span_id": 0, "x_q10": 0, "y_q10": 28 * 1024, "z_q10": 24576})
	var un_sk: int = s2.spawn_unit_q10({"asset_id": "hover_skiff", "faction": 1, "domain": _FF.DOMAIN_AMPHIBIOUS, "x_q10": 0, "y_q10": 28 * 1024, "z_q10": 0})
	var gs_hi: int = s2.spawn_unit_q10({"asset_id": "gunship", "faction": 0, "domain": _FF.DOMAIN_AIR, "x_q10": 0, "y_q10": 28 * 1024, "z_q10": 65536})
	var br_los: Dictionary = fl.trace_los_q10(0, 28 * 1024, 24576 + 8192, 1, 0, 28 * 1024, 4096, 0)
	assert_fn.call(bool(br_los["blocked"]) and int(br_los["hit_slab"]) == _FF.SLAB_ROOF, "G21-HBF bridge SLAB_ROOF failed: %s" % str(br_los))
	assert_fn.call(s2.eval_air_strike_damage_q10(gs_hi, un_sk, 102400) == 0, "G21-HBF under-bridge air strike must be 0")

	var c_arch0: int = fl.world_to_cell_y(28 * 1024) * fl.cw + fl.world_to_cell_x(0)
	var c_arch2: int = fl.world_to_cell_y(28 * 1024) * fl.cw + fl.world_to_cell_x(16 * 1024)
	var c_open0: int = fl.world_to_cell_y(160 * 1024) * fl.cw + fl.world_to_cell_x(-200 * 1024)
	var c_open2: int = fl.world_to_cell_y(160 * 1024) * fl.cw + fl.world_to_cell_x(-184 * 1024)
	var p_tvert: int = s2.eval_cbo_probe_q10(c_arch0, 1, c_arch0, 0, 102400)
	var p_arch: int = s2.eval_cbo_probe_q10(c_arch0, 0, c_arch2, 0, 102400)
	var p_open: int = s2.eval_cbo_probe_q10(c_open0, 0, c_open2, 0, 102400)
	assert_fn.call(p_tvert == 0, "G21-CBO T_vert must be 0, got %d" % p_tvert)
	assert_fn.call(p_arch * 100 >= p_open * 220, "G21-CBO arch amplification failed: p_arch=%d vs 2.20*p_open=%d" % [p_arch, (p_open * 220) / 100])

	var sm_arch: int = s2.get_vsc_shadow_mask(0, c_arch0)
	var r_air_arch: int = s2.eval_vsc_air_detect_radius_q10(gs_hi, c_arch0, 0)
	var r_open_sc: int = s2.eval_vsc_detect_radius_q10(br_tk, c_open0, 0)
	var r_shd_sc: int = s2.eval_vsc_detect_radius_q10(br_tk, c_arch0, 0)
	assert_fn.call((sm_arch & 0x07) == 0x07 and r_air_arch <= 24576 and r_shd_sc * 100 <= r_open_sc * 60, "G21-VSC arch/conceal failed: sm=%d air=%d shd=%d open=%d" % [sm_arch, r_air_arch, r_shd_sc, r_open_sc])

	# 3c. Crater rim: Q10-CBO p_crater <= 0.70*p_open_8vox & 4-op instant hull-down -35%
	var c_op1: int = fl.world_to_cell_y(160 * 1024) * fl.cw + fl.world_to_cell_x(-192 * 1024)
	var p_open_8: int = s2.eval_cbo_probe_q10(c_open0, 0, c_op1, 0, 102400)
	var cr_x: int = -160 * 1024; var cr_y: int = -260 * 1024
	s2.stamp_crater_q10(cr_x, cr_y, 16384, 12288, 3072, 0) # r=16 >= 14 Nyquist guard, depth=12, rim=+3
	var cg_in: int = fl.world_to_cell_x(cr_x); var cy_in: int = fl.world_to_cell_y(cr_y)
	var c_cr_in: int = cy_in * fl.cw + cg_in
	var c_cr_rim: int = cy_in * fl.cw + (cg_in + 1)
	var p_crater: int = s2.eval_cbo_probe_q10(c_cr_in, 0, c_cr_rim, 0, 102400)
	assert_fn.call(p_crater * 100 <= p_open_8 * 70, "G21-CBO crater attenuation failed: p_cr=%d vs 0.70*p_op8=%d" % [p_crater, (p_open_8 * 70) / 100])
	var hd_def: int = s2.spawn_unit_q10({"asset_id": "grizzly", "faction": 1, "x_q10": cr_x, "y_q10": cr_y})
	var hd_atk: int = s2.spawn_unit_q10({"asset_id": "grizzly", "faction": 0, "x_q10": cr_x + (32 * 1024), "y_q10": cr_y})
	var op_def: int = s2.spawn_unit_q10({"asset_id": "grizzly", "faction": 1, "x_q10": -200 * 1024, "y_q10": 160 * 1024, "z_q10": int(s2._find_unit_by_uid(hd_def)["z_q10"])})
	var op_atk: int = s2.spawn_unit_q10({"asset_id": "grizzly", "faction": 0, "x_q10": -168 * 1024, "y_q10": 160 * 1024, "z_q10": int(s2._find_unit_by_uid(hd_atk)["z_q10"])})
	var dmg_hd: int = s2.compute_direct_damage_q10(hd_atk, hd_def, 102400)
	var dmg_op: int = s2.compute_direct_damage_q10(op_atk, op_def, 102400)
	assert_fn.call(fl.has_hull_down_defilade_q10(cg_in, cy_in, cg_in + 4, cy_in) and dmg_hd * 100 <= dmg_op * 66, "G21-HBF instant 4-op hull-down failed: hd=%d vs open=%d" % [dmg_hd, dmg_op])

	# 3d. 16-vox (2-cell) destructible blast wall with solid support piers -> 0-tick FOW + LOS + Venturi + Sunbeam + Far Lintel Shadow!
	var wx: int = 84; var wy: int = 84 # East plateau (z = +18 vox, flat)
	fl.register_destructible_bricks_q10(wx, wy - 7, wx + 1, wy + 7, 0x01FF) # 2-cell thick x 15-cell wide (>r=6) x 72-vox tall wall
	var w_cx: int = (fl.cell_center_x_q10(wx) + fl.cell_center_x_q10(wx + 1)) >> 1
	var w_cy: int = fl.cell_center_y_q10(wy)
	var w_z: int = fl.cell_h_q10[wy * fl.cw + wx]
	var sc_w: int = s2.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": fl.cell_center_x_q10(wx - 2), "y_q10": w_cy, "vision_r_q10": 131072})
	s2.refresh_all_vision_now()
	var c_w_pre: int = wy * fl.cw + (wx - 1)
	var c_w_post: int = wy * fl.cw + (wx + 2)
	assert_fn.call(not fl.is_cell_visible_q10(0, c_w_post), "G21-HBF intact blast wall failed to block 3D FOW")
	assert_fn.call(s2.eval_cbo_probe_q10(c_w_pre, 0, c_w_post, 0, 102400) == 0, "G21-CBO intact wall must block blast == 0")
	# Down-sun shadow cell (-X, +Y for sun_az=315°) before carve: verify low shadow & ambush bonus >= 128,000!
	var c_shd_near: int = (wy + 1) * fl.cw + (wx - 1)
	var c_shd_far: int = (wy + 3) * fl.cw + (wx - 3)
	assert_fn.call((s2.get_vsc_shadow_mask(0, c_shd_near) & 1) != 0, "G21-VSC intact wall must cast near down-sun shadow")
	var amb_u: int = s2.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": fl.cell_center_x_q10(wx - 1), "y_q10": fl.cell_center_y_q10(wy + 1)})
	var amb_d: int = s2.eval_vsc_ambush_damage_q10(amb_u, un_sk, 102400)
	assert_fn.call(amb_d >= 128000, "G21-VSC shadow ambush bonus failed: %d < 128000" % amb_d)
	# Carve narrow 2-cell doorway `(wy-1, wy)` `[0..48)` keeping solid side walls (`wy+1`) & supported upper lintel `[48..72)`!
	var w_cy_mid: int = (fl.cell_center_y_q10(wy - 1) + fl.cell_center_y_q10(wy)) >> 1
	s2.carve_brick_sphere_q10(w_cx, w_cy_mid, w_z + 12288, 12288)
	s2.carve_brick_sphere_q10(w_cx, w_cy_mid, w_z + 36864, 12288)
	s2.refresh_all_vision_now()
	assert_fn.call(fl.is_cell_visible_q10(0, c_w_post), "G21-HBF 0-tick carved breach failed to open 3D FOW")
	var los_breach: Dictionary = fl.trace_los_q10(fl.cell_center_x_q10(wx - 2), w_cy, w_z + 8192, 0, fl.cell_center_x_q10(wx + 2), w_cy, w_z + 8192, 0)
	assert_fn.call(not bool(los_breach["blocked"]), "G21-HBF carved breach LOS still blocked")
	assert_fn.call((fl.brick_solid_mask_u16[wy * fl.cw + wx] & 0x01C0) != 0, "G21-HBF 6-neighbor BFS dropped supported upper lintel")
	var u_in_breach: int = s2.spawn_unit_q10({"asset_id": "trooper", "faction": 1, "x_q10": fl.cell_center_x_q10(wx), "y_q10": w_cy})
	assert_fn.call(s2.eval_air_strike_damage_q10(gs_hi, u_in_breach, 102400) == 0, "G21-HBF surviving upper lintel must block high gunship")
	var p_venturi: int = s2.eval_cbo_probe_q10(c_w_pre, 0, c_w_post, 0, 102400)
	assert_fn.call(p_venturi >= 35840, "G21-CBO Venturi breach jet too weak: %d < 35840" % p_venturi)
	# Sunbeam breach at near cell + surviving lintel shadow at far cell!
	var sm_near_after: int = s2.get_vsc_shadow_mask(0, c_shd_near)
	var sm_far_after: int = s2.get_vsc_shadow_mask(0, c_shd_far)
	assert_fn.call((sm_near_after & 1) == 0 and s2.eval_vsc_detect_radius_q10(sc_w, c_shd_near, 0) == s2.eval_vsc_detect_radius_q10(sc_w, c_open0, 0), "G21-VSC carved sunbeam failed to expose near cell")
	assert_fn.call((sm_far_after & 3) != 0, "G21-VSC surviving upper lintel failed to cast far shadow")
	# Shroud isolation: hazard == 0 and conceal == 0 in shrouded corner!
	var c_shroud: int = 120 * fl.cw + 120
	s2.detonate_blast_q10(fl.cell_center_x_q10(120), fl.cell_center_y_q10(120), 0, 102400, 4, 1)
	assert_fn.call(s2.get_faction_cbo_hazard(0, 0, c_shroud) == 0 and s2.get_faction_known_conceal(0, 0, c_shroud) == 0, "G21 shroud leaked hazard or conceal intel")

	# 4. Sleep-safe `born` 0.04s flash (20 Hz & 9/9) + Two-sided SHAPE_BEAM & 8-ray SHAPE_SHOCKWAVE FOW clipping + Rotated 45° 4-Inner-Corner FOW!
	var rig_f := _Rig.new()
	rig_f.ensure_initialized()
	rig_f.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	var fow_f: RefCounted = rig_f.enable_fog_of_war({"world_half_w": 512.0, "world_half_d": 512.0, "grid_size": 128})
	var vfx: Node = rig_f.enable_vfx()
	fow_f.begin_vision_update()
	fow_f.reveal_circle_vs(Vector2(0.0, 0.0), 40.0)
	fow_f.reveal_circle_vs(Vector2(200.0, 286.0), 12.0) # 1 rotated inner corner of 45° 128x128 factory at (200,200)!
	fow_f.commit_texture(1.0)
	var cam_v := Vector3(0.0, -0.73, 0.68)
	vfx.spawn_muzzle_flash(Vector3(0.0, 0.0, 8.0), Color(1, 0.8, 0.3), 6.0, 2.0, 0.04)
	vfx.step_and_upload(0.05, 0.0, cam_v, fow_f) # 20 Hz frame 1: MUST render 1 frame!
	assert_fn.call(vfx.get_active_count() == 1 and vfx._add_mm.instance_count == 1, "G21 born 0.04s flash dropped at 20 Hz")
	vfx.step_and_upload(0.05, 0.0, cam_v, fow_f) # frame 2: MUST expire!
	assert_fn.call(vfx.get_active_count() == 0, "G21 born 0.04s flash failed to expire")
	vfx.spawn_muzzle_flash(Vector3(0.0, 0.0, 8.0), Color(1, 0.8, 0.3), 6.0, 2.0, 0.04)
	vfx.step_and_upload(0.05, 1.0, cam_v, fow_f) # 9/9 zoom sleep: MUST NOT leak born flash!
	vfx.step_and_upload(0.05, 0.0, cam_v, fow_f)
	assert_fn.call(vfx.get_active_count() == 0, "G21 9/9 sleeping born flash leaked")
	# Two-sided SHAPE_BEAM crossing shroud -> visible -> shroud!
	vfx.spawn_beam(Vector3(-120.0, 0.0, 8.0), Vector3(120.0, 0.0, 8.0), Color(0.2, 0.9, 1.0), 2.5, 2.0, 0.25, 10.0)
	vfx.spawn_shockwave(Vector3(24.0, 0.0, 2.0), 48.0, Color(1, 0.6, 0.2), 0.30, 1.5, 0.35)
	vfx.step_and_upload(0.016, 0.0, cam_v, fow_f)
	var bbuf: PackedFloat32Array = RenderingServer.multimesh_get_buffer(vfx._add_mm.get_rid())
	var beam_half_len: float = Vector3(bbuf[0], bbuf[4], bbuf[8]).length() if bbuf.size() >= 12 else 0.0
	var beam_ox: float = bbuf[3] if bbuf.size() >= 12 else 999.0
	var sw_item: Dictionary = vfx._items[1]
	assert_fn.call(beam_half_len > 15.0 and beam_half_len < 60.0 and absf(beam_ox) < 16.0, "G21 two-sided SHAPE_BEAM FOW clip failed: half_len=%.2f ox=%.2f" % [beam_half_len, beam_ox])
	assert_fn.call(float(sw_item.get("r_vis_cap", 999.0)) < 48.0 and float(sw_item.get("r_vis_cap", 0.0)) >= 4.0, "G21 8-ray SHAPE_SHOCKWAVE FOW cap failed")

	# Rotated 45° 128x128 factory 4-inner-corner FOW test
	var rot_fac := {"id": "f45", "asset_id": "power_factory", "pos_vs": Vector3(200.0, 200.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), PI * 0.25), "fow_team": "enemy"}
	var hid_fac := {"id": "f45_h", "asset_id": "power_factory", "pos_vs": Vector3(-300.0, -300.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), PI * 0.25), "fow_team": "enemy"}
	var filt: Array = rig_f._filter_fow_entities([rot_fac, hid_fac])
	assert_fn.call(filt.size() == 1 and str(filt[0]["id"]) == "f45", "G21 rotated 45° 4-inner-corner FOW check failed: got %d" % filt.size())
	if rig_f.batch != null and rig_f.batch.rd_baker != null:
		rig_f.batch.rd_baker.cleanup()
	t2.cleanup_gpu(); terr.cleanup_gpu()
	rig_f.free(); t2.free(); terr.free()

	print("PASS G21-CPU: Lockstep(20/60/144/rep)=MATCH | 312u(over=%d,under=%d,viols=0,%.2fms/t) | Q10-FIM(open=%.2f%%,cor=%.2f%%,D4=0) | HBF+CBO(arch=%.2fx,vent=%d)+VSC(amb=%d) | VFX+4CornerFOW=OK" % [
		tanks_over.size(), skiffs_under.size(), sim_ms_avg, float(fim_chk["open_anisotropy_pct"]), float(fim_chk["corner_err_pct"]),
		float(p_arch) / maxf(1.0, float(p_open)), p_venturi, amb_d
	])


func start_vulkan_gate(root_node: Node) -> void:
	_vk_tick = 0
	_vk_rig = _Rig.new()
	root_node.add_child(_vk_rig)
	_vk_rig.ensure_initialized()
	_vk_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_vk_rig.size = Vector2(1280.0, 720.0)
	_vk_terr = _Terrain.new()
	var lr: Dictionary = _vk_terr.load_map(MAP_PATH)
	var wz: float = float(_vk_terr.water_level_q10) / 1024.0
	_vk_env = _vk_rig.enable_environment({"water_level_z": wz, "water_reflections": true, "grass": true, "grass_density": 0.55, "particles": true})
	_vk_rig.attach_terrain(_vk_terr)
	_vk_fow = _vk_rig.enable_fog_of_war({"world_half_w": _vk_terr.world_half_w, "world_half_d": _vk_terr.world_half_d, "grid_size": 128})
	_vk_vfx = _vk_rig.enable_vfx()
	for pair in [
		["trooper", "trooper.vsvox"], ["mech_walker", "mech_walker.vsvox"], ["grizzly", "grizzly_v2.vsvox"],
		["gunship", "gunship.vsvox"], ["power_factory", "power_factory_128.vsvox"], ["bridge_arch", "bridge_arch.vsvox"],
		["pine_tree", "pine_tree.vsvox"], ["hover_skiff", "hover_skiff.vsvox"],
	]:
		_vk_rig.batch.register_vsvox_asset(pair[0], "res://vertical_slice/assets/" + pair[1])
	_vk_sim = _build_312_sim(_vk_terr)
	# Advance 90 ticks so tanks are crossing BOTH twin spans while skiffs pass under!
	for _i in range(90):
		_vk_sim.step_fixed_tick()
	_vk_fow.set_vision_masks(_vk_sim.get_explored_mask(0), _vk_sim.get_vis_mask(0))
	_vk_fow.commit_texture(1.0)
	_vk_lighting = {
		"sun_az_deg": 315.0, "sun_el_deg": 56.5, "sun_color": Vector3(1.0, 0.96, 0.88),
		"ambient_color": Vector3(0.32, 0.36, 0.44), "shadow_strength": 0.56, "shading_bands": 5, "hue_shift_strength": 0.36,
		"valley_mist_strength": 0.26, "valley_mist_color": Vector3(0.58, 0.68, 0.78), "valley_mist_max_z": 18.0, "model_scale_mul": 1.0,
	}
	_vk_rig.set_camera(Vector3(0.0, 0.0, 0.0), deg_to_rad(12.0), 1.0, 42.8)
	_vk_vfx.spawn_beam(Vector3(-48.0, -28.0, 32.0), Vector3(48.0, 28.0, 32.0), Color(0.28, 0.94, 1.0), 2.4, 2.2, 0.30, 12.0)
	_vk_vfx.spawn_shockwave(Vector3(0.0, -28.0, 26.0), 24.0, Color(1.0, 0.68, 0.28), 0.30, 1.5, 0.35)


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_vk_tick += 1
	if _vk_sim == null:
		return _vk_tick >= 18
	var dt_step: float = (1.0 / 60.0) if _vk_tick <= 8 else 0.05 # 8 * 0.05 = 0.40s > 0.32s 9/9 icon melt!
	if _vk_tick <= 8:
		_vk_sim.step_fixed_tick()
		_vk_fow.set_vision_masks(_vk_sim.get_explored_mask(0), _vk_sim.get_vis_mask(0))
		_vk_fow.commit_texture(dt_step)
	var ents: Array[Dictionary] = _vk_sim.build_batch_entities()
	_vk_ent_count = ents.size()
	var tel: Dictionary = _vk_rig.render_frame(ents, _vk_lighting, dt_step)
	if _vk_tick == 8:
		_vk_combat_dc = int(tel.get("draw_calls_total", 999))
		_vk_combat_rm = int(tel.get("parts_raymarch", 999))
		var aud: Dictionary = _vk_rig.run_scene_audit(ents, _vk_lighting)
		_vk_audit_ok = bool(aud.get("ok", false))
		var img: Image = _vk_rig.capture_ai_diagnostic_sheet(DIAG_OUT)
		_vk_min_a = 255
		if img != null and not img.is_empty():
			for y in range(0, img.get_height(), 4):
				for x in range(0, img.get_width(), 4):
					_vk_min_a = mini(_vk_min_a, int(round(img.get_pixel(x, y).a * 255.0)))
		else:
			_vk_min_a = 0
		_vk_rig.set_camera(Vector3(0.0, 0.0, 0.0), deg_to_rad(12.0), 0.25, 42.8)
		return false
	if _vk_tick == 16:
		_vk_strat_dc = int(tel.get("draw_calls_total", 999))
		_vk_strat_vfx_dc = int(tel.get("draw_calls_vfx", 999))
		_vk_strat_env_dc = int(tel.get("draw_calls_env", 999))
		assert_fn.call(_vk_audit_ok, "G21-VK run_scene_audit() failed")
		assert_fn.call(_vk_combat_dc <= 18, "G21-VK 312u combat DCs=%d > 18" % _vk_combat_dc)
		assert_fn.call(_vk_combat_rm == 0, "G21-VK OPRT-8 parts_raymarch=%d must be 0" % _vk_combat_rm)
		assert_fn.call(_vk_min_a == 255, "G21-VK diagnostic PNG min_a=%d != 255" % _vk_min_a)
		assert_fn.call(_vk_strat_dc <= 4 and _vk_strat_vfx_dc == 0 and _vk_strat_env_dc == 0, "G21-VK 9/9 zoom DCs failed: tot=%d vfx=%d env=%d" % [_vk_strat_dc, _vk_strat_vfx_dc, _vk_strat_env_dc])
		print("PASS G21-VK: %du | CombatDC=%d<=18 | OPRT8_RM=%d | 9/9_DC=%d(vfx=%d,env=%d)<=4 | Audit=OK | DiagPNG(min_a=%d)=v152_g21_rts_diagnostic.png" % [
			_vk_ent_count, _vk_combat_dc, _vk_combat_rm, _vk_strat_dc, _vk_strat_vfx_dc, _vk_strat_env_dc, _vk_min_a
		])
		if _vk_env != null and is_instance_valid(_vk_env) and _vk_env.has_method("cleanup"):
			_vk_env.call("cleanup")
		if _vk_terr != null and is_instance_valid(_vk_terr) and _vk_terr.has_method("cleanup_gpu"):
			_vk_terr.call("cleanup_gpu")
		if _vk_rig != null and is_instance_valid(_vk_rig) and _vk_rig.batch != null and _vk_rig.batch.rd_baker != null:
			_vk_rig.batch.rd_baker.cleanup()
		if _vk_rig != null and is_instance_valid(_vk_rig):
			_vk_rig.queue_free()
		_vk_rig = null; _vk_terr = null; _vk_env = null; _vk_fow = null; _vk_vfx = null; _vk_sim = null
		return false
	if _vk_tick >= 18:
		return true
	return false


func get_handover_metrics() -> Dictionary:
	return {
		"combat_dc": _vk_combat_dc,
		"strat_dc": _vk_strat_dc,
		"sim_ms_avg": _last_sim_ms_avg,
		"lockstep_hash": _last_lockstep_hash,
	}


func cleanup() -> void:
	if _vk_env != null and is_instance_valid(_vk_env) and _vk_env.has_method("cleanup"):
		_vk_env.call("cleanup")
	if _vk_terr != null and is_instance_valid(_vk_terr) and _vk_terr.has_method("cleanup_gpu"):
		_vk_terr.call("cleanup_gpu")
	if _vk_rig != null and is_instance_valid(_vk_rig):
		var dm = _vk_rig.get("_destructible")
		if dm != null:
			dm.call("clear")
			dm.set("_rig", null)
			dm.set("_batch", null)
			dm.set("_env_module", null)
			_vk_rig.set("_destructible", null)
		if _vk_rig.batch != null and _vk_rig.batch.rd_baker != null:
			_vk_rig.batch.rd_baker.cleanup()
		_vk_rig.queue_free()
	_vk_rig = null
	_vk_terr = null
	_vk_env = null
	_vk_fow = null
	_vk_vfx = null
	_vk_sim = null
