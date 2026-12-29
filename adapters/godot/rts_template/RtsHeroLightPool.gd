@tool
class_name RtsHeroLightPool
extends RefCounted

## VoxelStack Studio v1.5.7 — Priority Combat PointLight Pool (`8/32`, ADSR, FOW-Clamped)
##
## - Pure `RefCounted`: ZERO Nodes, ZERO RIDs, ZERO simulation state writes.
## - Emits dictionaries matching `VoxelWorldBatch3D.pack_point_lights_ubo()` exactly:
##   `{"pos_vs": Vector3, "color": Vector3, "intensity": float, "radius": float, "hero_shadow": bool}`.
## - Caps active lights to `MAX_TOTAL_LIGHTS` (32) and `hero_shadow: true` 2D-DDA lights
##   to `MAX_HERO_SHADOW_LIGHTS` (8), gracefully demoting overflow hero requests to plain lights.
## - Auto-sleeps at strategic zoom (`icon_melt_u >= 0.5`).

const MAX_TOTAL_LIGHTS := 32
const MAX_HERO_SHADOW_LIGHTS := 8
const MAX_POOL_ACTIVE := 64
const Q10 := 1024

const _FOW_RAY_STEP := 8.0
const _FOW_RAY_STEPS := 8
const _FOW_MIN_CLAMP_R := 6.0
const _FOW_CLAMP_MARGIN := 2.0
const _FOW_RAY_DIRS: Array[Vector2] = [
	Vector2(1.0, 0.0),
	Vector2(0.70710678, 0.70710678),
	Vector2(0.0, 1.0),
	Vector2(-0.70710678, 0.70710678),
	Vector2(-1.0, 0.0),
	Vector2(-0.70710678, -0.70710678),
	Vector2(0.0, -1.0),
	Vector2(0.70710678, -0.70710678),
]

const PRESETS: Dictionary = {
	"artillery_blast": {
		"wants_hero_shadow": true,
		"priority_tier": 4,
		"radius": 52.0,
		"intensity": 2.2,
		"color": Vector3(1.0, 0.58, 0.20),
		"attack": 0.03,
		"decay": 0.12,
		"sustain_lvl": 0.28,
		"sustain_dur": 0.10,
		"release": 0.22,
		"flicker_hz": 0.0,
	},
	"emp_pulse": {
		"wants_hero_shadow": true,
		"priority_tier": 3,
		"radius": 58.0,
		"intensity": 1.85,
		"color": Vector3(0.26, 0.84, 1.0),
		"attack": 0.05,
		"decay": 0.16,
		"sustain_lvl": 0.45,
		"sustain_dur": 0.18,
		"release": 0.26,
		"flicker_hz": 0.0,
	},
	"overcharge": {
		"wants_hero_shadow": true,
		"priority_tier": 3,
		"radius": 54.0,
		"intensity": 1.85,
		"color": Vector3(1.0, 0.76, 0.22),
		"attack": 0.05,
		"decay": 0.16,
		"sustain_lvl": 0.45,
		"sustain_dur": 0.18,
		"release": 0.26,
		"flicker_hz": 0.0,
	},
	"repair_pulse": {
		"wants_hero_shadow": true,
		"priority_tier": 3,
		"radius": 54.0,
		"intensity": 1.65,
		"color": Vector3(0.28, 0.96, 0.56),
		"attack": 0.05,
		"decay": 0.16,
		"sustain_lvl": 0.45,
		"sustain_dur": 0.18,
		"release": 0.26,
		"flicker_hz": 0.0,
	},
	"burning_wreck": {
		"wants_hero_shadow": true,
		"priority_tier": 2,
		"radius": 44.0,
		"intensity": 1.35,
		"color": Vector3(1.0, 0.48, 0.14),
		"attack": 0.08,
		"decay": 0.25,
		"sustain_lvl": 0.55,
		"sustain_dur": 3.20,
		"release": 0.65,
		"flicker_hz": 19.0,
	},
	"muzzle_flash": {
		"wants_hero_shadow": false,
		"priority_tier": 1,
		"radius": 26.0,
		"intensity": 1.45,
		"color": Vector3(1.0, 0.84, 0.42),
		"attack": 0.015,
		"decay": 0.045,
		"sustain_lvl": 0.25,
		"sustain_dur": 0.0,
		"release": 0.05,
		"flicker_hz": 0.0,
	},
	"projectile_glow": {
		"wants_hero_shadow": false,
		"priority_tier": 1,
		"radius": 24.0,
		"intensity": 1.15,
		"color": Vector3(1.0, 0.74, 0.28),
		"attack": 0.0,
		"decay": 0.04,
		"sustain_lvl": 0.35,
		"sustain_dur": 0.0,
		"release": 0.06,
		"flicker_hz": 0.0,
	},
	"damage_fire": {
		"wants_hero_shadow": false,
		"priority_tier": 0,
		"radius": 28.0,
		"intensity": 0.95,
		"color": Vector3(1.0, 0.52, 0.16),
		"attack": 0.06,
		"decay": 0.12,
		"sustain_lvl": 0.60,
		"sustain_dur": 0.45,
		"release": 0.25,
		"flicker_hz": 17.0,
	},
}

