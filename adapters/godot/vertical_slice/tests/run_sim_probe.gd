@tool
extends SceneTree

## VoxelStack Studio v1.5.4 — Deterministic Headless Skirmish Balance Probe (`run_sim_probe.gd`)
##
## Usage:
##   GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot \
##     --script res://vertical_slice/tests/run_sim_probe.gd -- \
##     --factions vanguard,synapse --ticks 600 \
##     --map res://rts_template/maps/skirmish_valley.vsmap.json --seed 1337
##
## Prints exactly one structured line prefixed with `SIM_PROBE_JSON:`.

const _Terrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _SkirmishAI := preload("res://rts_template/RtsSkirmishAI.gd")
const _Forensics := preload("res://vertical_slice/RtsSyncForensics.gd")

const DEFAULT_FACTIONS := "vanguard,synapse"
const DEFAULT_TICKS := 600
const DEFAULT_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const DEFAULT_SEED := 1337
const JSON_PREFIX := "SIM_PROBE_JSON:"


static func _mix_seed_u64(base_val: int, seed_val: int) -> int:
	# Pure signed-64-bit SplitMix-style deterministic mixer (zero float, zero libm).
	var x: int = base_val ^ seed_val ^ 0x243F6A88
	x = (x ^ ((x >> 30) & 0x00000003FFFFFFFF)) * 0xBF58476D
	x = (x ^ ((x >> 27) & 0x0000001FFFFFFFFF)) * 0x94D049BB
	x = x ^ ((x >> 31) & 0x00000001FFFFFFFF)
	return x if x != 0 else 0x517CC1B727220A95


static func _emit_json(payload: Dictionary) -> void:
	print(JSON_PREFIX + JSON.stringify(payload))


static func _fail(msg: String) -> Dictionary:
	return {
		"ok": false,
		"error": msg,
	}


static func _parse_user_args(raw_args: PackedStringArray) -> Dictionary:
	var opts := {
		"factions": DEFAULT_FACTIONS,
		"ticks": DEFAULT_TICKS,
		"map": DEFAULT_MAP,
		"seed": DEFAULT_SEED,
		"forensics_out": "",
		"forensics_window": 128,
		"error": "",
	}
	var i: int = 0
	while i < raw_args.size():
		var arg: String = raw_args[i]
		var key: String = arg
		var val: String = ""
		var has_eq: bool = false
		var eq_idx: int = arg.find("=")
		if eq_idx >= 0:
			key = arg.substr(0, eq_idx)
			val = arg.substr(eq_idx + 1)
			has_eq = true
		match key:
			"--factions":
				if not has_eq:
					i += 1
					if i >= raw_args.size():
						opts["error"] = "Missing value for --factions"
						return opts
					val = raw_args[i]
				opts["factions"] = val
			"--ticks":
				if not has_eq:
					i += 1
					if i >= raw_args.size():
						opts["error"] = "Missing value for --ticks"
						return opts
					val = raw_args[i]
				if not val.is_valid_int():
					opts["error"] = "Invalid integer for --ticks: %s" % val
					return opts
				var t_val: int = val.to_int()
				if t_val < 0:
					opts["error"] = "--ticks must be >= 0 (got %d)" % t_val
					return opts
				opts["ticks"] = t_val
			"--map":
				if not has_eq:
					i += 1
					if i >= raw_args.size():
						opts["error"] = "Missing value for --map"
						return opts
					val = raw_args[i]
				opts["map"] = val
			"--seed":
				if not has_eq:
					i += 1
					if i >= raw_args.size():
						opts["error"] = "Missing value for --seed"
						return opts
					val = raw_args[i]
				if not val.is_valid_int():
					opts["error"] = "Invalid integer for --seed: %s" % val
					return opts
				opts["seed"] = val.to_int()
			"--forensics-out":
				if not has_eq:
					i += 1
					if i >= raw_args.size():
						opts["error"] = "Missing value for --forensics-out"
						return opts
					val = raw_args[i]
				opts["forensics_out"] = val
			"--forensics-window":
				if not has_eq:
					i += 1
					if i >= raw_args.size():
						opts["error"] = "Missing value for --forensics-window"
						return opts
					val = raw_args[i]
				if not val.is_valid_int():
					opts["error"] = "Invalid integer for --forensics-window: %s" % val
					return opts
				var w_val: int = val.to_int()
				if w_val < 4 or w_val > 2048:
					opts["error"] = "--forensics-window must be in [4, 2048] (got %d)" % w_val
					return opts
				opts["forensics_window"] = w_val
			_:
				opts["error"] = "Unknown argument: %s" % arg
				return opts
		i += 1
	return opts


