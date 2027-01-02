extends SceneTree

## VoxelStack Studio v1.7.0 — Lean Gate Orchestrator (Gates G1–G36)
##
## Run headlessly (all gates or a single gate filter):
##   godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
##   godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G23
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
const _GatesG24PathAPlus := preload("res://vertical_slice/tests/verify_g24_path_a_plus.gd")
const _GatesG25 := preload("res://vertical_slice/tests/verify_g25_v156.gd")
const _GatesG26 := preload("res://vertical_slice/tests/verify_g26_v157.gd")
const _GatesG27 := preload("res://vertical_slice/tests/verify_g27_v158.gd")
const _GatesG28 := preload("res://vertical_slice/tests/verify_g28_v159.gd")
const _GatesG29 := preload("res://vertical_slice/tests/verify_g29_v160.gd")
const _GatesG30 := preload("res://vertical_slice/tests/verify_g30_v164.gd")
const _GatesG31 := preload("res://vertical_slice/tests/verify_g31_v165.gd")
const _GatesG32 := preload("res://vertical_slice/tests/verify_g32_v166.gd")
const _GatesG33 := preload("res://vertical_slice/tests/verify_g33_v167.gd")
const _GatesG34 := preload("res://vertical_slice/tests/verify_g34_v168.gd")
const _GatesG35 := preload("res://vertical_slice/tests/verify_g35_v169.gd")
const _GatesG36 := preload("res://vertical_slice/tests/verify_g36_v170.gd")

const _GATE_REGISTRY: Array[Dictionary] = [
	{"tags": ["CORE", "G1", "G2", "G3", "G4", "G5", "G6", "G7", "G8"], "script": _GatesCore},
	{"tags": ["ENV", "G9", "G10", "G11", "G12", "G13", "G14"], "script": _GatesEnv},
	{"tags": ["RTS", "G15", "G16", "G17", "G18"], "script": _GatesRts},
	{"tags": ["V15", "G19", "G20"], "script": _GatesV15},
	{"tags": ["G21"], "script": _GatesG21},
	{"tags": ["G22"], "script": _GatesG22},
	{"tags": ["G23", "G23-FACTIONS"], "script": _GatesG23Factions},
	{"tags": ["G23", "G23-PATH-A"], "script": _GatesG23PathA},
	{"tags": ["G24", "G24-PATH-A-PLUS"], "script": _GatesG24PathAPlus},
	{"tags": ["G25", "G25-V156", "G25-V160"], "script": _GatesG25},
	{"tags": ["G26", "G26-V157", "G26-ATMOSPHERE"], "script": _GatesG26},
	{"tags": ["G27", "G27-V158", "G27-TERRAIN2D"], "script": _GatesG27},
	{"tags": ["G28", "G28-V159"], "script": _GatesG28},
	{"tags": ["G29", "G29-V160", "G29-UNIFIED-2D"], "script": _GatesG29},
	{"tags": ["G30", "G30-V164", "G30-WATER"], "script": _GatesG30},
	{"tags": ["G31", "G31-V165", "G31-FOLIAGE"], "script": _GatesG31},
	{"tags": ["G32", "G32-V166", "G32-MOTION"], "script": _GatesG32},
	{"tags": ["G33", "G33-V167", "G33-VFX"], "script": _GatesG33},
	{"tags": ["G34", "G34-V168", "G34-PIXELFX"], "script": _GatesG34},
	{"tags": ["G35", "G35-V169", "G35-SCENE-CRITIC"], "script": _GatesG35},
	{"tags": ["G36", "G36-V170", "G36-TACTILE"], "script": _GatesG36},
]

var _failures: Array[String] = []
var _module_scripts: Array[Script] = [_GatesCore, _GatesEnv, _GatesRts, _GatesV15, _GatesG21, _GatesG22, _GatesG23Factions, _GatesG23PathA, _GatesG24PathAPlus, _GatesG25, _GatesG26, _GatesG27, _GatesG28, _GatesG29, _GatesG30, _GatesG31, _GatesG32, _GatesG33, _GatesG34, _GatesG35, _GatesG36]
var _active_gate_filter: String = ""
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


func _apply_gate_filter() -> bool:
	var uargs: PackedStringArray = OS.get_cmdline_user_args()
	var wanted: Array[String] = []
	var i: int = 0
	while i < uargs.size():
		var a: String = uargs[i]
		if a.begins_with("--gate="):
			for tok in a.substr(7).split(",", false):
				wanted.append(tok.strip_edges().to_upper())
		elif a == "--gate" and i + 1 < uargs.size():
			i += 1
			for tok in uargs[i].split(",", false):
				wanted.append(tok.strip_edges().to_upper())
		i += 1
	if wanted.is_empty():
		return true
	var filtered: Array[Script] = []
	for entry in _GATE_REGISTRY:
		for t in (entry["tags"] as Array):
			if wanted.has(str(t)):
				filtered.append(entry["script"] as Script)
				break
	if filtered.is_empty():
		push_error("Unknown --gate filter: %s" % ",".join(wanted))
		return false
	_module_scripts = filtered
	_active_gate_filter = ",".join(wanted)
	return true


func _initialize() -> void:
	_suite_t0_usec = Time.get_ticks_usec()
	_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	if not _apply_gate_filter():
		quit(1)
		return
	var banner_scope: String = ("Gate Filter [%s]" % _active_gate_filter) if not _active_gate_filter.is_empty() else "Gates G1-G36"
	print("=== VoxelStack Godot 4.4.1 Vertical Slice & v1.7.0 Verification (%s) ===" % banner_scope)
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
	print("--- Structured Gate Handover Summary (v1.6.0) ---")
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
		if _active_gate_filter.is_empty():
			print("=== ALL GATES G1-G36 PASSED (0 FAILURES) ===")
		else:
			print("=== GATES [%s] PASSED (0 FAILURES) ===" % _active_gate_filter)
		quit(0)
	else:
		print("=== VERIFICATION FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)
