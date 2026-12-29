@tool
class_name RtsAtmosphereDirector
extends RefCounted

## VoxelStack Studio v1.5.7 — Render-Only Biome Atmosphere, Soil Dust & Pixel Weather Director
##
## - Pure `RefCounted`: ZERO Nodes, ZERO RIDs, ZERO simulation state writes.
## - Translates `vsmap/1` `biome` & `lighting.valley_mist_*` metadata into exact
##   `VoxelViewportRig` (`mist_density`, `mist_base_z`, `mist_falloff_h`, `mist_color: Color`)
##   and `VoxelEnvironmentModule` grass/wind contracts.
## - Protects G16 golden parity (`SSIM >= 0.992`) by forcing `mist_density = 0.0` and
##   `default_weather = "clear"` when `p_is_legacy == true`.
## - Auto-sleeps at strategic zoom (`icon_melt_u >= 0.5`) with 0 particle emissions (`0 DC`).
## - Caps buoyant `snowfall` / `ash_rain` lifetime (`life = 0.68`, max randomized `0.782 s < 0.905 s`)
##   with `spread_z = 0.0`, `vel_vs.z = -38.0` so flakes stay strictly downward (`vz < 0`) until death.

const WEATHER_CLEAR := "clear"
const WEATHER_SANDSTORM := "sandstorm"
const WEATHER_SNOWFALL := "snowfall"
const WEATHER_ASH_RAIN := "ash_rain"

const VALID_WEATHER: PackedStringArray = ["clear", "sandstorm", "snowfall", "ash_rain"]
const EMIT_FRAME_STRIDE := 3
const MAX_WEATHER_SPAWNS_PER_BURST := 4
const MAX_CANDIDATE_ATTEMPTS := 12
const ROAD_SPLAT_B_THRESHOLD := 90

var biome_name: String = "temperate"
var weather_mode: String = WEATHER_CLEAR
var is_legacy_mode: bool = true
var sleeping: bool = false

var _weather_overridden: bool = false
var _grass_enabled: bool = true
var _grass_density: float = 0.65
var _grass_wind_dir: Vector2 = Vector2(0.95, 0.31)
var _grass_occludes_outline: bool = false
var _base_mist_density: float = 0.0
var _mist_base_z: float = 0.0
var _mist_falloff_h: float = 18.0
var _mist_color: Color = Color(0.58, 0.68, 0.78, 1.0)
var _active_mist_density: float = 0.0
var _last_wind_vec: Vector2 = Vector2(0.95, 0.31)
var _frame_counter: int = 0
var _time_sec: float = 0.0
var _weather_particles_emitted: int = 0
var _rng := RandomNumberGenerator.new()


func _init() -> void:
	_rng.seed = 15701


static func _parse_color(raw: Variant, fallback: Color) -> Color:
	if raw is Color:
		var c: Color = raw
		return Color(c.r, c.g, c.b, 1.0)
	if raw is Vector3:
		var v: Vector3 = raw
		return Color(v.x, v.y, v.z, 1.0)
	if raw is Array and (raw as Array).size() >= 3:
		var a: Array = raw
		return Color(float(a[0]), float(a[1]), float(a[2]), 1.0)
	return fallback


static func _normalize_weather(mode: String) -> String:
	var m: String = mode.strip_edges().to_lower()
	for valid in VALID_WEATHER:
		if m == valid:
			return m
	return WEATHER_CLEAR


func _compute_active_mist_density() -> float:
	if is_legacy_mode and not _weather_overridden:
		return 0.0
	var d: float = _base_mist_density
	if weather_mode == WEATHER_SANDSTORM:
		d += 0.10
	elif weather_mode == WEATHER_SNOWFALL or weather_mode == WEATHER_ASH_RAIN:
		d += 0.06
	return maxf(0.0, d)


