@tool
extends RefCounted

## VoxelStack Studio v1.5.3 — Gate G22 Verification Module (<= 380 lines)
## G22-REPLAY, G22-ECON-AI, G22-AUDIO, G22-PATH-A (Headless + Live Vulkan), G22-RTS-VK (Live Vulkan).

const _Terrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _Journal := preload("res://rts_template/RtsCommandJournal.gd")
const _SkirmishAI := preload("res://rts_template/RtsSkirmishAI.gd")
const _AudioBus := preload("res://rts_template/RtsAudioBus.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")

const MAP_PATH := "res://rts_template/maps/skirmish_valley.vsmap.json"
const RTS_SCENE_PATH := "res://rts_template/RtsStarterScene.tscn"
const TEMP_DIR := "user://_test_g22_path_a"
const PATH_A_PNG := "/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v153_path_a_batch_showcase.png"
const RTS_PNG := "/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v153_rts_debug_minimap.png"

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null
var _vk_phase: int = 0
var _vk_tick: int = 0
var _pa_holder: Control = null
var _pa_batch: Node2D = null
var _pa_subvp_cnt: int = 0
var _rts_root: Control = null
var _rts_combat_dc: int = 999
var _rts_strat_dc: int = 999
var _replay_hash: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


static func _new_sim(with_init: bool = true) -> Array:
	var terr := _Terrain.new()
	var lr: Dictionary = terr.load_map(MAP_PATH)
	var sim := _Sim.new()
	if with_init: sim.init_sim("", terr, lr.get("map", {}))
	else: sim.init_empty_sim(terr, lr.get("map", {}))
	return [terr, sim]


static func _free_sim(terr: MeshInstance3D) -> void:
	if terr != null and is_instance_valid(terr):
		terr.cleanup_gpu()
		terr.free()


static func _rm_dir_recursive(abs_dir: String) -> void:
	if not DirAccess.dir_exists_absolute(abs_dir): return
	var da := DirAccess.open(abs_dir)
	if da == null: return
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if fn != "." and fn != "..":
			var p: String = abs_dir.path_join(fn)
			if da.current_is_dir(): _rm_dir_recursive(p)
			else: DirAccess.remove_absolute(p)
		fn = da.get_next()
	da.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


static func _cleanup_temp_dir() -> void:
	_rm_dir_recursive(ProjectSettings.globalize_path(TEMP_DIR))


