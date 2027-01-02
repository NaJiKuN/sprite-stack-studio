extends RefCounted

## VoxelStack Studio v1.7.0 — Non-Invasive External Lockstep Forensics (`RtsSyncForensics.gd`)
##
## Clean-Room MIT licensed implementation inspired by algorithmic concepts from
## `sp00nznet/tiberiansun-recomp` (MIT). Zero external resource-path dependencies and zero
## mutations to `rts_template/*`.
##
## Mirrors the exact 7-part partition of `RtsUnitSim.compute_sim_lockstep_hash()` with
## lossless hex/decimal-string int64 JSON serialization and chronological ring unwrap.

const SCHEMA_VERSION := "vssyncforensics/1"
const FNV_MASK_62 := 0x3FFFFFFFFFFFFFFF
const FNV_PRIME := 1099511628211
const FNV_OFFSET_BASIS := 1469598103934665603 & 0x3FFFFFFFFFFFFFFF
const DEFAULT_RING_CAPACITY := 256
const MAX_RING_CAPACITY := 1024
const DEFAULT_DETAIL_CAP := 16

const SUBSYSTEMS: Array[String] = [
	"units",
	"projectiles",
	"build_queues",
	"resources",
	"craters",
	"flow_meta",
	"rng",
]

# Explicit 30-key unit lockstep allowlist (excludes UI fields and build_progress_ticks/build_queue).
const UNIT_HASH_FIELDS: Array[String] = [
	"uid",
	"alive",
	"x_q10",
	"y_q10",
	"z_q10",
	"vx_q10",
	"vy_q10",
	"tx_q10",
	"ty_q10",
	"layer_id",
	"span_id",
	"hp_q10",
	"yaw_bam",
	"turret_bam",
	"tilt_pitch_bam",
	"tilt_roll_bam",
	"tilt_vp_q10",
	"tilt_vr_q10",
	"reload_ticks",
	"suppression_q10",
	"reveal_ticks",
	"anim_tick",
	"order_type",
	"hold_fire",
	"cargo_i64",
	"harvest_target_id",
	"ability_cd_ticks",
	"emp_stun_ticks",
	"overcharge_ticks",
	"smoke_ticks",
]

# Explicit 28-key projectile lockstep allowlist.
const PROJ_HASH_FIELDS: Array[String] = [
	"pid",
	"kind",
	"faction",
	"shooter_uid",
	"target_uid",
	"target_layer",
	"x0_q10",
	"y0_q10",
	"z0_q10",
	"tx_q10",
	"ty_q10",
	"tz_q10",
	"x_q10",
	"y_q10",
	"z_q10",
	"vx_q10",
	"vy_q10",
	"vz_q10",
	"speed_q10",
	"arc_h_q10",
	"turn_blend_q10",
	"t_elapsed",
	"t_total",
	"ttl_ticks",
	"damage_q10",
	"splash_r_cells",
	"blast_p_q10",
	"crater_r_q10",
]

const I64_DECIMAL_FIELDS: Array[String] = [
	"credits_i64",
	"harvest_income_total_i64",
	"power_gen_i64",
	"power_drain_i64",
	"remaining_i64",
	"cargo_i64",
]

const U64_HEX_FIELDS: Array[String] = [
	"rng_state_u64",
	"dirty_sector_mask_u64",
]


## Inlined 62-bit FNV-1a mixer matching `RtsFlowField.gd:208-214` (zero preload coupling).
static func fnv1a_step(h: int, val: int) -> int:
	var lo: int = val & 0xFFFFFFFF
	var hi: int = (val >> 32) & 0xFFFFFFFF
	var x: int = (h ^ lo) & 0x3FFFFFFFFFFFFFFF
	x = (x * 1099511628211) & 0x3FFFFFFFFFFFFFFF
	x = (x ^ hi) & 0x3FFFFFFFFFFFFFFF
	return (x * 1099511628211) & 0x3FFFFFFFFFFFFFFF


## Lossless 16-char lowercase hex encoding for 62/64-bit hashes and bitmasks.
static func u64_to_hex(v: int) -> String:
	return String.num_uint64(v, 16).lpad(16, "0")


## Exact nibble parser for 64-bit hex strings (avoids float64 truncation).
static func hex_to_u64(v: Variant) -> int:
	if v is int:
		return int(v)
	var s: String = str(v).strip_edges().to_lower()
	if s.begins_with("0x"):
		s = s.substr(2)
	var acc: int = 0
	for i in range(s.length()):
		var ch: int = s.unicode_at(i)
		var nib: int = -1
		if ch >= 48 and ch <= 57:
			nib = ch - 48
		elif ch >= 97 and ch <= 102:
			nib = ch - 87
		else:
			break
		acc = (acc << 4) | nib
	return acc


