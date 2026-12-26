@tool
class_name VoxelHandbackController
extends RefCounted

## VoxelStack Studio v1.0 — Godot 4.3+ Handback State Machine (Gate 4.2 & Gate G5)
##
## Implements exact parity with `runtime/voxel_gl_runtime.js` HandbackController:
## - States: IMPOSTOR (0) <-> RAY_MARCH (1) <-> HANDBACK_SLEW (2)
## - Hysteresis against suspension/spring oscillation:
##     Enter RAY_MARCH: max(|pitch|, |roll|) > 0.35°
##     Exit  RAY_MARCH: max(|pitch|, |roll|) < 0.15° AND |omega_tilt| < 2.0°/s sustained for >= 80 ms
## - Pure-Yaw Exemption: spinning rotors / radars / flat turrets NEVER trigger RAY_MARCH.
## - 0.15 s Yaw-Slew -> Hard Swap (zero Alpha-Blend ghosting, zero Depth-buffer corruption).
## - Tracks `chatter_count` (rapid IMPOSTOR <-> RAY_MARCH flips within 250 ms) for Gate G5!

const MODE_IMPOSTOR := 0
const MODE_RAY_MARCH := 1
const MODE_HANDBACK_SLEW := 2

const ENTER_TILT_RAD := deg_to_rad(0.35)
const EXIT_TILT_RAD := deg_to_rad(0.15)
const EXIT_OMEGA_RAD_S := deg_to_rad(2.0)
const SETTLE_HOLD_SEC := 0.080
const SLEW_DURATION_SEC := 0.150
const CHATTER_WINDOW_SEC := 0.250

var _states: Dictionary = {} # inst_key -> state dict
var enter_tilt_rad: float = deg_to_rad(8.0)
var exit_tilt_rad: float = deg_to_rad(7.2)
var total_chatter_events: int = 0
var _sim_time_sec: float = 0.0


static func wrap_angle_diff(target: float, current: float) -> float:
	var d: float = fmod(target - current + PI, TAU)
	if d < 0.0:
		d += TAU
	return d - PI


static func quat_from_zyx_vs(yaw: float, pitch: float, roll: float) -> Quaternion:
	# Canonical VoxelStack Z-up orientation: R_z(yaw) * pure-swing(pitch, roll)
	# Matches ChassisSpringODE identically with zero Z-twist on compound slopes.
	var q_yaw := Quaternion(Vector3(0.0, 0.0, 1.0), yaw)
	var mag: float = sqrt(pitch * pitch + roll * roll)
	if mag < 1e-7:
		return q_yaw
	var q_tilt := Quaternion(Vector3(pitch / mag, roll / mag, 0.0), mag)
	return (q_yaw * q_tilt).normalized()


func advance_clock(dt_sec: float) -> void:
	_sim_time_sec += maxf(0.0, dt_sec)


