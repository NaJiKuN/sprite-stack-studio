@tool
extends RefCounted

## VoxelStack Studio v1.5.4 — Gate G23 Factions, Ballistics, Abilities, Lockstep & Streaming Verification
## G23-CPU-TECH-POWER, G23-CPU-BALLISTICS-ABILITIES, G23-CPU-LOCKSTEP-VSRS (Headless),
## and G23-VK-STREAMING (Live Vulkan).

const _Terrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _Flow := preload("res://rts_template/RtsFlowField.gd")
const _Journal := preload("res://rts_template/RtsCommandJournal.gd")
const _FactionDB := preload("res://rts_template/RtsFactionDB.gd")
const _VsvoxLoader := preload("res://voxel_path_b/VsvoxLoader.gd")

const MAP_PATH := "res://rts_template/maps/skirmish_valley.vsmap.json"
const RTS_SCENE_PATH := "res://rts_template/RtsStarterScene.tscn"

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _vk_phase: int = 0
var _vk_tick: int = 0
var _rts_root: Control = null
var _g23_combat_dc: int = 999
var _g23_strat_dc: int = 999
var _g23_imp_sb: int = 0
var _g23_shd_sb: int = 0
var _g23_lockstep_hash: int = 0
var _vk_baseline_orphans: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


static func _new_sim(with_init: bool = true, factions: Array[String] = []) -> Array:
	var terr := _Terrain.new()
	var lr: Dictionary = terr.load_map(MAP_PATH)
	var sim := _Sim.new()
	var cfg: Dictionary = {}
	if not factions.is_empty():
		cfg["factions"] = factions
	if with_init:
		sim.init_sim("", terr, lr.get("map", {}), cfg)
	else:
		sim.init_empty_sim(terr, lr.get("map", {}), cfg)
	return [terr, sim]


static func _free_sim(terr: MeshInstance3D) -> void:
	if terr != null and is_instance_valid(terr):
		terr.cleanup_gpu()
		terr.free()


static func _put_str(spb: StreamPeerBuffer, s: String) -> void:
	var utf: PackedByteArray = s.to_utf8_buffer()
	spb.put_u32(utf.size())
	if utf.size() > 0:
		spb.put_data(utf)


static func _count_lru_sbs(lru: Object) -> int:
	if lru == null or not lru.has_method("get_telemetry"):
		return 0
	var tel: Dictionary = lru.call("get_telemetry")
	var page_sbs: Variant = tel.get("page_super_blocks", [])
	if not (page_sbs is Array):
		return 0
	var total: int = 0
	for row in (page_sbs as Array):
		if row is Array:
			for t in (row as Array):
				if int(t) > 0:
					total += 1
	return total


static func _find_first_unit(sim: RefCounted, faction: int, spec_or_role: String, is_bld: bool) -> Dictionary:
	for u in sim.units:
		if not bool(u["alive"]) or int(u["faction"]) != faction or bool(u["is_static_building"]) != is_bld:
			continue
		if str(u.get("spec_id", "")) == spec_or_role or str(u.get("role", "")) == spec_or_role or str(u.get("asset_id", "")) == spec_or_role:
			return u
	return {}


static func _has_visible_cell_in_ring(sim: RefCounted, faction: int, gx: int, gy: int, r_min: int, r_max: int) -> bool:
	var fl: _Flow = sim.flow
	var rmin2: int = r_min * r_min
	var rmax2: int = r_max * r_max
	for ny in range(maxi(0, gy - r_max), mini(fl.cd, gy + r_max + 1)):
		var dy: int = ny - gy
		var ro: int = ny * fl.cw
		for nx in range(maxi(0, gx - r_max), mini(fl.cw, gx + r_max + 1)):
			var dx: int = nx - gx
			var d2: int = dx * dx + dy * dy
			if d2 >= rmin2 and d2 <= rmax2:
				if fl.is_cell_visible_q10(faction, ro + nx):
					return true
	return false


func run_headless_gates(assert_fn: Callable, root_node: Node = null) -> void:
	_assert_fn = assert_fn
	_root_node = root_node
	_test_g23_cpu_tech_power()
	_test_g23_cpu_ballistics_abilities()
	_test_g23_cpu_lockstep_vsrs()
	_root_node = null
	_assert_fn = Callable()


