@tool
class_name RtsCommandJournal
extends RefCounted

## VoxelStack Studio v1.5.3 — Pure-int64 Deterministic Command Journal (`VSRJ` v1) & Binary Snapshot (`VSRS` v1)

const _RtsFlowField := preload("RtsFlowField.gd")

enum CmdType {
	CMD_MOVE = 1,
	CMD_ATTACK_MOVE = 2,
	CMD_PATROL = 3,
	CMD_STOP = 4,
	CMD_HOLD_FIRE = 5,
	CMD_SET_RALLY = 6,
	CMD_QUEUE_UNIT = 7,
	CMD_CANCEL_QUEUE = 8,
	CMD_PLACE_BUILDING = 9,
	CMD_HARVEST = 10,
	CMD_STAMP_CRATER = 11,
	CMD_CARVE_SPHERE = 12,
	CMD_DETONATE_BLAST = 13,
	CMD_USE_ABILITY = 14,
}

const VSRJ_MAGIC := "VSRJ"
const VSRJ_VERSION := 1
const VSRS_MAGIC := "VSRS"
const VSRS_VERSION := 2
const MAX_SNAPSHOT_RAW_BYTES := 67108864
const MAX_PIER_RANGES := 256
const MAX_PLATFORMS := 128
const MAX_STATIC_PROPS := 4096
const MAX_RESOURCE_NODES := 256
const MAX_CARVE_HISTORY := 4096
const MAX_UNITS := 512
const MAX_JOURNAL_COMMANDS := 262144
const MIN_CMD_BYTES := 20
const MAX_BUILD_QUEUE := 64
const MAX_PROJECTILES := 4096
const MAX_BLAST_NODES := 18432 # GRID_CELLS (16384) + MAX_BRIDGES (2048)
const MAX_SECTOR_CACHE := 1024
const MAX_ARRAY_LEN := 1048576

var commands: Array[Dictionary] = []
var final_tick: int = 0
var final_hash_i64: int = 0


static func fnv1a_32_bytes(data: PackedByteArray, offset: int = 0, length: int = -1) -> int:
	var h: int = 0x811c9dc5
	var end_i: int = data.size() if length < 0 else mini(data.size(), offset + length)
	for i in range(maxi(0, offset), end_i):
		h = ((h ^ int(data[i])) * 0x01000193) & 0xFFFFFFFF
	return h


static func _put_str(spb: StreamPeerBuffer, s: String) -> void:
	var utf: PackedByteArray = s.to_utf8_buffer()
	spb.put_u32(utf.size())
	if utf.size() > 0:
		spb.put_data(utf)


static func _get_str(spb: StreamPeerBuffer) -> Dictionary:
	if spb.get_available_bytes() < 4:
		return {"ok": false, "val": ""}
	var n: int = spb.get_u32()
	if n < 0 or n > MAX_ARRAY_LEN or n > spb.get_available_bytes():
		return {"ok": false, "val": ""}
	if n == 0:
		return {"ok": true, "val": ""}
	var res: Array = spb.get_data(n)
	if int(res[0]) != OK:
		return {"ok": false, "val": ""}
	var buf: PackedByteArray = res[1]
	return {"ok": true, "val": buf.get_string_from_utf8()}


static func make_command(tick: int, faction: int, cmd_type: int, args: PackedInt64Array = PackedInt64Array()) -> Dictionary:
	return {
		"tick": int(tick),
		"faction": int(faction),
		"cmd_type": int(cmd_type),
		"args": args.duplicate(),
	}


func clear() -> void:
	commands.clear()
	final_tick = 0
	final_hash_i64 = 0


func record(cmd: Dictionary) -> void:
	var tick: int = int(cmd.get("tick", 0))
	if tick < 0 or tick > 0xFFFFFFFF:
		push_error("VSRJ command tick out of u32 range [0, %d]: %d" % [0xFFFFFFFF, tick])
		return
	var raw_args = cmd.get("args", PackedInt64Array())
	var packed := PackedInt64Array()
	if raw_args is PackedInt64Array:
		packed = (raw_args as PackedInt64Array).duplicate()
	elif raw_args is Array:
		for v in (raw_args as Array):
			packed.append(int(v))
	commands.append({
		"tick": tick,
		"faction": int(cmd.get("faction", 0)),
		"cmd_type": int(cmd.get("cmd_type", 0)),
		"args": packed,
	})
	final_tick = maxi(final_tick, tick)