func step(
	inst_key: String,
	dt_sec: float,
	cam_turning: bool,
	world_yaw_rad: float,
	world_pitch_rad: float,
	world_roll_rad: float,
	cutaway_active: bool,
	restack_active: bool,
	cell_resident: bool,
	snapped_world_yaw_rad: float,
	override_quat_vs: Variant = null
) -> Dictionary:
	var dt: float = maxf(0.0001, dt_sec)
	var st: Dictionary
	if _states.has(inst_key):
		st = _states[inst_key]
		st["last_seen_t"] = _sim_time_sec
	else:
		st = {
			"mode": MODE_IMPOSTOR if cell_resident else MODE_RAY_MARCH,
			"prev_pitch": world_pitch_rad,
			"prev_roll": world_roll_rad,
			"settle_sec": 0.0,
			"slew_t": 0.0,
			"slew_start_yaw": world_yaw_rad,
			"last_mode_flip_t": -10.0,
			"last_seen_t": _sim_time_sec,
			"chatter_count": 0,
			"budget_defer_only": not cell_resident,
		}
		_states[inst_key] = st

	var tilt_mag: float = maxf(absf(world_pitch_rad), absf(world_roll_rad))
	var omega_tilt: float = maxf(
		absf(world_pitch_rad - float(st["prev_pitch"])),
		absf(world_roll_rad - float(st["prev_roll"]))
	) / dt
	st["prev_pitch"] = world_pitch_rad
	st["prev_roll"] = world_roll_rad

	var prev_mode: int = int(st["mode"])
	# Pure-Yaw Exemption: pure yaw rotation never forces RAY_MARCH unless tilt > enter_tilt_rad or camera turns!
	var real_ray_reason: bool = (
		cam_turning
		or cutaway_active
		or restack_active
		or (tilt_mag > enter_tilt_rad)
	)
	var must_ray_march: bool = real_ray_reason or (not cell_resident)

	var render_yaw: float = world_yaw_rad
	var render_pitch: float = world_pitch_rad
	var render_roll: float = world_roll_rad
	var ease_val: float = 0.0

	if must_ray_march:
		if real_ray_reason:
			st["budget_defer_only"] = false
		elif prev_mode != MODE_RAY_MARCH:
			st["budget_defer_only"] = true
		st["mode"] = MODE_RAY_MARCH
		st["settle_sec"] = 0.0
		st["slew_t"] = 0.0
		ease_val = 1.0
	elif int(st["mode"]) == MODE_RAY_MARCH:
		if bool(st.get("budget_defer_only", false)):
			# v1.4.0 Fix: Instant return to baked Impostor when RAY_MARCH was purely a flat budget miss (0 dwell, 0 slew, 0 chatter!)
			st["mode"] = MODE_IMPOSTOR
			st["budget_defer_only"] = false
			st["settle_sec"] = 0.0
			st["slew_t"] = 0.0
			render_yaw = snapped_world_yaw_rad
			render_pitch = 0.0
			render_roll = 0.0
			ease_val = 0.0
		else:
			if tilt_mag < exit_tilt_rad and omega_tilt < EXIT_OMEGA_RAD_S:
				st["settle_sec"] = float(st["settle_sec"]) + dt
				if float(st["settle_sec"]) >= SETTLE_HOLD_SEC:
					st["mode"] = MODE_HANDBACK_SLEW
					st["slew_t"] = 0.0
					st["slew_start_yaw"] = world_yaw_rad
			else:
				st["settle_sec"] = 0.0
			ease_val = 1.0
	elif int(st["mode"]) == MODE_HANDBACK_SLEW:
		st["budget_defer_only"] = false
		st["slew_t"] = float(st["slew_t"]) + dt
		var u: float = clampf(float(st["slew_t"]) / SLEW_DURATION_SEC, 0.0, 1.0)
		var smooth_u: float = u * u * (3.0 - 2.0 * u)
		var yaw_delta: float = wrap_angle_diff(snapped_world_yaw_rad, float(st["slew_start_yaw"]))
		render_yaw = float(st["slew_start_yaw"]) + yaw_delta * smooth_u
		render_pitch = world_pitch_rad * (1.0 - smooth_u)
		render_roll = world_roll_rad * (1.0 - smooth_u)
		ease_val = 1.0 - smooth_u
		if u >= 1.0:
			# 100% angle match -> Hard Swap to baked Impostor (zero ghosting!)
			st["mode"] = MODE_IMPOSTOR
			render_yaw = snapped_world_yaw_rad
			render_pitch = 0.0
			render_roll = 0.0
			ease_val = 0.0
	else:
		# IMPOSTOR steady state
		st["budget_defer_only"] = false
		render_yaw = snapped_world_yaw_rad
		render_pitch = 0.0
		render_roll = 0.0
		ease_val = 0.0

	# Track rapid oscillation chatter between IMPOSTOR <-> RAY_MARCH (Gate G5 metric; budget-miss fallback excluded)
	var cur_mode: int = int(st["mode"])
	if (not bool(st.get("budget_defer_only", false))) and cur_mode != prev_mode and ((prev_mode == MODE_IMPOSTOR and cur_mode == MODE_RAY_MARCH) or (prev_mode == MODE_HANDBACK_SLEW and cur_mode == MODE_RAY_MARCH)):
		if (_sim_time_sec - float(st["last_mode_flip_t"])) < CHATTER_WINDOW_SEC:
			st["chatter_count"] = int(st["chatter_count"]) + 1
			total_chatter_events += 1
		st["last_mode_flip_t"] = _sim_time_sec

	var render_quat: Quaternion
	if override_quat_vs != null and cur_mode == MODE_RAY_MARCH:
		render_quat = (override_quat_vs as Quaternion).normalized()
	else:
		render_quat = quat_from_zyx_vs(render_yaw, render_pitch, render_roll)

	return {
		"mode": cur_mode,
		"ease": ease_val,
		"render_yaw_rad": render_yaw,
		"render_quat_vs": render_quat,
	}


func get_mode(inst_key: String) -> int:
	return int(_states[inst_key]["mode"]) if _states.has(inst_key) else MODE_IMPOSTOR


func get_sim_time() -> float:
	return _sim_time_sec


func get_tracked_count() -> int:
	return _states.size()


## Evict destroyed or long-off-screen part states so `_states` stays O(active_parts) in long matches.
func prune_stale(max_idle_sec: float = 2.0) -> int:
	var to_erase: Array = []
	for k in _states.keys():
		var last_t: float = float((_states[k] as Dictionary).get("last_seen_t", _sim_time_sec))
		if (_sim_time_sec - last_t) > max_idle_sec:
			to_erase.append(k)
	for k in to_erase:
		_states.erase(k)
	return to_erase.size()


func erase_prefix(prefix: String) -> int:
	var to_erase: Array = []
	for k in _states.keys():
		if str(k).contains(prefix):
			to_erase.append(k)
	for k in to_erase:
		_states.erase(k)
	return to_erase.size()


func reset() -> void:
	_states.clear()
	total_chatter_events = 0
	_sim_time_sec = 0.0