func configure_from_map(map_meta: Dictionary, p_is_legacy: bool = false) -> Dictionary:
	biome_name = str(map_meta.get("biome", "temperate")).strip_edges().to_lower()
	is_legacy_mode = p_is_legacy
	_weather_overridden = false
	var ml: Dictionary = map_meta.get("lighting", {}) if map_meta.get("lighting", {}) is Dictionary else {}

	var def_weather: String = WEATHER_CLEAR
	_mist_base_z = 0.0

	match biome_name:
		"desert":
			_grass_enabled = false
			_grass_density = 0.0
			_grass_wind_dir = Vector2(1.0, 0.22)
			_grass_occludes_outline = false
			def_weather = WEATHER_SANDSTORM
			_base_mist_density = float(ml.get("valley_mist_strength", 0.22))
			_mist_color = _parse_color(ml.get("valley_mist_color"), Color(0.78, 0.70, 0.58, 1.0))
			_mist_falloff_h = float(ml.get("valley_mist_max_z", 16.0))
		"arctic":
			_grass_enabled = false
			_grass_density = 0.0
			_grass_wind_dir = Vector2(-0.78, 0.62)
			_grass_occludes_outline = false
			def_weather = WEATHER_SNOWFALL
			_base_mist_density = float(ml.get("valley_mist_strength", 0.30))
			_mist_color = _parse_color(ml.get("valley_mist_color"), Color(0.66, 0.78, 0.90, 1.0))
			_mist_falloff_h = float(ml.get("valley_mist_max_z", 20.0))
		"archipelago":
			_grass_enabled = true
			_grass_density = 0.42
			_grass_wind_dir = Vector2(0.82, -0.57)
			_grass_occludes_outline = true
			def_weather = WEATHER_CLEAR
			_base_mist_density = float(ml.get("valley_mist_strength", 0.24))
			_mist_color = _parse_color(ml.get("valley_mist_color"), Color(0.54, 0.72, 0.84, 1.0))
			_mist_falloff_h = float(ml.get("valley_mist_max_z", 16.0))
		"urban_ruins":
			_grass_enabled = true
			_grass_density = 0.18
			_grass_wind_dir = Vector2(0.68, 0.73)
			_grass_occludes_outline = false
			def_weather = WEATHER_ASH_RAIN
			_base_mist_density = float(ml.get("valley_mist_strength", 0.28))
			_mist_color = _parse_color(ml.get("valley_mist_color"), Color(0.56, 0.60, 0.66, 1.0))
			_mist_falloff_h = float(ml.get("valley_mist_max_z", 18.0))
		_:
			biome_name = "temperate"
			_grass_enabled = true
			_grass_density = 0.65
			_grass_wind_dir = Vector2(0.95, 0.31)
			_grass_occludes_outline = false
			def_weather = WEATHER_CLEAR
			_base_mist_density = float(ml.get("valley_mist_strength", 0.26))
			_mist_color = _parse_color(ml.get("valley_mist_color"), Color(0.58, 0.68, 0.78, 1.0))
			_mist_falloff_h = float(ml.get("valley_mist_max_z", 18.0))

	if p_is_legacy:
		# Protect G16 golden SSIM >= 0.992 unless explicitly overridden by set_weather().
		_base_mist_density = 0.0
		def_weather = WEATHER_CLEAR

	weather_mode = def_weather
	_last_wind_vec = _grass_wind_dir.normalized() if _grass_wind_dir.length_squared() > 1e-6 else Vector2(1.0, 0.0)
	_active_mist_density = _compute_active_mist_density()
	sleeping = false
	return get_env_config()


func set_weather(mode: String) -> String:
	weather_mode = _normalize_weather(mode)
	_weather_overridden = true
	_active_mist_density = _compute_active_mist_density()
	return weather_mode


func reset() -> void:
	_frame_counter = 0
	_time_sec = 0.0
	_weather_particles_emitted = 0
	sleeping = false
	_rng.seed = 15701
	_active_mist_density = _compute_active_mist_density()