static func _parse_factions(raw_factions: String) -> Array[String]:
	var out: Array[String] = []
	for tok in raw_factions.split(",", false):
		var fid: String = tok.strip_edges()
		if not fid.is_empty():
			out.append(fid)
	return out


static func _safe_i64(sim: RefCounted, prop: String, idx: int, fallback: int) -> int:
	var arr: Variant = sim.get(prop)
	if arr is PackedInt64Array and idx >= 0 and idx < (arr as PackedInt64Array).size():
		return int((arr as PackedInt64Array)[idx])
	if arr is Array and idx >= 0 and idx < (arr as Array).size():
		return int((arr as Array)[idx])
	return fallback


static func _build_per_faction_summary(sim: RefCounted, factions: Array[String]) -> Dictionary:
	var counts_by_id: Dictionary = {}
	for fid in factions:
		counts_by_id[fid] = int(counts_by_id.get(fid, 0)) + 1

	var alive_units: Array[int] = []
	var alive_buildings: Array[int] = []
	for _f in range(sim.num_factions):
		alive_units.append(0)
		alive_buildings.append(0)

	for u in sim.units:
		if not bool(u["alive"]):
			continue
		var uf: int = int(u["faction"])
		if uf < 0 or uf >= sim.num_factions:
			continue
		if bool(u["is_static_building"]):
			alive_buildings[uf] += 1
		else:
			alive_units[uf] += 1

	var per_faction: Dictionary = {}
	for f in range(sim.num_factions):
		var fid: String = factions[f] if f < factions.size() else sim.get_faction_archetype(f)
		var key: String = fid if int(counts_by_id.get(fid, 0)) <= 1 else ("%s_%d" % [fid, f])
		var tags_arr: Array[String] = []
		if f < sim.unlocked_tags.size() and sim.unlocked_tags[f] is Dictionary:
			for tk in (sim.unlocked_tags[f] as Dictionary).keys():
				if bool((sim.unlocked_tags[f] as Dictionary)[tk]):
					tags_arr.append(str(tk))
		tags_arr.sort()
		var p_gen: int = int(sim.power_gen_i64[f])
		var p_drain: int = int(sim.power_drain_i64[f])
		var units_spawned: int = _safe_i64(sim, "units_spawned_by_faction", f, 0)
		var units_lost: int = _safe_i64(sim, "units_lost_by_faction", f, 0)
		var dmg_q10: int = _safe_i64(sim, "damage_dealt_q10_by_faction", f, 0)
		var dmg_vox: float = round(float(dmg_q10) * 10.0 / 1024.0) / 10.0
		var first_t2: int = _safe_i64(sim, "first_t2_tick", f, -1)
		var first_t3: int = _safe_i64(sim, "first_t3_tick", f, -1)
		per_faction[key] = {
			"slot": f,
			"faction": fid,
			"alive_units": alive_units[f],
			"alive_buildings": alive_buildings[f],
			"credits": int(sim.credits_i64[f]),
			"power_net": p_gen - p_drain,
			"power_gen": p_gen,
			"power_drain": p_drain,
			"low_power": int(sim.low_power_u8[f]) != 0,
			"tech_tier": int(sim.tech_tier[f]),
			"tech_tags": tags_arr,
			"units_spawned": units_spawned,
			"units_lost": units_lost,
			"damage_dealt_vox": dmg_vox,
			"first_t2_tick": first_t2,
			"first_t3_tick": first_t3,
		}
	return per_faction