func get_commands_for_tick(tick: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in commands:
		if int(c["tick"]) == tick:
			out.append(c)
	return out


static func _fnv1a_32_continue(h: int, data: PackedByteArray, offset: int = 0, length: int = -1) -> int:
	var end_i: int = data.size() if length < 0 else mini(data.size(), offset + length)
	for i in range(maxi(0, offset), end_i):
		h = ((h ^ int(data[i])) * 0x01000193) & 0xFFFFFFFF
	return h


func encode_journal(p_final_tick: int = -1, p_final_hash: int = 0) -> PackedByteArray:
	var use_tick: int = maxi(p_final_tick, final_tick) if p_final_tick >= 0 else final_tick
	if use_tick < 0 or use_tick > 0xFFFFFFFF:
		push_error("VSRJ final_tick out of u32 range [0, %d]: %d" % [0xFFFFFFFF, use_tick])
		return PackedByteArray()
	for c in commands:
		var ct: int = int(c["tick"])
		if ct < 0 or ct > 0xFFFFFFFF:
			push_error("VSRJ command tick out of u32 range [0, %d]: %d" % [0xFFFFFFFF, ct])
			return PackedByteArray()
	var use_hash: int = p_final_hash if p_final_tick >= 0 else final_hash_i64
	final_tick = use_tick
	final_hash_i64 = use_hash

	var payload_spb := StreamPeerBuffer.new()
	payload_spb.big_endian = false
	for c in commands:
		payload_spb.put_64(int(c["tick"]))
		payload_spb.put_32(int(c["faction"]))
		payload_spb.put_32(int(c["cmd_type"]))
		var args: PackedInt64Array = c["args"]
		payload_spb.put_u32(args.size())
		for a in args:
			payload_spb.put_64(int(a))
	payload_spb.put_64(use_hash)

	var payload: PackedByteArray = payload_spb.data_array

	var hdr := StreamPeerBuffer.new()
	hdr.big_endian = false
	hdr.put_data(VSRJ_MAGIC.to_ascii_buffer())
	hdr.put_u32(VSRJ_VERSION)
	hdr.put_u32(commands.size())
	hdr.put_u32(maxi(0, use_tick))
	var chk: int = _fnv1a_32_continue(fnv1a_32_bytes(hdr.data_array, 4, 12), payload)
	hdr.put_u32(chk)

	var out: PackedByteArray = hdr.data_array
	out.append_array(payload)
	return out


static func decode_journal(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < 28:
		return {"ok": false, "error": "VSRJ buffer too small"}
	var magic: String = bytes.slice(0, 4).get_string_from_ascii()
	if magic != VSRJ_MAGIC:
		return {"ok": false, "error": "Invalid VSRJ magic: %s" % magic}
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	spb.data_array = bytes
	spb.seek(4)
	var ver: int = spb.get_u32()
	if ver != VSRJ_VERSION:
		return {"ok": false, "error": "Unsupported VSRJ version: %d" % ver}
	var cmd_count: int = spb.get_u32()
	if cmd_count < 0 or cmd_count > MAX_JOURNAL_COMMANDS:
		return {"ok": false, "error": "Invalid VSRJ command count: %d" % cmd_count}
	var f_tick: int = spb.get_u32()
	if f_tick < 0:
		return {"ok": false, "error": "Invalid VSRJ final_tick: %d" % f_tick}
	var fnv_expected: int = spb.get_u32()
	var fnv_actual: int = _fnv1a_32_continue(fnv1a_32_bytes(bytes, 4, 12), bytes, 20, bytes.size() - 20)
	if fnv_actual != fnv_expected:
		return {"ok": false, "error": "VSRJ FNV-1a mismatch: expected=%d actual=%d" % [fnv_expected, fnv_actual]}
	if cmd_count * MIN_CMD_BYTES + 8 > spb.get_available_bytes():
		return {"ok": false, "error": "VSRJ command count exceeds buffer size: %d" % cmd_count}

	var cmds: Array[Dictionary] = []
	var max_cmd_tick: int = 0
	for _i in range(cmd_count):
		if spb.get_available_bytes() < 20:
			return {"ok": false, "error": "Truncated VSRJ command header"}
		var t: int = spb.get_64()
		if t < 0:
			return {"ok": false, "error": "VSRJ negative command tick: %d" % t}
		if t > f_tick:
			return {"ok": false, "error": "VSRJ command tick (%d) > final_tick (%d)" % [t, f_tick]}
		var fac: int = spb.get_32()
		var ctype: int = spb.get_32()
		var argc: int = spb.get_u32()
		if argc < 0 or argc > 4096 or spb.get_available_bytes() < argc * 8 + 8:
			return {"ok": false, "error": "Invalid VSRJ command args count: %d" % argc}
		var args := PackedInt64Array()
		args.resize(argc)
		for ai in range(argc):
			args[ai] = spb.get_64()
		if t > max_cmd_tick:
			max_cmd_tick = t
		cmds.append({"tick": t, "faction": fac, "cmd_type": ctype, "args": args})

	if f_tick < max_cmd_tick:
		return {"ok": false, "error": "VSRJ final_tick (%d) < max_cmd_tick (%d)" % [f_tick, max_cmd_tick]}
	if spb.get_available_bytes() != 8:
		return {"ok": false, "error": "VSRJ trailing byte count mismatch: %d" % spb.get_available_bytes()}
	var f_hash: int = spb.get_64()
	return {
		"ok": true,
		"error": "",
		"version": ver,
		"cmd_count": cmd_count,
		"final_tick": f_tick,
		"final_hash_i64": f_hash,
		"commands": cmds,
	}


func save_journal_file(path: String, p_final_tick: int = -1, p_final_hash: int = 0) -> bool:
	var bytes: PackedByteArray = encode_journal(p_final_tick, p_final_hash)
	if bytes.is_empty():
		return false
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(bytes)
	f.close()
	return true


static func load_journal_file(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "Failed to open VSRJ file: %s" % path}
	var bytes: PackedByteArray = f.get_buffer(f.get_length())
	f.close()
	return decode_journal(bytes)


# ==================== VSRS v2 BINARY SNAPSHOT (V1 + V2 DECODE COMPAT) ====================
static func encode_snapshot(sim: RefCounted, terrain_opt: Node = null) -> PackedByteArray:
	if sim == null or sim.flow == null:
		return PackedByteArray()
	var fl: _RtsFlowField = sim.flow
	var nf: int = clampi(int(sim.get("num_factions")) if sim.get("num_factions") != null else fl.num_factions, 2, 3)
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false

	# 1. Grid 6 dimensions + water + VSRS v2 faction header + nav_spec
	spb.put_32(fl.vert_w)
	spb.put_32(fl.vert_d)
	spb.put_64(fl.vert_cell_q10)
	spb.put_64(fl.cell_q10)
	spb.put_64(fl.half_w_q10)
	spb.put_64(fl.half_d_q10)
	spb.put_64(fl.water_level_q10)

	# VSRS v2 Multi-Faction header
	spb.put_32(nf)
	spb.put_u8(1 if bool(sim.get("is_legacy_mode")) else 0)
	var arch_arr: Array = sim.get("faction_archetypes") if sim.get("faction_archetypes") is Array else []
	for f in range(nf):
		_put_str(spb, str(arch_arr[f]) if f < arch_arr.size() else "legacy_skirmish")

	spb.put_64(fl.slope_tan2_q20)
	spb.put_64(fl.water_block_q10)
	spb.put_32(fl.sun_az_bam)
	spb.put_64(fl.sun_tan_el_q10)
	spb.put_u32(fl.pier_block_ranges.size())
	for pr in fl.pier_block_ranges:
		spb.put_64(int(pr[0]))
		spb.put_64(int(pr[1]))

	# 2. Platforms (Layer-1 bridges)
	spb.put_u32(fl.platforms_q10.size())
	for pd in fl.platforms_q10:
		_put_str(spb, str(pd.get("id", "span")))
		spb.put_64(int(pd.get("min_x_q10", 0)))
		spb.put_64(int(pd.get("max_x_q10", 0)))
		spb.put_64(int(pd.get("min_y_q10", 0)))
		spb.put_64(int(pd.get("max_y_q10", 0)))
		spb.put_64(int(pd.get("deck_z_q10", 24576)))
		spb.put_32(int(pd.get("axis", 0)))
		spb.put_64(int(pd.get("pos_x_q10", 0)))
		spb.put_64(int(pd.get("pos_y_q10", 0)))
		spb.put_64(int(pd.get("pos_z_q10", -6144)))
		spb.put_64(int(pd.get("scale_q10", 1280)))

	# 3. road_cell_u8 (16384 bytes)
	spb.put_u32(fl.road_cell_u8.size())
	if fl.road_cell_u8.size() > 0:
		spb.put_data(fl.road_cell_u8)

	# 4. static_props[]
	spb.put_u32(sim.static_props.size())
	for sp in sim.static_props:
		_put_str(spb, str(sp.get("id", "")))
		_put_str(spb, str(sp.get("asset_id", "")))
		var pvs: Vector3 = sp.get("pos_vs", Vector3.ZERO)
		spb.put_float(pvs.x); spb.put_float(pvs.y); spb.put_float(pvs.z)
		var qvs: Quaternion = sp.get("quat_vs", Quaternion.IDENTITY)
		spb.put_float(qvs.x); spb.put_float(qvs.y); spb.put_float(qvs.z); spb.put_float(qvs.w)
		spb.put_float(float(sp.get("scale", 1.0)))
		spb.put_u8(1 if bool(sp.get("is_static_building", false)) else 0)
		spb.put_u8(1 if bool(sp.get("is_overhang", false)) else 0)
		spb.put_32(int(sp.get("caster_layer", 0)))
		spb.put_u8(1 if bool(sp.get("is_elastic_prop", false)) else 0)
		spb.put_32(int(sp.get("elastic_flex", 0)))

	# 5. Optional terrain_wet_mask
	var tref = terrain_opt if terrain_opt != null else sim._terrain_ref
	var wm := PackedByteArray()
	if tref != null and tref.get("wet_mask") is PackedByteArray:
		wm = tref.get("wet_mask")
	spb.put_u32(wm.size())
	if wm.size() > 0:
		spb.put_data(wm)

	# 6. Sim core state, economy, power/tech, resource_nodes, carve_history, ai_states
	spb.put_64(sim.sim_tick)
	spb.put_64(sim._next_uid)
	spb.put_64(sim._accum_units)
	spb.put_64(sim.move_marker_x_q10)
	spb.put_64(sim.move_marker_y_q10)
	spb.put_32(sim.move_marker_ticks)
	spb.put_64(sim.rng_state_u64)
	for f in range(nf):
		spb.put_64(int(sim.credits_i64[f]) if f < sim.credits_i64.size() else 0)
		spb.put_64(int(sim.harvest_income_total_i64[f]) if f < sim.harvest_income_total_i64.size() else 0)
		spb.put_64(int(sim.power_gen_i64[f]) if f < sim.power_gen_i64.size() else 0)
		spb.put_64(int(sim.power_drain_i64[f]) if f < sim.power_drain_i64.size() else 0)
		spb.put_u8(int(sim.low_power_u8[f]) if f < sim.low_power_u8.size() else 0)
		spb.put_32(int(sim.tech_tier[f]) if f < sim.tech_tier.size() else 1)

	spb.put_u32(sim.resource_nodes.size())
	for rn in sim.resource_nodes:
		spb.put_64(int(rn.get("id", 0)))
		spb.put_64(int(rn.get("x_q10", 0)))
		spb.put_64(int(rn.get("y_q10", 0)))
		spb.put_64(int(rn.get("remaining_i64", 0)))
		spb.put_64(int(rn.get("max_i64", 0)))
		spb.put_64(int(rn.get("rate_i64", 5)))

	spb.put_u32(sim.carve_history.size())
	for ch in sim.carve_history:
		_put_str(spb, str(ch.get("entity_id", "")))
		spb.put_64(int(ch.get("x_q10", 0)))
		spb.put_64(int(ch.get("y_q10", 0)))
		spb.put_64(int(ch.get("z_q10", 0)))
		spb.put_64(int(ch.get("r_q10", 0)))

	for f in range(nf):
		var ast: Dictionary = sim.ai_states[f] if f < sim.ai_states.size() else {}
		spb.put_32(int(ast.get("phase", 0)))
		spb.put_64(int(ast.get("next_eval_tick", 30)))
		spb.put_32(int(ast.get("wave_count", 0)))
		spb.put_64(int(ast.get("ai_rng_u64", 0x6A09E667F3BCC908)))

	# 7. All unit fields
	spb.put_u32(sim.units.size())
	for u in sim.units:
		_put_str(spb, str(u["id"]))
		_put_str(spb, str(u["asset_id"]))
		_put_str(spb, str(u.get("clip", "idle")))
		var has_tint: bool = u.has("status_tint")
		spb.put_u8(1 if has_tint else 0)
		if has_tint:
			_put_str(spb, str(u["status_tint"]))

		spb.put_64(int(u["uid"]))
		spb.put_32(int(u["faction"]))
		spb.put_32(int(u["domain"]))
		spb.put_u8(1 if bool(u["is_static_building"]) else 0)
		spb.put_32(int(u["caster_layer"]))
		spb.put_64(int(u["x_q10"]))
		spb.put_64(int(u["y_q10"]))
		spb.put_64(int(u["z_q10"]))
		spb.put_64(int(u["vx_q10"]))
		spb.put_64(int(u["vy_q10"]))
		spb.put_64(int(u["tx_q10"]))
		spb.put_64(int(u["ty_q10"]))
		spb.put_32(int(u["yaw_bam"]))
		spb.put_32(int(u["turret_bam"]))
		spb.put_32(int(u["layer_id"]))
		spb.put_32(int(u["layer_lock_ticks"]))
		spb.put_32(int(u["span_id"]))
		spb.put_64(int(u["hp_q10"]))
		spb.put_64(int(u["max_hp_q10"]))
		spb.put_64(int(u["speed_q10"]))
		spb.put_64(int(u["vision_r_q10"]))
		spb.put_64(int(u["range_r_q10"]))
		spb.put_64(int(u["damage_q10"]))
		spb.put_32(int(u["reload_base_ticks"]))
		spb.put_32(int(u["reload_ticks"]))
		spb.put_64(int(u["suppression_q10"]))
		spb.put_32(int(u["reveal_ticks"]))
		spb.put_32(int(u["hit_flash_ticks"]))
		spb.put_32(int(u["restack_ticks"]))
		spb.put_32(int(u["settle_ticks"]))
		spb.put_64(int(u["radius_q10"]))
		spb.put_32(int(u["tilt_pitch_bam"]))
		spb.put_32(int(u["tilt_roll_bam"]))
		spb.put_64(int(u["tilt_vp_q10"]))
		spb.put_64(int(u["tilt_vr_q10"]))
		spb.put_64(int(u["anim_tick"]))
		spb.put_u8(1 if bool(u["selected"]) else 0)
		spb.put_u8(1 if bool(u["alive"]) else 0)
		spb.put_u8(1 if bool(u["use_stealth"]) else 0)
		spb.put_u8(1 if bool(u["stealth_on"]) else 0)
		spb.put_32(int(u.get("group_id", 1)))

		spb.put_32(int(u.get("order_type", 0)))
		spb.put_64(int(u.get("order_tx_q10", u["tx_q10"])))
		spb.put_64(int(u.get("order_ty_q10", u["ty_q10"])))
		spb.put_64(int(u.get("patrol_ax_q10", u["x_q10"])))
		spb.put_64(int(u.get("patrol_ay_q10", u["y_q10"])))
		spb.put_64(int(u.get("patrol_bx_q10", u["x_q10"])))
		spb.put_64(int(u.get("patrol_by_q10", u["y_q10"])))
		spb.put_32(int(u.get("patrol_leg", 0)))
		spb.put_u8(1 if bool(u.get("hold_fire", false)) else 0)
		spb.put_32(int(u.get("build_progress_ticks", 0)))
		spb.put_64(int(u.get("rally_x_q10", u["x_q10"])))
		spb.put_64(int(u.get("rally_y_q10", u["y_q10"])))
		spb.put_64(int(u.get("harvest_target_id", -1)))
		spb.put_64(int(u.get("cargo_i64", 0)))

		var bq: Array = u.get("build_queue", [])
		spb.put_u32(bq.size())
		for q_item in bq:
			_put_str(spb, str(q_item))

		# VSRS v2 per-unit faction/combat/ability fields
		_put_str(spb, str(u.get("spec_id", u["asset_id"])))
		_put_str(spb, str(u.get("role", "factory" if bool(u["is_static_building"]) else "vehicle")))
		_put_str(spb, str(u.get("ability_id", "")))
		spb.put_32(int(u.get("tier", 1)))
		spb.put_32(int(u.get("weapon_type", 0)))
		spb.put_32(int(u.get("target_domains_mask", 7)))
		spb.put_u8(1 if bool(u.get("requires_power", false)) else 0)
		spb.put_64(int(u.get("power_output_i64", 0)))
		spb.put_64(int(u.get("power_drain_i64", 0)))
		spb.put_32(int(u.get("ability_cd_ticks", 0)))
		spb.put_32(int(u.get("emp_stun_ticks", 0)))
		spb.put_32(int(u.get("overcharge_ticks", 0)))
		spb.put_32(int(u.get("smoke_ticks", 0)))

	# 7b. VSRS v2 unified projectiles[] section (reserved in F1 with size=0; populated in F2!)
	spb.put_64(int(sim.get("_next_proj_id")) if sim.get("_next_proj_id") != null else 1)
	var proj_arr: Array = sim.get("projectiles") if sim.get("projectiles") is Array else []
	spb.put_u32(proj_arr.size())
	for pr in proj_arr:
		spb.put_64(int(pr.get("pid", 0)))
		spb.put_32(int(pr.get("kind", 0)))
		spb.put_32(int(pr.get("faction", 0)))
		spb.put_64(int(pr.get("shooter_uid", 0)))
		spb.put_64(int(pr.get("target_uid", -1)))
		spb.put_32(int(pr.get("target_layer", 0)))
		spb.put_64(int(pr.get("x0_q10", 0)))
		spb.put_64(int(pr.get("y0_q10", 0)))
		spb.put_64(int(pr.get("z0_q10", 0)))
		spb.put_64(int(pr.get("tx_q10", 0)))
		spb.put_64(int(pr.get("ty_q10", 0)))
		spb.put_64(int(pr.get("tz_q10", 0)))
		spb.put_64(int(pr.get("x_q10", 0)))
		spb.put_64(int(pr.get("y_q10", 0)))
		spb.put_64(int(pr.get("z_q10", 0)))
		spb.put_64(int(pr.get("vx_q10", 0)))
		spb.put_64(int(pr.get("vy_q10", 0)))
		spb.put_64(int(pr.get("vz_q10", 0)))
		spb.put_64(int(pr.get("speed_q10", 0)))
		spb.put_64(int(pr.get("arc_h_q10", 0)))
		spb.put_32(int(pr.get("turn_blend_q10", 256)))
		spb.put_32(int(pr.get("t_elapsed", 0)))
		spb.put_32(int(pr.get("t_total", 1)))
		spb.put_32(int(pr.get("ttl_ticks", 0)))
		spb.put_64(int(pr.get("damage_q10", 0)))
		spb.put_32(int(pr.get("splash_r_cells", 0)))
		spb.put_64(int(pr.get("blast_p_q10", 0)))
		spb.put_64(int(pr.get("crater_r_q10", 0)))

	# 8. Flow time-distributed memory
	spb.put_u32(fl.vert_h_q10.size())
	for vh in fl.vert_h_q10:
		spb.put_32(int(vh))

	spb.put_u32(fl.brick_solid_mask_u16.size())
	for bm in fl.brick_solid_mask_u16:
		spb.put_u16(int(bm) & 0xFFFF)

	spb.put_u32(fl.static_obs_u8.size())
	if fl.static_obs_u8.size() > 0:
		spb.put_data(fl.static_obs_u8)

	# Active blasts (sparse node data)
	spb.put_32(fl.active_blast_count)
	spb.put_u32(fl.touched_blast_nodes.size())
	for fidx in fl.touched_blast_nodes:
		spb.put_32(int(fidx))
		spb.put_32(int(fl.blast_pressure_q10[fidx]))
		spb.put_32(int(fl.blast_max_p_q10[fidx]))
		spb.put_32(int(fl.blast_max_src_i32[fidx]))
		spb.put_8(int(fl.blast_dir_x_i8[fidx]))
		spb.put_8(int(fl.blast_dir_y_i8[fidx]))

	# Vision buckets & explored mask
	for f in range(nf):
		for b in range(4):
			var bv: PackedByteArray = fl._vis_buckets[f][b]
			spb.put_data(bv)
		var em: PackedByteArray = fl.explored_mask[f]
		spb.put_data(em)

	# Faction intel (total_nodes * u16)
	var total_nodes: int = _RtsFlowField.GRID_CELLS + fl.bridge_count
	spb.put_u32(total_nodes)
	for f in range(nf):
		var fi: PackedInt32Array = fl.faction_intel_u16[f]
		for ni in range(total_nodes):
			spb.put_u16(int(fi[ni]) & 0xFFFF)

	for f in range(nf):
		spb.put_64(int(fl.hazard_sector_mask_u64[f]) if f < fl.hazard_sector_mask_u64.size() else 0)
	spb.put_64(fl._nav_ver)
	spb.put_64(fl.dirty_sector_mask_u64)
	spb.put_32(fl._sector_rr_cursor)

	# Sector LRU & cache (signed bytes for fx[256], fy[256])
	var valid_keys: Array[String] = []
	for k in fl._sector_lru_order:
		if fl._sector_cache.has(k):
			valid_keys.append(k)
	spb.put_u32(valid_keys.size())
	for k in valid_keys:
		var entry: Dictionary = fl._sector_cache[k]
		_put_str(spb, k)
		spb.put_64(int(entry.get("ver", fl._nav_ver)))
		var fx: PackedInt32Array = entry["fx"]
		var fy: PackedInt32Array = entry["fy"]
		var bfx := PackedByteArray(); bfx.resize(256)
		var bfy := PackedByteArray(); bfy.resize(256)
		for idx in range(256):
			bfx[idx] = int(fx[idx]) & 0xFF
			bfy[idx] = int(fy[idx]) & 0xFF
		spb.put_data(bfx)
		spb.put_data(bfy)

	# shadow_mask_u8 (total_nodes bytes)
	spb.put_u32(fl.shadow_mask_u8.size())
	if fl.shadow_mask_u8.size() > 0:
		spb.put_data(fl.shadow_mask_u8)

	var raw: PackedByteArray = spb.data_array
	var chk: int = fnv1a_32_bytes(raw)
	var comp: PackedByteArray = raw.compress(FileAccess.COMPRESSION_DEFLATE)

	var hdr := StreamPeerBuffer.new()
	hdr.big_endian = false
	hdr.put_data(VSRS_MAGIC.to_ascii_buffer())
	hdr.put_u32(VSRS_VERSION)
	hdr.put_u32(raw.size())
	hdr.put_u32(chk)
	hdr.put_u32(comp.size())
	var out: PackedByteArray = hdr.data_array
	out.append_array(comp)
	return out


static func _parse_and_verify_snapshot(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < 20:
		return {"ok": false, "error": "VSRS buffer too small"}
	var magic: String = bytes.slice(0, 4).get_string_from_ascii()
	if magic != VSRS_MAGIC:
		return {"ok": false, "error": "Invalid VSRS magic: %s" % magic}

	var hspb := StreamPeerBuffer.new()
	hspb.big_endian = false
	hspb.data_array = bytes
	hspb.seek(4)
	var ver: int = hspb.get_u32()
	if ver != 1 and ver != VSRS_VERSION:
		return {"ok": false, "error": "Unsupported VSRS version: %d" % ver}
	var expected_raw_len: int = hspb.get_u32()
	var fnv_expected: int = hspb.get_u32()
	var comp_len: int = hspb.get_u32()
	if expected_raw_len <= 0 or expected_raw_len > MAX_SNAPSHOT_RAW_BYTES:
		return {"ok": false, "error": "VSRS expected_raw_len out of bounds: %d" % expected_raw_len}
	if comp_len <= 0 or comp_len != bytes.size() - 20:
		return {"ok": false, "error": "VSRS comp_len mismatch"}

	var comp: PackedByteArray = bytes.slice(20)
	var raw: PackedByteArray = comp.decompress_dynamic(expected_raw_len + 1, FileAccess.COMPRESSION_DEFLATE)
	if raw.size() != expected_raw_len:
		return {"ok": false, "error": "VSRS decompression size mismatch: got=%d expected=%d" % [raw.size(), expected_raw_len]}
	var fnv_actual: int = fnv1a_32_bytes(raw)
	if fnv_actual != fnv_expected:
		return {"ok": false, "error": "VSRS FNV-1a mismatch: expected=%d actual=%d" % [fnv_expected, fnv_actual]}

	return {"ok": true, "ver": ver, "raw": raw}


static func validate_snapshot_bytes(bytes: PackedByteArray) -> Dictionary:
	var parsed: Dictionary = _parse_and_verify_snapshot(bytes)
	if not bool(parsed.get("ok", false)):
		return parsed
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	spb.data_array = parsed["raw"]
	return _decode_snapshot_payload(spb, int(parsed["ver"]), null, null, true)


static func decode_snapshot(sim: RefCounted, bytes: PackedByteArray, terrain_opt: Node = null) -> Dictionary:
	if sim == null:
		return {"ok": false, "error": "Target sim is null"}
	var parsed: Dictionary = _parse_and_verify_snapshot(bytes)
	if not bool(parsed.get("ok", false)):
		return parsed
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	spb.data_array = parsed["raw"]
	return _decode_snapshot_payload(spb, int(parsed["ver"]), sim, terrain_opt, false)


static func _decode_snapshot_payload(spb: StreamPeerBuffer, ver: int, sim: RefCounted, terrain_opt: Node, dry_run: bool) -> Dictionary:
	# 1. Grid 6 dims + water + optional VSRS v2 faction header + nav_spec
	if spb.get_available_bytes() < 48:
		return {"ok": false, "error": "VSRS header truncated"}
	var vert_w: int = spb.get_32()
	var vert_d: int = spb.get_32()
	var vert_cell_q10: int = spb.get_64()
	var cell_q10: int = spb.get_64()
	var half_w_q10: int = spb.get_64()
	var half_d_q10: int = spb.get_64()
	var water_level_q10: int = spb.get_64()
	if vert_w < 2 or vert_w > 1025 or vert_d < 2 or vert_d > 1025:
		return {"ok": false, "error": "Invalid VSRS terrain dimensions: %dx%d" % [vert_w, vert_d]}
	if vert_cell_q10 <= 0 or cell_q10 <= 0 or half_w_q10 <= 0 or half_d_q10 <= 0:
		return {"ok": false, "error": "Invalid VSRS grid scale/half-extents"}

	var nf: int = 2
	var loaded_legacy: bool = true
	var loaded_archetypes: Array[String] = ["legacy_skirmish", "legacy_skirmish"]
	if ver >= 2:
		if spb.get_available_bytes() < 5:
			return {"ok": false, "error": "VSRS v2 faction header truncated"}
		nf = spb.get_32()
		if nf < 2 or nf > 3:
			return {"ok": false, "error": "Invalid VSRS num_factions"}
		loaded_legacy = spb.get_u8() != 0
		loaded_archetypes.clear()
		for _f in range(nf):
			var ar: Dictionary = _get_str(spb)
			if not bool(ar["ok"]):
				return {"ok": false, "error": "VSRS v2 faction_archetype corrupt"}
			loaded_archetypes.append(str(ar["val"]))

	if spb.get_available_bytes() < 32:
		return {"ok": false, "error": "VSRS nav_spec truncated"}
	var slope_tan2_q20: int = spb.get_64()
	var water_block_q10: int = spb.get_64()
	var sun_az_bam: int = spb.get_32()
	var sun_tan_el_q10: int = spb.get_64()
	var pr_cnt: int = spb.get_u32()
	if pr_cnt < 0 or pr_cnt > MAX_PIER_RANGES or spb.get_available_bytes() < pr_cnt * 16:
		return {"ok": false, "error": "VSRS pr_cnt out of bounds: %d" % pr_cnt}
	var pier_ranges: Array = []
	for _pi in range(pr_cnt):
		pier_ranges.append([spb.get_64(), spb.get_64()])

	# 2. Platforms
	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS plat_cnt truncated"}
	var plat_cnt: int = spb.get_u32()
	if plat_cnt < 0 or plat_cnt > MAX_PLATFORMS or spb.get_available_bytes() < plat_cnt * 80:
		return {"ok": false, "error": "VSRS plat_cnt out of bounds: %d" % plat_cnt}
	var saved_platforms: Array = []
	for _pli in range(plat_cnt):
		var pid_r: Dictionary = _get_str(spb)
		if not bool(pid_r["ok"]): return {"ok": false, "error": "VSRS platform id corrupt"}
		if spb.get_available_bytes() < 76: return {"ok": false, "error": "VSRS platform payload truncated"}
		var min_x: int = spb.get_64()
		var max_x: int = spb.get_64()
		var min_y: int = spb.get_64()
		var max_y: int = spb.get_64()
		var deck_z: int = spb.get_64()
		var axis_i: int = spb.get_32()
		var px: int = spb.get_64()
		var py: int = spb.get_64()
		var pz: int = spb.get_64()
		var sc: int = spb.get_64()
		saved_platforms.append({
			"id": str(pid_r["val"]),
			"min_x_q10": min_x, "max_x_q10": max_x,
			"min_y_q10": min_y, "max_y_q10": max_y,
			"deck_z_q10": deck_z, "axis": axis_i,
			"ramp_axis": "x" if axis_i == 0 else "y",
			"pos_x_q10": px, "pos_y_q10": py, "pos_z_q10": pz,
			"scale_q10": sc,
		})

	# 3. road_cell_u8
	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS road_len truncated"}
	var road_len: int = spb.get_u32()
	if road_len < 0 or road_len > MAX_ARRAY_LEN or spb.get_available_bytes() < road_len:
		return {"ok": false, "error": "VSRS road_len out of bounds: %d" % road_len}
	var road_bytes := PackedByteArray()
	if road_len > 0:
		var r_res: Array = spb.get_data(road_len)
		if int(r_res[0]) != OK: return {"ok": false, "error": "VSRS road_cell_u8 corrupt"}
		road_bytes = r_res[1]

	# 4. static_props[]
	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS sp_cnt truncated"}
	var sp_cnt: int = spb.get_u32()
	if sp_cnt < 0 or sp_cnt > MAX_STATIC_PROPS or spb.get_available_bytes() < sp_cnt * 51:
		return {"ok": false, "error": "VSRS sp_cnt out of bounds: %d" % sp_cnt}
	var loaded_props: Array[Dictionary] = []
	for _si in range(sp_cnt):
		var id_r: Dictionary = _get_str(spb)
		var aid_r: Dictionary = _get_str(spb)
		if not bool(id_r["ok"]) or not bool(aid_r["ok"]):
			return {"ok": false, "error": "VSRS static_prop string corrupt"}
		if spb.get_available_bytes() < 43:
			return {"ok": false, "error": "VSRS static_prop payload truncated"}
		var px_f: float = spb.get_float(); var py_f: float = spb.get_float(); var pz_f: float = spb.get_float()
		var qx_f: float = spb.get_float(); var qy_f: float = spb.get_float(); var qz_f: float = spb.get_float(); var qw_f: float = spb.get_float()
		var sc_f: float = spb.get_float()
		var is_bld: bool = spb.get_u8() != 0
		var is_ov: bool = spb.get_u8() != 0
		var cl: int = spb.get_32()
		var is_el: bool = spb.get_u8() != 0
		var eflex: int = spb.get_32()
		var prop_d := {
			"id": str(id_r["val"]),
			"asset_id": str(aid_r["val"]),
			"pos_vs": Vector3(px_f, py_f, pz_f),
			"quat_vs": Quaternion(qx_f, qy_f, qz_f, qw_f),
			"is_static_building": is_bld,
			"caster_layer": cl,
		}
		if is_ov:
			prop_d["is_overhang"] = true
			prop_d["scale"] = sc_f
		if is_el:
			prop_d["is_elastic_prop"] = true
			prop_d["elastic_flex"] = eflex
		loaded_props.append(prop_d)

	# 5. terrain_wet_mask
	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS wm_len truncated"}
	var wm_len: int = spb.get_u32()
	if wm_len < 0 or wm_len > MAX_ARRAY_LEN or spb.get_available_bytes() < wm_len:
		return {"ok": false, "error": "VSRS wm_len out of bounds: %d" % wm_len}
	var saved_wet_mask := PackedByteArray()
	if wm_len > 0:
		var wm_res: Array = spb.get_data(wm_len)
		if int(wm_res[0]) != OK: return {"ok": false, "error": "VSRS wet_mask corrupt"}
		saved_wet_mask = wm_res[1]

	# 6. Sim core state
	var econ_bytes: int = 32 if ver == 1 else nf * 37
	if spb.get_available_bytes() < 52 + econ_bytes:
		return {"ok": false, "error": "VSRS sim core state truncated"}
	var u_sim_tick: int = spb.get_64()
	var u_next_uid: int = spb.get_64()
	var u_accum_units: int = spb.get_64()
	var u_mm_x: int = spb.get_64()
	var u_mm_y: int = spb.get_64()
	var u_mm_t: int = spb.get_32()
	var u_rng: int = spb.get_64()
	var loaded_credits := PackedInt64Array(); loaded_credits.resize(nf)
	var loaded_hinc := PackedInt64Array(); loaded_hinc.resize(nf)
	var loaded_pgen := PackedInt64Array(); loaded_pgen.resize(nf); loaded_pgen.fill(0)
	var loaded_pdrain := PackedInt64Array(); loaded_pdrain.resize(nf); loaded_pdrain.fill(0)
	var loaded_lpow := PackedByteArray(); loaded_lpow.resize(nf); loaded_lpow.fill(0)
	var loaded_tier := PackedInt32Array(); loaded_tier.resize(nf); loaded_tier.fill(1)
	if ver == 1:
		loaded_credits[0] = spb.get_64()
		loaded_credits[1] = spb.get_64()
		loaded_hinc[0] = spb.get_64()
		loaded_hinc[1] = spb.get_64()
	else:
		for f in range(nf):
			loaded_credits[f] = spb.get_64()
			loaded_hinc[f] = spb.get_64()
			loaded_pgen[f] = spb.get_64()
			loaded_pdrain[f] = spb.get_64()
			loaded_lpow[f] = spb.get_u8()
			loaded_tier[f] = spb.get_32()

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS rn_cnt truncated"}
	var rn_cnt: int = spb.get_u32()
	if rn_cnt < 0 or rn_cnt > MAX_RESOURCE_NODES or spb.get_available_bytes() < rn_cnt * 48:
		return {"ok": false, "error": "VSRS rn_cnt out of bounds: %d" % rn_cnt}
	var loaded_nodes: Array[Dictionary] = []
	for _rni in range(rn_cnt):
		loaded_nodes.append({
			"id": spb.get_64(),
			"x_q10": spb.get_64(),
			"y_q10": spb.get_64(),
			"remaining_i64": spb.get_64(),
			"max_i64": spb.get_64(),
			"rate_i64": spb.get_64(),
		})

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS ch_cnt truncated"}
	var ch_cnt: int = spb.get_u32()
	if ch_cnt < 0 or ch_cnt > MAX_CARVE_HISTORY or spb.get_available_bytes() < ch_cnt * 36:
		return {"ok": false, "error": "VSRS ch_cnt out of bounds: %d" % ch_cnt}
	var loaded_carves: Array[Dictionary] = []
	for _chi in range(ch_cnt):
		var ceid_r: Dictionary = _get_str(spb)
		if not bool(ceid_r["ok"]): return {"ok": false, "error": "VSRS carve_history corrupt"}
		if spb.get_available_bytes() < 32: return {"ok": false, "error": "VSRS carve_history payload truncated"}
		loaded_carves.append({
			"entity_id": str(ceid_r["val"]),
			"x_q10": spb.get_64(),
			"y_q10": spb.get_64(),
			"z_q10": spb.get_64(),
			"r_q10": spb.get_64(),
		})

	if spb.get_available_bytes() < nf * 24:
		return {"ok": false, "error": "VSRS ai_states truncated"}
	var loaded_ai: Array[Dictionary] = []
	for _af in range(nf):
		loaded_ai.append({
			"phase": spb.get_32(),
			"next_eval_tick": spb.get_64(),
			"wave_count": spb.get_32(),
			"ai_rng_u64": spb.get_64(),
		})

	# 7. Units
	var inv_q10: float = 1.0 / float(_RtsFlowField.Q10)
	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS u_cnt truncated"}
	var u_cnt: int = spb.get_u32()
	var min_unit_bytes: int = 335 if ver == 1 else 392
	if u_cnt < 0 or u_cnt > MAX_UNITS or spb.get_available_bytes() < u_cnt * min_unit_bytes:
		return {"ok": false, "error": "VSRS u_cnt out of bounds: %d" % u_cnt}
	var loaded_units: Array[Dictionary] = []
	for _ui in range(u_cnt):
		var uid_sr: Dictionary = _get_str(spb)
		var uaid_sr: Dictionary = _get_str(spb)
		var uclip_sr: Dictionary = _get_str(spb)
		if not bool(uid_sr["ok"]) or not bool(uaid_sr["ok"]) or not bool(uclip_sr["ok"]):
			return {"ok": false, "error": "VSRS unit strings corrupt"}
		if spb.get_available_bytes() < 1:
			return {"ok": false, "error": "VSRS unit has_tint truncated"}
		var has_tint: bool = spb.get_u8() != 0
		var tint_s: String = ""
		if has_tint:
			var tr: Dictionary = _get_str(spb)
			if not bool(tr["ok"]): return {"ok": false, "error": "VSRS unit status_tint corrupt"}
			tint_s = str(tr["val"])

		if spb.get_available_bytes() < 322:
			return {"ok": false, "error": "VSRS unit payload truncated"}
		var u_uid: int = spb.get_64()
		var u_fac: int = spb.get_32()
		var u_dom: int = spb.get_32()
		var u_bld: bool = spb.get_u8() != 0
		var u_cl: int = spb.get_32()
		var ux: int = spb.get_64()
		var uy: int = spb.get_64()
		var uz: int = spb.get_64()
		var uvx: int = spb.get_64()
		var uvy: int = spb.get_64()
		var utx: int = spb.get_64()
		var uty: int = spb.get_64()
		var uyaw: int = spb.get_32()
		var utur: int = spb.get_32()
		var ulay: int = spb.get_32()
		var ulock: int = spb.get_32()
		var uspan: int = spb.get_32()
		var uhp: int = spb.get_64()
		var umax_hp: int = spb.get_64()
		var uspd: int = spb.get_64()
		var uvis: int = spb.get_64()
		var urng: int = spb.get_64()
		var udmg: int = spb.get_64()
		var urel_base: int = spb.get_32()
		var urel: int = spb.get_32()
		var usup: int = spb.get_64()
		var urev: int = spb.get_32()
		var uhflash: int = spb.get_32()
		var urestack: int = spb.get_32()
		var usettle: int = spb.get_32()
		var urad: int = spb.get_64()
		var utp: int = spb.get_32()
		var utr: int = spb.get_32()
		var utvp: int = spb.get_64()
		var utvr: int = spb.get_64()
		var uanim: int = spb.get_64()
		var usel: bool = spb.get_u8() != 0
		var ualive: bool = spb.get_u8() != 0
		var uuse_st: bool = spb.get_u8() != 0
		var ust_on: bool = spb.get_u8() != 0
		var ugrp: int = spb.get_32()

		var u_ord: int = spb.get_32()
		var u_otx: int = spb.get_64()
		var u_oty: int = spb.get_64()
		var u_pax: int = spb.get_64()
		var u_pay: int = spb.get_64()
		var u_pbx: int = spb.get_64()
		var u_pby: int = spb.get_64()
		var u_pleg: int = spb.get_32()
		var u_hf: bool = spb.get_u8() != 0
		var u_bprog: int = spb.get_32()
		if ver == 1:
			u_bprog *= 2
		var u_rx: int = spb.get_64()
		var u_ry: int = spb.get_64()
		var u_htid: int = spb.get_64()
		var u_cargo: int = spb.get_64()

		var bq_cnt: int = spb.get_u32()
		if bq_cnt < 0 or bq_cnt > MAX_BUILD_QUEUE or spb.get_available_bytes() < bq_cnt * 4:
			return {"ok": false, "error": "VSRS bq_cnt out of bounds: %d" % bq_cnt}
		var u_bq: Array[String] = []
		for _bqi in range(bq_cnt):
			var bqr: Dictionary = _get_str(spb)
			if not bool(bqr["ok"]): return {"ok": false, "error": "VSRS build_queue corrupt"}
			u_bq.append(str(bqr["val"]))

		var u_spec_id: String = str(uaid_sr["val"])
		var u_role: String = "factory" if u_bld else "vehicle"
		var u_ab_id: String = ""
		var u_tier: int = 1
		var u_wtype: int = 0
		var u_tmask: int = 7
		var u_rpow: bool = false
		var u_pout: int = 100 if (u_bld and u_spec_id == "power_factory") else 0
		var u_pdrn: int = 0
		var u_abcd: int = 0
		var u_emp: int = 0
		var u_ovc: int = 0
		var u_smk: int = 0
		if ver >= 2:
			var sr_sid: Dictionary = _get_str(spb)
			var sr_rol: Dictionary = _get_str(spb)
			var sr_ab: Dictionary = _get_str(spb)
			if not bool(sr_sid["ok"]) or not bool(sr_rol["ok"]) or not bool(sr_ab["ok"]):
				return {"ok": false, "error": "VSRS v2 unit metadata corrupt"}
			if spb.get_available_bytes() < 45:
				return {"ok": false, "error": "VSRS v2 unit metadata payload truncated"}
			u_spec_id = str(sr_sid["val"])
			u_role = str(sr_rol["val"])
			u_ab_id = str(sr_ab["val"])
			u_tier = spb.get_32()
			u_wtype = spb.get_32()
			u_tmask = spb.get_32()
			u_rpow = spb.get_u8() != 0
			u_pout = spb.get_64()
			u_pdrn = spb.get_64()
			u_abcd = spb.get_32()
			u_emp = spb.get_32()
			u_ovc = spb.get_32()
			u_smk = spb.get_32()

		var u_dict := {
			"uid": u_uid,
			"id": str(uid_sr["val"]),
			"spec_id": u_spec_id,
			"asset_id": str(uaid_sr["val"]),
			"role": u_role,
			"tier": u_tier,
			"faction": u_fac,
			"team": "friendly" if u_fac == 0 else "enemy",
			"domain": u_dom,
			"is_static_building": u_bld,
			"caster_layer": u_cl,
			"x_q10": ux, "y_q10": uy, "z_q10": uz,
			"vx_q10": uvx, "vy_q10": uvy,
			"tx_q10": utx, "ty_q10": uty,
			"yaw_bam": uyaw, "turret_bam": utur,
			"layer_id": ulay, "layer_lock_ticks": ulock, "span_id": uspan,
			"hp_q10": uhp, "max_hp_q10": umax_hp,
			"speed_q10": uspd, "vision_r_q10": uvis, "range_r_q10": urng,
			"damage_q10": udmg, "reload_base_ticks": urel_base,
			"weapon_type": u_wtype, "target_domains_mask": u_tmask,
			"requires_power": u_rpow, "power_output_i64": u_pout, "power_drain_i64": u_pdrn,
			"ability_id": u_ab_id, "ability_cd_ticks": u_abcd,
			"emp_stun_ticks": u_emp, "overcharge_ticks": u_ovc, "smoke_ticks": u_smk,
			"reload_ticks": urel, "suppression_q10": usup,
			"reveal_ticks": urev, "hit_flash_ticks": uhflash,
			"tilt_pitch_bam": utp, "tilt_roll_bam": utr,
			"tilt_vp_q10": utvp, "tilt_vr_q10": utvr,
			"anim_tick": uanim, "clip": str(uclip_sr["val"]),
			"selected": usel, "alive": ualive,
			"use_stealth": uuse_st, "stealth_on": ust_on,
			"group_id": ugrp,
			"restack_ticks": urestack, "settle_ticks": usettle,
			"radius_q10": urad,
			"order_type": u_ord, "order_tx_q10": u_otx, "order_ty_q10": u_oty,
			"patrol_ax_q10": u_pax, "patrol_ay_q10": u_pay,
			"patrol_bx_q10": u_pbx, "patrol_by_q10": u_pby,
			"patrol_leg": u_pleg, "hold_fire": u_hf,
			"build_queue": u_bq, "build_progress_ticks": u_bprog,
			"rally_x_q10": u_rx, "rally_y_q10": u_ry,
			"harvest_target_id": u_htid, "cargo_i64": u_cargo,
			"pos_vs": Vector3(float(ux) * inv_q10, float(uy) * inv_q10, float(uz) * inv_q10),
			"hp": float(uhp) * inv_q10,
			"max_hp": float(umax_hp) * inv_q10,
		}
		if has_tint:
			u_dict["status_tint"] = tint_s
		loaded_units.append(u_dict)

	# 7b. VSRS v2 projectiles[] section
	var loaded_next_pid: int = 1
	var loaded_projs: Array[Dictionary] = []
	if ver >= 2:
		if spb.get_available_bytes() < 12:
			return {"ok": false, "error": "VSRS v2 projectiles header truncated"}
		loaded_next_pid = spb.get_64()
		var pr_cnt2: int = spb.get_u32()
		if pr_cnt2 < 0 or pr_cnt2 > MAX_PROJECTILES or spb.get_available_bytes() < pr_cnt2 * 192:
			return {"ok": false, "error": "VSRS pr_cnt2 out of bounds: %d" % pr_cnt2}
		for _pri in range(pr_cnt2):
			loaded_projs.append({
				"pid": spb.get_64(),
				"kind": spb.get_32(),
				"faction": spb.get_32(),
				"shooter_uid": spb.get_64(),
				"target_uid": spb.get_64(),
				"target_layer": spb.get_32(),
				"x0_q10": spb.get_64(), "y0_q10": spb.get_64(), "z0_q10": spb.get_64(),
				"tx_q10": spb.get_64(), "ty_q10": spb.get_64(), "tz_q10": spb.get_64(),
				"x_q10": spb.get_64(), "y_q10": spb.get_64(), "z_q10": spb.get_64(),
				"vx_q10": spb.get_64(), "vy_q10": spb.get_64(), "vz_q10": spb.get_64(),
				"speed_q10": spb.get_64(),
				"arc_h_q10": spb.get_64(),
				"turn_blend_q10": spb.get_32(),
				"t_elapsed": spb.get_32(),
				"t_total": spb.get_32(),
				"ttl_ticks": spb.get_32(),
				"damage_q10": spb.get_64(),
				"splash_r_cells": spb.get_32(),
				"blast_p_q10": spb.get_64(),
				"crater_r_q10": spb.get_64(),
			})

	# 8. Flow time-distributed memory
	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS vh_len truncated"}
	var vh_len: int = spb.get_u32()
	if vh_len != vert_w * vert_d or vh_len > MAX_ARRAY_LEN or spb.get_available_bytes() < vh_len * 4:
		return {"ok": false, "error": "VSRS vh_len out of bounds: %d" % vh_len}
	var vert_h := PackedInt32Array(); vert_h.resize(vh_len)
	for i in range(vh_len):
		vert_h[i] = spb.get_32()

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS bm_len truncated"}
	var bm_len: int = spb.get_u32()
	if bm_len != _RtsFlowField.GRID_CELLS or bm_len > MAX_ARRAY_LEN or spb.get_available_bytes() < bm_len * 2:
		return {"ok": false, "error": "VSRS bm_len out of bounds: %d" % bm_len}
	var brick_m := PackedInt32Array(); brick_m.resize(bm_len)
	for i in range(bm_len):
		brick_m[i] = spb.get_u16()

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS obs_len truncated"}
	var obs_len: int = spb.get_u32()
	if obs_len < 0 or obs_len > MAX_ARRAY_LEN or spb.get_available_bytes() < obs_len:
		return {"ok": false, "error": "VSRS obs_len out of bounds: %d" % obs_len}
	var obs_bytes := PackedByteArray()
	if obs_len > 0:
		var obs_res: Array = spb.get_data(obs_len)
		if int(obs_res[0]) != OK: return {"ok": false, "error": "VSRS static_obs_u8 corrupt"}
		obs_bytes = obs_res[1]

	if spb.get_available_bytes() < 8:
		return {"ok": false, "error": "VSRS blast header truncated"}
	var blast_cnt: int = spb.get_32()
	var tb_cnt: int = spb.get_u32()
	if tb_cnt < 0 or tb_cnt > MAX_BLAST_NODES or spb.get_available_bytes() < tb_cnt * 18:
		return {"ok": false, "error": "VSRS tb_cnt out of bounds: %d" % tb_cnt}
	var blast_nodes: Array[Dictionary] = []
	for _bi in range(tb_cnt):
		blast_nodes.append({
			"fidx": spb.get_32(),
			"p": spb.get_32(),
			"max_p": spb.get_32(),
			"src": spb.get_32(),
			"dx": spb.get_8(),
			"dy": spb.get_8(),
		})

	if spb.get_available_bytes() < nf * 5 * _RtsFlowField.GRID_CELLS:
		return {"ok": false, "error": "VSRS vision masks truncated"}
	var vis_buckets: Array = []
	var explored: Array[PackedByteArray] = []
	for _f in range(nf):
		var b_arr: Array[PackedByteArray] = []
		for _b in range(4):
			var br: Array = spb.get_data(_RtsFlowField.GRID_CELLS)
			if int(br[0]) != OK: return {"ok": false, "error": "VSRS vis_bucket corrupt"}
			b_arr.append(br[1])
		vis_buckets.append(b_arr)
		var er: Array = spb.get_data(_RtsFlowField.GRID_CELLS)
		if int(er[0]) != OK: return {"ok": false, "error": "VSRS explored_mask corrupt"}
		explored.append(er[1])

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS total_nodes truncated"}
	var total_nodes: int = spb.get_u32()
	if total_nodes < _RtsFlowField.GRID_CELLS or total_nodes > MAX_BLAST_NODES or spb.get_available_bytes() < nf * total_nodes * 2:
		return {"ok": false, "error": "VSRS total_nodes out of bounds: %d" % total_nodes}
	var f_intel: Array[PackedInt32Array] = []
	for _f in range(nf):
		var fi := PackedInt32Array(); fi.resize(total_nodes)
		for ni in range(total_nodes):
			fi[ni] = spb.get_u16()
		f_intel.append(fi)

	if spb.get_available_bytes() < nf * 8 + 20:
		return {"ok": false, "error": "VSRS hazard/nav header truncated"}
	var hsec := PackedInt64Array(); hsec.resize(nf)
	for f in range(nf):
		hsec[f] = spb.get_64()
	var nav_ver: int = spb.get_64()
	var dirty_sec: int = spb.get_64()
	var rr_cursor: int = spb.get_32()

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS sc_cnt truncated"}
	var sc_cnt: int = spb.get_u32()
	if sc_cnt < 0 or sc_cnt > MAX_SECTOR_CACHE or spb.get_available_bytes() < sc_cnt * 524:
		return {"ok": false, "error": "VSRS sc_cnt out of bounds: %d" % sc_cnt}
	var lru_order: Array[String] = []
	var sec_cache: Dictionary = {}
	for _sci in range(sc_cnt):
		var kr: Dictionary = _get_str(spb)
		if not bool(kr["ok"]): return {"ok": false, "error": "VSRS sector key corrupt"}
		if spb.get_available_bytes() < 520: return {"ok": false, "error": "VSRS sector payload truncated"}
		var k_str: String = str(kr["val"])
		var s_ver: int = spb.get_64()
		var fxr: Array = spb.get_data(256)
		var fyr: Array = spb.get_data(256)
		if int(fxr[0]) != OK or int(fyr[0]) != OK:
			return {"ok": false, "error": "VSRS sector vectors corrupt"}
		var bfx: PackedByteArray = fxr[1]
		var bfy: PackedByteArray = fyr[1]
		var fx := PackedInt32Array(); fx.resize(256)
		var fy := PackedInt32Array(); fy.resize(256)
		for idx in range(256):
			var bx_u8: int = int(bfx[idx])
			var by_u8: int = int(bfy[idx])
			fx[idx] = (bx_u8 - 256) if bx_u8 >= 128 else bx_u8
			fy[idx] = (by_u8 - 256) if by_u8 >= 128 else by_u8
		lru_order.append(k_str)
		sec_cache[k_str] = {"fx": fx, "fy": fy, "ver": s_ver}

	if spb.get_available_bytes() < 4:
		return {"ok": false, "error": "VSRS sm_len truncated"}
	var sm_len: int = spb.get_u32()
	if sm_len < 0 or sm_len > MAX_ARRAY_LEN or spb.get_available_bytes() < sm_len:
		return {"ok": false, "error": "VSRS sm_len out of bounds: %d" % sm_len}
	var shd_bytes := PackedByteArray()
	if sm_len > 0:
		var sm_res: Array = spb.get_data(sm_len)
		if int(sm_res[0]) != OK: return {"ok": false, "error": "VSRS shadow_mask_u8 corrupt"}
		shd_bytes = sm_res[1]

	if spb.get_available_bytes() != 0:
		return {"ok": false, "error": "VSRS trailing byte count mismatch: %d" % spb.get_available_bytes()}

	if dry_run:
		return {
			"ok": true,
			"error": "",
			"ver": ver,
			"sim_tick": u_sim_tick,
		}

	# Commit to sim & flow in strict order!
	if sim.flow == null:
		sim.flow = _RtsFlowField.new()

	sim.flow.rebuild_instantaneous_geometry_from_snapshot({
		"num_factions": nf,
		"vert_w": vert_w, "vert_d": vert_d,
		"vert_cell_q10": vert_cell_q10, "cell_q10": cell_q10,
		"half_w_q10": half_w_q10, "half_d_q10": half_d_q10,
		"water_level_q10": water_level_q10,
		"slope_tan2_q20": slope_tan2_q20, "water_block_q10": water_block_q10,
		"sun_az_bam": sun_az_bam, "sun_tan_el_q10": sun_tan_el_q10,
		"pier_block_ranges": pier_ranges,
		"platforms": saved_platforms,
		"road_cell_u8": road_bytes,
		"vert_h_q10": vert_h,
		"brick_solid_mask_u16": brick_m,
		"static_obs_u8": obs_bytes,
		"active_blast_count": blast_cnt,
		"blast_nodes": blast_nodes,
		"vis_buckets": vis_buckets,
		"explored_mask": explored,
		"faction_intel_u16": f_intel,
		"hazard_sector_mask_u64": hsec,
		"nav_ver": nav_ver,
		"dirty_sector_mask_u64": dirty_sec,
		"sector_rr_cursor": rr_cursor,
		"sector_lru_order": lru_order,
		"sector_cache": sec_cache,
		"shadow_mask_u8": shd_bytes,
	})

	sim.num_factions = nf
	sim.is_legacy_mode = loaded_legacy
	sim.faction_archetypes = loaded_archetypes
	sim.power_gen_i64 = loaded_pgen
	sim.power_drain_i64 = loaded_pdrain
	sim.low_power_u8 = loaded_lpow
	sim.tech_tier = loaded_tier
	sim.unlocked_tags.clear()
	for _f in range(nf):
		sim.unlocked_tags.append({})
	sim.units = loaded_units
	sim.static_props = loaded_props
	sim.projectiles = loaded_projs
	sim._next_proj_id = loaded_next_pid
	sim.sim_tick = u_sim_tick
	sim._next_uid = u_next_uid
	sim._accum_units = u_accum_units
	sim.move_marker_x_q10 = u_mm_x
	sim.move_marker_y_q10 = u_mm_y
	sim.move_marker_ticks = u_mm_t
	sim.rng_state_u64 = u_rng
	sim.credits_i64 = loaded_credits
	sim.harvest_income_total_i64 = loaded_hinc
	sim.resource_nodes = loaded_nodes
	sim.carve_history = loaded_carves
	sim.ai_states = loaded_ai
	if sim.ai_factions.size() == nf:
		for af in range(nf):
			if sim.ai_factions[af] != null and sim.ai_factions[af].has_method("import_state"):
				sim.ai_factions[af].call("import_state", loaded_ai[af])

	sim._rebuild_spatial_buffers_after_snapshot()

	# Sync terrain_ref so subsequent crater/building deformations operate on restored heights & wet_mask!
	var tref = terrain_opt if terrain_opt != null else sim._terrain_ref
	if tref != null:
		tref.heights_q10 = sim.flow.vert_h_q10.duplicate()
		tref.water_level_q10 = sim.flow.water_level_q10
		tref.water_level_z = float(tref.water_level_q10) / 1024.0
		if tref.has_method("_sync_float_from_q10"):
			tref.call("_sync_float_from_q10")
		var gw_t: int = int(tref.get("grid_w"))
		var gd_t: int = int(tref.get("grid_d"))
		if saved_wet_mask.size() == gw_t * gd_t:
			tref.wet_mask = saved_wet_mask.duplicate()
		elif tref.has_method("recompute_river_wet_mask"):
			tref.call("recompute_river_wet_mask", false)
		if tref.get("wreck_mask") is PackedByteArray:
			(tref.get("wreck_mask") as PackedByteArray).fill(0)
		tref._terrain_ver = int(tref.get("_terrain_ver")) + 1
		if tref.has_method("invalidate_hero_blocker"):
			tref.call("invalidate_hero_blocker")
		if tref.has_method("_rebuild_rg_cache_full"):
			tref.call("_rebuild_rg_cache_full")
		if bool(tref.get("_clipmap_mode")):
			tref.set("_height_dirty", true)
		elif tref.has_method("_sync_gpu_height_texture"):
			tref.call("_sync_gpu_height_texture")

	return {
		"ok": true,
		"error": "",
		"sim_tick": sim.sim_tick,
		"saved_wet_mask": saved_wet_mask,
		"ai_states": loaded_ai,
	}


static func save_snapshot_file(path: String, sim: RefCounted, terrain_opt: Node = null) -> bool:
	var bytes: PackedByteArray = encode_snapshot(sim, terrain_opt)
	if bytes.is_empty():
		return false
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(bytes)
	f.close()
	return true


static func load_snapshot_file(path: String, sim: RefCounted, terrain_opt: Node = null) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "Failed to open VSRS file: %s" % path}
	var bytes: PackedByteArray = f.get_buffer(f.get_length())
	f.close()
	return decode_snapshot(sim, bytes, terrain_opt)