func sample_soil_dust_profile(terrain: Node, sim: RefCounted, wx: float, wy: float) -> Dictionary:
	var r_u8: int = 255
	var g_u8: int = 0
	var b_u8: int = 0
	var a_u8: int = 0
	var c0 := Color(0.62, 0.52, 0.37, 1.0)
	var c1 := Color(0.32, 0.44, 0.24, 1.0)
	var c2 := Color(0.28, 0.29, 0.31, 1.0)
	var c3 := Color(0.44, 0.41, 0.37, 1.0)

	if terrain != null:
		var hw: float = maxf(1.0, float(terrain.get("world_half_w")))
		var hd: float = maxf(1.0, float(terrain.get("world_half_d")))
		var s_sz: int = int(terrain.get("_splat_size"))
		var splat_data: Variant = terrain.get("splat_rgba8")
		if s_sz > 0 and splat_data is PackedByteArray:
			var arr: PackedByteArray = splat_data
			# Map zero-centered world coords [-hw, +hw], [-hd, +hd] strictly to [0, s_sz - 1].
			var sx: int = clampi(int(floor(((wx + hw) / (2.0 * hw)) * float(s_sz))), 0, s_sz - 1)
			var sy: int = clampi(int(floor(((wy + hd) / (2.0 * hd)) * float(s_sz))), 0, s_sz - 1)
			var idx: int = (sy * s_sz + sx) * 4
			if idx + 3 < arr.size():
				r_u8 = arr[idx]
				g_u8 = arr[idx + 1]
				b_u8 = arr[idx + 2]
				a_u8 = arr[idx + 3]
		var vc0: Variant = terrain.get("biome_c0")
		var vc1: Variant = terrain.get("biome_c1")
		var vc2: Variant = terrain.get("biome_c2")
		var vc3: Variant = terrain.get("biome_c3")
		if vc0 is Vector3: c0 = Color((vc0 as Vector3).x, (vc0 as Vector3).y, (vc0 as Vector3).z, 1.0)
		if vc1 is Vector3: c1 = Color((vc1 as Vector3).x, (vc1 as Vector3).y, (vc1 as Vector3).z, 1.0)
		if vc2 is Vector3: c2 = Color((vc2 as Vector3).x, (vc2 as Vector3).y, (vc2 as Vector3).z, 1.0)
		if vc3 is Vector3: c3 = Color((vc3 as Vector3).x, (vc3 as Vector3).y, (vc3 as Vector3).z, 1.0)

	var is_wet: bool = false
	if terrain != null and terrain.has_method("is_flooded") and bool(terrain.call("is_flooded", wx, wy)):
		is_wet = true
	elif sim != null:
		var flow_obj: Variant = sim.get("flow")
		if flow_obj != null:
			var cx: int = int(flow_obj.call("world_to_cell_x", int(round(wx * 1024.0))))
			var cy: int = int(flow_obj.call("world_to_cell_y", int(round(wy * 1024.0))))
			var cw: int = int(flow_obj.get("cw"))
			var wet_v: Variant = flow_obj.get("wet_cell_u8")
			if wet_v is PackedByteArray:
				var wet_arr: PackedByteArray = wet_v
				var cidx: int = cy * cw + cx
				if cidx >= 0 and cidx < wet_arr.size() and wet_arr[cidx] != 0:
					is_wet = true

	if is_wet:
		return {
			"suppressed": false,
			"is_water": true,
			"splat_b_u8": b_u8,
			"color": Color(0.76, 0.88, 0.95, 1.0),
			"speed": 24.0,
			"spread_z": 18.0,
			"life": 0.52,
			"size": 1,
		}

	if b_u8 > ROAD_SPLAT_B_THRESHOLD:
		return {
			"suppressed": true,
			"is_water": false,
			"splat_b_u8": b_u8,
			"color": Color(0.45, 0.45, 0.46, 1.0),
			"speed": 0.0,
			"spread_z": 0.0,
			"life": 0.0,
			"size": 1,
		}

	var wr: float = float(r_u8)
	var wg: float = float(g_u8)
	var wb: float = float(b_u8)
	var wa: float = float(a_u8)
	var wsum: float = wr + wg + wb + wa
	var blended: Color = c0
	if wsum > 0.5:
		var inv_w: float = 1.0 / wsum
		blended = Color(
			(c0.r * wr + c1.r * wg + c2.r * wb + c3.r * wa) * inv_w,
			(c0.g * wr + c1.g * wg + c2.g * wb + c3.g * wa) * inv_w,
			(c0.b * wr + c1.b * wg + c2.b * wb + c3.b * wa) * inv_w,
			1.0
		)

	var dust_col: Color
	var spd: float = 15.0
	var spz: float = 9.0
	var lf: float = 0.60
	match biome_name:
		"desert":
			dust_col = blended.lerp(Color(0.84, 0.72, 0.52, 1.0), 0.55)
			spd = 18.0
			spz = 10.0
			lf = 0.68
		"arctic":
			dust_col = blended.lerp(Color(0.88, 0.93, 0.99, 1.0), 0.60)
			spd = 14.0
			spz = 9.0
			lf = 0.62
		"urban_ruins":
			dust_col = blended.lerp(Color(0.50, 0.49, 0.50, 1.0), 0.50)
			spd = 14.0
			spz = 8.0
			lf = 0.64
		_:
			dust_col = blended.lerp(Color(0.68, 0.61, 0.47, 1.0), 0.40)
			spd = 15.0
			spz = 9.0
			lf = 0.60

	return {
		"suppressed": false,
		"is_water": false,
		"splat_b_u8": b_u8,
		"color": Color(clampf(dust_col.r, 0.0, 1.0), clampf(dust_col.g, 0.0, 1.0), clampf(dust_col.b, 0.0, 1.0), 1.0),
		"speed": spd,
		"spread_z": spz,
		"life": lf,
		"size": 1,
	}