static func _norm_cmp_str(v: Variant, field_name: String = "") -> String:
	if v == null:
		return "null"
	if field_name in U64_HEX_FIELDS:
		if v is String:
			return str(v).strip_edges().to_lower().lpad(16, "0")
		return u64_to_hex(int(v))
	if field_name in I64_DECIMAL_FIELDS:
		return str(int(v)) if (v is int or v is float) else str(v).strip_edges()
	if v is bool:
		return "1" if bool(v) else "0"
	if v is int or v is float:
		return str(int(v))
	if v is Array:
		var parts: Array[String] = []
		for item in (v as Array):
			parts.append(str(item))
		return "[" + ",".join(parts) + "]"
	return str(v)


## Capture one deterministic forensic snapshot (read-only over `sim`).
static func capture_snapshot(sim: RefCounted, include_details: bool = false) -> Dictionary:
	return SyncHistoryRing.capture_snapshot_impl(sim, include_details)


static func _collect_field_diffs(fa: Dictionary, fb: Dictionary, ordered_keys: Array[String]) -> Array:
	var diffs: Array = []
	var seen: Dictionary = {}
	for k in ordered_keys:
		seen[k] = true
		var has_a: bool = fa.has(k)
		var has_b: bool = fb.has(k)
		var va: Variant = fa.get(k, null)
		var vb: Variant = fb.get(k, null)
		if has_a != has_b or _norm_cmp_str(va, k) != _norm_cmp_str(vb, k):
			diffs.append({"field": k, "value_a": va, "value_b": vb})
	var extra: Array[String] = []
	for k in fa.keys():
		var ks: String = str(k)
		if not seen.has(ks):
			seen[ks] = true
			extra.append(ks)
	for k in fb.keys():
		var ks: String = str(k)
		if not seen.has(ks):
			seen[ks] = true
			extra.append(ks)
	extra.sort()
	for ks in extra:
		var va: Variant = fa.get(ks, null)
		var vb: Variant = fb.get(ks, null)
		if fa.has(ks) != fb.has(ks) or _norm_cmp_str(va, ks) != _norm_cmp_str(vb, ks):
			diffs.append({"field": ks, "value_a": va, "value_b": vb})
	return diffs


static func _sorted_union_keys(da: Dictionary, db: Dictionary) -> Array[String]:
	var seen: Dictionary = {}
	var out: Array[String] = []
	for k in da.keys():
		var ks: String = str(k)
		if not seen.has(ks):
			seen[ks] = true
			out.append(ks)
	for k in db.keys():
		var ks: String = str(k)
		if not seen.has(ks):
			seen[ks] = true
			out.append(ks)
	out.sort_custom(func(x: String, y: String) -> bool:
		if x.is_valid_int() and y.is_valid_int():
			return int(x) < int(y)
		return x < y
	)
	return out


