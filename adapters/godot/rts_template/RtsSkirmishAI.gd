@tool
class_name RtsSkirmishAI
extends RefCounted

## VoxelStack Studio v1.5.3 — Pure-int64 FOW-Isolated Skirmish AI (`RtsSkirmishAI.gd`)
##
## - Evaluates every 30 fixed ticks starting at `next_eval_tick = 30` (0 commands on ticks 1..6!).
## - Enforces strict FOW isolation (`flow.is_cell_visible_q10(faction_id, cidx)` / `explored_mask[faction_id]`).
## - Emits commands exclusively via `sim.apply_command(cmd)` and skips completely when `replay_mode == true`.

const _RtsCommandJournal := preload("RtsCommandJournal.gd")
const _RtsFlowField := preload("RtsFlowField.gd")

enum Phase {
	PHASE_ECONOMY = 0,
	PHASE_BUILD_ARMY = 1,
	PHASE_ATTACK_WAVE = 2,
	PHASE_DEFEND_BASE = 3,
}

const EVAL_INTERVAL_TICKS := 30
const Q10 := 1024

var faction_id: int = 1
var phase: int = Phase.PHASE_ECONOMY
var next_eval_tick: int = 30
var wave_count: int = 0
var ai_rng_u64: int = 0x6A09E667F3BCC908
var replay_mode: bool = false
var enabled: bool = true


func _init(p_faction_id: int = 1) -> void:
	reset(p_faction_id)


func reset(p_faction_id: int = -1) -> void:
	if p_faction_id >= 0:
		faction_id = clampi(p_faction_id, 0, 2)
	phase = Phase.PHASE_ECONOMY
	next_eval_tick = 30
	wave_count = 0
	const SEEDS := [0x6A09E667F3BCC908, 0x6A09E667F3BCC908 ^ 0x4E3779B97F4A7C15, 0x6A09E667F3BCC908 ^ 0x2F6E2B1C5A8D3E41]
	ai_rng_u64 = SEEDS[faction_id % SEEDS.size()]


func export_state() -> Dictionary:
	return {
		"phase": phase,
		"next_eval_tick": next_eval_tick,
		"wave_count": wave_count,
		"ai_rng_u64": ai_rng_u64,
	}


func import_state(st: Dictionary) -> void:
	phase = int(st.get("phase", Phase.PHASE_ECONOMY))
	next_eval_tick = int(st.get("next_eval_tick", 30))
	wave_count = int(st.get("wave_count", 0))
	ai_rng_u64 = int(st.get("ai_rng_u64", ai_rng_u64))


func _next_rng_u64() -> int:
	var x: int = ai_rng_u64
	if x == 0:
		x = 0x6A09E667F3BCC908
	x ^= (x >> 12) & 0x000FFFFFFFFFFFFF
	x ^= (x << 25)
	x ^= (x >> 27) & 0x0000001FFFFFFFFF
	ai_rng_u64 = x
	return x * 0x2545F4914F6CDD1D


func _emit(sim: RefCounted, cmd_type: int, args: PackedInt64Array) -> void:
	sim.apply_command({
		"tick": sim.sim_tick,
		"faction": faction_id,
		"cmd_type": cmd_type,
		"args": args,
	})


func _find_build_spot_q10(sim: RefCounted, anchor_u: Dictionary, half_q10: int) -> Vector2i:
	var ax: int = int(anchor_u["x_q10"])
	var ay: int = int(anchor_u["y_q10"])
	const RINGS := [
		[114688, 0], [-114688, 0], [0, 114688], [0, -114688],
		[114688, 114688], [-114688, 114688], [114688, -114688], [-114688, -114688],
		[147456, 0], [-147456, 0], [0, 147456], [0, -147456],
		[147456, 81920], [-147456, -81920], [81920, -147456], [-81920, 147456],
		[180224, 0], [-180224, 0], [0, 180224], [0, -180224],
	]
	for off in RINGS:
		var cx: int = ((ax + int(off[0])) / 16384) * 16384
		var cy: int = ((ay + int(off[1])) / 16384) * 16384
		if sim.is_build_footprint_valid_q10(cx, cy, half_q10):
			return Vector2i(cx, cy)
	return Vector2i(2147483647, 2147483647)