func _test_g23_cpu_tech_power() -> void:
	var pair: Array = _new_sim(true, ["vanguard", "synapse", "nomad"])
	var terr: MeshInstance3D = pair[0]
	var sim: RefCounted = pair[1]
	sim.autopilot_enabled = false
	sim.set_replay_mode(false)

	# 1. 3-faction setup
	_assert_true(sim.num_factions == 3, "G23-TECH-POWER expected num_factions == 3")
	_assert_true(sim.get_faction_archetype(0) == "vanguard" and sim.get_faction_archetype(1) == "synapse" and sim.get_faction_archetype(2) == "nomad", "G23-TECH-POWER faction archetypes mismatch")
	var fac0: Dictionary = _find_first_unit(sim, 0, "war_factory", true)
	var fac2: Dictionary = _find_first_unit(sim, 2, "motor_yard", true)
	_assert_true(not fac0.is_empty() and not fac2.is_empty(), "G23-TECH-POWER missing starting factories for slot 0/2")

	# 2. Power grid brownout (+1 low_power vs +2 normal on req_ticks * 2) & recovery
	sim.recompute_all_factions_power_and_tech()
	_assert_true(not sim.is_faction_low_power(0), "G23-TECH-POWER slot 0 should start powered")
	var f0_uid: int = int(fac0["uid"])
	var t_code: int = sim.faction_db.get_unit_code_by_spec_or_asset("vanguard", "vanguard_trooper")
	_assert_true(sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([f0_uid, t_code]))), "G23-TECH-POWER queue vanguard_trooper failed")
	var p0_start: int = int(fac0.get("build_progress_ticks", 0))
	sim.step_fixed_tick()
	var delta_normal: int = int(fac0.get("build_progress_ticks", 0)) - p0_start
	_assert_true(delta_normal == 2, "G23-TECH-POWER normal power cadence expected +2, got %d" % delta_normal)

	# Drain > Gen to trigger brownout via heavy power_drain buildings
	var pwr_u: Dictionary = _find_first_unit(sim, 0, "power_plant", true)
	_assert_true(not pwr_u.is_empty(), "G23-TECH-POWER missing vanguard power_plant")
	var saved_pout: int = int(pwr_u["power_output_i64"])
	pwr_u["power_output_i64"] = 0
	sim.recompute_faction_power_and_tech_q10(0)
	_assert_true(sim.is_faction_low_power(0), "G23-TECH-POWER expected brownout when power_output=0")
	var p_low_start: int = int(fac0.get("build_progress_ticks", 0))
	sim.step_fixed_tick()
	var delta_low: int = int(fac0.get("build_progress_ticks", 0)) - p_low_start
	_assert_true(delta_low == 1, "G23-TECH-POWER low_power cadence expected +1, got %d" % delta_low)

	# Restore power -> cadence returns to +2
	pwr_u["power_output_i64"] = saved_pout
	sim.recompute_faction_power_and_tech_q10(0)
	_assert_true(not sim.is_faction_low_power(0), "G23-TECH-POWER expected power recovery")
	var p_rec_start: int = int(fac0.get("build_progress_ticks", 0))
	sim.step_fixed_tick()
	var delta_rec: int = int(fac0.get("build_progress_ticks", 0)) - p_rec_start
	_assert_true(delta_rec == 2, "G23-TECH-POWER recovered cadence expected +2, got %d" % delta_rec)

	# 3. Tech prerequisites
	var howitzer_code: int = sim.faction_db.get_unit_code_by_spec_or_asset("vanguard", "howitzer_spg")
	_assert_true(howitzer_code >= 0, "G23-TECH-POWER howitzer_spg unit code missing")
	_assert_true(not sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([f0_uid, howitzer_code]))), "G23-TECH-POWER howitzer_spg must reject before tech_t2")
	var tc_uid: int = sim.place_building_q10("tech_center", -204800, -102400, 0)
	if tc_uid < 0:
		tc_uid = sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("vanguard", "tech_center"), 0, -204800, -102400)
	sim.recompute_faction_power_and_tech_q10(0)
	_assert_true(sim.has_faction_prereqs(0, ["tech_t2"]), "G23-TECH-POWER expected tech_t2 after tech_center")
	sim.credits_i64[0] = 5000
	_assert_true(sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([f0_uid, howitzer_code]))), "G23-TECH-POWER howitzer_spg should queue after tech_t2")

	# 4. CMD_PLACE_BUILDING on partially invalid edge footprint rejects with 0 credits burned
	var bcode_pwr: int = -1
	var v_blds: Array = sim.faction_db.get_faction("vanguard").get("buildings", [])
	for bi in range(v_blds.size()):
		if str((v_blds[bi] as Dictionary).get("spec_id", "")) == "power_plant":
			bcode_pwr = bi
			break
	_assert_true(bcode_pwr >= 0, "G23-TECH-POWER power_plant bcode missing")
	var creds_before: int = int(sim.credits_i64[0])
	var edge_x: int = sim.flow.half_w_q10 - 8192 # half footprint (24 vox = 24576) spills outside map!
	var placed_edge: bool = sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_PLACE_BUILDING, PackedInt64Array([bcode_pwr, edge_x, 0])))
	_assert_true(not placed_edge and int(sim.credits_i64[0]) == creds_before, "G23-TECH-POWER invalid edge CMD_PLACE_BUILDING must reject with 0 credits burned (before=%d after=%d)" % [creds_before, int(sim.credits_i64[0])])

	# 5. Check Slot 2 AI sets a dry flat rally in PHASE_BUILD_ARMY
	sim.ai_states[2]["phase"] = 1 # PHASE_BUILD_ARMY
	sim.ai_states[2]["next_eval_tick"] = sim.sim_tick
	sim.ai_factions[2].evaluate_tick(sim)
	var r2_x: int = int(fac2.get("rally_x_q10", 0))
	var r2_y: int = int(fac2.get("rally_y_q10", 0))
	var r2_cidx: int = sim.flow.world_to_cell_y(r2_y) * sim.flow.cw + sim.flow.world_to_cell_x(r2_x)
	_assert_true(sim.flow.wet_cell_u8[r2_cidx] == 0 and sim.flow.cell_h_q10[r2_cidx] >= sim.flow.water_level_q10, "G23-TECH-POWER Slot 2 AI rally (%d,%d) is wet/flooded" % [r2_x >> 10, r2_y >> 10])
	_free_sim(terr)

	# 6. Empty sim checks: Slot 2 (-288,-288) footprint validity + sensor_spire (26c) / comms_mast (23c) zero self-blindness
	var pair_v: Array = _new_sim(false, ["vanguard", "synapse", "nomad"])
	var terr_v: MeshInstance3D = pair_v[0]
	var sim_v: RefCounted = pair_v[1]
	sim_v.autopilot_enabled = false
	_assert_true(sim_v.is_build_footprint_valid_q10(-294912, -294912, 40960), "G23-TECH-POWER Slot 2 (-288,-288) footprint invalid on empty terrain")
	var ss_spec: Dictionary = sim_v.faction_db.get_spec_by_id("synapse", "sensor_spire")
	var cm_spec: Dictionary = sim_v.faction_db.get_spec_by_id("nomad", "comms_mast")
	var sx_q10: int = -204800; var sy_q10: int = 122880
	var cx_q10: int = 163840; var cy_q10: int = -122880
	sim_v.spawn_from_spec_q10(ss_spec, 1, sx_q10, sy_q10)
	sim_v.spawn_from_spec_q10(cm_spec, 2, cx_q10, cy_q10)
	sim_v.refresh_all_vision_now()
	var sgx: int = sim_v.flow.world_to_cell_x(sx_q10)
	var sgy: int = sim_v.flow.world_to_cell_y(sy_q10)
	var cgx: int = sim_v.flow.world_to_cell_x(cx_q10)
	var cgy: int = sim_v.flow.world_to_cell_y(cy_q10)
	_assert_true(_has_visible_cell_in_ring(sim_v, 1, sgx, sgy, 22, 26), "G23-TECH-POWER sensor_spire failed to reveal cells out to 22-26 cells (self-blind?)")
	_assert_true(_has_visible_cell_in_ring(sim_v, 2, cgx, cgy, 20, 23), "G23-TECH-POWER comms_mast failed to reveal cells out to 20-23 cells (self-blind?)")
	_free_sim(terr_v)

	print("PASS G23-CPU-TECH-POWER: 3F | Brownout(+1/+2)+Recovery | TechPrereqs | ZeroCreditBurn | Slot2Dry | Vision(26c/23c)")


