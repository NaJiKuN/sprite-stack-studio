@tool
extends RefCounted

## VoxelStack Studio v1.5.2 — Pure-int64 Lockstep RTS Simulation (`RtsUnitSim.gd`)
##
## Strictly zero `float` simulation state, zero `libm`, zero `ChassisSpringODE` residue!
## - Single authoritative timebase: `step_fixed_units(dt_units)` / `step_fixed_tick()` (`LCM = 7200`, `FIXED_TICK_UNITS = 120`).
## - Drives `RtsFlowField` (`SP-RFF + Q10-FIM + Dual-Slab 3D Shadowcasting + K<=12 DDA + Q10-CBO + Fused Q10-VSC`).
## - Runs `Q10-VFC` (O(U) Intrusive Spatial Hash + Predictive TTC + Live `span_dir` Bridge Zipper-Merge) & `Q10-ACL`.
## - Enforces combined `(slope + spring_tilt) <= +-7.8 deg` OPRT-8 clamp (100% IMPOSTOR), per-clip `shadow_frame_idx`,
##   and full frozen fire snapshots (`part_poses`, `recoil=0`) strictly one-way to render `_process()`.

const _RtsFlowField := preload("RtsFlowField.gd")
const _RtsCommandJournal := preload("RtsCommandJournal.gd")
const _RtsSkirmishAI := preload("RtsSkirmishAI.gd")
const _RtsFactionDB := preload("RtsFactionDB.gd")

const Q10 := 1024
const BAM_MOD := 4096
const LCM_UNITS_PER_SEC := 7200
const FIXED_TICK_UNITS := 120 # 60 Hz authoritative fixed tick
const MAX_TILT_BAM := 88 # 88 / 4096 * 360 = 7.734 deg <= 7.8 deg < 8.0 deg OPRT-8!
const MAX_TILT_BAM_SQ := MAX_TILT_BAM * MAX_TILT_BAM
const MAX_TGT_TILT_BAM := 82
const MAX_TGT_TILT_BAM_SQ := MAX_TGT_TILT_BAM * MAX_TGT_TILT_BAM
const TTC_LOOK_Q10 := 410 # ~0.40 s predictive avoidance lookahead
const MAX_UNITS := 512
const MAX_PROJECTILES := 256
const MAX_BUILD_QUEUE := 5
const MAX_CARGO_I64 := 100

const ORDER_NONE := 0
const ORDER_MOVE := 1
const ORDER_ATTACK_MOVE := 2
const ORDER_PATROL := 3
const ORDER_STOP := 4
const ORDER_HARVEST := 5

var faction_db: _RtsFactionDB = null
var num_factions: int = 2
var faction_archetypes: Array[String] = ["legacy_skirmish", "legacy_skirmish"]
var is_legacy_mode: bool = true

var flow: _RtsFlowField = null
var _terrain_ref: Node = null
var units: Array[Dictionary] = []
var static_props: Array[Dictionary] = [] # bridge_arch visuals & pine_tree IHES props
var projectiles: Array[Dictionary] = [] # Reserved in F1 for unified VSRS v2; populated in F2
var _next_uid: int = 1
var _next_proj_id: int = 1
var sim_tick: int = 0
var _accum_units: int = 0
var _in_fixed_tick: bool = false

var rng_state_u64: int = 0x517CC1B727220A95
var initial_rng_seed_u64: int = 0x517CC1B727220A95
var active_spawn_indices: Array[int] = []
var last_match_cfg: Dictionary = {}
var credits_i64: PackedInt64Array = PackedInt64Array([1000, 1000])
var harvest_income_total_i64: PackedInt64Array = PackedInt64Array([0, 0])
var power_gen_i64: PackedInt64Array = PackedInt64Array([0, 0])
var power_drain_i64: PackedInt64Array = PackedInt64Array([0, 0])
var low_power_u8: PackedByteArray = PackedByteArray([0, 0])
var tech_tier: PackedInt32Array = PackedInt32Array([1, 1])
# Pure-integer battle telemetry (NOT folded into compute_sim_lockstep_hash()!)
# Note: units_spawned_by_faction counts ALL non-building unit spawns (starting + produced).
var units_spawned_by_faction: PackedInt64Array = PackedInt64Array()
var units_lost_by_faction: PackedInt64Array = PackedInt64Array()
var damage_dealt_q10_by_faction: PackedInt64Array = PackedInt64Array()
var first_t2_tick: PackedInt64Array = PackedInt64Array()
var first_t3_tick: PackedInt64Array = PackedInt64Array()
var unlocked_tags: Array[Dictionary] = [{}, {}]
var resource_nodes: Array[Dictionary] = []
var carve_history: Array[Dictionary] = []
var ai_states: Array[Dictionary] = []
var ai_factions: Array = []
var autopilot_enabled: bool = false
var replay_mode: bool = false
var journal: RefCounted = null

var move_marker_x_q10: int = 0
var move_marker_y_q10: int = 0
var move_marker_ticks: int = 0

# Q10-VFC Intrusive 128x128 Spatial Hash (33 KB, 0 dynamic alloc, ascending unit_id order!)
var _cell_head_i16: PackedInt32Array = PackedInt32Array()
var _unit_next_i16: PackedInt32Array = PackedInt32Array()
var _hash_touched: PackedInt32Array = PackedInt32Array()
var _span_dir: PackedInt32Array = PackedInt32Array()
var _span_unit_count: PackedInt32Array = PackedInt32Array()
var _span_units: Array = [] # Array[PackedInt32Array] of unit indices per bridge span (O(1) Zipper-Merge!)
var _vis_dedup: Dictionary = {}

# One-way Sim -> Render event queues (drained strictly inside `_process()`)
var pending_vfx_events: Array[Dictionary] = []
var pending_carve_events: Array[Dictionary] = []
var pending_env_events: Array[Dictionary] = []
var pending_audio_events: Array[Dictionary] = []


func ensure_faction_db(match_cfg: Dictionary = {}) -> void:
	if match_cfg.has("faction_db") and match_cfg["faction_db"] is _RtsFactionDB:
		faction_db = match_cfg["faction_db"]
		return
	if faction_db == null:
		faction_db = _RtsFactionDB.new()
		var custom_path: String = str(match_cfg.get("factions_path", ""))
		if not custom_path.is_empty():
			faction_db.load_from_file(custom_path)
		else:
			faction_db.load_default()
	elif match_cfg.has("factions_path") and not str(match_cfg["factions_path"]).is_empty():
		faction_db.load_from_file(str(match_cfg["factions_path"]))


func get_faction_archetype(slot: int) -> String:
	var s: int = clampi(slot, 0, maxi(0, faction_archetypes.size() - 1))
	return faction_archetypes[s] if s < faction_archetypes.size() else _RtsFactionDB.LEGACY_FACTION_ID


func recompute_faction_power_and_tech_q10(f: int) -> void:
	if f < 0 or f >= num_factions:
		return
	ensure_faction_db()
	var arch: String = get_faction_archetype(f)
	var gen: int = 0
	var drain: int = 0
	var max_t: int = 1
	var tags: Dictionary = {}
	for u in units:
		if not bool(u["alive"]) or not bool(u["is_static_building"]) or int(u["faction"]) != f:
			continue
		gen += int(u.get("power_output_i64", 0))
		drain += int(u.get("power_drain_i64", 0))
		max_t = maxi(max_t, int(u.get("tier", 1)))
		var spec_d: Dictionary = faction_db.get_spec_by_id(arch, str(u.get("spec_id", u["asset_id"])))
		var utags = spec_d.get("unlocks_tags", [])
		if utags is Array:
			for tg in (utags as Array):
				tags[str(tg)] = true
	power_gen_i64[f] = gen
	power_drain_i64[f] = drain
	low_power_u8[f] = 1 if drain > gen else 0
	tech_tier[f] = max_t
	unlocked_tags[f] = tags
	if f < first_t2_tick.size() and max_t >= 2 and int(first_t2_tick[f]) < 0:
		first_t2_tick[f] = sim_tick
	if f < first_t3_tick.size() and max_t >= 3 and int(first_t3_tick[f]) < 0:
		first_t3_tick[f] = sim_tick


func recompute_all_factions_power_and_tech() -> void:
	for f in range(num_factions):
		recompute_faction_power_and_tech_q10(f)


func has_faction_prereqs(f: int, prereq_tags: Array) -> bool:
	if f < 0 or f >= num_factions:
		return false
	if prereq_tags.is_empty():
		return true
	var tags: Dictionary = unlocked_tags[f]
	for req in prereq_tags:
		if not tags.has(str(req)):
			return false
	return true


func is_faction_low_power(f: int) -> bool:
	if f < 0 or f >= num_factions:
		return false
	return int(low_power_u8[f]) != 0


func faction_has_radar(f: int) -> bool:
	if is_legacy_mode:
		return true
	if f < 0 or f >= num_factions:
		return false
	return int(low_power_u8[f]) == 0 and (unlocked_tags[f] as Dictionary).has("radar")


func _ensure_vfc_buffers() -> void:
	if _cell_head_i16.size() != _RtsFlowField.GRID_CELLS:
		_cell_head_i16.resize(_RtsFlowField.GRID_CELLS)
		_cell_head_i16.fill(-1)
	if _unit_next_i16.size() != MAX_UNITS:
		_unit_next_i16.resize(MAX_UNITS)
		_unit_next_i16.fill(-1)


func init_empty_sim(terrain: Node, map_data: Dictionary = {}, match_cfg: Dictionary = {}) -> void:
	ensure_faction_db(match_cfg)
	_ensure_vfc_buffers()
	_terrain_ref = terrain

	var raw_factions = match_cfg.get("factions", [])
	faction_archetypes.clear()
	if raw_factions is Array and not (raw_factions as Array).is_empty():
		var cnt: int = clampi((raw_factions as Array).size(), 2, 3)
		num_factions = cnt
		for i in range(cnt):
			var fid: String = str((raw_factions as Array)[i])
			faction_archetypes.append(fid if faction_db.has_faction(fid) else _RtsFactionDB.LEGACY_FACTION_ID)
		is_legacy_mode = (num_factions == 2 and faction_archetypes[0] == _RtsFactionDB.LEGACY_FACTION_ID and faction_archetypes[1] == _RtsFactionDB.LEGACY_FACTION_ID)
	else:
		num_factions = 2
		faction_archetypes = [_RtsFactionDB.LEGACY_FACTION_ID, _RtsFactionDB.LEGACY_FACTION_ID]
		is_legacy_mode = true

	flow = _RtsFlowField.new()
	flow.init_from_terrain(terrain, map_data, num_factions)
	units.clear()
	static_props.clear()
	projectiles.clear()
	pending_vfx_events.clear()
	pending_carve_events.clear()
	pending_env_events.clear()
	pending_audio_events.clear()
	_next_uid = 1
	_next_proj_id = 1
	sim_tick = 0
	_accum_units = 0
	_in_fixed_tick = false
	move_marker_ticks = 0
	rng_state_u64 = int(match_cfg["rng_seed_u64"]) if match_cfg.has("rng_seed_u64") else 0x517CC1B727220A95
	initial_rng_seed_u64 = rng_state_u64
	active_spawn_indices.clear()
	last_match_cfg = {}
	for mk in match_cfg.keys():
		var mv = match_cfg[mk]
		if mv is Object:
			continue
		last_match_cfg[mk] = mv.duplicate(true) if (mv is Dictionary or mv is Array) else mv

	credits_i64.resize(num_factions)
	harvest_income_total_i64.resize(num_factions); harvest_income_total_i64.fill(0)
	power_gen_i64.resize(num_factions); power_gen_i64.fill(0)
	power_drain_i64.resize(num_factions); power_drain_i64.fill(0)
	low_power_u8.resize(num_factions); low_power_u8.fill(0)
	tech_tier.resize(num_factions); tech_tier.fill(1)
	units_spawned_by_faction.resize(num_factions); units_spawned_by_faction.fill(0)
	units_lost_by_faction.resize(num_factions); units_lost_by_faction.fill(0)
	damage_dealt_q10_by_faction.resize(num_factions); damage_dealt_q10_by_faction.fill(0)
	first_t2_tick.resize(num_factions); first_t2_tick.fill(-1)
	first_t3_tick.resize(num_factions); first_t3_tick.fill(-1)
	unlocked_tags.clear()
	ai_states.clear()
	ai_factions.clear()
	const AI_SEEDS := [0x6A09E667F3BCC908, 0x6A09E667F3BCC908 ^ 0x4E3779B97F4A7C15, 0x6A09E667F3BCC908 ^ 0x2F6E2B1C5A8D3E41]
	var cred_override: int = int(match_cfg.get("starting_credits", -1))
	for f in range(num_factions):
		var fdef: Dictionary = faction_db.get_faction(faction_archetypes[f])
		credits_i64[f] = cred_override if cred_override >= 0 else int(fdef.get("starting_credits", 1000))
		unlocked_tags.append({})
		var seed_f: int = AI_SEEDS[f % AI_SEEDS.size()]
		ai_states.append({"phase": 0, "next_eval_tick": 30, "wave_count": 0, "ai_rng_u64": seed_f})
		var ai_inst := _RtsSkirmishAI.new(f)
		ai_inst.import_state(ai_states[f])
		ai_factions.append(ai_inst)

	resource_nodes.clear()
	carve_history.clear()
	set_replay_mode(false)
	if journal == null:
		journal = _RtsCommandJournal.new()
	journal.clear()

	var n_spans: int = maxi(1, flow.platforms_q10.size())
	_span_dir.resize(n_spans); _span_dir.fill(0)
	_span_unit_count.resize(n_spans); _span_unit_count.fill(0)
	_span_units.clear()
	for _si in range(n_spans):
		_span_units.append(PackedInt32Array())

	# Register static bridge visuals & IHES pine props from map metadata
	var inv_q10: float = 1.0 / float(Q10)
	for sp in flow.platforms_q10:
		static_props.append({
			"id": str(sp["id"]),
			"asset_id": "bridge_arch",
			"pos_vs": Vector3(float(int(sp["pos_x_q10"])) * inv_q10, float(int(sp["pos_y_q10"])) * inv_q10, float(int(sp["pos_z_q10"])) * inv_q10),
			"quat_vs": Quaternion(Vector3(0.0, 0.0, 1.0), 0.0 if int(sp["axis"]) == 0 else PI * 0.5),
			"scale": float(int(sp["scale_q10"])) * inv_q10,
			"is_static_building": true,
			"is_overhang": true,
			"caster_layer": 0,
		})
	var meta: Dictionary = map_data
	if meta.is_empty() and terrain != null and terrain.get("map_metadata") is Dictionary:
		meta = terrain.get("map_metadata")
	var raw_props = meta.get("props", [])
	if raw_props is Array:
		for pr in raw_props:
			if pr is Dictionary:
				var pd: Dictionary = pr
				var px_q10: int = int(pd.get("x_q10", 0))
				var py_q10: int = int(pd.get("y_q10", 0))
				var pz_q10: int = flow.sample_terrain_z_q10(px_q10, py_q10)
				static_props.append({
					"id": str(pd.get("id", "prop")),
					"asset_id": str(pd.get("asset_id", "pine_tree")),
					"pos_vs": Vector3(float(px_q10) * inv_q10, float(py_q10) * inv_q10, float(pz_q10) * inv_q10),
					"quat_vs": Quaternion(Vector3(0.0, 0.0, 1.0), float(int(pd.get("yaw_bam", 0))) * (TAU / 4096.0)),
					"is_elastic_prop": bool(pd.get("is_elastic_prop", true)),
					"elastic_flex": 5 if bool(pd.get("is_elastic_prop", true)) else 0,
					"is_static_building": false,
					"caster_layer": 0,
				})


func _is_dry_buildable_q10(x_q10: int, y_q10: int) -> bool:
	return flow.sample_terrain_z_q10(x_q10, y_q10) > flow.water_level_q10 and is_build_cell_valid_q10(x_q10, y_q10)


func _find_dry_valid_cell_q10(pref_x_q10: int, pref_y_q10: int, margin_q10: int = 24576, min_node_sep_q10: int = 0, existing_nodes: Array = []) -> Vector2i:
	var min_x: int = -flow.half_w_q10 + margin_q10
	var max_x: int = flow.half_w_q10 - margin_q10
	var min_y: int = -flow.half_d_q10 + margin_q10
	var max_y: int = flow.half_d_q10 - margin_q10
	var bx: int = clampi(pref_x_q10, min_x, max_x)
	var by: int = clampi(pref_y_q10, min_y, max_y)
	var sep2: int = min_node_sep_q10 * min_node_sep_q10
	if _is_dry_buildable_q10(bx, by) and _far_enough_from_nodes_q10(bx, by, sep2, existing_nodes):
		return Vector2i(bx, by)
	var step: int = 8192
	for r in range(1, 25):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if absi(dx) != r and absi(dy) != r:
					continue
				var cx: int = clampi(bx + dx * step, min_x, max_x)
				var cy: int = clampi(by + dy * step, min_y, max_y)
				if _is_dry_buildable_q10(cx, cy) and _far_enough_from_nodes_q10(cx, cy, sep2, existing_nodes):
					return Vector2i(cx, cy)
	return Vector2i(bx, by)


func _find_dry_valid_footprint_q10(pref_x_q10: int, pref_y_q10: int, fp_half_q10: int, margin_q10: int = 49152) -> Vector2i:
	var min_x: int = -flow.half_w_q10 + margin_q10
	var max_x: int = flow.half_w_q10 - margin_q10
	var min_y: int = -flow.half_d_q10 + margin_q10
	var max_y: int = flow.half_d_q10 - margin_q10
	var bx: int = clampi(pref_x_q10, min_x, max_x)
	var by: int = clampi(pref_y_q10, min_y, max_y)
	if flow.sample_terrain_z_q10(bx, by) > flow.water_level_q10 and is_build_footprint_valid_q10(bx, by, fp_half_q10):
		return Vector2i(bx, by)
	var step: int = 8192
	for r in range(1, 25):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if absi(dx) != r and absi(dy) != r:
					continue
				var cx: int = clampi(bx + dx * step, min_x, max_x)
				var cy: int = clampi(by + dy * step, min_y, max_y)
				if flow.sample_terrain_z_q10(cx, cy) > flow.water_level_q10 and is_build_footprint_valid_q10(cx, cy, fp_half_q10):
					return Vector2i(cx, cy)
	return _find_dry_valid_cell_q10(bx, by, margin_q10)


func _far_enough_from_nodes_q10(cx: int, cy: int, min_sep2: int, existing_nodes: Array) -> bool:
	if min_sep2 <= 0 or existing_nodes.is_empty():
		return true
	for rn in existing_nodes:
		var dx: int = cx - int(rn["x_q10"])
		var dy: int = cy - int(rn["y_q10"])
		if dx * dx + dy * dy < min_sep2:
			return false
	return true


static func _sat_add_i64(a: int, b: int) -> int:
	const I64_MAX := 9223372036854775807
	const I64_MIN := -9223372036854775807 - 1
	if b > 0 and a > I64_MAX - b:
		return I64_MAX
	if b < 0 and a < I64_MIN - b:
		return I64_MIN
	return a + b


func _record_damage_dealt_q10(attacker_f: int, prev_hp_q10: int, new_hp_q10: int) -> void:
	var dealt: int = maxi(0, prev_hp_q10 - new_hp_q10)
	if dealt > 0 and attacker_f >= 0 and attacker_f < damage_dealt_q10_by_faction.size():
		damage_dealt_q10_by_faction[attacker_f] = _sat_add_i64(int(damage_dealt_q10_by_faction[attacker_f]), dealt)