func _try_build_power_or_tech(sim: RefCounted, factories: Array[Dictionary], all_buildings: Array[Dictionary]) -> bool:
	if sim.is_legacy_mode or factories.is_empty() or sim.faction_db == null:
		return false
	var arch: String = sim.get_faction_archetype(faction_id)
	var b_defs: Array[Dictionary] = sim.faction_db.get_faction_buildings(arch)
	var cred: int = int(sim.credits_i64[faction_id])
	var p_margin: int = int(sim.power_gen_i64[faction_id]) - int(sim.power_drain_i64[faction_id])
	var cur_tier: int = int(sim.tech_tier[faction_id])
	var turret_cnt: int = 0
	for b in all_buildings:
		if str(b.get("role", "")) == "turret":
			turret_cnt += 1

	var want_spec: Dictionary = {}
	if sim.is_faction_low_power(faction_id) or p_margin < 25:
		for bd in b_defs:
			if str(bd["role"]) == "power":
				want_spec = bd
				break
	elif cur_tier < 2:
		for bd in b_defs:
			if str(bd["role"]) == "tech" and int(bd["tier"]) == 2 and sim.has_faction_prereqs(faction_id, bd["prereq_tags"]):
				want_spec = bd
				break
	elif turret_cnt < 1:
		for bd in b_defs:
			if str(bd["role"]) == "turret" and sim.has_faction_prereqs(faction_id, bd["prereq_tags"]):
				want_spec = bd
				break
	elif cur_tier < 3:
		for bd in b_defs:
			if str(bd["role"]) == "tech" and int(bd["tier"]) == 3 and sim.has_faction_prereqs(faction_id, bd["prereq_tags"]):
				want_spec = bd
				break

	if want_spec.is_empty() or cred < int(want_spec["cost_i64"]):
		return false
	var spot: Vector2i = _find_build_spot_q10(sim, factories[0], int(want_spec.get("footprint_half_q10", 40960)))
	if spot.x == 2147483647:
		return false
	_emit(sim, _RtsCommandJournal.CmdType.CMD_PLACE_BUILDING, PackedInt64Array([int(want_spec["code"]), spot.x, spot.y]))
	return true


func _pick_affordable_unit_code(sim: RefCounted, prefer_cheap: bool) -> int:
	if sim.faction_db == null:
		return 0
	var arch: String = sim.get_faction_archetype(faction_id)
	var u_defs: Array[Dictionary] = sim.faction_db.get_faction_units(arch)
	var cred: int = int(sim.credits_i64[faction_id])
	var unlocked: Array[Dictionary] = []
	for ud in u_defs:
		if cred >= int(ud["cost_i64"]) and sim.has_faction_prereqs(faction_id, ud["prereq_tags"]):
			unlocked.append(ud)
	if unlocked.is_empty():
		return -1
	if prefer_cheap:
		return int(unlocked[0]["code"])
	# Prefer higher-tier unlocked units with deterministic roll
	var best_t: int = 1
	for ud in unlocked:
		best_t = maxi(best_t, int(ud["tier"]))
	var top_pool: Array[Dictionary] = []
	for ud in unlocked:
		if int(ud["tier"]) == best_t:
			top_pool.append(ud)
	var r: int = int((_next_rng_u64() >> 16) & 7)
	if not top_pool.is_empty() and r < 5:
		return int(top_pool[r % top_pool.size()]["code"])
	return int(unlocked[r % unlocked.size()]["code"])


