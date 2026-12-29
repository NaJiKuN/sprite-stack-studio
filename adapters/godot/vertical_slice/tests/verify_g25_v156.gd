@tool
extends RefCounted

## VoxelStack Studio v1.5.6 — Gate G25-v156 (aliases G25, G25-V160) Verification
## G25-CPU-UNIQUE-ROSTER, G25-CPU-LOBBY-REPLAY (Headless), and G25-VK-UNIQUE-3FFA (Live Vulkan + Captures).

const _FactionDB := preload("res://rts_template/RtsFactionDB.gd")
const _Journal := preload("res://rts_template/RtsCommandJournal.gd")
const _VsvoxLoader := preload("res://voxel_path_b/VsvoxLoader.gd")

const RTS_SCENE_PATH := "res://rts_template/RtsStarterScene.tscn"
const LOBBY_SCENE_PATH := "res://rts_template/RtsMatchLobbyScene.tscn"
const RTS_ROOT_SCRIPT_PATH := "res://rts_template/RtsGameRoot.gd"
const DESERT_MAP_PATH := "res://rts_template/maps/desert_canyon.vsmap.json"
const ARCTIC_MAP_PATH := "res://rts_template/maps/arctic_ridge.vsmap.json"
const ASSETS_DIR := "res://vertical_slice/assets"
const MANIFESTS_DIR := "res://vertical_slice/assets/match_manifests"

const FACTIONS: Array[String] = ["vanguard", "synapse", "nomad"]
const LEGACY_IDS: Array[String] = [
	"grizzly", "gunship", "mech_walker", "trooper", "hover_skiff", "power_factory",
	"grizzly_v2", "power_factory_128",
]
const LEGACY_PART_RIGS: Array[String] = [
	"grizzly", "gunship", "mech_walker", "trooper", "hover_skiff", "power_factory",
]
const LEGACY_VSVOX_FILES: Dictionary = {
	"grizzly": "grizzly_v2.vsvox",
	"gunship": "gunship.vsvox",
	"mech_walker": "mech_walker.vsvox",
	"trooper": "trooper.vsvox",
	"hover_skiff": "hover_skiff.vsvox",
	"power_factory": "power_factory_128.vsvox",
}
const LEGACY_CLIP_TABLES: Array[String] = ["trooper", "mech_walker"]

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _vk_phase: int = 0
var _vk_tick: int = 0
var _rts_root: Control = null
var _tmp_replay_dirs: Array[String] = []
var _vk_replay_dir: String = ""
var _vk_baseline_orphans: int = 0

var _g25_combat_dc: int = 999
var _g25_strat_dc: int = 999
var _g25_imp_sb: int = 0
var _g25_shd_sb: int = 0
var _g25_lockstep_hash: int = 0
var _g25_blue_px: int = 0
var _g25_crimson_px: int = 0
var _g25_gold_px: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


static func _wrap_vsrs_v2(raw: PackedByteArray) -> PackedByteArray:
	var chk: int = _Journal.fnv1a_32_bytes(raw)
	var comp: PackedByteArray = raw.compress(FileAccess.COMPRESSION_DEFLATE)
	var hdr := StreamPeerBuffer.new()
	hdr.big_endian = false
	hdr.put_data("VSRS".to_ascii_buffer())
	hdr.put_u32(2)
	hdr.put_u32(raw.size())
	hdr.put_u32(chk)
	hdr.put_u32(comp.size())
	var out: PackedByteArray = hdr.data_array
	out.append_array(comp)
	return out


static func _rm_dir_recursive(abs_dir: String) -> void:
	if abs_dir.is_empty() or not DirAccess.dir_exists_absolute(abs_dir):
		return
	var da := DirAccess.open(abs_dir)
	if da == null:
		return
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if fn != "." and fn != "..":
			var p: String = abs_dir.path_join(fn)
			if da.current_is_dir():
				_rm_dir_recursive(p)
			else:
				DirAccess.remove_absolute(p)
		fn = da.get_next()
	da.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


func _cleanup_tmp_dirs() -> void:
	for d in _tmp_replay_dirs:
		_rm_dir_recursive(d)
	_tmp_replay_dirs.clear()
	if not _vk_replay_dir.is_empty():
		_rm_dir_recursive(_vk_replay_dir)
		_vk_replay_dir = ""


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


static func _dispose_rts_root_node(r_node: Control) -> void:
	if r_node == null or not is_instance_valid(r_node):
		return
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


func _dispose_rts_root_sync() -> void:
	if _rts_root != null:
		var r_node: Control = _rts_root
		_rts_root = null
		_dispose_rts_root_node(r_node)


func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	_assert_fn = assert_cb
	_root_node = root_node
	_test_g25_cpu_unique_roster()
	_test_g25_cpu_lobby_replay()
	_cleanup_tmp_dirs()
	_root_node = null
	_assert_fn = Callable()


func _test_g25_cpu_unique_roster() -> void:
	var db := _FactionDB.new()
	_assert_true(db.load_default(), "G25-CPU-UNIQUE-ROSTER failed to load factions_v1.json")

	# 1. Verify all 6 legacy part_rigs and 2 legacy clip_tables remain intact
	for lrig in LEGACY_PART_RIGS:
		_assert_true(db.part_rigs.has(lrig), "G25-CPU-UNIQUE-ROSTER missing legacy part_rig '%s'" % lrig)
	for lclip in LEGACY_CLIP_TABLES:
		_assert_true(db.clip_tables.has(lclip), "G25-CPU-UNIQUE-ROSTER missing legacy clip_table '%s'" % lclip)

	# 1b. Verify Tier-3 heavy mech visual scale stays within [1.25, 1.35]
	for mech_id in ["vg_siege_mech", "sy_aegis_walker"]:
		var m_rig: Dictionary = db.get_part_rig(mech_id)
		var m_sc: float = float(m_rig.get("model_scale", 1.0))
		_assert_true(m_sc >= 1.25 and m_sc <= 1.35, "G25-CPU-UNIQUE-ROSTER '%s' model_scale=%.3f outside [1.25, 1.35]" % [mech_id, m_sc])

	# 2. Verify match_manifests/*.json exist
	for mname in ["vanguard", "synapse", "nomad", "shared"]:
		var mp: String = MANIFESTS_DIR.path_join(mname + ".json")
		_assert_true(FileAccess.file_exists(mp), "G25-CPU-UNIQUE-ROSTER missing manifest: %s" % mp)

	# 3. Verify 30 unique asset_ids (10 per faction, 0 shared placeholders, 0 legacy IDs)
	var seen_global: Dictionary = {}
	var all_aids: Array[String] = []
	for fid in FACTIONS:
		_assert_true(db.has_faction(fid), "G25-CPU-UNIQUE-ROSTER missing faction '%s'" % fid)
		var f_seen: Dictionary = {}
		var fd: Dictionary = db.get_faction(fid)
		var combined: Array = []
		combined.append_array(fd.get("buildings", []) as Array)
		combined.append_array(fd.get("units", []) as Array)
		for spec_raw in combined:
			var spec: Dictionary = spec_raw as Dictionary
			var aid: String = str(spec.get("asset_id", "")).strip_edges()
			_assert_true(not aid.is_empty(), "G25-CPU-UNIQUE-ROSTER empty asset_id in '%s'" % fid)
			_assert_true(not LEGACY_IDS.has(aid), "G25-CPU-UNIQUE-ROSTER legacy asset_id '%s' found in '%s'" % [aid, fid])
			_assert_true(not f_seen.has(aid), "G25-CPU-UNIQUE-ROSTER duplicate asset_id '%s' inside '%s'" % [aid, fid])
			_assert_true(not seen_global.has(aid), "G25-CPU-UNIQUE-ROSTER shared placeholder asset_id '%s' across '%s' and '%s'" % [aid, str(seen_global.get(aid, "")), fid])
			f_seen[aid] = true
			seen_global[aid] = fid
			all_aids.append(aid)
		_assert_true(f_seen.size() == 10, "G25-CPU-UNIQUE-ROSTER faction '%s' expected 10 unique assets, got %d" % [fid, f_seen.size()])

	_assert_true(all_aids.size() == 30 and seen_global.size() == 30, "G25-CPU-UNIQUE-ROSTER expected 30 distinct assets across 3 factions, got %d" % seen_global.size())

	# 4. Verify all 30 .vsvox + .vsvox.json exist, decode cleanly, and match part_rigs + clip_tables
	var decoded_ok: int = 0
	for aid in all_aids:
		var vsvox_p: String = ASSETS_DIR.path_join(aid + ".vsvox")
		var json_p: String = ASSETS_DIR.path_join(aid + ".vsvox.json")
		_assert_true(FileAccess.file_exists(vsvox_p), "G25-CPU-UNIQUE-ROSTER missing binary: %s" % vsvox_p)
		_assert_true(FileAccess.file_exists(json_p), "G25-CPU-UNIQUE-ROSTER missing metadata: %s" % json_p)
		if not FileAccess.file_exists(vsvox_p):
			continue
		var dec: Dictionary = _VsvoxLoader.load_vsvox(vsvox_p, false, false)
		_assert_true(not dec.is_empty(), "G25-CPU-UNIQUE-ROSTER failed to decode: %s" % vsvox_p)
		if dec.is_empty():
			continue
		var parts: Array = dec.get("parts", [])
		_assert_true(parts.size() >= 1, "G25-CPU-UNIQUE-ROSTER '%s' has 0 parts" % aid)
		var part_ids: Dictionary = {}
		var max_frames: int = 1
		for p_raw in parts:
			var p: Dictionary = p_raw as Dictionary
			part_ids[str(p.get("id", ""))] = int(p.get("frame_count", 1))
			max_frames = maxi(max_frames, int(p.get("frame_count", 1)))

		# Verify part_rigs references exist in decoded parts
		var rig_d: Dictionary = db.get_part_rig(aid)
		for ref_key in ["turret_part", "legs_part", "torso_part", "rotor_part"]:
			if rig_d.has(ref_key):
				var ref_part: String = str(rig_d[ref_key]).strip_edges()
				if not ref_part.is_empty():
					_assert_true(part_ids.has(ref_part), "G25-CPU-UNIQUE-ROSTER '%s' part_rig.%s='%s' missing from .vsvox parts %s" % [aid, ref_key, ref_part, str(part_ids.keys())])
		var nsp: Variant = rig_d.get("no_shadow_parts", [])
		if nsp is Array:
			for np_raw in (nsp as Array):
				var np: String = str(np_raw).strip_edges()
				_assert_true(part_ids.has(np), "G25-CPU-UNIQUE-ROSTER '%s' no_shadow_parts '%s' missing from .vsvox parts %s" % [aid, np, str(part_ids.keys())])

		var sock_ids: Dictionary = {}
		var socks_raw: Variant = dec.get("sockets", [])
		if socks_raw is Array:
			for s_raw in (socks_raw as Array):
				if s_raw is Dictionary:
					sock_ids[str((s_raw as Dictionary).get("id", ""))] = true
		var mz_sock: String = str(rig_d.get("muzzle_socket", "")).strip_edges()
		if not mz_sock.is_empty():
			_assert_true(sock_ids.has(mz_sock), "G25-CPU-UNIQUE-ROSTER '%s' part_rig.muzzle_socket='%s' missing from .vsvox sockets %s" % [aid, mz_sock, str(sock_ids.keys())])

		# Verify clip_tables frame ranges fit within decoded part frames
		var clips_d: Dictionary = db.get_clip_table(aid)
		for cname in clips_d.keys():
			var cd: Dictionary = clips_d[cname] as Dictionary
			var c_start: int = int(cd.get("start", -1))
			var c_count: int = int(cd.get("count", 0))
			_assert_true(c_start >= 0 and c_count >= 1 and (c_start + c_count) <= max_frames, "G25-CPU-UNIQUE-ROSTER '%s' clip '%s' [%d..%d) exceeds max_frames=%d" % [aid, str(cname), c_start, c_start + c_count, max_frames])
		decoded_ok += 1

	# 4b. Verify legacy part_rigs muzzle_socket parity too (total 36 part_rigs!)
	var legacy_sock_checked: int = 0
	for lrig in LEGACY_PART_RIGS:
		var lfile: String = str(LEGACY_VSVOX_FILES.get(lrig, ""))
		var lv_p: String = ASSETS_DIR.path_join(lfile)
		_assert_true(FileAccess.file_exists(lv_p), "G25-CPU-UNIQUE-ROSTER missing legacy binary for socket check: %s" % lv_p)
		if not FileAccess.file_exists(lv_p):
			continue
		var ldec: Dictionary = _VsvoxLoader.load_vsvox(lv_p, false, false)
		_assert_true(not ldec.is_empty(), "G25-CPU-UNIQUE-ROSTER failed to decode legacy binary: %s" % lv_p)
		var l_sock_ids: Dictionary = {}
		var l_socks_raw: Variant = ldec.get("sockets", [])
		if l_socks_raw is Array:
			for ls_raw in (l_socks_raw as Array):
				if ls_raw is Dictionary:
					l_sock_ids[str((ls_raw as Dictionary).get("id", ""))] = true
		var l_mz: String = str(db.get_part_rig(lrig).get("muzzle_socket", "")).strip_edges()
		if not l_mz.is_empty():
			_assert_true(l_sock_ids.has(l_mz), "G25-CPU-UNIQUE-ROSTER legacy '%s' part_rig.muzzle_socket='%s' missing from .vsvox sockets %s" % [lrig, l_mz, str(l_sock_ids.keys())])
		legacy_sock_checked += 1

	_VsvoxLoader.clear_cache()
	print("PASS G25-CPU-UNIQUE-ROSTER: %d/30 unique decoded | %d/6 legacy sockets OK | 0 legacy/shared | 6 legacy rigs + 2 clip tables | 4 manifests | parts/clips OK" % [decoded_ok, legacy_sock_checked])