func _test_g23_cpu_ballistics_abilities() -> void:
	# 1. Howitzer SPG 176 vox range + min-range deadzone exclusion
	var pair: Array = _new_sim(false, ["vanguard", "synapse", "nomad"])
	var terr: MeshInstance3D = pair[0]
	var sim: RefCounted = pair[1]
	sim.autopilot_enabled = false
	sim.set_replay_mode(false)
	var how_spec: Dictionary = sim.faction_db.get_spec_by_id("vanguard", "howitzer_spg")
	var trp_spec: Dictionary = sim.faction_db.get_spec_by_id("synapse", "synapse_trooper")
	var how_uid: int = sim.spawn_from_spec_q10(how_spec, 0, -163840, 122880)
	var close_uid: int = sim.spawn_from_spec_q10(trp_spec, 1, -163840 + 20 * 1024, 122880) # 20 vox < 36 vox min_range!
	sim.refresh_all_vision_now()
	sim._rebuild_vfc_spatial_hash_and_spans()
	var how_u: Dictionary = sim._find_unit_by_uid(how_uid)
	_assert_true(int(how_u["range_r_q10"]) == 176 * 1024 and int(how_u["min_range_q10"]) == 36 * 1024, "G23-BALLISTICS howitzer range/min_range mismatch")
	_assert_true(not sim._try_fire_unit_q10(how_u), "G23-BALLISTICS howitzer must NOT fire inside min_range deadzone (20 < 36 vox)")
	# Remove close target and place valid target at 150 vox (<= 176 vox)
	var close_u: Dictionary = sim._find_unit_by_uid(close_uid)
	close_u["alive"] = false
	sim.spawn_from_spec_q10(trp_spec, 1, -163840 + 150 * 1024, 122880)
	sim.refresh_all_vision_now()
	sim._rebuild_vfc_spatial_hash_and_spans()
	_assert_true(sim._try_fire_unit_q10(how_u) and sim.projectiles.size() == 1 and int(sim.projectiles[0]["kind"]) == _FactionDB.WEAPON_ARTILLERY, "G23-BALLISTICS howitzer failed to fire at 150 vox")

	# 2. Bridge-bound artillery shell hitting Layer-0 wall mid-flight (t > 6 and t < t_total - 1) deals blast damage on hit_layer = 0
	var br_cell_x: int = -1; var br_cell_y: int = -1; var br_x_q10: int = 0; var br_y_q10: int = 0; var br_z_q10: int = 24576
	for cidx in range(sim.flow.bridge_cell_lut_u16.size()):
		if sim.flow.bridge_cell_lut_u16[cidx] >= 0:
			br_cell_x = cidx % sim.flow.cw
			br_cell_y = cidx / sim.flow.cw
			br_x_q10 = sim.flow.cell_center_x_q10(br_cell_x)
			br_y_q10 = sim.flow.cell_center_y_q10(br_cell_y)
			var sp_id: int = int(sim.flow.bridge_cell_lut_u16[cidx])
			if sp_id >= 0 and sp_id < sim.flow.platforms_q10.size():
				br_z_q10 = int(sim.flow.platforms_q10[sp_id]["deck_z_q10"])
			break
	_assert_true(br_cell_x >= 0, "G23-BALLISTICS skirmish_valley must contain a bridge cell")

	# Place tall Layer-0 brick wall at midpoint cell along X approach
	var wall_gx: int = clampi(br_cell_x - 6, 2, sim.flow.cw - 3)
	var wall_gy: int = br_cell_y
	var wall_x_q10: int = sim.flow.cell_center_x_q10(wall_gx)
	var wall_y_q10: int = sim.flow.cell_center_y_q10(wall_gy)
	sim.flow.register_destructible_bricks_q10(wall_gx - 1, wall_gy - 1, wall_gx + 1, wall_gy + 1, 0x0FFF)
	var src_x_q10: int = wall_x_q10 - 6 * sim.flow.cell_q10
	var src_z_q10: int = sim.flow.sample_terrain_z_q10(src_x_q10, wall_y_q10) + 8192
	sim.projectiles.clear()
	sim.pending_vfx_events.clear()
	sim.flow.clear_live_blasts()
	sim._spawn_projectile_q10({
		"kind": _FactionDB.WEAPON_ARTILLERY, "faction": 0, "shooter_uid": how_uid,
		"target_uid": -1, "target_layer": 1,
		"x0_q10": src_x_q10, "y0_q10": wall_y_q10, "z0_q10": src_z_q10,
		"tx_q10": br_x_q10, "ty_q10": br_y_q10, "tz_q10": br_z_q10,
		"x_q10": src_x_q10, "y_q10": wall_y_q10, "z_q10": src_z_q10,
		"vx_q10": 0, "vy_q10": 0, "vz_q10": 0, "speed_q10": 2048,
		"arc_h_q10": 16384, "turn_blend_q10": 256, "t_elapsed": 0, "t_total": 30, "ttl_ticks": 40,
		"damage_q10": 49152, "splash_r_cells": 4, "blast_p_q10": 163840, "crater_r_q10": 0,
	})
	var mid_hit_tick: int = -1
	for s_i in range(1, 30):
		sim._step_projectiles_q10()
		if sim.projectiles.is_empty():
			mid_hit_tick = s_i
			break
	_assert_true(mid_hit_tick > 6 and mid_hit_tick < 29, "G23-BALLISTICS expected mid-flight Layer-0 wall intercept (t=%d)" % mid_hit_tick)
	_assert_true(sim.flow.active_blast_count > 0, "G23-BALLISTICS mid-flight Layer-0 wall intercept must propagate blast (NOT abort)")
	var max_l0_p: int = 0
	for by in range(maxi(0, wall_gy - 4), mini(sim.flow.cd, wall_gy + 5)):
		for bx in range(maxi(0, wall_gx - 4), mini(sim.flow.cw, wall_gx + 5)):
			max_l0_p = maxi(max_l0_p, int(sim.flow.blast_pressure_q10[by * sim.flow.cw + bx]))
	_assert_true(max_l0_p > 0, "G23-BALLISTICS expected non-zero Layer-0 blast pressure near wall (got %d)" % max_l0_p)
	sim.flow.clear_live_blasts()

	# 3. Artillery impact on bridge (hit_layer == 1) does NOT carve a crater into riverbed below
	var br_cidx: int = br_cell_y * sim.flow.cw + br_cell_x
	var h_before_br: int = int(sim.flow.cell_h_q10[br_cidx])
	sim.projectiles.clear()
	sim._spawn_projectile_q10({
		"kind": _FactionDB.WEAPON_ARTILLERY, "faction": 0, "shooter_uid": how_uid,
		"target_uid": -1, "target_layer": 1,
		"x0_q10": br_x_q10 - 65536, "y0_q10": br_y_q10, "z0_q10": br_z_q10 + 16384,
		"tx_q10": br_x_q10, "ty_q10": br_y_q10, "tz_q10": br_z_q10,
		"x_q10": br_x_q10 - 65536, "y_q10": br_y_q10, "z_q10": br_z_q10 + 16384,
		"vx_q10": 0, "vy_q10": 0, "vz_q10": 0, "speed_q10": 4096,
		"arc_h_q10": 32768, "turn_blend_q10": 256, "t_elapsed": 11, "t_total": 12, "ttl_ticks": 20,
		"damage_q10": 49152, "splash_r_cells": 3, "blast_p_q10": 163840, "crater_r_q10": 16384,
	})
	sim._step_projectiles_q10()
	_assert_true(int(sim.flow.cell_h_q10[br_cidx]) == h_before_br, "G23-BALLISTICS bridge impact carved riverbed (%d -> %d)" % [h_before_br, int(sim.flow.cell_h_q10[br_cidx])])
	_free_sim(terr)

	# 4. AA_HOMING (152 vox) intercepts airborne target; eval_air_strike_damage_q10 skips bridge for air-vs-air
	var pair_aa: Array = _new_sim(false, ["vanguard", "synapse", "nomad"])
	var terr_aa: MeshInstance3D = pair_aa[0]
	var sim_aa: RefCounted = pair_aa[1]
	sim_aa.autopilot_enabled = false
	var sam_spec: Dictionary = sim_aa.faction_db.get_spec_by_id("synapse", "sam_battery")
	var gs_spec: Dictionary = sim_aa.faction_db.get_spec_by_id("synapse", "interceptor_gunship")
	sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("synapse", "fusion_core"), 1, 229376, -122880)
	var sam_uid: int = sim_aa.spawn_from_spec_q10(sam_spec, 1, 204800, -163840)
	sim_aa.recompute_all_factions_power_and_tech()
	var gs_uid: int = sim_aa.spawn_from_spec_q10(gs_spec, 0, 204800, -163840 + 130 * 1024) # 130 vox <= 152 vox on eastern plateau
	var sam_u: Dictionary = sim_aa._find_unit_by_uid(sam_uid)
	var gs_u: Dictionary = sim_aa._find_unit_by_uid(gs_uid)
	_assert_true(int(sam_u["range_r_q10"]) == 152 * 1024, "G23-BALLISTICS sam_battery range mismatch")
	var gs_hp0: int = int(gs_u["hp_q10"])
	sim_aa.refresh_all_vision_now()
	sim_aa._rebuild_vfc_spatial_hash_and_spans()
	_assert_true(sim_aa._try_fire_unit_q10(sam_u) and sim_aa.projectiles.size() == 1 and int(sim_aa.projectiles[0]["kind"]) == _FactionDB.WEAPON_AA_HOMING, "G23-BALLISTICS SAM failed to launch AA_HOMING missile")
	for _t in range(120):
		sim_aa._step_projectiles_q10()
		if sim_aa.projectiles.is_empty():
			break
	_assert_true(int(gs_u["hp_q10"]) < gs_hp0, "G23-BALLISTICS AA_HOMING missile failed to intercept airborne target")

	# Air-vs-air over bridge cell bypasses roof_cover_u8 shielding; Layer-0 ground unit under bridge IS shielded
	var br2_x: int = 0; var br2_y: int = 0
	for cidx in range(sim_aa.flow.roof_cover_u8.size()):
		if (int(sim_aa.flow.roof_cover_u8[cidx]) & 3) != 0 and sim_aa.flow.bridge_cell_lut_u16[cidx] >= 0:
			br2_x = sim_aa.flow.cell_center_x_q10(cidx % sim_aa.flow.cw)
			br2_y = sim_aa.flow.cell_center_y_q10(cidx / sim_aa.flow.cw)
			break
	var air_att: int = sim_aa.spawn_from_spec_q10(gs_spec, 0, br2_x - 32768, br2_y)
	var air_tgt: int = sim_aa.spawn_from_spec_q10(gs_spec, 1, br2_x, br2_y)
	var gnd_tgt: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("vanguard", "vanguard_trooper"), 1, br2_x, br2_y)
	var gnd_u: Dictionary = sim_aa._find_unit_by_uid(gnd_tgt)
	gnd_u["layer_id"] = 0
	_assert_true(sim_aa.eval_air_strike_damage_q10(air_att, air_tgt, 20480) == 20480, "G23-BALLISTICS air-vs-air over bridge must NOT be blocked by bridge roof")
	_assert_true(sim_aa.eval_air_strike_damage_q10(air_att, gnd_tgt, 20480) == 0, "G23-BALLISTICS ground unit under bridge must be shielded from air strike")

	# 5. All 4 CMD_USE_ABILITY = 14 abilities execute deterministically
	var g_caster: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("vanguard", "grizzly_tank"), 0, -163840, 122880)
	var p_caster: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("synapse", "pulse_skiff"), 1, -140000, 122880)
	var n_caster: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("nomad", "nomad_raider"), 2, -280000, 220000) # outside EMP 72-vox radius
	var a_caster: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("synapse", "aegis_walker"), 1, -140000, 160000)
	var g_u: Dictionary = sim_aa._find_unit_by_uid(g_caster)
	var a_u: Dictionary = sim_aa._find_unit_by_uid(a_caster)
	var n_u: Dictionary = sim_aa._find_unit_by_uid(n_caster)
	a_u["hp_q10"] = maxi(1024, int(a_u["max_hp_q10"]) - 80 * 1024)
	var a_hp_pre: int = int(a_u["hp_q10"])
	_assert_true(sim_aa.apply_command(_Journal.make_command(sim_aa.sim_tick + 1, 0, _Journal.CmdType.CMD_USE_ABILITY, PackedInt64Array([g_caster]))), "G23-ABILITIES overcharge failed")
	_assert_true(int(g_u["overcharge_ticks"]) > 0, "G23-ABILITIES overcharge_ticks not applied")
	_assert_true(sim_aa.apply_command(_Journal.make_command(sim_aa.sim_tick + 1, 1, _Journal.CmdType.CMD_USE_ABILITY, PackedInt64Array([p_caster, int(g_u["x_q10"]), int(g_u["y_q10"])]))), "G23-ABILITIES emp_pulse failed")
	_assert_true(int(g_u["emp_stun_ticks"]) > 0, "G23-ABILITIES emp_stun_ticks not applied")
	_assert_true(sim_aa.apply_command(_Journal.make_command(sim_aa.sim_tick + 1, 2, _Journal.CmdType.CMD_USE_ABILITY, PackedInt64Array([n_caster, int(n_u["x_q10"]), int(n_u["y_q10"])]))), "G23-ABILITIES smoke_screen failed")
	_assert_true(int(n_u["smoke_ticks"]) > 0, "G23-ABILITIES smoke_ticks not applied")
	_assert_true(sim_aa.apply_command(_Journal.make_command(sim_aa.sim_tick + 1, 1, _Journal.CmdType.CMD_USE_ABILITY, PackedInt64Array([a_caster]))), "G23-ABILITIES repair_pulse failed")
	_assert_true(int(a_u["hp_q10"]) > a_hp_pre, "G23-ABILITIES repair_pulse did not heal target")

	# 6. Destroying a turret clears its 0x02 obstacle bit WITHOUT wiping adjacent tank wreck 0x01
	var tur_x: int = -180224; var tur_y: int = -180224
	var tur_uid: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("vanguard", "flak_turret"), 0, tur_x, tur_y)
	sim_aa.flow.add_circle_obstacle_q10(tur_x, tur_y, 12288)
	var tcidx: int = sim_aa.flow.world_to_cell_y(tur_y) * sim_aa.flow.cw + sim_aa.flow.world_to_cell_x(tur_x)
	_assert_true((int(sim_aa.flow.static_obs_u8[tcidx]) & 0x03) == 0x03, "G23-BALLISTICS expected both 0x01 wreck and 0x02 turret bits before destroy")
	sim_aa._kill_unit_q10(sim_aa._find_unit_by_uid(tur_uid))
	_assert_true((int(sim_aa.flow.static_obs_u8[tcidx]) & 0x02) == 0 and (int(sim_aa.flow.static_obs_u8[tcidx]) & 0x01) != 0, "G23-BALLISTICS destroying turret wiped 0x01 wreck bit or left 0x02 (obs=%d)" % int(sim_aa.flow.static_obs_u8[tcidx]))

	# 7. Factory spawns Slot 2 unit on its preferred +Y exit first (fy + 57344)
	var f2_x: int = -294912; var f2_y: int = -294912
	var f2_uid: int = sim_aa.spawn_from_spec_q10(sim_aa.faction_db.get_spec_by_id("nomad", "motor_yard"), 2, f2_x, f2_y)
	var f2_u: Dictionary = sim_aa._find_unit_by_uid(f2_uid)
	f2_u["build_queue"] = ["nomad_raider"]
	f2_u["build_progress_ticks"] = 99999
	var cnt_pre_s2: int = sim_aa.units.size()
	sim_aa._step_factory_production_q10(f2_u)
	_assert_true(sim_aa.units.size() == cnt_pre_s2 + 1, "G23-BALLISTICS Slot 2 factory failed to spawn unit")
	var spawned_s2: Dictionary = sim_aa.units[sim_aa.units.size() - 1]
	_assert_true(int(spawned_s2["x_q10"]) == f2_x and int(spawned_s2["y_q10"]) == f2_y + 57344, "G23-BALLISTICS Slot 2 factory did not use preferred +Y exit (got %d,%d expected %d,%d)" % [int(spawned_s2["x_q10"]), int(spawned_s2["y_q10"]), f2_x, f2_y + 57344])
	_free_sim(terr_aa)

	print("PASS G23-CPU-BALLISTICS-ABILITIES: Howitzer(176v,deadzone) | MidFlightL0 | BridgeNoCrater | AA_Homing(152v) | 4Abilities | ObsBit01/02 | Slot2+YExit")


