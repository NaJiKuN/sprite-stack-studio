@tool
class_name RtsMatchAssetLoader
extends RefCounted

## VoxelStack Studio v1.5.4 — Match-Partitioned Dual-Atlas Streaming Asset Loader (`RtsMatchAssetLoader.gd`)
##
## - Registers ONLY `shared + Tier 1` assets for participating factions at match start (`0 B` for non-participating factions).
## - Proactively inspects active tech/upgrade buildings (`Tier K -> Tier K+1`) and stages next-tier assets
##   at most `<= 2` assets per frame via `step_streaming_budget(max_per_frame = 2)`.
## - Provides synchronous on-demand guard `ensure_asset_registered_now(asset_id)` so `render_frame()`,
##   `get_socket_world_vs()`, `carve_entity_sphere()`, `spawn_detached_part()`, and `__blueprint_preview`
##   never drop lazy Tier 2/3 assets.

const DEFAULT_MAX_PER_FRAME := 2
const FALLBACK_ASSET_FILES := {
	"trooper": "trooper.vsvox",
	"mech_walker": "mech_walker.vsvox",
	"grizzly": "grizzly_v2.vsvox",
	"gunship": "gunship.vsvox",
	"power_factory": "power_factory_128.vsvox",
	"bridge_arch": "bridge_arch.vsvox",
	"pine_tree": "pine_tree.vsvox",
	"hover_skiff": "hover_skiff.vsvox",
}

var rig: Control = null
var assets_dir: String = ""
var faction_db: RefCounted = null
var match_factions: Array[String] = []

var _match_faction_set: Dictionary = {} # faction_id -> true
var _manifests: Dictionary = {}         # "shared" or faction_id -> manifest dict
var _asset_catalog: Dictionary = {}     # asset_id -> { "path", "faction", "tier", "bytes" }
var _registered_assets: Dictionary = {} # asset_id -> { "path", "faction", "tier", "bytes" }
var _pending_queue: Array[String] = []
var _pending_set: Dictionary = {}       # asset_id -> true
var _staged_tiers: Dictionary = {}      # faction_id -> highest staged tier int
var _per_faction_bytes: Dictionary = {} # faction_id -> int
var _per_faction_assets: Dictionary = {}# faction_id -> Array[String]
var _total_bytes: int = 0


func setup(
	p_rig: Control,
	p_assets_dir: String,
	p_faction_db: RefCounted,
	p_match_factions: Variant,
	p_manifests_dir_or_dict: Variant = null,
	p_auto_register_tier1: bool = true
) -> int:
	clear()
	rig = p_rig
	assets_dir = p_assets_dir
	faction_db = p_faction_db

	if p_match_factions is PackedStringArray:
		for f_raw in (p_match_factions as PackedStringArray):
			var fid: String = str(f_raw).strip_edges()
			if not fid.is_empty() and not _match_faction_set.has(fid):
				match_factions.append(fid)
				_match_faction_set[fid] = true
	elif p_match_factions is Array:
		for f_raw in (p_match_factions as Array):
			var fid: String = str(f_raw).strip_edges()
			if not fid.is_empty() and not _match_faction_set.has(fid):
				match_factions.append(fid)
				_match_faction_set[fid] = true

	_load_manifests(p_manifests_dir_or_dict)
	_build_asset_catalog()

	for fid in match_factions:
		_staged_tiers[fid] = 1
		_per_faction_bytes[fid] = 0
		_per_faction_assets[fid] = []
	_per_faction_bytes["shared"] = 0
	_per_faction_assets["shared"] = []

	if p_auto_register_tier1:
		return register_initial_assets()
	return 0


func clear() -> void:
	rig = null
	assets_dir = ""
	faction_db = null
	match_factions.clear()
	_match_faction_set.clear()
	_manifests.clear()
	_asset_catalog.clear()
	_registered_assets.clear()
	_pending_queue.clear()
	_pending_set.clear()
	_staged_tiers.clear()
	_per_faction_bytes.clear()
	_per_faction_assets.clear()
	_total_bytes = 0