func init_sim(_sdk_dir: String, terrain: Node, map_data: Dictionary = {}, match_cfg: Dictionary = {}) -> void:
	init_empty_sim(terrain, map_data, match_cfg)
	var eff_map: Dictionary = map_data
	if eff_map.is_empty() and terrain != null and terrain.get("map_metadata") is Dictionary:
		eff_map = terrain.get("map_metadata")
	var raw_spawns = eff_map.get("spawns", [])
	var custom_sp = match_cfg.get("spawn_points", [])
	var has_custom_sp: bool = (custom_sp is Array and not (custom_sp as Array).is_empty())
	var is_custom_map: bool = (not is_legacy_mode) and (str(eff_map.get("name", "")) != "skirmish_valley")
	var use_map_spawns: bool = is_custom_map and (not has_custom_sp) and (raw_spawns is Array) and ((raw_spawns as Array).size() >= num_factions)

	if not use_map_spawns:
		resource_nodes = [
			{"id": 0, "x_q10": -262144, "y_q10": 147456, "remaining_i64": 5000, "max_i64": 5000, "rate_i64": 5},
			{"id": 1, "x_q10": -229376, "y_q10": -147456, "remaining_i64": 5000, "max_i64": 5000, "rate_i64": 5},
			{"id": 2, "x_q10": 262144, "y_q10": -147456, "remaining_i64": 5000, "max_i64": 5000, "rate_i64": 5},
			{"id": 3, "x_q10": 229376, "y_q10": 147456, "remaining_i64": 5000, "max_i64": 5000, "rate_i64": 5},
		]

	if not is_legacy_mode:
		var default_anchors := [
			{"x_q10": -204800, "y_q10": 65536, "yaw_bam": 0},
			{"x_q10": 229376, "y_q10": -65536, "yaw_bam": 2048},
			{"x_q10": -294912, "y_q10": -294912, "yaw_bam": 512},
		]
		var selected_anchors: Array[Dictionary] = []
		if use_map_spawns:
			var sp_arr: Array = raw_spawns as Array
			var req_idx = match_cfg.get("spawn_indices", [])
			if req_idx is Array and (req_idx as Array).size() >= num_factions:
				var valid_req: bool = true
				var parsed_idx: Array[int] = []
				for ri in range(num_factions):
					var idx_v: int = int((req_idx as Array)[ri])
					if idx_v < 0 or idx_v >= sp_arr.size():
						valid_req = false
						break
					parsed_idx.append(idx_v)
				if valid_req:
					active_spawn_indices = parsed_idx
			if active_spawn_indices.is_empty():
				if num_factions == 2 and sp_arr.size() >= 4:
					active_spawn_indices = [0, 2]
				else:
					for fi in range(num_factions):
						active_spawn_indices.append(fi)
			for fi in range(num_factions):
				var entry_d: Dictionary = sp_arr[active_spawn_indices[fi]]
				selected_anchors.append({
					"x_q10": int(entry_d.get("x_q10", 0)),
					"y_q10": int(entry_d.get("y_q10", 0)),
					"yaw_bam": int(entry_d.get("facing_bam", entry_d.get("yaw_bam", 0))) & 4095,
				})
		else:
			for fi in range(num_factions):
				var anc_d: Dictionary = default_anchors[fi % default_anchors.size()]
				if has_custom_sp and fi < (custom_sp as Array).size() and (custom_sp as Array)[fi] is Dictionary:
					anc_d = (custom_sp as Array)[fi]
				selected_anchors.append(anc_d)

		for f in range(num_factions):
			var anc: Dictionary = selected_anchors[f]
			var bx: int = int(anc.get("x_q10", 0))
			var by: int = int(anc.get("y_q10", 0))
			var byaw: int = int(anc.get("yaw_bam", 0)) & 4095
			var fdef: Dictionary = faction_db.get_faction(faction_archetypes[f])
			var sb_idx: int = 0
			for sb in (fdef.get("starting_buildings", []) as Array):
				var sid: String = str(sb.get("spec_id", ""))
				var sp_d: Dictionary = faction_db.get_spec_by_id(faction_archetypes[f], sid)
				if sp_d.is_empty():
					continue
				var sx: int = clampi(bx + int(sb.get("ox_q10", 0)), -flow.half_w_q10 + 49152, flow.half_w_q10 - 49152)
				var sy: int = clampi(by + int(sb.get("oy_q10", 0)), -flow.half_d_q10 + 49152, flow.half_d_q10 - 49152)
				if use_map_spawns:
					var fp_h: int = int(sp_d.get("footprint_half_q10", 40960))
					var safe_b: Vector2i = _find_dry_valid_footprint_q10(sx, sy, fp_h, 49152)
					sx = safe_b.x
					sy = safe_b.y
				spawn_from_spec_q10(sp_d, f, sx, sy, {
					"id": "f%d_%s_%d" % [f, sid, sb_idx],
					"yaw_bam": byaw,
					"group_id": 5 if str(sp_d.get("role", "")) == "factory" else 0,
				})
				sb_idx += 1
			var su_idx: int = 0
			for su in (fdef.get("starting_units", []) as Array):
				var sid_u: String = str(su.get("spec_id", ""))
				var sp_u: Dictionary = faction_db.get_spec_by_id(faction_archetypes[f], sid_u)
				if sp_u.is_empty():
					continue
				var ux: int = clampi(bx + int(su.get("ox_q10", 0)), -flow.half_w_q10 + 24576, flow.half_w_q10 - 24576)
				var uy: int = clampi(by + int(su.get("oy_q10", 0)), -flow.half_d_q10 + 24576, flow.half_d_q10 - 24576)
				if use_map_spawns and int(sp_u.get("domain", 0)) != _RtsFlowField.DOMAIN_AIR:
					var safe_u: Vector2i = _find_dry_valid_cell_q10(ux, uy, 24576)
					ux = safe_u.x
					uy = safe_u.y
				spawn_from_spec_q10(sp_u, f, ux, uy, {
					"id": "f%d_%s_%d" % [f, sid_u, su_idx],
					"yaw_bam": byaw,
					"selected": (f == 0 and su_idx == 0),
					"group_id": 1 if int(sp_u.get("domain", 0)) == 0 else 2,
				})
				su_idx += 1

		if use_map_spawns:
			var sp_arr_rn: Array = raw_spawns as Array
			resource_nodes.clear()
			for ni in range(4):
				var sp_rn: Dictionary = sp_arr_rn[ni % sp_arr_rn.size()]
				var sp_x: int = int(sp_rn.get("x_q10", 0))
				var sp_y: int = int(sp_rn.get("y_q10", 0))
				var dx_c: int = -1 if sp_x > 0 else 1
				var dy_c: int = -1 if sp_y > 0 else 1
				var lap: int = ni / sp_arr_rn.size()
				var off_x: int = dx_c * (98304 if (lap & 1) == 0 else 49152)
				var off_y: int = dy_c * (49152 if (lap & 1) == 0 else 98304)
				var safe_rn: Vector2i = _find_dry_valid_cell_q10(sp_x + off_x, sp_y + off_y, 24576, 32768, resource_nodes)
				resource_nodes.append({
					"id": ni,
					"x_q10": safe_rn.x,
					"y_q10": safe_rn.y,
					"remaining_i64": 5000,
					"max_i64": 5000,
					"rate_i64": 5,
				})

		recompute_all_factions_power_and_tech()
		refresh_all_vision_now()
		return

	# Legacy Skirmish (100% G16 / G21 / G22 golden parity!)

	# 1. Friendly Base Factory on west plateau
	spawn_unit_q10({
		"id": "ally_factory", "asset_id": "power_factory", "faction": 0,
		"x_q10": -204800, "y_q10": 65536, "is_static_building": true,
		"hp_q10": 1024000, "vision_r_q10": 163840, "range_r_q10": 0, "group_id": 5,
	})
	# 2. Friendly Heavy Grizzly Tanks (pure int64 OPRT-8, ZERO ChassisSpringODE!)
	var tank_xy := [[-143360, 28672], [-114688, -28672], [-86016, 28672]]
	for i in range(tank_xy.size()):
		spawn_unit_q10({
			"id": "ally_tank_%d" % i, "asset_id": "grizzly", "faction": 0,
			"x_q10": tank_xy[i][0], "y_q10": tank_xy[i][1], "yaw_bam": 0,
			"speed_q10": 36864, "hp_q10": 327680, "selected": (i == 0),
			"vision_r_q10": 147456, "range_r_q10": 81920, "group_id": 1,
		})
	# 3. Friendly Infantry Squad (trooper animated clips + per-clip shadow_stride)
	for ti in range(4):
		spawn_unit_q10({
			"id": "ally_inf_%d" % ti, "asset_id": "trooper", "faction": 0,
			"x_q10": -122880 + ti * 14336, "y_q10": -65536, "yaw_bam": 256,
			"speed_q10": 22528, "hp_q10": 92160, "vision_r_q10": 114688, "range_r_q10": 57344,
			"use_stealth": true, "group_id": 2,
		})
	# 4. Friendly Factorized Mech Walker
	spawn_unit_q10({
		"id": "ally_mech_0", "asset_id": "mech_walker", "faction": 0,
		"x_q10": -98304, "y_q10": 73728, "yaw_bam": 3840,
		"speed_q10": 26624, "hp_q10": 430080, "vision_r_q10": 147456, "range_r_q10": 90112, "group_id": 3,
	})
	# 5. Friendly Hover Skiff cruising central river channel (`X = 0`, under-bridge arch!)
	spawn_unit_q10({
		"id": "ally_skiff_0", "asset_id": "hover_skiff", "faction": 0,
		"domain": _RtsFlowField.DOMAIN_AMPHIBIOUS,
		"x_q10": 0, "y_q10": -73728, "yaw_bam": 1024,
		"speed_q10": 43008, "hp_q10": 204800, "vision_r_q10": 147456, "range_r_q10": 73728,
		"use_stealth": true, "group_id": 2,
	})
	# 6. Friendly Hovering Assault Gunship
	spawn_unit_q10({
		"id": "ally_gunship_0", "asset_id": "gunship", "faction": 0,
		"domain": _RtsFlowField.DOMAIN_AIR, "caster_layer": 1,
		"x_q10": 16384, "y_q10": -49152, "z_q10": 32768, "yaw_bam": 3700,
		"speed_q10": 53248, "hp_q10": 266240, "vision_r_q10": 163840, "range_r_q10": 98304, "group_id": 4,
	})
	# 7. Enemy Front Tank & Distant Shroud Units
	spawn_unit_q10({
		"id": "enemy_tank_near", "asset_id": "grizzly", "faction": 1,
		"x_q10": 106496, "y_q10": 28672, "yaw_bam": 2048,
		"speed_q10": 36864, "hp_q10": 245760, "max_hp_q10": 327680,
		"vision_r_q10": 139264, "range_r_q10": 81920, "status_tint": "cryo",
	})
	spawn_unit_q10({
		"id": "enemy_tank_fog", "asset_id": "grizzly", "faction": 1,
		"x_q10": 286720, "y_q10": 225280, "yaw_bam": 2048,
		"speed_q10": 36864, "hp_q10": 327680, "vision_r_q10": 139264, "range_r_q10": 81920,
	})
	spawn_unit_q10({
		"id": "enemy_factory", "asset_id": "power_factory", "faction": 1,
		"x_q10": 262144, "y_q10": -65536, "is_static_building": true,
		"hp_q10": 1024000, "vision_r_q10": 163840, "range_r_q10": 0,
	})

	recompute_all_factions_power_and_tech()
	refresh_all_vision_now()


func spawn_from_spec_q10(spec_d: Dictionary, faction: int, x_q10: int, y_q10: int, overrides: Dictionary = {}) -> int:
	var merged: Dictionary = spec_d.duplicate(false)
	merged["faction"] = faction
	merged["x_q10"] = x_q10
	merged["y_q10"] = y_q10
	for k in overrides.keys():
		merged[k] = overrides[k]
	return spawn_unit_q10(merged)


func spawn_unit_q10(spec: Dictionary) -> int:
	if units.size() >= MAX_UNITS:
		return -1
	ensure_faction_db()
	var uid: int = _next_uid
	_next_uid += 1
	var faction: int = clampi(int(spec.get("faction", 0)), 0, maxi(1, num_factions - 1))
	var arch: String = get_faction_archetype(faction)
	var req_spec_id: String = str(spec.get("spec_id", spec.get("asset_id", "grizzly")))
	var db_spec: Dictionary = faction_db.get_spec_by_id(arch, req_spec_id)
	var aid: String = str(spec.get("asset_id", db_spec.get("asset_id", "grizzly")))
	var spec_id: String = str(spec.get("spec_id", db_spec.get("spec_id", aid)))
	var is_bld: bool = bool(spec.get("is_static_building", db_spec.get("is_static_building", aid == "power_factory")))
	var role_s: String = str(spec.get("role", db_spec.get("role", "factory" if is_bld else "vehicle")))
	var dom: int = int(spec.get("domain", db_spec.get("domain", _RtsFlowField.DOMAIN_AIR if aid == "gunship" else (_RtsFlowField.DOMAIN_AMPHIBIOUS if aid == "hover_skiff" else _RtsFlowField.DOMAIN_GROUND))))
	var x_q10: int = int(spec.get("x_q10", 0))
	var y_q10: int = int(spec.get("y_q10", 0))
	var layer_i: int = int(spec.get("layer_id", 0))
	var z_q10: int = int(spec.get("z_q10", -99999999))
	if z_q10 <= -99999990:
		if dom == _RtsFlowField.DOMAIN_AIR:
			z_q10 = maxi(flow.sample_terrain_z_q10(x_q10, y_q10), flow.water_level_q10) + 32768
		elif layer_i == 1:
			var blut: int = flow.bridge_cell_lut_u16[flow.world_to_cell_y(y_q10) * flow.cw + flow.world_to_cell_x(x_q10)]
			z_q10 = flow.bridge_deck_z_q10[blut] if blut >= 0 else flow.sample_terrain_z_q10(x_q10, y_q10)
		else:
			z_q10 = maxi(flow.sample_terrain_z_q10(x_q10, y_q10), flow.water_level_q10) if dom == _RtsFlowField.DOMAIN_AMPHIBIOUS else flow.sample_terrain_z_q10(x_q10, y_q10)

	var max_hp: int = int(spec.get("max_hp_q10", spec.get("hp_q10", db_spec.get("hp_q10", 327680))))
	var hp: int = int(spec.get("hp_q10", max_hp))
	var rally_off_x: int = 49152 if faction == 0 else (-49152 if faction == 1 else 0)
	var rally_off_y: int = 49152 if faction == 2 else 0
	var fp_half_val: int = int(spec.get("footprint_half_q10", db_spec.get("footprint_half_q10", 40960 if is_bld else 0)))
	var min_rng_val: int = int(spec.get("min_range_q10", db_spec.get("min_range_q10", 0)))
	var u := {
		"uid": uid,
		"id": str(spec.get("id", "u_%d" % uid)),
		"spec_id": spec_id,
		"asset_id": aid,
		"role": role_s,
		"tier": int(spec.get("tier", db_spec.get("tier", 1))),
		"faction": faction,
		"team": "friendly" if faction == 0 else "enemy",
		"domain": dom,
		"is_static_building": is_bld,
		"caster_layer": int(spec.get("caster_layer", db_spec.get("caster_layer", 1 if dom == _RtsFlowField.DOMAIN_AIR else 0))),
		"x_q10": x_q10, "y_q10": y_q10, "z_q10": z_q10,
		"vx_q10": 0, "vy_q10": 0,
		"tx_q10": int(spec.get("tx_q10", x_q10)),
		"ty_q10": int(spec.get("ty_q10", y_q10)),
		"yaw_bam": int(spec.get("yaw_bam", 0)) & 4095,
		"turret_bam": int(spec.get("yaw_bam", 0)) & 4095,
		"layer_id": layer_i,
		"layer_lock_ticks": 0,
		"span_id": int(spec.get("span_id", -1)),
		"hp_q10": hp, "max_hp_q10": max_hp,
		"speed_q10": int(spec.get("speed_q10", db_spec.get("speed_q10", 0 if is_bld else 32768))),
		"vision_r_q10": int(spec.get("vision_r_q10", db_spec.get("vision_r_q10", 131072))),
		"range_r_q10": int(spec.get("range_r_q10", db_spec.get("range_r_q10", 0 if is_bld else 81920))),
		"min_range_q10": min_rng_val,
		"footprint_half_q10": fp_half_val,
		"damage_q10": int(spec.get("damage_q10", db_spec.get("damage_q10", 20480))),
		"reload_base_ticks": int(spec.get("reload_base_ticks", db_spec.get("reload_base_ticks", 24))),
		"weapon_type": int(spec.get("weapon_type", db_spec.get("weapon_type", _RtsFactionDB.WEAPON_DIRECT))),
		"target_domains_mask": int(spec.get("target_domains_mask", db_spec.get("target_domains_mask", _RtsFactionDB.DOMAIN_MASK_ALL))),
		"requires_power": bool(spec.get("requires_power", db_spec.get("requires_power", false))),
		"power_output_i64": int(spec.get("power_output_i64", db_spec.get("power_output_i64", 0))),
		"power_drain_i64": int(spec.get("power_drain_i64", db_spec.get("power_drain_i64", 0))),
		"ability_id": str(spec.get("ability_id", db_spec.get("ability_id", ""))),
		"ability_cd_ticks": int(spec.get("ability_cd_ticks", 0)),
		"emp_stun_ticks": int(spec.get("emp_stun_ticks", 0)),
		"overcharge_ticks": int(spec.get("overcharge_ticks", 0)),
		"smoke_ticks": int(spec.get("smoke_ticks", 0)),
		"reload_ticks": 0,
		"suppression_q10": 0,
		"reveal_ticks": 0,
		"hit_flash_ticks": 0,
		"tilt_pitch_bam": 0, "tilt_roll_bam": 0,
		"tilt_vp_q10": 0, "tilt_vr_q10": 0,
		"anim_tick": (uid * 3) & 63,
		"clip": "idle",
		"selected": bool(spec.get("selected", false)),
		"alive": true,
		"use_stealth": bool(spec.get("use_stealth", db_spec.get("use_stealth", false))),
		"stealth_on": false,
		"group_id": int(spec.get("group_id", 1)),
		"restack_ticks": int(spec.get("restack_ticks", 0)),
		"settle_ticks": 0,
		"radius_q10": int(spec.get("radius_q10", db_spec.get("radius_q10", 49152 if is_bld else 11264))),
		"order_type": int(spec.get("order_type", ORDER_NONE)),
		"order_tx_q10": int(spec.get("order_tx_q10", spec.get("tx_q10", x_q10))),
		"order_ty_q10": int(spec.get("order_ty_q10", spec.get("ty_q10", y_q10))),
		"patrol_ax_q10": int(spec.get("patrol_ax_q10", x_q10)),
		"patrol_ay_q10": int(spec.get("patrol_ay_q10", y_q10)),
		"patrol_bx_q10": int(spec.get("patrol_bx_q10", x_q10)),
		"patrol_by_q10": int(spec.get("patrol_by_q10", y_q10)),
		"patrol_leg": int(spec.get("patrol_leg", 0)),
		"hold_fire": bool(spec.get("hold_fire", false)),
		"build_queue": [] as Array[String],
		"build_progress_ticks": 0,
		"rally_x_q10": int(spec.get("rally_x_q10", x_q10 + rally_off_x)),
		"rally_y_q10": int(spec.get("rally_y_q10", y_q10 + rally_off_y)),
		"harvest_target_id": int(spec.get("harvest_target_id", -1)),
		"cargo_i64": int(spec.get("cargo_i64", 0)),
		"pos_vs": Vector3(float(x_q10) / float(Q10), float(y_q10) / float(Q10), float(z_q10) / float(Q10)),
		"hp": float(hp) / float(Q10),
		"max_hp": float(max_hp) / float(Q10),
	}
	if spec.has("status_tint"):
		u["status_tint"] = spec["status_tint"]
	units.append(u)

	if is_bld:
		if bool(spec.get("register_bricks", true)):
			var b_half_q10: int = int(u["footprint_half_q10"])
			if role_s == "turret":
				flow.add_rect_obstacle_q10(x_q10, y_q10, b_half_q10, b_half_q10, false, 0)
			else:
				flow.add_rect_obstacle_q10(x_q10, y_q10, b_half_q10, b_half_q10, true, 0x01FF) # 9 layers = 72 vox
		recompute_faction_power_and_tech_q10(faction)
	elif faction >= 0 and faction < units_spawned_by_faction.size():
		units_spawned_by_faction[faction] += 1
	return uid


