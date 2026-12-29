@tool
class_name RtsFactionDB
extends RefCounted

## VoxelStack Studio v1.5.4 — Pure-int64 Data-Driven 3-Faction Tech & Combat Database (`vsfactions/1`)
##
## - Quantizes ALL JSON specs strictly once at load time into pure `int64` (`Q10` / ticks / masks).
## - Includes built-in `"legacy_skirmish"` compatibility profile preserving 100% G16 / G21 / G22 parity.
## - Eliminates hardcoded unit/building/part-rig/clip-table branches from `RtsUnitSim.gd`.

const Q10 := 1024
const LEGACY_FACTION_ID := "legacy_skirmish"
const DEFAULT_JSON_PATH := "res://rts_template/data/factions_v1.json"

const WEAPON_DIRECT := 0
const WEAPON_ARTILLERY := 1
const WEAPON_AA_HOMING := 2

const DOMAIN_MASK_GROUND := 1
const DOMAIN_MASK_AMPHIBIOUS := 2
const DOMAIN_MASK_AIR := 4
const DOMAIN_MASK_ALL := 7

var schema_id: String = "vsfactions/1"
var factions: Dictionary = {} # faction_id -> quantized Dictionary
var abilities: Dictionary = {} # ability_id -> quantized Dictionary
var part_rigs: Dictionary = {} # asset_id -> Dictionary
var clip_tables: Dictionary = {} # asset_id -> Dictionary


static func _to_q10(v: Variant, fallback_vox: float = 0.0) -> int:
	if v == null:
		return int(round(fallback_vox * float(Q10)))
	return int(round(float(v) * float(Q10)))


static func _str_array(raw: Variant) -> Array[String]:
	var out: Array[String] = []
	if raw is Array:
		for item in (raw as Array):
			out.append(str(item))
	return out


func _init() -> void:
	_register_legacy_profile()


func load_default() -> bool:
	_register_legacy_profile()
	var script_obj: Script = get_script() as Script
	var candidates: Array[String] = []
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("data/factions_v1.json"))
	candidates.append(DEFAULT_JSON_PATH)
	for cand in candidates:
		if FileAccess.file_exists(cand):
			return load_from_file(cand)
	return false