var _lights: Array[Dictionary] = []
var _next_id: int = 1
var _active_total: int = 0
var _active_hero_shadow: int = 0
var _demoted_hero_count: int = 0
var _evicted_count: int = 0
var _fow_culled_count: int = 0
var _sleeping: bool = false


static func evaluate_adsr(
	age: float,
	attack: float,
	decay: float,
	sustain_lvl: float,
	sustain_dur: float,
	release: float,
	flicker_hz: float = 0.0,
	phase: float = 0.0
) -> float:
	if age < 0.0:
		return 0.0
	var a: float = maxf(0.0, attack)
	var d: float = maxf(0.0, decay)
	var s_lvl: float = maxf(0.0, sustain_lvl)
	var s_dur: float = maxf(0.0, sustain_dur)
	var r: float = maxf(0.0, release)

	var t: float = age
	if a > 0.0 and t < a:
		var u_a: float = t / a
		var inv_a: float = 1.0 - u_a
		return 1.0 - inv_a * inv_a
	t -= a

	if d > 0.0 and t < d:
		var u_d: float = t / d
		var inv_d: float = 1.0 - u_d
		var k: float = 1.0 - inv_d * inv_d
		return lerpf(1.0, s_lvl, k)
	t -= d

	if s_lvl <= 0.0:
		return 0.0

	if t < s_dur:
		var val: float = s_lvl
		if flicker_hz > 0.0:
			val *= 1.0 + 0.14 * sin(age * flicker_hz + phase)
		return maxf(0.0, val)
	t -= s_dur

	if r > 0.0 and t < r:
		var u_r: float = t / r
		var inv_r: float = 1.0 - u_r
		return maxf(0.0, s_lvl * inv_r * inv_r)

	return 0.0


static func _to_vec3_color(raw: Variant, fallback: Vector3) -> Vector3:
	if raw is Vector3:
		return raw
	if raw is Color:
		var c: Color = raw
		return Vector3(c.r, c.g, c.b)
	return fallback


static func clamp_radius_to_fow(pos_vs: Vector3, max_r: float, fow: Object) -> float:
	if max_r <= 0.0:
		return 0.0
	if fow == null or not fow.has_method("is_visible"):
		return max_r
	var cap_r: float = max_r
	for dir in _FOW_RAY_DIRS:
		for k in range(1, _FOW_RAY_STEPS + 1):
			var dk: float = float(k) * _FOW_RAY_STEP
			if dk > max_r:
				break
			if not bool(fow.call("is_visible", pos_vs.x + dir.x * dk, pos_vs.y + dir.y * dk)):
				cap_r = minf(cap_r, maxf(_FOW_MIN_CLAMP_R, dk - _FOW_CLAMP_MARGIN))
				break
	return cap_r