func _generate_fixtures(need_sheet: bool) -> Dictionary:
	_cleanup_temp_dir()
	var tmp_abs: String = ProjectSettings.globalize_path(TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(tmp_abs)
	var cli_py: String = ProjectSettings.globalize_path("res://").path_join("../../cli.py").simplify_path()
	var mech_dir: String = tmp_abs.path_join("mech_pa")
	var sheet_dir: String = tmp_abs.path_join("trooper_sh")
	var out_pa: Array = []
	var rc_pa: int = OS.execute("python3", [cli_py, "export-path-a", ProjectSettings.globalize_path("res://vertical_slice/assets/mech_walker.vsvox"), "--out", mech_dir], out_pa, true)
	_assert_true(rc_pa == 0 and FileAccess.file_exists(mech_dir.path_join("metadata.json")), "G22-PATH-A cli export-path-a failed (rc=%d)" % rc_pa)
	if need_sheet:
		var out_sh: Array = []
		var rc_sh: int = OS.execute("python3", [
			cli_py, "export-spritesheet", ProjectSettings.globalize_path("res://vertical_slice/assets/trooper.vsvox"),
			"--dirs", "16", "--shadow", "projected", "--outline", "1", "--maps", "normal,emissive,depth", "--out", sheet_dir,
		], out_sh, true)
		_assert_true(rc_sh == 0 and FileAccess.file_exists(sheet_dir.path_join("trooper_sheet.json")), "G22-PATH-A cli export-spritesheet failed (rc=%d)" % rc_sh)
	return {"mech_dir": mech_dir, "sheet_dir": sheet_dir}


static func _count_subviewports(node: Node) -> int:
	var cnt: int = 1 if (node is SubViewport) else 0
	for ch in node.get_children(true): cnt += _count_subviewports(ch)
	return cnt


func run_headless_gates(assert_fn: Callable, root_node: Node = null) -> void:
	_assert_fn = assert_fn; _root_node = root_node
	_test_g22_replay_headless()
	_test_g22_econ_ai_headless()
	_test_g22_audio_headless()
	_test_g22_path_a_headless()
	_cleanup_temp_dir()
	_root_node = null; _assert_fn = Callable()


func _test_g22_replay_headless() -> void:
	const CHECK_TICKS := [60, 61, 62, 90, 120, 180]
	var pair0: Array = _new_sim(true)
	var t_orig: MeshInstance3D = pair0[0]; var sim_orig: RefCounted = pair0[1]
	sim_orig.autopilot_enabled = true; sim_orig.set_replay_mode(false)
	var hashes: Dictionary = {}; var snap60 := PackedByteArray()
	for _i in range(180):
		sim_orig.step_fixed_tick()
		if sim_orig.sim_tick == 60: snap60 = _Journal.encode_snapshot(sim_orig, t_orig)
		if sim_orig.sim_tick in CHECK_TICKS: hashes[sim_orig.sim_tick] = sim_orig.compute_sim_lockstep_hash()
	var j_bytes: PackedByteArray = sim_orig.journal.encode_journal(180, int(hashes[180]))
	var cmd_count: int = sim_orig.journal.commands.size()
	_free_sim(t_orig)

	_assert_true(not snap60.is_empty() and cmd_count > 0, "G22-REPLAY failed to capture VSRS/VSRJ (cmds=%d)" % cmd_count)
	var j_dec: Dictionary = _Journal.decode_journal(j_bytes)
	_assert_true(bool(j_dec.get("ok", false)) and int(j_dec.get("final_hash_i64", 0)) == int(hashes[180]), "G22-REPLAY VSRJ decode failed")

	for mode_replay in [true, false]:
		var pair_r: Array = _new_sim(false)
		var tr: MeshInstance3D = pair_r[0]; var sr: RefCounted = pair_r[1]
		var dec_r: Dictionary = _Journal.decode_snapshot(sr, snap60, tr)
		_assert_true(bool(dec_r.get("ok", false)), "G22-REPLAY VSRS decode failed (rep=%s)" % str(mode_replay))
		if mode_replay:
			sr.journal.clear()
			for c in j_dec["commands"]: sr.journal.record(c)
		sr.set_replay_mode(mode_replay); sr.autopilot_enabled = not mode_replay
		_assert_true(sr.compute_sim_lockstep_hash() == int(hashes[60]), "G22-REPLAY T=60 hash mismatch (rep=%s)" % str(mode_replay))
		for _i in range(120):
			sr.step_fixed_tick()
			if sr.sim_tick in CHECK_TICKS:
				_assert_true(sr.compute_sim_lockstep_hash() == int(hashes[sr.sim_tick]), "G22-REPLAY T=%d hash mismatch (rep=%s)" % [sr.sim_tick, str(mode_replay)])
		_free_sim(tr)

	for dt_u in [360, 50]:
		var pair_h: Array = _new_sim(true)
		var th: MeshInstance3D = pair_h[0]; var sh: RefCounted = pair_h[1]
		sh.autopilot_enabled = true; sh.set_replay_mode(false)
		var cur_u: int = 0
		while cur_u < 21600:
			var step_u: int = mini(dt_u, 21600 - cur_u)
			sh.step_fixed_units(step_u); cur_u += step_u
		_assert_true(sh.compute_sim_lockstep_hash() == int(hashes[180]), "G22-REPLAY Autopilot dt_u=%d mismatch" % dt_u)
		_free_sim(th)
	_replay_hash = int(hashes[180])
	# M3-08: reject tick >= 2^32 instead of emitting a corrupt truncated-header VSRJ
	var j_ovf := _Journal.new()
	var ovf_tick: int = (1 << 32) + 10
	j_ovf.record(_Journal.make_command(ovf_tick, 0, _Journal.CmdType.CMD_STOP))
	_assert_true(j_ovf.commands.is_empty() and j_ovf.final_tick == 0, "G22-REPLAY M3-08 record() accepted tick >= 2^32")
	_assert_true(j_ovf.encode_journal(ovf_tick, 123).is_empty(), "G22-REPLAY M3-08 encode_journal() accepted final_tick >= 2^32")
	j_ovf.commands.append(_Journal.make_command(ovf_tick, 0, _Journal.CmdType.CMD_STOP))
	_assert_true(j_ovf.encode_journal(10, 123).is_empty(), "G22-REPLAY M3-08 encode_journal() accepted cmd tick >= 2^32")
	# M3-09: decode_journal() rejects negative command tick (-50)
	var neg_pay := StreamPeerBuffer.new(); neg_pay.big_endian = false
	neg_pay.put_64(-50); neg_pay.put_32(0); neg_pay.put_32(_Journal.CmdType.CMD_STOP); neg_pay.put_u32(0); neg_pay.put_64(0)
	var neg_hdr := StreamPeerBuffer.new(); neg_hdr.big_endian = false
	neg_hdr.put_data(_Journal.VSRJ_MAGIC.to_ascii_buffer()); neg_hdr.put_u32(1); neg_hdr.put_u32(1); neg_hdr.put_u32(10)
	neg_hdr.put_u32(_Journal._fnv1a_32_continue(_Journal.fnv1a_32_bytes(neg_hdr.data_array, 4, 12), neg_pay.data_array))
	var neg_bytes: PackedByteArray = neg_hdr.data_array; neg_bytes.append_array(neg_pay.data_array)
	var neg_dec: Dictionary = _Journal.decode_journal(neg_bytes)
	_assert_true(not bool(neg_dec.get("ok", true)) and str(neg_dec.get("error", "")).find("negative") >= 0, "G22-REPLAY M3-09 decode_journal() accepted negative tick")
	print("PASS G22-REPLAY: T=[60,61,62,90,120,180] Replay+Resume+Autopilot(20/60/144Hz)=MATCH (%d)" % _replay_hash)


func _test_g22_econ_ai_headless() -> void:
	var pair: Array = _new_sim(true)
	var terr: MeshInstance3D = pair[0]; var sim: RefCounted = pair[1]
	sim.autopilot_enabled = false; sim.set_replay_mode(false)
	var fac_uid: int = -1; var tank_uid: int = -1
	for u in sim.units:
		if int(u["faction"]) == 0 and bool(u["is_static_building"]) and fac_uid < 0: fac_uid = int(u["uid"])
		elif int(u["faction"]) == 0 and str(u["asset_id"]) == "grizzly" and tank_uid < 0: tank_uid = int(u["uid"])
	var harv_uid: int = sim.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": -256 * 1024, "y_q10": 144 * 1024, "speed_q10": 40960, "hp_q10": 92160})
	sim.apply_command(_Journal.make_command(1, 0, _Journal.CmdType.CMD_HARVEST, PackedInt64Array([0, harv_uid])))
	sim.apply_command(_Journal.make_command(1, 0, _Journal.CmdType.CMD_SET_RALLY, PackedInt64Array([fac_uid, -140 * 1024, 64 * 1024])))
	sim.apply_command(_Journal.make_command(1, 0, _Journal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([fac_uid, 0])))
	var cnt_pre: int = sim.units.size()
	for _t in range(240): sim.step_fixed_tick()
	var nu: Dictionary = sim.units[sim.units.size() - 1] if sim.units.size() == cnt_pre + 1 else {}
	_assert_true(int(sim.harvest_income_total_i64[0]) > 0 and int(sim.resource_nodes[0]["remaining_i64"]) < 5000, "G22-ECON-AI harvest cycle failed")
	_assert_true(not nu.is_empty() and str(nu["asset_id"]) == "trooper" and int(nu["order_tx_q10"]) == -140 * 1024 and int(nu["order_ty_q10"]) == 64 * 1024, "G22-ECON-AI factory build_queue + rally_point failed")

	var tu: Dictionary = sim._find_unit_by_uid(tank_uid)
	_assert_true(sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_ATTACK_MOVE, PackedInt64Array([0, 0, tank_uid]))) and int(tu["order_type"]) == _Sim.ORDER_ATTACK_MOVE, "G22-ECON-AI CMD_ATTACK_MOVE failed")
	_assert_true(sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_HOLD_FIRE, PackedInt64Array([1, tank_uid]))) and bool(tu["hold_fire"]), "G22-ECON-AI CMD_HOLD_FIRE failed")
	_assert_true(sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_PATROL, PackedInt64Array([int(tu["x_q10"]) + 4096, int(tu["y_q10"]), tank_uid]))) and int(tu["order_type"]) == _Sim.ORDER_PATROL, "G22-ECON-AI CMD_PATROL failed")
	for _t in range(25): sim.step_fixed_tick()
	_assert_true(sim.apply_command(_Journal.make_command(sim.sim_tick + 1, 0, _Journal.CmdType.CMD_STOP, PackedInt64Array([tank_uid]))) and int(tu["order_type"]) == _Sim.ORDER_NONE and int(tu["vx_q10"]) == 0, "G22-ECON-AI CMD_STOP failed")
	_free_sim(terr)

	var pair_ai: Array = _new_sim(false)
	var t_ai: MeshInstance3D = pair_ai[0]; var s_ai: RefCounted = pair_ai[1]
	s_ai.autopilot_enabled = true; s_ai.set_replay_mode(false)
	s_ai.spawn_unit_q10({"asset_id": "power_factory", "faction": 1, "x_q10": 200 * 1024, "y_q10": 0, "is_static_building": true, "vision_r_q10": 40 * 1024})
	s_ai.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": 90 * 1024, "y_q10": 0, "vision_r_q10": 24 * 1024})
	s_ai.refresh_all_vision_now()
	_assert_true(not s_ai.flow.is_cell_visible_q10(1, s_ai.flow.world_to_cell_y(0) * s_ai.flow.cw + s_ai.flow.world_to_cell_x(90 * 1024)), "G22-ECON-AI expected hidden enemy")
	for _t in range(125): s_ai.step_fixed_tick()
	var fow_leaks: int = 0
	for c in s_ai.journal.commands:
		if int(c["faction"]) == 1 and int(c["cmd_type"]) == _Journal.CmdType.CMD_ATTACK_MOVE:
			var args: PackedInt64Array = c["args"]
			if args.size() >= 2 and absi(int(args[0]) - 90 * 1024) < 16384 and absi(int(args[1])) < 16384: fow_leaks += 1
	_assert_true(fow_leaks == 0 and int(s_ai.ai_states[1]["phase"]) != 3, "G22-ECON-AI FOW leak detected (%d)" % fow_leaks)
	# M3-10: uniform 16-vox floor grid snapping in RtsSkirmishAI (+16383 -> 0, -16383 -> -16384)
	var ai_grid := _SkirmishAI.new(1)
	var mock_sim := _GridMockSim.new()
	var sp_pos: Vector2i = ai_grid._find_build_spot_q10(mock_sim, {"x_q10": 16383 - 114688, "y_q10": 16383}, 16384)
	var sp_neg: Vector2i = ai_grid._find_build_spot_q10(mock_sim, {"x_q10": -16383 - 114688, "y_q10": -16383}, 16384)
	_assert_true(sp_pos == Vector2i(0, 0) and sp_neg == Vector2i(-16384, -16384), "G22-ECON-AI M3-10 grid snap mismatch: pos=%s neg=%s" % [str(sp_pos), str(sp_neg)])
	_free_sim(t_ai)
	print("PASS G22-ECON-AI: Harvest + Queue/Rally + Orders + AI_FOW(leaks=0)")


