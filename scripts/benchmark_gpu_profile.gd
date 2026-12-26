extends SceneTree

## VoxelStack Studio v1.4.3 — Standardized 5-Pass Real-GPU Vulkan Telemetry Benchmark
##
## Run under Vulkan (real GPU or software llvmpipe):
##   xvfb-run -a -s "-screen 0 1280x720x24" godot --rendering-driver vulkan --audio-driver Dummy \
##     --path adapters/godot --script ../../scripts/benchmark_gpu_profile.gd

const _VoxelViewportRig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")

var _rig: Control = null
var _terr: MeshInstance3D = null
var _env: Node = null
var _ents: Array[Dictionary] = []
var _light: Dictionary = {}
var _tick: int = 0
var _metrics: Dictionary = {}


func _initialize() -> void:
	_rig = _VoxelViewportRig.new()
	root.add_child(_rig)
	_rig.ensure_initialized()
	_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_rig.size = Vector2(1280.0, 720.0)
	_rig.set_gpu_profiling(true)

	_terr = _HeightMapTerrain.new()
	_terr.build_demo_terrain()
	for i in range(_terr.heights.size()):
		_terr.heights[i] += 2.5
	_terr.carve_river_channel(-68.0, 34.0, 9.0, 10.0, 0.0)
	_terr.set_biome_preset("temperate")
	_terr.add_platform({"id": "bench_bridge", "min_xy": Vector2(-48.0, -84.0), "max_xy": Vector2(48.0, -52.0), "deck_z": 24.0, "is_overhang": true})
	_rig.attach_terrain(_terr)
	_env = _rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "grass_density": 0.65, "particles": true})

	_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_rig.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_rig.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")

	_ents.append({"id": "fac_0", "asset_id": "power_factory", "pos_vs": Vector3(-110.0, 40.0, _terr.sample_height(-110.0, 40.0) - 2.0), "is_static_building": true, "destructible": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)})
	_ents.append({"id": "br_0", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -68.0, 0.0), "is_static_building": true, "is_overhang": true, "shadow_caster_z_override": 24.0})
	for i in range(60):
		var wx: float = -180.0 + float(i % 12) * 30.0
		var wy: float = -24.0 + float(i / 12) * 26.0
		if absf(wx + 110.0) < 62.0 and absf(wy - 40.0) < 62.0:
			continue
		var is_tr: bool = (i % 2 != 0)
		var ent_b := {
			"id": "tk_%d" % i, "asset_id": "trooper" if is_tr else "grizzly",
			"pos_vs": Vector3(wx, wy, _terr.sample_height(wx, wy)),
			"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(float((i % 8) * 45))),
			"use_team": true, "team_color": Color(0.95, 0.76, 0.16),
		}
		if is_tr:
			ent_b["clip"] = "walk"
			ent_b["clip_time"] = float(i) * 0.1
		_ents.append(ent_b)

	_light = {
		"sun_az_deg": 315.0, "sun_el_deg": 42.0, "shadow_strength": 0.56,
		"shading_bands": 5, "hue_shift_strength": 0.36,
		"point_lights": [
			{"pos_vs": Vector3(-30.0, 20.0, 16.0), "radius": 84.0, "color": Color(1.0, 0.58, 0.18), "intensity": 1.6, "hero_shadow": true},
			{"pos_vs": Vector3(0.0, -68.0, 8.0), "radius": 72.0, "color": Color(0.28, 0.85, 1.0), "intensity": 1.4, "hero_shadow": true},
		],
	}
	if RenderingServer.get_rendering_device() == null:
		print(JSON.stringify({"ok": true, "mode": "headless", "note": "Run with --rendering-driver vulkan for GPU timings"}))
		_cleanup_and_quit(0)


func _process(delta: float) -> bool:
	_tick += 1
	var dt: float = 1.0 / 60.0
	if _tick <= 8:
		# Phase 1: Peak camera turn
		_rig.set_camera(Vector3(0.0, 0.0, 0.0), float(_tick) * 0.12, 1.0, 42.8)
		var tel: Dictionary = _rig.render_frame(_ents, _light, dt, {"is_turning": true})
		if _tick == 8:
			_metrics["peak_turn"] = _rig.get_gpu_frame_timings()
			_metrics["peak_turn"]["draw_calls_total"] = int(tel["draw_calls_total"])
	elif _tick <= 18:
		# Phase 2: Steady-state Impostor + 2 Hero PointLights + Carve at tick 12
		_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)
		if _tick == 12:
			_rig.carve_entity_sphere(_ents[0], Vector3(-110.0, 40.0, 32.0), 16.0)
		var tel: Dictionary = _rig.render_frame(_ents, _light, dt, {"is_turning": false})
		if _tick == 18:
			_metrics["steady_combat"] = _rig.get_gpu_frame_timings()
			_metrics["steady_combat"]["draw_calls_total"] = int(tel["draw_calls_total"])
	elif _tick <= 26:
		# Phase 3: 9/9 Strategic Zoom Icon Melt
		_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 0.25, 42.8)
		var tel: Dictionary = _rig.render_frame(_ents, _light, 0.12, {"is_turning": false})
		if _tick == 26:
			_metrics["strategic_9_9"] = _rig.get_gpu_frame_timings()
			_metrics["strategic_9_9"]["draw_calls_total"] = int(tel["draw_calls_total"])
			_metrics["ok"] = true
			print(JSON.stringify(_metrics, "  "))
			_cleanup_and_quit(0)
			return true
	return false


func _cleanup_and_quit(code: int) -> void:
	if _env != null and is_instance_valid(_env) and _env.has_method("cleanup"):
		_env.call("cleanup")
	if _terr != null and is_instance_valid(_terr) and _terr.has_method("cleanup_gpu"):
		_terr.call("cleanup_gpu")
	if _rig != null and is_instance_valid(_rig):
		if _rig.batch != null and _rig.batch.rd_baker != null:
			_rig.batch.rd_baker.cleanup()
		_rig.queue_free()
	quit(code)