func push_light(spec: Dictionary) -> int:
	var preset_name: String = str(spec.get("preset", ""))
	var base: Dictionary = PRESETS[preset_name] if PRESETS.has(preset_name) else {}

	var pos_vs: Vector3 = spec.get("pos_vs", Vector3.ZERO)
	var default_col: Vector3 = base.get("color", Vector3(1.0, 0.78, 0.36))
	var color: Vector3 = _to_vec3_color(spec.get("color", default_col), default_col)
	var radius: float = maxf(1.0, float(spec.get("radius", base.get("radius", 32.0))))
	var intensity: float = maxf(0.0, float(spec.get("intensity", base.get("intensity", 1.0))))
	var priority_tier: int = int(spec.get("priority_tier", base.get("priority_tier", 0)))
	var wants_hero: bool = bool(spec.get("wants_hero_shadow", base.get("wants_hero_shadow", false)))
	var attack: float = maxf(0.0, float(spec.get("attack", base.get("attack", 0.02))))
	var decay: float = maxf(0.0, float(spec.get("decay", base.get("decay", 0.08))))
	var sustain_lvl: float = maxf(0.0, float(spec.get("sustain_lvl", base.get("sustain_lvl", 0.0))))
	var sustain_dur: float = maxf(0.0, float(spec.get("sustain_dur", base.get("sustain_dur", 0.0))))
	var release: float = maxf(0.0, float(spec.get("release", base.get("release", 0.08))))
	var flicker_hz: float = maxf(0.0, float(spec.get("flicker_hz", base.get("flicker_hz", 0.0))))
	var dedup_key: String = str(spec.get("dedup_key", ""))

	if dedup_key != "":
		for entry in _lights:
			if str(entry["dedup_key"]) == dedup_key:
				entry["pos_vs"] = pos_vs
				entry["intensity"] = intensity
				entry["radius"] = radius
				entry["color"] = color
				var a_e: float = float(entry["attack"])
				var d_e: float = float(entry["decay"])
				entry["age"] = a_e + d_e if float(entry["sustain_dur"]) > 0.0 else a_e
				return int(entry["id"])

	if _lights.size() >= MAX_POOL_ACTIVE:
		var evict_idx: int = 0
		var evict_tier: int = int(_lights[0]["priority_tier"])
		var evict_id: int = int(_lights[0]["id"])
		for i in range(1, _lights.size()):
			var ti: int = int(_lights[i]["priority_tier"])
			var idi: int = int(_lights[i]["id"])
			if ti < evict_tier or (ti == evict_tier and idi < evict_id):
				evict_idx = i
				evict_tier = ti
				evict_id = idi
		_lights.remove_at(evict_idx)
		_evicted_count += 1

	var id: int = _next_id
	_next_id += 1
	_lights.append({
		"id": id,
		"dedup_key": dedup_key,
		"pos_vs": pos_vs,
		"color": color,
		"radius": radius,
		"intensity": intensity,
		"priority_tier": priority_tier,
		"wants_hero_shadow": wants_hero,
		"attack": attack,
		"decay": decay,
		"sustain_lvl": sustain_lvl,
		"sustain_dur": sustain_dur,
		"release": release,
		"flicker_hz": flicker_hz,
		"phase": float(id * 1.6180339),
		"age": 0.0,
	})
	return id


func push_preset(preset_name: String, pos_vs: Vector3, overrides: Dictionary = {}) -> int:
	var spec: Dictionary = overrides.duplicate()
	spec["preset"] = preset_name
	spec["pos_vs"] = pos_vs
	return push_light(spec)


func clear() -> void:
	_lights.clear()
	_next_id = 1
	_active_total = 0
	_active_hero_shadow = 0
	_demoted_hero_count = 0
	_evicted_count = 0
	_fow_culled_count = 0
	_sleeping = false


