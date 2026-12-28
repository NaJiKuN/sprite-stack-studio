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
		faction_id = clampi(p_faction_id, 0, 1)
	phase = Phase.PHASE_ECONOMY
	next_eval_tick = 30
	wave_count = 0
	ai_rng_u64 = 0x6A09E667F3BCC908 if faction_id == 0 else (0x6A09E667F3BCC908 ^ 0x4E3779B97F4A7C15)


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

	# Threat check around own factories (strictly visible enemies only!)
	var base_threat: Dictionary = {}
	var best_threat_d2: int = 184320 * 184320 # 180 vox radius around base
	for fac in factories:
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

	# Economy phase: assign 1 harvester & keep light factory production running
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

		if not factories.is_empty():
			var fac: Dictionary = factories[0]
			var bq: Array = fac.get("build_queue", [])
			if bq.size() < 2 and int(sim.credits_i64[faction_id]) >= 100:
				var pick_code: int = 3 if (int(sim.credits_i64[faction_id]) >= 200 and (_next_rng_u64() & 1) == 1) else 0
				_emit(sim, _RtsCommandJournal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([int(fac["uid"]), pick_code]))
		phase = Phase.PHASE_BUILD_ARMY

	elif phase == Phase.PHASE_BUILD_ARMY:
		var rally_x: int = -98304 if faction_id == 0 else 98304
		var rally_y: int = 28672 if (wave_count & 1) == 0 else -28672
		for fac in factories:
			if int(fac.get("rally_x_q10", 0)) != rally_x or int(fac.get("rally_y_q10", 0)) != rally_y:
				_emit(sim, _RtsCommandJournal.CmdType.CMD_SET_RALLY, PackedInt64Array([int(fac["uid"]), rally_x, rally_y]))
			var bq: Array = fac.get("build_queue", [])
			if bq.size() < 3:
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
		var tx_q10: int = 245760 if faction_id == 0 else -204800
		var ty_q10: int = -49152 if faction_id == 0 else 49152
		if (wave_count & 1) == 1:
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
		phase = Phase.PHASE_ECONOMY

	if sim.ai_states is Array and faction_id < sim.ai_states.size():
		sim.ai_states[faction_id] = export_state()