func evaluate_tick(sim: RefCounted) -> void:
	if replay_mode or not enabled or sim == null or sim.flow == null:
		return
	if sim.ai_states is Array and faction_id < sim.ai_states.size():
		import_state(sim.ai_states[faction_id])
	if sim.sim_tick < next_eval_tick:
		return
	next_eval_tick = sim.sim_tick + EVAL_INTERVAL_TICKS

	var fl: _RtsFlowField = sim.flow
	var factories: Array[Dictionary] = []
	var all_buildings: Array[Dictionary] = []
	var harvesters: Array[Dictionary] = []
	var idle_collectors: Array[Dictionary] = []
	var combat_units: Array[Dictionary] = []
	var visible_enemies: Array[Dictionary] = []

	for u in sim.units:
		if not bool(u["alive"]):
			continue
		var uf: int = int(u["faction"])
		if uf == faction_id:
			if bool(u["is_static_building"]):
				all_buildings.append(u)
				if str(u.get("role", "factory")) == "factory":
					factories.append(u)
			else:
				var ord_t: int = int(u.get("order_type", 0))
				if ord_t == 5: # ORDER_HARVEST
					harvesters.append(u)
				else:
					combat_units.append(u)
					if ord_t == 0 and int(u["domain"]) != _RtsFlowField.DOMAIN_AIR:
						idle_collectors.append(u)
		else:
			var gx: int = fl.world_to_cell_x(int(u["x_q10"]))
			var gy: int = fl.world_to_cell_y(int(u["y_q10"]))
			var cidx: int = gy * fl.cw + gx
			if fl.is_cell_visible_q10(faction_id, cidx):
				visible_enemies.append(u)

	if all_buildings.is_empty() and harvesters.is_empty() and combat_units.is_empty():
		return

	# Threat check around own buildings (strictly visible enemies only!)
	var base_threat: Dictionary = {}
	var best_threat_d2: int = 184320 * 184320 # 180 vox radius around base
	for fac in all_buildings:
		var fx: int = int(fac["x_q10"])
		var fy: int = int(fac["y_q10"])
		for eu in visible_enemies:
			var dx: int = int(eu["x_q10"]) - fx
			var dy: int = int(eu["y_q10"]) - fy
			var d2: int = dx * dx + dy * dy
			if d2 < best_threat_d2:
				best_threat_d2 = d2
				base_threat = eu

	if not base_threat.is_empty():
		phase = Phase.PHASE_DEFEND_BASE
		_try_use_ability_fow(sim, combat_units, visible_enemies, true)
		var def_args := PackedInt64Array([int(base_threat["x_q10"]), int(base_threat["y_q10"])])
		for cu in combat_units:
			if int(cu.get("order_type", 0)) != 2: # ORDER_ATTACK_MOVE
				def_args.append(int(cu["uid"]))
		if def_args.size() > 2:
			_emit(sim, _RtsCommandJournal.CmdType.CMD_ATTACK_MOVE, def_args)
		if sim.ai_states is Array and faction_id < sim.ai_states.size():
			sim.ai_states[faction_id] = export_state()
		return

	if phase == Phase.PHASE_DEFEND_BASE:
		phase = Phase.PHASE_BUILD_ARMY

	# Economy phase: assign 1 harvester, climb power/tech, & keep light factory production running
	if phase == Phase.PHASE_ECONOMY:
		if harvesters.is_empty() and not idle_collectors.is_empty() and not sim.resource_nodes.is_empty():
			var ref_x: int = int(factories[0]["x_q10"]) if not factories.is_empty() else int(idle_collectors[0]["x_q10"])
			var ref_y: int = int(factories[0]["y_q10"]) if not factories.is_empty() else int(idle_collectors[0]["y_q10"])
			var best_nid: int = -1
			var best_nd2: int = 9223372036854775807
			for rn in sim.resource_nodes:
				if int(rn.get("remaining_i64", 0)) <= 0:
					continue
				var dx: int = int(rn["x_q10"]) - ref_x
				var dy: int = int(rn["y_q10"]) - ref_y
				var d2: int = dx * dx + dy * dy
				if d2 < best_nd2:
					best_nd2 = d2
					best_nid = int(rn["id"])
			if best_nid >= 0:
				var best_node_x: int = 0
				var best_node_y: int = 0
				for rn2 in sim.resource_nodes:
					if int(rn2["id"]) == best_nid:
						best_node_x = int(rn2["x_q10"])
						best_node_y = int(rn2["y_q10"])
						break
				var worker: Dictionary = idle_collectors[0]
				var best_wd2: int = 9223372036854775807
				for ic in idle_collectors:
					var wdx: int = int(ic["x_q10"]) - best_node_x
					var wdy: int = int(ic["y_q10"]) - best_node_y
					var wd2: int = wdx * wdx + wdy * wdy
					if wd2 < best_wd2:
						best_wd2 = wd2
						worker = ic
				_emit(sim, _RtsCommandJournal.CmdType.CMD_HARVEST, PackedInt64Array([best_nid, int(worker["uid"])]))
				combat_units.erase(worker)

		_try_build_power_or_tech(sim, factories, all_buildings)

		if not factories.is_empty():
			var fac: Dictionary = factories[0]
			var bq: Array = fac.get("build_queue", [])
			if bq.size() < 2:
				if sim.is_legacy_mode:
					if int(sim.credits_i64[faction_id]) >= 100:
						var pick_code: int = 3 if (int(sim.credits_i64[faction_id]) >= 200 and (_next_rng_u64() & 1) == 1) else 0
						_emit(sim, _RtsCommandJournal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([int(fac["uid"]), pick_code]))
				else:
					var pcode: int = _pick_affordable_unit_code(sim, true)
					if pcode >= 0:
						_emit(sim, _RtsCommandJournal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([int(fac["uid"]), pcode]))
		phase = Phase.PHASE_BUILD_ARMY

	elif phase == Phase.PHASE_BUILD_ARMY:
		_try_build_power_or_tech(sim, factories, all_buildings)
		var rally_x: int = -98304 if faction_id == 0 else 98304
		var rally_y: int = 28672 if (wave_count & 1) == 0 else -28672
		if faction_id == 2:
			if not factories.is_empty():
				rally_x = int(factories[0]["x_q10"]) + (-16384 if (wave_count & 1) == 0 else 16384)
				rally_y = int(factories[0]["y_q10"]) + 73728
			else:
				rally_x = -294912
				rally_y = -221184
			rally_x = clampi(rally_x, -fl.half_w_q10 + 16384, fl.half_w_q10 - 16384)
			rally_y = clampi(rally_y, -fl.half_d_q10 + 16384, fl.half_d_q10 - 16384)
		for fac in factories:
			if int(fac.get("rally_x_q10", 0)) != rally_x or int(fac.get("rally_y_q10", 0)) != rally_y:
				_emit(sim, _RtsCommandJournal.CmdType.CMD_SET_RALLY, PackedInt64Array([int(fac["uid"]), rally_x, rally_y]))
			var bq: Array = fac.get("build_queue", [])
			if bq.size() < 3:
				if sim.is_legacy_mode:
					var cred: int = int(sim.credits_i64[faction_id])
					var roll: int = int((_next_rng_u64() >> 16) & 7)
					var ucode: int = 0
					var ucost: int = 100
					if cred >= 400 and roll == 0:
						ucode = 2; ucost = 400 # mech_walker
					elif cred >= 350 and roll == 1:
						ucode = 4; ucost = 350 # gunship
					elif cred >= 300 and roll <= 4:
						ucode = 1; ucost = 300 # grizzly
					elif cred >= 200 and roll <= 6:
						ucode = 3; ucost = 200 # hover_skiff
					if cred >= ucost:
						_emit(sim, _RtsCommandJournal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([int(fac["uid"]), ucode]))
				else:
					var ucode_d: int = _pick_affordable_unit_code(sim, false)
					if ucode_d >= 0:
						_emit(sim, _RtsCommandJournal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([int(fac["uid"]), ucode_d]))

		var ready_cnt: int = 0
		for cu in combat_units:
			var ord_t: int = int(cu.get("order_type", 0))
			if ord_t == 0 or int(cu.get("settle_ticks", 0)) >= 2:
				ready_cnt += 1
		if ready_cnt >= 3 or (sim.sim_tick >= 120 and combat_units.size() >= 2):
			phase = Phase.PHASE_ATTACK_WAVE
		elif harvesters.is_empty() and not sim.resource_nodes.is_empty():
			phase = Phase.PHASE_ECONOMY

	elif phase == Phase.PHASE_ATTACK_WAVE:
		wave_count += 1
		var tx_q10: int = 245760 if faction_id == 0 else (-204800 if faction_id == 1 else (204800 if (wave_count & 1) == 0 else -204800))
		var ty_q10: int = -49152 if faction_id == 0 else (49152 if faction_id == 1 else 0)
		if (wave_count & 1) == 1 and faction_id < 2:
			ty_q10 = 28672 if faction_id == 0 else -28672
		if not visible_enemies.is_empty():
			var ref_cx: int = int(factories[0]["x_q10"]) if not factories.is_empty() else 0
			var ref_cy: int = int(factories[0]["y_q10"]) if not factories.is_empty() else 0
			var best_ed2: int = 9223372036854775807
			for eu in visible_enemies:
				var dx: int = int(eu["x_q10"]) - ref_cx
				var dy: int = int(eu["y_q10"]) - ref_cy
				var d2: int = dx * dx + dy * dy
				if d2 < best_ed2:
					best_ed2 = d2
					tx_q10 = int(eu["x_q10"])
					ty_q10 = int(eu["y_q10"])

		var atk_args := PackedInt64Array([tx_q10, ty_q10])
		for cu in combat_units:
			atk_args.append(int(cu["uid"]))
		if atk_args.size() > 2:
			_emit(sim, _RtsCommandJournal.CmdType.CMD_ATTACK_MOVE, atk_args)
		_try_use_ability_fow(sim, combat_units, visible_enemies, false)
		phase = Phase.PHASE_ECONOMY

	if sim.ai_states is Array and faction_id < sim.ai_states.size():
		sim.ai_states[faction_id] = export_state()