func _initialize() -> void:
	var t0_ms: int = Time.get_ticks_msec()
	var opts: Dictionary = _parse_user_args(OS.get_cmdline_user_args())
	var parse_err: String = str(opts.get("error", ""))
	if not parse_err.is_empty():
		_emit_json(_fail(parse_err))
		quit(1)
		return

	var factions: Array[String] = _parse_factions(str(opts["factions"]))
	if factions.size() < 2 or factions.size() > 3:
		_emit_json(_fail("--factions must specify 2 or 3 factions (got %d)" % factions.size()))
		quit(1)
		return

	var map_path: String = str(opts["map"])
	var max_ticks: int = int(opts["ticks"])
	var seed_val: int = int(opts["seed"])
	var forensics_out: String = str(opts.get("forensics_out", "")).strip_edges()
	var forensics_window: int = int(opts.get("forensics_window", 128))

	var terr := _Terrain.new()
	var lr: Dictionary = terr.load_map(map_path)
	if not bool(lr.get("ok", false)):
		terr.cleanup_gpu()
		terr.free()
		_emit_json(_fail("Failed to load map '%s': %s" % [map_path, str(lr.get("error", "unknown error"))]))
		quit(1)
		return

	var sim := _Sim.new()
	sim.ensure_faction_db()
	for fid in factions:
		if fid != "legacy_skirmish" and not sim.faction_db.has_faction(fid):
			sim._terrain_ref = null
			sim = null
			terr.cleanup_gpu()
			terr.free()
			_emit_json(_fail("Unknown faction '%s'" % fid))
			quit(1)
			return

	var match_cfg := {
		"factions": factions,
	}
	sim.init_sim("", terr, lr.get("map", {}), match_cfg)
	sim.set_replay_mode(false)
	sim.autopilot_enabled = true

	# Deterministically seed simulation and per-faction skirmish AI RNGs.
	sim.rng_state_u64 = _mix_seed_u64(int(sim.rng_state_u64), seed_val)
	for f in range(sim.num_factions):
		var ai_state: Dictionary = sim.ai_states[f]
		var mixed_ai_rng: int = _mix_seed_u64(int(ai_state.get("ai_rng_u64", 0)), seed_val + (f + 1) * 0x9E3779B9)
		ai_state["ai_rng_u64"] = mixed_ai_rng
		sim.ai_states[f] = ai_state
		if f < sim.ai_factions.size() and sim.ai_factions[f] is _SkirmishAI:
			var ai_inst: _SkirmishAI = sim.ai_factions[f]
			ai_inst.enabled = true
			ai_inst.replay_mode = false
			ai_inst.import_state(ai_state)

	var foren_ring: RefCounted = null
	if not forensics_out.is_empty():
		foren_ring = _Forensics.SyncHistoryRing.new(forensics_window, true, forensics_window)

	var alive_per_f: Array[int] = []
	alive_per_f.resize(sim.num_factions)
	for _tick_i in range(max_ticks):
		sim.step_fixed_tick()
		if foren_ring != null:
			foren_ring.call("record_tick", sim, true)
		alive_per_f.fill(0)
		for u in sim.units:
			if bool(u["alive"]):
				var uf: int = int(u["faction"])
				if uf >= 0 and uf < sim.num_factions:
					alive_per_f[uf] += 1
		var surviving_factions: int = 0
		for f in range(sim.num_factions):
			if alive_per_f[f] > 0:
				surviving_factions += 1
		if surviving_factions <= 1:
			break

	var per_faction: Dictionary = _build_per_faction_summary(sim, factions)
	var winner: Variant = null
	var survivor_slot: int = -1
	var survivor_count: int = 0
	for k in per_faction.keys():
		var pf: Dictionary = per_faction[k]
		if int(pf["alive_units"]) + int(pf["alive_buildings"]) > 0:
			survivor_count += 1
			survivor_slot = int(pf["slot"])
	if survivor_count == 1 and survivor_slot >= 0 and survivor_slot < factions.size():
		winner = factions[survivor_slot]

	var victory_state: String = sim.get_victory_state()
	var lockstep_int: int = sim.compute_sim_lockstep_hash()
	var lockstep_hex: String = String.num_uint64(lockstep_int, 16).lpad(16, "0")
	var final_ticks: int = int(sim.sim_tick)
	var forensics_saved: bool = false
	if foren_ring != null:
		forensics_saved = bool(foren_ring.call("save_trace_json", forensics_out))
		foren_ring.call("clear")
		foren_ring = null
	var elapsed_ms: int = int(Time.get_ticks_msec() - t0_ms)

	# Release all simulation & terrain references cleanly so 0 orphan nodes remain.
	sim._terrain_ref = null
	sim.ai_factions.clear()
	sim.units.clear()
	sim.static_props.clear()
	sim.projectiles.clear()
	sim.resource_nodes.clear()
	sim.carve_history.clear()
	sim.flow = null
	sim = null
	terr.cleanup_gpu()
	terr.free()

	var payload := {
		"ok": true,
		"factions": factions,
		"ticks": final_ticks,
		"seed": seed_val,
		"map": map_path,
		"winner": winner,
		"victory_state": victory_state,
		"lockstep_hash": lockstep_hex,
		"per_faction": per_faction,
		"elapsed_ms": elapsed_ms,
	}
	if not forensics_out.is_empty():
		payload["forensics_trace_path"] = forensics_out
		payload["forensics_saved"] = forensics_saved
		if not forensics_saved:
			payload["ok"] = false
			payload["error"] = "Failed to save forensics trace to: %s" % forensics_out
	_emit_json(payload)
	quit(0 if bool(payload["ok"]) else 1)
