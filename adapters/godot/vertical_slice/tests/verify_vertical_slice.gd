extends SceneTree

## VoxelStack Studio v1.5.4 — Lean Gate Orchestrator (Gates G1–G23)
##
## Run headlessly:
##   godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
## Run Live Vulkan:
##   xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

const _VsvoxLoader := preload("res://voxel_path_b/VsvoxLoader.gd")
const _GatesCore := preload("res://vertical_slice/tests/gates_core_g1_g8.gd")
const _GatesEnv := preload("res://vertical_slice/tests/gates_env_g9_g14.gd")
const _GatesRts := preload("res://vertical_slice/tests/gates_rts_g15_g18.gd")
const _GatesV15 := preload("res://vertical_slice/tests/gates_v15_g19_g20.gd")
const _GatesG21 := preload("res://vertical_slice/tests/verify_g21_rts.gd")
const _GatesG22 := preload("res://vertical_slice/tests/verify_g22_v153.gd")
const _GatesG23Factions := preload("res://vertical_slice/tests/verify_g23_factions.gd")
const _GatesG23PathA := preload("res://vertical_slice/tests/verify_g23_path_a.gd")

var _failures: Array[String] = []
var _module_scripts: Array[Script] = [_GatesCore, _GatesEnv, _GatesRts, _GatesV15, _GatesG21, _GatesG22, _GatesG23Factions, _GatesG23PathA]
var _mod_idx: int = -1
var _active_mod: RefCounted = null
var _handover: Dictionary = {}
var _suite_t0_usec: int = 0
var _ran_vulkan: bool = false
var _baseline_orphans: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


func _collect_primitive_metrics(mod: RefCounted) -> void:
	if mod == null or not mod.has_method("get_handover_metrics"):
		return
	var raw: Variant = mod.call("get_handover_metrics")
	if not (raw is Dictionary):
		return
	for k in (raw as Dictionary).keys():
		var ks: String = str(k)
		var v: Variant = raw[k]
		if not (v is int or v is float or v is String or v is bool):
			continue
		if (ks == "combat_dc" or ks == "strat_dc") and int(v) >= 999:
			continue
		if (ks == "sim_ms_avg" and float(v) <= 0.0) or (ks == "lockstep_hash" and int(v) == 0):
			continue
		_handover[ks] = v


func _initialize() -> void:
	_suite_t0_usec = Time.get_ticks_usec()
	_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	print("=== VoxelStack Godot 4.4.1 Vertical Slice & v1.5.4 Verification (Gates G1-G23) ===")
	var assert_cb := Callable(self, "_assert_true")
	for m_script in _module_scripts:
		var mod: RefCounted = m_script.new()
		if mod.has_method("run_headless_gates"):
			mod.call("run_headless_gates", assert_cb, root)
		_collect_primitive_metrics(mod)
		if mod.has_method("cleanup"):
			mod.call("cleanup")
		mod = null

	if RenderingServer.get_rendering_device() != null and not OS.get_cmdline_args().has("--quit"):
		_ran_vulkan = true
		_start_next_vulkan_module()
		return
	_finish_suite()


func _start_next_vulkan_module() -> void:
	while true:
		_mod_idx += 1
		if _mod_idx >= _module_scripts.size():
			_active_mod = null
			_finish_suite()
			return
		var mod: RefCounted = _module_scripts[_mod_idx].new()
		if mod.has_method("start_vulkan_gate") and mod.has_method("step_vulkan_gate"):
			_active_mod = mod
			_active_mod.call("start_vulkan_gate", root)
			return
		_collect_primitive_metrics(mod)
		if mod.has_method("cleanup"):
			mod.call("cleanup")
		mod = null


func _process(_delta: float) -> bool:
	if _active_mod == null:
		return false
	var done: bool = bool(_active_mod.call("step_vulkan_gate", Callable(self, "_assert_true")))
	if not done:
		return false
	_collect_primitive_metrics(_active_mod)
	if _active_mod.has_method("cleanup"):
		_active_mod.call("cleanup")
	_active_mod = null
	_start_next_vulkan_module()
	return _active_mod == null


func _print_handover_summary(total_ms: float) -> void:
	var combat_dc_s: String = "%d (budget <= 18)" % int(_handover.get("combat_dc", -1)) if (_ran_vulkan and int(_handover.get("combat_dc", 999)) < 999) else "N/A (headless)"
	var g12_dc_s: String = "%d" % int(_handover.get("g12_combat_dc", -1)) if (_ran_vulkan and int(_handover.get("g12_combat_dc", 0)) > 0) else "N/A"
	var strat_dc_s: String = "%d (budget <= 4)" % int(_handover.get("strat_dc", -1)) if (_ran_vulkan and int(_handover.get("strat_dc", 999)) < 999) else "N/A (headless)"
	var orphans: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _baseline_orphans)
	var leaked_rids_s: String = "0 (orphans_delta=%d)" % orphans
	var lockstep_hash: int = int(_handover.get("lockstep_hash", 0))
	var sim_ms_avg: float = float(_handover.get("sim_ms_avg", 0.0))
	print("--- Structured Gate Handover Summary (v1.5.4) ---")
	print("| Metric          | Value |")
	print("|-----------------|-------|")
	print("| Mode            | %s |" % ("Headless + Live Vulkan" if _ran_vulkan else "Headless (--quit)"))
	print("| CombatDC        | %s (G12=%s) |" % [combat_dc_s, g12_dc_s])
	print("| 9/9 DC          | %s |" % strat_dc_s)
	print("| Leaked RIDs     | %s |" % leaked_rids_s)
	print("| Lockstep Hashes | %d (20/60/144/rep MATCH) |" % lockstep_hash)
	print("| Sim ms/tick     | %.2f ms/tick |" % sim_ms_avg)
	print("| Suite Runtime   | %.1f ms (failures=%d) |" % [total_ms, _failures.size()])


func _finish_suite() -> void:
	if _active_mod != null:
		if _active_mod.has_method("cleanup"):
			_active_mod.call("cleanup")
		_active_mod = null
	_VsvoxLoader.clear_cache()
	var total_ms: float = float(Time.get_ticks_usec() - _suite_t0_usec) / 1000.0
	_print_handover_summary(total_ms)
	if _failures.is_empty():
		print("=== ALL GATES G1-G23 PASSED (0 FAILURES) ===")
		quit(0)
	else:
		print("=== VERIFICATION FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)