func _try_use_ability_fow(sim: RefCounted, combat_units: Array[Dictionary], visible_enemies: Array[Dictionary], defending: bool) -> void:
	if sim.is_legacy_mode or sim.faction_db == null:
		return
	for cu in combat_units:
		var ab_id: String = str(cu.get("ability_id", ""))
		if ab_id.is_empty() or int(cu.get("ability_cd_ticks", 0)) > 0 or int(cu.get("emp_stun_ticks", 0)) > 0:
			continue
		var ab_spec: Dictionary = sim.faction_db.get_ability_spec(ab_id)
		if ab_spec.is_empty():
			continue
		var cx: int = int(cu["x_q10"]); var cy: int = int(cu["y_q10"])
		var ab_r: int = int(ab_spec.get("range_q10", 0))
		if ab_id == "emp_pulse" and not visible_enemies.is_empty():
			var ab_r2: int = ab_r * ab_r
			for eu in visible_enemies:
				var dx: int = int(eu["x_q10"]) - cx; var dy: int = int(eu["y_q10"]) - cy
				if dx * dx + dy * dy <= ab_r2:
					_emit(sim, _RtsCommandJournal.CmdType.CMD_USE_ABILITY, PackedInt64Array([int(cu["uid"]), int(eu["x_q10"]), int(eu["y_q10"])]))
					return
		elif ab_id == "smoke_screen" and (defending or int(cu["hp_q10"]) * 4 < int(cu["max_hp_q10"]) * 3):
			_emit(sim, _RtsCommandJournal.CmdType.CMD_USE_ABILITY, PackedInt64Array([int(cu["uid"]), cx, cy]))
			return
		elif ab_id == "overcharge" and not visible_enemies.is_empty():
			for eu in visible_enemies:
				var dx2: int = int(eu["x_q10"]) - cx; var dy2: int = int(eu["y_q10"]) - cy
				if dx2 * dx2 + dy2 * dy2 <= 163840 * 163840:
					_emit(sim, _RtsCommandJournal.CmdType.CMD_USE_ABILITY, PackedInt64Array([int(cu["uid"]), cx, cy]))
					return
		elif ab_id == "repair_pulse" and int(cu["hp_q10"]) * 5 < int(cu["max_hp_q10"]) * 4:
			_emit(sim, _RtsCommandJournal.CmdType.CMD_USE_ABILITY, PackedInt64Array([int(cu["uid"]), cx, cy]))
			return