func _test_g25_cpu_lobby_replay() -> void:
	# 1. Verify scene defaults for RtsStarterScene vs RtsMatchLobbyScene
	var starter_scn: PackedScene = ResourceLoader.load(RTS_SCENE_PATH) as PackedScene
	var lobby_scn: PackedScene = ResourceLoader.load(LOBBY_SCENE_PATH) as PackedScene
	_assert_true(starter_scn != null and lobby_scn != null, "G25-CPU-LOBBY-REPLAY failed to load starter/lobby scenes")
	if starter_scn != null:
		var starter_inst: Control = starter_scn.instantiate() as Control
		_assert_true(starter_inst != null and bool(starter_inst.get("show_lobby_on_start")) == false, "G25-CPU-LOBBY-REPLAY RtsStarterScene must default show_lobby_on_start == false")
		if starter_inst != null:
			starter_inst.free()
	if lobby_scn != null:
		var lobby_inst: Control = lobby_scn.instantiate() as Control
		_assert_true(lobby_inst != null and bool(lobby_inst.get("show_lobby_on_start")) == true, "G25-CPU-LOBBY-REPLAY RtsMatchLobbyScene must default show_lobby_on_start == true")
		if lobby_inst != null:
			lobby_inst.free()

	if _root_node == null:
		_assert_true(false, "G25-CPU-LOBBY-REPLAY requires root_node")
		return

	var orphans_base: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var tmp_dir: String = "/tmp/vs_g25_replays_%d" % Time.get_ticks_usec()
	_tmp_replay_dirs.append(tmp_dir)
	DirAccess.make_dir_recursive_absolute(tmp_dir)

	var RootCls: GDScript = load(RTS_ROOT_SCRIPT_PATH) as GDScript
	var root_ctrl: Control = RootCls.new() as Control
	root_ctrl.replays_dir = tmp_dir
	_root_node.add_child(root_ctrl)
	if root_ctrl.lobby == null:
		root_ctrl._ready()
	root_ctrl.set_autopilot_enabled(false)

	# 2. Launch 3-FFA on desert_canyon via lobby.configure_and_launch(...)
	_assert_true(root_ctrl.lobby != null, "G25-CPU-LOBBY-REPLAY root_ctrl.lobby missing")
	if root_ctrl.lobby == null:
		_dispose_rts_root_node(root_ctrl)
		_rm_dir_recursive(tmp_dir)
		_tmp_replay_dirs.erase(tmp_dir)
		return
	root_ctrl.lobby.configure_and_launch(["vanguard", "synapse", "nomad"], DESERT_MAP_PATH, false)
	_assert_true(root_ctrl.sim.num_factions == 3, "G25-CPU-LOBBY-REPLAY expected 3 factions after launch, got %d" % root_ctrl.sim.num_factions)
	_assert_true(str(root_ctrl._map_path) == DESERT_MAP_PATH, "G25-CPU-LOBBY-REPLAY expected desert_canyon map, got %s" % str(root_ctrl._map_path))

	# 3. Deterministic player CMD_MOVE + 60 fixed sim ticks
	var mover_uid: int = -1
	var mover_x: int = 0
	var mover_y: int = 0
	for u in root_ctrl.sim.units:
		if bool(u["alive"]) and int(u["faction"]) == 0 and not bool(u["is_static_building"]):
			mover_uid = int(u["uid"])
			mover_x = int(u["x_q10"])
			mover_y = int(u["y_q10"])
			break
	_assert_true(mover_uid >= 0, "G25-CPU-LOBBY-REPLAY no friendly mobile unit found for CMD_MOVE")
	var moved_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
		root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_MOVE,
		PackedInt64Array([mover_x + 49152, mover_y + 32768, mover_uid])
	))
	_assert_true(moved_ok, "G25-CPU-LOBBY-REPLAY deterministic CMD_MOVE failed")
	for _t in range(60):
		root_ctrl.sim.step_fixed_tick()

	var expected_hash: int = root_ctrl.sim.compute_sim_lockstep_hash()
	var expected_tick: int = int(root_ctrl.sim.sim_tick)
	_g25_lockstep_hash = expected_hash

	# 4. Save replay bundle to isolated temp dir and verify files + meta keys
	var save_res: Dictionary = root_ctrl.save_replay_bundle_to_disk("g25_replay_check")
	_assert_true(bool(save_res.get("ok", false)), "G25-CPU-LOBBY-REPLAY save_replay_bundle_to_disk failed: %s" % str(save_res.get("error", "")))
	var vsrs_p: String = tmp_dir.path_join("g25_replay_check.vsrs")
	var vsrj_p: String = tmp_dir.path_join("g25_replay_check.vsrj")
	var meta_p: String = tmp_dir.path_join("g25_replay_check.meta.json")
	_assert_true(FileAccess.file_exists(vsrs_p) and FileAccess.file_exists(vsrj_p) and FileAccess.file_exists(meta_p), "G25-CPU-LOBBY-REPLAY missing saved .vsrs/.vsrj/.meta.json in %s" % tmp_dir)
	var meta_parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(meta_p)) if FileAccess.file_exists(meta_p) else null
	_assert_true(meta_parsed is Dictionary, "G25-CPU-LOBBY-REPLAY malformed meta.json")
	if meta_parsed is Dictionary:
		var md: Dictionary = meta_parsed
		_assert_true(md.has("initial_rng_seed") and md.has("match_cfg") and md.has("spawn_indices"), "G25-CPU-LOBBY-REPLAY meta.json missing required fields (keys=%s)" % str(md.keys()))

	# 5. Switch to 1v1 [vanguard, nomad] on arctic_ridge; check diagonal [0, 2] spawns & list_saved_replays
	root_ctrl.rebuild_match_rig(["vanguard", "nomad"], ARCTIC_MAP_PATH)
	_assert_true(root_ctrl.sim.num_factions == 2, "G25-CPU-LOBBY-REPLAY expected 2 factions after rebuild")
	var sp_arr: Array = root_ctrl.sim.active_spawn_indices
	_assert_true(sp_arr.size() == 2 and int(sp_arr[0]) == 0 and int(sp_arr[1]) == 2, "G25-CPU-LOBBY-REPLAY expected diagonal [0, 2] spawns on arctic_ridge, got %s" % str(sp_arr))
	var listed: Array[Dictionary] = root_ctrl.list_saved_replays()
	var found_stem: bool = false
	for item in listed:
		if str(item.get("stem", "")) == "g25_replay_check":
			found_stem = true
			break
	_assert_true(found_stem, "G25-CPU-LOBBY-REPLAY list_saved_replays() missing 'g25_replay_check'")

	# 6. Restore snapshot (.vsrs) -> exact sim_tick + lockstep_hash
	var snap_res: Dictionary = root_ctrl.load_saved_snapshot("g25_replay_check")
	_assert_true(bool(snap_res.get("ok", false)), "G25-CPU-LOBBY-REPLAY load_saved_snapshot failed: %s" % str(snap_res.get("error", "")))
	_assert_true(int(root_ctrl.sim.sim_tick) == expected_tick, "G25-CPU-LOBBY-REPLAY snapshot tick mismatch (%d != %d)" % [int(root_ctrl.sim.sim_tick), expected_tick])
	_assert_true(root_ctrl.sim.compute_sim_lockstep_hash() == expected_hash, "G25-CPU-LOBBY-REPLAY snapshot hash mismatch (%d != %d)" % [root_ctrl.sim.compute_sim_lockstep_hash(), expected_hash])

	# 7. Replay journal (.vsrj) from T=0 -> step expected_tick ticks -> exact lockstep_hash
	var rep_res: Dictionary = root_ctrl.play_saved_replay("g25_replay_check")
	_assert_true(bool(rep_res.get("ok", false)), "G25-CPU-LOBBY-REPLAY play_saved_replay failed: %s" % str(rep_res.get("error", "")))
	_assert_true(int(root_ctrl.sim.sim_tick) == 0 and bool(root_ctrl.sim.replay_mode), "G25-CPU-LOBBY-REPLAY play_saved_replay did not reset to T=0 in replay_mode")
	for _r in range(expected_tick):
		root_ctrl.sim.step_fixed_tick()
	var rep_hash: int = root_ctrl.sim.compute_sim_lockstep_hash()
	_assert_true(rep_hash == expected_hash, "G25-CPU-LOBBY-REPLAY replay hash mismatch (%d != %d)" % [rep_hash, expected_hash])

	# 7b. Negative replay stem, metadata validation & lobby/debug input isolation regressions
	var valid_vsrs: PackedByteArray = FileAccess.get_file_as_bytes(vsrs_p)
	var valid_vsrj: PackedByteArray = FileAccess.get_file_as_bytes(vsrj_p)
	var valid_meta: Dictionary = (JSON.parse_string(FileAccess.get_file_as_string(meta_p)) as Dictionary)
	var bad_cases: Array[Dictionary] = [
		{"stem": "evil", "meta": valid_meta.duplicate(true)},
		{"stem": "empty_meta", "meta": {}},
		{"stem": "bad_map", "meta": {"schema": "vsreplaymeta/1", "factions": ["vanguard", "synapse"], "map_path": "res://rts_template/maps/no_such_map.vsmap.json", "sim_tick": 5}},
		{"stem": "dotdot_map", "meta": {"schema": "vsreplaymeta/1", "factions": ["vanguard", "synapse"], "map_path": "res://rts_template/maps/../maps/desert_canyon.vsmap.json", "sim_tick": 5}},
		{"stem": "bad_facs", "meta": {"schema": "vsreplaymeta/1", "factions": ["bogus_faction", 123], "map_path": DESERT_MAP_PATH, "sim_tick": 5}},
		{"stem": "neg_tick", "meta": {"schema": "vsreplaymeta/1", "factions": ["vanguard", "synapse"], "map_path": DESERT_MAP_PATH, "sim_tick": -50}},
		{"stem": "huge_tick", "meta": {"schema": "vsreplaymeta/1", "factions": ["vanguard", "synapse"], "map_path": DESERT_MAP_PATH, "sim_tick": 999999999999}},
	]
	for bc in bad_cases:
		var bs: String = str(bc["stem"])
		var fm := FileAccess.open(tmp_dir.path_join(bs + ".meta.json"), FileAccess.WRITE)
		fm.store_string(JSON.stringify(bc["meta"]))
		fm.close()
		var fs_w := FileAccess.open(tmp_dir.path_join(bs + ".vsrs"), FileAccess.WRITE)
		fs_w.store_buffer(valid_vsrs)
		fs_w.close()
		var fj_w := FileAccess.open(tmp_dir.path_join(bs + ".vsrj"), FileAccess.WRITE)
		fj_w.store_buffer(valid_vsrj)
		fj_w.close()

	# Traversal stem MUST be rejected even when evil.* exists in replays_dir
	var tr_snap: Dictionary = root_ctrl.load_saved_snapshot("../evil")
	var tr_rep: Dictionary = root_ctrl.play_saved_replay("../evil")
	_assert_true(not bool(tr_snap.get("ok", false)) and not bool(tr_rep.get("ok", false)), "G25-CPU-LOBBY-REPLAY traversal stem '../evil' was not rejected")

	for bs_check in ["empty_meta", "bad_map", "dotdot_map", "bad_facs", "neg_tick", "huge_tick"]:
		var r_snap: Dictionary = root_ctrl.load_saved_snapshot(bs_check)
		var r_rep: Dictionary = root_ctrl.play_saved_replay(bs_check)
		_assert_true(not bool(r_snap.get("ok", false)), "G25-CPU-LOBBY-REPLAY load_saved_snapshot('%s') must fail" % bs_check)
		_assert_true(not bool(r_rep.get("ok", false)), "G25-CPU-LOBBY-REPLAY play_saved_replay('%s') must fail" % bs_check)
		_assert_true(int(root_ctrl.sim.sim_tick) == expected_tick and root_ctrl.sim.compute_sim_lockstep_hash() == expected_hash, "G25-CPU-LOBBY-REPLAY invalid bundle '%s' mutated active match" % bs_check)

	# Corrupt .vsrs must fail atomically WITHOUT mutating the running match
	var corrupt_vsrs: PackedByteArray = valid_vsrs.duplicate()
	corrupt_vsrs[corrupt_vsrs.size() - 1] = corrupt_vsrs[corrupt_vsrs.size() - 1] ^ 0xFF

	# Valid-CRC / valid-zlib malicious inner VSRS payloads:
	# (a) truncated 8-byte inner payload
	var raw_trunc8 := PackedByteArray()
	raw_trunc8.resize(8)
	raw_trunc8.fill(0)
	var parsed_valid: Dictionary = _Journal._parse_and_verify_snapshot(valid_vsrs)
	_assert_true(bool(parsed_valid.get("ok", false)), "G25-CPU-LOBBY-REPLAY valid_vsrs failed _parse_and_verify_snapshot")
	var valid_raw: PackedByteArray = parsed_valid.get("raw", PackedByteArray())
	# (b) corrupt inner num_factions = 99 (offset 48: vert_w/d=8 + 5*i64=40)
	var raw_bad_nf: PackedByteArray = valid_raw.duplicate()
	raw_bad_nf[48] = 99
	raw_bad_nf[49] = 0
	raw_bad_nf[50] = 0
	raw_bad_nf[51] = 0
	# (c) huge inner pr_cnt = 0x64726175
	var raw_huge_pr: PackedByteArray = valid_raw.duplicate()
	var scan_spb := StreamPeerBuffer.new()
	scan_spb.big_endian = false
	scan_spb.data_array = raw_huge_pr
	scan_spb.seek(48)
	var nf_scan: int = scan_spb.get_32()
	scan_spb.get_u8() # is_legacy_mode
	for _fs in range(nf_scan):
		var slen: int = scan_spb.get_u32()
		scan_spb.seek(scan_spb.get_position() + slen)
	scan_spb.seek(scan_spb.get_position() + 28) # slope_tan2(8)+water_block(8)+sun_az(4)+sun_tan_el(8)
	var pr_off: int = scan_spb.get_position()
	raw_huge_pr[pr_off] = 0x75
	raw_huge_pr[pr_off + 1] = 0x61
	raw_huge_pr[pr_off + 2] = 0x72
	raw_huge_pr[pr_off + 3] = 0x64

	var auto_before: bool = bool(root_ctrl.autopilot_enabled)
	var flipped_auto_meta: Dictionary = valid_meta.duplicate(true)
	flipped_auto_meta["autopilot"] = not auto_before

	var vsrs_bad_cases: Array[Dictionary] = [
		{"stem": "zero_vsrs", "bytes": PackedByteArray(), "meta": valid_meta},
		{"stem": "corrupt_vsrs_crc", "bytes": corrupt_vsrs, "meta": valid_meta},
		{"stem": "valid_crc_trunc8", "bytes": _wrap_vsrs_v2(raw_trunc8), "meta": flipped_auto_meta},
		{"stem": "valid_crc_bad_nf99", "bytes": _wrap_vsrs_v2(raw_bad_nf), "meta": flipped_auto_meta},
		{"stem": "valid_crc_huge_pr_cnt", "bytes": _wrap_vsrs_v2(raw_huge_pr), "meta": flipped_auto_meta},
	]
	for vbc in vsrs_bad_cases:
		var vs_stem: String = str(vbc["stem"])
		var fm_v := FileAccess.open(tmp_dir.path_join(vs_stem + ".meta.json"), FileAccess.WRITE)
		fm_v.store_string(JSON.stringify(vbc["meta"]))
		fm_v.close()
		var fs_v := FileAccess.open(tmp_dir.path_join(vs_stem + ".vsrs"), FileAccess.WRITE)
		fs_v.store_buffer(vbc["bytes"] as PackedByteArray)
		fs_v.close()
		var fj_v := FileAccess.open(tmp_dir.path_join(vs_stem + ".vsrj"), FileAccess.WRITE)
		fj_v.store_buffer(valid_vsrj)
		fj_v.close()
		var t0_ms: int = Time.get_ticks_msec()
		var vr_snap: Dictionary = root_ctrl.load_saved_snapshot(vs_stem)
		var dt_ms: int = Time.get_ticks_msec() - t0_ms
		_assert_true(not bool(vr_snap.get("ok", false)), "G25-CPU-LOBBY-REPLAY load_saved_snapshot('%s') must fail" % vs_stem)
		_assert_true(dt_ms < 500, "G25-CPU-LOBBY-REPLAY load_saved_snapshot('%s') took too long (%dms)" % [vs_stem, dt_ms])
		_assert_true(int(root_ctrl.sim.sim_tick) == expected_tick and bool(root_ctrl.autopilot_enabled) == auto_before and root_ctrl.sim.compute_sim_lockstep_hash() == expected_hash, "G25-CPU-LOBBY-REPLAY corrupt snapshot '%s' mutated active match (tick=%d auto=%s hash=%d)" % [vs_stem, int(root_ctrl.sim.sim_tick), str(root_ctrl.autopilot_enabled), root_ctrl.sim.compute_sim_lockstep_hash()])

	# Untrusted meta.json stem must NOT override the validated filename stem in list_saved_replays()
	var poison_meta: Dictionary = valid_meta.duplicate(true)
	poison_meta["stem"] = "../evil"
	var fm_p := FileAccess.open(tmp_dir.path_join("poison_stem.meta.json"), FileAccess.WRITE)
	fm_p.store_string(JSON.stringify(poison_meta))
	fm_p.close()
	var listed_after: Array[Dictionary] = root_ctrl.list_saved_replays()
	var saw_poison_filename: bool = false
	var saw_evil_stem: bool = false
	for item_p in listed_after:
		var item_stem: String = str(item_p.get("stem", ""))
		if item_stem == "poison_stem":
			saw_poison_filename = true
		if item_stem == "../evil":
			saw_evil_stem = true
	_assert_true(saw_poison_filename and not saw_evil_stem, "G25-CPU-LOBBY-REPLAY list_saved_replays() trusted untrusted meta.stem ('../evil')")

	# Path A SpriteStack2D must reject Path B vsvox-manifest/1 cleanly with ERR_INVALID_DATA
	var SS2DCls: GDScript = load("res://SpriteStack2D.gd") as GDScript
	var ss_tmp: Node2D = SS2DCls.new() as Node2D
	var path_b_err: Error = ss_tmp.load_manifest("res://vertical_slice/assets/vg_grizzly.vsvox.json")
	_assert_true(path_b_err == ERR_INVALID_DATA, "G25-CPU-LOBBY-REPLAY SpriteStack2D must reject Path B vsvox-manifest with ERR_INVALID_DATA (got %d)" % path_b_err)
	ss_tmp.free()

	# Path A SpriteStack2D must fail when files.color PNG does not exist on disk
	var missing_png_dir: String = tmp_dir.path_join("missing_png_asset")
	DirAccess.make_dir_recursive_absolute(missing_png_dir)
	var missing_json_p: String = missing_png_dir.path_join("metadata.json")
	var fm_mp := FileAccess.open(missing_json_p, FileAccess.WRITE)
	fm_mp.store_string(JSON.stringify({
		"asset_id": "missing_png_test",
		"parts": [{
			"id": "base_hull",
			"files": {"color": "does_not_exist.png"},
			"slice_size": [16, 16],
			"slice_count": 1,
			"frame_count": 1,
			"slices_per_frame": 1,
		}],
	}))
	fm_mp.close()
	var ss_miss: Node2D = SS2DCls.new() as Node2D
	var miss_err: Error = ss_miss.load_manifest(missing_json_p)
	_assert_true(miss_err != OK, "G25-CPU-LOBBY-REPLAY SpriteStack2D must fail when files.color PNG is missing (got %d)" % miss_err)
	ss_miss.free()

	# Pass-4 hardening regressions: RtsFlowField bounds/negative half_q10, RtsFactionDB non-dict entries, SpriteStack2D outline_mode clamp
	var flow_chk = root_ctrl.sim.flow
	_assert_true(flow_chk.sample_flow_q10(0, 0, 0, 16384, 0, -1, 0) == Vector2i.ZERO, "G25-CPU-LOBBY-REPLAY sample_flow_q10(faction=-1) must return ZERO")
	_assert_true(flow_chk.sample_flow_q10(0, 0, 0, 16384, 0, 99, 0) == Vector2i.ZERO, "G25-CPU-LOBBY-REPLAY sample_flow_q10(faction=99) must return ZERO")
	var eff_neg: int = int(flow_chk._effective_cell_cost(0, -1, 0, false, 1, 0))
	var eff_oob: int = int(flow_chk._effective_cell_cost(0, 99, 0, false, 1, 0))
	_assert_true(eff_neg >= 0 and eff_oob >= 0, "G25-CPU-LOBBY-REPLAY _effective_cell_cost invalid faction returned negative cost")
	_assert_true(not flow_chk.is_build_footprint_valid_q10(0, 0, -1000), "G25-CPU-LOBBY-REPLAY is_build_footprint_valid_q10(half=-1000) must return false")
	var valid_bx: int = 0
	var valid_by: int = 0
	var found_valid_cell: bool = false
	for gy_f in range(0, int(flow_chk.cd), 4):
		for gx_f in range(0, int(flow_chk.cw), 4):
			var wx_f: int = int(flow_chk.cell_center_x_q10(gx_f))
			var wy_f: int = int(flow_chk.cell_center_y_q10(gy_f))
			if flow_chk.is_build_cell_valid_q10(wx_f, wy_f):
				valid_bx = wx_f
				valid_by = wy_f
				found_valid_cell = true
				break
		if found_valid_cell:
			break
	if found_valid_cell:
		_assert_true(not flow_chk.is_build_footprint_valid_q10(valid_bx, valid_by, -1000), "G25-CPU-LOBBY-REPLAY is_build_footprint_valid_q10 on valid cell with half=-1000 must return false")

	var bad_fdb := _FactionDB.new()
	var bad_fdb_ok: bool = bad_fdb.load_from_dict({
		"schema": "vsfactions/1",
		"part_rigs": {"bad": 123},
		"clip_tables": {"bad": []},
		"abilities": {"bad": true},
		"factions": {"bad": "nope"},
	})
	_assert_true(bad_fdb_ok and not bad_fdb.part_rigs.has("bad") and not bad_fdb.clip_tables.has("bad") and not bad_fdb.abilities.has("bad") and not bad_fdb.factions.has("bad"), "G25-CPU-LOBBY-REPLAY RtsFactionDB.load_from_dict must skip non-dict entries cleanly")

	var ss_clamp: Node2D = SS2DCls.new() as Node2D
	ss_clamp.set("outline_mode", -1)
	_assert_true(int(ss_clamp.get("outline_mode")) == 0, "G25-CPU-LOBBY-REPLAY SpriteStack2D outline_mode=-1 must clamp to 0 (got %d)" % int(ss_clamp.get("outline_mode")))
	ss_clamp.set("outline_mode", 10)
	_assert_true(int(ss_clamp.get("outline_mode")) == 2, "G25-CPU-LOBBY-REPLAY SpriteStack2D outline_mode=10 must clamp to 2 (got %d)" % int(ss_clamp.get("outline_mode")))
	ss_clamp.free()

	# Pass-5 (a) Oversized .meta.json (>1 MiB) rejected cleanly in list/snapshot/replay
	var ov_meta_path: String = tmp_dir.path_join("oversized_meta.meta.json")
	var fm_ov := FileAccess.open(ov_meta_path, FileAccess.WRITE)
	var ov_bytes := PackedByteArray()
	ov_bytes.resize(1_048_577)
	ov_bytes.fill(32)
	ov_bytes[0] = 123 # '{'
	ov_bytes[1_048_576] = 125 # '}'
	fm_ov.store_buffer(ov_bytes)
	fm_ov.close()
	var fs_ov := FileAccess.open(tmp_dir.path_join("oversized_meta.vsrs"), FileAccess.WRITE)
	fs_ov.store_buffer(valid_vsrs)
	fs_ov.close()
	var fj_ov := FileAccess.open(tmp_dir.path_join("oversized_meta.vsrj"), FileAccess.WRITE)
	fj_ov.store_buffer(valid_vsrj)
	fj_ov.close()
	var ov_listed: Array[Dictionary] = root_ctrl.list_saved_replays()
	var saw_oversized: bool = false
	for item_ov in ov_listed:
		if str(item_ov.get("stem", "")) == "oversized_meta":
			saw_oversized = true
	_assert_true(not saw_oversized, "G25-CPU-LOBBY-REPLAY list_saved_replays() must reject oversized .meta.json (>1 MiB)")
	var ov_snap_r: Dictionary = root_ctrl.load_saved_snapshot("oversized_meta")
	var ov_rep_r: Dictionary = root_ctrl.play_saved_replay("oversized_meta")
	_assert_true(not bool(ov_snap_r.get("ok", false)) and not bool(ov_rep_r.get("ok", false)), "G25-CPU-LOBBY-REPLAY oversized .meta.json must fail load_saved_snapshot and play_saved_replay")
	_assert_true(int(root_ctrl.sim.sim_tick) == expected_tick and root_ctrl.sim.compute_sim_lockstep_hash() == expected_hash, "G25-CPU-LOBBY-REPLAY oversized .meta.json mutated active match")

	# Pass-5 (b) toggle_lobby() resets active _dragging_box/_panning/show_box_select +
	# keyboard focus & lobby isolation: KEY_F1 while lobby visible (and KEY_L when inside live SceneTree viewport)
	# (Single open_lobby() call via toggle_lobby() avoids synchronous headless queue_free() orphans from RtsMatchLobby.refresh_replays().)
	root_ctrl.lobby.visible = false
	root_ctrl._dragging_box = true
	root_ctrl._panning = true
	if root_ctrl.hud != null:
		root_ctrl.hud.show_box_select = true
		root_ctrl.hud._mm_dragging = true
	root_ctrl.toggle_lobby()
	_assert_true(root_ctrl.lobby.visible, "G25-CPU-LOBBY-REPLAY toggle_lobby() did not open lobby")
	_assert_true((not root_ctrl._dragging_box) and (not root_ctrl._panning), "G25-CPU-LOBBY-REPLAY toggle_lobby() opening must reset _dragging_box and _panning")
	_assert_true(root_ctrl.hud == null or ((not root_ctrl.hud.show_box_select) and (not root_ctrl.hud._mm_dragging)), "G25-CPU-LOBBY-REPLAY toggle_lobby() opening must clear hud.show_box_select and hud._mm_dragging")
	if root_ctrl.lobby._tabs != null:
		root_ctrl.lobby._tabs.current_tab = 1
	root_ctrl.debug_overlay.clear_layers()
	var ev_f1 := InputEventKey.new()
	ev_f1.keycode = KEY_F1
	ev_f1.pressed = true
	root_ctrl.debug_overlay._unhandled_input(ev_f1)
	_assert_true(not root_ctrl.debug_overlay.visible, "G25-CPU-LOBBY-REPLAY KEY_F1 opened debug_overlay while lobby was visible")
	if root_ctrl.is_inside_tree():
		root_ctrl.lobby._tag_edit.grab_focus()
		_assert_true(root_ctrl.lobby._tag_edit.has_focus(), "G25-CPU-LOBBY-REPLAY _tag_edit failed to grab focus")
		var ev_l := InputEventKey.new()
		ev_l.keycode = KEY_L
		ev_l.pressed = true
		root_ctrl._unhandled_input(ev_l)
		_assert_true(root_ctrl.lobby.visible, "G25-CPU-LOBBY-REPLAY KEY_L closed lobby while _tag_edit had focus")
		root_ctrl.lobby._tag_edit.release_focus()
	root_ctrl.toggle_lobby()
	_assert_true(not root_ctrl.lobby.visible, "G25-CPU-LOBBY-REPLAY toggle_lobby() did not close lobby")

	# Pass-5 (c) & Pass-6: rebuild_match_rig clears stale snapshot/journal, play_saved_replay resets drags,
	# live commands & F5 blocked during replay, F9 safe no-op when empty, replay completion badge & ESC exit.
	var pre_save: Dictionary = root_ctrl.save_snapshot_and_journal()
	_assert_true(bool(pre_save.get("ok", false)) and not root_ctrl._last_snapshot_bytes.is_empty(), "G25-CPU-LOBBY-REPLAY expected non-empty _last_snapshot_bytes after save_snapshot_and_journal")
	root_ctrl._build_mode = true
	root_ctrl._dragging_box = true
	root_ctrl._panning = true
	root_ctrl._pending_order_mode = "attack_move"
	if root_ctrl.hud != null:
		root_ctrl.hud._mm_dragging = true
		root_ctrl.hud.show_box_select = true
	var rep_p5: Dictionary = root_ctrl.play_saved_replay("g25_replay_check")
	_assert_true(bool(rep_p5.get("ok", false)) and bool(root_ctrl.sim.replay_mode), "G25-CPU-LOBBY-REPLAY failed to enter replay_mode for pass-5 check")
	_assert_true(root_ctrl._last_snapshot_bytes.is_empty() and root_ctrl._last_journal_bytes.is_empty(), "G25-CPU-LOBBY-REPLAY rebuild_match_rig() must clear stale _last_snapshot_bytes and _last_journal_bytes")
	_assert_true((not root_ctrl._build_mode) and (not root_ctrl._dragging_box) and (not root_ctrl._panning) and root_ctrl._pending_order_mode.is_empty(), "G25-CPU-LOBBY-REPLAY play_saved_replay() must reset build/drag/pan/order state")
	_assert_true(root_ctrl.hud == null or ((not root_ctrl.hud._mm_dragging) and (not root_ctrl.hud.show_box_select)), "G25-CPU-LOBBY-REPLAY play_saved_replay() must clear hud drag/box flags")
	var snap_before_rep: PackedByteArray = root_ctrl._last_snapshot_bytes.duplicate()
	var jour_before_rep: PackedByteArray = root_ctrl._last_journal_bytes.duplicate()
	for _p5t in range(10):
		root_ctrl.sim.step_fixed_tick()
	for u_sel in root_ctrl.sim.units:
		if bool(u_sel["alive"]) and int(u_sel["faction"]) == 0:
			u_sel["selected"] = true
	var p5_tick_before: int = int(root_ctrl.sim.sim_tick)
	var p5_hash_before: int = root_ctrl.sim.compute_sim_lockstep_hash()
	var p5_jcnt_before: int = root_ctrl.sim.journal.commands.size()
	var p5_zoom_before: float = float(root_ctrl._cam_zoom)

	# HUD callbacks blocked during replay
	root_ctrl._on_hud_queue_unit("grizzly_tank")
	root_ctrl._on_hud_tactical_order("attack_move")
	root_ctrl._on_hud_tactical_order("stop")
	root_ctrl._on_hud_tactical_order("hold_fire")
	root_ctrl._on_hud_ability_requested()
	if root_ctrl.hud != null:
		root_ctrl.hud.build_mode_toggled.emit(true)
	_assert_true(not root_ctrl._build_mode and root_ctrl._pending_order_mode.is_empty(), "G25-CPU-LOBBY-REPLAY HUD callbacks enabled build/order mode during replay")

	# Hotkeys (A/P/S/H/Q/B/F5/F9) blocked/no-op during replay
	for kc in [KEY_A, KEY_P, KEY_S, KEY_H, KEY_Q, KEY_B, KEY_F5, KEY_F9]:
		var ev_k := InputEventKey.new()
		ev_k.keycode = kc
		ev_k.pressed = true
		root_ctrl._unhandled_input(ev_k)

	# LMB/RMB map clicks blocked during replay
	var ev_lmb_dn := InputEventMouseButton.new()
	ev_lmb_dn.button_index = MOUSE_BUTTON_LEFT
	ev_lmb_dn.pressed = true
	ev_lmb_dn.position = Vector2(320.0, 240.0)
	root_ctrl._unhandled_input(ev_lmb_dn)
	var ev_lmb_up := InputEventMouseButton.new()
	ev_lmb_up.button_index = MOUSE_BUTTON_LEFT
	ev_lmb_up.pressed = false
	ev_lmb_up.position = Vector2(320.0, 240.0)
	root_ctrl._unhandled_input(ev_lmb_up)
	var ev_rmb := InputEventMouseButton.new()
	ev_rmb.button_index = MOUSE_BUTTON_RIGHT
	ev_rmb.pressed = true
	ev_rmb.position = Vector2(400.0, 300.0)
	root_ctrl._unhandled_input(ev_rmb)

	_assert_true(bool(root_ctrl.sim.replay_mode), "G25-CPU-LOBBY-REPLAY replay_mode unexpectedly cleared by blocked inputs")
	_assert_true(int(root_ctrl.sim.sim_tick) == p5_tick_before, "G25-CPU-LOBBY-REPLAY blocked inputs changed sim_tick")
	_assert_true(root_ctrl.sim.compute_sim_lockstep_hash() == p5_hash_before, "G25-CPU-LOBBY-REPLAY blocked inputs mutated replay hash")
	_assert_true(root_ctrl.sim.journal.commands.size() == p5_jcnt_before, "G25-CPU-LOBBY-REPLAY blocked inputs appended to replay journal")
	_assert_true(root_ctrl._last_snapshot_bytes == snap_before_rep, "G25-CPU-LOBBY-REPLAY KEY_F5 overwrote _last_snapshot_bytes during replay")
	_assert_true(root_ctrl._last_journal_bytes == jour_before_rep, "G25-CPU-LOBBY-REPLAY KEY_F5 overwrote _last_journal_bytes during replay")

	# Camera wheel zoom still works during replay
	var ev_wu := InputEventMouseButton.new()
	ev_wu.button_index = MOUSE_BUTTON_WHEEL_UP
	ev_wu.pressed = true
	root_ctrl._unhandled_input(ev_wu)
	_assert_true(float(root_ctrl._cam_zoom) > p5_zoom_before, "G25-CPU-LOBBY-REPLAY camera wheel zoom blocked during replay")

	# Replay completion badge & KEY_ESCAPE cleanly exits replay_mode
	while int(root_ctrl.sim.sim_tick) < int(root_ctrl._replay_target_tick):
		root_ctrl.sim.step_fixed_tick()
	if root_ctrl.hud != null:
		root_ctrl.hud.update_hud_state(root_ctrl.sim, root_ctrl.autopilot_enabled, root_ctrl._replay_target_tick)
		var empty_items: Array[Dictionary] = []
		root_ctrl.hud.update_hud_units(empty_items, root_ctrl.sim.get_victory_state())
		_assert_true(root_ctrl.hud._status_label.text.begins_with("[REPLAY COMPLETE "), "G25-CPU-LOBBY-REPLAY HUD missing REPLAY COMPLETE badge at target tick (got '%s')" % root_ctrl.hud._status_label.text)
	var ev_esc := InputEventKey.new()
	ev_esc.keycode = KEY_ESCAPE
	ev_esc.pressed = true
	root_ctrl._unhandled_input(ev_esc)
	_assert_true(not bool(root_ctrl.sim.replay_mode), "G25-CPU-LOBBY-REPLAY KEY_ESCAPE failed to exit replay_mode")
	_assert_true(int(root_ctrl._replay_target_tick) == 0 and root_ctrl._pending_order_mode.is_empty(), "G25-CPU-LOBBY-REPLAY KEY_ESCAPE did not reset _replay_target_tick/_pending_order_mode")
	if root_ctrl.hud != null:
		_assert_true(not root_ctrl.hud._status_label.text.begins_with("[REPLAY"), "G25-CPU-LOBBY-REPLAY HUD retained REPLAY badge after KEY_ESCAPE (got '%s')" % root_ctrl.hud._status_label.text)

	# Pass-6 (a)-(b) apply_command rejects out-of-range factions & never records rejected commands to journal
	var c0_pre: int = int(root_ctrl.sim.credits_i64[0])
	var c1_pre: int = int(root_ctrl.sim.credits_i64[1])
	var j_pre: int = root_ctrl.sim.journal.commands.size()
	var fac_uid_p6: int = -1
	for u_p6 in root_ctrl.sim.units:
		if bool(u_p6["alive"]) and int(u_p6["faction"]) == 0 and bool(u_p6["is_static_building"]) and str(u_p6.get("role", "")) == "factory":
			fac_uid_p6 = int(u_p6["uid"])
			break
	var bad_cmds: Array[Dictionary] = [
		_Journal.make_command(root_ctrl.sim.sim_tick + 1, -1, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([fac_uid_p6, 0])),
		_Journal.make_command(root_ctrl.sim.sim_tick + 1, 99, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([fac_uid_p6, 0])),
		_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([999999, 0])),
		_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([fac_uid_p6, 999])),
		_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_PLACE_BUILDING, PackedInt64Array([999, 0, 0])),
		_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, 9999, PackedInt64Array([0])),
	]
	for bcmd in bad_cmds:
		var ok_bad: bool = root_ctrl.sim.apply_command(bcmd, true)
		_assert_true(not ok_bad, "G25-CPU-LOBBY-REPLAY apply_command accepted invalid cmd: %s" % str(bcmd))
	_assert_true(root_ctrl.sim.journal.commands.size() == j_pre, "G25-CPU-LOBBY-REPLAY rejected commands polluted journal (delta=%d)" % (root_ctrl.sim.journal.commands.size() - j_pre))
	_assert_true(int(root_ctrl.sim.credits_i64[0]) == c0_pre and int(root_ctrl.sim.credits_i64[1]) == c1_pre, "G25-CPU-LOBBY-REPLAY rejected faction commands mutated credits")

	# Pass-6 (d) Path-A NaN/INF scale guards & SpriteStackBatch2D.outline_mode clamp
	var ss_nan: Node2D = SS2DCls.new() as Node2D
	ss_nan.set("pixel_scale", NAN)
	_assert_true(is_finite(float(ss_nan.get("pixel_scale"))) and float(ss_nan.get("pixel_scale")) == 2.0, "G25-CPU-LOBBY-REPLAY SpriteStack2D pixel_scale=NAN not guarded")
	ss_nan.set("pixel_scale", INF)
	_assert_true(is_finite(float(ss_nan.get("pixel_scale"))) and float(ss_nan.get("pixel_scale")) == 2.0, "G25-CPU-LOBBY-REPLAY SpriteStack2D pixel_scale=INF not guarded")
	ss_nan.set("z_scale", NAN)
	_assert_true(is_finite(float(ss_nan.get("z_scale"))) and float(ss_nan.get("z_scale")) == 1.0, "G25-CPU-LOBBY-REPLAY SpriteStack2D z_scale=NAN not guarded")
	ss_nan.set("z_scale", -INF)
	_assert_true(is_finite(float(ss_nan.get("z_scale"))) and float(ss_nan.get("z_scale")) == 1.0, "G25-CPU-LOBBY-REPLAY SpriteStack2D z_scale=-INF not guarded")
	ss_nan.free()

	var AC2DCls: GDScript = load("res://SpriteStackAngleCache2D.gd") as GDScript
	var ac_nan: Node2D = AC2DCls.new() as Node2D
	ac_nan.set("z_scale", NAN)
	_assert_true(is_finite(float(ac_nan.get("z_scale"))) and float(ac_nan.get("z_scale")) == 1.0, "G25-CPU-LOBBY-REPLAY SpriteStackAngleCache2D z_scale=NAN not guarded")
	ac_nan.set("z_scale", INF)
	_assert_true(is_finite(float(ac_nan.get("z_scale"))) and float(ac_nan.get("z_scale")) == 1.0, "G25-CPU-LOBBY-REPLAY SpriteStackAngleCache2D z_scale=INF not guarded")
	ac_nan.free()

	var BatchCls: GDScript = load("res://SpriteStackBatch2D.gd") as GDScript
	var sb_clamp: Node2D = BatchCls.new() as Node2D
	sb_clamp.set("outline_mode", -5)
	_assert_true(int(sb_clamp.get("outline_mode")) == 0, "G25-CPU-LOBBY-REPLAY SpriteStackBatch2D outline_mode=-5 must clamp to 0 (got %d)" % int(sb_clamp.get("outline_mode")))
	sb_clamp.set("outline_mode", 99)
	_assert_true(int(sb_clamp.get("outline_mode")) == 2, "G25-CPU-LOBBY-REPLAY SpriteStackBatch2D outline_mode=99 must clamp to 2 (got %d)" % int(sb_clamp.get("outline_mode")))
	sb_clamp.free()

	# Pass-7 (a) CMD_PLACE_BUILDING at MAX_UNITS rejects without mutating flow._nav_ver or journal
	var p7_j_pre: int = root_ctrl.sim.journal.commands.size()
	var p7_c0_pre: int = int(root_ctrl.sim.credits_i64[0])
	var p7_nav_pre: int = int(flow_chk._nav_ver)
	var p7_arch: String = root_ctrl.sim.get_faction_archetype(0)
	var p7_bspec: Dictionary = root_ctrl.sim.faction_db.get_building_spec_by_code(p7_arch, 0)
	var p7_fp_half: int = int(p7_bspec.get("footprint_half_q10", 40960))
	var p7_bx: int = valid_bx
	var p7_by: int = valid_by
	var p7_found_fp: bool = false
	for gy_p7 in range(0, int(flow_chk.cd), 4):
		for gx_p7 in range(0, int(flow_chk.cw), 4):
			var wx_p7: int = int(flow_chk.cell_center_x_q10(gx_p7))
			var wy_p7: int = int(flow_chk.cell_center_y_q10(gy_p7))
			if flow_chk.is_build_footprint_valid_q10(wx_p7, wy_p7, p7_fp_half):
				p7_bx = wx_p7
				p7_by = wy_p7
				p7_found_fp = true
				break
		if p7_found_fp:
			break
	_assert_true(p7_found_fp, "G25-CPU-LOBBY-REPLAY Pass-7 failed to find valid building footprint")
	var orig_units_sz: int = root_ctrl.sim.units.size()
	while root_ctrl.sim.units.size() < 512:
		root_ctrl.sim.units.append({"uid": -1000 - root_ctrl.sim.units.size(), "alive": false, "faction": 0, "is_static_building": false})
	root_ctrl.sim.credits_i64[0] = maxi(p7_c0_pre, int(p7_bspec.get("cost_i64", 1000)) + 1000)
	var p7_cred_set: int = int(root_ctrl.sim.credits_i64[0])
	var p7_bld_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
		root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_PLACE_BUILDING,
		PackedInt64Array([0, p7_bx, p7_by])
	), true)
	root_ctrl.sim.units.resize(orig_units_sz)
	_assert_true(not p7_bld_ok, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_PLACE_BUILDING at MAX_UNITS must return false")
	_assert_true(int(flow_chk._nav_ver) == p7_nav_pre, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_PLACE_BUILDING at MAX_UNITS mutated flow._nav_ver (%d -> %d)" % [p7_nav_pre, int(flow_chk._nav_ver)])
	_assert_true(int(root_ctrl.sim.credits_i64[0]) == p7_cred_set, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_PLACE_BUILDING at MAX_UNITS mutated credits")
	root_ctrl.sim.credits_i64[0] = p7_c0_pre
	_assert_true(root_ctrl.sim.journal.commands.size() == p7_j_pre, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_PLACE_BUILDING at MAX_UNITS mutated journal")

	# Pass-7 (b) VSRJ header bit-flip at offset 12 (final_tick) rejected
	var p7_vsrj_flip: PackedByteArray = valid_vsrj.duplicate()
	p7_vsrj_flip[12] = p7_vsrj_flip[12] ^ 0x01
	var p7_vsrj_res: Dictionary = _Journal.decode_journal(p7_vsrj_flip)
	_assert_true(not bool(p7_vsrj_res.get("ok", false)), "G25-CPU-LOBBY-REPLAY Pass-7 decode_journal accepted final_tick bit-flip at offset 12")

	# Pass-7 (c) validate_snapshot_bytes rejects crafted vert_w=0, vert_d=-5, cell_q10=0 VSRS v2 payload
	var p7_bad_raw: PackedByteArray = valid_raw.duplicate()
	p7_bad_raw.encode_s32(0, 0)   # vert_w = 0
	p7_bad_raw.encode_s32(4, -5)  # vert_d = -5
	p7_bad_raw.encode_s64(16, 0)  # cell_q10 = 0
	var p7_bad_vsrs: PackedByteArray = _wrap_vsrs_v2(p7_bad_raw)
	var p7_vsrs_res: Dictionary = _Journal.validate_snapshot_bytes(p7_bad_vsrs)
	_assert_true(not bool(p7_vsrs_res.get("ok", false)), "G25-CPU-LOBBY-REPLAY Pass-7 validate_snapshot_bytes accepted crafted vert_w=0, vert_d=-5, cell_q10=0")

	# Pass-7 (d) CMD_HARVEST on air-only unit, CMD_DETONATE_BLAST(p0=0), CMD_STAMP_CRATER(0,0) return false, journal_delta == 0
	var p7_noop_j0: int = root_ctrl.sim.journal.commands.size()
	var p7_air_uid: int = -1
	var p7_air_idx: int = -1
	var p7_air_orig_dom: int = 0
	for ui_p7 in range(root_ctrl.sim.units.size()):
		var u_p7: Dictionary = root_ctrl.sim.units[ui_p7]
		if bool(u_p7["alive"]) and int(u_p7["faction"]) == 0 and not bool(u_p7["is_static_building"]):
			p7_air_idx = ui_p7
			p7_air_uid = int(u_p7["uid"])
			p7_air_orig_dom = int(u_p7["domain"])
			u_p7["domain"] = 2 # DOMAIN_AIR
			break
	if p7_air_uid >= 0 and not root_ctrl.sim.resource_nodes.is_empty():
		var nid_p7: int = int(root_ctrl.sim.resource_nodes[0]["id"])
		var harv_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
			root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_HARVEST,
			PackedInt64Array([nid_p7, p7_air_uid])
		), true)
		root_ctrl.sim.units[p7_air_idx]["domain"] = p7_air_orig_dom
		_assert_true(not harv_ok, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_HARVEST on air-only unit must return false")
	var blast_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
		root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_DETONATE_BLAST,
		PackedInt64Array([0, 0, 0, 0])
	), true)
	var blast_lay_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
		root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_DETONATE_BLAST,
		PackedInt64Array([0, 0, 2, 16384])
	), true)
	var crater_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
		root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_STAMP_CRATER,
		PackedInt64Array([0, 0, 0, 0])
	), true)
	_assert_true(not blast_ok and not blast_lay_ok, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_DETONATE_BLAST no-op/bad-layer must return false")
	_assert_true(not crater_ok, "G25-CPU-LOBBY-REPLAY Pass-7 CMD_STAMP_CRATER(0,0) must return false")
	_assert_true(root_ctrl.sim.journal.commands.size() == p7_noop_j0, "G25-CPU-LOBBY-REPLAY Pass-7 no-op commands polluted journal (delta=%d)" % (root_ctrl.sim.journal.commands.size() - p7_noop_j0))

	# Pass-7 (e) Defeated AI (0 alive units & 0 alive buildings) does not advance phase
	var AICls: GDScript = load("res://rts_template/RtsSkirmishAI.gd") as GDScript
	var p7_f2_idx: Array[int] = []
	for ui_f2 in range(root_ctrl.sim.units.size()):
		var u_f2: Dictionary = root_ctrl.sim.units[ui_f2]
		if int(u_f2["faction"]) == 2 and bool(u_f2["alive"]):
			p7_f2_idx.append(ui_f2)
			u_f2["alive"] = false
	var p7_orig_ai_st: Dictionary = (root_ctrl.sim.ai_states[2] as Dictionary).duplicate(true)
	root_ctrl.sim.ai_states[2] = {"phase": 0, "next_eval_tick": 0, "wave_count": 0, "ai_rng_u64": 1}
	var ai_def: RefCounted = AICls.new(2) as RefCounted
	ai_def.evaluate_tick(root_ctrl.sim)
	var p7_ai_phase_after: int = int(ai_def.phase)
	var p7_st_phase_after: int = int((root_ctrl.sim.ai_states[2] as Dictionary).get("phase", -1))
	root_ctrl.sim.ai_states[2] = p7_orig_ai_st
	for ui_restore in p7_f2_idx:
		root_ctrl.sim.units[ui_restore]["alive"] = true
	_assert_true(p7_ai_phase_after == 0 and p7_st_phase_after == 0, "G25-CPU-LOBBY-REPLAY Pass-7 defeated AI advanced phase (ai=%d state=%d)" % [p7_ai_phase_after, p7_st_phase_after])

	# Pass-7 (f) quantize_angle_idx(NAN/INF) == 0 and all Path-A float setters stay finite on NAN
	var ac_p7: Node2D = AC2DCls.new() as Node2D
	_assert_true(int(ac_p7.quantize_angle_idx(NAN)) == 0 and int(ac_p7.quantize_angle_idx(INF)) == 0 and int(ac_p7.quantize_angle_idx(-INF)) == 0, "G25-CPU-LOBBY-REPLAY Pass-7 quantize_angle_idx(NAN/INF) must return 0")
	ac_p7.set("pitch_deg", NAN)
	_assert_true(is_finite(float(ac_p7.get("pitch_deg"))), "G25-CPU-LOBBY-REPLAY Pass-7 SpriteStackAngleCache2D pitch_deg=NAN not guarded")
	ac_p7.free()

	var ss_p7: Node2D = SS2DCls.new() as Node2D
	for prop_n in [
		"yaw_deg", "pitch_deg", "self_shadow_strength", "restack_spacing", "slice_spread",
		"sun_az_deg", "sun_elev_deg", "turret_angle_deg", "hue_shift_strength", "z_clip",
		"squash_stretch", "phase_lag_amp", "phase_lag_freq", "ghost_opacity",
		"emissive_blink_period", "emissive_blink_duty", "emissive_blink_phase",
		"pixel_scale", "z_scale",
	]:
		ss_p7.set(prop_n, NAN)
		_assert_true(is_finite(float(ss_p7.get(prop_n))), "G25-CPU-LOBBY-REPLAY Pass-7 SpriteStack2D.%s=NAN not guarded" % prop_n)
	ss_p7.free()

	var sb_p7: Node2D = BatchCls.new() as Node2D
	for sb_prop in ["default_pixel_scale", "shadow_alpha", "inner_outline_alpha"]:
		sb_p7.set(sb_prop, NAN)
		_assert_true(is_finite(float(sb_p7.get(sb_prop))), "G25-CPU-LOBBY-REPLAY Pass-7 SpriteStackBatch2D.%s=NAN not guarded" % sb_prop)
	sb_p7.free()

	# Pass-8 (a) CMD_USE_ABILITY int64 overflow rejection (emp_pulse)
	var p8_orig_u_sz: int = root_ctrl.sim.units.size()
	var p8_j0: int = root_ctrl.sim.journal.commands.size()
	var p8_caster: Dictionary = (root_ctrl.sim.units[0] as Dictionary).duplicate(true)
	p8_caster["uid"] = 900801
	p8_caster["id"] = "p8_emp_caster"
	p8_caster["faction"] = 1
	p8_caster["alive"] = true
	p8_caster["is_static_building"] = false
	p8_caster["requires_power"] = false
	p8_caster["emp_stun_ticks"] = 0
	p8_caster["ability_id"] = "emp_pulse"
	p8_caster["ability_cd_ticks"] = 0
	p8_caster["x_q10"] = 0
	p8_caster["y_q10"] = 0
	var p8_enemy: Dictionary = (root_ctrl.sim.units[0] as Dictionary).duplicate(true)
	p8_enemy["uid"] = 900802
	p8_enemy["id"] = "p8_emp_target"
	p8_enemy["faction"] = 0
	p8_enemy["alive"] = true
	p8_enemy["is_static_building"] = false
	p8_enemy["emp_stun_ticks"] = 0
	p8_enemy["x_q10"] = 300000
	p8_enemy["y_q10"] = 300000
	root_ctrl.sim.units.append(p8_caster)
	root_ctrl.sim.units.append(p8_enemy)
	for bad_tx in [4000000000, 3037000500, 9223372036854775807]:
		var ab_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
			root_ctrl.sim.sim_tick + 1, 1, _Journal.CmdType.CMD_USE_ABILITY,
			PackedInt64Array([900801, bad_tx, 0])
		), true)
		_assert_true(not ab_ok, "G25-CPU-LOBBY-REPLAY Pass-8 CMD_USE_ABILITY accepted overflow tx=%d" % bad_tx)
		_assert_true(int(p8_caster["ability_cd_ticks"]) == 0, "G25-CPU-LOBBY-REPLAY Pass-8 overflow ability mutated caster cooldown (tx=%d)" % bad_tx)
		_assert_true(int(p8_enemy["emp_stun_ticks"]) == 0, "G25-CPU-LOBBY-REPLAY Pass-8 overflow ability stunned enemy (tx=%d)" % bad_tx)
	_assert_true(root_ctrl.sim.journal.commands.size() == p8_j0, "G25-CPU-LOBBY-REPLAY Pass-8 overflow ability mutated journal")
	root_ctrl.sim.units.resize(p8_orig_u_sz)

	# Pass-8 (b) 28-byte valid-FNV1a VSRJ with cmd_count = 0x7FFFFFFF rejected immediately
	var p8_vsrj_hdr := StreamPeerBuffer.new()
	p8_vsrj_hdr.big_endian = false
	p8_vsrj_hdr.put_data("VSRJ".to_ascii_buffer())
	p8_vsrj_hdr.put_u32(1)          # version
	p8_vsrj_hdr.put_u32(0x7FFFFFFF) # cmd_count
	p8_vsrj_hdr.put_u32(10)         # final_tick
	var p8_vsrj_tail := PackedByteArray()
	p8_vsrj_tail.resize(8)
	p8_vsrj_tail.fill(0)
	var p8_chk: int = _Journal._fnv1a_32_continue(_Journal.fnv1a_32_bytes(p8_vsrj_hdr.data_array, 4, 12), p8_vsrj_tail)
	p8_vsrj_hdr.put_u32(p8_chk)
	var p8_vsrj_bad: PackedByteArray = p8_vsrj_hdr.data_array
	p8_vsrj_bad.append_array(p8_vsrj_tail)
	var p8_t0_ms: int = Time.get_ticks_msec()
	var p8_jres: Dictionary = _Journal.decode_journal(p8_vsrj_bad)
	var p8_jdt_ms: int = Time.get_ticks_msec() - p8_t0_ms
	_assert_true(not bool(p8_jres.get("ok", false)) and p8_jdt_ms < 500, "G25-CPU-LOBBY-REPLAY Pass-8 huge cmd_count VSRJ not rejected promptly (ok=%s dt=%dms)" % [str(p8_jres.get("ok", false)), p8_jdt_ms])

	# Pass-8 (c) 513-unit VSRS v2 snapshot rejected by validate_snapshot_bytes() & decode_snapshot()
	var p8_snap_sz0: int = root_ctrl.sim.units.size()
	var p8_dup_u: Dictionary = root_ctrl.sim.units[0] as Dictionary
	while root_ctrl.sim.units.size() < 513:
		root_ctrl.sim.units.append(p8_dup_u)
	var p8_513_vsrs: PackedByteArray = _Journal.encode_snapshot(root_ctrl.sim, root_ctrl.terrain)
	root_ctrl.sim.units.resize(p8_snap_sz0)
	var p8_val_513: Dictionary = _Journal.validate_snapshot_bytes(p8_513_vsrs)
	var p8_dec_513: Dictionary = _Journal.decode_snapshot(root_ctrl.sim, p8_513_vsrs, root_ctrl.terrain)
	_assert_true(not bool(p8_val_513.get("ok", false)), "G25-CPU-LOBBY-REPLAY Pass-8 validate_snapshot_bytes accepted 513-unit VSRS")
	_assert_true(not bool(p8_dec_513.get("ok", false)), "G25-CPU-LOBBY-REPLAY Pass-8 decode_snapshot accepted 513-unit VSRS")

	# Pass-8 (d) 2-unit CMD_MOVE([INT64_MAX, -INT64_MAX, u1, u2]) clamps without wrap-around
	var p8_m_sz0: int = root_ctrl.sim.units.size()
	var p8_mu1: Dictionary = (root_ctrl.sim.units[0] as Dictionary).duplicate(true)
	p8_mu1["uid"] = 900811; p8_mu1["faction"] = 0; p8_mu1["alive"] = true; p8_mu1["is_static_building"] = false
	var p8_mu2: Dictionary = (root_ctrl.sim.units[0] as Dictionary).duplicate(true)
	p8_mu2["uid"] = 900812; p8_mu2["faction"] = 0; p8_mu2["alive"] = true; p8_mu2["is_static_building"] = false
	var p8_mm_x0: int = int(root_ctrl.sim.move_marker_x_q10)
	var p8_mm_y0: int = int(root_ctrl.sim.move_marker_y_q10)
	var p8_mm_t0: int = int(root_ctrl.sim.move_marker_ticks)
	root_ctrl.sim.units.append(p8_mu1)
	root_ctrl.sim.units.append(p8_mu2)
	var p8_mv_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(
		root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_MOVE,
		PackedInt64Array([9223372036854775807, -9223372036854775807, 900811, 900812])
	), false)
	var p8_hw: int = int(flow_chk.half_w_q10)
	var p8_hd: int = int(flow_chk.half_d_q10)
	_assert_true(p8_mv_ok, "G25-CPU-LOBBY-REPLAY Pass-8 2-unit clamped CMD_MOVE failed")
	_assert_true(int(p8_mu1["tx_q10"]) > 0 and int(p8_mu1["tx_q10"]) <= p8_hw - 16384, "G25-CPU-LOBBY-REPLAY Pass-8 u1.tx_q10 wrapped or unclamped: %d" % int(p8_mu1["tx_q10"]))
	_assert_true(int(p8_mu2["tx_q10"]) > 0 and int(p8_mu2["tx_q10"]) <= p8_hw - 16384, "G25-CPU-LOBBY-REPLAY Pass-8 u2.tx_q10 wrapped or unclamped: %d" % int(p8_mu2["tx_q10"]))
	_assert_true(int(p8_mu1["ty_q10"]) < 0 and int(p8_mu1["ty_q10"]) >= -p8_hd + 16384, "G25-CPU-LOBBY-REPLAY Pass-8 u1.ty_q10 wrapped or unclamped: %d" % int(p8_mu1["ty_q10"]))
	_assert_true(int(p8_mu2["ty_q10"]) < 0 and int(p8_mu2["ty_q10"]) >= -p8_hd + 16384, "G25-CPU-LOBBY-REPLAY Pass-8 u2.ty_q10 wrapped or unclamped: %d" % int(p8_mu2["ty_q10"]))
	_assert_true(int(root_ctrl.sim.move_marker_x_q10) == p8_hw - 16384 and int(root_ctrl.sim.move_marker_y_q10) == -p8_hd + 16384, "G25-CPU-LOBBY-REPLAY Pass-8 move_marker not clamped (%d, %d)" % [int(root_ctrl.sim.move_marker_x_q10), int(root_ctrl.sim.move_marker_y_q10)])
	root_ctrl.sim.move_marker_x_q10 = p8_mm_x0
	root_ctrl.sim.move_marker_y_q10 = p8_mm_y0
	root_ctrl.sim.move_marker_ticks = p8_mm_t0
	root_ctrl.sim.units.resize(p8_m_sz0)

	# Pass-8 (e) CMD_CARVE_SPHERE, CMD_HARVEST depleted, CMD_DETONATE_BLAST r_cells<=0 rejections
	var p8_e_j0: int = root_ctrl.sim.journal.commands.size()
	var p8_valid_uid: int = int(root_ctrl.sim.units[0]["uid"])
	var p8_c_bad_uid: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_CARVE_SPHERE, PackedInt64Array([999999, 0, 0, 0, 12288])), true)
	var p8_c_neg_r: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_CARVE_SPHERE, PackedInt64Array([p8_valid_uid, 0, 0, 0, -100])), true)
	var p8_c_zero_r: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_CARVE_SPHERE, PackedInt64Array([p8_valid_uid, 0, 0, 0, 0])), true)
	var p8_c_huge_r: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_CARVE_SPHERE, PackedInt64Array([p8_valid_uid, 0, 0, 0, 4000000000])), true)
	_assert_true(not p8_c_bad_uid and not p8_c_neg_r and not p8_c_zero_r and not p8_c_huge_r, "G25-CPU-LOBBY-REPLAY Pass-8 CMD_CARVE_SPHERE accepted invalid args")
	if not root_ctrl.sim.resource_nodes.is_empty():
		var p8_rn: Dictionary = root_ctrl.sim.resource_nodes[0] as Dictionary
		var p8_rn_rem0: int = int(p8_rn["remaining_i64"])
		p8_rn["remaining_i64"] = 0
		var p8_h_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_HARVEST, PackedInt64Array([int(p8_rn["id"]), p8_valid_uid])), true)
		p8_rn["remaining_i64"] = p8_rn_rem0
		_assert_true(not p8_h_ok, "G25-CPU-LOBBY-REPLAY Pass-8 CMD_HARVEST accepted depleted node")
	var p8_b_neg_r: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_DETONATE_BLAST, PackedInt64Array([0, 0, 0, 16384, -5])), true)
	var p8_b_zero_r: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_DETONATE_BLAST, PackedInt64Array([0, 0, 0, 16384, 0])), true)
	_assert_true(not p8_b_neg_r and not p8_b_zero_r, "G25-CPU-LOBBY-REPLAY Pass-8 CMD_DETONATE_BLAST accepted r_cells<=0")
	_assert_true(root_ctrl.sim.journal.commands.size() == p8_e_j0, "G25-CPU-LOBBY-REPLAY Pass-8 rejected carve/harvest/blast mutated journal (delta=%d)" % (root_ctrl.sim.journal.commands.size() - p8_e_j0))

	# Pass-9: Signed int64/int32 overflow & extreme coordinate regressions
	var p9_i64_max: int = 9223372036854775807
	var p9_i64_min: int = -9223372036854775807 - 1
	var p9_j0: int = root_ctrl.sim.journal.commands.size()
	var p9_c0_pre: int = int(root_ctrl.sim.credits_i64[0])
	var p9_u_sz0: int = root_ctrl.sim.units.size()
	var p9_env_sz0: int = root_ctrl.sim.pending_env_events.size()
	# (1) is_build_footprint_valid_q10 & CMD_PLACE_BUILDING wraparound
	_assert_true(not flow_chk.is_build_footprint_valid_q10(p9_i64_min, p9_i64_min, p9_i64_max), "G25-CPU-LOBBY-REPLAY Pass-9 footprint(MIN,MIN,MAX) must be false")
	_assert_true(not flow_chk.is_build_footprint_valid_q10(p9_i64_min, p9_i64_min, 40960), "G25-CPU-LOBBY-REPLAY Pass-9 footprint(MIN,MIN,40960) must be false")
	_assert_true(not flow_chk.is_build_footprint_valid_q10(p9_i64_max, p9_i64_max, 40960), "G25-CPU-LOBBY-REPLAY Pass-9 footprint(MAX,MAX,40960) must be false")
	_assert_true(not flow_chk.is_build_footprint_valid_q10(p9_i64_max, p9_i64_max, p9_i64_max), "G25-CPU-LOBBY-REPLAY Pass-9 footprint(MAX,MAX,MAX) must be false")
	_assert_true(not flow_chk.is_build_footprint_valid_q10(p9_i64_min + 1, p9_i64_min + 1, p9_i64_max), "G25-CPU-LOBBY-REPLAY Pass-9 footprint(MIN+1,MIN+1,MAX) must be false")
	var p9_pb_min: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_PLACE_BUILDING, PackedInt64Array([0, p9_i64_min, p9_i64_min])), true)
	var p9_pb_max: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_PLACE_BUILDING, PackedInt64Array([0, p9_i64_max, p9_i64_max])), true)
	_assert_true(not p9_pb_min and not p9_pb_max, "G25-CPU-LOBBY-REPLAY Pass-9 CMD_PLACE_BUILDING accepted extreme coords")
	_assert_true(root_ctrl.sim.units.size() == p9_u_sz0 and int(root_ctrl.sim.credits_i64[0]) == p9_c0_pre, "G25-CPU-LOBBY-REPLAY Pass-9 rejected extreme CMD_PLACE_BUILDING mutated state")
	# (2) propagate_blast_q10 & CMD_DETONATE_BLAST overflow
	var p9_src_flat: int = flow_chk.flat_node_idx(0, 64 * flow_chk.cw + 64)
	for p9_p0 in [p9_i64_max, 4000000000, 2147483648]:
		flow_chk.clear_live_blasts()
		var p9_ret: int = flow_chk.propagate_blast_q10(64, 64, 0, p9_p0, 2, true, -1)
		_assert_true(p9_ret >= 0, "G25-CPU-LOBBY-REPLAY Pass-9 propagate_blast_q10(%d) returned negative %d" % [p9_p0, p9_ret])
		_assert_true(int(flow_chk.blast_pressure_q10[p9_src_flat]) > 0, "G25-CPU-LOBBY-REPLAY Pass-9 blast_pressure corrupted for p0=%d (%d)" % [p9_p0, int(flow_chk.blast_pressure_q10[p9_src_flat])])
		_assert_true(int(flow_chk.blast_max_p_q10[p9_src_flat]) >= 16777216 and int(flow_chk.blast_max_p_q10[p9_src_flat]) <= 33554432, "G25-CPU-LOBBY-REPLAY Pass-9 blast_max_p out of clamped range for p0=%d (%d)" % [p9_p0, int(flow_chk.blast_max_p_q10[p9_src_flat])])
		_assert_true(int(flow_chk._cbo_scratch_p[p9_src_flat]) >= 16777216 and int(flow_chk._cbo_scratch_p[p9_src_flat]) <= 33554432, "G25-CPU-LOBBY-REPLAY Pass-9 _cbo_scratch_p out of clamped range for p0=%d (%d)" % [p9_p0, int(flow_chk._cbo_scratch_p[p9_src_flat])])
	flow_chk.clear_live_blasts()
	var p9_db_max: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_DETONATE_BLAST, PackedInt64Array([0, 0, 0, p9_i64_max, 4])), true)
	var p9_db_big: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_DETONATE_BLAST, PackedInt64Array([0, 0, 0, 16777217, 4])), true)
	_assert_true(not p9_db_max and not p9_db_big, "G25-CPU-LOBBY-REPLAY Pass-9 CMD_DETONATE_BLAST accepted p0_q10 > MAX_BLAST_P0_Q10")
	# (3) world_to_cell_x/y & sample_terrain_z_q10 wraparound
	var p9_vh0: int = int(flow_chk.vert_h_q10[0])
	var p9_vh_last_i: int = flow_chk.vert_h_q10.size() - 1
	var p9_vh_last: int = int(flow_chk.vert_h_q10[p9_vh_last_i])
	flow_chk.vert_h_q10[0] = 11111
	flow_chk.vert_h_q10[p9_vh_last_i] = 22222
	var p9_cx_max: int = int(flow_chk.world_to_cell_x(p9_i64_max))
	var p9_cy_max: int = int(flow_chk.world_to_cell_y(p9_i64_max))
	var p9_cx_min: int = int(flow_chk.world_to_cell_x(p9_i64_min))
	var p9_tz_max: int = int(flow_chk.sample_terrain_z_q10(p9_i64_max, p9_i64_max))
	flow_chk.vert_h_q10[0] = p9_vh0
	flow_chk.vert_h_q10[p9_vh_last_i] = p9_vh_last
	_assert_true(p9_cx_max == 127 and p9_cy_max == 127 and p9_cx_min == 0, "G25-CPU-LOBBY-REPLAY Pass-9 world_to_cell wrap (%d, %d, %d)" % [p9_cx_max, p9_cy_max, p9_cx_min])
	_assert_true(p9_tz_max > 20000 and p9_tz_max <= 22222, "G25-CPU-LOBBY-REPLAY Pass-9 sample_terrain_z_q10(MAX,MAX) wrapped to %d" % p9_tz_max)
	# (4) sample_flow_q10 DOMAIN_AIR overflow
	var p9_air_pos: Vector2i = flow_chk.sample_flow_q10(0, 0, 0, 4000000000, 4000000000, 0, 2)
	var p9_air_neg: Vector2i = flow_chk.sample_flow_q10(0, 0, 0, -4000000000, -4000000000, 0, 2)
	var p9_air_max: Vector2i = flow_chk.sample_flow_q10(0, 0, 0, p9_i64_max, p9_i64_max, 0, 2)
	_assert_true(p9_air_pos.x == 724 and p9_air_pos.y == 724, "G25-CPU-LOBBY-REPLAY Pass-9 air(+4e9,+4e9) expected (724,724), got %s" % str(p9_air_pos))
	_assert_true(p9_air_neg.x == -724 and p9_air_neg.y == -724, "G25-CPU-LOBBY-REPLAY Pass-9 air(-4e9,-4e9) expected (-724,-724), got %s" % str(p9_air_neg))
	_assert_true(p9_air_max.x == 724 and p9_air_max.y == 724, "G25-CPU-LOBBY-REPLAY Pass-9 air(MAX,MAX) expected (724,724), got %s" % str(p9_air_max))
	# (5) add_circle_obstacle_q10 overflow
	var p9_obs_bak: PackedByteArray = flow_chk.static_obs_u8.duplicate()
	flow_chk.static_obs_u8.fill(0)
	flow_chk.add_circle_obstacle_q10(0, 0, 4000000000)
	var p9_marked: int = 0
	for p9_ob in flow_chk.static_obs_u8:
		if int(p9_ob) != 0:
			p9_marked += 1
	flow_chk.static_obs_u8 = p9_obs_bak
	_assert_true(p9_marked == 16384, "G25-CPU-LOBBY-REPLAY Pass-9 add_circle_obstacle_q10(0,0,4e9) expected 16384 marked cells, got %d" % p9_marked)
	# (6) CMD_STAMP_CRATER upper bounds
	var p9_cr_all: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_STAMP_CRATER, PackedInt64Array([0, 0, p9_i64_max, p9_i64_max, p9_i64_max])), true)
	var p9_cr_r: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_STAMP_CRATER, PackedInt64Array([0, 0, 262145, 1024, 1024])), true)
	var p9_cr_d: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_STAMP_CRATER, PackedInt64Array([0, 0, 16384, -262145, 1024])), true)
	var p9_cr_rim: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_STAMP_CRATER, PackedInt64Array([0, 0, 16384, 1024, 262145])), true)
	_assert_true(not p9_cr_all and not p9_cr_r and not p9_cr_d and not p9_cr_rim, "G25-CPU-LOBBY-REPLAY Pass-9 CMD_STAMP_CRATER accepted out-of-range args")
	_assert_true(root_ctrl.sim.pending_env_events.size() == p9_env_sz0, "G25-CPU-LOBBY-REPLAY Pass-9 rejected CMD_STAMP_CRATER emitted env event")
	_assert_true(root_ctrl.sim.journal.commands.size() == p9_j0, "G25-CPU-LOBBY-REPLAY Pass-9 rejected commands polluted journal (delta=%d)" % (root_ctrl.sim.journal.commands.size() - p9_j0))

	# Pass-10: RtsFlowField direct-API edge-handling regressions
	_assert_true(not flow_chk.has_hull_down_defilade_q10(p9_i64_min, p9_i64_max, p9_i64_max, p9_i64_min), "G25-CPU-LOBBY-REPLAY Pass-10 has_hull_down_defilade_q10(extreme) must return false")
	_assert_true(not flow_chk.has_hull_down_defilade_q10(-1, 0, 0, 0) and not flow_chk.has_hull_down_defilade_q10(int(flow_chk.cw), 0, 0, 0), "G25-CPU-LOBBY-REPLAY Pass-10 has_hull_down_defilade_q10 OOB must return false")
	var p10_sq_max: int = int(flow_chk.isqrt_i64(p9_i64_max))
	_assert_true(p10_sq_max == 3037000499, "G25-CPU-LOBBY-REPLAY Pass-10 isqrt_i64(INT64_MAX) expected 3037000499, got %d" % p10_sq_max)
	_assert_true(int(flow_chk.isqrt_i64(0)) == 0 and int(flow_chk.isqrt_i64(1)) == 1 and int(flow_chk.isqrt_i64(p9_i64_min)) == 0, "G25-CPU-LOBBY-REPLAY Pass-10 isqrt_i64 edge mismatch")
	var p10_obs_bak: PackedByteArray = flow_chk.static_obs_u8.duplicate()
	flow_chk.static_obs_u8.fill(0)
	flow_chk.add_rect_obstacle_q10(0, 0, p9_i64_min, 10000)
	flow_chk.add_rect_obstacle_q10(0, 0, 10000, 0)
	flow_chk.add_rect_obstacle_q10(p9_i64_max, p9_i64_min, 10000, 10000)
	var p10_obs_sum: int = 0
	for p10_ob in flow_chk.static_obs_u8:
		p10_obs_sum += int(p10_ob)
	flow_chk.remove_rect_obstacle_q10(0, 0, p9_i64_min, 10000)
	flow_chk.static_obs_u8 = p10_obs_bak
	_assert_true(p10_obs_sum == 0, "G25-CPU-LOBBY-REPLAY Pass-10 add_rect_obstacle_q10 mutated static_obs_u8 (sum=%d)" % p10_obs_sum)
	_assert_true(int(flow_chk.propagate_blast_q10(32, 32, -1, 100000, 3, false, -1)) == 0 and int(flow_chk.propagate_blast_q10(32, 32, 2, 100000, 3, false, -1)) == 0, "G25-CPU-LOBBY-REPLAY Pass-10 propagate_blast_q10 must reject layers -1 and 2")
	_assert_true(int(flow_chk.eval_cbo_probe_q10(0, 0, 1, -1, 100000)) == 0 and int(flow_chk.eval_cbo_probe_q10(0, 0, 1, 2, 100000)) == 0 and int(flow_chk.eval_cbo_probe_q10(0, -1, 1, 0, 100000)) == 0 and int(flow_chk.eval_cbo_probe_q10(0, 2, 1, 0, 100000)) == 0, "G25-CPU-LOBBY-REPLAY Pass-10 eval_cbo_probe_q10 must reject invalid layers")
	_assert_true(int(flow_chk.atan2_bam(0, p9_i64_min)) == 2048 and int(flow_chk.atan2_bam(p9_i64_min, 0)) == 3072, "G25-CPU-LOBBY-REPLAY Pass-10 atan2_bam(INT64_MIN) mismatch (%d, %d)" % [int(flow_chk.atan2_bam(0, p9_i64_min)), int(flow_chk.atan2_bam(p9_i64_min, 0))])
	_assert_true(int(flow_chk.atan2_bam(p9_i64_min, p9_i64_min)) == 2560, "G25-CPU-LOBBY-REPLAY Pass-10 atan2_bam(MIN,MIN) expected 2560, got %d" % int(flow_chk.atan2_bam(p9_i64_min, p9_i64_min)))

	# Pass-11: Combat negative damage, FactionDB load clamping, int64 saturation, cast_3d_vision_q10 slope wrap
	# (a) Negative damage_q10 homing & artillery projectiles do not heal targets
	var p11_tgt_idx: int = -1
	for ui_p11 in range(root_ctrl.sim.units.size()):
		var u_p11: Dictionary = root_ctrl.sim.units[ui_p11]
		if bool(u_p11["alive"]) and int(u_p11["faction"]) == 1 and not bool(u_p11["is_static_building"]):
			p11_tgt_idx = ui_p11
			break
	_assert_true(p11_tgt_idx >= 0, "G25-CPU-LOBBY-REPLAY Pass-11 failed to find alive faction-1 target")
	if p11_tgt_idx >= 0:
		var p11_tgt: Dictionary = root_ctrl.sim.units[p11_tgt_idx]
		var p11_hp0: int = int(p11_tgt["hp_q10"])
		var p11_max_hp0: int = int(p11_tgt["max_hp_q10"])
		var p11_dom0: int = int(p11_tgt["domain"])
		var p11_lay0: int = int(p11_tgt["layer_id"])
		var p11_flash0: int = int(p11_tgt["hit_flash_ticks"])
		var p11_proj_bak: Array[Dictionary] = []
		p11_proj_bak.assign(root_ctrl.sim.projectiles.duplicate(true))
		var p11_vfx_sz0: int = root_ctrl.sim.pending_vfx_events.size()
		var p11_aud_sz0: int = root_ctrl.sim.pending_audio_events.size()
		var p11_dmg_bak: int = int(root_ctrl.sim.damage_dealt_q10_by_faction[0])
		p11_tgt["domain"] = 0
		p11_tgt["layer_id"] = 0
		var p11_tx: int = int(p11_tgt["x_q10"])
		var p11_ty: int = int(p11_tgt["y_q10"])
		var p11_tz: int = int(p11_tgt["z_q10"])
		root_ctrl.sim._detonate_homing_q10({
			"faction": 0, "damage_q10": -20480,
		}, p11_tx, p11_ty, p11_tz, p11_tgt)
		_assert_true(int(p11_tgt["hp_q10"]) == p11_hp0 and int(p11_tgt["hp_q10"]) <= p11_max_hp0, "G25-CPU-LOBBY-REPLAY Pass-11 negative-damage homing healed target (%d -> %d)" % [p11_hp0, int(p11_tgt["hp_q10"])])
		root_ctrl.sim.projectiles.clear()
		root_ctrl.sim.projectiles.append({
			"kind": _FactionDB.WEAPON_ARTILLERY, "faction": 0, "shooter_uid": -1,
			"target_uid": int(p11_tgt["uid"]), "target_layer": 0,
			"x0_q10": p11_tx, "y0_q10": p11_ty, "z0_q10": p11_tz,
			"tx_q10": p11_tx, "ty_q10": p11_ty, "tz_q10": p11_tz,
			"x_q10": p11_tx, "y_q10": p11_ty, "z_q10": p11_tz,
			"vx_q10": 0, "vy_q10": 0, "vz_q10": 0,
			"arc_h_q10": 0, "t_elapsed": 0, "t_total": 1,
			"damage_q10": -20480, "splash_r_cells": 2, "blast_p_q10": 0, "crater_r_q10": 0,
		})
		root_ctrl.sim._step_projectiles_q10()
		_assert_true(int(p11_tgt["hp_q10"]) == p11_hp0 and int(p11_tgt["hp_q10"]) <= p11_max_hp0, "G25-CPU-LOBBY-REPLAY Pass-11 negative-damage artillery healed target (%d -> %d)" % [p11_hp0, int(p11_tgt["hp_q10"])])
		root_ctrl.sim.projectiles.assign(p11_proj_bak)
		root_ctrl.sim.pending_vfx_events.resize(p11_vfx_sz0)
		root_ctrl.sim.pending_audio_events.resize(p11_aud_sz0)
		root_ctrl.sim.damage_dealt_q10_by_faction[0] = p11_dmg_bak
		p11_tgt["hp_q10"] = p11_hp0
		p11_tgt["domain"] = p11_dom0
		p11_tgt["layer_id"] = p11_lay0
		p11_tgt["hit_flash_ticks"] = p11_flash0

	# (b) RtsFactionDB.load_from_dict clamps malformed negative numeric fields & ability heal_q10
	var p11_db := _FactionDB.new()
	var p11_db_ok: bool = p11_db.load_from_dict({
		"schema": "vsfactions/1",
		"abilities": {
			"bad_ab": {"id": "bad_ab", "cooldown_ticks": -10, "duration_ticks": -5, "radius_vox": -8.0, "range_vox": -4.0, "heal_hp": -50.0},
		},
		"factions": {
			"bad_fac": {
				"buildings": [{
					"spec_id": "bad_b", "hp_q10": -10240, "vision_r_q10": -1024, "range_r_q10": -1024,
					"damage_q10": -20480, "footprint_half_q10": -2048, "radius_q10": -1024,
				}],
				"units": [{
					"spec_id": "bad_u", "hp_q10": -10240, "speed_q10": -4096, "vision_r_q10": -1024,
					"range_r_q10": -1024, "min_range_q10": 512, "damage_q10": -20480, "radius_q10": -1024,
				}],
			},
		},
	})
	_assert_true(p11_db_ok, "G25-CPU-LOBBY-REPLAY Pass-11 load_from_dict(malformed) returned false")
	var p11_u_spec: Dictionary = p11_db.get_spec_by_id("bad_fac", "bad_u")
	var p11_b_spec: Dictionary = p11_db.get_spec_by_id("bad_fac", "bad_b")
	var p11_ab_spec: Dictionary = p11_db.get_ability_spec("bad_ab")
	_assert_true(int(p11_u_spec.get("hp_q10", 0)) == 1024 and int(p11_u_spec.get("speed_q10", -1)) == 0 and int(p11_u_spec.get("vision_r_q10", -1)) == 0 and int(p11_u_spec.get("range_r_q10", -1)) == 0 and int(p11_u_spec.get("min_range_q10", -1)) == 0 and int(p11_u_spec.get("damage_q10", -1)) == 0 and int(p11_u_spec.get("radius_q10", 0)) == 1024, "G25-CPU-LOBBY-REPLAY Pass-11 unit spec not clamped: %s" % str(p11_u_spec))
	_assert_true(int(p11_b_spec.get("hp_q10", 0)) == 1024 and int(p11_b_spec.get("vision_r_q10", -1)) == 0 and int(p11_b_spec.get("range_r_q10", -1)) == 0 and int(p11_b_spec.get("damage_q10", -1)) == 0 and int(p11_b_spec.get("footprint_half_q10", -1)) == 0 and int(p11_b_spec.get("radius_q10", 0)) == 1024, "G25-CPU-LOBBY-REPLAY Pass-11 building spec not clamped: %s" % str(p11_b_spec))
	_assert_true(int(p11_ab_spec.get("cooldown_ticks", -1)) >= 0 and int(p11_ab_spec.get("duration_ticks", -1)) == 0 and int(p11_ab_spec.get("radius_q10", -1)) == 0 and int(p11_ab_spec.get("range_q10", -1)) == 0 and int(p11_ab_spec.get("heal_q10", -1)) == 0, "G25-CPU-LOBBY-REPLAY Pass-11 ability spec not clamped: %s" % str(p11_ab_spec))

	# (c) Saturating int64 add on credits_i64, harvest_income_total_i64, damage_dealt_q10_by_faction
	var p11_cred0_bak: int = int(root_ctrl.sim.credits_i64[0])
	var p11_harv0_bak: int = int(root_ctrl.sim.harvest_income_total_i64[0])
	var p11_dmg0_bak: int = int(root_ctrl.sim.damage_dealt_q10_by_faction[0])
	var p11_aud_bak_c: int = root_ctrl.sim.pending_audio_events.size()
	root_ctrl.sim.damage_dealt_q10_by_faction[0] = p9_i64_max - 5
	root_ctrl.sim._record_damage_dealt_q10(0, 1000, 0)
	_assert_true(int(root_ctrl.sim.damage_dealt_q10_by_faction[0]) == p9_i64_max, "G25-CPU-LOBBY-REPLAY Pass-11 damage_dealt_q10_by_faction wrapped: %d" % int(root_ctrl.sim.damage_dealt_q10_by_faction[0]))
	var p11_fac_idx: int = -1
	var p11_wrk_idx: int = -1
	for ui_s in range(root_ctrl.sim.units.size()):
		var u_s: Dictionary = root_ctrl.sim.units[ui_s]
		if bool(u_s["alive"]) and int(u_s["faction"]) == 0:
			if p11_fac_idx < 0 and bool(u_s["is_static_building"]) and str(u_s.get("role", "")) == "factory":
				p11_fac_idx = ui_s
			elif p11_wrk_idx < 0 and not bool(u_s["is_static_building"]):
				p11_wrk_idx = ui_s
	_assert_true(p11_fac_idx >= 0 and p11_wrk_idx >= 0, "G25-CPU-LOBBY-REPLAY Pass-11 missing faction-0 factory/unit for saturation test")
	if p11_fac_idx >= 0 and p11_wrk_idx >= 0:
		var p11_fac: Dictionary = root_ctrl.sim.units[p11_fac_idx]
		var p11_bq_bak: Array = (p11_fac["build_queue"] as Array).duplicate()
		var p11_bp_bak: int = int(p11_fac.get("build_progress_ticks", 0))
		var p11_arch0: String = root_ctrl.sim.get_faction_archetype(0)
		var p11_uspec0: Dictionary = root_ctrl.sim.faction_db.get_unit_spec_by_code(p11_arch0, 0)
		(p11_fac["build_queue"] as Array).append(str(p11_uspec0["spec_id"]))
		root_ctrl.sim.credits_i64[0] = p9_i64_max - 10
		var p11_cancel_ok: bool = root_ctrl.sim.apply_command(_Journal.make_command(root_ctrl.sim.sim_tick + 1, 0, _Journal.CmdType.CMD_CANCEL_QUEUE, PackedInt64Array([int(p11_fac["uid"]), (p11_fac["build_queue"] as Array).size() - 1])), false)
		_assert_true(p11_cancel_ok and int(root_ctrl.sim.credits_i64[0]) == p9_i64_max, "G25-CPU-LOBBY-REPLAY Pass-11 CMD_CANCEL_QUEUE credits wrapped: %d" % int(root_ctrl.sim.credits_i64[0]))
		p11_fac["build_queue"] = p11_bq_bak
		p11_fac["build_progress_ticks"] = p11_bp_bak
		var p11_wrk_bak: Dictionary = (root_ctrl.sim.units[p11_wrk_idx] as Dictionary).duplicate(true)
		var p11_wrk: Dictionary = root_ctrl.sim.units[p11_wrk_idx]
		p11_wrk["order_type"] = root_ctrl.sim.ORDER_HARVEST
		p11_wrk["harvest_target_id"] = -1
		p11_wrk["cargo_i64"] = 50
		p11_wrk["x_q10"] = int(p11_fac["x_q10"])
		p11_wrk["y_q10"] = int(p11_fac["y_q10"])
		root_ctrl.sim.credits_i64[0] = p9_i64_max - 10
		root_ctrl.sim.harvest_income_total_i64[0] = p9_i64_max - 10
		root_ctrl.sim._step_unit_orders_q10(p11_wrk)
		_assert_true(int(root_ctrl.sim.credits_i64[0]) == p9_i64_max and int(root_ctrl.sim.harvest_income_total_i64[0]) == p9_i64_max, "G25-CPU-LOBBY-REPLAY Pass-11 harvest deposit wrapped (cred=%d harv=%d)" % [int(root_ctrl.sim.credits_i64[0]), int(root_ctrl.sim.harvest_income_total_i64[0])])
		root_ctrl.sim.units[p11_wrk_idx] = p11_wrk_bak
	root_ctrl.sim.credits_i64[0] = p11_cred0_bak
	root_ctrl.sim.harvest_income_total_i64[0] = p11_harv0_bak
	root_ctrl.sim.damage_dealt_q10_by_faction[0] = p11_dmg0_bak
	root_ctrl.sim.pending_audio_events.resize(p11_aud_bak_c)

	# (d) cast_3d_vision_q10 slope wrap at extreme eye_z = INT64_MIN
	var FlowCls_p11: GDScript = load("res://rts_template/RtsFlowField.gd") as GDScript
	var p11_flow: RefCounted = FlowCls_p11.new() as RefCounted
	p11_flow.init_from_terrain(null, {}, 2)
	p11_flow.slab_floor_q10.fill(0)
	p11_flow.water_level_q10 = -100000
	p11_flow.brick_solid_mask_u16.fill(0)
	p11_flow.cast_3d_vision_q10(0, 0, 64, 64, p9_i64_min, 10, 0)
	var p11_vis_cnt: int = 0
	for p11_vb in p11_flow._vis_buckets[0][0]:
		p11_vis_cnt += int(p11_vb)
	_assert_true(p11_vis_cnt < 317, "G25-CPU-LOBBY-REPLAY Pass-11 cast_3d_vision_q10(eye_z=INT64_MIN) wrapped (visible=%d, expected < 317)" % p11_vis_cnt)

	# 8. Dispose cleanly + wipe temp directory
	_dispose_rts_root_node(root_ctrl)
	_rm_dir_recursive(tmp_dir)
	_tmp_replay_dirs.erase(tmp_dir)
	_assert_true(not DirAccess.dir_exists_absolute(tmp_dir), "G25-CPU-LOBBY-REPLAY failed to remove temp dir %s" % tmp_dir)
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - orphans_base)
	_assert_true(orphans_d == 0, "G25-CPU-LOBBY-REPLAY orphan leak: delta=%d" % orphans_d)
	print("PASS G25-CPU-LOBBY-REPLAY: scenes OK | 3-FFA->1v1 [0,2] | VSRS+VSRJ+meta exact hash=%d (T=%d) | orphans=%d | tmp cleaned" % [expected_hash, expected_tick, orphans_d])


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G25-VK-UNIQUE-3FFA + Showcase Captures
# ---------------------------------------------------------------------------