static func _pinpoint_subsystem(sub: String, det_a: Dictionary, det_b: Dictionary) -> Dictionary:
	var empty_res := {"entity_kind": "global", "entity_id": "", "field_diffs": []}
	if det_a.is_empty() or det_b.is_empty():
		return empty_res
	match sub:
		"units":
			var ua: Dictionary = det_a.get("units", {}) as Dictionary
			var ub: Dictionary = det_b.get("units", {}) as Dictionary
			for k in _sorted_union_keys(ua, ub):
				if ua.has(k) != ub.has(k):
					return {
						"entity_kind": "unit",
						"entity_id": k,
						"field_diffs": [{"field": "present", "value_a": ua.has(k), "value_b": ub.has(k)}],
					}
				var ea: Dictionary = ua[k] as Dictionary
				var eb: Dictionary = ub[k] as Dictionary
				if str(ea.get("hash", "")).to_lower() != str(eb.get("hash", "")).to_lower():
					return {
						"entity_kind": "unit",
						"entity_id": k,
						"field_diffs": _collect_field_diffs(ea.get("fields", {}) as Dictionary, eb.get("fields", {}) as Dictionary, UNIT_HASH_FIELDS),
					}
		"projectiles":
			var pa: Dictionary = det_a.get("projectiles", {}) as Dictionary
			var pb: Dictionary = det_b.get("projectiles", {}) as Dictionary
			for k in _sorted_union_keys(pa, pb):
				if pa.has(k) != pb.has(k):
					return {
						"entity_kind": "projectile",
						"entity_id": k,
						"field_diffs": [{"field": "present", "value_a": pa.has(k), "value_b": pb.has(k)}],
					}
				var ea: Dictionary = pa[k] as Dictionary
				var eb: Dictionary = pb[k] as Dictionary
				if str(ea.get("hash", "")).to_lower() != str(eb.get("hash", "")).to_lower():
					return {
						"entity_kind": "projectile",
						"entity_id": k,
						"field_diffs": _collect_field_diffs(ea.get("fields", {}) as Dictionary, eb.get("fields", {}) as Dictionary, PROJ_HASH_FIELDS),
					}
			if pa.size() != pb.size():
				return {
					"entity_kind": "global",
					"entity_id": "projectiles",
					"field_diffs": [{"field": "count", "value_a": pa.size(), "value_b": pb.size()}],
				}
		"build_queues":
			var ba: Dictionary = det_a.get("build_queues", {}) as Dictionary
			var bb: Dictionary = det_b.get("build_queues", {}) as Dictionary
			for k in _sorted_union_keys(ba, bb):
				if ba.has(k) != bb.has(k):
					return {
						"entity_kind": "unit",
						"entity_id": k,
						"field_diffs": [{"field": "present", "value_a": ba.has(k), "value_b": bb.has(k)}],
					}
				var ea: Dictionary = ba[k] as Dictionary
				var eb: Dictionary = bb[k] as Dictionary
				if str(ea.get("hash", "")).to_lower() != str(eb.get("hash", "")).to_lower():
					var bq_fields: Array[String] = ["uid", "build_progress_ticks", "build_queue"]
					return {
						"entity_kind": "unit",
						"entity_id": k,
						"field_diffs": _collect_field_diffs(ea.get("fields", {}) as Dictionary, eb.get("fields", {}) as Dictionary, bq_fields),
					}
		"resources":
			var ra: Dictionary = det_a.get("resources", {}) as Dictionary
			var rb: Dictionary = det_b.get("resources", {}) as Dictionary
			if int(ra.get("num_factions", 0)) != int(rb.get("num_factions", 0)):
				return {
					"entity_kind": "global",
					"entity_id": "resources",
					"field_diffs": [{"field": "num_factions", "value_a": int(ra.get("num_factions", 0)), "value_b": int(rb.get("num_factions", 0))}],
				}
			var fa_map: Dictionary = ra.get("factions", {}) as Dictionary
			var fb_map: Dictionary = rb.get("factions", {}) as Dictionary
			var f_fields: Array[String] = ["credits_i64", "harvest_income_total_i64", "power_gen_i64", "power_drain_i64", "low_power_u8", "tech_tier"]
			for k in _sorted_union_keys(fa_map, fb_map):
				if fa_map.has(k) != fb_map.has(k):
					return {"entity_kind": "faction", "entity_id": k, "field_diffs": [{"field": "present", "value_a": fa_map.has(k), "value_b": fb_map.has(k)}]}
				var fea: Dictionary = fa_map[k] as Dictionary
				var feb: Dictionary = fb_map[k] as Dictionary
				if str(fea.get("hash", "")).to_lower() != str(feb.get("hash", "")).to_lower():
					return {
						"entity_kind": "faction",
						"entity_id": k,
						"field_diffs": _collect_field_diffs(fea.get("fields", {}) as Dictionary, feb.get("fields", {}) as Dictionary, f_fields),
					}
			var rna: Dictionary = ra.get("resource_nodes", {}) as Dictionary
			var rnb: Dictionary = rb.get("resource_nodes", {}) as Dictionary
			var rn_fields: Array[String] = ["id", "remaining_i64"]
			for k in _sorted_union_keys(rna, rnb):
				if rna.has(k) != rnb.has(k):
					return {"entity_kind": "resource_node", "entity_id": k, "field_diffs": [{"field": "present", "value_a": rna.has(k), "value_b": rnb.has(k)}]}
				var rea: Dictionary = rna[k] as Dictionary
				var reb: Dictionary = rnb[k] as Dictionary
				if str(rea.get("hash", "")).to_lower() != str(reb.get("hash", "")).to_lower():
					return {
						"entity_kind": "resource_node",
						"entity_id": k,
						"field_diffs": _collect_field_diffs(rea.get("fields", {}) as Dictionary, reb.get("fields", {}) as Dictionary, rn_fields),
					}
		"craters":
			var ca: Dictionary = det_a.get("craters", {}) as Dictionary
			var cb: Dictionary = det_b.get("craters", {}) as Dictionary
			for cname in ["vert_h_q10", "brick_solid_mask_u16"]:
				var ma: Dictionary = ca.get(cname, {}) as Dictionary
				var mb: Dictionary = cb.get(cname, {}) as Dictionary
				for k in _sorted_union_keys(ma, mb):
					if ma.has(k) != mb.has(k) or _norm_cmp_str(ma.get(k), cname) != _norm_cmp_str(mb.get(k), cname):
						return {
							"entity_kind": "terrain_cell",
							"entity_id": k,
							"field_diffs": [{"field": cname, "value_a": ma.get(k, null), "value_b": mb.get(k, null)}],
						}
		"flow_meta":
			var fma: Dictionary = det_a.get("flow_meta", {}) as Dictionary
			var fmb: Dictionary = det_b.get("flow_meta", {}) as Dictionary
			var scalar_keys: Array[String] = ["_nav_ver", "active_blast_count", "touched_blast_nodes_size", "dirty_sector_mask_u64", "_sector_rr_cursor"]
			var s_diffs: Array = _collect_field_diffs(fma, fmb, scalar_keys)
			var filtered_s_diffs: Array = []
			for d in s_diffs:
				if str((d as Dictionary)["field"]) != "shadow_mask_u8":
					filtered_s_diffs.append(d)
			if not filtered_s_diffs.is_empty():
				return {"entity_kind": "global", "entity_id": "flow_meta", "field_diffs": filtered_s_diffs}
			var sma: Dictionary = fma.get("shadow_mask_u8", {}) as Dictionary
			var smb: Dictionary = fmb.get("shadow_mask_u8", {}) as Dictionary
			for k in _sorted_union_keys(sma, smb):
				if sma.has(k) != smb.has(k) or _norm_cmp_str(sma.get(k), "shadow_mask_u8") != _norm_cmp_str(smb.get(k), "shadow_mask_u8"):
					return {
						"entity_kind": "terrain_cell",
						"entity_id": k,
						"field_diffs": [{"field": "shadow_mask_u8", "value_a": sma.get(k, null), "value_b": smb.get(k, null)}],
					}
		"rng":
			var ga: Dictionary = det_a.get("rng", {}) as Dictionary
			var gb: Dictionary = det_b.get("rng", {}) as Dictionary
			var r_keys: Array[String] = ["sim_tick", "_next_uid", "_next_proj_id", "rng_state_u64"]
			var r_diffs: Array = _collect_field_diffs(ga, gb, r_keys)
			if not r_diffs.is_empty():
				return {"entity_kind": "global", "entity_id": "rng", "field_diffs": r_diffs}
	return empty_res