func step_and_build(
	dt: float,
	cam_center_vs: Vector3,
	sim: RefCounted,
	fow: Object,
	icon_melt_u: float = 0.0
) -> Array[Dictionary]:
	var step_dt: float = maxf(0.0, dt)
	var write_idx: int = 0
	for i in range(_lights.size()):
		var entry: Dictionary = _lights[i]
		var new_age: float = float(entry["age"]) + step_dt
		var total_dur: float = (
			float(entry["attack"])
			+ float(entry["decay"])
			+ float(entry["sustain_dur"])
			+ float(entry["release"])
		)
		if new_age < total_dur:
			entry["age"] = new_age
			_lights[write_idx] = entry
			write_idx += 1
	_lights.resize(write_idx)

	if icon_melt_u >= 0.5:
		_sleeping = true
		_active_total = 0
		_active_hero_shadow = 0
		return []
	_sleeping = false

	var has_fow_q10: bool = sim != null and sim.has_method("is_world_visible_q10")
	var candidates: Array[Dictionary] = []
	for entry in _lights:
		var pos_vs: Vector3 = entry["pos_vs"]
		if has_fow_q10:
			var px_q10: int = int(round(pos_vs.x * float(Q10)))
			var py_q10: int = int(round(pos_vs.y * float(Q10)))
			if not bool(sim.call("is_world_visible_q10", 0, px_q10, py_q10)):
				_fow_culled_count += 1
				continue
		var env_val: float = evaluate_adsr(
			float(entry["age"]),
			float(entry["attack"]),
			float(entry["decay"]),
			float(entry["sustain_lvl"]),
			float(entry["sustain_dur"]),
			float(entry["release"]),
			float(entry["flicker_hz"]),
			float(entry["phase"])
		)
		var eff_i: float = float(entry["intensity"]) * env_val
		if eff_i <= 0.005:
			continue
		var dist_cam: float = Vector2(pos_vs.x - cam_center_vs.x, pos_vs.y - cam_center_vs.y).length()
		var prox: float = 1.0 / (1.0 + dist_cam / 160.0)
		var score: float = float(entry["priority_tier"]) * 10.0 + eff_i * 4.0 * prox
		candidates.append({
			"id": int(entry["id"]),
			"score": score,
			"pos_vs": pos_vs,
			"color": entry["color"],
			"radius": float(entry["radius"]),
			"eff_i": eff_i,
			"wants_hero_shadow": bool(entry["wants_hero_shadow"]),
		})

	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var sa: float = float(a["score"])
		var sb: float = float(b["score"])
		if sa != sb:
			return sa > sb
		return int(a["id"]) < int(b["id"])
	)

	var out: Array[Dictionary] = []
	var hero_used: int = 0
	for cand in candidates:
		if out.size() >= MAX_TOTAL_LIGHTS:
			_evicted_count += 1
			continue
		var is_hero: bool = false
		if bool(cand["wants_hero_shadow"]):
			if hero_used < MAX_HERO_SHADOW_LIGHTS:
				is_hero = true
				hero_used += 1
			else:
				_demoted_hero_count += 1
		var pos_vs: Vector3 = cand["pos_vs"]
		var clamped_r: float = clamp_radius_to_fow(pos_vs, float(cand["radius"]), fow)
		out.append({
			"pos_vs": pos_vs,
			"color": cand["color"],
			"intensity": float(cand["eff_i"]),
			"radius": clamped_r,
			"hero_shadow": is_hero,
		})

	_active_total = out.size()
	_active_hero_shadow = hero_used
	return out


func get_telemetry() -> Dictionary:
	return {
		"pool_size": _lights.size(),
		"active_total": _active_total,
		"active_hero_shadow": _active_hero_shadow,
		"demoted_hero_count": _demoted_hero_count,
		"evicted_count": _evicted_count,
		"fow_culled_count": _fow_culled_count,
		"sleeping": _sleeping,
	}