func _reveal_all_fow(r_node: Control) -> void:
	if r_node == null or r_node.sim == null or r_node.sim.flow == null:
		return
	var fl = r_node.sim.flow
	fl.vis_mask[0].fill(1)
	fl.explored_mask[0].fill(1)
	if r_node.fow != null:
		r_node.fow.set_vision_masks(fl.explored_mask[0], fl.vis_mask[0])
		r_node.fow.commit_texture(1.0)


func _spawn_showcase_diorama(r_node: Control) -> int:
	var sim = r_node.sim
	var db = sim.faction_db
	sim.units.clear()
	sim.projectiles.clear()
	sim.pending_vfx_events.clear()
	sim.pending_carve_events.clear()
	sim.pending_env_events.clear()
	sim.pending_audio_events.clear()
	sim.autopilot_enabled = false

	# Clean NW plateau on desert_canyon.vsmap.json: x in [-400, -136], y in [-384, -140], flat z = 18.0
	var placements: Array[Array] = [
		# Vanguard (slot 0 — Blue, West/SW wing facing East)
		[0, "power_plant",     -384, -374, 0],
		[0, "power_plant",     -384, -324, 0],
		[0, "radar_relay",     -384, -270, 0],
		[0, "war_factory",     -384, -210, 0],
		[0, "tech_center",     -384, -152, 0],
		[0, "heavy_armory",    -324, -152, 0],
		[0, "flak_turret",     -324, -264, 0],
		[0, "howitzer_spg",    -328, -310, 128],
		[0, "grizzly_tank",    -316, -218, 0],
		[0, "siege_mech",      -294, -198, 128],
		[0, "vanguard_trooper",-300, -242, 64],
		[0, "vanguard_trooper",-286, -234, 64],

		# Synapse (slot 1 — Crimson, East/SE wing facing West)
		[1, "fusion_core",     -150, -326, 0],
		[1, "sensor_spire",    -150, -270, 0],
		[1, "cyber_foundry",   -150, -210, 0],
		[1, "neuro_nexus",     -150, -152, 0],
		[1, "apex_conduit",    -210, -152, 0],
		[1, "sam_battery",     -208, -268, 0],
		[1, "interceptor_gunship", -196, -214, 2048],
		[1, "pulse_skiff",     -220, -220, 2048],
		[1, "aegis_walker",    -242, -198, 1920],
		[1, "synapse_trooper", -238, -242, 1984],
		[1, "synapse_trooper", -252, -234, 1984],

		# Nomad (slot 2 — Gold, North wing facing South)
		[2, "wind_turbine",    -324, -372, 0],
		[2, "comms_mast",      -268, -374, 0],
		[2, "motor_yard",      -212, -370, 0],
		[2, "scrap_foundry",   -298, -320, 0],
		[2, "citadel_works",   -238, -320, 0],
		[2, "pillbox_gun",     -268, -284, 0],
		[2, "dune_skiff",      -298, -274, 1024],
		[2, "rocket_buggy",    -238, -274, 1024],
		[2, "gunship_raider",  -268, -216, 1024],
		[2, "nomad_raider",    -282, -262, 1024],
		[2, "nomad_raider",    -254, -262, 1024],
	]

	var spawned_aids: Dictionary = {}
	for row in placements:
		var slot: int = int(row[0])
		var spec_id: String = str(row[1])
		var wx: int = int(row[2])
		var wy: int = int(row[3])
		var yaw_bam: int = int(row[4])
		var arch: String = sim.get_faction_archetype(slot)
		var spec: Dictionary = db.get_spec_by_id(arch, spec_id)
		if spec.is_empty():
			continue
		var uid: int = sim.spawn_from_spec_q10(spec, slot, wx << 10, wy << 10, {"yaw_bam": yaw_bam})
		if uid >= 0:
			var u_ref: Dictionary = sim._find_unit_by_uid(uid)
			if not u_ref.is_empty():
				u_ref["yaw_bam"] = yaw_bam
				u_ref["turret_yaw_bam"] = yaw_bam
			var aid: String = str(spec.get("asset_id", ""))
			spawned_aids[aid] = true
			if r_node.asset_loader != null:
				r_node.asset_loader.call("ensure_asset_registered_now", aid)

	# Clear leftover build/env state and reveal the entire showcase arena
	sim.recompute_all_factions_power_and_tech()
	_reveal_all_fow(r_node)
	r_node._last_entities = sim.build_batch_entities()
	r_node._cam_center = Vector3(-246.0, -274.0, 18.0)
	r_node._cam_yaw = 0.0
	r_node._cam_zoom = 0.94
	r_node.rig.set_camera(r_node._cam_center, r_node._cam_yaw, r_node._cam_zoom, 42.8)
	return spawned_aids.size()