func _test_g22_audio_headless() -> void:
	var pair: Array = _new_sim(false)
	var terr: MeshInstance3D = pair[0]; var sim: RefCounted = pair[1]
	sim.spawn_unit_q10({"asset_id": "trooper", "faction": 0, "x_q10": 240 * 1024, "y_q10": -160 * 1024, "vision_r_q10": 64 * 1024})
	sim.refresh_all_vision_now()
	var bus := _AudioBus.new()
	_root_node.add_child(bus); bus.reset_telemetry()
	for k in ["fire", "laser", "blast", "hit", "build", "ui"]:
		var st: AudioStreamWAV = bus.get_stream(k)
		_assert_true(st != null and st.format == AudioStreamWAV.FORMAT_16_BITS and st.mix_rate == 22050 and not st.stereo and st.data.size() >= 128, "G22-AUDIO invalid synth stream: %s" % k)
	var cam_c := Vector3(240.0, -160.0, 0.0)
	sim.pending_audio_events.append({"kind": "fire", "faction": 1, "x_q10": -350 * 1024, "y_q10": -350 * 1024})
	_assert_true(bus.drain_and_play(sim, cam_c, 0.0, null) == 0 and bus.fow_muted_count >= 1, "G22-AUDIO enemy FOW mute failed")
	for cs in [["ui", 240, -160, 0.0, linear_to_db(0.55)], ["fire", 120, -160, -0.5, linear_to_db(0.72 * pow(1.0 - 120.0 / 420.0, 2.0))], ["laser", 420, -160, 0.75, linear_to_db(0.68 * pow(1.0 - 180.0 / 420.0, 2.0))]]:
		bus.reset_cooldowns()
		sim.pending_audio_events.append({"kind": cs[0], "faction": 0, "x_q10": int(cs[1]) * 1024, "y_q10": int(cs[2]) * 1024})
		var n_pl: int = bus.drain_and_play(sim, cam_c, 0.0, null)
		_assert_true(n_pl == 1 and absf(bus.last_pan - float(cs[3])) < 1e-3 and absf(bus.last_volume_db - float(cs[4])) < 0.05, "G22-AUDIO pan/vol mismatch for %s" % cs[0])
	var custom_wav := AudioStreamWAV.new()
	bus.register_stream("ui", custom_wav)
	_assert_true(bus.get_stream("ui") == custom_wav, "G22-AUDIO register_stream() failed")
	_root_node.remove_child(bus); bus.free(); _free_sim(terr)
	print("PASS G22-AUDIO: FOW_Mute>=1 | Pan(-0.5/0/+0.75) & VolDB around (240,-160) | 16b Mono Synth + register_stream=OK")