func _build_synthetic_vsrs_v1(orig_bprog: int) -> PackedByteArray:
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	var cw: int = _Flow.GRID_N
	var cells: int = _Flow.GRID_CELLS
	var vw: int = cw + 1
	var vcnt: int = vw * vw

	# 1. Grid 6 dims + water + nav_spec (NO v2 faction header!)
	spb.put_32(vw); spb.put_32(vw)
	spb.put_64(8192); spb.put_64(8192)
	spb.put_64(524288); spb.put_64(524288)
	spb.put_64(-6144)
	spb.put_64(147456); spb.put_64(1024); spb.put_32(3584); spb.put_64(1546)
	spb.put_u32(0) # pier_ranges
	spb.put_u32(0) # platforms
	spb.put_u32(cells); var road_b := PackedByteArray(); road_b.resize(cells); spb.put_data(road_b)
	spb.put_u32(0) # static_props
	spb.put_u32(0) # wet_mask

	# 6. Sim core state (v1: 2 factions credits & harvest_income ONLY)
	spb.put_64(42); spb.put_64(2); spb.put_64(0)
	spb.put_64(0); spb.put_64(0); spb.put_32(0); spb.put_64(12345)
	spb.put_64(1000); spb.put_64(1000); spb.put_64(0); spb.put_64(0)
	spb.put_u32(0) # resource_nodes
	spb.put_u32(0) # carve_history
	for _af in range(2):
		spb.put_32(0); spb.put_64(30); spb.put_32(0); spb.put_64(999)

	# 7. One factory unit with build_progress_ticks = orig_bprog (NO v2 metadata!)
	spb.put_u32(1)
	_put_str(spb, "v1_fac"); _put_str(spb, "power_factory"); _put_str(spb, "idle")
	spb.put_u8(0) # no status_tint
	spb.put_64(1); spb.put_32(0); spb.put_32(0); spb.put_u8(1); spb.put_32(0)
	spb.put_64(0); spb.put_64(0); spb.put_64(0)
	spb.put_64(0); spb.put_64(0); spb.put_64(0); spb.put_64(0)
	spb.put_32(0); spb.put_32(0); spb.put_32(0); spb.put_32(0); spb.put_32(-1)
	spb.put_64(512000); spb.put_64(512000); spb.put_64(0); spb.put_64(131072); spb.put_64(0); spb.put_64(0)
	spb.put_32(30); spb.put_32(0); spb.put_64(0); spb.put_32(0); spb.put_32(0); spb.put_32(0); spb.put_32(0)
	spb.put_64(24576); spb.put_32(0); spb.put_32(0); spb.put_64(0); spb.put_64(0); spb.put_64(0)
	spb.put_u8(0); spb.put_u8(1); spb.put_u8(0); spb.put_u8(0); spb.put_32(1)
	spb.put_32(0); spb.put_64(0); spb.put_64(0); spb.put_64(0); spb.put_64(0); spb.put_64(0); spb.put_64(0)
	spb.put_32(0); spb.put_u8(0); spb.put_32(orig_bprog)
	spb.put_64(0); spb.put_64(0); spb.put_64(-1); spb.put_64(0)
	spb.put_u32(1); _put_str(spb, "trooper")

	# 8. Flow time-distributed memory
	spb.put_u32(vcnt)
	for _vi in range(vcnt):
		spb.put_32(0)
	spb.put_u32(cells)
	for _ci in range(cells):
		spb.put_u16(0)
	spb.put_u32(cells); var obs_b := PackedByteArray(); obs_b.resize(cells); spb.put_data(obs_b)
	spb.put_32(0); spb.put_u32(0) # active_blast_count, touched
	var empty_c := PackedByteArray(); empty_c.resize(cells)
	for _f in range(2):
		for _b in range(4):
			spb.put_data(empty_c)
		spb.put_data(empty_c)
	spb.put_u32(cells) # total_nodes
	for _f in range(2):
		for _ni in range(cells):
			spb.put_u16(0)
	spb.put_64(0); spb.put_64(0) # hazard_sector_mask[0..1]
	spb.put_64(1); spb.put_64(0); spb.put_32(0) # nav_ver, dirty, cursor
	spb.put_u32(0) # sector cache
	spb.put_u32(cells); spb.put_data(empty_c) # shadow_mask_u8

	var raw: PackedByteArray = spb.data_array
	var chk: int = _Journal.fnv1a_32_bytes(raw)
	var comp: PackedByteArray = raw.compress(FileAccess.COMPRESSION_DEFLATE)
	var hdr := StreamPeerBuffer.new()
	hdr.big_endian = false
	hdr.put_data("VSRS".to_ascii_buffer())
	hdr.put_u32(1)
	hdr.put_u32(raw.size())
	hdr.put_u32(chk)
	hdr.put_u32(comp.size())
	var out: PackedByteArray = hdr.data_array
	out.append_array(comp)
	return out