static func _entries_by_tick(trace: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var raw_entries: Variant = trace.get("entries", [])
	if raw_entries is Array:
		for e_v in (raw_entries as Array):
			if e_v is Dictionary:
				var e: Dictionary = e_v as Dictionary
				out[int(e.get("tick", -1))] = e
	return out


## Load a JSON forensic trace from disk safely.
static func load_trace_json(path: String) -> Dictionary:
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var txt: String = f.get_as_text()
	f.close()
	var jp := JSON.new()
	if jp.parse(txt) != OK:
		return {}
	var data: Variant = jp.data
	return data if data is Dictionary else {}


## Compare two forensic traces with fail-closed overlap and chronological truncation detection.
static func diff_traces(trace_a: Dictionary, trace_b: Dictionary) -> Dictionary:
	var map_a: Dictionary = _entries_by_tick(trace_a)
	var map_b: Dictionary = _entries_by_tick(trace_b)
	var common_ticks: Array[int] = []
	for tk_v in map_a.keys():
		var tk: int = int(tk_v)
		if map_b.has(tk):
			common_ticks.append(tk)
	common_ticks.sort()

	if common_ticks.is_empty():
		if map_a.is_empty() and map_b.is_empty():
			return {
				"schema": SCHEMA_VERSION,
				"diverged": false,
				"status": "identical",
				"reason": "empty_traces",
				"truncated_before_divergence": false,
				"first_divergent_tick": -1,
				"total_hash_a": "",
				"total_hash_b": "",
				"divergent_subsystems": [],
				"first_subsystem": "",
				"entity_kind": "",
				"entity_id": "",
				"field_diffs": [],
			}
		return {
			"schema": SCHEMA_VERSION,
			"diverged": true,
			"status": "no_overlapping_ticks",
			"reason": "no_overlapping_ticks",
			"truncated_before_divergence": false,
			"first_divergent_tick": -1,
			"total_hash_a": "",
			"total_hash_b": "",
			"divergent_subsystems": [],
			"first_subsystem": "",
			"entity_kind": "global",
			"entity_id": "",
			"field_diffs": [],
		}

	var earliest_common: int = common_ticks[0]
	var dropped_any: bool = (int(trace_a.get("dropped_ticks", 0)) > 0 or int(trace_b.get("dropped_ticks", 0)) > 0)

	for tk in common_ticks:
		var ea: Dictionary = map_a[tk] as Dictionary
		var eb: Dictionary = map_b[tk] as Dictionary
		var ha: String = str(ea.get("total_hash", "")).to_lower()
		var hb: String = str(eb.get("total_hash", "")).to_lower()
		var pa: Dictionary = ea.get("parts", {}) as Dictionary
		var pb: Dictionary = eb.get("parts", {}) as Dictionary
		var div_subs: Array[String] = []
		for sub in SUBSYSTEMS:
			if str(pa.get(sub, "")).to_lower() != str(pb.get(sub, "")).to_lower():
				div_subs.append(sub)
		if ha != hb or not div_subs.is_empty():
			var truncated: bool = (tk == earliest_common and dropped_any)
			var first_sub: String = div_subs[0] if not div_subs.is_empty() else "total"
			var det_a: Dictionary = ea.get("details", {}) as Dictionary
			var det_b: Dictionary = eb.get("details", {}) as Dictionary
			var pin: Dictionary = _pinpoint_subsystem(first_sub, det_a, det_b)
			return {
				"schema": SCHEMA_VERSION,
				"diverged": true,
				"status": "diverged_before_window" if truncated else "diverged",
				"reason": "diverged_before_window" if truncated else "hash_mismatch",
				"truncated_before_divergence": truncated,
				"first_divergent_tick": tk,
				"total_hash_a": ha,
				"total_hash_b": hb,
				"divergent_subsystems": div_subs,
				"first_subsystem": first_sub,
				"entity_kind": str(pin.get("entity_kind", "global")),
				"entity_id": str(pin.get("entity_id", "")),
				"field_diffs": pin.get("field_diffs", []),
			}

	return {
		"schema": SCHEMA_VERSION,
		"diverged": false,
		"status": "identical",
		"reason": "",
		"truncated_before_divergence": false,
		"first_divergent_tick": -1,
		"total_hash_a": "",
		"total_hash_b": "",
		"divergent_subsystems": [],
		"first_subsystem": "",
		"entity_kind": "",
		"entity_id": "",
		"field_diffs": [],
	}


class SyncHistoryRing extends RefCounted:
	var capacity: int = DEFAULT_RING_CAPACITY
	var capture_details: bool = false
	var capture_details_window: Vector2i = Vector2i(-1, -1)
	var detail_ring_cap: int = DEFAULT_DETAIL_CAP

	var _mask: int = DEFAULT_RING_CAPACITY - 1
	var _buf: Array = []
	var _head: int = 0
	var _count: int = 0
	var _total_recorded: int = 0
	var _dropped_ticks: int = 0
	var _detail_slots: Array[int] = []

	func _init(p_capacity: int = DEFAULT_RING_CAPACITY, p_capture_details: bool = false, p_detail_cap: int = DEFAULT_DETAIL_CAP) -> void:
		capacity = SyncHistoryRing._pow2_cap(p_capacity)
		_mask = capacity - 1
		capture_details = p_capture_details
		detail_ring_cap = maxi(0, p_detail_cap)
		_buf.resize(capacity)
		_head = 0
		_count = 0
		_total_recorded = 0
		_dropped_ticks = 0
		_detail_slots.clear()

	static func _pow2_cap(c: int) -> int:
		var target: int = clampi(c, 1, 1024)
		var p: int = 1
		while p * 2 <= target:
			p *= 2
		return p

	func set_capture_details_window(min_tick: int, max_tick: int) -> void:
		capture_details_window = Vector2i(min_tick, max_tick)

	func clear() -> void:
		_buf.fill(null)
		_head = 0
		_count = 0
		_total_recorded = 0
		_dropped_ticks = 0
		_detail_slots.clear()

	func record_tick(sim: RefCounted, capture_details_override: Variant = null) -> Dictionary:
		var cur_tick: int = int(sim.get("sim_tick"))
		var want_details: bool = capture_details
		if capture_details_override != null:
			want_details = bool(capture_details_override)
		elif not want_details and capture_details_window.x >= 0 and capture_details_window.y >= capture_details_window.x:
			want_details = (cur_tick >= capture_details_window.x and cur_tick <= capture_details_window.y)

		var entry: Dictionary = SyncHistoryRing.capture_snapshot_impl(sim, want_details)
		var slot: int = _head & _mask
		if _count >= capacity:
			_dropped_ticks += 1
			var idx_old: int = _detail_slots.find(slot)
			if idx_old >= 0:
				_detail_slots.remove_at(idx_old)
		else:
			_count += 1

		_buf[slot] = entry
		_head = (_head + 1) & _mask
		_total_recorded += 1

		if want_details:
			var existing_idx: int = _detail_slots.find(slot)
			if existing_idx >= 0:
				_detail_slots.remove_at(existing_idx)
			_detail_slots.append(slot)
			while detail_ring_cap >= 0 and _detail_slots.size() > detail_ring_cap:
				var evict_slot: int = _detail_slots.pop_front()
				var evict_entry: Variant = _buf[evict_slot]
				if evict_entry is Dictionary:
					(evict_entry as Dictionary).erase("details")

		return entry

	static func _fnv(h: int, val: int) -> int:
		var lo: int = val & 0xFFFFFFFF
		var hi: int = (val >> 32) & 0xFFFFFFFF
		var x: int = (h ^ lo) & 0x3FFFFFFFFFFFFFFF
		x = (x * 1099511628211) & 0x3FFFFFFFFFFFFFFF
		x = (x ^ hi) & 0x3FFFFFFFFFFFFFFF
		return (x * 1099511628211) & 0x3FFFFFFFFFFFFFFF

	static func _hex(v: int) -> String:
		return String.num_uint64(v, 16).lpad(16, "0")

	static func _sz(container: Variant) -> int:
		if container is Array:
			return (container as Array).size()
		if container is Dictionary:
			return (container as Dictionary).size()
		if container is PackedByteArray:
			return (container as PackedByteArray).size()
		if container is PackedInt32Array:
			return (container as PackedInt32Array).size()
		if container is PackedInt64Array:
			return (container as PackedInt64Array).size()
		return 0

	static func _prop(obj: Object, prop_name: String, fallback: Variant = null) -> Variant:
		if obj == null:
			return fallback
		var val: Variant = obj.get(prop_name)
		return fallback if val == null else val

	static func _u_int(u: Dictionary, field_name: String) -> int:
		match field_name:
			"alive":
				return 1 if bool(u.get("alive", false)) else 0
			"hold_fire":
				return 1 if bool(u.get("hold_fire", false)) else 0
			"order_type", "cargo_i64", "ability_cd_ticks", "emp_stun_ticks", "overcharge_ticks", "smoke_ticks":
				return int(u.get(field_name, 0))
			"harvest_target_id":
				return int(u.get("harvest_target_id", -1))
			_:
				return int(u.get(field_name, 0))

	static func _enc_val(field_name: String, val: int) -> Variant:
		if field_name in U64_HEX_FIELDS:
			return _hex(val)
		if field_name in I64_DECIMAL_FIELDS:
			return str(val)
		return val

	## Direct self-contained snapshot implementation usable from both outer & ring class.
	static func capture_snapshot_impl(sim: RefCounted, include_details: bool = false) -> Dictionary:
		var total_hash_i: int = int(sim.call("compute_sim_lockstep_hash"))
		var flow: RefCounted = _prop(sim, "flow", null) as RefCounted

		var h_units: int = FNV_OFFSET_BASIS
		var h_proj: int = FNV_OFFSET_BASIS
		var h_bq: int = FNV_OFFSET_BASIS
		var h_res: int = FNV_OFFSET_BASIS
		var h_craters: int = FNV_OFFSET_BASIS
		var h_flow_meta: int = FNV_OFFSET_BASIS
		var h_rng: int = FNV_OFFSET_BASIS

		var det_units: Dictionary = {}
		var det_projs: Dictionary = {}
		var det_bq: Dictionary = {}
		var det_factions: Dictionary = {}
		var det_rnodes: Dictionary = {}
		var det_vert_h: Dictionary = {}
		var det_brick: Dictionary = {}
		var det_shadow: Dictionary = {}

		# 1. `rng`: sim_tick, _next_uid, _next_proj_id, rng_state_u64
		var sim_tick: int = int(_prop(sim, "sim_tick", 0))
		var next_uid: int = int(_prop(sim, "_next_uid", 0))
		var next_proj_id: int = int(_prop(sim, "_next_proj_id", 0))
		var rng_state_u64: int = int(_prop(sim, "rng_state_u64", 0))
		h_rng = _fnv(h_rng, sim_tick)
		h_rng = _fnv(h_rng, next_uid)
		h_rng = _fnv(h_rng, next_proj_id)
		h_rng = _fnv(h_rng, rng_state_u64)

		# 2. `resources`: num_factions, faction arrays, resource_nodes
		var num_factions: int = int(_prop(sim, "num_factions", 0))
		var credits_arr: Variant = _prop(sim, "credits_i64", [])
		var harvest_arr: Variant = _prop(sim, "harvest_income_total_i64", [])
		var pgen_arr: Variant = _prop(sim, "power_gen_i64", [])
		var pdrain_arr: Variant = _prop(sim, "power_drain_i64", [])
		var lowp_arr: Variant = _prop(sim, "low_power_u8", [])
		var tier_arr: Variant = _prop(sim, "tech_tier", [])
		h_res = _fnv(h_res, num_factions)
		for f in range(num_factions):
			var c_v: int = int(credits_arr[f])
			var hi_v: int = int(harvest_arr[f])
			var pg_v: int = int(pgen_arr[f])
			var pd_v: int = int(pdrain_arr[f])
			var lp_v: int = int(lowp_arr[f])
			var tt_v: int = int(tier_arr[f])
			var hf: int = FNV_OFFSET_BASIS
			hf = _fnv(hf, c_v)
			hf = _fnv(hf, hi_v)
			hf = _fnv(hf, pg_v)
			hf = _fnv(hf, pd_v)
			hf = _fnv(hf, lp_v)
			hf = _fnv(hf, tt_v)
			h_res = _fnv(h_res, c_v)
			h_res = _fnv(h_res, hi_v)
			h_res = _fnv(h_res, pg_v)
			h_res = _fnv(h_res, pd_v)
			h_res = _fnv(h_res, lp_v)
			h_res = _fnv(h_res, tt_v)
			if include_details:
				det_factions[str(f)] = {
					"hash": _hex(hf),
					"fields": {
						"credits_i64": str(c_v),
						"harvest_income_total_i64": str(hi_v),
						"power_gen_i64": str(pg_v),
						"power_drain_i64": str(pd_v),
						"low_power_u8": lp_v,
						"tech_tier": tt_v,
					},
				}
		var resource_nodes: Array = _prop(sim, "resource_nodes", []) as Array
		for rn_v in resource_nodes:
			var rn: Dictionary = rn_v as Dictionary
			var rn_id: int = int(rn["id"])
			var rn_rem: int = int(rn["remaining_i64"])
			var hrn: int = FNV_OFFSET_BASIS
			hrn = _fnv(hrn, rn_id)
			hrn = _fnv(hrn, rn_rem)
			h_res = _fnv(h_res, rn_id)
			h_res = _fnv(h_res, rn_rem)
			if include_details:
				det_rnodes[str(rn_id)] = {
					"hash": _hex(hrn),
					"fields": {
						"id": rn_id,
						"remaining_i64": str(rn_rem),
					},
				}

		# 3. `units` (30-key allowlist) & `build_queues`
		var units: Array = _prop(sim, "units", []) as Array
		for u_v in units:
			var u: Dictionary = u_v as Dictionary
			var uid: int = int(u["uid"])
			var hu: int = FNV_OFFSET_BASIS
			var u_fields: Dictionary = {}
			for fname in UNIT_HASH_FIELDS:
				var fv: int = _u_int(u, fname)
				h_units = _fnv(h_units, fv)
				hu = _fnv(hu, fv)
				if include_details:
					u_fields[fname] = _enc_val(fname, fv)
			if include_details:
				det_units[str(uid)] = {
					"hash": _hex(hu),
					"fields": u_fields,
				}

			var bprog: int = int(u.get("build_progress_ticks", 0))
			var bq: Array = u.get("build_queue", []) as Array
			var hbq_u: int = FNV_OFFSET_BASIS
			hbq_u = _fnv(hbq_u, uid)
			hbq_u = _fnv(hbq_u, bprog)
			hbq_u = _fnv(hbq_u, bq.size())
			h_bq = _fnv(h_bq, uid)
			h_bq = _fnv(h_bq, bprog)
			h_bq = _fnv(h_bq, bq.size())
			var bq_strs: Array[String] = []
			for bq_item in bq:
				var s_item: String = str(bq_item)
				if include_details:
					bq_strs.append(s_item)
				var bq_bytes: PackedByteArray = s_item.to_utf8_buffer()
				hbq_u = _fnv(hbq_u, bq_bytes.size())
				h_bq = _fnv(h_bq, bq_bytes.size())
				for bi in range(bq_bytes.size()):
					var bv: int = int(bq_bytes[bi])
					hbq_u = _fnv(hbq_u, bv)
					h_bq = _fnv(h_bq, bv)
			if include_details:
				det_bq[str(uid)] = {
					"hash": _hex(hbq_u),
					"fields": {
						"uid": uid,
						"build_progress_ticks": bprog,
						"build_queue": bq_strs,
					},
				}

		# 4. `projectiles` (projectiles.size() + 28-key allowlist)
		var projectiles: Array = _prop(sim, "projectiles", []) as Array
		h_proj = _fnv(h_proj, projectiles.size())
		for pr_v in projectiles:
			var pr: Dictionary = pr_v as Dictionary
			var pid: int = int(pr["pid"])
			var hp: int = FNV_OFFSET_BASIS
			var p_fields: Dictionary = {}
			for fname in PROJ_HASH_FIELDS:
				var fv: int = int(pr[fname])
				h_proj = _fnv(h_proj, fv)
				hp = _fnv(hp, fv)
				if include_details:
					p_fields[fname] = fv
			if include_details:
				det_projs[str(pid)] = {
					"hash": _hex(hp),
					"fields": p_fields,
				}

		# 5. `craters` & 6. `flow_meta`
		var nav_ver: int = 0
		var active_blast_count: int = 0
		var touched_blast_sz: int = 0
		var dirty_sector_mask: int = 0
		var sector_rr_cursor: int = 0
		if flow != null:
			var vert_h: Variant = _prop(flow, "vert_h_q10", [])
			var vert_sz: int = _sz(vert_h)
			for i in range(0, vert_sz, 16):
				var vv: int = int(vert_h[i])
				h_craters = _fnv(h_craters, vv)
				if include_details:
					det_vert_h[str(i)] = vv
			var brick_m: Variant = _prop(flow, "brick_solid_mask_u16", [])
			var brick_sz: int = _sz(brick_m)
			for i in range(0, brick_sz, 16):
				var bm: int = int(brick_m[i])
				h_craters = _fnv(h_craters, bm)
				if include_details:
					det_brick[str(i)] = bm

			nav_ver = int(_prop(flow, "_nav_ver", 0))
			h_flow_meta = _fnv(h_flow_meta, nav_ver)
			var shadow_m: Variant = _prop(flow, "shadow_mask_u8", [])
			var shadow_sz: int = _sz(shadow_m)
			for i in range(0, shadow_sz, 16):
				var sm: int = int(shadow_m[i])
				h_flow_meta = _fnv(h_flow_meta, sm)
				if include_details:
					det_shadow[str(i)] = sm
			active_blast_count = int(_prop(flow, "active_blast_count", 0))
			touched_blast_sz = _sz(_prop(flow, "touched_blast_nodes", []))
			dirty_sector_mask = int(_prop(flow, "dirty_sector_mask_u64", 0))
			sector_rr_cursor = int(_prop(flow, "_sector_rr_cursor", 0))
			h_flow_meta = _fnv(h_flow_meta, active_blast_count)
			h_flow_meta = _fnv(h_flow_meta, touched_blast_sz)
			h_flow_meta = _fnv(h_flow_meta, dirty_sector_mask)
			h_flow_meta = _fnv(h_flow_meta, sector_rr_cursor)

		# Non-hashed contextual metadata (strictly excluded from lockstep hashes).
		var carve_hist_sz: int = _sz(_prop(sim, "carve_history", []))
		var journal_obj: Variant = _prop(sim, "journal", null)
		var journal_cmds_sz: int = 0
		if journal_obj is Object:
			journal_cmds_sz = _sz((journal_obj as Object).get("commands"))

		var entry: Dictionary = {
			"tick": sim_tick,
			"total_hash": _hex(total_hash_i),
			"parts": {
				"units": _hex(h_units),
				"projectiles": _hex(h_proj),
				"build_queues": _hex(h_bq),
				"resources": _hex(h_res),
				"craters": _hex(h_craters),
				"flow_meta": _hex(h_flow_meta),
				"rng": _hex(h_rng),
			},
			"aux_meta": {
				"carve_history_size": carve_hist_sz,
				"journal_commands_size": journal_cmds_sz,
			},
		}
		if include_details:
			entry["details"] = {
				"units": det_units,
				"projectiles": det_projs,
				"build_queues": det_bq,
				"resources": {
					"num_factions": num_factions,
					"factions": det_factions,
					"resource_nodes": det_rnodes,
				},
				"craters": {
					"vert_h_q10": det_vert_h,
					"brick_solid_mask_u16": det_brick,
				},
				"flow_meta": {
					"_nav_ver": nav_ver,
					"shadow_mask_u8": det_shadow,
					"active_blast_count": active_blast_count,
					"touched_blast_nodes_size": touched_blast_sz,
					"dirty_sector_mask_u64": _hex(dirty_sector_mask),
					"_sector_rr_cursor": sector_rr_cursor,
				},
				"rng": {
					"sim_tick": sim_tick,
					"_next_uid": next_uid,
					"_next_proj_id": next_proj_id,
					"rng_state_u64": _hex(rng_state_u64),
				},
			}
		return entry

	func export_trace_dict() -> Dictionary:
		var entries: Array = []
		if _count > 0:
			var start_idx: int = (_head - _count + capacity) & _mask
			for i in range(_count):
				var e: Variant = _buf[(start_idx + i) & _mask]
				if e is Dictionary:
					entries.append((e as Dictionary).duplicate(true))
		entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return int(a.get("tick", 0)) < int(b.get("tick", 0))
		)
		var oldest_tick: int = int((entries[0] as Dictionary).get("tick", -1)) if not entries.is_empty() else -1
		var newest_tick: int = int((entries[entries.size() - 1] as Dictionary).get("tick", -1)) if not entries.is_empty() else -1
		return {
			"schema": "vssyncforensics/1",
			"capacity": capacity,
			"total_recorded": _total_recorded,
			"dropped_ticks": _dropped_ticks,
			"oldest_tick": oldest_tick,
			"newest_tick": newest_tick,
			"entries": entries,
		}

	func save_trace_json(path: String) -> bool:
		var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			return false
		f.store_string(JSON.stringify(export_trace_dict()))
		f.close()
		return true