func _test_g22_path_a_headless() -> void:
	var dirs: Dictionary = _generate_fixtures(true)
	var mech_meta: String = str(dirs["mech_dir"]).path_join("metadata.json")
	var sheet_dir: String = str(dirs["sheet_dir"])

	var st := _SpriteStack2D.new(); st.auto_animate = false
	_root_node.add_child(st)
	_assert_true(st.load_manifest(mech_meta) == OK and st._parts.size() == 3, "G22-PATH-A mech manifest load failed")
	_assert_true(not st._parts[0]["atlas"]["tight_rects"].is_empty(), "G22-PATH-A tight_rects missing")
	_assert_true(not st.is_processing(), "G22-PATH-A _sync_process() failed to sleep when idle")
	st.slice_hit_ripple(Vector2.RIGHT, 4.0, 18.0, 0.32)
	_assert_true(st.is_processing(), "G22-PATH-A _sync_process() failed to wake on ripple")
	st.play_clip("walk", true)
	st._clip_time = 0.0; var r0: Dictionary = st._resolve_part_hierarchy_transforms()
	st._clip_time = 0.25; var r2: Dictionary = st._resolve_part_hierarchy_transforms()
	_assert_true(int(r0["mech-legs"]["frame_idx"]) == 0 and int(r2["mech-legs"]["frame_idx"]) == 2 and int(r2["mech-torso"]["frame_idx"]) == 0, "G22-PATH-A mixed frame_idx failed")
	_assert_true(int(r2["mech-torso"]["eff_z_offset"]) != int(r0["mech-torso"]["eff_z_offset"]) and int(r2["mech-gun-0"]["eff_z_offset"]) != int(r0["mech-gun-0"]["eff_z_offset"]), "G22-PATH-A attach_deltas Z bobbing failed")
	st.set_part_angle_deg("mech-torso", 45.0)
	var ry: Dictionary = st._resolve_part_hierarchy_transforms()
	_assert_true(absf(float(ry["mech-legs"]["world_yaw"])) < 0.01 and absf(rad_to_deg(float(ry["mech-torso"]["world_yaw"])) - 45.0) < 0.1 and absf(float(ry["mech-gun-0"]["world_x"]) - float(r2["mech-gun-0"]["world_x"])) > 0.5, "G22-PATH-A independent torso/gun yaw failed")
	_root_node.remove_child(st); st.free()

	var tres_txt: String = FileAccess.get_file_as_string(sheet_dir.path_join("trooper_frames.tres"))
	_assert_true(tres_txt.find("CanvasTexture") >= 0 and tres_txt.find("AtlasTexture") >= 0 and tres_txt.find("load_steps=") >= 0 and tres_txt.find("&\"walk_d00\"") >= 0, "G22-PATH-A trooper_frames.tres structure invalid")
	var sf: SpriteFrames = _SpriteStack2D.load_spritesheet_as_spriteframes(sheet_dir.path_join("trooper_sheet.json"))
	_assert_true(sf != null and sf.has_animation(&"walk_d00") and sf.get_frame_count(&"walk_d00") == 6, "G22-PATH-A load_spritesheet_as_spriteframes failed")
	var f0_tex: Texture2D = sf.get_frame_texture(&"walk_d00", 0) if sf.has_animation(&"walk_d00") else null
	_assert_true(f0_tex is AtlasTexture and (f0_tex as AtlasTexture).atlas is CanvasTexture, "G22-PATH-A SpriteFrames CanvasTexture missing")

	var batch := _SpriteStackBatch2D.new()
	_root_node.add_child(batch)
	for i in range(100):
		var u := _SpriteStack2D.new()
		u.auto_animate = false; u.use_shared_outline_batch = true
		u.position = Vector2(80.0 + float(i % 10) * 112.0, 60.0 + float(i / 10) * 62.0)
		batch.add_child(u)
		u.load_manifest(mech_meta)
	if not batch.is_inside_tree(): batch._enter_tree()
	var sv_cnt: int = _count_subviewports(batch)
	var b_cnt: int = batch._bound_units.size()
	_assert_true(sv_cnt == 1 and b_cnt == 100 and batch._batch_vp_root != null, "G22-PATH-A SpriteStackBatch2D failed: sv=%d bound=%d" % [sv_cnt, b_cnt])
	if not batch.is_inside_tree(): batch._exit_tree()
	_root_node.remove_child(batch); batch.free()
	print("PASS G22-PATH-A-CPU: Mech(3p,attach_deltas,yaw,sleep/wake) | Sheet(.tres+SpriteFrames) | Batch(100u,1_SubVP)=OK")