func _setup_midflight_scenario(sim: RefCounted) -> void:
	sim.autopilot_enabled = false
	sim.set_replay_mode(false)
	var how_uid: int = sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("vanguard", "howitzer_spg"), 0, -163840, 122880)
	sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("synapse", "synapse_trooper"), 1, -163840 + 150 * 1024, 122880)
	sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("synapse", "fusion_core"), 1, 229376, -122880)
	var sam_uid: int = sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("synapse", "sam_battery"), 1, 163840, -122880)
	sim.recompute_all_factions_power_and_tech()
	sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("synapse", "interceptor_gunship"), 0, 163840 - 110 * 1024, -122880)
	var grz_uid: int = sim.spawn_from_spec_q10(sim.faction_db.get_spec_by_id("vanguard", "grizzly_tank"), 0, -180224, 147456)
	sim.refresh_all_vision_now()
	sim._rebuild_vfc_spatial_hash_and_spans()
	sim._try_fire_unit_q10(sim._find_unit_by_uid(how_uid))
	sim._try_fire_unit_q10(sim._find_unit_by_uid(sam_uid))
	sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_USE_ABILITY, PackedInt64Array([grz_uid])))


func _test_g23_cpu_lockstep_vsrs() -> void:
	# 1. 20/60/144 Hz exact lockstep match with active in-flight projectiles + abilities
	var hashes_hz: Array[int] = []
	var snap_mid := PackedByteArray()
	var hash_at_snap: int = 0
	var hash_after_snap: int = 0
	for dt_u in [360, 120, 50]:
		var pair: Array = _new_sim(false, ["vanguard", "synapse", "nomad"])
		var terr: MeshInstance3D = pair[0]
		var sim: RefCounted = pair[1]
		_setup_midflight_scenario(sim)
		_assert_true(sim.projectiles.size() >= 2, "G23-LOCKSTEP expected >= 2 in-flight projectiles")
		var cur_u: int = 0
		var snapped: bool = false
		while cur_u < 10800: # 90 ticks @ 60 Hz
			var step_u: int = mini(dt_u, 10800 - cur_u)
			sim.step_fixed_units(step_u)
			cur_u += step_u
			if dt_u == 120 and not snapped and sim.sim_tick == 12:
				snapped = true
				snap_mid = _Journal.encode_snapshot(sim, terr)
				hash_at_snap = sim.compute_sim_lockstep_hash()
				_assert_true(not sim.projectiles.is_empty(), "G23-VSRS expected active projectiles at mid-flight snapshot tick 12")
		var h_final: int = sim.compute_sim_lockstep_hash()
		hashes_hz.append(h_final)
		if dt_u == 120:
			hash_after_snap = h_final
		_free_sim(terr)
	_assert_true(hashes_hz[0] == hashes_hz[1] and hashes_hz[1] == hashes_hz[2], "G23-LOCKSTEP 20/60/144Hz mismatch: %s" % str(hashes_hz))
	_g23_lockstep_hash = hashes_hz[1]

	# 2. VSRS v2 mid-flight snapshot restore -> 0-bit hash diff
	var pair_r: Array = _new_sim(false)
	var tr: MeshInstance3D = pair_r[0]
	var sr: RefCounted = pair_r[1]
	var dec_r: Dictionary = _Journal.decode_snapshot(sr, snap_mid, tr)
	_assert_true(bool(dec_r.get("ok", false)), "G23-VSRS v2 mid-flight decode failed: %s" % str(dec_r.get("error", "")))
	_assert_true(sr.compute_sim_lockstep_hash() == hash_at_snap, "G23-VSRS v2 hash mismatch right after mid-flight restore")
	for _i in range(78):
		sr.step_fixed_tick()
	_assert_true(sr.compute_sim_lockstep_hash() == hash_after_snap, "G23-VSRS v2 post-restore 0-bit diff failed")
	_free_sim(tr)

	# 3. Synthetic VSRS v1 binary decode doubles u_bprog *= 2 cleanly
	var v1_bytes: PackedByteArray = _build_synthetic_vsrs_v1(37)
	var pair_v1: Array = _new_sim(false)
	var tv1: MeshInstance3D = pair_v1[0]
	var sv1: RefCounted = pair_v1[1]
	var dec_v1: Dictionary = _Journal.decode_snapshot(sv1, v1_bytes, tv1)
	_assert_true(bool(dec_v1.get("ok", false)), "G23-VSRS v1 synthetic decode failed: %s" % str(dec_v1.get("error", "")))
	var bprog_got: int = int(sv1.units[0].get("build_progress_ticks", -1)) if not sv1.units.is_empty() else -1
	_assert_true(bprog_got == 74, "G23-VSRS v1 expected u_bprog=37*2=74, got %d" % bprog_got)
	_free_sim(tv1)

	print("PASS G23-CPU-LOCKSTEP-VSRS: 20/60/144Hz=MATCH (%d) | VSRSv2MidFlight=0bit | VSRSv1(u_bprog*2=74)=OK" % _g23_lockstep_hash)


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G23-VK-STREAMING
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_vk_phase = 0
	_vk_tick = 0
	_vk_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	var scene: PackedScene = ResourceLoader.load(RTS_SCENE_PATH) as PackedScene
	if scene == null:
		_rts_root = null
		return
	_rts_root = scene.instantiate() as Control
	_rts_root.match_factions = PackedStringArray(["vanguard", "synapse"])
	_root_node.add_child(_rts_root)
	_rts_root.set_autopilot_enabled(false)


