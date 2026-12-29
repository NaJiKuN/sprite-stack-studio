@tool
extends RefCounted

## VoxelStack Studio v1.5.7 — Gate G26-v157 (aliases G26, G26-ATMOSPHERE) Verification
## Headless: G26-CPU-RIGS, G26-CPU-ATMO, G26-CPU-HERO-LIGHTS, G26-CPU-LOCKSTEP-FOW, G26-CPU-PATHA-FX.
## Live Vulkan: G26-VK-ATMO-VFX (desert_canyon combat diorama + showcase capture + 9/9 sleep check).

const _FactionDB := preload("res://rts_template/RtsFactionDB.gd")
const _AtmoDir := preload("res://rts_template/RtsAtmosphereDirector.gd")
const _LightPool := preload("res://rts_template/RtsHeroLightPool.gd")
const _UnitSim := preload("res://rts_template/RtsUnitSim.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _VsvoxLoader := preload("res://voxel_path_b/VsvoxLoader.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")

const RTS_ROOT_SCRIPT_PATH := "res://rts_template/RtsGameRoot.gd"
const MAPS_DIR := "res://rts_template/maps"
const DESERT_MAP_PATH := "res://rts_template/maps/desert_canyon.vsmap.json"
const TEMP_DIR := "user://_test_g26_v157"
const SWARM_MEDIA_OUT := "/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v157_atmosphere_vfx_showcase.png"

const AMPHIBIOUS_IDS: Array[String] = ["hover_skiff", "sy_pulse_skiff", "nm_dune_skiff"]
const GROUND_MECH_IDS: Array[String] = [
	"grizzly", "vg_grizzly", "vg_howitzer", "nm_rocket_buggy",
	"mech_walker", "vg_siege_mech", "sy_aegis_walker",
]
const AIR_IDS: Array[String] = ["gunship", "sy_interceptor", "nm_raider_gunship"]

const MAP_EXPECTATIONS: Dictionary = {
	"desert_canyon.vsmap.json": {"grass": false, "density": 0.0, "occlude": false},
	"arctic_ridge.vsmap.json": {"grass": false, "density": 0.0, "occlude": false},
	"urban_ruins.vsmap.json": {"grass": true, "density": 0.18, "occlude": false},
	"archipelago_straits.vsmap.json": {"grass": true, "density": 0.42, "occlude": true},
	"skirmish_valley.vsmap.json": {"grass": true, "density": 0.65, "occlude": false},
}

const MAX_OPRT8_TILT_DEG := 7.51
const FIXED_DT := 1.0 / 60.0

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _vk_phase: int = 0
var _vk_tick: int = 0
var _vk_baseline_orphans: int = 0
var _rts_root: Control = null
var _vk_kill_uid: int = -1
var _vk_diorama_uids: Dictionary = {}
var _vk_captured: bool = false

var _g26_combat_dc: int = 999
var _g26_strat_dc: int = 999
var _g26_shd_sb: int = 0
var _g26_imp_sb: int = 0
var _g26_lockstep_hash: int = 0
var _g26_hero_shadow: int = 0
var _g26_hero_rebuilds: int = 0
var _g26_wake_pushed: int = 0
var _g26_tread_pushed: int = 0
var _g26_soil_dust: int = 0
var _g26_debris_spawned: int = 0
var _g26_max_tilt_deg: float = 0.0
var _g26_parts_raymarch: int = -1


class _MockEnv extends Node:
	var spawns: Array[Dictionary] = []

	func spawn_particles(spec: Dictionary) -> void:
		spawns.append(spec.duplicate(true))

	func get_wind_vector() -> Vector2:
		return Vector2(0.8, 0.6)


class _MockFow extends RefCounted:
	var edge_x: float = 20.0
	var edge_y: float = 20.0

	func is_visible(wx: float, wy: float) -> bool:
		return absf(wx) <= edge_x and absf(wy) <= edge_y


class _MockFowSim extends RefCounted:
	var blocked_x_threshold: float = 200.0

	func is_world_visible_q10(_team: int, x_q10: int, _y_q10: int) -> bool:
		return (float(x_q10) / 1024.0) < blocked_x_threshold


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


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


static func _cleanup_temp_dir() -> void:
	_rm_dir_recursive(ProjectSettings.globalize_path(TEMP_DIR))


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
	r_node.atmosphere = null
	r_node.light_pool = null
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


func _reveal_all_fow(r_node: Control) -> void:
	if r_node == null or r_node.sim == null or r_node.sim.flow == null:
		return
	var fl = r_node.sim.flow
	fl.vis_mask[0].fill(1)
	fl.explored_mask[0].fill(1)
	if r_node.fow != null:
		r_node.fow.set_vision_masks(fl.explored_mask[0], fl.vis_mask[0])
		r_node.fow.commit_texture(1.0)


func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	_assert_fn = assert_cb
	_root_node = root_node
	_test_g26_cpu_rigs()
	_test_g26_cpu_atmo()
	_test_g26_cpu_hero_lights()
	_test_g26_cpu_lockstep_fow()
	_test_g26_cpu_patha_fx()
	_cleanup_temp_dir()
	_root_node = null
	_assert_fn = Callable()


# ---------------------------------------------------------------------------
# Headless Gate 1: G26-CPU-RIGS
# ---------------------------------------------------------------------------

func _test_g26_cpu_rigs() -> void:
	var db := _FactionDB.new()
	_assert_true(db.load_default(), "G26-CPU-RIGS failed to load default factions_v1.json")

	var db_leg := _FactionDB.new()
	db_leg._register_legacy_profile()

	var amph_ok: int = 0
	for aid in AMPHIBIOUS_IDS:
		var rd: Dictionary = db.get_part_rig(aid)
		var ok: bool = int(rd.get("env_emitter_type", -1)) == 1
		_assert_true(ok, "G26-CPU-RIGS amphibious '%s' expected env_emitter_type=1, got %s" % [aid, str(rd.get("env_emitter_type", -1))])
		if ok:
			amph_ok += 1

	var ground_ok: int = 0
	for aid in GROUND_MECH_IDS:
		var rd: Dictionary = db.get_part_rig(aid)
		var etype: int = int(rd.get("env_emitter_type", -1))
		var htw: float = float(rd.get("half_track_w", -1.0))
		var erad: float = float(rd.get("env_emitter_radius_vox", float(int(rd.get("env_emitter_radius_q10", 0))) / 1024.0))
		var ok: bool = (etype == 0) and (htw > 0.0) and (erad >= htw + 3.0)
		_assert_true(ok, "G26-CPU-RIGS ground/mech '%s' mismatch (type=%d, rad_vox=%.2f, half_track_w=%.2f)" % [aid, etype, erad, htw])
		if ok:
			ground_ok += 1

	var air_ok: int = 0
	for aid in AIR_IDS:
		var rd: Dictionary = db.get_part_rig(aid)
		var ok: bool = int(rd.get("env_emitter_type", -1)) == 2
		_assert_true(ok, "G26-CPU-RIGS air '%s' expected env_emitter_type=2, got %s" % [aid, str(rd.get("env_emitter_type", -1))])
		if ok:
			air_ok += 1

	# Verify legacy fallback dictionary matches the same emitter contract
	var leg_amph: Dictionary = db_leg.get_part_rig("hover_skiff")
	var leg_gnd: Dictionary = db_leg.get_part_rig("grizzly")
	var leg_mech: Dictionary = db_leg.get_part_rig("mech_walker")
	var leg_air: Dictionary = db_leg.get_part_rig("gunship")
	var leg_gnd_r: float = float(int(leg_gnd.get("env_emitter_radius_q10", 0))) / 1024.0
	var leg_mech_r: float = float(int(leg_mech.get("env_emitter_radius_q10", 0))) / 1024.0
	_assert_true(int(leg_amph.get("env_emitter_type", -1)) == 1, "G26-CPU-RIGS legacy hover_skiff env_emitter_type != 1")
	_assert_true(int(leg_gnd.get("env_emitter_type", -1)) == 0 and leg_gnd_r >= float(leg_gnd.get("half_track_w", 99.0)) + 3.0, "G26-CPU-RIGS legacy grizzly emitter mismatch")
	_assert_true(int(leg_mech.get("env_emitter_type", -1)) == 0 and leg_mech_r >= float(leg_mech.get("half_track_w", 99.0)) + 3.0, "G26-CPU-RIGS legacy mech_walker emitter mismatch")
	_assert_true(int(leg_air.get("env_emitter_type", -1)) == 2, "G26-CPU-RIGS legacy gunship env_emitter_type != 2")

	print("PASS G26-CPU-RIGS: amph=%d/3 (type=1) | ground/mech=%d/7 (type=0, rad>=htw+3) | air=%d/3 (type=2) | legacy fallback OK" % [amph_ok, ground_ok, air_ok])


# ---------------------------------------------------------------------------
# Headless Gate 2: G26-CPU-ATMO
# ---------------------------------------------------------------------------

func _test_g26_cpu_atmo() -> void:
	var atmo := _AtmoDir.new()
	var desert_terrain: Node = null
	var map_names: Array = MAP_EXPECTATIONS.keys()
	map_names.sort()

	for mfile in map_names:
		var mp: String = MAPS_DIR.path_join(str(mfile))
		var terr := _HeightMapTerrain.new()
		var res: Dictionary = terr.load_map(mp)
		_assert_true(bool(res.get("ok", false)), "G26-CPU-ATMO failed to load map %s" % mp)
		var meta: Dictionary = res.get("map", {})
		var exp_d: Dictionary = MAP_EXPECTATIONS[mfile]

		# Non-legacy config
		var cfg: Dictionary = atmo.configure_from_map(meta, false)
		_assert_true(bool(cfg.get("grass", false)) == bool(exp_d["grass"]), "G26-CPU-ATMO '%s' grass enabled mismatch (got %s)" % [mfile, str(cfg.get("grass"))])
		_assert_true(is_equal_approx(float(cfg.get("grass_density", -1.0)), float(exp_d["density"])), "G26-CPU-ATMO '%s' grass_density mismatch (got %.3f, exp %.3f)" % [mfile, float(cfg.get("grass_density", -1.0)), float(exp_d["density"])])
		_assert_true(bool(cfg.get("grass_occludes_outline", false)) == bool(exp_d["occlude"]), "G26-CPU-ATMO '%s' grass_occludes_outline mismatch" % mfile)
		_assert_true(cfg.get("mist_color", null) is Color, "G26-CPU-ATMO '%s' mist_color must be Color" % mfile)
		_assert_true(float(cfg.get("mist_density", 0.0)) > 0.0, "G26-CPU-ATMO '%s' non-legacy mist_density must be > 0.0" % mfile)

		# Verify frame_lighting contract
		var fl_nl: Dictionary = {}
		atmo.step_weather_and_mist(0.016, Vector3.ZERO, terr, null, null, 0.0, fl_nl)
		_assert_true(fl_nl.get("mist_color", null) is Color, "G26-CPU-ATMO '%s' frame_lighting.mist_color must be Color" % mfile)
		_assert_true(float(fl_nl.get("mist_density", 0.0)) > 0.0, "G26-CPU-ATMO '%s' frame_lighting.mist_density must be > 0.0" % mfile)

		# Legacy config (G16 golden protection)
		var cfg_leg: Dictionary = atmo.configure_from_map(meta, true)
		_assert_true(float(cfg_leg.get("mist_density", 1.0)) == 0.0, "G26-CPU-ATMO '%s' legacy mist_density must be 0.0 (got %.3f)" % [mfile, float(cfg_leg.get("mist_density", 1.0))])
		var fl_leg: Dictionary = {}
		atmo.step_weather_and_mist(0.016, Vector3.ZERO, terr, null, null, 0.0, fl_leg)
		_assert_true(float(fl_leg.get("mist_density", 1.0)) == 0.0, "G26-CPU-ATMO '%s' legacy frame_lighting.mist_density must be 0.0" % mfile)

		if str(mfile) == "desert_canyon.vsmap.json":
			desert_terrain = terr
		else:
			terr.free()

	# Soil dust sampling on zero-centered desert_canyon coords
	_assert_true(desert_terrain != null, "G26-CPU-ATMO desert_terrain missing")
	if desert_terrain != null:
		var res_d: Dictionary = desert_terrain.load_map(DESERT_MAP_PATH)
		atmo.configure_from_map(res_d.get("map", {}), false)
		var road_p: Dictionary = atmo.sample_soil_dust_profile(desert_terrain, null, -128.0, -192.0)
		var water_p: Dictionary = atmo.sample_soil_dust_profile(desert_terrain, null, 0.0, -64.0)
		var dry_p: Dictionary = atmo.sample_soil_dust_profile(desert_terrain, null, -192.0, -192.0)
		_assert_true(int(road_p.get("splat_b_u8", 0)) > 90 and bool(road_p.get("suppressed", false)), "G26-CPU-ATMO road splat B>90 must suppress dust: %s" % str(road_p))
		_assert_true(bool(water_p.get("is_water", false)) and not bool(water_p.get("suppressed", true)), "G26-CPU-ATMO water cell must emit wet spray: %s" % str(water_p))
		_assert_true(not bool(dry_p.get("is_water", true)) and not bool(dry_p.get("suppressed", true)), "G26-CPU-ATMO dry sand cell must emit dust: %s" % str(dry_p))

		# Buoyancy lifetime cap on snowfall & ash_rain via mock env capture
		var mock_env := _MockEnv.new()
		for w_mode in ["snowfall", "ash_rain"]:
			mock_env.spawns.clear()
			atmo.reset()
			atmo.set_weather(w_mode)
			var fl_w: Dictionary = {}
			for _f in range(3):
				atmo.step_weather_and_mist(0.016, Vector3.ZERO, desert_terrain, null, mock_env, 0.0, fl_w)
			_assert_true(not mock_env.spawns.is_empty(), "G26-CPU-ATMO '%s' produced 0 spawns over 3 frames" % w_mode)
			var checked_buoy: int = 0
			for sp in mock_env.spawns:
				if bool(sp.get("buoyant_smoke", false)) and not bool(sp.get("emissive_spark", false)):
					var vel: Vector3 = sp.get("vel_vs", Vector3.ZERO)
					_assert_true(float(sp.get("life", 99.0)) <= 0.68, "G26-CPU-ATMO '%s' life=%.3f > 0.68" % [w_mode, float(sp.get("life", 99.0))])
					_assert_true(vel.z <= -36.0, "G26-CPU-ATMO '%s' vel_vs.z=%.2f > -36.0" % [w_mode, vel.z])
					_assert_true(is_equal_approx(float(sp.get("spread_z", 99.0)), 0.0), "G26-CPU-ATMO '%s' spread_z=%.2f != 0.0" % [w_mode, float(sp.get("spread_z", 99.0))])
					checked_buoy += 1
			_assert_true(checked_buoy >= 1, "G26-CPU-ATMO '%s' expected >=1 buoyant non-spark particle" % w_mode)

		# icon_melt_u >= 0.5 auto-sleep check
		mock_env.spawns.clear()
		atmo.reset()
		atmo.set_weather("sandstorm")
		var fl_sleep: Dictionary = {}
		for _s in range(6):
			atmo.step_weather_and_mist(0.016, Vector3.ZERO, desert_terrain, null, mock_env, 0.55, fl_sleep)
		_assert_true(atmo.is_sleeping(), "G26-CPU-ATMO icon_melt_u=0.55 must set sleeping=true")
		_assert_true(float(fl_sleep.get("mist_density", 1.0)) == 0.0, "G26-CPU-ATMO sleeping must zero mist_density")
		_assert_true(mock_env.spawns.is_empty(), "G26-CPU-ATMO sleeping must emit 0 weather particles")

		mock_env.free()
		desert_terrain.free()

	print("PASS G26-CPU-ATMO: 5/5 maps grass/mist OK | legacy mist=0.0 | road/wet/dry soil OK | snowfall/ash_rain cap<=0.68 vz<=-36 | sleep OK")


# ---------------------------------------------------------------------------
# Headless Gate 3: G26-CPU-HERO-LIGHTS
# ---------------------------------------------------------------------------

func _test_g26_cpu_hero_lights() -> void:
	var pool := _LightPool.new()
	var mock_sim := _MockFowSim.new()
	var mock_fow := _MockFow.new()

	# Push 40 lights: 12 hero (in FOW) + 24 plain (in FOW) + 4 plain (out of FOW)
	# -> 36 visible candidates -> active_total=32, active_hero_shadow=8, demoted=4, fow_culled=4, evicted=4.
	for i in range(12):
		pool.push_light({
			"preset": "artillery_blast" if i < 6 else "emp_pulse",
			"pos_vs": Vector3(float(i * 4), 0.0, 8.0),
			"wants_hero_shadow": true,
			"priority_tier": 4 if i < 6 else 3,
			"radius": 45.0,
			"intensity": 2.0,
			"attack": 0.05,
			"decay": 0.1,
			"sustain_lvl": 0.5,
			"sustain_dur": 0.5,
			"release": 0.2,
		})
	for i in range(24):
		pool.push_light({
			"preset": "damage_fire",
			"pos_vs": Vector3(float(i * 3) - 40.0, 8.0, 4.0),
			"wants_hero_shadow": false,
			"priority_tier": 1 if i < 16 else 0,
			"radius": 30.0,
			"intensity": 1.2 if i < 16 else 0.5,
			"attack": 0.02,
			"decay": 0.05,
			"sustain_lvl": 0.6,
			"sustain_dur": 0.5,
			"release": 0.2,
		})
	for i in range(4):
		pool.push_light({
			"preset": "muzzle_flash",
			"pos_vs": Vector3(320.0 + float(i * 10), 0.0, 4.0),
			"wants_hero_shadow": false,
			"priority_tier": 0,
			"radius": 28.0,
			"intensity": 1.0,
			"attack": 0.01,
			"decay": 0.05,
			"sustain_lvl": 0.5,
			"sustain_dur": 0.5,
			"release": 0.2,
		})

	var built: Array[Dictionary] = pool.step_and_build(0.05, Vector3.ZERO, mock_sim, mock_fow, 0.0)
	var tel: Dictionary = pool.get_telemetry()
	_assert_true(built.size() == 32 and int(tel["active_total"]) == 32, "G26-CPU-HERO-LIGHTS expected active_total=32, got %d (built=%d)" % [int(tel["active_total"]), built.size()])
	_assert_true(int(tel["active_hero_shadow"]) == 8, "G26-CPU-HERO-LIGHTS expected active_hero_shadow=8, got %d" % int(tel["active_hero_shadow"]))
	_assert_true(int(tel["demoted_hero_count"]) >= 1, "G26-CPU-HERO-LIGHTS expected demoted_hero_count>=1, got %d" % int(tel["demoted_hero_count"]))
	_assert_true(int(tel["fow_culled_count"]) > 0, "G26-CPU-HERO-LIGHTS expected fow_culled_count>0, got %d" % int(tel["fow_culled_count"]))

	# Priority eviction: verify high-tier close light kept & low-tier far light dropped
	var pool_ev := _LightPool.new()
	var high_pos := Vector3(5.0, 0.0, 6.0)
	var low_far_pos := Vector3(150.0, 0.0, 6.0)
	pool_ev.push_light({"pos_vs": low_far_pos, "priority_tier": 0, "intensity": 0.25, "radius": 24.0, "attack": 0.0, "decay": 0.01, "sustain_lvl": 0.8, "sustain_dur": 1.0, "release": 0.2})
	for i in range(32):
		pool_ev.push_light({"pos_vs": high_pos + Vector3(float(i) * 0.25, 0.0, 0.0), "priority_tier": 3 if i == 0 else 2, "intensity": 2.0, "radius": 32.0, "attack": 0.0, "decay": 0.01, "sustain_lvl": 0.8, "sustain_dur": 1.0, "release": 0.2})
	var ev_out: Array[Dictionary] = pool_ev.step_and_build(0.02, Vector3.ZERO, null, null, 0.0)
	var saw_high: bool = false
	var saw_low_far: bool = false
	for l in ev_out:
		var lp: Vector3 = l["pos_vs"]
		if lp.distance_to(high_pos) < 0.01:
			saw_high = true
		if lp.distance_to(low_far_pos) < 0.01:
			saw_low_far = true
	_assert_true(ev_out.size() == 32 and saw_high and not saw_low_far, "G26-CPU-HERO-LIGHTS priority eviction failed (high=%s, low_far=%s)" % [str(saw_high), str(saw_low_far)])

	# Non-linear ADSR phases (Attack, Decay, Sustain flicker, Release -> 0)
	var a_mid: float = _LightPool.evaluate_adsr(0.05, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	var a_peak: float = _LightPool.evaluate_adsr(0.10, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	var d_mid: float = _LightPool.evaluate_adsr(0.20, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	var s_1: float = _LightPool.evaluate_adsr(0.40, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	var s_2: float = _LightPool.evaluate_adsr(0.55, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	var r_mid: float = _LightPool.evaluate_adsr(1.20, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	var r_end: float = _LightPool.evaluate_adsr(1.35, 0.10, 0.20, 0.50, 0.80, 0.20, 19.0, 0.0)
	# Quadratic ease-out attack gives 0.75 at halfway (non-linear vs 0.50 linear!)
	_assert_true(absf(a_mid - 0.75) < 0.01 and absf(a_peak - 1.0) < 0.01, "G26-CPU-HERO-LIGHTS ADSR attack not quadratic (mid=%.3f, peak=%.3f)" % [a_mid, a_peak])
	_assert_true(absf(d_mid - 0.625) < 0.01, "G26-CPU-HERO-LIGHTS ADSR decay not quadratic (mid=%.3f)" % d_mid)
	_assert_true(absf(s_1 - s_2) > 0.01, "G26-CPU-HERO-LIGHTS ADSR sustain flicker inactive (%.3f vs %.3f)" % [s_1, s_2])
	_assert_true(r_mid > 0.0 and r_mid < 0.25 and is_equal_approx(r_end, 0.0), "G26-CPU-HERO-LIGHTS ADSR release invalid (mid=%.3f, end=%.3f)" % [r_mid, r_end])

	# 8-ray FOW radius clamp
	var clamped_r: float = _LightPool.clamp_radius_to_fow(Vector3(10.0, 0.0, 4.0), 40.0, mock_fow)
	_assert_true(clamped_r < 20.0 and clamped_r >= 6.0, "G26-CPU-HERO-LIGHTS FOW radius clamp failed (got %.2f)" % clamped_r)

	# icon_melt_u >= 0.5 sleep
	var sleep_out: Array[Dictionary] = pool.step_and_build(0.016, Vector3.ZERO, mock_sim, mock_fow, 0.55)
	var sleep_tel: Dictionary = pool.get_telemetry()
	_assert_true(sleep_out.is_empty() and bool(sleep_tel["sleeping"]), "G26-CPU-HERO-LIGHTS icon_melt_u=0.55 must sleep")

	print("PASS G26-CPU-HERO-LIGHTS: 40->32/8 (demoted=%d, fow_culled=%d) | eviction OK | ADSR quadratic+flicker OK | FOW clamp=%.1f | sleep OK" % [int(tel["demoted_hero_count"]), int(tel["fow_culled_count"]), clamped_r])


# ---------------------------------------------------------------------------
# Headless Gate 4: G26-CPU-LOCKSTEP-FOW
# ---------------------------------------------------------------------------

func _run_sim_at_hz(hz: float, map_meta: Dictionary, terr: Node) -> int:
	var sim := _UnitSim.new()
	sim.init_sim("res://vertical_slice/assets", terr, map_meta, {"factions": ["vanguard", "synapse", "nomad"]})
	sim.autopilot_enabled = true
	var dt: float = 1.0 / hz
	var acc: float = 0.0
	var safety: int = 0
	while int(sim.sim_tick) < 120 and safety < 2000:
		safety += 1
		acc += dt
		while acc >= FIXED_DT - 1e-9 and int(sim.sim_tick) < 120:
			sim.step_fixed_tick()
			acc -= FIXED_DT
	return int(sim.compute_sim_lockstep_hash())


func _test_g26_cpu_lockstep_fow() -> void:
	var orphans_base: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	# 1. 20 / 60 / 144 Hz Lockstep Hash invariance over 120 ticks on desert_canyon
	var terr_ls := _HeightMapTerrain.new()
	var res_ls: Dictionary = terr_ls.load_map(DESERT_MAP_PATH)
	var meta_ls: Dictionary = res_ls.get("map", {})
	var h20: int = _run_sim_at_hz(20.0, meta_ls, terr_ls)
	var h60: int = _run_sim_at_hz(60.0, meta_ls, terr_ls)
	var h144: int = _run_sim_at_hz(144.0, meta_ls, terr_ls)
	terr_ls.free()
	_g26_lockstep_hash = h60
	_assert_true(h20 == h60 and h60 == h144 and h60 != 0, "G26-CPU-LOCKSTEP-FOW lockstep hash mismatch (H20=%d, H60=%d, H144=%d)" % [h20, h60, h144])

	if _root_node == null:
		_assert_true(false, "G26-CPU-LOCKSTEP-FOW requires root_node")
		return

	# 2. RtsGameRoot end-to-end: emitters, FOW gating, visible death debris, no double-trigger, diagonal tilt OPRT-8
	var RootCls: GDScript = load(RTS_ROOT_SCRIPT_PATH) as GDScript
	var rc: Control = RootCls.new() as Control
	rc.match_factions = PackedStringArray(["vanguard", "synapse", "nomad"])
	rc.show_lobby_on_start = false
	_root_node.add_child(rc)
	if rc.sim == null:
		rc._ready()
	rc.set_autopilot_enabled(false)
	rc.set_physics_process(false)
	rc.set_process(false)
	rc.lobby.configure_and_launch(["vanguard", "synapse", "nomad"], DESERT_MAP_PATH, false)
	rc.set_physics_process(false)
	rc.set_process(false)
	rc._reset_v157_fx_state()

	var db = rc.sim.faction_db
	# Clear unit list and spawn controlled probes on desert_canyon
	rc.sim.units.clear()
	rc._prev_unit_vis_state.clear()
	rc._prev_fx_sim_tick = int(rc.sim.sim_tick)

	# Friendly amphibious skiff moving across central canal (visible)
	var skiff_uid: int = rc.sim.spawn_from_spec_q10(db.get_spec_by_id("synapse", "pulse_skiff"), 0, -40 * 1024, 0, {"yaw_bam": 0})
	# Friendly tank moving on NW plateau (visible) + tilted diagonally
	var tank_uid: int = rc.sim.spawn_from_spec_q10(db.get_spec_by_id("vanguard", "grizzly_tank"), 0, -140 * 1024, -120 * 1024, {"yaw_bam": 0})
	# Friendly gunship banking overhead
	var air_uid: int = rc.sim.spawn_from_spec_q10(db.get_spec_by_id("synapse", "interceptor_gunship"), 0, -100 * 1024, -100 * 1024, {"yaw_bam": 0})
	# Visible enemy tank to be killed later
	var vis_enemy_uid: int = rc.sim.spawn_from_spec_q10(db.get_spec_by_id("nomad", "rocket_buggy"), 2, -100 * 1024, -120 * 1024, {"yaw_bam": 2048})
	# Hidden enemy tank far away in FOW (SE corner)
	var hid_enemy_uid: int = rc.sim.spawn_from_spec_q10(db.get_spec_by_id("synapse", "aegis_walker"), 1, 360 * 1024, 360 * 1024, {"yaw_bam": 2048})

	var skiff: Dictionary = rc.sim._find_unit_by_uid(skiff_uid)
	var tank: Dictionary = rc.sim._find_unit_by_uid(tank_uid)
	var gunship: Dictionary = rc.sim._find_unit_by_uid(air_uid)
	var vis_enemy: Dictionary = rc.sim._find_unit_by_uid(vis_enemy_uid)
	var hid_enemy: Dictionary = rc.sim._find_unit_by_uid(hid_enemy_uid)

	skiff["vx_q10"] = 900; skiff["vy_q10"] = 0; skiff["layer_id"] = 0
	tank["vx_q10"] = 850; tank["vy_q10"] = 0; tank["layer_id"] = 0
	# Exact diagonal slope stress: 80 * 360 / 4096 = 7.03125 deg on BOTH pitch & roll (radial = 9.94 deg -> clamped to 7.50 deg)
	tank["tilt_pitch_bam"] = 80; tank["tilt_roll_bam"] = 80
	gunship["vx_q10"] = 1200; gunship["vy_q10"] = 400; gunship["z_q10"] = 42 * 1024; gunship["yaw_bam"] = 256
	hid_enemy["vx_q10"] = 800; hid_enemy["vy_q10"] = 0; hid_enemy["layer_id"] = 0

	# Ensure FOW vision is strictly around faction 0 (NOT revealing SE corner at 360,360!)
	rc.sim.flow.vis_mask[0].fill(0)
	rc.sim.flow.explored_mask[0].fill(0)
	# Reveal a box covering [-200..0, -200..60]
	for cy in range(38, 74):
		for cx in range(38, 66):
			var idx_v: int = cy * int(rc.sim.flow.cw) + cx
			rc.sim.flow.vis_mask[0][idx_v] = 1
			rc.sim.flow.explored_mask[0][idx_v] = 1
	if rc.fow != null:
		rc.fow.set_vision_masks(rc.sim.flow.explored_mask[0], rc.sim.flow.vis_mask[0])
		rc.fow.commit_texture(1.0)

	# Run 8 warmup frames with sharp accel + gunship yaw banking so impostor_lru finishes baking
	for _wf in range(8):
		if _wf == 2:
			tank["vx_q10"] = 1800; tank["vy_q10"] = 1200
			gunship["yaw_bam"] = 512; gunship["vx_q10"] = 1600; gunship["vy_q10"] = -800
		rc._process(0.016)

	var tel_pre_kill: Dictionary = rc.get_v157_fx_telemetry()
	var debris_before_kill: int = int(tel_pre_kill.get("asset_debris_spawned", 0))
	_assert_true(int(tel_pre_kill.get("wake_emitters_pushed", 0)) > 0, "G26-CPU-LOCKSTEP-FOW moving skiff must push wake emitters")
	_assert_true(int(tel_pre_kill.get("tread_emitters_pushed", 0)) > 0, "G26-CPU-LOCKSTEP-FOW moving tank must push tread emitters")
	var htw_map: Dictionary = tel_pre_kill.get("last_half_track_w_by_asset", {})
	_assert_true(htw_map.has("vg_grizzly") and float(htw_map["vg_grizzly"]) > 0.0, "G26-CPU-LOCKSTEP-FOW missing half_track_w for vg_grizzly: %s" % str(htw_map))
	_assert_true(int(tel_pre_kill.get("fow_blocked_fx", 0)) > 0, "G26-CPU-LOCKSTEP-FOW hidden enemy must increment fow_blocked_fx")
	_assert_true(debris_before_kill == 0, "G26-CPU-LOCKSTEP-FOW hiding/moving in FOW triggered false death debris (%d)" % debris_before_kill)

	# Kill hidden enemy in FOW + advance sim_tick -> MUST produce 0 debris leak & increment fow_blocked_fx
	hid_enemy["hp_q10"] = 0
	hid_enemy["alive"] = false
	var fow_pre_hid_kill: int = int(rc.get_v157_fx_telemetry().get("fow_blocked_fx", 0))
	rc.sim.step_fixed_tick()
	rc._process(0.016)
	var tel_hid_kill: Dictionary = rc.get_v157_fx_telemetry()
	_assert_true(int(tel_hid_kill.get("asset_debris_spawned", 0)) == 0, "G26-CPU-LOCKSTEP-FOW FOW-hidden enemy kill leaked debris")
	_assert_true(int(tel_hid_kill.get("fow_blocked_fx", 0)) > fow_pre_hid_kill, "G26-CPU-LOCKSTEP-FOW FOW-hidden enemy kill did not increment fow_blocked_fx")

	# Re-verify zero false deaths when an alive unit stays out of FOW while visible enemy dies
	vis_enemy["hp_q10"] = 0
	vis_enemy["alive"] = false
	rc.sim.step_fixed_tick()
	rc._process(0.016)
	var tel_vis_kill: Dictionary = rc.get_v157_fx_telemetry()
	var debris_after_kill: int = int(tel_vis_kill.get("asset_debris_spawned", 0))
	_assert_true(debris_after_kill == 1, "G26-CPU-LOCKSTEP-FOW visible unit kill expected asset_debris_spawned==1, got %d" % debris_after_kill)

	# Step again without new deaths -> NO double-trigger!
	rc.sim.step_fixed_tick()
	rc._process(0.016)
	var tel_no_dup: Dictionary = rc.get_v157_fx_telemetry()
	_assert_true(int(tel_no_dup.get("asset_debris_spawned", 0)) == debris_after_kill, "G26-CPU-LOCKSTEP-FOW visible unit death double-triggered (%d -> %d)" % [debris_after_kill, int(tel_no_dup.get("asset_debris_spawned", 0))])

	# Check diagonal tilt clamp + OPRT-8 impostor eligibility (parts_raymarch == 0 when RD live)
	var max_tilt: float = float(tel_no_dup.get("max_visual_tilt_deg", 99.0))
	var btel: Dictionary = rc.rig.batch.last_telemetry if (rc.rig != null and rc.rig.batch != null) else {}
	var rm_cnt: int = int(btel.get("parts_raymarch", -1))
	var rd_live: bool = rc.rig != null and rc.rig.batch != null and rc.rig.batch.rd_baker != null and bool(rc.rig.batch.rd_baker.is_rd_available())
	var enter_tilt_deg: float = rad_to_deg(float(rc.rig.batch.handback.enter_tilt_rad)) if (rc.rig != null and rc.rig.batch != null and rc.rig.batch.handback != null) else 8.0
	_assert_true(max_tilt > 7.0 and max_tilt <= MAX_OPRT8_TILT_DEG, "G26-CPU-LOCKSTEP-FOW max_visual_tilt_deg=%.3f not in (7.0, %.2f]" % [max_tilt, MAX_OPRT8_TILT_DEG])
	_assert_true(max_tilt <= enter_tilt_deg, "G26-CPU-LOCKSTEP-FOW max_visual_tilt_deg=%.3f > enter_tilt_deg=%.2f" % [max_tilt, enter_tilt_deg])
	if rd_live:
		_assert_true(rm_cnt == 0, "G26-CPU-LOCKSTEP-FOW parts_raymarch=%d != 0 under OPRT-8 tilt" % rm_cnt)

	# Dispose cleanly + assert orphans_delta == 0
	_dispose_rts_root_node(rc)
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - orphans_base)
	_assert_true(orphans_d == 0, "G26-CPU-LOCKSTEP-FOW orphan leak: delta=%d" % orphans_d)
	print("PASS G26-CPU-LOCKSTEP-FOW: H20==H60==H144==%d | wake=%d tread=%d | fow_blocked=%d | debris=%d (no dup) | tilt=%.2f<=7.51 RM=%d | orphans=%d" % [
		h60, int(tel_no_dup.get("wake_emitters_pushed", 0)), int(tel_no_dup.get("tread_emitters_pushed", 0)),
		int(tel_no_dup.get("fow_blocked_fx", 0)), debris_after_kill, max_tilt, rm_cnt, orphans_d,
	])


# ---------------------------------------------------------------------------
# Headless Gate 5: G26-CPU-PATHA-FX
# ---------------------------------------------------------------------------

func _test_g26_cpu_patha_fx() -> void:
	_cleanup_temp_dir()
	var tmp_abs: String = ProjectSettings.globalize_path(TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(tmp_abs)
	var cli_py: String = ProjectSettings.globalize_path("res://").path_join("../../cli.py").simplify_path()
	var out_dir: String = tmp_abs.path_join("grizzly_pa_g26")
	var vsvox_p: String = ProjectSettings.globalize_path("res://vertical_slice/assets/grizzly_v2.vsvox")
	var out_log: Array = []
	var rc_cli: int = OS.execute("python3", [cli_py, "export-path-a", vsvox_p, "--out", out_dir], out_log, true)
	var meta_p: String = out_dir.path_join("metadata.json")
	_assert_true(rc_cli == 0 and FileAccess.file_exists(meta_p), "G26-CPU-PATHA-FX cli export-path-a failed (rc=%d)" % rc_cli)
	if rc_cli != 0 or not FileAccess.file_exists(meta_p):
		return

	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var batch := _SpriteStackBatch2D.new()
	_root_node.add_child(batch)
	var u := _SpriteStack2D.new()
	u.auto_animate = false
	u.use_shared_outline_batch = true
	u.enable_dust_fx = true
	batch.add_child(u)
	if not batch.is_inside_tree():
		batch._enter_tree()
	var err: Error = u.load_manifest(meta_p)
	_assert_true(err == OK and not u._parts.is_empty(), "G26-CPU-PATHA-FX load_manifest failed (err=%d)" % err)
	u._render_stack()

	# 1. trigger_fire() + emit_dust_puff() spawn isolated FX specks on _fx_rid
	var fired: Array[Dictionary] = u.trigger_fire()
	_assert_true(fired.size() >= 1, "G26-CPU-PATHA-FX trigger_fire() returned 0 muzzles")
	var dust_n: int = u.emit_dust_puff(Vector2.ZERO, Color(0.76, 0.67, 0.52, 0.85), 4, 22.0, 0.30)
	_assert_true(dust_n == 4 and u.get_active_fx_count() >= 5, "G26-CPU-PATHA-FX expected >=5 active FX specks, got %d" % u.get_active_fx_count())
	if u.is_inside_tree():
		_assert_true(u._fx_rid.is_valid(), "G26-CPU-PATHA-FX _fx_rid must be valid when inside tree")
		_assert_true(u._fx_rid != u._external_outline_parent_rid, "G26-CPU-PATHA-FX _fx_rid must NOT be _external_outline_parent_rid")
	var src_code: String = (u.get_script() as GDScript).source_code
	_assert_true(src_code.contains("RenderingServer.canvas_item_set_parent(_fx_rid, get_canvas_item())"), "G26-CPU-PATHA-FX _fx_rid must be parented directly to get_canvas_item()")
	_assert_true(batch._batch_vp_root != null and u._external_outline_parent_rid == batch._batch_vp_root.get_canvas_item(), "G26-CPU-PATHA-FX SpriteStack2D was not wired to _BatchOutlineViewport")
	_assert_true(u.is_processing(), "G26-CPU-PATHA-FX active FX must wake _process()")

	# 2. Decay FX specks to 0 -> auto-sleep
	for _s in range(12):
		u._process(0.05)
	_assert_true(u.get_active_fx_count() == 0, "G26-CPU-PATHA-FX FX specks did not expire to 0 (left=%d)" % u.get_active_fx_count())
	_assert_true(not u.is_processing(), "G26-CPU-PATHA-FX node did not auto-sleep after FX expired")

	# 3. apply_velocity_tilt(): zero accel emits 0 dust, hard accel emits 4 with cooldown
	u.apply_velocity_tilt(Vector2(120.0, 0.0), Vector2.ZERO)
	_assert_true(u.get_active_fx_count() == 0, "G26-CPU-PATHA-FX zero-accel velocity tilt emitted dust")
	u.apply_velocity_tilt(Vector2(120.0, 0.0), Vector2(360.0, 0.0))
	_assert_true(u.get_active_fx_count() == 4, "G26-CPU-PATHA-FX hard-accel velocity tilt expected 4 dust specks, got %d" % u.get_active_fx_count())
	u.apply_velocity_tilt(Vector2(120.0, 0.0), Vector2(360.0, 0.0))
	_assert_true(u.get_active_fx_count() == 4, "G26-CPU-PATHA-FX dust cooldown failed (count=%d)" % u.get_active_fx_count())

	# Clean free + verify orphans_delta == 0
	_root_node.remove_child(batch)
	batch.free()
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_assert_true(orphans_d == 0, "G26-CPU-PATHA-FX orphan leak: delta=%d" % orphans_d)
	print("PASS G26-CPU-PATHA-FX: fire+dust=%d | _fx_rid valid & isolated | auto-sleep OK | hard/zero-accel tilt OK | orphans=%d" % [1 + dust_n, orphans_d])


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G26-VK-ATMO-VFX + 1280x720 Showcase Capture
# ---------------------------------------------------------------------------

func _spawn_g26_vk_diorama(r_node: Control) -> void:
	var sim = r_node.sim
	var db = sim.faction_db
	sim.units.clear()
	sim.projectiles.clear()
	sim.pending_vfx_events.clear()
	sim.pending_carve_events.clear()
	sim.pending_env_events.clear()
	sim.pending_audio_events.clear()
	sim.autopilot_enabled = false
	r_node._prev_unit_vis_state.clear()
	r_node._prev_fx_sim_tick = int(sim.sim_tick)
	r_node._reset_v157_fx_state()

	# Central cross-canal on desert_canyon: water in |x|<40 or |y|<40 (h=-6, z=0), plateaus at h=18..24
	var specs: Array[Array] = [
		["skiff_sy",  1, "pulse_skiff",         -78,    6,  0],
		["skiff_nm",  2, "dune_skiff",           62,  -12, 2048],
		["tank_vg",   0, "grizzly_tank",        -98,  -88,  128],
		["how_vg",    0, "howitzer_spg",       -132, -118,  256],
		["mech_vg",   0, "siege_mech",          -68, -104,  192],
		["bld_vg",    0, "power_plant",        -142,  -66,  0],
		["mech_sy",   1, "aegis_walker",         70,  -94, 1920],
		["kill_nm",   2, "rocket_buggy",         88, -118, 2176],
		["bld_sy",    1, "cyber_foundry",       118,  -74,  0],
		["air_sy",    1, "interceptor_gunship", -16,  -36,  512],
	]

	_vk_diorama_uids.clear()
	_vk_kill_uid = -1
	for row in specs:
		var tag: String = str(row[0])
		var slot: int = int(row[1])
		var spec_id: String = str(row[2])
		var wx: int = int(row[3])
		var wy: int = int(row[4])
		var yaw_bam: int = int(row[5])
		var arch: String = sim.get_faction_archetype(slot)
		var spec: Dictionary = db.get_spec_by_id(arch, spec_id)
		if spec.is_empty():
			continue
		var uid: int = sim.spawn_from_spec_q10(spec, slot, wx * 1024, wy * 1024, {"yaw_bam": yaw_bam})
		if uid >= 0:
			_vk_diorama_uids[tag] = uid
			var u_ref: Dictionary = sim._find_unit_by_uid(uid)
			if not u_ref.is_empty():
				u_ref["yaw_bam"] = yaw_bam
				u_ref["turret_yaw_bam"] = yaw_bam
			var aid: String = str(spec.get("asset_id", ""))
			if r_node.asset_loader != null:
				r_node.asset_loader.call("ensure_asset_registered_now", aid)
			if tag == "kill_nm":
				_vk_kill_uid = uid

	sim.recompute_all_factions_power_and_tech()
	_reveal_all_fow(r_node)
	r_node._cam_center = Vector3(-18.0, -56.0, 10.0)
	r_node._cam_yaw = 0.0
	r_node._cam_zoom = 0.96
	r_node.rig.set_camera(r_node._cam_center, r_node._cam_yaw, r_node._cam_zoom, 42.8)
	r_node.set_weather("sandstorm")


func _drive_g26_vk_motion_and_fx(r_node: Control, tick_idx: int) -> void:
	var sim = r_node.sim
	if sim == null:
		return
	# Keep amphibious skiffs & ground vehicles visibly moving across sand/water each frame
	var motion: Dictionary = {
		"skiff_sy": [980, 0, 0],
		"skiff_nm": [-920, 0, 2048],
		"tank_vg":  [1150, 280, 128],
		"how_vg":   [780, 420, 256],
		"mech_vg":  [640, 180, 192],
		"mech_sy":  [-620, 140, 1920],
		"air_sy":   [1350, -320, (512 + tick_idx * 42) & 4095],
	}
	for tag in motion.keys():
		if not _vk_diorama_uids.has(tag):
			continue
		var u: Dictionary = sim._find_unit_by_uid(int(_vk_diorama_uids[tag]))
		if u.is_empty() or not bool(u["alive"]):
			continue
		var mv: Array = motion[tag]
		u["vx_q10"] = int(mv[0])
		u["vy_q10"] = int(mv[1])
		u["yaw_bam"] = int(mv[2])
		u["layer_id"] = 0
		if tag == "air_sy":
			u["z_q10"] = 44 << 10
		else:
			var nx: int = int(u["x_q10"]) + (int(mv[0]) >> 1)
			var ny: int = int(u["y_q10"]) + (int(mv[1]) >> 1)
			u["x_q10"] = nx
			u["y_q10"] = ny
			if tag.begins_with("skiff_"):
				u["z_q10"] = 0
			else:
				u["z_q10"] = int(sim.flow.sample_terrain_z_q10(nx, ny))

	# Dramatic combat pulses (hero_shadow: true lights + shockwaves + EMP + burning wrecks)
	if tick_idx == 4:
		sim.pending_vfx_events.append({
			"kind": "shockwave", "faction": 0,
			"x_q10": -18 * 1024, "y_q10": -62 * 1024, "z_q10": 14 * 1024, "radius_q10": 38 * 1024,
		})
		sim.pending_vfx_events.append({
			"kind": "emp_pulse", "faction": 1,
			"x_q10": 26 * 1024, "y_q10": -48 * 1024, "z_q10": 12 * 1024, "radius_q10": 48 * 1024,
		})
	if tick_idx == 14 and _vk_kill_uid >= 0:
		var ku: Dictionary = sim._find_unit_by_uid(_vk_kill_uid)
		if not ku.is_empty():
			ku["hp_q10"] = 0
			ku["alive"] = false
	if tick_idx == 8:
		if r_node.light_pool != null:
			r_node.light_pool.push_preset("artillery_blast", Vector3(-42.0, -76.0, 22.0), {"radius": 58.0, "intensity": 2.4})
			r_node.light_pool.push_preset("emp_pulse", Vector3(24.0, -48.0, 18.0), {"radius": 62.0, "intensity": 2.0})
			r_node.light_pool.push_preset("burning_wreck", Vector3(88.0, -118.0, 24.0), {"radius": 52.0, "intensity": 1.6})
		sim.pending_vfx_events.append({
			"kind": "shockwave", "faction": 0,
			"x_q10": 54 * 1024, "y_q10": -90 * 1024, "z_q10": 18 * 1024, "radius_q10": 34 * 1024,
		})
	if tick_idx == 14:
		if r_node.light_pool != null:
			r_node.light_pool.push_preset("artillery_blast", Vector3(-18.0, -68.0, 22.0), {"radius": 60.0, "intensity": 2.4})
			r_node.light_pool.push_preset("emp_pulse", Vector3(32.0, -54.0, 18.0), {"radius": 60.0, "intensity": 2.1})
			r_node.light_pool.push_preset("burning_wreck", Vector3(88.0, -118.0, 24.0), {"radius": 54.0, "intensity": 1.7})
			r_node.light_pool.push_preset("burning_wreck", Vector3(-86.0, -94.0, 24.0), {"radius": 44.0, "intensity": 1.4})


func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_vk_phase = 0
	_vk_tick = 0
	_vk_captured = false
	_vk_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	var RootCls: GDScript = load(RTS_ROOT_SCRIPT_PATH) as GDScript
	_rts_root = RootCls.new() as Control
	_rts_root.match_factions = PackedStringArray(["vanguard", "synapse", "nomad"])
	_rts_root.show_lobby_on_start = false
	_root_node.add_child(_rts_root)
	_rts_root.set_autopilot_enabled(false)
	_rts_root.set_physics_process(false)
	_rts_root.set_process(false)


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	_vk_tick += 1
	if _vk_phase < 2 and _rts_root == null:
		return true

	# Phase 0: Initialize desert_canyon combat diorama, run 18 live frames, audit & capture 1280x720 PNG
	if _vk_phase == 0:
		if _vk_tick == 1:
			_rts_root.lobby.configure_and_launch(["vanguard", "synapse", "nomad"], DESERT_MAP_PATH, false)
			_rts_root.set_physics_process(false)
			_rts_root.set_process(false)
			_spawn_g26_vk_diorama(_rts_root)
		_drive_g26_vk_motion_and_fx(_rts_root, _vk_tick)
		_rts_root.sim.step_fixed_tick()
		_reveal_all_fow(_rts_root)
		_rts_root._process(0.016)

		if _vk_tick == 18:
			var fx_tel: Dictionary = _rts_root.get_v157_fx_telemetry()
			var l_tel: Dictionary = fx_tel.get("lights", {})
			var b_tel: Dictionary = _rts_root.rig.batch.last_telemetry if (_rts_root.rig != null and _rts_root.rig.batch != null) else {}
			var frame_l: Dictionary = _rts_root.lighting.duplicate(false)
			if _rts_root.light_pool != null:
				var pl_arr: Array[Dictionary] = _rts_root.light_pool.step_and_build(0.0, _rts_root._cam_center, _rts_root.sim, _rts_root.fow, 0.0)
				if not pl_arr.is_empty():
					frame_l["point_lights"] = pl_arr
			if _rts_root.atmosphere != null:
				_rts_root.atmosphere.step_weather_and_mist(0.0, _rts_root._cam_center, _rts_root.terrain, _rts_root.sim, _rts_root.env, 0.0, frame_l)

			var aud: Dictionary = _rts_root.rig.run_scene_audit(_rts_root._last_entities, frame_l)
			_g26_combat_dc = int(aud.get("draw_calls_total", 999))
			_g26_shd_sb = _count_lru_sbs(_rts_root.rig.batch.shadow_lru)
			_g26_imp_sb = _count_lru_sbs(_rts_root.rig.batch.impostor_lru)
			_g26_hero_shadow = int(l_tel.get("active_hero_shadow", 0))
			_g26_hero_rebuilds = int(_rts_root.terrain.get_hero_blocker_rebuild_count()) if _rts_root.terrain != null else 0
			_g26_wake_pushed = int(fx_tel.get("wake_emitters_pushed", 0))
			_g26_tread_pushed = int(fx_tel.get("tread_emitters_pushed", 0))
			_g26_soil_dust = int(fx_tel.get("soil_dust_spawned", 0))
			_g26_debris_spawned = int(fx_tel.get("asset_debris_spawned", 0))
			_g26_max_tilt_deg = float(fx_tel.get("max_visual_tilt_deg", 99.0))
			_g26_parts_raymarch = int(b_tel.get("parts_raymarch", -1))

			_assert_true(_g26_parts_raymarch == 0, "G26-VK-ATMO-VFX parts_raymarch=%d != 0 under tilt/bank" % _g26_parts_raymarch)
			_assert_true(_g26_max_tilt_deg <= MAX_OPRT8_TILT_DEG, "G26-VK-ATMO-VFX max_visual_tilt_deg=%.3f > %.2f" % [_g26_max_tilt_deg, MAX_OPRT8_TILT_DEG])
			_assert_true(_g26_hero_shadow >= 1 and _g26_hero_shadow <= 8, "G26-VK-ATMO-VFX active_hero_shadow=%d not in [1..8]" % _g26_hero_shadow)
			_assert_true(_g26_hero_rebuilds >= 1, "G26-VK-ATMO-VFX hero_blocker_rebuild_count=%d < 1" % _g26_hero_rebuilds)
			_assert_true(_g26_wake_pushed > 0, "G26-VK-ATMO-VFX wake_emitters_pushed == 0")
			_assert_true(_g26_tread_pushed > 0, "G26-VK-ATMO-VFX tread_emitters_pushed == 0")
			_assert_true(_g26_soil_dust > 0, "G26-VK-ATMO-VFX soil_dust_spawned == 0")
			_assert_true(_g26_debris_spawned > 0, "G26-VK-ATMO-VFX asset_debris_spawned == 0")
			_assert_true(_g26_combat_dc <= 18, "G26-VK-ATMO-VFX CombatDC=%d > 18 issues=%s" % [_g26_combat_dc, str(aud.get("issues", []))])
			_assert_true(_g26_shd_sb > 0 and _g26_shd_sb <= 13, "G26-VK-ATMO-VFX Shadow SB=%d > 13/16" % _g26_shd_sb)

			# Empirical live-tree _fx_rid isolation check (inside real SceneTree)
			var fx_batch := _SpriteStackBatch2D.new()
			_root_node.add_child(fx_batch)
			var fx_u := _SpriteStack2D.new()
			fx_u.auto_animate = false
			fx_u.use_shared_outline_batch = true
			fx_batch.add_child(fx_u)
			fx_u.emit_dust_puff(Vector2.ZERO, Color(0.8, 0.7, 0.5, 0.9), 4, 20.0, 0.25)
			_assert_true(fx_u._fx_rid.is_valid(), "G26-VK-ATMO-VFX live-tree _fx_rid must be valid")
			_assert_true(fx_batch._batch_vp_root != null and fx_u._external_outline_parent_rid == fx_batch._batch_vp_root.get_canvas_item(), "G26-VK-ATMO-VFX live-tree batch outline viewport mismatch")
			_assert_true(fx_u._fx_rid != fx_u._external_outline_parent_rid, "G26-VK-ATMO-VFX live-tree _fx_rid leaked into _BatchOutlineViewport")
			_root_node.remove_child(fx_batch)
			fx_batch.free()

			# Capture 1280x720 showcase PNG from rig.main_viewport
			var src_vp: Viewport = _rts_root.rig.main_viewport if (_rts_root.rig != null and _rts_root.rig.main_viewport != null) else _root_vp
			var img: Image = src_vp.get_texture().get_image() if src_vp != null else null
			_assert_true(img != null and not img.is_empty(), "G26-VK-ATMO-VFX failed to capture showcase image")
			if img != null and not img.is_empty():
				if img.get_width() != 1280 or img.get_height() != 720:
					img.resize(1280, 720, Image.INTERPOLATE_NEAREST)
				var out_repo: String = ProjectSettings.globalize_path("res://../../docs/media/v157_atmosphere_vfx_showcase.png").simplify_path()
				if DirAccess.dir_exists_absolute(out_repo.get_base_dir()):
					img.save_png(out_repo)
				if DirAccess.dir_exists_absolute(SWARM_MEDIA_OUT.get_base_dir()):
					img.save_png(SWARM_MEDIA_OUT)
				_vk_captured = true

			# Switch to strategic 9/9 zoom (0.25) to verify auto-sleep & StratDC <= 4
			_rts_root._cam_zoom = 0.25
			_rts_root.rig.set_camera(_rts_root._cam_center, _rts_root._cam_yaw, 0.25, 42.8)
			_vk_phase = 1
			_vk_tick = 0
		return false

	# Phase 1: Step until icon_melt_u >= 0.99 and atmosphere/light_pool have observed melt >= 0.5
	if _vk_phase == 1:
		_rts_root._process(0.05)
		var melt_u: float = float(_rts_root.rig.batch.get("icon_melt_u")) if (_rts_root.rig != null and _rts_root.rig.batch != null) else 0.0
		var atmo_sleep: bool = _rts_root.atmosphere.is_sleeping() if _rts_root.atmosphere != null else false
		var light_sleep: bool = bool(_rts_root.light_pool.get_telemetry().get("sleeping", false)) if _rts_root.light_pool != null else false
		if (melt_u >= 0.99 and atmo_sleep and light_sleep) or _vk_tick >= 24:
			var frame_l9: Dictionary = _rts_root.lighting.duplicate(false)
			var tel9: Dictionary = _rts_root.rig.render_frame(_rts_root._last_entities, frame_l9, 0.05)
			_g26_strat_dc = int(tel9.get("draw_calls_total", 999))
			_assert_true(melt_u >= 0.5, "G26-VK-ATMO-VFX icon_melt_u=%.2f failed to reach >= 0.5" % melt_u)
			_assert_true(atmo_sleep, "G26-VK-ATMO-VFX atmosphere did not auto-sleep at 9/9 zoom")
			_assert_true(light_sleep, "G26-VK-ATMO-VFX light_pool did not auto-sleep at 9/9 zoom")
			_assert_true(_g26_strat_dc <= 4, "G26-VK-ATMO-VFX 9/9 StratDC=%d > 4" % _g26_strat_dc)
			_dispose_rts_root_sync()
			_vk_phase = 2
			_vk_tick = 0
		return false

	# Phase 2: 2-frame RID/orphan drain after dispose
	if _vk_phase == 2:
		if _vk_tick >= 2:
			var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_baseline_orphans)
			_assert_true(orphans_d == 0, "G26-VK-ATMO-VFX orphan leak after dispose: delta=%d" % orphans_d)
			print("PASS G26-VK-ATMO-VFX: CombatDC=%d<=18 | 9/9=%d<=4 | ShdSB=%d/16<=13 | ImpSB=%d/64 | HeroShd=%d (rebuilds=%d) | wake=%d tread=%d dust=%d debris=%d | tilt=%.2f RM=%d | captured=%s | orphans=%d" % [
				_g26_combat_dc, _g26_strat_dc, _g26_shd_sb, _g26_imp_sb,
				_g26_hero_shadow, _g26_hero_rebuilds,
				_g26_wake_pushed, _g26_tread_pushed, _g26_soil_dust, _g26_debris_spawned,
				_g26_max_tilt_deg, _g26_parts_raymarch, str(_vk_captured), orphans_d,
			])
			return true
		return false

	return true


func get_handover_metrics() -> Dictionary:
	return {
		"g26_combat_dc": _g26_combat_dc,
		"g26_strat_dc": _g26_strat_dc,
		"g26_shd_sb": _g26_shd_sb,
		"g26_imp_sb": _g26_imp_sb,
		"g26_lockstep_hash": _g26_lockstep_hash,
		"g26_hero_shadow": _g26_hero_shadow,
		"g26_hero_rebuilds": _g26_hero_rebuilds,
		"g26_wake_pushed": _g26_wake_pushed,
		"g26_tread_pushed": _g26_tread_pushed,
		"g26_soil_dust": _g26_soil_dust,
		"g26_debris_spawned": _g26_debris_spawned,
		"g26_max_tilt_deg": _g26_max_tilt_deg,
		"g26_parts_raymarch": _g26_parts_raymarch,
	}


func cleanup() -> void:
	_dispose_rts_root_sync()
	_cleanup_temp_dir()
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()