func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node; _root_vp = root_node as Viewport
	_vk_phase = 0; _vk_tick = 0
	var dirs: Dictionary = _generate_fixtures(false)
	var mech_meta: String = str(dirs["mech_dir"]).path_join("metadata.json")
	_pa_holder = Control.new(); _pa_holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root_node.add_child(_pa_holder)
	var bg := ColorRect.new(); bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.08, 0.10, 0.14, 1.0); _pa_holder.add_child(bg)
	_pa_batch = _SpriteStackBatch2D.new(); _pa_batch.outline_mode = 1
	_pa_holder.add_child(_pa_batch)
	for i in range(100):
		var u := _SpriteStack2D.new()
		u.auto_animate = (i % 3 == 0); u.use_shared_outline_batch = true; u.pixel_scale = 2.0
		u.yaw_deg = float((i * 23) % 360); u.turret_angle_deg = float(((i * 37) % 120) - 60)
		u.use_team_color = true; u.team_color = Color(0.24, 0.70, 0.98) if (i % 2 == 0) else Color(0.96, 0.34, 0.24)
		u.position = Vector2(96.0 + float(i % 10) * 116.0, 68.0 + float(i / 10) * 62.0)
		_pa_batch.add_child(u)
		u.load_manifest(mech_meta); u.play_clip("walk", true)