func _load_json_dict(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var txt: String = FileAccess.get_file_as_string(path)
	if txt.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(txt)
	if parsed is Dictionary:
		return parsed as Dictionary
	return {}


func _resolve_asset_file_path(asset_id: String, entry: Dictionary) -> String:
	var file_ref: String = str(entry.get("file", ""))
	if not file_ref.is_empty():
		if file_ref.is_absolute_path() or file_ref.begins_with("res://") or file_ref.begins_with("user://"):
			return file_ref
		return assets_dir.path_join(file_ref)
	if FALLBACK_ASSET_FILES.has(asset_id):
		var fb_p: String = assets_dir.path_join(str(FALLBACK_ASSET_FILES[asset_id]))
		if FileAccess.file_exists(fb_p):
			return fb_p
	return assets_dir.path_join(asset_id + ".vsvox")


func _synthesize_shared_manifest() -> Dictionary:
	var tiers := {"1": [], "2": [], "3": []}
	var assets_map: Dictionary = {}
	for aid in ["bridge_arch", "pine_tree"]:
		var fp: String = _resolve_asset_file_path(aid, {})
		if FileAccess.file_exists(fp):
			(tiers["1"] as Array).append(aid)
			assets_map[aid] = {
				"file": fp.get_file(),
				"role": "prop",
				"tier": 1,
				"unlocks_tiers": [],
				"unlocks_tags": [],
			}
	return {
		"schema": "vsmatchmanifest/1",
		"faction_id": "shared",
		"is_shared": true,
		"tiers": tiers,
		"tech_unlock_buildings": {},
		"assets": assets_map,
	}


func _synthesize_faction_manifest(fid: String) -> Dictionary:
	var tiers := {"1": [], "2": [], "3": []}
	var min_tier_by_asset: Dictionary = {}
	var assets_map: Dictionary = {}
	var tech_unlocks: Dictionary = {}
	if faction_db == null or not is_instance_valid(faction_db):
		return {
			"schema": "vsmatchmanifest/1",
			"faction_id": fid,
			"is_shared": false,
			"tiers": tiers,
			"tech_unlock_buildings": tech_unlocks,
			"assets": assets_map,
		}

	var fd: Dictionary = faction_db.call("get_faction", fid)
	var b_list: Array = fd.get("buildings", [])
	var u_list: Array = fd.get("units", [])
	var combined: Array = []
	combined.append_array(b_list)
	combined.append_array(u_list)

	for spec_raw in combined:
		if not (spec_raw is Dictionary):
			continue
		var spec: Dictionary = spec_raw
		var aid: String = str(spec.get("asset_id", "")).strip_edges()
		if aid.is_empty():
			continue
		var t_i: int = clampi(int(spec.get("tier", 1)), 1, 3)
		if not min_tier_by_asset.has(aid) or t_i < int(min_tier_by_asset[aid]):
			min_tier_by_asset[aid] = t_i
		var fp_name: String = str(FALLBACK_ASSET_FILES.get(aid, aid + ".vsvox"))
		var u_tags: Array = []
		if spec.get("unlocks_tags") is Array:
			for tg in (spec["unlocks_tags"] as Array):
				u_tags.append(str(tg))
		var u_tiers: Array = []
		for tg_s in u_tags:
			var tl: String = tg_s.to_lower()
			if tl == "tech_t2" or tl == "tier2" or tl == "t2":
				u_tiers.append(2)
			elif tl == "tech_t3" or tl == "tier3" or tl == "t3":
				u_tiers.append(3)
		if str(spec.get("role", "")).to_lower() == "tech" and u_tiers.is_empty() and (t_i == 2 or t_i == 3):
			u_tiers.append(t_i)
		for ut in u_tiers:
			var tk: String = str(ut)
			if not tech_unlocks.has(tk):
				tech_unlocks[tk] = []
			var tl_arr: Array = tech_unlocks[tk]
			var sp_id: String = str(spec.get("spec_id", ""))
			var trigger_id: String = sp_id if not sp_id.is_empty() else aid
			if not trigger_id.is_empty() and not tl_arr.has(trigger_id):
				tl_arr.append(trigger_id)

		if not assets_map.has(aid):
			assets_map[aid] = {
				"file": fp_name,
				"role": str(spec.get("role", "any")),
				"tier": int(min_tier_by_asset[aid]),
				"unlocks_tiers": u_tiers,
				"unlocks_tags": u_tags,
			}
		else:
			assets_map[aid]["tier"] = int(min_tier_by_asset[aid])

	for aid_k in min_tier_by_asset.keys():
		var tk_s: String = str(int(min_tier_by_asset[aid_k]))
		(tiers[tk_s] as Array).append(str(aid_k))

	return {
		"schema": "vsmatchmanifest/1",
		"faction_id": fid,
		"is_shared": false,
		"tiers": tiers,
		"tech_unlock_buildings": tech_unlocks,
		"assets": assets_map,
	}


func _load_manifests(source: Variant) -> void:
	if source is Dictionary:
		var src_dict: Dictionary = source
		if src_dict.has("shared") and src_dict["shared"] is Dictionary:
			_manifests["shared"] = (src_dict["shared"] as Dictionary).duplicate(true)
		else:
			_manifests["shared"] = _synthesize_shared_manifest()
		for fid in match_factions:
			if src_dict.has(fid) and src_dict[fid] is Dictionary:
				_manifests[fid] = (src_dict[fid] as Dictionary).duplicate(true)
			else:
				_manifests[fid] = _synthesize_faction_manifest(fid)
		return

	var mdir: String = str(source) if (source is String) else ""
	if not mdir.is_empty():
		var shared_m: Dictionary = _load_json_dict(mdir.path_join("shared.json"))
		_manifests["shared"] = shared_m if not shared_m.is_empty() else _synthesize_shared_manifest()
		for fid in match_factions:
			var fm: Dictionary = _load_json_dict(mdir.path_join(fid + ".json"))
			_manifests[fid] = fm if not fm.is_empty() else _synthesize_faction_manifest(fid)
		return

	_manifests["shared"] = _synthesize_shared_manifest()
	for fid in match_factions:
		_manifests[fid] = _synthesize_faction_manifest(fid)


func _build_asset_catalog() -> void:
	# Strictly catalog ONLY `shared` and participating `match_factions`!
	var ordered_keys: Array[String] = ["shared"]
	ordered_keys.append_array(match_factions)
	for bucket_id in ordered_keys:
		if not _manifests.has(bucket_id):
			continue
		var m: Dictionary = _manifests[bucket_id]
		var a_map: Variant = m.get("assets", {})
		if a_map is Dictionary:
			for aid_raw in (a_map as Dictionary).keys():
				var aid: String = str(aid_raw)
				var entry: Dictionary = a_map[aid_raw] if a_map[aid_raw] is Dictionary else {}
				var tier_i: int = clampi(int(entry.get("tier", 1)), 1, 3)
				var full_p: String = _resolve_asset_file_path(aid, entry)
				var prev_b: int = int(entry.get("bytes", 0))
				if not _asset_catalog.has(aid) or tier_i < int(_asset_catalog[aid]["tier"]):
					_asset_catalog[aid] = {
						"path": full_p,
						"faction": bucket_id,
						"tier": tier_i,
						"bytes": prev_b,
					}
		var tiers_d: Variant = m.get("tiers", {})
		if tiers_d is Dictionary:
			for tk in ["1", "2", "3"]:
				var t_arr: Variant = (tiers_d as Dictionary).get(tk, [])
				if t_arr is Array:
					for aid_raw in (t_arr as Array):
						var aid_s: String = str(aid_raw)
						var ti: int = int(tk)
						if not _asset_catalog.has(aid_s) or ti < int(_asset_catalog[aid_s]["tier"]):
							_asset_catalog[aid_s] = {
								"path": _resolve_asset_file_path(aid_s, {}),
								"faction": bucket_id,
								"tier": ti,
								"bytes": 0,
							}


func _batch_has_asset(asset_id: String) -> bool:
	if not is_instance_valid(rig):
		return false
	var batch: Variant = rig.get("batch")
	if batch == null or not is_instance_valid(batch):
		return false
	var assets_d: Variant = batch.get("_assets")
	return (assets_d is Dictionary) and (assets_d as Dictionary).has(asset_id)


func _read_file_byte_len(path: String) -> int:
	if path.is_empty() or not FileAccess.file_exists(path):
		return 0
	var fa := FileAccess.open(path, FileAccess.READ)
	if fa == null:
		return 0
	var sz: int = int(fa.get_length())
	fa.close()
	return sz


func _register_now_internal(asset_id: String) -> bool:
	if asset_id.is_empty() or asset_id.begins_with("__destr_"):
		return false
	if _batch_has_asset(asset_id):
		if not _registered_assets.has(asset_id):
			var info_c: Dictionary = _asset_catalog.get(asset_id, {"path": "", "faction": "shared", "tier": 1, "bytes": 0})
			var f_key_c: String = str(info_c.get("faction", "shared"))
			var f_bytes_c: int = int(info_c.get("bytes", 0))
			_record_registered(asset_id, str(info_c.get("path", "")), f_key_c, int(info_c.get("tier", 1)), f_bytes_c)
		_dequeue(asset_id)
		return true

	if not is_instance_valid(rig):
		return false
	var batch: Variant = rig.get("batch")
	if batch == null or not is_instance_valid(batch):
		return false

	var info: Dictionary = _asset_catalog.get(asset_id, {})
	var full_p: String = str(info.get("path", ""))
	if full_p.is_empty():
		full_p = _resolve_asset_file_path(asset_id, {})
	if not FileAccess.file_exists(full_p):
		return false

	batch.call("register_vsvox_asset", asset_id, full_p)
	var b_sz: int = int(info.get("bytes", 0))
	if b_sz <= 0:
		b_sz = _read_file_byte_len(full_p)
	var f_key: String = str(info.get("faction", "shared"))
	var tier_i: int = int(info.get("tier", 1))
	_record_registered(asset_id, full_p, f_key, tier_i, b_sz)
	_dequeue(asset_id)
	return true


func _record_registered(asset_id: String, full_p: String, faction_key: String, tier_i: int, byte_len: int) -> void:
	if _registered_assets.has(asset_id):
		return
	_registered_assets[asset_id] = {
		"path": full_p,
		"faction": faction_key,
		"tier": tier_i,
		"bytes": byte_len,
	}
	_total_bytes += byte_len
	_per_faction_bytes[faction_key] = int(_per_faction_bytes.get(faction_key, 0)) + byte_len
	if not _per_faction_assets.has(faction_key):
		_per_faction_assets[faction_key] = []
	var arr: Array = _per_faction_assets[faction_key]
	if not arr.has(asset_id):
		arr.append(asset_id)


func _enqueue(asset_id: String) -> bool:
	if asset_id.is_empty() or _registered_assets.has(asset_id) or _pending_set.has(asset_id):
		return false
	if _batch_has_asset(asset_id):
		return false
	_pending_set[asset_id] = true
	_pending_queue.append(asset_id)
	return true


func _dequeue(asset_id: String) -> void:
	if not _pending_set.has(asset_id):
		return
	_pending_set.erase(asset_id)
	var idx: int = _pending_queue.find(asset_id)
	if idx >= 0:
		_pending_queue.remove_at(idx)


func register_initial_assets() -> int:
	var count: int = 0
	var ordered: Array[String] = ["shared"]
	ordered.append_array(match_factions)
	for bucket_id in ordered:
		if not _manifests.has(bucket_id):
			continue
		var tiers_d: Variant = (_manifests[bucket_id] as Dictionary).get("tiers", {})
		if not (tiers_d is Dictionary):
			continue
		var t1_raw: Variant = (tiers_d as Dictionary).get("1", [])
		if not (t1_raw is Array):
			continue
		for aid_raw in (t1_raw as Array):
			var aid: String = str(aid_raw)
			if not _registered_assets.has(aid):
				if _register_now_internal(aid):
					count += 1
	return count


func queue_faction_tier(faction_id: String, tier: int) -> int:
	if faction_id != "shared" and not _match_faction_set.has(faction_id):
		return 0
	if not _manifests.has(faction_id):
		return 0
	var t_clamped: int = clampi(tier, 1, 3)
	var t_key: String = str(t_clamped)
	var tiers_d: Variant = (_manifests[faction_id] as Dictionary).get("tiers", {})
	if not (tiers_d is Dictionary):
		return 0
	var queued: int = 0
	var t_arr: Variant = (tiers_d as Dictionary).get(t_key, [])
	if t_arr is Array:
		for aid_raw in (t_arr as Array):
			if _enqueue(str(aid_raw)):
				queued += 1
	if t_clamped > int(_staged_tiers.get(faction_id, 1)):
		_staged_tiers[faction_id] = t_clamped
	return queued


func update_tech_staging(sim_or_units: Variant) -> int:
	if sim_or_units == null:
		return 0
	var units_arr: Array = []
	if sim_or_units is Array:
		units_arr = sim_or_units as Array
	elif sim_or_units is Object and is_instance_valid(sim_or_units):
		var raw_u: Variant = (sim_or_units as Object).get("units")
		if raw_u is Array:
			units_arr = raw_u as Array
	if units_arr.is_empty():
		return 0

	var queued_total: int = 0
	for u_raw in units_arr:
		if not (u_raw is Dictionary):
			continue
		var u: Dictionary = u_raw
		if not bool(u.get("alive", false)) or not bool(u.get("is_static_building", false)):
			continue
		var slot_idx: int = int(u.get("faction", -1))
		var fid: String = ""
		if sim_or_units is Object and is_instance_valid(sim_or_units) and (sim_or_units as Object).has_method("get_faction_archetype") and slot_idx >= 0:
			fid = str((sim_or_units as Object).call("get_faction_archetype", slot_idx))
		elif u.has("faction_id"):
			fid = str(u["faction_id"])
		elif slot_idx >= 0 and slot_idx < match_factions.size():
			fid = match_factions[slot_idx]
		if not _match_faction_set.has(fid) or not _manifests.has(fid):
			continue

		var m: Dictionary = _manifests[fid]
		var tub: Variant = m.get("tech_unlock_buildings", {})
		var b_spec: String = str(u.get("spec_id", ""))
		var b_aid: String = str(u.get("asset_id", ""))
		var b_role: String = str(u.get("role", "")).to_lower()
		var b_tier: int = int(u.get("tier", 1))

		# Check explicit manifest `tech_unlock_buildings` mapping (`"2": [...], "3": [...]`).
		if tub is Dictionary:
			for tk_raw in (tub as Dictionary).keys():
				var target_t: int = int(str(tk_raw))
				var triggers: Variant = (tub as Dictionary)[tk_raw]
				if triggers is Array:
					var tr_arr: Array = triggers
					var matched: bool = tr_arr.has(b_spec) if not b_spec.is_empty() else (not b_aid.is_empty() and tr_arr.has(b_aid))
					if matched:
						queued_total += queue_faction_tier(fid, target_t)

		# Proactive Tier K -> Tier K+1 fallback via role/tier/unlocks_tags.
		if b_role == "tech":
			var next_t: int = clampi(b_tier + 1, 2, 3)
			if b_tier >= 2:
				queued_total += queue_faction_tier(fid, b_tier)
			queued_total += queue_faction_tier(fid, next_t)
	return queued_total


func step_streaming_budget(max_per_frame: int = DEFAULT_MAX_PER_FRAME) -> int:
	var budget: int = maxi(0, max_per_frame)
	if budget == 0 or _pending_queue.is_empty():
		return 0
	var registered_now: int = 0
	while registered_now < budget and not _pending_queue.is_empty():
		var next_aid: String = _pending_queue[0]
		_pending_queue.remove_at(0)
		_pending_set.erase(next_aid)
		if _registered_assets.has(next_aid):
			continue
		if _register_now_internal(next_aid):
			registered_now += 1
	return registered_now


func ensure_asset_registered_now(asset_id: String) -> bool:
	if asset_id.is_empty() or asset_id.begins_with("__destr_"):
		return false
	if _batch_has_asset(asset_id):
		if not _registered_assets.has(asset_id):
			var info_c: Dictionary = _asset_catalog.get(asset_id, {"path": "", "faction": "shared", "tier": 1, "bytes": 0})
			_record_registered(
				asset_id,
				str(info_c.get("path", "")),
				str(info_c.get("faction", "shared")),
				int(info_c.get("tier", 1)),
				int(info_c.get("bytes", 0))
			)
		_dequeue(asset_id)
		return true
	return _register_now_internal(asset_id)


func is_asset_registered(asset_id: String) -> bool:
	return _registered_assets.has(asset_id) or _batch_has_asset(asset_id)


func get_faction_bytes(faction_id: String) -> int:
	return int(_per_faction_bytes.get(faction_id, 0))


func get_stats() -> Dictionary:
	return {
		"registered_count": _registered_assets.size(),
		"queued_count": _pending_queue.size(),
		"total_bytes": _total_bytes,
		"total_registered_bytes": _total_bytes,
		"per_faction_bytes": _per_faction_bytes.duplicate(true),
		"per_faction_assets": _per_faction_assets.duplicate(true),
		"match_factions": match_factions.duplicate(),
		"staged_tiers": _staged_tiers.duplicate(true),
	}