func _dispose_rts_root_sync() -> void:
	if _rts_root == null or not is_instance_valid(_rts_root):
		_rts_root = null
		return
	var r_node: Control = _rts_root
	_rts_root = null
	var old_rig: Object = r_node.rig
	var old_env: Object = r_node.env
	var old_terr: Object = r_node.terrain
	if r_node.asset_loader != null:
		r_node.asset_loader.call("clear")
		r_node.asset_loader = null
	if r_node.sim != null:
		r_node.sim._terrain_ref = null
	r_node.rig = null
	r_node.env = null
	r_node.fow = null
	r_node.terrain = null
	if old_rig != null and is_instance_valid(old_rig):
		var dm = old_rig.get("_destructible")
		if dm != null:
			dm.call("clear")
			dm.set("_rig", null)
			dm.set("_batch", null)
			dm.set("_env_module", null)
			old_rig.set("_destructible", null)
		var baker = old_rig.get("rd_baker")
		if baker == null:
			var b = old_rig.get("batch")
			if b != null and is_instance_valid(b):
				baker = b.get("rd_baker")
		if baker != null and baker.has_method("cleanup"):
			baker.call("cleanup")
	if old_env != null and is_instance_valid(old_env) and old_env.has_method("cleanup"):
		old_env.call("cleanup")
	if old_terr != null and is_instance_valid(old_terr) and old_terr.has_method("cleanup_gpu"):
		old_terr.call("cleanup_gpu")
	if old_rig != null and is_instance_valid(old_rig) and old_rig is Node:
		var rn: Node = old_rig as Node
		if rn.get_parent() != null:
			rn.get_parent().remove_child(rn)
		old_rig.free()
	if old_terr != null and is_instance_valid(old_terr) and old_terr is Node and (old_terr as Node).get_parent() == null:
		old_terr.free()
	if r_node.get_parent() != null:
		r_node.get_parent().remove_child(r_node)
	r_node.free()
	_VsvoxLoader.clear_cache()


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	_vk_tick += 1
	if _rts_root == null:
		return true

	if _vk_phase == 0:
		if _vk_tick == 2:
			_assert_true(_rts_root.asset_loader != null, "G23-VK-STREAMING RtsMatchAssetLoader missing")
			var sy_int_aid: String = str(_rts_root.sim.faction_db.get_spec_by_id("synapse", "interceptor_gunship").get("asset_id", "sy_interceptor"))
			var sy_aeg_aid: String = str(_rts_root.sim.faction_db.get_spec_by_id("synapse", "aegis_walker").get("asset_id", "sy_aegis_walker"))
			if _rts_root.asset_loader != null:
				_assert_true(int(_rts_root.asset_loader.call("get_faction_bytes", "nomad")) == 0, "G23-VK-STREAMING nomad must load 0 B in [vanguard,synapse]")
				_assert_true(not bool(_rts_root.asset_loader.call("is_asset_registered", sy_int_aid)), "G23-VK-STREAMING Tier-2 %s must be lazy at start" % sy_int_aid)
				_assert_true(not bool(_rts_root.asset_loader.call("is_asset_registered", sy_aeg_aid)), "G23-VK-STREAMING Tier-3 %s must be lazy at start" % sy_aeg_aid)

			var hud_children_pre: int = _rts_root.hud.get_child_count()
			_rts_root.hud.set_build_mode(true)
			_rts_root.rebuild_match_rig(["vanguard", "nomad"])

			_assert_true(_rts_root.match_factions == PackedStringArray(["vanguard", "nomad"]), "G23-VK-STREAMING match_factions not updated after rebuild_match_rig")
			_assert_true(_rts_root.rig != null and _rts_root.rig.get_vfx_director() != null, "G23-VK-STREAMING get_vfx_director() null after rebuild")
			_assert_true(_rts_root.rig != null and _rts_root.rig.get_index() == 0, "G23-VK-STREAMING rig must be child index 0 after rebuild")
			_assert_true(_rts_root.hud.get_child_count() == hud_children_pre, "G23-VK-STREAMING HUD child count changed (%d -> %d)" % [hud_children_pre, _rts_root.hud.get_child_count()])
			_assert_true(_rts_root.hud._build_btn != null and not _rts_root.hud._build_btn.button_pressed, "G23-VK-STREAMING build button must reset after rebuild")
			_assert_true(_rts_root.asset_loader != null and int(_rts_root.asset_loader.call("get_faction_bytes", "synapse")) == 0, "G23-VK-STREAMING synapse must be 0 B after rebuild to [vanguard,nomad]")

			# Lazy F9 carve_history replay of unregistered Tier-3 asset (siege_mech)
			var mw_spec: Dictionary = _rts_root.sim.faction_db.get_spec_by_id("vanguard", "siege_mech")
			var mw_aid: String = str(mw_spec.get("asset_id", "vg_siege_mech"))
			var mw_uid: int = _rts_root.sim.spawn_from_spec_q10(mw_spec, 0, -180224, 98304)
			var mw_u: Dictionary = _rts_root.sim._find_unit_by_uid(mw_uid)
			_assert_true(not bool(_rts_root.asset_loader.call("is_asset_registered", mw_aid)), "G23-VK-STREAMING expected %s unregistered before F9 carve replay" % mw_aid)
			_rts_root.sim.carve_history.append({
				"entity_id": str(mw_u["id"]),
				"x_q10": int(mw_u["x_q10"]), "y_q10": int(mw_u["y_q10"]), "z_q10": int(mw_u["z_q10"]) + 8192, "r_q10": 6144,
			})
			var saved: Dictionary = _rts_root.save_snapshot_and_journal()
			_assert_true(bool(saved.get("ok", false)), "G23-VK-STREAMING save_snapshot_and_journal failed")
			var rest: Dictionary = _rts_root.restore_snapshot_bytes(_rts_root._last_snapshot_bytes)
			_assert_true(bool(rest.get("ok", false)), "G23-VK-STREAMING restore_snapshot_bytes failed")
			_assert_true(bool(_rts_root.asset_loader.call("is_asset_registered", mw_aid)), "G23-VK-STREAMING F9 carve replay did not lazily register %s" % mw_aid)

			# Lazy tank_wreck registration of unregistered Tier-3 asset (gunship_raider)
			var gr_spec: Dictionary = _rts_root.sim.faction_db.get_spec_by_id("nomad", "gunship_raider")
			var gr_aid: String = str(gr_spec.get("asset_id", "nm_raider_gunship"))
			var gr_part: String = str(_rts_root.sim.faction_db.get_part_rig(gr_aid).get("rotor_part", "rotor"))
			_assert_true(not bool(_rts_root.asset_loader.call("is_asset_registered", gr_aid)), "G23-VK-STREAMING expected %s unregistered before tank_wreck" % gr_aid)
			_rts_root.sim.pending_env_events.append({
				"kind": "tank_wreck", "id": "lazy_wreck_g23", "asset_id": gr_aid,
				"part_id": gr_part, "faction": 0, "x_q10": 0, "y_q10": 0,
			})
			_rts_root._process(0.016)
			_assert_true(bool(_rts_root.asset_loader.call("is_asset_registered", gr_aid)), "G23-VK-STREAMING lazy tank_wreck did not register %s" % gr_aid)
			_vk_phase = 1
			_vk_tick = 0
		return false

	if _vk_phase == 1:
		if _vk_tick == 4:
			var aud: Dictionary = _rts_root.rig.run_scene_audit(_rts_root._last_entities, _rts_root.lighting)
			_g23_combat_dc = int(aud.get("draw_calls_total", 999))
			_g23_imp_sb = _count_lru_sbs(_rts_root.rig.batch.impostor_lru)
			_g23_shd_sb = _count_lru_sbs(_rts_root.rig.batch.shadow_lru)
			_assert_true(bool(aud.get("ok", false)) and _g23_combat_dc <= 18, "G23-VK-STREAMING CombatDC=%d > 18 issues=%s" % [_g23_combat_dc, str(aud.get("issues", []))])
			_assert_true(_g23_imp_sb > 0 and _g23_imp_sb <= 64 and _g23_shd_sb > 0 and _g23_shd_sb <= 16, "G23-VK-STREAMING SB budget exceeded: imp=%d/64 shd=%d/16" % [_g23_imp_sb, _g23_shd_sb])
			_rts_root._cam_zoom = 0.25
			_rts_root.rig.set_camera(_rts_root._cam_center, _rts_root._cam_yaw, 0.25, 42.8)
			return false
		if _vk_tick >= 5 and _vk_tick <= 10:
			var tel9: Dictionary = _rts_root.rig.render_frame(_rts_root._last_entities, _rts_root.lighting, 0.05)
			if _vk_tick == 10:
				_g23_strat_dc = int(tel9.get("draw_calls_total", 999))
				_assert_true(_g23_strat_dc <= 4, "G23-VK-STREAMING 9/9 DC=%d > 4" % _g23_strat_dc)
				_dispose_rts_root_sync()
				var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_baseline_orphans)
				_assert_true(orphans_d == 0, "G23-VK-STREAMING orphan leak after dispose: delta=%d" % orphans_d)
				print("PASS G23-VK-STREAMING: Tier1(0B nomad) | rebuild(vanguard,nomad)+VFX+HUD_nodup | F9LazyCarve+Wreck | CombatDC=%d<=18 | 9/9=%d<=4 | SB=%d/64,%d/16 | orphans=%d" % [_g23_combat_dc, _g23_strat_dc, _g23_imp_sb, _g23_shd_sb, orphans_d])
				return true
		return false

	return true


func get_handover_metrics() -> Dictionary:
	return {
		"g23_combat_dc": _g23_combat_dc,
		"g23_strat_dc": _g23_strat_dc,
		"g23_imp_sb": _g23_imp_sb,
		"g23_shd_sb": _g23_shd_sb,
		"g23_lockstep_hash": _g23_lockstep_hash,
	}


func cleanup() -> void:
	_dispose_rts_root_sync()
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()