func load_from_file(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var txt: String = FileAccess.get_file_as_string(path)
	if txt.is_empty():
		return false
	var parsed: Variant = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return false
	return load_from_dict(parsed as Dictionary)


func load_from_dict(raw: Dictionary) -> bool:
	_register_legacy_profile()
	if str(raw.get("schema", "")) != "vsfactions/1":
		return false
	schema_id = "vsfactions/1"

	var raw_rigs: Variant = raw.get("part_rigs", {})
	if raw_rigs is Dictionary:
		for aid in (raw_rigs as Dictionary).keys():
			var rv: Variant = raw_rigs[aid]
			if not (rv is Dictionary):
				continue
			var rd: Dictionary = (rv as Dictionary).duplicate(true)
			rd["death_crater_r_q10"] = _to_q10(rd.get("death_crater_r_vox", 0.0))
			rd["death_crater_depth_q10"] = _to_q10(rd.get("death_crater_depth_vox", 0.0))
			rd["env_emitter_radius_q10"] = _to_q10(rd.get("env_emitter_radius_vox", 0.0))
			if rd.has("env_emitter_type"):
				rd["env_emitter_type"] = int(rd["env_emitter_type"])
			if rd.has("half_track_w"):
				rd["half_track_w"] = float(rd.get("half_track_w", 9.0))
			part_rigs[str(aid)] = rd

	var raw_clips: Variant = raw.get("clip_tables", {})
	if raw_clips is Dictionary:
		for aid in (raw_clips as Dictionary).keys():
			var cv: Variant = raw_clips[aid]
			if not (cv is Dictionary):
				continue
			clip_tables[str(aid)] = (cv as Dictionary).duplicate(true)

	var raw_ab: Variant = raw.get("abilities", {})
	if raw_ab is Dictionary:
		for ab_id in (raw_ab as Dictionary).keys():
			var av: Variant = raw_ab[ab_id]
			if not (av is Dictionary):
				continue
			var ad: Dictionary = av
			abilities[str(ab_id)] = {
				"id": str(ad.get("id", ab_id)),
				"label": str(ad.get("label", ab_id)),
				"cooldown_ticks": maxi(1, int(ad.get("cooldown_ticks", 300))),
				"duration_ticks": maxi(0, int(ad.get("duration_ticks", 180))),
				"radius_q10": maxi(0, _to_q10(ad.get("radius_vox", 64.0))),
				"range_q10": maxi(0, _to_q10(ad.get("range_vox", 0.0))),
				"heal_q10": maxi(0, _to_q10(ad.get("heal_hp", 0.0))),
				"status_tint": str(ad.get("status_tint", "")),
				"vfx_kind": str(ad.get("vfx_kind", ab_id)),
				"audio_kind": str(ad.get("audio_kind", "ability")),
			}

	var raw_factions: Variant = raw.get("factions", {})
	if raw_factions is Dictionary:
		for fid in (raw_factions as Dictionary).keys():
			var fv: Variant = raw_factions[fid]
			if not (fv is Dictionary):
				continue
			var fd: Dictionary = fv
			factions[str(fid)] = _quantize_faction(str(fid), fd)
	return true


func _quantize_unit(raw: Dictionary, ucode: int) -> Dictionary:
	var aid: String = str(raw.get("asset_id", "grizzly"))
	var spec_id: String = str(raw.get("spec_id", aid))
	var dom: int = int(raw.get("domain", 0))
	var hp_q10: int = maxi(1024, int(raw["hp_q10"]) if raw.has("hp_q10") else _to_q10(raw.get("hp_vox", 160.0)))
	var spd_q10: int = maxi(0, int(raw["speed_q10"]) if raw.has("speed_q10") else _to_q10(raw.get("speed_vox", 32.0)))
	var vis_q10: int = maxi(0, int(raw["vision_r_q10"]) if raw.has("vision_r_q10") else _to_q10(raw.get("vision_r_vox", 128.0)))
	var rng_q10: int = maxi(0, int(raw["range_r_q10"]) if raw.has("range_r_q10") else _to_q10(raw.get("range_r_vox", 80.0)))
	var min_rng_q10: int = clampi(int(raw["min_range_q10"]) if raw.has("min_range_q10") else _to_q10(raw.get("min_range_vox", 0.0)), 0, rng_q10)
	var dmg_q10: int = maxi(0, int(raw["damage_q10"]) if raw.has("damage_q10") else _to_q10(raw.get("damage_vox", 20.0)))
	var rad_q10: int = maxi(1024, int(raw["radius_q10"]) if raw.has("radius_q10") else _to_q10(raw.get("radius_vox", 11.0)))
	return {
		"code": ucode,
		"spec_id": spec_id,
		"display_name": str(raw.get("display_name", spec_id)),
		"asset_id": aid,
		"role": str(raw.get("role", "vehicle")),
		"tier": clampi(int(raw.get("tier", 1)), 1, 3),
		"is_static_building": false,
		"cost_i64": maxi(0, int(raw.get("cost_i64", 100))),
		"build_ticks": maxi(1, int(raw.get("build_ticks", 120))),
		"domain": dom,
		"caster_layer": int(raw.get("caster_layer", 1 if dom == 2 else 0)),
		"speed_q10": spd_q10,
		"hp_q10": hp_q10,
		"vision_r_q10": vis_q10,
		"range_r_q10": rng_q10,
		"min_range_q10": min_rng_q10,
		"damage_q10": dmg_q10,
		"reload_base_ticks": maxi(6, int(raw.get("reload_base_ticks", 24))),
		"weapon_type": int(raw.get("weapon_type", WEAPON_DIRECT)),
		"target_domains_mask": int(raw.get("target_domains_mask", DOMAIN_MASK_ALL)),
		"proj_speed_q10": _to_q10(raw.get("proj_speed_vox", 112.0)),
		"arc_h_q10": _to_q10(raw.get("arc_h_vox", 48.0)),
		"arc_min_q10": _to_q10(raw.get("arc_min_vox", 20.0)),
		"turn_blend_q10": clampi(int(raw.get("turn_blend_q10", 256)), 64, 512),
		"splash_r_cells": clampi(int(raw.get("splash_r_cells", 0)), 0, 8),
		"blast_p_q10": _to_q10(raw.get("blast_p_vox", 0.0)),
		"crater_r_q10": _to_q10(raw.get("crater_r_vox", 0.0)),
		"use_stealth": bool(raw.get("use_stealth", false)),
		"radius_q10": rad_q10,
		"footprint_half_q10": 0,
		"power_output_i64": 0,
		"power_drain_i64": 0,
		"requires_power": false,
		"prereq_tags": _str_array(raw.get("prereq_tags", [])),
		"unlocks_tags": _str_array(raw.get("unlocks_tags", [])),
		"ability_id": str(raw.get("ability_id", "")),
	}


func _quantize_building(raw: Dictionary, bcode: int) -> Dictionary:
	var aid: String = str(raw.get("asset_id", "power_factory"))
	var spec_id: String = str(raw.get("spec_id", aid))
	var hp_q10: int = maxi(1024, int(raw["hp_q10"]) if raw.has("hp_q10") else _to_q10(raw.get("hp_vox", 1000.0)))
	var vis_q10: int = maxi(0, int(raw["vision_r_q10"]) if raw.has("vision_r_q10") else _to_q10(raw.get("vision_r_vox", 160.0)))
	var rng_q10: int = maxi(0, int(raw["range_r_q10"]) if raw.has("range_r_q10") else _to_q10(raw.get("range_r_vox", 0.0)))
	var dmg_q10: int = maxi(0, int(raw["damage_q10"]) if raw.has("damage_q10") else _to_q10(raw.get("damage_vox", 0.0)))
	var fp_q10: int = maxi(0, int(raw["footprint_half_q10"]) if raw.has("footprint_half_q10") else _to_q10(raw.get("footprint_half_vox", 40.0)))
	var rad_q10: int = maxi(1024, int(raw["radius_q10"]) if raw.has("radius_q10") else _to_q10(raw.get("radius_vox", 48.0)))
	return {
		"code": bcode,
		"spec_id": spec_id,
		"display_name": str(raw.get("display_name", spec_id)),
		"asset_id": aid,
		"role": str(raw.get("role", "factory")),
		"tier": clampi(int(raw.get("tier", 1)), 1, 3),
		"is_static_building": true,
		"cost_i64": maxi(0, int(raw.get("cost_i64", 500))),
		"build_ticks": 1,
		"domain": 0,
		"caster_layer": 0,
		"speed_q10": 0,
		"hp_q10": hp_q10,
		"vision_r_q10": vis_q10,
		"range_r_q10": rng_q10,
		"min_range_q10": 0,
		"damage_q10": dmg_q10,
		"reload_base_ticks": maxi(6, int(raw.get("reload_base_ticks", 36))),
		"weapon_type": int(raw.get("weapon_type", WEAPON_DIRECT)),
		"target_domains_mask": int(raw.get("target_domains_mask", DOMAIN_MASK_ALL)),
		"proj_speed_q10": _to_q10(raw.get("proj_speed_vox", 128.0)),
		"arc_h_q10": _to_q10(raw.get("arc_h_vox", 40.0)),
		"arc_min_q10": _to_q10(raw.get("arc_min_vox", 16.0)),
		"turn_blend_q10": clampi(int(raw.get("turn_blend_q10", 256)), 64, 512),
		"splash_r_cells": clampi(int(raw.get("splash_r_cells", 0)), 0, 8),
		"blast_p_q10": _to_q10(raw.get("blast_p_vox", 0.0)),
		"crater_r_q10": _to_q10(raw.get("crater_r_vox", 0.0)),
		"use_stealth": false,
		"radius_q10": rad_q10,
		"footprint_half_q10": fp_q10,
		"power_output_i64": maxi(0, int(raw.get("power_output_i64", 0))),
		"power_drain_i64": maxi(0, int(raw.get("power_drain_i64", 0))),
		"requires_power": bool(raw.get("requires_power", false)),
		"prereq_tags": _str_array(raw.get("prereq_tags", [])),
		"unlocks_tags": _str_array(raw.get("unlocks_tags", [])),
		"ability_id": str(raw.get("ability_id", "")),
	}


func _quantize_faction(fid: String, raw: Dictionary) -> Dictionary:
	var rgb_arr: Variant = raw.get("team_color_rgb8", [61, 173, 234])
	var rgb8 := PackedInt32Array([61, 173, 234])
	if rgb_arr is Array and (rgb_arr as Array).size() >= 3:
		rgb8[0] = clampi(int(rgb_arr[0]), 0, 255)
		rgb8[1] = clampi(int(rgb_arr[1]), 0, 255)
		rgb8[2] = clampi(int(rgb_arr[2]), 0, 255)

	var b_list: Array[Dictionary] = []
	var b_by_code: Dictionary = {}
	var b_by_id: Dictionary = {}
	var raw_b: Variant = raw.get("buildings", [])
	if raw_b is Array:
		for i in range((raw_b as Array).size()):
			var qd: Dictionary = _quantize_building(raw_b[i], i)
			b_list.append(qd)
			b_by_code[i] = qd
			b_by_id[str(qd["spec_id"])] = qd

	var u_list: Array[Dictionary] = []
	var u_by_code: Dictionary = {}
	var u_by_id: Dictionary = {}
	var u_by_asset: Dictionary = {}
	var raw_u: Variant = raw.get("units", [])
	if raw_u is Array:
		for i in range((raw_u as Array).size()):
			var qu: Dictionary = _quantize_unit(raw_u[i], i)
			u_list.append(qu)
			u_by_code[i] = qu
			u_by_id[str(qu["spec_id"])] = qu
			if not u_by_asset.has(str(qu["asset_id"])):
				u_by_asset[str(qu["asset_id"])] = qu

	var sb_list: Array[Dictionary] = []
	if raw.get("starting_buildings") is Array:
		for sb in (raw["starting_buildings"] as Array):
			sb_list.append({
				"spec_id": str(sb.get("spec_id", "")),
				"ox_q10": _to_q10(sb.get("ox_vox", 0.0)),
				"oy_q10": _to_q10(sb.get("oy_vox", 0.0)),
			})

	var su_list: Array[Dictionary] = []
	if raw.get("starting_units") is Array:
		for su in (raw["starting_units"] as Array):
			su_list.append({
				"spec_id": str(su.get("spec_id", "")),
				"ox_q10": _to_q10(su.get("ox_vox", 0.0)),
				"oy_q10": _to_q10(su.get("oy_vox", 0.0)),
			})

	return {
		"id": fid,
		"display_name": str(raw.get("display_name", fid)),
		"team_color_rgb8": rgb8,
		"team_color": Color(float(rgb8[0]) / 255.0, float(rgb8[1]) / 255.0, float(rgb8[2]) / 255.0, 1.0),
		"starting_credits": maxi(0, int(raw.get("starting_credits", 1000))),
		"starting_buildings": sb_list,
		"starting_units": su_list,
		"buildings": b_list,
		"buildings_by_code": b_by_code,
		"buildings_by_id": b_by_id,
		"units": u_list,
		"units_by_code": u_by_code,
		"units_by_id": u_by_id,
		"units_by_asset": u_by_asset,
	}


func _register_legacy_profile() -> void:
	if part_rigs.is_empty():
		part_rigs = {
			"grizzly": {"turret_part": "grizzly-turret", "muzzle_socket": "muzzle_0", "fire_audio_kind": "fire", "death_crater_r_q10": 16384, "death_crater_depth_q10": 4096, "wreck_part_id": "grizzly-turret", "env_emitter_type": 0, "env_emitter_radius_q10": 12288, "half_track_w": 8.5},
			"gunship": {"rotor_part": "gunship-rotor", "rotor_blur": 0.85, "muzzle_socket": "muzzle_0", "fire_audio_kind": "laser", "env_emitter_type": 2, "env_emitter_radius_q10": 36864},
			"mech_walker": {"legs_part": "mech-legs", "torso_part": "mech-torso", "muzzle_socket": "muzzle_0", "fire_audio_kind": "laser", "env_emitter_type": 0, "env_emitter_radius_q10": 10240, "half_track_w": 6.5},
			"trooper": {"muzzle_socket": "muzzle_0", "fire_audio_kind": "fire", "fire_clip": "fire"},
			"hover_skiff": {"muzzle_socket": "muzzle_0", "fire_audio_kind": "fire", "env_emitter_type": 1, "env_emitter_radius_q10": 12288, "half_track_w": 5.5},
			"power_factory": {"muzzle_socket": "muzzle_0", "fire_audio_kind": "fire"},
		}
	if clip_tables.is_empty():
		clip_tables = {
			"trooper": {
				"idle": {"start": 0, "count": 2, "ticks_per_frame": 15, "loop": true, "shadow_stride": 2},
				"walk": {"start": 2, "count": 6, "ticks_per_frame": 6, "loop": true, "shadow_stride": 2},
				"fire": {"start": 8, "count": 4, "ticks_per_frame": 6, "loop": true, "shadow_stride": 1},
				"die":  {"start": 12, "count": 4, "ticks_per_frame": 8, "loop": false, "shadow_stride": 1},
			},
			"mech_walker": {
				"walk": {"start": 0, "count": 6, "ticks_per_frame": 7, "loop": true, "shadow_stride": 2},
				"idle": {"start": 0, "count": 1, "ticks_per_frame": 30, "loop": true, "shadow_stride": 1},
			},
		}

	var leg_raw := {
		"display_name": "Legacy Skirmish",
		"team_color_rgb8": [61, 173, 245],
		"starting_credits": 1000,
		"buildings": [
			{
				"spec_id": "power_factory", "display_name": "Power Factory", "asset_id": "power_factory",
				"role": "factory", "tier": 1, "cost_i64": 500, "hp_q10": 1024000, "vision_r_q10": 163840,
				"range_r_q10": 0, "footprint_half_q10": 40960, "radius_q10": 49152,
				"power_output_i64": 100, "power_drain_i64": 0, "requires_power": false,
				"prereq_tags": [], "unlocks_tags": ["power", "factory", "radar"],
			}
		],
		"units": [
			{"spec_id": "trooper", "display_name": "Trooper", "asset_id": "trooper", "role": "infantry", "tier": 1, "cost_i64": 100, "build_ticks": 90, "domain": 0, "speed_q10": 22528, "hp_q10": 92160, "vision_r_q10": 114688, "range_r_q10": 57344, "damage_q10": 12288, "reload_base_ticks": 24, "radius_q10": 6144, "use_stealth": true},
			{"spec_id": "grizzly", "display_name": "Tank", "asset_id": "grizzly", "role": "vehicle", "tier": 1, "cost_i64": 300, "build_ticks": 150, "domain": 0, "speed_q10": 36864, "hp_q10": 327680, "vision_r_q10": 147456, "range_r_q10": 81920, "damage_q10": 24576, "reload_base_ticks": 45, "radius_q10": 14336, "use_stealth": false},
			{"spec_id": "mech_walker", "display_name": "Mech", "asset_id": "mech_walker", "role": "vehicle", "tier": 1, "cost_i64": 400, "build_ticks": 180, "domain": 0, "speed_q10": 26624, "hp_q10": 430080, "vision_r_q10": 147456, "range_r_q10": 90112, "damage_q10": 20480, "reload_base_ticks": 24, "radius_q10": 11264, "use_stealth": false},
			{"spec_id": "hover_skiff", "display_name": "Skiff", "asset_id": "hover_skiff", "role": "vehicle", "tier": 1, "cost_i64": 200, "build_ticks": 120, "domain": 1, "speed_q10": 43008, "hp_q10": 204800, "vision_r_q10": 147456, "range_r_q10": 73728, "damage_q10": 20480, "reload_base_ticks": 24, "radius_q10": 11264, "use_stealth": true},
			{"spec_id": "gunship", "display_name": "Gunship", "asset_id": "gunship", "role": "aircraft", "tier": 1, "cost_i64": 350, "build_ticks": 160, "domain": 2, "caster_layer": 1, "speed_q10": 53248, "hp_q10": 266240, "vision_r_q10": 163840, "range_r_q10": 98304, "damage_q10": 20480, "reload_base_ticks": 24, "radius_q10": 11264, "use_stealth": false},
		],
	}
	factions[LEGACY_FACTION_ID] = _quantize_faction(LEGACY_FACTION_ID, leg_raw)


func has_faction(arch_id: String) -> bool:
	return factions.has(arch_id)


func get_faction(arch_id: String) -> Dictionary:
	return factions.get(arch_id, factions[LEGACY_FACTION_ID])


func get_faction_color(arch_id: String, slot: int) -> Color:
	if arch_id == LEGACY_FACTION_ID:
		if slot == 0:
			return Color(0.24, 0.68, 0.96)
		elif slot == 1:
			return Color(0.92, 0.28, 0.22)
		return Color(0.91, 0.72, 0.16)
	var fd: Dictionary = get_faction(arch_id)
	return fd.get("team_color", Color(0.24, 0.68, 0.96))


func get_unit_spec_by_code(arch_id: String, ucode: int) -> Dictionary:
	var fd: Dictionary = get_faction(arch_id)
	var by_c: Dictionary = fd["units_by_code"]
	return by_c.get(ucode, {})


func get_building_spec_by_code(arch_id: String, bcode: int) -> Dictionary:
	var fd: Dictionary = get_faction(arch_id)
	var by_c: Dictionary = fd["buildings_by_code"]
	return by_c.get(bcode, {})


func get_spec_by_id(arch_id: String, spec_id: String) -> Dictionary:
	var fd: Dictionary = get_faction(arch_id)
	if (fd["units_by_id"] as Dictionary).has(spec_id):
		return fd["units_by_id"][spec_id]
	if (fd["buildings_by_id"] as Dictionary).has(spec_id):
		return fd["buildings_by_id"][spec_id]
	if (fd["units_by_asset"] as Dictionary).has(spec_id):
		return fd["units_by_asset"][spec_id]
	return {}


func get_unit_code_by_spec_or_asset(arch_id: String, key: String) -> int:
	var fd: Dictionary = get_faction(arch_id)
	if (fd["units_by_id"] as Dictionary).has(key):
		return int(fd["units_by_id"][key]["code"])
	if (fd["units_by_asset"] as Dictionary).has(key):
		return int(fd["units_by_asset"][key]["code"])
	return -1


func get_building_code_by_spec_or_asset(arch_id: String, key: String) -> int:
	var fd: Dictionary = get_faction(arch_id)
	if (fd["buildings_by_id"] as Dictionary).has(key):
		return int(fd["buildings_by_id"][key]["code"])
	for bd in (fd["buildings"] as Array):
		if str(bd["asset_id"]) == key:
			return int(bd["code"])
	return -1


func get_faction_units(arch_id: String) -> Array[Dictionary]:
	return get_faction(arch_id)["units"]


func get_faction_buildings(arch_id: String) -> Array[Dictionary]:
	return get_faction(arch_id)["buildings"]


func get_part_rig(asset_id: String) -> Dictionary:
	return part_rigs.get(asset_id, {})


func get_clip_table(asset_id: String) -> Dictionary:
	return clip_tables.get(asset_id, {})


func get_ability_spec(ability_id: String) -> Dictionary:
	return abilities.get(ability_id, {})