func step_weather_and_mist(
	delta: float,
	cam_center_vs: Vector3,
	terrain: Node,
	sim: RefCounted,
	env: Node,
	icon_melt_u: float,
	frame_lighting: Dictionary
) -> void:
	if icon_melt_u >= 0.5:
		sleeping = true
		_active_mist_density = 0.0
		frame_lighting["mist_density"] = 0.0
		return

	sleeping = false
	_time_sec += maxf(0.0, delta)
	_frame_counter += 1
	_active_mist_density = _compute_active_mist_density()

	# Exact VoxelViewportRig.gd:855 contract keys (`mist_color` MUST be Color, not Vector3).
	frame_lighting["mist_density"] = _active_mist_density
	frame_lighting["mist_base_z"] = _mist_base_z
	frame_lighting["mist_falloff_h"] = _mist_falloff_h
	frame_lighting["mist_color"] = _mist_color

	if weather_mode == WEATHER_CLEAR or env == null or not env.has_method("spawn_particles"):
		return

	var wind: Vector2 = _grass_wind_dir.normalized() if _grass_wind_dir.length_squared() > 1e-6 else Vector2(1.0, 0.0)
	if env.has_method("get_wind_vector"):
		var ew: Vector2 = env.call("get_wind_vector")
		if ew.length_squared() > 1e-6:
			wind = ew.normalized()
	_last_wind_vec = wind

	if (_frame_counter % EMIT_FRAME_STRIDE) != 0:
		return

	var emitted: int = 0
	var attempts: int = 0
	while emitted < MAX_WEATHER_SPAWNS_PER_BURST and attempts < MAX_CANDIDATE_ATTEMPTS:
		attempts += 1
		var wx: float = cam_center_vs.x + _rng.randf_range(-180.0, 180.0)
		var wy: float = cam_center_vs.y + _rng.randf_range(-120.0, 120.0)
		if sim != null and sim.has_method("is_world_visible_q10"):
			if not bool(sim.call("is_world_visible_q10", 0, int(round(wx * 1024.0)), int(round(wy * 1024.0)))):
				continue

		var ground_h: float = 0.0
		if terrain != null and terrain.has_method("sample_height"):
			ground_h = float(terrain.call("sample_height", wx, wy))

		if weather_mode == WEATHER_SANDSTORM:
			env.call("spawn_particles", {
				"count": 1,
				"pos_vs": Vector3(wx, wy, ground_h + _rng.randf_range(4.0, 14.0)),
				"vel_vs": Vector3(wind.x * 52.0, wind.y * 52.0, 2.0),
				"speed": 8.0,
				"spread_z": 4.0,
				"life": 0.95,
				"size": 1,
				"buoyant_smoke": true,
				"emissive_spark": false,
				"color": Color(0.84, 0.72, 0.52, 1.0),
			})
		elif weather_mode == WEATHER_SNOWFALL:
			# Buoyancy zero-crossing at 0.905 s; life=0.68 -> max 0.782 s < 0.905 s (always vz < 0).
			env.call("spawn_particles", {
				"count": 1,
				"pos_vs": Vector3(wx, wy, ground_h + _rng.randf_range(36.0, 58.0)),
				"vel_vs": Vector3(wind.x * 20.0, wind.y * 20.0, -38.0),
				"speed": 5.0,
				"spread_z": 0.0,
				"life": 0.68,
				"size": 1,
				"buoyant_smoke": true,
				"emissive_spark": false,
				"color": Color(0.88, 0.93, 0.99, 1.0),
			})
		elif weather_mode == WEATHER_ASH_RAIN:
			if emitted < 3:
				# Buoyancy zero-crossing at 0.905 s; life=0.68 -> max 0.782 s < 0.905 s (always vz < 0).
				env.call("spawn_particles", {
					"count": 1,
					"pos_vs": Vector3(wx, wy, ground_h + _rng.randf_range(36.0, 58.0)),
					"vel_vs": Vector3(wind.x * 16.0, wind.y * 16.0, -38.0),
					"speed": 4.0,
					"spread_z": 0.0,
					"life": 0.68,
					"size": 1,
					"buoyant_smoke": true,
					"emissive_spark": false,
					"color": Color(0.30, 0.31, 0.34, 1.0),
				})
			else:
				env.call("spawn_particles", {
					"count": 1,
					"pos_vs": Vector3(wx, wy, ground_h + _rng.randf_range(36.0, 58.0)),
					"vel_vs": Vector3(wind.x * 18.0, wind.y * 18.0, -10.0),
					"speed": 6.0,
					"spread_z": 0.0,
					"life": 0.75,
					"size": 1,
					"buoyant_smoke": false,
					"emissive_spark": true,
					"color": Color(1.0, 0.56, 0.18, 1.0),
				})

		emitted += 1
		_weather_particles_emitted += 1


func is_sleeping() -> bool:
	return sleeping


func get_env_config() -> Dictionary:
	return {
		"biome": biome_name,
		"grass": _grass_enabled,
		"grass_density": _grass_density,
		"grass_wind_dir": _grass_wind_dir,
		"grass_occludes_outline": _grass_occludes_outline,
		"default_weather": weather_mode,
		"mist_density": _base_mist_density,
		"mist_base_z": _mist_base_z,
		"mist_falloff_h": _mist_falloff_h,
		"mist_color": _mist_color,
	}


func get_telemetry() -> Dictionary:
	return {
		"biome": biome_name,
		"weather_mode": weather_mode,
		"sleeping": sleeping,
		"active_mist_density": _active_mist_density,
		"weather_particles_emitted": _weather_particles_emitted,
		"wind_vec": _last_wind_vec,
		"grass_enabled": _grass_enabled,
		"grass_density": _grass_density,
	}