func _measure_faction_pixels(img: Image) -> Dictionary:
	var w: int = img.get_width()
	var h: int = img.get_height()
	var x0: int = int(round(w * 0.04))
	var x1: int = int(round(w * 0.96))
	var y0: int = int(round(h * 0.08))
	var y1: int = int(round(h * 0.80))
	var blue_cnt: int = 0
	var crimson_cnt: int = 0
	var gold_cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var c: Color = img.get_pixel(x, y)
			if c.b > 0.36 and (c.b - c.r) > 0.14 and (c.b - c.g) > 0.03:
				blue_cnt += 1
			elif c.r > 0.42 and (c.r - c.b) > 0.22 and (c.r - c.g) > 0.18:
				crimson_cnt += 1
			elif c.r > 0.72 and c.g > 0.60 and c.b < 0.48 and (c.r - c.b) > 0.38 and (c.g - c.b) > 0.28:
				gold_cnt += 1
	return {"blue": blue_cnt, "crimson": crimson_cnt, "gold": gold_cnt}


func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_vk_phase = 0
	_vk_tick = 0
	_vk_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	_vk_replay_dir = "/tmp/vs_g25_vk_replays_%d" % Time.get_ticks_usec()
	_tmp_replay_dirs.append(_vk_replay_dir)
	DirAccess.make_dir_recursive_absolute(_vk_replay_dir)

	var RootCls: GDScript = load(RTS_ROOT_SCRIPT_PATH) as GDScript
	_rts_root = RootCls.new() as Control
	_rts_root.match_factions = PackedStringArray(["vanguard", "synapse", "nomad"])
	_rts_root.replays_dir = _vk_replay_dir
	_rts_root.show_lobby_on_start = false
	_root_node.add_child(_rts_root)
	_rts_root.set_autopilot_enabled(false)
	_rts_root.set_physics_process(false)


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	_vk_tick += 1
	if _rts_root == null:
		return true

	# Phase 0: Initialize diorama after _ready() has fired, then stabilize atlases (12 frames)
	if _vk_phase == 0:
		if _vk_tick == 1:
			_rts_root.lobby.configure_and_launch(["vanguard", "synapse", "nomad"], DESERT_MAP_PATH, false)
			_rts_root.set_physics_process(false)
			var distinct_spawned: int = _spawn_showcase_diorama(_rts_root)
			_assert_true(distinct_spawned == 30, "G25-VK-UNIQUE-3FFA expected 30 distinct faction assets spawned, got %d" % distinct_spawned)
		_reveal_all_fow(_rts_root)
		_rts_root.rig.render_frame(_rts_root._last_entities, _rts_root.lighting, 0.016)
		if _vk_tick == 12:
			var aud: Dictionary = _rts_root.rig.run_scene_audit(_rts_root._last_entities, _rts_root.lighting)
			_g25_combat_dc = int(aud.get("draw_calls_total", 999))
			_g25_imp_sb = _count_lru_sbs(_rts_root.rig.batch.impostor_lru)
			_g25_shd_sb = _count_lru_sbs(_rts_root.rig.batch.shadow_lru)
			_assert_true(bool(aud.get("ok", false)) and _g25_combat_dc <= 18, "G25-VK-UNIQUE-3FFA CombatDC=%d > 18 issues=%s" % [_g25_combat_dc, str(aud.get("issues", []))])
			_assert_true(_g25_shd_sb > 0 and _g25_shd_sb <= 13, "G25-VK-UNIQUE-3FFA Shadow Atlas SB=%d > 13/16" % _g25_shd_sb)
			_assert_true(_g25_imp_sb > 0 and _g25_imp_sb <= 64, "G25-VK-UNIQUE-3FFA Impostor Atlas SB=%d > 64/64" % _g25_imp_sb)

			# Switch briefly to strategic 9/9 zoom 0.25 to measure StratDC
			_rts_root._cam_zoom = 0.25
			_rts_root.rig.set_camera(_rts_root._cam_center, _rts_root._cam_yaw, 0.25, 42.8)
			_vk_phase = 1
			_vk_tick = 0
		return false

	# Phase 1: Measure 9/9 StratDC over 4 frames at zoom 0.25
	if _vk_phase == 1:
		var tel9: Dictionary = _rts_root.rig.render_frame(_rts_root._last_entities, _rts_root.lighting, 0.05)
		if _vk_tick == 4:
			_g25_strat_dc = int(tel9.get("draw_calls_total", 999))
			_assert_true(_g25_strat_dc <= 4, "G25-VK-UNIQUE-3FFA 9/9 StratDC=%d > 4" % _g25_strat_dc)
			# Restore hero combat zoom for showcase capture
			_rts_root._cam_zoom = 0.94
			_rts_root.rig.set_camera(_rts_root._cam_center, _rts_root._cam_yaw, 0.94, 42.8)
			_vk_phase = 2
			_vk_tick = 0
		return false

	# Phase 2: Settle 4 frames at hero zoom, inspect faction pixels & capture Showcase #1
	if _vk_phase == 2:
		_reveal_all_fow(_rts_root)
		_rts_root.rig.render_frame(_rts_root._last_entities, _rts_root.lighting, 0.016)
		if _vk_tick == 4:
			var img: Image = _root_vp.get_texture().get_image()
			_assert_true(img != null and not img.is_empty(), "G25-VK-UNIQUE-3FFA failed to read viewport image")
			if img != null and not img.is_empty():
				var px: Dictionary = _measure_faction_pixels(img)
				_g25_blue_px = int(px["blue"])
				_g25_crimson_px = int(px["crimson"])
				_g25_gold_px = int(px["gold"])
				_assert_true(_g25_blue_px >= 120, "G25-VK-UNIQUE-3FFA insufficient Vanguard blue pixels (%d)" % _g25_blue_px)
				_assert_true(_g25_crimson_px >= 120, "G25-VK-UNIQUE-3FFA insufficient Synapse crimson pixels (%d)" % _g25_crimson_px)
				_assert_true(_g25_gold_px >= 120, "G25-VK-UNIQUE-3FFA insufficient Nomad gold pixels (%d)" % _g25_gold_px)

				var all_ok: bool = (_g25_combat_dc <= 18) and (_g25_strat_dc <= 4) and (_g25_shd_sb <= 13) and (_g25_imp_sb <= 64) and (_g25_blue_px >= 120) and (_g25_crimson_px >= 120) and (_g25_gold_px >= 120)
				if all_ok:
					var out1: String = ProjectSettings.globalize_path("res://").path_join("../../docs/media/v156_unique_3faction_showcase.png").simplify_path()
					DirAccess.make_dir_recursive_absolute(out1.get_base_dir())
					img.save_png(out1)

			# Save demo replay into isolated temp dir & open Match Lobby on Replays tab
			var sr: Dictionary = _rts_root.save_replay_bundle_to_disk("v156_desert_3ffa_showcase")
			_assert_true(bool(sr.get("ok", false)), "G25-VK-UNIQUE-3FFA demo replay save failed")
			_rts_root.lobby.open_lobby(_rts_root.list_saved_replays())
			if _rts_root.lobby._tabs != null:
				_rts_root.lobby._tabs.current_tab = 1
			_rts_root.lobby.set_feedback("Saved v156_desert_3ffa_showcase (.vsrs + .vsrj + .meta.json)")
			_vk_phase = 3
			_vk_tick = 0
		return false

	# Phase 3: Render 3 frames with Lobby overlay visible, verify live focus/input isolation, capture Showcase #2, clean up
	if _vk_phase == 3:
		if _vk_tick == 1:
			_rts_root.debug_overlay.clear_layers()
			_rts_root.lobby._tag_edit.grab_focus()
			_assert_true(_rts_root.lobby._tag_edit.has_focus(), "G25-VK-UNIQUE-3FFA _tag_edit failed to grab focus")
			var ev_l_vk := InputEventKey.new()
			ev_l_vk.keycode = KEY_L
			ev_l_vk.pressed = true
			_rts_root._unhandled_input(ev_l_vk)
			_assert_true(_rts_root.lobby.visible, "G25-VK-UNIQUE-3FFA KEY_L closed lobby while _tag_edit had focus")
			var ev_f1_vk := InputEventKey.new()
			ev_f1_vk.keycode = KEY_F1
			ev_f1_vk.pressed = true
			_rts_root.debug_overlay._unhandled_input(ev_f1_vk)
			_assert_true(not _rts_root.debug_overlay.visible, "G25-VK-UNIQUE-3FFA KEY_F1 opened debug_overlay while lobby was visible")
			_rts_root.lobby._tag_edit.release_focus()
		if _vk_tick == 3:
			var img2: Image = _root_vp.get_texture().get_image()
			_assert_true(img2 != null and not img2.is_empty(), "G25-VK-UNIQUE-3FFA failed to read lobby viewport image")
			if img2 != null and not img2.is_empty():
				var all_ok2: bool = (_g25_combat_dc <= 18) and (_g25_strat_dc <= 4) and (_g25_shd_sb <= 13) and (_g25_imp_sb <= 64) and (_g25_blue_px >= 120) and (_g25_crimson_px >= 120) and (_g25_gold_px >= 120)
				if all_ok2:
					var out2: String = ProjectSettings.globalize_path("res://").path_join("../../docs/media/v156_lobby_replay_showcase.png").simplify_path()
					DirAccess.make_dir_recursive_absolute(out2.get_base_dir())
					img2.save_png(out2)
			_rts_root.lobby.visible = false
			_dispose_rts_root_sync()
			_cleanup_tmp_dirs()
			var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_baseline_orphans)
			_assert_true(orphans_d == 0, "G25-VK-UNIQUE-3FFA orphan leak after dispose: delta=%d" % orphans_d)
			print("PASS G25-VK-UNIQUE-3FFA: 30 unique assets | CombatDC=%d<=18 | 9/9=%d<=4 | ShdSB=%d/16 (<=13) | ImpSB=%d/64 | RGB(B=%d,R=%d,G=%d) | orphans=%d" % [
				_g25_combat_dc, _g25_strat_dc, _g25_shd_sb, _g25_imp_sb,
				_g25_blue_px, _g25_crimson_px, _g25_gold_px, orphans_d,
			])
			return true
		return false

	return true


func get_handover_metrics() -> Dictionary:
	return {
		"g25_combat_dc": _g25_combat_dc,
		"g25_strat_dc": _g25_strat_dc,
		"g25_imp_sb": _g25_imp_sb,
		"g25_shd_sb": _g25_shd_sb,
		"g25_lockstep_hash": _g25_lockstep_hash,
		"g25_blue_px": _g25_blue_px,
		"g25_crimson_px": _g25_crimson_px,
		"g25_gold_px": _g25_gold_px,
	}


func cleanup() -> void:
	_dispose_rts_root_sync()
	_cleanup_tmp_dirs()
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()