func _find_unit_by_uid(uid: int) -> Dictionary:
	for u in units:
		if int(u["uid"]) == uid:
			return u
	return {}


# ==================== INTEGER-QUANTIZED PLAYER COMMANDS ====================
func command_move_selected_q10(dest_x_q10: int, dest_y_q10: int) -> void:
	var sel: Array[Dictionary] = []
	for u in units:
		if bool(u["alive"]) and bool(u["selected"]) and int(u["faction"]) == 0 and not bool(u["is_static_building"]):
			sel.append(u)
	if sel.is_empty():
		return
	# H-SFA Spiral Ring-Wave Formation Slots (<=12 ticks settle, zero jitter!)
	var n: int = sel.size()
	var cols: int = maxi(1, _RtsFlowField.isqrt_i64(n - 1) + 1)
	var spacing_q10: int = 28672 # 28 vox
	for i in range(n):
		var col: int = i % cols
		var row: int = i / cols
		var ox: int = (col * 2 - (cols - 1)) * (spacing_q10 >> 1)
		var oy: int = (row * 2 - ((n - 1) / cols)) * (spacing_q10 >> 1)
		sel[i]["tx_q10"] = clampi(dest_x_q10 + ox, -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
		sel[i]["ty_q10"] = clampi(dest_y_q10 + oy, -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
		sel[i]["settle_ticks"] = 0
	move_marker_x_q10 = dest_x_q10
	move_marker_y_q10 = dest_y_q10
	move_marker_ticks = 96


func command_move_selected(dest_xy: Vector2) -> void:
	command_move_selected_q10(int(round(dest_xy.x * float(Q10))), int(round(dest_xy.y * float(Q10))))


func command_move_unit_q10(uid: int, dest_x_q10: int, dest_y_q10: int) -> void:
	var u: Dictionary = _find_unit_by_uid(uid)
	if u.is_empty() or not bool(u["alive"]) or bool(u["is_static_building"]):
		return
	u["tx_q10"] = clampi(dest_x_q10, -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
	u["ty_q10"] = clampi(dest_y_q10, -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
	u["settle_ticks"] = 0


func select_control_group(group_id: int) -> void:
	for u in units:
		u["selected"] = bool(u["alive"]) and int(u["faction"]) == 0 and int(u.get("group_id", 0)) == group_id


func is_build_cell_valid_q10(cx_q10: int, cy_q10: int) -> bool:
	return flow.is_build_cell_valid_q10(cx_q10, cy_q10)


func is_build_footprint_valid_q10(cx_q10: int, cy_q10: int, half_q10: int) -> bool:
	return flow.is_build_footprint_valid_q10(cx_q10, cy_q10, half_q10)


func place_building_q10(asset_or_spec_id: String, cx_q10: int, cy_q10: int, faction: int = 0) -> int:
	if units.size() >= MAX_UNITS:
		return -1
	ensure_faction_db()
	var arch: String = get_faction_archetype(faction)
	var bspec: Dictionary = faction_db.get_spec_by_id(arch, asset_or_spec_id)
	var fp_half: int = int(bspec.get("footprint_half_q10", 40960))
	if not is_build_footprint_valid_q10(cx_q10, cy_q10, fp_half):
		return -1
	var target_z: int = flow.sample_terrain_z_q10(cx_q10, cy_q10)
	if _terrain_ref != null and _terrain_ref.has_method("flatten_footprint_q10"):
		var dirty: Rect2i = _terrain_ref.call("flatten_footprint_q10", cx_q10, cy_q10, fp_half, fp_half, target_z, 8192)
		flow.on_terrain_mutated_rect(dirty, _terrain_ref)
	var spawn_d: Dictionary = bspec.duplicate(false) if not bspec.is_empty() else {"asset_id": asset_or_spec_id, "spec_id": asset_or_spec_id}
	spawn_d["id"] = "bld_%d_%d" % [faction, _next_uid]
	spawn_d["faction"] = faction
	spawn_d["x_q10"] = cx_q10
	spawn_d["y_q10"] = cy_q10
	spawn_d["z_q10"] = target_z
	spawn_d["is_static_building"] = true
	spawn_d["restack_ticks"] = 45
	var b_uid: int = spawn_unit_q10(spawn_d)
	if b_uid >= 0:
		pending_audio_events.append({"kind": "build", "faction": faction, "x_q10": cx_q10, "y_q10": cy_q10})
	return b_uid


func next_rng_u64() -> int:
	var x: int = rng_state_u64
	if x == 0:
		x = 0x517CC1B727220A95
	x ^= (x >> 12) & 0x000FFFFFFFFFFFFF
	x ^= (x << 25)
	x ^= (x >> 27) & 0x0000001FFFFFFFFF
	rng_state_u64 = x
	return x * 0x2545F4914F6CDD1D


func set_replay_mode(on: bool) -> void:
	replay_mode = on
	for ai in ai_factions:
		if ai != null:
			ai.replay_mode = on


func _rebuild_spatial_buffers_after_snapshot() -> void:
	_ensure_vfc_buffers()
	ensure_faction_db()
	if ai_factions.size() != num_factions:
		ai_factions.clear()
		for af in range(num_factions):
			ai_factions.append(_RtsSkirmishAI.new(af))
	for af in range(num_factions):
		if af < ai_states.size() and ai_factions[af] != null:
			ai_factions[af].import_state(ai_states[af])
	_cell_head_i16.fill(-1)
	_hash_touched.clear()
	if flow != null:
		for f in range(flow.num_factions):
			flow.cell_flow_u8[f].fill(0x88)
			flow._flow_touched[f].clear()
		var n_spans: int = maxi(1, flow.platforms_q10.size())
		_span_dir.resize(n_spans); _span_dir.fill(0)
		_span_unit_count.resize(n_spans); _span_unit_count.fill(0)
		_span_units.clear()
		for _si in range(n_spans):
			_span_units.append(PackedInt32Array())
		_rebuild_vfc_spatial_hash_and_spans()
	for u in units:
		var arch_u: String = get_faction_archetype(int(u["faction"]))
		var sp_u: Dictionary = faction_db.get_spec_by_id(arch_u, str(u.get("spec_id", u["asset_id"])))
		var is_b: bool = bool(u["is_static_building"])
		u["footprint_half_q10"] = int(sp_u.get("footprint_half_q10", 40960 if is_b else 0))
		u["min_range_q10"] = int(sp_u.get("min_range_q10", 0))
	recompute_all_factions_power_and_tech()
	pending_audio_events.clear()
	pending_vfx_events.clear()
	pending_carve_events.clear()
	pending_env_events.clear()


func _collect_target_units(faction: int, args: PackedInt64Array, uid_start_idx: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if args.size() > uid_start_idx:
		for i in range(uid_start_idx, args.size()):
			var u: Dictionary = _find_unit_by_uid(int(args[i]))
			if not u.is_empty() and bool(u["alive"]) and int(u["faction"]) == faction and not bool(u["is_static_building"]):
				out.append(u)
	else:
		for u in units:
			if bool(u["alive"]) and bool(u["selected"]) and int(u["faction"]) == faction and not bool(u["is_static_building"]):
				out.append(u)
	return out


func _assign_formation_targets(targets: Array[Dictionary], dest_x_q10: int, dest_y_q10: int, order_t: int) -> void:
	var n: int = targets.size()
	if n == 0:
		return
	var min_x: int = -flow.half_w_q10 + 16384
	var max_x: int = flow.half_w_q10 - 16384
	var min_y: int = -flow.half_d_q10 + 16384
	var max_y: int = flow.half_d_q10 - 16384
	var base_x: int = clampi(dest_x_q10, min_x, max_x)
	var base_y: int = clampi(dest_y_q10, min_y, max_y)
	var cols: int = maxi(1, _RtsFlowField.isqrt_i64(n - 1) + 1)
	var spacing_q10: int = 28672
	for i in range(n):
		var col: int = i % cols
		var row: int = i / cols
		var ox: int = (col * 2 - (cols - 1)) * (spacing_q10 >> 1)
		var oy: int = (row * 2 - ((n - 1) / cols)) * (spacing_q10 >> 1)
		var gx: int = clampi(base_x + ox, min_x, max_x)
		var gy: int = clampi(base_y + oy, min_y, max_y)
		targets[i]["tx_q10"] = gx
		targets[i]["ty_q10"] = gy
		targets[i]["order_type"] = order_t
		targets[i]["order_tx_q10"] = gx
		targets[i]["order_ty_q10"] = gy
		targets[i]["harvest_target_id"] = -1
		targets[i]["settle_ticks"] = 0


func apply_command(cmd: Dictionary, record_to_journal: bool = true) -> bool:
	if flow == null:
		return false
	ensure_faction_db()
	var faction: int = int(cmd.get("faction", 0))
	if faction < 0 or faction >= num_factions:
		return false
	var arch: String = get_faction_archetype(faction)
	var ctype: int = int(cmd.get("cmd_type", 0))
	var raw_args = cmd.get("args", PackedInt64Array())
	var args := PackedInt64Array()
	if raw_args is PackedInt64Array:
		args = raw_args as PackedInt64Array
	elif raw_args is Array:
		for v in (raw_args as Array):
			args.append(int(v))

	var ok: bool = false
	match ctype:
		_RtsCommandJournal.CmdType.CMD_MOVE:
			if args.size() >= 2:
				var targets: Array[Dictionary] = _collect_target_units(faction, args, 2)
				if not targets.is_empty():
					var mx: int = clampi(int(args[0]), -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
					var my: int = clampi(int(args[1]), -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
					_assign_formation_targets(targets, mx, my, ORDER_MOVE)
					if faction == 0:
						move_marker_x_q10 = mx
						move_marker_y_q10 = my
						move_marker_ticks = 96
						pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": mx, "y_q10": my})
					ok = true

		_RtsCommandJournal.CmdType.CMD_ATTACK_MOVE:
			if args.size() >= 2:
				var targets: Array[Dictionary] = _collect_target_units(faction, args, 2)
				if not targets.is_empty():
					var amx: int = clampi(int(args[0]), -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
					var amy: int = clampi(int(args[1]), -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
					_assign_formation_targets(targets, amx, amy, ORDER_ATTACK_MOVE)
					for tu in targets:
						tu["hold_fire"] = false
					if faction == 0:
						move_marker_x_q10 = amx
						move_marker_y_q10 = amy
						move_marker_ticks = 96
						pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": amx, "y_q10": amy})
					ok = true

		_RtsCommandJournal.CmdType.CMD_PATROL:
			if args.size() >= 2:
				var targets: Array[Dictionary] = _collect_target_units(faction, args, 2)
				if not targets.is_empty():
					var bx: int = clampi(int(args[0]), -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
					var by: int = clampi(int(args[1]), -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
					for tu in targets:
						tu["order_type"] = ORDER_PATROL
						tu["patrol_ax_q10"] = int(tu["x_q10"])
						tu["patrol_ay_q10"] = int(tu["y_q10"])
						tu["patrol_bx_q10"] = bx
						tu["patrol_by_q10"] = by
						tu["patrol_leg"] = 0
						tu["tx_q10"] = bx
						tu["ty_q10"] = by
						tu["order_tx_q10"] = bx
						tu["order_ty_q10"] = by
						tu["harvest_target_id"] = -1
						tu["settle_ticks"] = 0
					if faction == 0:
						pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": bx, "y_q10": by})
					ok = true

		_RtsCommandJournal.CmdType.CMD_STOP:
			var targets: Array[Dictionary] = _collect_target_units(faction, args, 0)
			if not targets.is_empty():
				for tu in targets:
					tu["order_type"] = ORDER_NONE
					tu["tx_q10"] = int(tu["x_q10"])
					tu["ty_q10"] = int(tu["y_q10"])
					tu["vx_q10"] = 0
					tu["vy_q10"] = 0
					tu["harvest_target_id"] = -1
					tu["settle_ticks"] = 0
				if faction == 0:
					pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": int(targets[0]["x_q10"]), "y_q10": int(targets[0]["y_q10"])})
				ok = true

		_RtsCommandJournal.CmdType.CMD_HOLD_FIRE:
			if args.size() >= 1:
				var flag_v: int = int(args[0])
				var targets: Array[Dictionary] = _collect_target_units(faction, args, 1)
				if not targets.is_empty():
					for tu in targets:
						tu["hold_fire"] = (not bool(tu.get("hold_fire", false))) if flag_v < 0 else (flag_v != 0)
					if faction == 0:
						pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": int(targets[0]["x_q10"]), "y_q10": int(targets[0]["y_q10"])})
					ok = true

		_RtsCommandJournal.CmdType.CMD_SET_RALLY:
			if args.size() >= 3:
				var fac_u: Dictionary = _find_unit_by_uid(int(args[0]))
				if not fac_u.is_empty() and bool(fac_u["alive"]) and int(fac_u["faction"]) == faction and bool(fac_u["is_static_building"]):
					fac_u["rally_x_q10"] = clampi(int(args[1]), -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
					fac_u["rally_y_q10"] = clampi(int(args[2]), -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
					if faction == 0:
						pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": int(fac_u["rally_x_q10"]), "y_q10": int(fac_u["rally_y_q10"])})
					ok = true

		_RtsCommandJournal.CmdType.CMD_QUEUE_UNIT:
			if args.size() >= 2:
				var fac_u: Dictionary = _find_unit_by_uid(int(args[0]))
				var ucode: int = int(args[1])
				if not fac_u.is_empty() and bool(fac_u["alive"]) and int(fac_u["faction"]) == faction and bool(fac_u["is_static_building"]) and str(fac_u.get("role", "factory")) == "factory":
					var spec_c: Dictionary = faction_db.get_unit_spec_by_code(arch, ucode)
					if not spec_c.is_empty() and has_faction_prereqs(faction, spec_c.get("prereq_tags", [])):
						var bq: Array = fac_u["build_queue"]
						var cost: int = int(spec_c["cost_i64"])
						if bq.size() < MAX_BUILD_QUEUE and int(credits_i64[faction]) >= cost:
							credits_i64[faction] -= cost
							bq.append(str(spec_c["spec_id"]))
							if faction == 0:
								pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": int(fac_u["x_q10"]), "y_q10": int(fac_u["y_q10"])})
							ok = true

		_RtsCommandJournal.CmdType.CMD_CANCEL_QUEUE:
			if args.size() >= 2:
				var fac_u: Dictionary = _find_unit_by_uid(int(args[0]))
				if not fac_u.is_empty() and bool(fac_u["alive"]) and int(fac_u["faction"]) == faction and bool(fac_u["is_static_building"]):
					var bq: Array = fac_u["build_queue"]
					if not bq.is_empty():
						var slot: int = int(args[1])
						if slot < 0:
							slot = bq.size() - 1
						if slot >= 0 and slot < bq.size():
							var sid_c: String = str(bq[slot])
							var c_spec: Dictionary = faction_db.get_spec_by_id(arch, sid_c)
							credits_i64[faction] = _sat_add_i64(int(credits_i64[faction]), int(c_spec.get("cost_i64", 0)))
							bq.remove_at(slot)
							if slot == 0:
								fac_u["build_progress_ticks"] = 0
							if faction == 0:
								pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": int(fac_u["x_q10"]), "y_q10": int(fac_u["y_q10"])})
							ok = true

		_RtsCommandJournal.CmdType.CMD_PLACE_BUILDING:
			if args.size() >= 3:
				var bcode: int = int(args[0])
				var bspec: Dictionary = faction_db.get_building_spec_by_code(arch, bcode)
				if not bspec.is_empty() and has_faction_prereqs(faction, bspec.get("prereq_tags", [])):
					var bcost: int = int(bspec["cost_i64"])
					var cx_q10: int = int(args[1]); var cy_q10: int = int(args[2])
					var fp_half: int = int(bspec.get("footprint_half_q10", 40960))
					if int(credits_i64[faction]) >= bcost and is_build_footprint_valid_q10(cx_q10, cy_q10, fp_half):
						var placed_uid: int = place_building_q10(str(bspec["spec_id"]), cx_q10, cy_q10, faction)
						if placed_uid >= 0:
							credits_i64[faction] -= bcost
							ok = true

		_RtsCommandJournal.CmdType.CMD_HARVEST:
			if args.size() >= 1:
				var nid: int = int(args[0])
				var node_d: Dictionary = _find_resource_node(nid)
				if not node_d.is_empty() and int(node_d.get("remaining_i64", 0)) > 0:
					var targets: Array[Dictionary] = _collect_target_units(faction, args, 1)
					var assigned: int = 0
					for tu in targets:
						if int(tu["domain"]) == _RtsFlowField.DOMAIN_AIR:
							continue
						tu["order_type"] = ORDER_HARVEST
						tu["harvest_target_id"] = nid
						tu["tx_q10"] = int(node_d["x_q10"])
						tu["ty_q10"] = int(node_d["y_q10"])
						tu["settle_ticks"] = 0
						assigned += 1
					if assigned > 0:
						if faction == 0:
							pending_audio_events.append({"kind": "ui", "faction": faction, "x_q10": int(node_d["x_q10"]), "y_q10": int(node_d["y_q10"])})
						ok = true

		_RtsCommandJournal.CmdType.CMD_STAMP_CRATER:
			if args.size() >= 4:
				var r_q10: int = int(args[2])
				var depth_q10: int = int(args[3])
				var rim: int = int(args[4]) if args.size() >= 5 else 1536
				if r_q10 > 0 and r_q10 <= 262144 and depth_q10 != 0 and depth_q10 >= -262144 and depth_q10 <= 262144 and rim >= 0 and rim <= 262144:
					var cx_cr: int = clampi(int(args[0]), -flow.half_w_q10, flow.half_w_q10)
					var cy_cr: int = clampi(int(args[1]), -flow.half_d_q10, flow.half_d_q10)
					stamp_crater_q10(cx_cr, cy_cr, r_q10, depth_q10, rim, faction)
					ok = true

		_RtsCommandJournal.CmdType.CMD_CARVE_SPHERE:
			if args.size() >= 5:
				var uid_c: int = int(args[0])
				var r_q10: int = int(args[4])
				var u_c: Dictionary = _find_unit_by_uid(uid_c)
				if not u_c.is_empty() and bool(u_c["alive"]) and r_q10 > 0 and r_q10 <= 262144:
					var eid_c: String = str(u_c["id"])
					if not eid_c.is_empty():
						carve_brick_sphere_q10(int(args[1]), int(args[2]), int(args[3]), r_q10, eid_c)
						ok = true

		_RtsCommandJournal.CmdType.CMD_DETONATE_BLAST:
			if args.size() >= 4:
				var b_layer: int = int(args[2])
				var p0_q10: int = int(args[3])
				var r_cells: int = int(args[4]) if args.size() >= 5 else 6
				if (b_layer == 0 or b_layer == 1) and p0_q10 > 0 and p0_q10 <= _RtsFlowField.MAX_BLAST_P0_Q10 and r_cells > 0 and r_cells <= 64:
					var bx_q10: int = clampi(int(args[0]), -flow.half_w_q10, flow.half_w_q10)
					var by_q10: int = clampi(int(args[1]), -flow.half_d_q10, flow.half_d_q10)
					detonate_blast_q10(bx_q10, by_q10, b_layer, p0_q10, r_cells, faction)
					ok = true

		_RtsCommandJournal.CmdType.CMD_USE_ABILITY:
			if args.size() >= 1:
				var caster_uid: int = int(args[0])
				var tx_ab: int = int(args[1]) if args.size() >= 2 else -2147483647
				var ty_ab: int = int(args[2]) if args.size() >= 3 else -2147483647
				ok = _execute_ability_q10(faction, caster_uid, tx_ab, ty_ab)

	if ok and record_to_journal and journal != null and not replay_mode:
		var rec_tick: int = sim_tick if _in_fixed_tick else (sim_tick + 1)
		journal.record({
			"tick": rec_tick,
			"faction": faction,
			"cmd_type": ctype,
			"args": args,
		})
	return ok


static func _dist_sq_le_q10(dx: int, dy: int, r: int) -> bool:
	if r < 0 or r > 2147483647:
		return false
	if dx > r or dx < -r or dy > r or dy < -r:
		return false
	return (dx * dx + dy * dy) <= (r * r)


func _execute_ability_q10(faction: int, caster_uid: int, req_tx_q10: int, req_ty_q10: int) -> bool:
	var caster: Dictionary = _find_unit_by_uid(caster_uid)
	if caster.is_empty() or not bool(caster["alive"]) or int(caster["faction"]) != faction:
		return false
	if int(caster.get("emp_stun_ticks", 0)) > 0:
		return false
	if bool(caster.get("requires_power", false)) and is_faction_low_power(faction):
		return false
	var ab_id: String = str(caster.get("ability_id", ""))
	if ab_id.is_empty() or int(caster.get("ability_cd_ticks", 0)) > 0:
		return false
	var ab: Dictionary = faction_db.get_ability_spec(ab_id)
	if ab.is_empty():
		return false
	var ux: int = int(caster["x_q10"]); var uy: int = int(caster["y_q10"]); var uz: int = int(caster["z_q10"])
	var ab_range: int = int(ab.get("range_q10", 0))
	var tx: int = ux if (ab_range <= 0 or req_tx_q10 == -2147483647) else req_tx_q10
	var ty: int = uy if (ab_range <= 0 or req_ty_q10 == -2147483647) else req_ty_q10
	if ab_range > 0:
		if ab_range > 2147483647:
			return false
		if tx < ux - ab_range or tx > ux + ab_range or ty < uy - ab_range or ty > uy + ab_range:
			return false
		if not _dist_sq_le_q10(tx - ux, ty - uy, ab_range):
			return false
	tx = clampi(tx, -flow.half_w_q10, flow.half_w_q10)
	ty = clampi(ty, -flow.half_d_q10, flow.half_d_q10)
	var rad: int = maxi(1024, int(ab.get("radius_q10", 65536)))
	var dur: int = int(ab.get("duration_ticks", 180))
	var heal_q10: int = int(ab.get("heal_q10", 0))

	match ab_id:
		"emp_pulse":
			for tu in units:
				if not bool(tu["alive"]) or int(tu["faction"]) == faction:
					continue
				if bool(tu["is_static_building"]) and str(tu.get("role", "")) != "turret":
					continue
				if _dist_sq_le_q10(int(tu["x_q10"]) - tx, int(tu["y_q10"]) - ty, rad):
					tu["emp_stun_ticks"] = maxi(int(tu.get("emp_stun_ticks", 0)), dur)
					tu["hit_flash_ticks"] = 8
		"overcharge":
			for tu in units:
				if not bool(tu["alive"]) or int(tu["faction"]) != faction:
					continue
				if _dist_sq_le_q10(int(tu["x_q10"]) - tx, int(tu["y_q10"]) - ty, rad):
					tu["overcharge_ticks"] = maxi(int(tu.get("overcharge_ticks", 0)), dur)
		"smoke_screen":
			for tu in units:
				if not bool(tu["alive"]) or int(tu["faction"]) != faction or bool(tu["is_static_building"]):
					continue
				if _dist_sq_le_q10(int(tu["x_q10"]) - tx, int(tu["y_q10"]) - ty, rad):
					tu["smoke_ticks"] = maxi(int(tu.get("smoke_ticks", 0)), dur)
					tu["stealth_on"] = (int(tu["reveal_ticks"]) == 0)
		"repair_pulse":
			for tu in units:
				if not bool(tu["alive"]) or int(tu["faction"]) != faction:
					continue
				if _dist_sq_le_q10(int(tu["x_q10"]) - tx, int(tu["y_q10"]) - ty, rad):
					tu["hp_q10"] = mini(int(tu["max_hp_q10"]), int(tu["hp_q10"]) + heal_q10)
					tu["hp"] = float(int(tu["hp_q10"])) / float(Q10)
		_:
			return false

	caster["ability_cd_ticks"] = int(ab.get("cooldown_ticks", 300))
	var az: int = flow.sample_terrain_z_q10(tx, ty) if (tx != ux or ty != uy) else uz
	pending_vfx_events.append({
		"kind": str(ab.get("vfx_kind", ab_id)),
		"faction": faction,
		"x_q10": tx, "y_q10": ty, "z_q10": az,
		"radius_q10": rad,
	})
	pending_audio_events.append({
		"kind": str(ab.get("audio_kind", "ability")),
		"faction": faction,
		"x_q10": tx, "y_q10": ty,
	})
	return true


func _find_resource_node(nid: int) -> Dictionary:
	for rn in resource_nodes:
		if int(rn["id"]) == nid:
			return rn
	return {}


# ==================== MUTATIONS & DIRECT TACTICAL PROBES ====================
func stamp_crater_q10(cx_q10: int, cy_q10: int, r_q10: int, depth_q10: int, rim_q10: int = 1536, faction_src: int = 0) -> Dictionary:
	var res := {"vertex_deformed": false, "breached_water": false, "dirty_rect": Rect2i()}
	if _terrain_ref != null and _terrain_ref.has_method("stamp_crater_q10"):
		res = _terrain_ref.call("stamp_crater_q10", cx_q10, cy_q10, r_q10, depth_q10, rim_q10)
		if bool(res.get("vertex_deformed", false)):
			flow.on_terrain_mutated_rect(res["dirty_rect"], _terrain_ref)
	pending_env_events.append({
		"kind": "crater_scorch", "x_q10": cx_q10, "y_q10": cy_q10, "r_q10": r_q10, "depth_q10": depth_q10, "faction": faction_src,
	})
	pending_audio_events.append({
		"kind": "blast", "faction": faction_src, "x_q10": cx_q10, "y_q10": cy_q10,
	})
	return res


func carve_brick_sphere_q10(cx_q10: int, cy_q10: int, cz_q10: int, r_q10: int, entity_id: String = "") -> Dictionary:
	if r_q10 <= 0 or r_q10 > 262144:
		return {"cleared_bricks": 0, "dropped_floating": 0}
	var res: Dictionary = flow.carve_brick_sphere_q10(cx_q10, cy_q10, cz_q10, r_q10)
	if not entity_id.is_empty():
		carve_history.append({
			"entity_id": entity_id,
			"x_q10": cx_q10, "y_q10": cy_q10, "z_q10": cz_q10, "r_q10": r_q10,
		})
		pending_carve_events.append({
			"entity_id": entity_id,
			"x_q10": cx_q10, "y_q10": cy_q10, "z_q10": cz_q10, "r_q10": r_q10,
		})
	return res


func detonate_blast_q10(cx_q10: int, cy_q10: int, layer: int, p0_q10: int, radius_cells: int = 6, faction_src: int = 0) -> void:
	var gx: int = flow.world_to_cell_x(cx_q10)
	var gy: int = flow.world_to_cell_y(cy_q10)
	flow.propagate_blast_q10(gx, gy, layer, p0_q10, radius_cells, true, -1)
	pending_vfx_events.append({
		"kind": "shockwave",
		"x_q10": cx_q10, "y_q10": cy_q10,
		"z_q10": flow.sample_terrain_z_q10(cx_q10, cy_q10) if layer == 0 else 24576,
		"radius_q10": mini(28672, radius_cells * 6144),
		"faction": faction_src,
	})
	pending_audio_events.append({
		"kind": "blast",
		"faction": faction_src,
		"x_q10": cx_q10,
		"y_q10": cy_q10,
	})


func eval_cbo_probe_q10(src_cell: int, src_layer: int, dst_cell: int, dst_layer: int, p0_q10: int) -> int:
	return flow.eval_cbo_probe_q10(src_cell, src_layer, dst_cell, dst_layer, p0_q10)


func get_faction_cbo_hazard(faction: int, layer: int, cidx: int) -> int:
	return flow.get_faction_cbo_hazard(faction, layer, cidx)


func get_vsc_shadow_mask(layer: int, cidx: int) -> int:
	if cidx < 0 or cidx >= _RtsFlowField.GRID_CELLS:
		return 0
	return int(flow.shadow_mask_u8[flow.flat_node_idx(layer, cidx)])


func get_faction_known_conceal(faction: int, layer: int, cidx: int) -> int:
	return flow.get_faction_known_conceal(faction, layer, cidx)


func eval_vsc_detect_radius_q10(scout_uid: int, target_cell: int, target_layer: int) -> int:
	var u: Dictionary = _find_unit_by_uid(scout_uid)
	var base_r: int = int(u.get("vision_r_q10", 131072)) if not u.is_empty() else 131072
	if target_cell < 0 or target_cell >= _RtsFlowField.GRID_CELLS:
		return base_r
	var sm: int = int(flow.shadow_mask_u8[flow.flat_node_idx(target_layer, target_cell)])
	if (sm & 0x01) != 0:
		return (base_r * _RtsFlowField.SHADOW_CONCEAL_MUL_Q10) >> 10 # -45% spotting radius
	return base_r


func eval_vsc_air_detect_radius_q10(gunship_uid: int, target_cell: int, target_layer: int) -> int:
	var base_r: int = eval_vsc_detect_radius_q10(gunship_uid, target_cell, target_layer)
	if target_layer == 0 and target_cell >= 0 and target_cell < _RtsFlowField.GRID_CELLS:
		var sm: int = int(flow.shadow_mask_u8[target_cell])
		if (sm & 0x04) != 0: # overhead_canopy (under stone bridge!)
			return mini(base_r, 24576) # <= 24 vox air canopy cap
	return base_r


func eval_vsc_ambush_damage_q10(shooter_uid: int, _target_uid: int, base_dmg_q10: int) -> int:
	var u: Dictionary = _find_unit_by_uid(shooter_uid)
	if u.is_empty():
		return base_dmg_q10
	if int(u["reveal_ticks"]) > 0 or bool(u["is_static_building"]) or int(u["domain"]) == _RtsFlowField.DOMAIN_AIR:
		return base_dmg_q10
	var cidx: int = flow.world_to_cell_y(int(u["y_q10"])) * flow.cw + flow.world_to_cell_x(int(u["x_q10"]))
	var sm: int = int(flow.shadow_mask_u8[flow.flat_node_idx(int(u["layer_id"]), cidx)])
	var conceal_q4: int = (sm >> 4) & 15
	if conceal_q4 >= 10:
		return (base_dmg_q10 * 1280) >> 10 # +25% first-shot shadow ambush bonus
	return base_dmg_q10


func compute_direct_damage_q10(shooter_uid: int, target_uid: int, base_dmg_q10: int) -> int:
	var sht: Dictionary = _find_unit_by_uid(shooter_uid)
	var tgt: Dictionary = _find_unit_by_uid(target_uid)
	if sht.is_empty() or tgt.is_empty():
		return base_dmg_q10
	var dmg: int = eval_vsc_ambush_damage_q10(shooter_uid, target_uid, base_dmg_q10)
	# Instant 4-op crater-rim / ridge hull-down defilade (-35% damage, * 665 >> 10)
	var sgx: int = flow.world_to_cell_x(int(sht["x_q10"]))
	var sgy: int = flow.world_to_cell_y(int(sht["y_q10"]))
	var tgx: int = flow.world_to_cell_x(int(tgt["x_q10"]))
	var tgy: int = flow.world_to_cell_y(int(tgt["y_q10"]))
	if int(tgt["layer_id"]) == 0 and int(tgt["domain"]) != _RtsFlowField.DOMAIN_AIR and flow.has_hull_down_defilade_q10(tgx, tgy, sgx, sgy):
		dmg = (dmg * 665) >> 10
	# High-ground bonus (<= +20%)
	var dz: int = int(sht["z_q10"]) - int(tgt["z_q10"])
	if dz >= 4096:
		var bonus_q10: int = mini(204, (dz - 4096) >> 6)
		dmg = (dmg * (1024 + bonus_q10)) >> 10
	return dmg


func eval_air_strike_damage_q10(air_uid: int, target_uid: int, base_dmg_q10: int) -> int:
	var tgt: Dictionary = _find_unit_by_uid(target_uid)
	if tgt.is_empty():
		return 0
	var cidx: int = flow.world_to_cell_y(int(tgt["y_q10"])) * flow.cw + flow.world_to_cell_x(int(tgt["x_q10"]))
	# Overhead stone bridge OR surviving building lintel shields Layer-0 target completely!
	if int(tgt["layer_id"]) == 0 and int(tgt["domain"]) != _RtsFlowField.DOMAIN_AIR and (int(flow.roof_cover_u8[cidx]) & 3) != 0:
		return 0
	var air_u: Dictionary = _find_unit_by_uid(air_uid)
	if not air_u.is_empty():
		var los: Dictionary = flow.trace_los_q10(
			int(air_u["x_q10"]), int(air_u["y_q10"]), int(air_u["z_q10"]), 1,
			int(tgt["x_q10"]), int(tgt["y_q10"]), int(tgt["z_q10"]) + 4096, int(tgt["layer_id"])
		)
		if bool(los["blocked"]):
			return 0
	return base_dmg_q10


func refresh_all_vision_now() -> void:
	for f in range(num_factions):
		for b in range(4):
			flow.clear_vision_bucket(f, b)
	for u in units:
		if not bool(u["alive"]):
			continue
		var f: int = int(u["faction"])
		var b: int = int(u["uid"]) & 3
		var gx: int = flow.world_to_cell_x(int(u["x_q10"]))
		var gy: int = flow.world_to_cell_y(int(u["y_q10"]))
		var is_solid_bld: bool = (not is_legacy_mode) and bool(u["is_static_building"]) and str(u.get("role", "")) != "turret"
		var self_skip: int = 0
		var eye_z: int = int(u["z_q10"]) + (32768 if int(u["domain"]) == _RtsFlowField.DOMAIN_AIR else _RtsFlowField.TURRET_EYE_Q10)
		if is_solid_bld:
			var fp_h: int = int(u.get("footprint_half_q10", 40960))
			var x0c: int = flow.world_to_cell_x(int(u["x_q10"]) - fp_h)
			var x1c: int = flow.world_to_cell_x(int(u["x_q10"]) + fp_h)
			var y0c: int = flow.world_to_cell_y(int(u["y_q10"]) - fp_h)
			var y1c: int = flow.world_to_cell_y(int(u["y_q10"]) + fp_h)
			self_skip = maxi(maxi(gx - x0c, x1c - gx), maxi(gy - y0c, y1c - gy))
			eye_z = int(u["z_q10"]) + 32768
		var r_cells: int = clampi(int(u["vision_r_q10"]) / flow.cell_q10, 2, 18 if is_legacy_mode else 26)
		flow.cast_3d_vision_q10(f, b, gx, gy, eye_z, r_cells, self_skip)
	for f in range(num_factions):
		flow.finalize_vision_masks(f)


func get_explored_mask(faction: int = 0) -> PackedByteArray:
	return flow.explored_mask[clampi(faction, 0, maxi(1, num_factions - 1))]


func get_vis_mask(faction: int = 0) -> PackedByteArray:
	return flow.vis_mask[clampi(faction, 0, maxi(1, num_factions - 1))]


func is_world_visible_q10(faction: int, x_q10: int, y_q10: int) -> bool:
	var cidx: int = flow.world_to_cell_y(y_q10) * flow.cw + flow.world_to_cell_x(x_q10)
	return flow.is_cell_visible_q10(faction, cidx)


func get_victory_state() -> String:
	var ally_alive: int = 0
	var enemy_alive: int = 0
	for u in units:
		if not bool(u["alive"]):
			continue
		if int(u["faction"]) == 0:
			ally_alive += 1
		else:
			enemy_alive += 1
	if enemy_alive == 0 and units.size() > 0:
		return "victory"
	if ally_alive == 0 and units.size() > 0:
		return "defeat"
	return "playing"


# ==================== AUTHORITATIVE FIXED-POINT LOCKSTEP LOOP ====================
## Authoritative timebase: `step_fixed_units(dt_units)` (`LCM = 7200`: 20Hz=360, 60Hz=120, 144Hz=50).
func step_fixed_units(dt_units: int) -> int:
	if dt_units <= 0:
		return 0
	_accum_units += dt_units
	var ticks: int = 0
	while _accum_units >= FIXED_TICK_UNITS:
		_accum_units -= FIXED_TICK_UNITS
		step_fixed_tick()
		ticks += 1
	return ticks


func step_fixed_tick() -> void:
	sim_tick += 1
	if move_marker_ticks > 0:
		move_marker_ticks -= 1

	_in_fixed_tick = true
	if replay_mode and journal != null:
		for cmd in journal.get_commands_for_tick(sim_tick):
			apply_command(cmd, false)
	elif autopilot_enabled and not replay_mode:
		for ai in ai_factions:
			if ai != null:
				ai.replay_mode = false
				ai.evaluate_tick(self)
	_in_fixed_tick = false

	flow.step_dirty_sector_budget()
	flow.decay_cbo_hazards_tick()

	# 1. Build Q10-VFC O(U) intrusive spatial hash + Q10-ACL directional flow + live span_dir scan!
	_rebuild_vfc_spatial_hash_and_spans()

	# 2. Staggered 4-bucket 3D Shadowcasting FOW update (deduplicated per cell+height band!)
	var cur_bucket: int = sim_tick & 3
	for f in range(num_factions):
		flow.clear_vision_bucket(f, cur_bucket)
	_vis_dedup.clear()
	for u in units:
		if not bool(u["alive"]) or (int(u["uid"]) & 3) != cur_bucket:
			continue
		var f: int = int(u["faction"])
		var gx: int = flow.world_to_cell_x(int(u["x_q10"]))
		var gy: int = flow.world_to_cell_y(int(u["y_q10"]))
		var is_solid_bld: bool = (not is_legacy_mode) and bool(u["is_static_building"]) and str(u.get("role", "")) != "turret"
		var self_skip: int = 0
		var eye_z: int = int(u["z_q10"]) + (32768 if int(u["domain"]) == _RtsFlowField.DOMAIN_AIR else _RtsFlowField.TURRET_EYE_Q10)
		if is_solid_bld:
			var fp_h: int = int(u.get("footprint_half_q10", 40960))
			var x0c: int = flow.world_to_cell_x(int(u["x_q10"]) - fp_h)
			var x1c: int = flow.world_to_cell_x(int(u["x_q10"]) + fp_h)
			var y0c: int = flow.world_to_cell_y(int(u["y_q10"]) - fp_h)
			var y1c: int = flow.world_to_cell_y(int(u["y_q10"]) + fp_h)
			self_skip = maxi(maxi(gx - x0c, x1c - gx), maxi(gy - y0c, y1c - gy))
			eye_z = int(u["z_q10"]) + 32768
		var r_cells: int = clampi(int(u["vision_r_q10"]) / flow.cell_q10, 2, 18 if is_legacy_mode else 26)
		var dk: int = ((self_skip & 7) << 28) | (f << 24) | ((gy >> 1) << 16) | ((gx >> 1) << 8) | ((clampi(eye_z >> 13, 0, 15) << 4) | (r_cells >> 1))
		if _vis_dedup.has(dk):
			continue
		_vis_dedup[dk] = true
		flow.cast_3d_vision_q10(f, cur_bucket, gx, gy, eye_z, r_cells, self_skip)
	for f in range(num_factions):
		flow.finalize_vision_masks(f)

	# 2b. Step active pure-int64 ballistic projectiles (artillery arcs & homing AA missiles)
	if not projectiles.is_empty():
		_step_projectiles_q10()

	# 3. Apply live Q10-CBO blast wave damage, suppression, and OPRT-8 impulse (O(1)/unit when active!)
	if flow.active_blast_count > 0:
		_apply_live_cbo_blasts_to_units()
		flow.clear_live_blasts()

	# 4. Step unit navigation (Q10-FIM + Q10-VFC TTC + Bridge Zipper-Merge), OPRT-8 tilt, VSC stealth, economy, & combat!
	var shots_this_tick: int = 0
	for ui in range(units.size()):
		var u: Dictionary = units[ui]
		if not bool(u["alive"]):
			continue
		if int(u["hit_flash_ticks"]) > 0:
			u["hit_flash_ticks"] = int(u["hit_flash_ticks"]) - 1
		if int(u["reveal_ticks"]) > 0:
			u["reveal_ticks"] = int(u["reveal_ticks"]) - 1
		if int(u["suppression_q10"]) > 0:
			u["suppression_q10"] = maxi(0, int(u["suppression_q10"]) - 16)
		if int(u["layer_lock_ticks"]) > 0:
			u["layer_lock_ticks"] = int(u["layer_lock_ticks"]) - 1
		if int(u["restack_ticks"]) > 0:
			u["restack_ticks"] = int(u["restack_ticks"]) - 1
		if int(u.get("ability_cd_ticks", 0)) > 0:
			u["ability_cd_ticks"] = int(u["ability_cd_ticks"]) - 1
		if int(u.get("emp_stun_ticks", 0)) > 0:
			u["emp_stun_ticks"] = int(u["emp_stun_ticks"]) - 1
		if int(u.get("overcharge_ticks", 0)) > 0:
			u["overcharge_ticks"] = int(u["overcharge_ticks"]) - 1
		if int(u.get("smoke_ticks", 0)) > 0:
			u["smoke_ticks"] = int(u["smoke_ticks"]) - 1

		var is_bld: bool = bool(u["is_static_building"])
		if is_bld:
			_step_factory_production_q10(u)
		elif int(u.get("emp_stun_ticks", 0)) <= 0:
			_step_unit_orders_q10(u)
			_step_unit_kinematics_q10(ui, u)
			_step_unit_oprt8_spring_q10(u)
		else:
			u["vx_q10"] = 0
			u["vy_q10"] = 0

		# Q10-VSC shadow concealment & stealth_dither strictly for non-building, non-air units!
		var dom: int = int(u["domain"])
		if (not is_bld) and dom != _RtsFlowField.DOMAIN_AIR:
			var gx: int = flow.world_to_cell_x(int(u["x_q10"]))
			var gy: int = flow.world_to_cell_y(int(u["y_q10"]))
			var sm: int = int(flow.shadow_mask_u8[flow.flat_node_idx(int(u["layer_id"]), gy * flow.cw + gx)])
			var need_mask: int = 1 if bool(u.get("use_stealth", false)) else 3
			var in_smoke: bool = int(u.get("smoke_ticks", 0)) > 0
			u["stealth_on"] = (((sm & need_mask) == need_mask) or in_smoke) and (int(u["reveal_ticks"]) == 0)
		else:
			u["stealth_on"] = false

		# Staggered target acquisition & K<=12 exact dual-slab DDA combat (O(1) spatial hash!)
		if int(u["reload_ticks"]) > 0:
			u["reload_ticks"] = int(u["reload_ticks"]) - 1
		elif int(u["range_r_q10"]) > 0 and not bool(u.get("hold_fire", false)) and shots_this_tick < 15 and ((sim_tick + int(u["uid"])) & 3) == 0:
			if _try_fire_unit_q10(u):
				shots_this_tick += 1

		# Sync float convenience mirror strictly for read-only HUD/inspectors
		u["pos_vs"] = Vector3(float(int(u["x_q10"])) / float(Q10), float(int(u["y_q10"])) / float(Q10), float(int(u["z_q10"])) / float(Q10))
		u["hp"] = float(int(u["hp_q10"])) / float(Q10)


func _rebuild_vfc_spatial_hash_and_spans() -> void:
	for cidx in _hash_touched:
		_cell_head_i16[cidx] = -1
	_hash_touched.clear()
	flow.clear_acl_flow()
	_span_dir.fill(0)
	_span_unit_count.fill(0)
	for si in range(_span_units.size()):
		(_span_units[si] as PackedInt32Array).clear()

	# Insert in reverse so head->next traverses strictly ascending `unit_id` order!
	for i in range(units.size() - 1, -1, -1):
		var u: Dictionary = units[i]
		if not bool(u["alive"]):
			continue
		var gx: int = flow.world_to_cell_x(int(u["x_q10"]))
		var gy: int = flow.world_to_cell_y(int(u["y_q10"]))
		var cidx: int = gy * flow.cw + gx
		if _cell_head_i16[cidx] == -1:
			_hash_touched.append(cidx)
		_unit_next_i16[i] = _cell_head_i16[cidx]
		_cell_head_i16[cidx] = i

		if not bool(u["is_static_building"]) and int(u["domain"]) != _RtsFlowField.DOMAIN_AIR:
			flow.stamp_acl_unit_flow(int(u["faction"]), cidx, int(u["vx_q10"]), int(u["vy_q10"]))

		# Derive live `span_dir` on bridges every tick from active Layer-1 units (0 permanent lock on death!)
		if int(u["layer_id"]) == 1:
			var sp_id: int = int(u["span_id"])
			if sp_id >= 0 and sp_id < _span_dir.size():
				_span_unit_count[sp_id] += 1
				(_span_units[sp_id] as PackedInt32Array).append(i)
				var sp: Dictionary = flow.platforms_q10[sp_id]
				var axis_i: int = int(sp["axis"])
				var want: int = (int(u["tx_q10"]) - int(u["x_q10"])) if axis_i == 0 else (int(u["ty_q10"]) - int(u["y_q10"]))
				var sgn: int = 1 if want >= 0 else -1
				if _span_dir[sp_id] == 0:
					_span_dir[sp_id] = sgn


func _apply_live_cbo_blasts_to_units() -> void:
	for u in units:
		if not bool(u["alive"]):
			continue
		var gx: int = flow.world_to_cell_x(int(u["x_q10"]))
		var gy: int = flow.world_to_cell_y(int(u["y_q10"]))
		var cidx: int = gy * flow.cw + gx
		var fidx: int = flow.flat_node_idx(int(u["layer_id"]), cidx)
		var p: int = flow.blast_pressure_q10[fidx]
		if p <= 0:
			continue
		var dom: int = int(u["domain"])
		if dom == _RtsFlowField.DOMAIN_AIR:
			continue
		var dmg: int = p >> 2
		if flow.wet_cell_u8[cidx] != 0 and int(u["layer_id"]) == 0:
			if dom == _RtsFlowField.DOMAIN_GROUND:
				dmg = (dmg * 819) >> 10 # -20% shrapnel water damping
			elif dom == _RtsFlowField.DOMAIN_AMPHIBIOUS:
				dmg = (dmg * 1178) >> 10 # +15% hydraulic overpressure shock
		u["hp_q10"] = maxi(0, int(u["hp_q10"]) - dmg)
		u["hit_flash_ticks"] = 10
		u["suppression_q10"] = mini(1024, int(u["suppression_q10"]) + (p >> 7))
		if int(u["hp_q10"]) <= 0:
			_kill_unit_q10(u)
			continue
		# Inject OPRT-8 tilt rocking impulse (longitudinal-only on Layer 1 -> 0 bridge ejection!)
		if not bool(u["is_static_building"]):
			var bdx: int = flow.blast_dir_x_i8[fidx]
			var bdy: int = flow.blast_dir_y_i8[fidx]
			var imp: int = mini(64, p >> 10)
			if int(u["layer_id"]) == 1:
				var sp_id: int = int(u["span_id"])
				if sp_id >= 0 and sp_id < flow.platforms_q10.size():
					if int(flow.platforms_q10[sp_id]["axis"]) == 0:
						bdy = 0
					else:
						bdx = 0
			u["tilt_vp_q10"] = clampi(int(u["tilt_vp_q10"]) + bdy * imp * 16, -24576, 24576)
			u["tilt_vr_q10"] = clampi(int(u["tilt_vr_q10"]) + bdx * imp * 16, -24576, 24576)


func _step_unit_kinematics_q10(ui: int, u: Dictionary) -> void:
	var x: int = int(u["x_q10"]); var y: int = int(u["y_q10"])
	var tx: int = int(u["tx_q10"]); var ty: int = int(u["ty_q10"])
	var dx: int = tx - x; var dy: int = ty - y
	var dist2: int = dx * dx + dy * dy
	var dom: int = int(u["domain"])
	var layer: int = int(u["layer_id"])

	# H-SFA Spiral Ring-Wave Arrival settle (<=12 ticks settle, zero orbit jitter!)
	if dist2 <= 16777216: # <= 4.0 vox (4096^2)
		u["vx_q10"] = 0; u["vy_q10"] = 0
		u["settle_ticks"] = mini(30, int(u["settle_ticks"]) + 1)
		u["clip"] = "idle"
		u["anim_tick"] = int(u["anim_tick"]) + 1
		return

	var spd_per_tick: int = int(u["speed_q10"]) / 60 # vox_q10 per 1/60s tick
	var flow_v: Vector2i = flow.sample_flow_q10(x, y, layer, tx, ty, int(u["faction"]), dom, bool(u["use_stealth"]))
	var fx: int = flow_v.x; var fy: int = flow_v.y

	# Predictive Q10-VFC 3x3 TTC Avoidance & Bridge Zipper-Merge Gate!
	var hold_for_zipper: bool = false
	if layer == 1:
		# Strict Layer 1 Bridge Crossing Discipline (`F_lat = 0`, single-file >= 42 vox, no 90-deg spin!)
		var sp_id: int = int(u["span_id"])
		if sp_id >= 0 and sp_id < flow.platforms_q10.size():
			var sp: Dictionary = flow.platforms_q10[sp_id]
			var axis_i: int = int(sp["axis"])
			var clat: int = int(sp["center_lat_q10"])
			var want_dir: int = (1 if dx >= 0 else -1) if axis_i == 0 else (1 if dy >= 0 else -1)
			# Longitudinal-only spacing >= 42 vox (`43008` Q10) on bridge deck (O(1) via `_span_units`!)
			var su_list: PackedInt32Array = _span_units[sp_id]
			for oj in su_list:
				if oj == ui:
					continue
				var ou: Dictionary = units[oj]
				var d_along: int = ((int(ou["x_q10"]) - x) * want_dir) if axis_i == 0 else ((int(ou["y_q10"]) - y) * want_dir)
				if d_along > 0 and d_along < 43008:
					hold_for_zipper = true
					break
			if not hold_for_zipper:
				var mv: int = spd_per_tick * want_dir
				if axis_i == 0:
					var nx: int = x + mv
					# Forbid backward push through entry portal while flow is forward!
					var min_x: int = int(sp["min_x_q10"]); var max_x: int = int(sp["max_x_q10"])
					if int(u["layer_lock_ticks"]) > 0:
						nx = clampi(nx, min_x + 2048, max_x - 2048)
					x = nx
					# Transverse hard clamp `[center - 2.0, center + 2.0]` (0 parapet scrape!)
					y = clampi(y + clampi(clat - y, -512, 512), clat - 2048, clat + 2048)
					u["vx_q10"] = mv; u["vy_q10"] = 0
					# No in-place 90-deg hull rotation on Layer 1 (reverse gear if moving opposite!)
					var span_yaw_pos: int = 3072 # +X in VoxelStack (-sin yaw, +cos yaw) -> yaw = -90 deg = 3072
					var span_yaw_neg: int = 1024 # -X -> yaw = +90 deg = 1024
					var cur_y: int = int(u["yaw_bam"])
					var d_pos: int = absi(_RtsFlowField.angle_diff_bam(span_yaw_pos, cur_y))
					var d_neg: int = absi(_RtsFlowField.angle_diff_bam(span_yaw_neg, cur_y))
					var target_bridge_yaw: int = span_yaw_pos if d_pos <= d_neg else span_yaw_neg
					u["yaw_bam"] = (cur_y + clampi(_RtsFlowField.angle_diff_bam(target_bridge_yaw, cur_y), -64, 64)) & 4095
					# Asymmetric +-3.0 vox (`3072` Q10) exit hysteresis at the TWO ramp endpoints ONLY!
					if int(u["layer_lock_ticks"]) == 0 and (x < min_x - 3072 or x > max_x + 3072):
						u["layer_id"] = 0
						u["span_id"] = -1
						u["layer_lock_ticks"] = 8
				else:
					var ny: int = y + mv
					var min_y: int = int(sp["min_y_q10"]); var max_y: int = int(sp["max_y_q10"])
					if int(u["layer_lock_ticks"]) > 0:
						ny = clampi(ny, min_y + 2048, max_y - 2048)
					y = ny
					x = clampi(x + clampi(clat - x, -512, 512), clat - 2048, clat + 2048)
					u["vx_q10"] = 0; u["vy_q10"] = mv
					var span_y0: int = 0; var span_y1: int = 2048
					var cur_y2: int = int(u["yaw_bam"])
					var ty2: int = span_y0 if absi(_RtsFlowField.angle_diff_bam(span_y0, cur_y2)) <= absi(_RtsFlowField.angle_diff_bam(span_y1, cur_y2)) else span_y1
					u["yaw_bam"] = (cur_y2 + clampi(_RtsFlowField.angle_diff_bam(ty2, cur_y2), -64, 64)) & 4095
					if int(u["layer_lock_ticks"]) == 0 and (y < min_y - 3072 or y > max_y + 3072):
						u["layer_id"] = 0
						u["span_id"] = -1
						u["layer_lock_ticks"] = 8
			else:
				u["vx_q10"] = 0; u["vy_q10"] = 0
	else:
		# Layer 0 (or Air): Check 32-vox Bridge Approach Funnel & Zipper-Merge Gate for ground units
		var funnel_sp: Dictionary = {}
		var want_dir_f: int = 0
		if dom == _RtsFlowField.DOMAIN_GROUND and int(u["layer_lock_ticks"]) == 0:
			for sp in flow.platforms_q10:
				var axis_i: int = int(sp["axis"])
				var clat: int = int(sp["center_lat_q10"])
				if axis_i == 0:
					if absi(y - clat) <= 24576:
						var min_x: int = int(sp["min_x_q10"]); var max_x: int = int(sp["max_x_q10"])
						if x >= min_x - 32768 and x <= min_x + 4096 and dx > 0:
							funnel_sp = sp; want_dir_f = 1; break
						elif x <= max_x + 32768 and x >= max_x - 4096 and dx < 0:
							funnel_sp = sp; want_dir_f = -1; break
				else:
					if absi(x - clat) <= 24576:
						var min_y: int = int(sp["min_y_q10"]); var max_y: int = int(sp["max_y_q10"])
						if y >= min_y - 32768 and y <= min_y + 4096 and dy > 0:
							funnel_sp = sp; want_dir_f = 1; break
						elif y <= max_y + 32768 and y >= max_y - 4096 and dy < 0:
							funnel_sp = sp; want_dir_f = -1; break

		var sep_x: int = 0; var sep_y: int = 0
		if not funnel_sp.is_empty():
			# Smooth lateral centering into Zipper-Merge Funnel (`|lat - clat| <= 4.0` vox before L0->L1!)
			var sp_id: int = int(funnel_sp["span_idx"])
			var axis_i: int = int(funnel_sp["axis"])
			var clat: int = int(funnel_sp["center_lat_q10"])
			var lat_err: int = (clat - y) if axis_i == 0 else (clat - x)
			if axis_i == 0:
				fx = want_dir_f * 960
				fy = clampi(lat_err >> 3, -512, 512)
			else:
				fy = want_dir_f * 960
				fx = clampi(lat_err >> 3, -512, 512)
			# One-way `span_dir` reservation + 42-vox Zipper-Merge entry hold!
			var cur_sd: int = _span_dir[sp_id]
			if cur_sd != 0 and cur_sd != want_dir_f:
				hold_for_zipper = true
			else:
				# Check gap to any unit already on the span (`_span_units`) or in nearby funnel cells (`_cell_head_i16`)!
				for oj in (_span_units[sp_id] as PackedInt32Array):
					if oj == ui:
						continue
					var ou: Dictionary = units[oj]
					var d_a: int = ((int(ou["x_q10"]) - x) * want_dir_f) if axis_i == 0 else ((int(ou["y_q10"]) - y) * want_dir_f)
					if d_a > 0 and d_a < 43008:
						hold_for_zipper = true; break
				if not hold_for_zipper:
					var fgx: int = flow.world_to_cell_x(x); var fgy: int = flow.world_to_cell_y(y)
					for ny in range(maxi(0, fgy - 3), mini(flow.cd - 1, fgy + 3) + 1):
						var ro: int = ny * flow.cw
						for nx in range(maxi(0, fgx - 4), mini(flow.cw - 1, fgx + 4) + 1):
							var oj: int = _cell_head_i16[ro + nx]
							while oj >= 0:
								if oj != ui:
									var ou: Dictionary = units[oj]
									if int(ou["domain"]) == _RtsFlowField.DOMAIN_GROUND and int(ou["layer_id"]) == 0:
										if absi(((int(ou["y_q10"]) - clat) if axis_i == 0 else (int(ou["x_q10"]) - clat))) <= 20480:
											var d_a2: int = ((int(ou["x_q10"]) - x) * want_dir_f) if axis_i == 0 else ((int(ou["y_q10"]) - y) * want_dir_f)
											if (d_a2 > 0 and d_a2 < 36864) or (d_a2 == 0 and int(ou["uid"]) < int(u["uid"])):
												hold_for_zipper = true; break
								oj = _unit_next_i16[oj]
							if hold_for_zipper:
								break
						if hold_for_zipper:
							break
		else:
			# Q10-VFC O(U) 3x3 Predictive Integer TTC Right-Hand Avoidance (0 sqrt!)
			var gx: int = flow.world_to_cell_x(x); var gy: int = flow.world_to_cell_y(y)
			var r_self: int = int(u["radius_q10"])
			var vix: int = int(u["vx_q10"]); var viy: int = int(u["vy_q10"])
			for ny in range(maxi(0, gy - 1), mini(flow.cd - 1, gy + 1) + 1):
				var row_o: int = ny * flow.cw
				for nx in range(maxi(0, gx - 1), mini(flow.cw - 1, gx + 1) + 1):
					var j: int = _cell_head_i16[row_o + nx]
					while j >= 0:
						if j != ui:
							var ou: Dictionary = units[j]
							if int(ou["layer_id"]) == layer and int(ou["domain"]) == dom:
								var rx: int = int(ou["x_q10"]) - x
								var ry: int = int(ou["y_q10"]) - y
								var d2_u: int = rx * rx + ry * ry
								var min_d: int = r_self + int(ou["radius_q10"])
								if d2_u > 0 and d2_u < 2359296000: # < 48 vox
									var min_d2: int = min_d * min_d
									if d2_u < min_d2:
										var push_w: int = clampi(((min_d2 - d2_u) << 8) / maxi(1, min_d2), 32, 320)
										var inv_d: int = maxi(1, _RtsFlowField.isqrt_i64(d2_u))
										sep_x -= (rx * push_w) / inv_d
										sep_y -= (ry * push_w) / inv_d
									else:
										var rvx: int = vix - int(ou["vx_q10"])
										var rvy: int = viy - int(ou["vy_q10"])
										var rv_dot: int = rx * rvx + ry * rvy
										if rv_dot > 0:
											var vv: int = maxi(1024, rvx * rvx + rvy * rvy)
											var ttc: int = clampi((rv_dot << 10) / vv, 0, TTC_LOOK_Q10)
											var w_tan: int = (TTC_LOOK_Q10 - ttc) >> 2
											var inv_d2: int = maxi(1, _RtsFlowField.isqrt_i64(d2_u))
											# Right-hand tangential deflection (-ry, +rx) before contact!
											sep_x += (-ry * w_tan) / inv_d2
											sep_y += (rx * w_tan) / inv_d2
						j = _unit_next_i16[j]

		if not hold_for_zipper:
			var steer_x: int = fx + clampi(sep_x, -512, 512)
			var steer_y: int = fy + clampi(sep_y, -512, 512)
			var smag: int = maxi(1, _RtsFlowField.isqrt_i64(steer_x * steer_x + steer_y * steer_y))
			var step_x: int = (steer_x * spd_per_tick) / smag
			var step_y: int = (steer_y * spd_per_tick) / smag
			var cand_x: int = clampi(x + step_x, -flow.half_w_q10 + 8192, flow.half_w_q10 - 8192)
			var cand_y: int = clampi(y + step_y, -flow.half_d_q10 + 8192, flow.half_d_q10 - 8192)

			# Check L0 -> L1 bridge entry ONLY inside funnel & `|lat - clat| <= 4.0` vox (`4096` Q10)!
			var entered_bridge: bool = false
			if not funnel_sp.is_empty():
				var axis_i: int = int(funnel_sp["axis"])
				var clat: int = int(funnel_sp["center_lat_q10"])
				var lat_c: int = absi((cand_y - clat) if axis_i == 0 else (cand_x - clat))
				var in_span: bool = false
				if axis_i == 0:
					in_span = (cand_x >= int(funnel_sp["min_x_q10"]) - 2048 and cand_x <= int(funnel_sp["max_x_q10"]) + 2048)
				else:
					in_span = (cand_y >= int(funnel_sp["min_y_q10"]) - 2048 and cand_y <= int(funnel_sp["max_y_q10"]) + 2048)
				if in_span and lat_c <= 4096:
					u["layer_id"] = 1
					u["span_id"] = int(funnel_sp["span_idx"])
					u["layer_lock_ticks"] = 8
					_span_dir[int(funnel_sp["span_idx"])] = want_dir_f
					x = clampi(cand_x, int(funnel_sp["min_x_q10"]) + 2048, int(funnel_sp["max_x_q10"]) - 2048) if axis_i == 0 else clampi(cand_x, clat - 2048, clat + 2048)
					y = clampi(cand_y, clat - 2048, clat + 2048) if axis_i == 0 else clampi(cand_y, int(funnel_sp["min_y_q10"]) + 2048, int(funnel_sp["max_y_q10"]) - 2048)
					u["vx_q10"] = step_x; u["vy_q10"] = step_y
					entered_bridge = true

			if not entered_bridge:
				var cgx: int = flow.world_to_cell_x(cand_x); var cgy: int = flow.world_to_cell_y(cand_y)
				var ccidx: int = cgy * flow.cw + cgx
				var can_step: bool = true
				if dom == _RtsFlowField.DOMAIN_GROUND:
					can_step = (flow.base_cost_l0[ccidx] < _RtsFlowField.COST_BLOCKED)
				elif dom == _RtsFlowField.DOMAIN_AMPHIBIOUS:
					can_step = (flow.pier_blocked_u8[ccidx] == 0 and flow.static_obs_u8[ccidx] == 0 and (flow.brick_solid_mask_u16[ccidx] & 0x03) == 0)
				if can_step:
					x = cand_x; y = cand_y
					u["vx_q10"] = step_x; u["vy_q10"] = step_y
				else:
					# Right-hand tangent slide along obstacle boundary (zero stuck units!)
					var rx_s: int = clampi(x - (step_y >> 1), -flow.half_w_q10 + 8192, flow.half_w_q10 - 8192)
					var ry_s: int = clampi(y + (step_x >> 1), -flow.half_d_q10 + 8192, flow.half_d_q10 - 8192)
					var rc: int = flow.world_to_cell_y(ry_s) * flow.cw + flow.world_to_cell_x(rx_s)
					if dom == _RtsFlowField.DOMAIN_AMPHIBIOUS and flow.pier_blocked_u8[rc] == 0:
						x = rx_s; y = ry_s
					elif dom == _RtsFlowField.DOMAIN_GROUND and flow.base_cost_l0[rc] < _RtsFlowField.COST_BLOCKED:
						x = rx_s; y = ry_s
					u["vx_q10"] = 0; u["vy_q10"] = 0

			# Smooth integer heading rotation (`fwd = (-sin yaw, +cos yaw)` -> `atan2(-vx, vy)`)
			if step_x != 0 or step_y != 0:
				var des_yaw: int = _RtsFlowField.atan2_bam(-step_x, step_y)
				var diff_y: int = _RtsFlowField.angle_diff_bam(des_yaw, int(u["yaw_bam"]))
				u["yaw_bam"] = (int(u["yaw_bam"]) + clampi(diff_y, -96, 96)) & 4095
		else:
			u["vx_q10"] = 0; u["vy_q10"] = 0

	u["x_q10"] = x; u["y_q10"] = y
	# Authoritative Z strictly from Layer 1 deck or Layer 0 terrain/water!
	if dom == _RtsFlowField.DOMAIN_AIR:
		u["z_q10"] = maxi(flow.sample_terrain_z_q10(x, y), flow.water_level_q10) + 32768
	elif int(u["layer_id"]) == 1:
		var sp_id2: int = int(u["span_id"])
		u["z_q10"] = int(flow.platforms_q10[sp_id2]["deck_z_q10"]) if (sp_id2 >= 0 and sp_id2 < flow.platforms_q10.size()) else 24576
	else:
		var tz: int = flow.sample_terrain_z_q10(x, y)
		u["z_q10"] = maxi(tz, flow.water_level_q10) if dom == _RtsFlowField.DOMAIN_AMPHIBIOUS else tz

	u["clip"] = "walk" if (int(u["vx_q10"]) != 0 or int(u["vy_q10"]) != 0) else "idle"
	u["anim_tick"] = int(u["anim_tick"]) + 1


## Pure int64 OPRT-8 tilt spring clamping COMBINED `(slope + spring_tilt)` radially <= 88 BAM (`7.734 deg <= 7.8 deg`).
func _step_unit_oprt8_spring_q10(u: Dictionary) -> void:
	if int(u["domain"]) == _RtsFlowField.DOMAIN_AIR:
		u["tilt_pitch_bam"] = 0; u["tilt_roll_bam"] = 0
		return
	var slp: Vector2i = Vector2i.ZERO
	if int(u["layer_id"]) == 0:
		slp = flow.sample_terrain_slope_q10(int(u["x_q10"]), int(u["y_q10"]))
	# Convert rise/8vox to BAM (`atan(dh/8192) ~= dh * 652 / 8192 ~= dh >> 4`), radially clamped <= 82 BAM via ceil isqrt
	var tgt_p: int = clampi(slp.y >> 4, -4096, 4096)
	var tgt_r: int = clampi(-slp.x >> 4, -4096, 4096)
	var tmag_sq: int = tgt_p * tgt_p + tgt_r * tgt_r
	if tmag_sq > MAX_TGT_TILT_BAM_SQ:
		var tmag: int = _RtsFlowField.isqrt_i64(tmag_sq)
		if tmag * tmag < tmag_sq:
			tmag += 1
		tgt_p = (tgt_p * MAX_TGT_TILT_BAM) / tmag
		tgt_r = (tgt_r * MAX_TGT_TILT_BAM) / tmag
	var p: int = int(u["tilt_pitch_bam"]); var r: int = int(u["tilt_roll_bam"])
	var vp: int = int(u["tilt_vp_q10"]); var vr: int = int(u["tilt_vr_q10"])
	vp = (vp * 840 + ((tgt_p - p) << 10) * 180) >> 10
	vr = (vr * 840 + ((tgt_r - r) << 10) * 180) >> 10
	var dp: int = vp / 1024
	var dr: int = vr / 1024
	if dp == 0 and absi(tgt_p - p) == 1 and (tgt_p - p) * vp > 0 and absi(vp) >= 512:
		dp = tgt_p - p
	if dr == 0 and absi(tgt_r - r) == 1 and (tgt_r - r) * vr > 0 and absi(vr) >= 512:
		dr = tgt_r - r
	p += dp; r += dr
	var mag_sq: int = p * p + r * r
	if mag_sq > MAX_TILT_BAM_SQ:
		var mag: int = _RtsFlowField.isqrt_i64(mag_sq)
		if mag * mag < mag_sq:
			mag += 1
		p = (p * MAX_TILT_BAM) / mag
		r = (r * MAX_TILT_BAM) / mag
	if p == tgt_p and absi(vp) < 256:
		vp = 0
	if r == tgt_r and absi(vr) < 256:
		vr = 0
	u["tilt_pitch_bam"] = p; u["tilt_roll_bam"] = r
	u["tilt_vp_q10"] = vp; u["tilt_vr_q10"] = vr


func _spawn_projectile_q10(spec: Dictionary) -> int:
	if projectiles.size() >= MAX_PROJECTILES:
		return -1
	var pid: int = _next_proj_id
	_next_proj_id += 1
	# Strictly the 28 serialized fields in RtsCommandJournal.gd:420-448
	projectiles.append({
		"pid": pid,
		"kind": int(spec.get("kind", 0)),
		"faction": int(spec.get("faction", 0)),
		"shooter_uid": int(spec.get("shooter_uid", 0)),
		"target_uid": int(spec.get("target_uid", -1)),
		"target_layer": int(spec.get("target_layer", 0)),
		"x0_q10": int(spec.get("x0_q10", 0)),
		"y0_q10": int(spec.get("y0_q10", 0)),
		"z0_q10": int(spec.get("z0_q10", 0)),
		"tx_q10": int(spec.get("tx_q10", 0)),
		"ty_q10": int(spec.get("ty_q10", 0)),
		"tz_q10": int(spec.get("tz_q10", 0)),
		"x_q10": int(spec.get("x_q10", 0)),
		"y_q10": int(spec.get("y_q10", 0)),
		"z_q10": int(spec.get("z_q10", 0)),
		"vx_q10": int(spec.get("vx_q10", 0)),
		"vy_q10": int(spec.get("vy_q10", 0)),
		"vz_q10": int(spec.get("vz_q10", 0)),
		"speed_q10": int(spec.get("speed_q10", 0)),
		"arc_h_q10": int(spec.get("arc_h_q10", 0)),
		"turn_blend_q10": int(spec.get("turn_blend_q10", 256)),
		"t_elapsed": int(spec.get("t_elapsed", 0)),
		"t_total": maxi(1, int(spec.get("t_total", 1))),
		"ttl_ticks": int(spec.get("ttl_ticks", 0)),
		"damage_q10": int(spec.get("damage_q10", 0)),
		"splash_r_cells": int(spec.get("splash_r_cells", 0)),
		"blast_p_q10": int(spec.get("blast_p_q10", 0)),
		"crater_r_q10": int(spec.get("crater_r_q10", 0)),
	})
	return pid


func _step_projectiles_q10() -> void:
	var surviving: Array[Dictionary] = []
	for pr in projectiles:
		var kind: int = int(pr["kind"])
		var fac: int = int(pr["faction"])
		var t: int = int(pr["t_elapsed"]) + 1
		pr["t_elapsed"] = t
		var done: bool = false

		if kind == _RtsFactionDB.WEAPON_ARTILLERY:
			var t_tot: int = maxi(1, int(pr["t_total"]))
			var x0: int = int(pr["x0_q10"]); var y0: int = int(pr["y0_q10"]); var z0: int = int(pr["z0_q10"])
			var tx: int = int(pr["tx_q10"]); var ty: int = int(pr["ty_q10"]); var tz: int = int(pr["tz_q10"])
			var t_clamp: int = mini(t, t_tot)
			var t_q10: int = (t_clamp << 10) / t_tot
			var nx: int = x0 + (((tx - x0) * t_clamp) / t_tot)
			var ny: int = y0 + (((ty - y0) * t_clamp) / t_tot)
			var z_lin: int = z0 + (((tz - z0) * t_clamp) / t_tot)
			var arc_u: int = (t_q10 * (1024 - t_q10)) >> 8
			var nz: int = z_lin + ((int(pr["arc_h_q10"]) * arc_u) >> 10)
			var px: int = int(pr["x_q10"]); var py: int = int(pr["y_q10"]); var pz: int = int(pr["z_q10"])
			pr["vx_q10"] = nx - px
			pr["vy_q10"] = ny - py
			pr["vz_q10"] = nz - pz
			pr["x_q10"] = nx
			pr["y_q10"] = ny
			pr["z_q10"] = nz

			var hit: bool = false
			if t >= t_tot:
				hit = true
			elif t > 6 and t < t_tot - 1 and (t % 3) == 0:
				var c_cur: int = flow.world_to_cell_y(ny) * flow.cw + flow.world_to_cell_x(nx)
				if nz <= flow.get_cell_top_q10(c_cur):
					hit = true

			if hit:
				done = true
				var ix_q10: int = nx
				var iy_q10: int = ny
				var c_hit: int = flow.world_to_cell_y(iy_q10) * flow.cw + flow.world_to_cell_x(ix_q10)
				var hit_layer: int = 1 if (int(pr["target_layer"]) == 1 and flow.bridge_cell_lut_u16[c_hit] >= 0) else 0
				var blast_p: int = int(pr["blast_p_q10"])
				var splash_r: int = maxi(1, int(pr["splash_r_cells"]))
				if blast_p > 0:
					detonate_blast_q10(ix_q10, iy_q10, hit_layer, blast_p, splash_r, fac)
				var crater_r: int = int(pr["crater_r_q10"])
				if hit_layer == 0 and flow.bridge_cell_lut_u16[c_hit] < 0 and crater_r > 0:
					stamp_crater_q10(ix_q10, iy_q10, crater_r, 3072, 1024, fac)
				var t_uid: int = int(pr["target_uid"])
				if t_uid >= 0:
					var tgt_a: Dictionary = _find_unit_by_uid(t_uid)
					if not tgt_a.is_empty() and bool(tgt_a["alive"]) and int(tgt_a["domain"]) != _RtsFlowField.DOMAIN_AIR and int(tgt_a["layer_id"]) == hit_layer:
						var ddx: int = int(tgt_a["x_q10"]) - ix_q10
						var ddy: int = int(tgt_a["y_q10"]) - iy_q10
						var sr_q10: int = splash_r * flow.cell_q10
						if ddx * ddx + ddy * ddy <= sr_q10 * sr_q10:
							var dmg_a: int = int(pr["damage_q10"])
							if dmg_a > 0:
								var prev_hp_a: int = int(tgt_a["hp_q10"])
								var new_hp_a: int = maxi(0, prev_hp_a - dmg_a)
								tgt_a["hp_q10"] = new_hp_a
								if int(tgt_a["faction"]) != fac:
									_record_damage_dealt_q10(fac, prev_hp_a, new_hp_a)
								tgt_a["hit_flash_ticks"] = 10
								if new_hp_a <= 0:
									_kill_unit_q10(tgt_a)
			elif (t & 1) == 0:
				pending_vfx_events.append({
					"kind": "projectile_trail", "proj_kind": kind, "faction": fac,
					"x_q10": nx, "y_q10": ny, "z_q10": nz,
					"prev_x_q10": nx - int(pr["vx_q10"]), "prev_y_q10": ny - int(pr["vy_q10"]), "prev_z_q10": nz - int(pr["vz_q10"]),
				})

		elif kind == _RtsFactionDB.WEAPON_AA_HOMING:
			var ttl: int = int(pr["ttl_ticks"]) - 1
			pr["ttl_ticks"] = ttl
			var t_uid_m: int = int(pr["target_uid"])
			var tgt_m: Dictionary = _find_unit_by_uid(t_uid_m) if t_uid_m >= 0 else {}
			var tx_m: int = int(pr["tx_q10"]); var ty_m: int = int(pr["ty_q10"]); var tz_m: int = int(pr["tz_q10"])
			if not tgt_m.is_empty() and bool(tgt_m["alive"]):
				var sht_m: Dictionary = _find_unit_by_uid(int(pr["shooter_uid"]))
				var tmask_m: int = int(sht_m.get("target_domains_mask", _RtsFactionDB.DOMAIN_MASK_ALL)) if not sht_m.is_empty() else _RtsFactionDB.DOMAIN_MASK_ALL
				if (tmask_m & (1 << int(tgt_m["domain"]))) != 0:
					tx_m = int(tgt_m["x_q10"]); ty_m = int(tgt_m["y_q10"]); tz_m = int(tgt_m["z_q10"]) + 6144
					pr["tx_q10"] = tx_m; pr["ty_q10"] = ty_m; pr["tz_q10"] = tz_m
					pr["target_layer"] = int(tgt_m["layer_id"])
			var xm: int = int(pr["x_q10"]); var ym: int = int(pr["y_q10"]); var zm: int = int(pr["z_q10"])
			var dxm: int = tx_m - xm; var dym: int = ty_m - ym; var dzm: int = tz_m - zm
			var d_pre: int = _RtsFlowField.isqrt_i64(dxm * dxm + dym * dym + dzm * dzm)
			if d_pre <= 10240:
				done = true
				_detonate_homing_q10(pr, xm, ym, zm, tgt_m)
			elif ttl <= 0:
				done = true
			else:
				var spd_m: int = maxi(256, int(pr["speed_q10"]))
				var d_div: int = maxi(1, d_pre)
				var dvx: int = (dxm * spd_m) / d_div
				var dvy: int = (dym * spd_m) / d_div
				var dvz: int = (dzm * spd_m) / d_div
				var blend: int = clampi(int(pr["turn_blend_q10"]), 64, 512)
				var inv_b: int = 1024 - blend
				var vx_cur: int = int(pr["vx_q10"])
				var vy_cur: int = int(pr["vy_q10"])
				var vz_cur: int = int(pr["vz_q10"])
				var bvx: int = vx_cur * inv_b + dvx * blend
				var bvy: int = vy_cur * inv_b + dvy * blend
				var bvz: int = vz_cur * inv_b + dvz * blend
				var dot_vd: int = vx_cur * dvx + vy_cur * dvy + vz_cur * dvz
				var cx_vd: int = vy_cur * dvz - vz_cur * dvy
				var cy_vd: int = vz_cur * dvx - vx_cur * dvz
				var cz_vd: int = vx_cur * dvy - vy_cur * dvx
				if (bvx == 0 and bvy == 0 and bvz == 0) or (dot_vd < 0 and cx_vd == 0 and cy_vd == 0 and cz_vd == 0):
					if dvx != 0 or dvy != 0:
						bvx += (-dvy) * blend
						bvy += dvx * blend
					else:
						bvx += spd_m * blend # orthogonal lateral turn on pure vertical reversal (dx=dy=0)
				while absi(bvx) > 1048576 or absi(bvy) > 1048576 or absi(bvz) > 1048576:
					bvx >>= 1
					bvy >>= 1
					bvz >>= 1
				var nmag: int = maxi(1, _RtsFlowField.isqrt_i64(bvx * bvx + bvy * bvy + bvz * bvz))
				var nvx: int = (bvx * spd_m) / nmag
				var nvy: int = (bvy * spd_m) / nmag
				var nvz: int = (bvz * spd_m) / nmag
				var nxm: int = xm + nvx; var nym: int = ym + nvy; var nzm: int = zm + nvz
				pr["vx_q10"] = nvx; pr["vy_q10"] = nvy; pr["vz_q10"] = nvz
				pr["x_q10"] = nxm; pr["y_q10"] = nym; pr["z_q10"] = nzm
				var dx2: int = tx_m - nxm; var dy2: int = ty_m - nym; var dz2: int = tz_m - nzm
				if _RtsFlowField.isqrt_i64(dx2 * dx2 + dy2 * dy2 + dz2 * dz2) <= 10240:
					done = true
					_detonate_homing_q10(pr, nxm, nym, nzm, tgt_m)
				elif (t & 1) == 0:
					pending_vfx_events.append({
						"kind": "projectile_trail", "proj_kind": kind, "faction": fac,
						"x_q10": nxm, "y_q10": nym, "z_q10": nzm,
						"prev_x_q10": nxm - nvx, "prev_y_q10": nym - nvy, "prev_z_q10": nzm - nvz,
					})
		else:
			done = true

		if not done:
			surviving.append(pr)
	projectiles = surviving


func _detonate_homing_q10(pr: Dictionary, ix_q10: int, iy_q10: int, iz_q10: int, tgt_m: Dictionary) -> void:
	var fac: int = int(pr["faction"])
	if not tgt_m.is_empty() and bool(tgt_m["alive"]):
		var dmg_m: int = int(pr["damage_q10"])
		if dmg_m > 0:
			var prev_hp_m: int = int(tgt_m["hp_q10"])
			var new_hp_m: int = maxi(0, prev_hp_m - dmg_m)
			tgt_m["hp_q10"] = new_hp_m
			if int(tgt_m["faction"]) != fac:
				_record_damage_dealt_q10(fac, prev_hp_m, new_hp_m)
			tgt_m["hit_flash_ticks"] = 8
			pending_audio_events.append({"kind": "hit", "faction": int(tgt_m["faction"]), "x_q10": int(tgt_m["x_q10"]), "y_q10": int(tgt_m["y_q10"])})
			if new_hp_m <= 0:
				_kill_unit_q10(tgt_m)
	pending_vfx_events.append({
		"kind": "shockwave", "x_q10": ix_q10, "y_q10": iy_q10, "z_q10": iz_q10,
		"radius_q10": 14336, "faction": fac,
	})


func _try_fire_unit_q10(u: Dictionary) -> bool:
	var my_f: int = int(u["faction"])
	if bool(u.get("requires_power", false)) and is_faction_low_power(my_f):
		return false
	if int(u.get("emp_stun_ticks", 0)) > 0:
		return false
	var ux: int = int(u["x_q10"]); var uy: int = int(u["y_q10"]); var uz: int = int(u["z_q10"])
	var rr: int = int(u["range_r_q10"])
	var rr2: int = rr * rr
	var min_r: int = int(u.get("min_range_q10", 0))
	var min_r2: int = min_r * min_r
	var wtype: int = int(u.get("weapon_type", _RtsFactionDB.WEAPON_DIRECT))
	var exempt_det: bool = (wtype == _RtsFactionDB.WEAPON_ARTILLERY or wtype == _RtsFactionDB.WEAPON_AA_HOMING)
	var tgt_mask: int = int(u.get("target_domains_mask", _RtsFactionDB.DOMAIN_MASK_ALL))
	var best_tgt: Dictionary = {}
	var best_score: int = 2147483647
	var ux_c: int = flow.world_to_cell_x(ux); var uy_c: int = flow.world_to_cell_y(uy)
	var r_cells: int = clampi(rr / flow.cell_q10 + 1, 2, 24)
	var is_air: bool = int(u["domain"]) == _RtsFlowField.DOMAIN_AIR

	# Scan enemies strictly via O(1) Intrusive Spatial Hash `_cell_head_i16` over `[ux_c - r_cells .. ux_c + r_cells]`!
	var y_lo: int = maxi(0, uy_c - r_cells); var y_hi: int = mini(flow.cd - 1, uy_c + r_cells)
	var x_lo: int = maxi(0, ux_c - r_cells); var x_hi: int = mini(flow.cw - 1, ux_c + r_cells)
	for ny in range(y_lo, y_hi + 1):
		var ro: int = ny * flow.cw
		for nx in range(x_lo, x_hi + 1):
			var j: int = _cell_head_i16[ro + nx]
			while j >= 0:
				var ou: Dictionary = units[j]
				if int(ou["faction"]) != my_f and bool(ou["alive"]):
					var o_dom_bit: int = 1 << int(ou["domain"])
					if (tgt_mask & o_dom_bit) != 0:
						var ocidx: int = ro + nx
						if flow.is_cell_visible_q10(my_f, ocidx):
							var dx: int = int(ou["x_q10"]) - ux; var dy: int = int(ou["y_q10"]) - uy
							var d2: int = dx * dx + dy * dy
							if d2 >= min_r2 and d2 <= rr2:
								var det_ok: bool = exempt_det
								if not det_ok:
									var det_r: int = eval_vsc_air_detect_radius_q10(int(u["uid"]), ocidx, int(ou["layer_id"])) if is_air else eval_vsc_detect_radius_q10(int(u["uid"]), ocidx, int(ou["layer_id"]))
									det_ok = (d2 <= det_r * det_r)
								if det_ok:
									var conf_known: int = (flow.faction_intel_u16[my_f][flow.flat_node_idx(int(ou["layer_id"]), ocidx)] >> 4) & 15
									var score: int = (d2 >> 10) - conf_known * 512
									if score < best_score:
										best_score = score
										best_tgt = ou
				j = _unit_next_i16[j]

	if best_tgt.is_empty():
		return false

	var overcharged: bool = int(u.get("overcharge_ticks", 0)) > 0
	var sup_mul: int = 1024 + ((int(u["suppression_q10"]) * 410) >> 10)
	var reload_v: int = maxi(10, (int(u["reload_base_ticks"]) * sup_mul) >> 10)
	if overcharged:
		reload_v = maxi(8, (reload_v * 819) >> 10)
	var rig_d: Dictionary = faction_db.get_part_rig(str(u["asset_id"]))

	if wtype == _RtsFactionDB.WEAPON_ARTILLERY:
		if projectiles.size() >= MAX_PROJECTILES:
			return false
		var tx_p: int = int(best_tgt["x_q10"])
		var ty_p: int = int(best_tgt["y_q10"])
		var tz_p: int = int(best_tgt["z_q10"])
		var dx_p: int = tx_p - ux; var dy_p: int = ty_p - uy
		var dist_q10: int = _RtsFlowField.isqrt_i64(dx_p * dx_p + dy_p * dy_p)
		var sp_w: Dictionary = faction_db.get_spec_by_id(get_faction_archetype(my_f), str(u.get("spec_id", u["asset_id"])))
		var step_q10: int = maxi(256, maxi(1024, int(sp_w.get("proj_speed_q10", 98304))) / 60)
		var t_total: int = clampi(dist_q10 / step_q10, 12, 240)
		var arc_max: int = int(sp_w.get("arc_h_q10", 65536))
		var arc_min: int = int(sp_w.get("arc_min_q10", 24576))
		var arc_h: int = clampi((arc_max * dist_q10) / maxi(1024, rr), arc_min, arc_max)
		var base_dmg_a: int = int(u["damage_q10"])
		if overcharged:
			base_dmg_a = (base_dmg_a * 1280) >> 10
		var z0_p: int = uz + 8192
		_spawn_projectile_q10({
			"kind": _RtsFactionDB.WEAPON_ARTILLERY,
			"faction": my_f,
			"shooter_uid": int(u["uid"]),
			"target_uid": int(best_tgt["uid"]),
			"target_layer": int(best_tgt["layer_id"]),
			"x0_q10": ux, "y0_q10": uy, "z0_q10": z0_p,
			"tx_q10": tx_p, "ty_q10": ty_p, "tz_q10": tz_p,
			"x_q10": ux, "y_q10": uy, "z_q10": z0_p,
			"vx_q10": dx_p / t_total, "vy_q10": dy_p / t_total, "vz_q10": (tz_p - z0_p) / t_total,
			"speed_q10": step_q10,
			"arc_h_q10": arc_h,
			"turn_blend_q10": 256,
			"t_elapsed": 0,
			"t_total": t_total,
			"ttl_ticks": t_total + 30,
			"damage_q10": base_dmg_a,
			"splash_r_cells": int(sp_w.get("splash_r_cells", 4)),
			"blast_p_q10": int(sp_w.get("blast_p_q10", 163840)),
			"crater_r_q10": int(sp_w.get("crater_r_q10", 12288)),
		})
		u["reveal_ticks"] = 90
		u["reload_ticks"] = reload_v
		u["turret_bam"] = _RtsFlowField.atan2_bam(-(tx_p - ux), ty_p - uy)
		var snap_a: Dictionary = _unit_to_batch_entity(u, true)
		pending_vfx_events.append({
			"kind": "fire", "faction": my_f, "shooter_snapshot": snap_a,
			"socket_id": str(rig_d.get("muzzle_socket", "muzzle_0")),
			"end_x_q10": ux + (dx_p >> 3), "end_y_q10": uy + (dy_p >> 3), "end_z_q10": z0_p + 12288,
		})
		pending_audio_events.append({"kind": "artillery", "faction": my_f, "x_q10": ux, "y_q10": uy})
		return true

	if wtype == _RtsFactionDB.WEAPON_AA_HOMING:
		if projectiles.size() >= MAX_PROJECTILES:
			return false
		var tx_m: int = int(best_tgt["x_q10"])
		var ty_m: int = int(best_tgt["y_q10"])
		var tz_m: int = int(best_tgt["z_q10"]) + 6144
		var z0_m: int = uz + 8192
		var dx_m: int = tx_m - ux; var dy_m: int = ty_m - uy; var dz_m: int = tz_m - z0_m
		var d_m: int = maxi(1, _RtsFlowField.isqrt_i64(dx_m * dx_m + dy_m * dy_m + dz_m * dz_m))
		var sp_m: Dictionary = faction_db.get_spec_by_id(get_faction_archetype(my_f), str(u.get("spec_id", u["asset_id"])))
		var step_m: int = maxi(256, maxi(1024, int(sp_m.get("proj_speed_q10", 147456))) / 60)
		var base_dmg_m: int = int(u["damage_q10"])
		if overcharged:
			base_dmg_m = (base_dmg_m * 1280) >> 10
		_spawn_projectile_q10({
			"kind": _RtsFactionDB.WEAPON_AA_HOMING,
			"faction": my_f,
			"shooter_uid": int(u["uid"]),
			"target_uid": int(best_tgt["uid"]),
			"target_layer": int(best_tgt["layer_id"]),
			"x0_q10": ux, "y0_q10": uy, "z0_q10": z0_m,
			"tx_q10": tx_m, "ty_q10": ty_m, "tz_q10": tz_m,
			"x_q10": ux, "y_q10": uy, "z_q10": z0_m,
			"vx_q10": (dx_m * step_m) / d_m, "vy_q10": (dy_m * step_m) / d_m, "vz_q10": (dz_m * step_m) / d_m,
			"speed_q10": step_m,
			"arc_h_q10": 0,
			"turn_blend_q10": clampi(int(sp_m.get("turn_blend_q10", 260)), 64, 512),
			"t_elapsed": 0,
			"t_total": clampi(d_m / step_m + 30, 30, 180),
			"ttl_ticks": 180,
			"damage_q10": base_dmg_m,
			"splash_r_cells": int(sp_m.get("splash_r_cells", 0)),
			"blast_p_q10": int(sp_m.get("blast_p_q10", 0)),
			"crater_r_q10": 0,
		})
		u["reveal_ticks"] = 90
		u["reload_ticks"] = reload_v
		u["turret_bam"] = _RtsFlowField.atan2_bam(-(tx_m - ux), ty_m - uy)
		var snap_m: Dictionary = _unit_to_batch_entity(u, true)
		pending_vfx_events.append({
			"kind": "fire", "faction": my_f, "shooter_snapshot": snap_m,
			"socket_id": str(rig_d.get("muzzle_socket", "muzzle_0")),
			"end_x_q10": ux + (dx_m >> 3), "end_y_q10": uy + (dy_m >> 3), "end_z_q10": z0_m + (dz_m >> 3),
		})
		pending_audio_events.append({"kind": "missile", "faction": my_f, "x_q10": ux, "y_q10": uy})
		return true

	# Unified K<=12 exact dual-slab DDA trigger-pull confirmation & impact clipping!
	var los: Dictionary = flow.trace_los_q10(
		ux, uy, uz + 8192, int(u["layer_id"]),
		int(best_tgt["x_q10"]), int(best_tgt["y_q10"]), int(best_tgt["z_q10"]) + 6144, int(best_tgt["layer_id"])
	)
	if bool(los["blocked"]):
		return false

	var base_d: int = int(u["damage_q10"])
	if overcharged:
		base_d = (base_d * 1280) >> 10
	var dmg: int = eval_air_strike_damage_q10(int(u["uid"]), int(best_tgt["uid"]), base_d) if is_air else compute_direct_damage_q10(int(u["uid"]), int(best_tgt["uid"]), base_d)
	if dmg > 0 and int(best_tgt.get("smoke_ticks", 0)) > 0:
		dmg = (dmg * 665) >> 10
	if dmg > 0:
		var prev_hp_d: int = int(best_tgt["hp_q10"])
		var new_hp_d: int = maxi(0, prev_hp_d - dmg)
		best_tgt["hp_q10"] = new_hp_d
		_record_damage_dealt_q10(my_f, prev_hp_d, new_hp_d)
		best_tgt["hit_flash_ticks"] = 8
		pending_audio_events.append({
			"kind": "hit",
			"faction": int(best_tgt["faction"]),
			"x_q10": int(best_tgt["x_q10"]),
			"y_q10": int(best_tgt["y_q10"]),
		})
		if new_hp_d <= 0:
			_kill_unit_q10(best_tgt)

	# First-shot muzzle flash reveals ambusher for 90 ticks (1.5 s) & reloads with suppression penalty (+40% max)!
	u["reveal_ticks"] = 90
	u["reload_ticks"] = reload_v
	u["turret_bam"] = _RtsFlowField.atan2_bam(-(int(best_tgt["x_q10"]) - ux), int(best_tgt["y_q10"]) - uy)
	var fire_clip: String = str(rig_d.get("fire_clip", ""))
	if not fire_clip.is_empty():
		u["clip"] = fire_clip

	# Freeze FULL fire snapshot (`frame_idx`, `shadow_frame_idx`, `part_poses`, recoil=0) one-way to _process()!
	var snap: Dictionary = _unit_to_batch_entity(u, true)
	pending_vfx_events.append({
		"kind": "fire",
		"faction": my_f,
		"shooter_snapshot": snap,
		"socket_id": str(rig_d.get("muzzle_socket", "muzzle_0")),
		"end_x_q10": int(los["hit_x_q10"]),
		"end_y_q10": int(los["hit_y_q10"]),
		"end_z_q10": int(los["hit_z_q10"]),
	})
	var fire_kind: String = str(rig_d.get("fire_audio_kind", "fire"))
	pending_audio_events.append({
		"kind": fire_kind,
		"faction": my_f,
		"x_q10": ux,
		"y_q10": uy,
	})
	return true


func _step_factory_production_q10(u: Dictionary) -> void:
	if str(u.get("role", "factory")) != "factory":
		return
	var bq: Array = u.get("build_queue", [])
	if bq.is_empty():
		u["build_progress_ticks"] = 0
		return
	var fac: int = int(u["faction"])
	var arch: String = get_faction_archetype(fac)
	var sid_q: String = str(bq[0])
	var found_spec: Dictionary = faction_db.get_spec_by_id(arch, sid_q)
	var req_ticks: int = maxi(1, int(found_spec.get("build_ticks", 120)))
	# Pure-int64 low_power cadence: +2 normal vs +1 low_power against req_ticks * 2 (exact 50% speed, 0 float!)
	var step_inc: int = 1 if is_faction_low_power(fac) else 2
	var prog: int = int(u.get("build_progress_ticks", 0)) + step_inc
	if prog < req_ticks * 2:
		u["build_progress_ticks"] = prog
		return

	u["build_progress_ticks"] = 0
	bq.remove_at(0)
	var fx: int = int(u["x_q10"]); var fy: int = int(u["y_q10"])
	var sx: int = fx + (57344 if fac == 0 else (-57344 if fac == 1 else 0))
	var sy: int = fy + (57344 if fac == 2 else 0)
	var dom: int = int(found_spec.get("domain", _RtsFlowField.DOMAIN_GROUND))
	if dom != _RtsFlowField.DOMAIN_AIR:
		var pref_dx: int = sx - fx
		var pref_dy: int = sy - fy
		var offsets := [[pref_dx, pref_dy], [57344, 0], [-57344, 0], [0, 57344], [0, -57344], [57344, 57344], [-57344, -57344], [57344, -57344], [-57344, 57344]]
		for off in offsets:
			var cx: int = clampi(fx + int(off[0]), -flow.half_w_q10 + 16384, flow.half_w_q10 - 16384)
			var cy: int = clampi(fy + int(off[1]), -flow.half_d_q10 + 16384, flow.half_d_q10 - 16384)
			var cidx: int = flow.world_to_cell_y(cy) * flow.cw + flow.world_to_cell_x(cx)
			if dom == _RtsFlowField.DOMAIN_AMPHIBIOUS:
				if flow.pier_blocked_u8[cidx] == 0 and flow.static_obs_u8[cidx] == 0 and (flow.brick_solid_mask_u16[cidx] & 0x03) == 0:
					sx = cx; sy = cy; break
			elif flow.base_cost_l0[cidx] < _RtsFlowField.COST_BLOCKED:
				sx = cx; sy = cy; break

	var rx: int = int(u.get("rally_x_q10", sx))
	var ry: int = int(u.get("rally_y_q10", sy))
	var sp_d: Dictionary = found_spec.duplicate(false) if not found_spec.is_empty() else {"asset_id": sid_q, "spec_id": sid_q}
	var new_uid: int = spawn_from_spec_q10(sp_d, fac, sx, sy, {
		"tx_q10": rx,
		"ty_q10": ry,
		"order_type": ORDER_MOVE if (rx != sx or ry != sy) else ORDER_NONE,
		"order_tx_q10": rx,
		"order_ty_q10": ry,
		"yaw_bam": 0 if fac == 0 else (2048 if fac == 1 else 512),
	})
	if new_uid >= 0:
		pending_audio_events.append({"kind": "build", "faction": fac, "x_q10": sx, "y_q10": sy})


func _step_unit_orders_q10(u: Dictionary) -> void:
	var ord_t: int = int(u.get("order_type", ORDER_NONE))
	if ord_t == ORDER_NONE:
		return
	var ux: int = int(u["x_q10"]); var uy: int = int(u["y_q10"])

	if ord_t == ORDER_PATROL:
		var tx: int = int(u["tx_q10"]); var ty: int = int(u["ty_q10"])
		var dx: int = tx - ux; var dy: int = ty - uy
		if dx * dx + dy * dy <= 16777216:
			var leg: int = 1 - int(u.get("patrol_leg", 0))
			u["patrol_leg"] = leg
			u["tx_q10"] = int(u["patrol_bx_q10"]) if leg == 0 else int(u["patrol_ax_q10"])
			u["ty_q10"] = int(u["patrol_by_q10"]) if leg == 0 else int(u["patrol_ay_q10"])
			u["settle_ticks"] = 0
		return

	if ord_t == ORDER_ATTACK_MOVE:
		var otx: int = int(u.get("order_tx_q10", u["tx_q10"]))
		var oty: int = int(u.get("order_ty_q10", u["ty_q10"]))
		var rr: int = int(u["range_r_q10"])
		var vr: int = int(u["vision_r_q10"])
		if rr > 0 and not bool(u.get("hold_fire", false)) and ((sim_tick + int(u["uid"])) & 3) == 0:
			var my_f: int = int(u["faction"])
			var scan_r: int = maxi(vr, rr)
			var scan_r2: int = scan_r * scan_r
			var min_r: int = int(u.get("min_range_q10", 0))
			var min_r2: int = min_r * min_r
			var tgt_mask: int = int(u.get("target_domains_mask", _RtsFactionDB.DOMAIN_MASK_ALL))
			var best_ex: int = 0; var best_ey: int = 0; var best_d2: int = scan_r2 + 1
			for eu in units:
				if not bool(eu["alive"]) or int(eu["faction"]) == my_f:
					continue
				if (tgt_mask & (1 << int(eu["domain"]))) == 0:
					continue
				var ecidx: int = flow.world_to_cell_y(int(eu["y_q10"])) * flow.cw + flow.world_to_cell_x(int(eu["x_q10"]))
				if not flow.is_cell_visible_q10(my_f, ecidx):
					continue
				var dx: int = int(eu["x_q10"]) - ux; var dy: int = int(eu["y_q10"]) - uy
				var d2: int = dx * dx + dy * dy
				if d2 < min_r2:
					continue
				if d2 < best_d2:
					best_d2 = d2; best_ex = int(eu["x_q10"]); best_ey = int(eu["y_q10"])
			if best_d2 <= scan_r2:
				if best_d2 <= rr * rr:
					u["tx_q10"] = ux; u["ty_q10"] = uy
				else:
					u["tx_q10"] = best_ex; u["ty_q10"] = best_ey
				u["settle_ticks"] = 0
				return
			u["tx_q10"] = otx; u["ty_q10"] = oty
		return

	if ord_t == ORDER_HARVEST:
		var fac: int = int(u["faction"])
		var cargo: int = int(u.get("cargo_i64", 0))
		var nid: int = int(u.get("harvest_target_id", -1))
		var rn: Dictionary = _find_resource_node(nid)
		if cargo < MAX_CARGO_I64 and not rn.is_empty() and int(rn.get("remaining_i64", 0)) > 0:
			var nx: int = int(rn["x_q10"]); var ny: int = int(rn["y_q10"])
			u["tx_q10"] = nx; u["ty_q10"] = ny
			var dx: int = nx - ux; var dy: int = ny - uy
			if dx * dx + dy * dy <= 603979776: # <= 24 vox (24576^2)
				if (sim_tick & 1) == 0:
					var take: int = mini(int(rn.get("rate_i64", 5)), mini(int(rn["remaining_i64"]), MAX_CARGO_I64 - cargo))
					if take > 0:
						rn["remaining_i64"] = int(rn["remaining_i64"]) - take
						u["cargo_i64"] = cargo + take
		elif cargo > 0:
			# Return to nearest alive friendly factory
			var best_fac: Dictionary = {}
			var best_fd2: int = 9223372036854775807
			for fu in units:
				if bool(fu["alive"]) and bool(fu["is_static_building"]) and int(fu["faction"]) == fac:
					var dx: int = int(fu["x_q10"]) - ux; var dy: int = int(fu["y_q10"]) - uy
					var d2: int = dx * dx + dy * dy
					if d2 < best_fd2:
						best_fd2 = d2; best_fac = fu
			if not best_fac.is_empty():
				u["tx_q10"] = int(best_fac["x_q10"]); u["ty_q10"] = int(best_fac["y_q10"])
				if best_fd2 <= 4849664000: # <= ~68 vox from factory center
					credits_i64[fac] = _sat_add_i64(int(credits_i64[fac]), cargo)
					harvest_income_total_i64[fac] = _sat_add_i64(int(harvest_income_total_i64[fac]), cargo)
					u["cargo_i64"] = 0
					if rn.is_empty() or int(rn.get("remaining_i64", 0)) <= 0:
						var next_id: int = -1
						for cand_n in resource_nodes:
							if int(cand_n.get("remaining_i64", 0)) > 0:
								next_id = int(cand_n["id"])
								break
						if next_id >= 0:
							u["harvest_target_id"] = next_id
						else:
							u["order_type"] = ORDER_NONE
		else:
			u["order_type"] = ORDER_NONE


func _kill_unit_q10(u: Dictionary) -> void:
	u["alive"] = false
	u["selected"] = false
	u["vx_q10"] = 0; u["vy_q10"] = 0
	var x: int = int(u["x_q10"]); var y: int = int(u["y_q10"])
	if bool(u["is_static_building"]):
		var fp_half: int = int(u.get("footprint_half_q10", 40960))
		var is_tur: bool = str(u.get("role", "")) == "turret"
		flow.remove_rect_obstacle_q10(x, y, fp_half, fp_half, not is_tur, is_tur)
		var x0: int = x - fp_half; var x1: int = x + fp_half
		var y0: int = y - fp_half; var y1: int = y + fp_half
		for ou in units:
			if not bool(ou["alive"]) or not bool(ou["is_static_building"]):
				continue
			var oh: int = int(ou.get("footprint_half_q10", 40960))
			var ox: int = int(ou["x_q10"]); var oy: int = int(ou["y_q10"])
			if (ox + oh) < x0 or (ox - oh) > x1 or (oy + oh) < y0 or (oy - oh) > y1:
				continue
			if str(ou.get("role", "")) == "turret":
				flow.add_rect_obstacle_q10(ox, oy, oh, oh, false, 0)
			else:
				flow.add_rect_obstacle_q10(ox, oy, oh, oh, true, 0x01FF)
		recompute_faction_power_and_tech_q10(int(u["faction"]))
		return
	var lost_f: int = int(u["faction"])
	if lost_f >= 0 and lost_f < units_lost_by_faction.size():
		units_lost_by_faction[lost_f] += 1
	if int(u["domain"]) == _RtsFlowField.DOMAIN_GROUND and int(u["layer_id"]) == 0:
		var rig_d: Dictionary = faction_db.get_part_rig(str(u["asset_id"]))
		var cr_r: int = int(rig_d.get("death_crater_r_q10", 0))
		if cr_r > 0:
			var cr_d: int = int(rig_d.get("death_crater_depth_q10", 4096))
			stamp_crater_q10(x, y, cr_r, cr_d, 1536, int(u["faction"]))
			flow.add_circle_obstacle_q10(x, y, cr_r >> 1)
			var wpart: String = str(rig_d.get("wreck_part_id", ""))
			if not wpart.is_empty():
				pending_env_events.append({
					"kind": "tank_wreck", "id": str(u["id"]), "asset_id": str(u["asset_id"]),
					"part_id": wpart,
					"x_q10": x, "y_q10": y, "z_q10": int(u["z_q10"]), "faction": int(u["faction"]),
				})


# ==================== DETERMINISTIC LOCKSTEP HASH & RENDER EXPORT ====================
func compute_sim_lockstep_hash() -> int:
	var h: int = 1469598103934665603 & 0x3FFFFFFFFFFFFFFF
	h = _RtsFlowField.fnv1a_step(h, sim_tick)
	h = _RtsFlowField.fnv1a_step(h, flow._nav_ver)
	h = _RtsFlowField.fnv1a_step(h, _next_uid)
	h = _RtsFlowField.fnv1a_step(h, _next_proj_id)
	h = _RtsFlowField.fnv1a_step(h, num_factions)
	h = _RtsFlowField.fnv1a_step(h, rng_state_u64)
	for f in range(num_factions):
		h = _RtsFlowField.fnv1a_step(h, int(credits_i64[f]))
		h = _RtsFlowField.fnv1a_step(h, int(harvest_income_total_i64[f]))
		h = _RtsFlowField.fnv1a_step(h, int(power_gen_i64[f]))
		h = _RtsFlowField.fnv1a_step(h, int(power_drain_i64[f]))
		h = _RtsFlowField.fnv1a_step(h, int(low_power_u8[f]))
		h = _RtsFlowField.fnv1a_step(h, int(tech_tier[f]))
	for rn in resource_nodes:
		h = _RtsFlowField.fnv1a_step(h, int(rn["id"]))
		h = _RtsFlowField.fnv1a_step(h, int(rn["remaining_i64"]))
	for u in units:
		h = _RtsFlowField.fnv1a_step(h, int(u["uid"]))
		h = _RtsFlowField.fnv1a_step(h, 1 if bool(u["alive"]) else 0)
		h = _RtsFlowField.fnv1a_step(h, int(u["x_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["y_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["z_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["vx_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["vy_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["tx_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["ty_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["layer_id"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["span_id"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["hp_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["yaw_bam"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["turret_bam"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["tilt_pitch_bam"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["tilt_roll_bam"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["tilt_vp_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["tilt_vr_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["reload_ticks"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["suppression_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["reveal_ticks"]))
		h = _RtsFlowField.fnv1a_step(h, int(u["anim_tick"]))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("order_type", 0)))
		h = _RtsFlowField.fnv1a_step(h, 1 if bool(u.get("hold_fire", false)) else 0)
		h = _RtsFlowField.fnv1a_step(h, int(u.get("build_progress_ticks", 0)))
		var bq: Array = u.get("build_queue", []) as Array
		h = _RtsFlowField.fnv1a_step(h, bq.size())
		for bq_item in bq:
			var bq_bytes: PackedByteArray = str(bq_item).to_utf8_buffer()
			h = _RtsFlowField.fnv1a_step(h, bq_bytes.size())
			for bi in range(bq_bytes.size()):
				h = _RtsFlowField.fnv1a_step(h, int(bq_bytes[bi]))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("cargo_i64", 0)))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("harvest_target_id", -1)))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("ability_cd_ticks", 0)))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("emp_stun_ticks", 0)))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("overcharge_ticks", 0)))
		h = _RtsFlowField.fnv1a_step(h, int(u.get("smoke_ticks", 0)))
	h = _RtsFlowField.fnv1a_step(h, projectiles.size())
	for pr in projectiles:
		h = _RtsFlowField.fnv1a_step(h, int(pr["pid"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["kind"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["faction"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["shooter_uid"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["target_uid"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["target_layer"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["x0_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["y0_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["z0_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["tx_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["ty_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["tz_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["x_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["y_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["z_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["vx_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["vy_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["vz_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["speed_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["arc_h_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["turn_blend_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["t_elapsed"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["t_total"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["ttl_ticks"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["damage_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["splash_r_cells"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["blast_p_q10"]))
		h = _RtsFlowField.fnv1a_step(h, int(pr["crater_r_q10"]))
	# Fold `shadow_mask_u8`, `brick_solid_mask_u16`, `vert_h_q10`, & blast/sector state deterministically
	for i in range(0, flow.shadow_mask_u8.size(), 16):
		h = _RtsFlowField.fnv1a_step(h, int(flow.shadow_mask_u8[i]))
	for i in range(0, flow.brick_solid_mask_u16.size(), 16):
		h = _RtsFlowField.fnv1a_step(h, int(flow.brick_solid_mask_u16[i]))
	for i in range(0, flow.vert_h_q10.size(), 16):
		h = _RtsFlowField.fnv1a_step(h, int(flow.vert_h_q10[i]))
	h = _RtsFlowField.fnv1a_step(h, flow.active_blast_count)
	h = _RtsFlowField.fnv1a_step(h, flow.touched_blast_nodes.size())
	h = _RtsFlowField.fnv1a_step(h, flow.dirty_sector_mask_u64)
	h = _RtsFlowField.fnv1a_step(h, flow._sector_rr_cursor)
	return h


func _resolve_unit_clip_frames(u: Dictionary) -> Vector2i:
	ensure_faction_db()
	var aid: String = str(u["asset_id"])
	var tbl: Dictionary = faction_db.get_clip_table(aid)
	if tbl.is_empty():
		return Vector2i(0, 0)
	var cname: String = str(u.get("clip", "idle"))
	if not tbl.has(cname):
		cname = str(tbl.keys()[0])
	var cinfo: Dictionary = tbl[cname]
	var start: int = int(cinfo["start"])
	var cnt: int = int(cinfo["count"])
	var tpf: int = maxi(1, int(cinfo["ticks_per_frame"]))
	var stride: int = maxi(1, int(cinfo["shadow_stride"]))
	var step: int = int(u["anim_tick"]) / tpf
	var local_i: int = (step % cnt) if bool(cinfo["loop"]) else mini(cnt - 1, step)
	var shd_local: int = (local_i / stride) * stride
	return Vector2i(start + local_i, start + shd_local)


func _unit_to_batch_entity(u: Dictionary, is_fire_snapshot: bool = false) -> Dictionary:
	ensure_faction_db()
	var inv_q10: float = 1.0 / float(Q10)
	var fac: int = int(u["faction"])
	var is_ally: bool = fac == 0
	var team_col: Color = faction_db.get_faction_color(get_faction_archetype(fac), fac)
	var yaw_rad: float = float(int(u["yaw_bam"])) * (TAU / 4096.0)
	var tp_bam: int = int(u["tilt_pitch_bam"])
	var tr_bam: int = int(u["tilt_roll_bam"])
	var t_sq_bam: int = tp_bam * tp_bam + tr_bam * tr_bam
	if t_sq_bam > MAX_TILT_BAM_SQ:
		var t_mag_bam: int = _RtsFlowField.isqrt_i64(t_sq_bam)
		if t_mag_bam * t_mag_bam < t_sq_bam:
			t_mag_bam += 1
		tp_bam = (tp_bam * MAX_TILT_BAM) / t_mag_bam
		tr_bam = (tr_bam * MAX_TILT_BAM) / t_mag_bam
	var pitch_rad: float = float(tp_bam) * (TAU / 4096.0)
	var roll_rad: float = float(tr_bam) * (TAU / 4096.0)
	var q_yaw := Quaternion(Vector3(0.0, 0.0, 1.0), yaw_rad)
	var tilt_mag: float = sqrt(pitch_rad * pitch_rad + roll_rad * roll_rad)
	var q_tilt: Quaternion = Quaternion(Vector3(pitch_rad / tilt_mag, roll_rad / tilt_mag, 0.0), tilt_mag) if tilt_mag >= 1e-7 else Quaternion.IDENTITY
	var q_world: Quaternion = (q_yaw * q_tilt).normalized()
	var aid: String = str(u["asset_id"])
	var ent := {
		"id": str(u["id"]),
		"asset_id": aid,
		"pos_vs": Vector3(float(int(u["x_q10"])) * inv_q10, float(int(u["y_q10"])) * inv_q10, float(int(u["z_q10"])) * inv_q10),
		"quat_vs": q_world,
		"use_team": true,
		"team_color": team_col,
		"selected": bool(u["selected"]),
		"is_static_building": bool(u["is_static_building"]) and str(u.get("role", "")) != "turret",
		"caster_layer": int(u["caster_layer"]),
		"fow_team": "friendly" if is_ally else "enemy",
		"damage_level": clampf(1.0 - float(int(u["hp_q10"])) / maxf(1.0, float(int(u["max_hp_q10"]))), 0.0, 1.0),
		"hit_flash": clampf(float(int(u["hit_flash_ticks"])) / 10.0, 0.0, 1.0),
		"stealth_dither": 0.42 if bool(u["stealth_on"]) else 0.0,
	}
	if u.has("status_tint"):
		ent["status_tint"] = u["status_tint"]
	elif int(u.get("emp_stun_ticks", 0)) > 0 or (bool(u.get("requires_power", false)) and is_faction_low_power(fac)):
		ent["status_tint"] = "emp"
	elif int(u.get("overcharge_ticks", 0)) > 0:
		ent["status_tint"] = "overcharge"
	if int(u["restack_ticks"]) > 0:
		ent["restack_spacing"] = clampf(1.0 - float(int(u["restack_ticks"])) / 45.0, 0.15, 1.0)

	# Always emit BOTH `frame_idx` AND `shadow_frame_idx` (per-clip `shadow_stride`!) for animated assets!
	var ctbl: Dictionary = faction_db.get_clip_table(aid)
	if not ctbl.is_empty():
		var fr: Vector2i = _resolve_unit_clip_frames(u)
		ent["frame_idx"] = fr.x
		ent["shadow_frame_idx"] = fr.y

	var rel_turret_rad: float = float(_RtsFlowField.angle_diff_bam(int(u["turret_bam"]), int(u["yaw_bam"]))) * (TAU / 4096.0)
	var rig_d: Dictionary = faction_db.get_part_rig(aid)
	var m_scale: float = float(rig_d.get("model_scale", 1.0))
	if absf(m_scale - 1.0) > 0.001:
		ent["scale"] = m_scale
	var poses: Dictionary = {}
	var turret_p: String = str(rig_d.get("turret_part", ""))
	if not turret_p.is_empty():
		poses[turret_p] = {"yaw_rad": rel_turret_rad}
	var rotor_p: String = str(rig_d.get("rotor_part", ""))
	if not rotor_p.is_empty():
		poses[rotor_p] = {"yaw_rad": fposmod(float(sim_tick) * 0.15, TAU), "rotor_blur": float(rig_d.get("rotor_blur", 0.85)), "cast_shadow": false}
	var legs_p: String = str(rig_d.get("legs_part", ""))
	var torso_p: String = str(rig_d.get("torso_part", ""))
	if not legs_p.is_empty() or not torso_p.is_empty():
		var fr_m: Vector2i = _resolve_unit_clip_frames(u)
		if not legs_p.is_empty():
			poses[legs_p] = {"frame_idx": fr_m.x}
		if not torso_p.is_empty():
			poses[torso_p] = {"yaw_rad": rel_turret_rad}
	var no_shd = rig_d.get("no_shadow_parts", [])
	if no_shd is Array:
		for nsp_raw in (no_shd as Array):
			var nsp: String = str(nsp_raw)
			if not nsp.is_empty():
				if not poses.has(nsp):
					poses[nsp] = {}
				(poses[nsp] as Dictionary)["cast_shadow"] = false
	if not poses.is_empty():
		ent["part_poses"] = poses
	elif is_fire_snapshot:
		ent["part_poses"] = {}
	return ent


func build_batch_entities() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for sp in static_props:
		out.append(sp)
	for u in units:
		if not bool(u["alive"]):
			continue
		out.append(_unit_to_batch_entity(u, false))
	return out


func build_ground_decals() -> Array[Dictionary]:
	var decals: Array[Dictionary] = []
	var inv_q10: float = 1.0 / float(Q10)
	for u in units:
		if not bool(u["alive"]) or not bool(u["selected"]) or int(u["faction"]) != 0:
			continue
		var px: float = float(int(u["x_q10"])) * inv_q10
		var py: float = float(int(u["y_q10"])) * inv_q10
		decals.append({"pos_xy": Vector2(px, py), "radius": 22.0, "type": 0, "color": Color(0.20, 0.96, 0.44, 0.92)})
		var rr: float = float(int(u["range_r_q10"])) * inv_q10
		if rr > 1.0:
			decals.append({"pos_xy": Vector2(px, py), "radius": rr, "type": 1, "color": Color(0.96, 0.84, 0.24, 0.65)})
	if move_marker_ticks > 0:
		var frac: float = float(move_marker_ticks) / 96.0
		var pulse_r: float = lerpf(8.0, 18.0, 1.0 - frac)
		decals.append({
			"pos_xy": Vector2(float(move_marker_x_q10) * inv_q10, float(move_marker_y_q10) * inv_q10),
			"radius": pulse_r, "type": 2, "color": Color(0.24, 0.96, 0.56, clampf(frac, 0.0, 1.0)),
		})
	return decals


func drain_pending_vfx_events() -> Array[Dictionary]:
	var out: Array[Dictionary] = pending_vfx_events.duplicate()
	pending_vfx_events.clear()
	return out


func drain_pending_carve_events() -> Array[Dictionary]:
	var out: Array[Dictionary] = pending_carve_events.duplicate()
	pending_carve_events.clear()
	return out


func drain_pending_env_events() -> Array[Dictionary]:
	var out: Array[Dictionary] = pending_env_events.duplicate()
	pending_env_events.clear()
	return out


func drain_pending_audio_events() -> Array[Dictionary]:
	var out: Array[Dictionary] = pending_audio_events.duplicate()
	pending_audio_events.clear()
	return out