func _start_rts_vk() -> void:
	var scene: PackedScene = ResourceLoader.load(RTS_SCENE_PATH) as PackedScene
	_assert_true(scene != null, "G22-RTS-VK failed to load RtsStarterScene.tscn")
	_rts_root = scene.instantiate() as Control
	_root_node.add_child(_rts_root)
	_rts_root.set_autopilot_enabled(true)
	_assert_true(_rts_root.debug_overlay != null and not _rts_root.debug_overlay.visible, "G22-RTS-VK F1-F6 debug overlay must start OFF")
	_assert_true(_rts_root.hud != null and _rts_root.hud._minimap_rect != null and _rts_root.hud._minimap_rect.visible, "G22-RTS-VK minimap must be visible")


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn; _vk_tick += 1
	if _vk_phase == 0:
		if _vk_tick == 4:
			_pa_subvp_cnt = _count_subviewports(_pa_batch)
			_assert_true(_pa_subvp_cnt == 1 and _pa_batch._bound_units.size() == 100, "G22-PATH-A-VK expected 1 SubViewport & 100 bound units (sv=%d bound=%d)" % [_pa_subvp_cnt, _pa_batch._bound_units.size()])
			var img: Image = _root_vp.get_texture().get_image()
			_assert_true(img != null and not img.is_empty(), "G22-PATH-A-VK showcase capture empty")
			if img != null and not img.is_empty(): img.save_png(PATH_A_PNG)
			_pa_holder.queue_free(); _pa_holder = null; _pa_batch = null
			return false
		if _vk_tick == 6:
			_vk_phase = 1; _vk_tick = 0; _start_rts_vk()
		return false
	if _vk_phase == 1:
		if _rts_root == null:
			if _vk_tick >= 18: _cleanup_temp_dir(); return true
			return false
		if _vk_tick <= 6:
			for _s in range(6): _rts_root.sim.step_fixed_tick()
			return false
		if _vk_tick == 7:
			var aud: Dictionary = _rts_root.rig.run_scene_audit(_rts_root._last_entities, _rts_root.lighting)
			_rts_combat_dc = int(aud.get("draw_calls_total", 999))
			_assert_true(bool(aud.get("ok", false)) and _rts_combat_dc <= 18, "G22-RTS-VK Combat audit/DC failed: dc=%d issues=%s" % [_rts_combat_dc, str(aud.get("issues", []))])
			var r_img: Image = _root_vp.get_texture().get_image()
			_assert_true(r_img != null and not r_img.is_empty(), "G22-RTS-VK minimap capture empty")
			if r_img != null and not r_img.is_empty(): r_img.save_png(RTS_PNG)
			_rts_root._cam_zoom = 0.25
			_rts_root.rig.set_camera(_rts_root._cam_center, _rts_root._cam_yaw, 0.25, 42.8)
			return false
		if _vk_tick >= 8 and _vk_tick <= 15:
			var tel9: Dictionary = _rts_root.rig.render_frame(_rts_root._last_entities, _rts_root.lighting, 0.05)
			if _vk_tick == 15:
				_rts_strat_dc = int(tel9.get("draw_calls_total", 999))
				_assert_true(_rts_strat_dc <= 4, "G22-RTS-VK 9/9 Zoom DCs=%d > 4" % _rts_strat_dc)
				print("PASS G22-VK: PathA(100u,SubVP=%d)=v153_path_a_batch_showcase.png | RtsVK(CombatDC=%d<=18, 9/9=%d<=4)=v153_rts_debug_minimap.png" % [_pa_subvp_cnt, _rts_combat_dc, _rts_strat_dc])
				_rts_root.queue_free(); _rts_root = null
			return false
	return false


func get_handover_metrics() -> Dictionary:
	return {"g22_combat_dc": _rts_combat_dc, "g22_strat_dc": _rts_strat_dc, "g22_replay_hash": _replay_hash}


func cleanup() -> void:
	if _pa_holder != null and is_instance_valid(_pa_holder): _pa_holder.queue_free()
	if _rts_root != null and is_instance_valid(_rts_root): _rts_root.queue_free()
	_pa_holder = null; _pa_batch = null; _rts_root = null; _root_node = null; _root_vp = null
	_cleanup_temp_dir(); _assert_fn = Callable()


class _GridMockSim extends RefCounted:
	func is_build_footprint_valid_q10(_cx: int, _cy: int, _half_q10: int) -> bool:
		return true
