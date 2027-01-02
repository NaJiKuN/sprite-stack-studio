@tool
class_name SpriteStackMotion2D
extends RefCounted

## VoxelStack Studio v1.6.6 — Pure-Math Universal 2D Motion Library
##
## Headless, zero-SceneTree, zero-asset-path motion primitives for sprite-stacked 2D entities.
## Every class operates in VoxelStack's unified 2D `+X` forward, `+Y` right, `+Z` up frame:
##   fwd = Vector2(cos(yaw_rad), sin(yaw_rad))
##   rgt = Vector2(-fwd.y, fwd.x)
##
## MIT-Licensed Algorithm Attributions:
##   - Xerako/2DSecondOrderDynamics (t3ssel8r second-order spring dynamics & pole stability)
##   - loktar00/sprite-stack-animation (procedural stack motion & gait modulation)
##   - loktar00/sprite-stack-engine (sprite-stack heading/tilt basis conventions)
##   - n00begon/godot-2d-tank-tracks (differential track tread phase integration)
##   - vi4hu/godot-procedural-recoil (turret recoil impulse & settling)
##   - paperjack93/GodotNothkeBlur (smoothstep rotor blade blur alpha cross-fade)
##   - AryanRajMaurya/fighter-fly (coordinated banking roll & climb pitch)
##   - bzdghf/godot-spider (distance-triggered multi-leg procedural stepping & body counter-tilt)
##   - GDQuest/godot-visual-effects (squash/stretch volume preservation & anticipation staging)
##   - Clean 2D port of VoxelStack Studio's frozen ChassisSpringODE.gd
##     (exact closed-form 1D spring propagator & monotonic Lyapunov energy-envelope sleep).


class _Math:
	static func safe_f(v: float, fallback: float = 0.0) -> float:
		return v if is_finite(v) else fallback

	static func safe_v2(v: Vector2, fallback: Vector2 = Vector2.ZERO) -> Vector2:
		return Vector2(
			v.x if is_finite(v.x) else fallback.x,
			v.y if is_finite(v.y) else fallback.y
		)

	static func smoothstep(edge0: float, edge1: float, x: float) -> float:
		var sx: float = safe_f(x, 0.0)
		if edge1 <= edge0 + 1e-6:
			return 1.0 if sx >= edge1 else 0.0
		var t: float = clampf((sx - edge0) / (edge1 - edge0), 0.0, 1.0)
		return t * t * (3.0 - 2.0 * t)

	static func eval_height(height_fn: Callable, x: float, y: float, fallback: float = 0.0) -> float:
		if not height_fn.is_valid():
			return fallback
		var v: Variant = height_fn.call(x, y)
		if v is int or v is float:
			var fv: float = float(v)
			if is_finite(fv):
				return fv
		return fallback


## ---------------------------------------------------------------------------
## 1a. SecondOrderScalar — t3ssel8r Pole-Matched 2nd-Order Spring (1D)
## ---------------------------------------------------------------------------
class SecondOrderScalar extends RefCounted:
	const MAX_SUBSTEP: float = 0.02
	const MAX_DT: float = 0.25

	var f: float = 2.5
	var z: float = 0.65
	var r: float = 0.0

	var k1: float = 0.0
	var k2: float = 0.0
	var k3: float = 0.0

	var xp: float = 0.0
	var y: float = 0.0
	var yd: float = 0.0

	func _init(p_f: float = 2.5, p_z: float = 0.65, p_r: float = 0.0, initial: float = 0.0) -> void:
		set_params(p_f, p_z, p_r)
		reset(initial)

	func set_params(p_f: float, p_z: float, p_r: float) -> void:
		f = maxf(1e-4, _Math.safe_f(p_f, 2.5) if is_finite(p_f) else 2.5)
		z = maxf(0.0, _Math.safe_f(p_z, 0.65) if is_finite(p_z) else 0.65)
		r = _Math.safe_f(p_r, 0.0)
		var w: float = TAU * f
		k1 = z / (PI * f)
		k2 = 1.0 / (w * w)
		k3 = r * z / w

	func reset(val: float = 0.0) -> void:
		var sv: float = _Math.safe_f(val, 0.0)
		xp = sv
		y = sv
		yd = 0.0

	func step(target: float, dt: float, target_vel_opt: float = NAN) -> float:
		var safe_target: float = _Math.safe_f(target, xp)
		if not is_finite(y):
			y = safe_target
		if not is_finite(yd):
			yd = 0.0
		if not is_finite(xp):
			xp = safe_target

		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > MAX_DT:
			safe_dt = MAX_DT
		if safe_dt <= 1e-9:
			return y

		var xd: float = 0.0
		if is_finite(target_vel_opt):
			xd = target_vel_opt
		else:
			xd = (safe_target - xp) / safe_dt
		xp = safe_target

		var steps: int = maxi(1, int(ceil(safe_dt / MAX_SUBSTEP)))
		var h: float = safe_dt / float(steps)
		var k2_stable: float = maxf(k2, maxf(h * h * 0.5 + h * k1 * 0.5, h * k1))
		for _i in range(steps):
			y = y + h * yd
			yd = yd + h * (safe_target + k3 * xd - y - k1 * yd) / k2_stable
			if not is_finite(y) or not is_finite(yd):
				y = safe_target
				yd = 0.0
				break
		return y


## ---------------------------------------------------------------------------
## 1b. SecondOrderVec2 — t3ssel8r Pole-Matched 2nd-Order Spring (2D)
## ---------------------------------------------------------------------------
class SecondOrderVec2 extends RefCounted:
	const MAX_SUBSTEP: float = 0.02
	const MAX_DT: float = 0.25

	var f: float = 2.5
	var z: float = 0.65
	var r: float = 0.0

	var k1: float = 0.0
	var k2: float = 0.0
	var k3: float = 0.0

	var xp: Vector2 = Vector2.ZERO
	var y: Vector2 = Vector2.ZERO
	var yd: Vector2 = Vector2.ZERO

	func _init(p_f: float = 2.5, p_z: float = 0.65, p_r: float = 0.0, initial: Vector2 = Vector2.ZERO) -> void:
		set_params(p_f, p_z, p_r)
		reset(initial)

	func set_params(p_f: float, p_z: float, p_r: float) -> void:
		f = maxf(1e-4, _Math.safe_f(p_f, 2.5) if is_finite(p_f) else 2.5)
		z = maxf(0.0, _Math.safe_f(p_z, 0.65) if is_finite(p_z) else 0.65)
		r = _Math.safe_f(p_r, 0.0)
		var w: float = TAU * f
		k1 = z / (PI * f)
		k2 = 1.0 / (w * w)
		k3 = r * z / w

	func reset(val: Vector2 = Vector2.ZERO) -> void:
		var sv: Vector2 = _Math.safe_v2(val, Vector2.ZERO)
		xp = sv
		y = sv
		yd = Vector2.ZERO

	func step(target: Vector2, dt: float, target_vel_opt: Variant = null) -> Vector2:
		var safe_target: Vector2 = _Math.safe_v2(target, xp)
		if not is_finite(y.x) or not is_finite(y.y):
			y = safe_target
		if not is_finite(yd.x) or not is_finite(yd.y):
			yd = Vector2.ZERO
		if not is_finite(xp.x) or not is_finite(xp.y):
			xp = safe_target

		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > MAX_DT:
			safe_dt = MAX_DT
		if safe_dt <= 1e-9:
			return y

		var xd: Vector2
		if target_vel_opt is Vector2 and is_finite(target_vel_opt.x) and is_finite(target_vel_opt.y):
			xd = target_vel_opt
		else:
			xd = (safe_target - xp) / safe_dt
		xp = safe_target

		var steps: int = maxi(1, int(ceil(safe_dt / MAX_SUBSTEP)))
		var h: float = safe_dt / float(steps)
		var k2_stable: float = maxf(k2, maxf(h * h * 0.5 + h * k1 * 0.5, h * k1))
		for _i in range(steps):
			y = y + h * yd
			yd = yd + h * (safe_target + k3 * xd - y - k1 * yd) / k2_stable
			if not is_finite(y.x) or not is_finite(y.y) or not is_finite(yd.x) or not is_finite(yd.y):
				y = safe_target
				yd = Vector2.ZERO
				break
		return y


## ---------------------------------------------------------------------------
## 2. ChassisBody2D — Analytical 4-Corner Suspension (Unified +X Forward Basis)
## ---------------------------------------------------------------------------
class ChassisBody2D extends RefCounted:
	const SLEEP_ANGLE_RAD: float = deg_to_rad(0.08)

	var omega_n: float = 20.0
	var zeta: float = 0.65
	var track_half_w: float = 12.0
	var track_half_l: float = 16.0
	var stabilize_factor: float = 0.80
	var accel_pitch_gain: float = 0.14
	var max_accel_torque: float = 35.0
	var wheel_radius: float = 4.0
	var rumble_amp_px: float = 0.35
	var rumble_freq_hz: float = 14.0

	var pos_xy: Vector2 = Vector2.ZERO
	var hull_yaw_rad: float = 0.0
	var fwd_speed: float = 0.0
	var yaw_rate_rad: float = 0.0
	var ground_z: float = 0.0

	var pitch_rad: float = 0.0
	var roll_rad: float = 0.0
	var pitch_vel: float = 0.0
	var roll_vel: float = 0.0
	var target_pitch_rad: float = 0.0
	var target_roll_rad: float = 0.0
	var is_sleeping: bool = true

	var tread_phase_left: float = 0.0
	var tread_phase_right: float = 0.0
	var _rumble_time: float = 0.0

	func reset(start_pos_xy: Vector2 = Vector2.ZERO, start_yaw_rad: float = 0.0) -> void:
		pos_xy = _Math.safe_v2(start_pos_xy)
		hull_yaw_rad = _Math.safe_f(start_yaw_rad)
		fwd_speed = 0.0
		yaw_rate_rad = 0.0
		ground_z = 0.0
		pitch_rad = 0.0
		roll_rad = 0.0
		pitch_vel = 0.0
		roll_vel = 0.0
		target_pitch_rad = 0.0
		target_roll_rad = 0.0
		is_sleeping = true
		tread_phase_left = 0.0
		tread_phase_right = 0.0
		_rumble_time = 0.0

	static func _spring_envelope(x: float, v: float, wn: float, z: float) -> float:
		var sx: float = x if is_finite(x) else 0.0
		var sv: float = v if is_finite(v) else 0.0
		var wn_s: float = maxf(1e-4, wn if is_finite(wn) else 20.0)
		var z_s: float = maxf(0.0, z if is_finite(z) else 0.65)
		if z_s < 0.9999:
			var vn: float = sv / wn_s
			return sqrt(maxf(0.0, sx * sx + 2.0 * z_s * sx * vn + vn * vn))
		return maxf(absf(sx), absf(sv) / wn_s)

	## Exact closed-form propagator for x'' + 2*z*wn*x' + wn^2*x = 0 across all 3 damping regimes.
	static func _propagate_spring_1d(x0: float, v0: float, dt: float, wn: float, z: float) -> Vector2:
		var sx0: float = x0 if is_finite(x0) else 0.0
		var sv0: float = v0 if is_finite(v0) else 0.0
		if not is_finite(dt) or dt <= 0.0:
			return Vector2(sx0, sv0)
		var wn_s: float = maxf(1e-4, wn if is_finite(wn) else 20.0)
		var z_s: float = maxf(0.0, z if is_finite(z) else 0.65)
		if z_s < 0.9999:
			var alpha: float = z_s * wn_s
			var wd: float = wn_s * sqrt(maxf(1e-8, 1.0 - z_s * z_s))
			var e_dec: float = exp(-alpha * dt)
			var c: float = cos(wd * dt)
			var s: float = sin(wd * dt)
			var a: float = sx0
			var b: float = (sv0 + alpha * sx0) / wd
			var x1: float = e_dec * (a * c + b * s)
			var v1: float = e_dec * ((-alpha * a + wd * b) * c + (-alpha * b - wd * a) * s)
			return Vector2(x1 if is_finite(x1) else 0.0, v1 if is_finite(v1) else 0.0)
		elif absf(z_s - 1.0) <= 0.0001:
			var e_dec: float = exp(-wn_s * dt)
			var b: float = sv0 + wn_s * sx0
			var x1: float = e_dec * (sx0 + b * dt)
			var v1: float = e_dec * (sv0 - wn_s * b * dt)
			return Vector2(x1 if is_finite(x1) else 0.0, v1 if is_finite(v1) else 0.0)
		else:
			var beta: float = wn_s * sqrt(maxf(1e-8, z_s * z_s - 1.0))
			var r1: float = -z_s * wn_s + beta
			var r2: float = -z_s * wn_s - beta
			var c1: float = (sv0 - r2 * sx0) / (2.0 * beta)
			var c2: float = sx0 - c1
			var e1: float = exp(r1 * dt)
			var e2: float = exp(r2 * dt)
			var x1: float = c1 * e1 + c2 * e2
			var v1: float = c1 * r1 * e1 + c2 * r2 * e2
			return Vector2(x1 if is_finite(x1) else 0.0, v1 if is_finite(v1) else 0.0)

	func sample_ground_targets(height_fn: Callable) -> void:
		var safe_pos: Vector2 = _Math.safe_v2(pos_xy)
		var safe_yaw: float = _Math.safe_f(hull_yaw_rad)
		var tl: float = maxf(0.5, _Math.safe_f(track_half_l, 16.0))
		var tw: float = maxf(0.5, _Math.safe_f(track_half_w, 12.0))
		var fwd := Vector2(cos(safe_yaw), sin(safe_yaw))
		var rgt := Vector2(-fwd.y, fwd.x)

		var p_fl: Vector2 = safe_pos + fwd * tl - rgt * tw
		var p_fr: Vector2 = safe_pos + fwd * tl + rgt * tw
		var p_rl: Vector2 = safe_pos - fwd * tl - rgt * tw
		var p_rr: Vector2 = safe_pos - fwd * tl + rgt * tw

		var z_fl: float = _Math.eval_height(height_fn, p_fl.x, p_fl.y, ground_z)
		var z_fr: float = _Math.eval_height(height_fn, p_fr.x, p_fr.y, ground_z)
		var z_rl: float = _Math.eval_height(height_fn, p_rl.x, p_rl.y, ground_z)
		var z_rr: float = _Math.eval_height(height_fn, p_rr.x, p_rr.y, ground_z)

		ground_z = 0.25 * (z_fl + z_fr + z_rl + z_rr)
		var z_front: float = 0.5 * (z_fl + z_fr)
		var z_rear: float = 0.5 * (z_rl + z_rr)
		var z_left: float = 0.5 * (z_fl + z_rl)
		var z_right: float = 0.5 * (z_fr + z_rr)

		# +pitch = nose UP -> mast tilts -fwd; +roll = right track down -> mast tilts +rgt
		target_pitch_rad = atan2(z_front - z_rear, 2.0 * tl)
		target_roll_rad = atan2(z_left - z_right, 2.0 * tw)

	func apply_recoil_impulse(
		impulse_rad_s: float = 2.0,
		turret_rel_yaw_rad: float = 0.0,
		gun_elev_rad: float = 0.0
	) -> void:
		var imp: float = _Math.safe_f(impulse_rad_s, 0.0)
		var dyaw: float = _Math.safe_f(turret_rel_yaw_rad, 0.0)
		var el: float = _Math.safe_f(gun_elev_rad, 0.0)
		var c_el: float = cos(el)
		# Firing forward (0 deg) kicks nose UP (+pitch) -> mast leans backward (-fwd).
		# Firing broadside right (+90 deg) rolls left track down (-roll) -> mast leans left (-rgt).
		pitch_vel += imp * cos(dyaw) * c_el
		roll_vel += -imp * sin(dyaw) * c_el
		if (
			_spring_envelope(pitch_rad - target_pitch_rad, pitch_vel, omega_n, zeta) >= SLEEP_ANGLE_RAD
			or _spring_envelope(roll_rad - target_roll_rad, roll_vel, omega_n, zeta) >= SLEEP_ANGLE_RAD
		):
			is_sleeping = false

	func step(
		dt: float,
		height_fn: Callable = Callable(),
		longitudinal_accel: float = 0.0,
		fwd_speed_override: float = NAN,
		yaw_rate_override: float = NAN
	) -> Dictionary:
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		if is_finite(fwd_speed_override):
			fwd_speed = fwd_speed_override
		if is_finite(yaw_rate_override):
			yaw_rate_rad = yaw_rate_override
		var safe_yaw: float = _Math.safe_f(hull_yaw_rad)
		var safe_wn: float = maxf(1e-4, _Math.safe_f(omega_n, 20.0))
		var safe_z: float = maxf(0.0, _Math.safe_f(zeta, 0.65))
		var safe_accel: float = _Math.safe_f(longitudinal_accel, 0.0)
		var tw: float = maxf(0.5, _Math.safe_f(track_half_w, 12.0))
		var wr: float = maxf(0.5, _Math.safe_f(wheel_radius, 4.0))

		if height_fn.is_valid():
			sample_ground_targets(height_fn)

		var pitch_drive_torque: float = clampf(
			_Math.safe_f(accel_pitch_gain, 0.14) * safe_accel,
			-absf(_Math.safe_f(max_accel_torque, 35.0)),
			absf(_Math.safe_f(max_accel_torque, 35.0))
		)
		var wn2: float = maxf(1e-6, safe_wn * safe_wn)
		var eq_p: float = target_pitch_rad + pitch_drive_torque / wn2

		if not is_finite(pitch_rad):
			pitch_rad = target_pitch_rad
		if not is_finite(roll_rad):
			roll_rad = target_roll_rad
		if not is_finite(pitch_vel):
			pitch_vel = 0.0
		if not is_finite(roll_vel):
			roll_vel = 0.0

		var xp: float = pitch_rad - eq_p
		var xr: float = roll_rad - target_roll_rad
		if is_sleeping:
			if (
				absf(pitch_drive_torque) > 0.25
				or _spring_envelope(xp, pitch_vel, safe_wn, safe_z) >= SLEEP_ANGLE_RAD
				or _spring_envelope(xr, roll_vel, safe_wn, safe_z) >= SLEEP_ANGLE_RAD
			):
				is_sleeping = false

		if not is_sleeping and safe_dt > 0.0:
			var res_p: Vector2 = _propagate_spring_1d(xp, pitch_vel, safe_dt, safe_wn, safe_z)
			var res_r: Vector2 = _propagate_spring_1d(xr, roll_vel, safe_dt, safe_wn, safe_z)
			pitch_rad = eq_p + res_p.x
			pitch_vel = res_p.y
			roll_rad = target_roll_rad + res_r.x
			roll_vel = res_r.y

			if (
				absf(pitch_drive_torque) <= 0.25
				and _spring_envelope(pitch_rad - target_pitch_rad, pitch_vel, safe_wn, safe_z) < SLEEP_ANGLE_RAD
				and _spring_envelope(roll_rad - target_roll_rad, roll_vel, safe_wn, safe_z) < SLEEP_ANGLE_RAD
			):
				pitch_rad = target_pitch_rad
				roll_rad = target_roll_rad
				pitch_vel = 0.0
				roll_vel = 0.0
				is_sleeping = true

		# Differential 4-phase left/right tread lug integration
		var safe_fwd: float = _Math.safe_f(fwd_speed)
		var safe_yr: float = _Math.safe_f(yaw_rate_rad)
		if safe_dt > 0.0:
			# Unified +X fwd / +Y rgt basis: +yaw_rate turns RIGHT toward +rgt, so left track moves faster.
			tread_phase_left = fposmod(tread_phase_left + (safe_fwd + safe_yr * tw) * safe_dt / wr, 4.0)
			tread_phase_right = fposmod(tread_phase_right + (safe_fwd - safe_yr * tw) * safe_dt / wr, 4.0)

		var fwd := Vector2(cos(safe_yaw), sin(safe_yaw))
		var rgt := Vector2(-fwd.y, fwd.x)
		var tilt_world_xy: Vector2 = -fwd * sin(pitch_rad) + rgt * sin(roll_rad)

		# Output-only engine idle rumble (never perturbs ODE or Lyapunov sleep!)
		_rumble_time = fposmod(_rumble_time + safe_dt, 1000.0)
		var rf: float = maxf(0.0, _Math.safe_f(rumble_freq_hz, 14.0))
		var ra: float = maxf(0.0, _Math.safe_f(rumble_amp_px, 0.35))
		var r_phase: float = _rumble_time * rf * TAU
		var rumble_world_xy: Vector2 = (fwd * sin(r_phase * 0.5) * 0.35 + rgt * cos(r_phase)) * ra
		var rumble_squash_z: float = 1.0 + sin(r_phase) * minf(0.08, ra * 0.04)
		var gyro_turret_scale: float = 1.0 - clampf(_Math.safe_f(stabilize_factor, 0.80), 0.0, 1.0)

		return {
			"pitch_rad": pitch_rad,
			"roll_rad": roll_rad,
			"ground_z": ground_z,
			"is_sleeping": is_sleeping,
			"tilt_world_xy": tilt_world_xy,
			"rumble_world_xy": rumble_world_xy,
			"rumble_squash_z": rumble_squash_z,
			"tread_phase_left": tread_phase_left,
			"tread_phase_right": tread_phase_right,
			"gyro_turret_scale": gyro_turret_scale,
		}


## ---------------------------------------------------------------------------
## 3. TurretController2D — Unwrapped Continuous Radians (Zero +/-180 Whip)
## ---------------------------------------------------------------------------
class TurretController2D extends RefCounted:
	var max_slew_deg_s: float = 110.0
	var arc_limited: bool = false
	var arc_min_deg: float = -60.0
	var arc_max_deg: float = 60.0
	var settle_freq: float = 4.2
	var settle_damp: float = 0.58
	var settle_resp: float = 0.0

	var cmd_rel_yaw: float = 0.0
	var rel_yaw_rad: float = 0.0
	var world_yaw_rad: float = 0.0

	var _spring: SecondOrderScalar
	var _last_desired_rel: float = 0.0

	func _init() -> void:
		_spring = SecondOrderScalar.new(settle_freq, settle_damp, settle_resp, 0.0)

	func reset(new_rel_yaw_rad: float = 0.0, hull_yaw_rad: float = 0.0) -> void:
		var sr: float = _Math.safe_f(new_rel_yaw_rad)
		var sh: float = _Math.safe_f(hull_yaw_rad)
		cmd_rel_yaw = sr
		rel_yaw_rad = sr
		world_yaw_rad = sh + sr
		_last_desired_rel = sr
		_spring.set_params(settle_freq, settle_damp, settle_resp)
		_spring.reset(sr)

	func step(target_world_yaw_rad: float, hull_yaw_rad: float, dt: float) -> float:
		var safe_target: float = _Math.safe_f(target_world_yaw_rad)
		var safe_hull: float = _Math.safe_f(hull_yaw_rad)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25

		_spring.set_params(settle_freq, settle_damp, settle_resp)
		var raw_rel: float = wrapf(safe_target - safe_hull, -PI, PI)
		var delta: float
		if arc_limited:
			var arc_min_rad: float = deg_to_rad(minf(_Math.safe_f(arc_min_deg, -60.0), _Math.safe_f(arc_max_deg, 60.0)))
			var arc_max_rad: float = deg_to_rad(maxf(_Math.safe_f(arc_min_deg, -60.0), _Math.safe_f(arc_max_deg, 60.0)))
			var desired_rel: float = clampf(raw_rel, arc_min_rad, arc_max_rad)
			_last_desired_rel = desired_rel
			delta = desired_rel - cmd_rel_yaw
		else:
			_last_desired_rel = raw_rel
			delta = wrapf(raw_rel - cmd_rel_yaw, -PI, PI)

		var max_step: float = deg_to_rad(maxf(0.0, _Math.safe_f(max_slew_deg_s, 110.0))) * safe_dt
		cmd_rel_yaw += clampf(delta, -max_step, max_step)
		rel_yaw_rad = _spring.step(cmd_rel_yaw, safe_dt)
		world_yaw_rad = safe_hull + rel_yaw_rad
		return rel_yaw_rad

	func is_on_target(tol_deg: float = 2.5) -> bool:
		var tol_rad: float = deg_to_rad(maxf(0.0, _Math.safe_f(tol_deg, 2.5)))
		if arc_limited:
			return absf(_last_desired_rel - rel_yaw_rad) <= tol_rad
		return absf(wrapf(_last_desired_rel - rel_yaw_rad, -PI, PI)) <= tol_rad


## ---------------------------------------------------------------------------
## 4. DistanceGait2D — Zero-Slip Stride-Locked Bipedal/Infantry Gait
## ---------------------------------------------------------------------------
class DistanceGait2D extends RefCounted:
	var stride_vox: float = 18.0
	var ground_speed_vox_s: float = 18.0
	var stop_speed_eps: float = 0.5
	var bob_amp_px: float = 1.2
	var shoulder_twist_rad: float = 0.14

	var phase: float = 0.0
	var clip_time: float = 0.0
	var bob_px: float = 0.0
	var twist_rad: float = 0.0
	var moving: bool = false
	var speed_vox_s: float = 0.0

	func reset() -> void:
		phase = 0.0
		clip_time = 0.0
		bob_px = 0.0
		twist_rad = 0.0
		moving = false
		speed_vox_s = 0.0

	func step(
		dist_moved_vox: float,
		dt: float,
		clip_frame_count: int = 8,
		clip_fps: float = 12.0
	) -> Dictionary:
		var safe_dist: float = maxf(0.0, _Math.safe_f(dist_moved_vox, 0.0))
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var eff_stride: float = maxf(1e-3, _Math.safe_f(stride_vox, 18.0))
		var eff_ground: float = maxf(1e-3, _Math.safe_f(ground_speed_vox_s, 18.0))
		var eps: float = maxf(0.0, _Math.safe_f(stop_speed_eps, 0.5))

		speed_vox_s = (safe_dist / safe_dt) if safe_dt > 1e-6 else 0.0
		if safe_dist > 1e-4 and (safe_dt <= 1e-6 or speed_vox_s >= eps):
			moving = true
			phase = fposmod(phase + safe_dist / eff_stride, 1.0)
			var clip_dur: float = float(maxi(1, clip_frame_count)) / maxf(1e-3, _Math.safe_f(clip_fps, 12.0))
			clip_time = phase * clip_dur
			bob_px = absf(sin(phase * TAU)) * _Math.safe_f(bob_amp_px, 1.2)
			twist_rad = sin(phase * TAU) * _Math.safe_f(shoulder_twist_rad, 0.14)
		else:
			moving = false
			phase = 0.0
			clip_time = 0.0
			bob_px = 0.0
			twist_rad = 0.0

		return {
			"phase": phase,
			"clip_time": clip_time,
			"bob_px": bob_px,
			"twist_rad": twist_rad,
			"moving": moving,
			"speed_vox_s": speed_vox_s,
			"speed_ratio": speed_vox_s / eff_ground,
		}


## ---------------------------------------------------------------------------
## 5. ProceduralWalker2D — Distance-Triggered 2/4/6/8-Leg Inverse Gait
## ---------------------------------------------------------------------------
class ProceduralWalker2D extends RefCounted:
	var leg_count: int = 4
	var step_threshold: float = 6.0
	var step_duration: float = 0.18
	var lift_height: float = 5.0
	var tilt_gain: float = 0.08
	var stomp_squash_amp: float = 0.12
	var stomp_decay: float = 12.0

	var pitch_rad: float = 0.0
	var roll_rad: float = 0.0
	var stomp_offset: float = 0.0

	var _feet: Array[Dictionary] = []
	var _initialized: bool = false

	func _init(p_leg_count: int = 4, p_body_radius_x: float = 10.0, p_body_radius_y: float = 10.0) -> void:
		var clamped: int = clampi(p_leg_count, 2, 8)
		if clamped % 2 != 0:
			clamped = maxi(2, clamped - 1)
		leg_count = clamped
		var rx: float = maxf(2.0, _Math.safe_f(p_body_radius_x, 10.0))
		var ry: float = maxf(2.0, _Math.safe_f(p_body_radius_y, 10.0))
		_feet.clear()
		var pairs: int = int(leg_count / 2)
		for p in range(pairs):
			var frac: float = 0.0
			if pairs > 1:
				frac = lerpf(1.0, -1.0, float(p) / float(pairs - 1))
			var local_x: float = frac * rx
			# Left foot (side = -1)
			var g_left: int = p % 2
			# Right foot (side = +1) alternates opposite parity to left on each pair
			var g_right: int = (p + 1) % 2
			_feet.append({
				"idx": _feet.size(),
				"side": -1,
				"group": g_left,
				"local_rest": Vector2(local_x, -ry),
				"world_xy": Vector2.ZERO,
				"start_xy": Vector2.ZERO,
				"target_xy": Vector2.ZERO,
				"foot_z": 0.0,
				"stepping": false,
				"u": 0.0,
			})
			_feet.append({
				"idx": _feet.size(),
				"side": 1,
				"group": g_right,
				"local_rest": Vector2(local_x, ry),
				"world_xy": Vector2.ZERO,
				"start_xy": Vector2.ZERO,
				"target_xy": Vector2.ZERO,
				"foot_z": 0.0,
				"stepping": false,
				"u": 0.0,
			})

	func _rest_world(body_xy: Vector2, heading_rad: float, local_rest: Vector2) -> Vector2:
		var fwd := Vector2(cos(heading_rad), sin(heading_rad))
		var rgt := Vector2(-fwd.y, fwd.x)
		return body_xy + fwd * local_rest.x + rgt * local_rest.y

	func reset(body_xy: Vector2, heading_rad: float = 0.0, height_fn: Callable = Callable()) -> void:
		var safe_body: Vector2 = _Math.safe_v2(body_xy)
		var safe_h: float = _Math.safe_f(heading_rad)
		for i in range(_feet.size()):
			var rw: Vector2 = _rest_world(safe_body, safe_h, _feet[i]["local_rest"])
			_feet[i]["world_xy"] = rw
			_feet[i]["start_xy"] = rw
			_feet[i]["target_xy"] = rw
			_feet[i]["foot_z"] = _Math.eval_height(height_fn, rw.x, rw.y, 0.0)
			_feet[i]["stepping"] = false
			_feet[i]["u"] = 0.0
		pitch_rad = 0.0
		roll_rad = 0.0
		stomp_offset = 0.0
		_initialized = true

	func step(
		body_xy: Vector2,
		heading_rad: float,
		vel_xy: Vector2,
		dt: float,
		height_fn: Callable = Callable()
	) -> Dictionary:
		var safe_body: Vector2 = _Math.safe_v2(body_xy)
		var safe_h: float = _Math.safe_f(heading_rad)
		var safe_vel: Vector2 = _Math.safe_v2(vel_xy)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var eff_thresh: float = maxf(0.1, _Math.safe_f(step_threshold, 6.0))
		var eff_dur: float = maxf(0.02, _Math.safe_f(step_duration, 0.18))
		var eff_lift: float = maxf(0.0, _Math.safe_f(lift_height, 5.0))
		var max_swing: int = maxi(1, int(leg_count / 2))

		if not _initialized:
			reset(safe_body, safe_h, height_fn)

		var stomp_events: Array[Dictionary] = []
		var active_group: int = -1
		var swinging_count: int = 0

		# 1. Advance currently swinging feet
		for i in range(_feet.size()):
			if not _feet[i]["stepping"]:
				continue
			var u: float = minf(1.0, float(_feet[i]["u"]) + safe_dt / eff_dur)
			_feet[i]["u"] = u
			var base_xy: Vector2 = (_feet[i]["start_xy"] as Vector2).lerp(_feet[i]["target_xy"] as Vector2, u)
			var ground_h: float = _Math.eval_height(height_fn, base_xy.x, base_xy.y, 0.0)
			if u >= 1.0:
				var landing_xy: Vector2 = _feet[i]["target_xy"]
				var dist_stepped: float = (_feet[i]["start_xy"] as Vector2).distance_to(landing_xy)
				var strength: float = clampf(dist_stepped / eff_thresh, 0.25, 1.5)
				_feet[i]["world_xy"] = landing_xy
				_feet[i]["foot_z"] = _Math.eval_height(height_fn, landing_xy.x, landing_xy.y, 0.0)
				_feet[i]["stepping"] = false
				_feet[i]["u"] = 0.0
				stomp_offset = maxf(stomp_offset, maxf(0.0, _Math.safe_f(stomp_squash_amp, 0.12)) * strength)
				stomp_events.append({
					"foot_idx": i,
					"side": int(_feet[i]["side"]),
					"world_xy": landing_xy,
					"stomp_strength": strength,
				})
			else:
				_feet[i]["world_xy"] = base_xy
				_feet[i]["foot_z"] = ground_h + eff_lift * sin(u * PI)
				active_group = int(_feet[i]["group"])
				swinging_count += 1

		# 2. Distance-triggered lifting with strict <= N/2 mutual exclusion
		if swinging_count < max_swing:
			var candidates: Array[Dictionary] = []
			for i in range(_feet.size()):
				if _feet[i]["stepping"]:
					continue
				var g: int = int(_feet[i]["group"])
				if active_group != -1 and g != active_group:
					continue
				var rw: Vector2 = _rest_world(safe_body, safe_h, _feet[i]["local_rest"])
				var dist: float = (_feet[i]["world_xy"] as Vector2).distance_to(rw)
				if dist > eff_thresh:
					candidates.append({"idx": i, "dist": dist, "group": g, "rest": rw})
			candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["dist"]) > float(b["dist"]))
			for c in candidates:
				if swinging_count >= max_swing:
					break
				var g: int = int(c["group"])
				if active_group != -1 and g != active_group:
					continue
				var idx: int = int(c["idx"])
				var target_xy: Vector2 = (c["rest"] as Vector2) + safe_vel * (eff_dur * 0.5)
				_feet[idx]["start_xy"] = _feet[idx]["world_xy"]
				_feet[idx]["target_xy"] = target_xy
				_feet[idx]["stepping"] = true
				_feet[idx]["u"] = 0.0
				active_group = g
				swinging_count += 1

		# 3. Body counter-tilt away from lifted legs & decaying stomp squash
		var target_pitch: float = 0.0
		var target_roll: float = 0.0
		var tg: float = _Math.safe_f(tilt_gain, 0.08)
		for i in range(_feet.size()):
			if not _feet[i]["stepping"]:
				continue
			var lift_w: float = sin(float(_feet[i]["u"]) * PI)
			var lr: Vector2 = _feet[i]["local_rest"]
			# Counter-tilt away from lifted legs (lean onto planted support):
			# Front leg lifted (lr.x > 0) -> +pitch (mast leans -fwd)
			# Right leg lifted (lr.y > 0) -> -roll  (mast leans -rgt)
			if absf(lr.x) > 1e-3:
				target_pitch += signf(lr.x) * lift_w * tg
			if absf(lr.y) > 1e-3:
				target_roll += -signf(lr.y) * lift_w * tg

		var ease_k: float = 1.0 - exp(-14.0 * safe_dt)
		pitch_rad = lerpf(pitch_rad, target_pitch, ease_k)
		roll_rad = lerpf(roll_rad, target_roll, ease_k)
		stomp_offset *= exp(-maxf(0.1, _Math.safe_f(stomp_decay, 12.0)) * safe_dt)

		var out_feet: Array[Dictionary] = []
		for f_dict in _feet:
			out_feet.append({
				"idx": int(f_dict["idx"]),
				"side": int(f_dict["side"]),
				"group": int(f_dict["group"]),
				"world_xy": f_dict["world_xy"],
				"foot_z": float(f_dict["foot_z"]),
				"stepping": bool(f_dict["stepping"]),
				"u": float(f_dict["u"]),
			})

		return {
			"feet": out_feet,
			"swinging_count": swinging_count,
			"active_group": active_group,
			"stomp_events": stomp_events,
			"stomp_squash_z": maxf(0.5, 1.0 - stomp_offset),
			"pitch_rad": pitch_rad,
			"roll_rad": roll_rad,
		}


## ---------------------------------------------------------------------------
## 6. FixedWingBody2D — Coordinated Bank & Climb Attitude + Kinematics Audit
## ---------------------------------------------------------------------------
class FixedWingBody2D extends RefCounted:
	var gravity_vox: float = 180.0
	var max_bank_rad: float = 0.95
	var max_pitch_rad: float = 0.65
	var tilt_ease_rate: float = 8.0
	var climb_pitch_gain: float = 1.0

	var roll_rad: float = 0.0
	var pitch_rad: float = 0.0
	var speed: float = 0.0
	var heading_rad: float = 0.0

	func reset() -> void:
		roll_rad = 0.0
		pitch_rad = 0.0
		speed = 0.0
		heading_rad = 0.0

	func step(
		vel_xy: Vector2,
		yaw_rate_rad: float,
		climb_rate_vox_s: float,
		dt: float
	) -> Dictionary:
		var safe_vel: Vector2 = _Math.safe_v2(vel_xy)
		var safe_yr: float = _Math.safe_f(yaw_rate_rad)
		var safe_climb: float = _Math.safe_f(climb_rate_vox_s)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var g: float = maxf(1.0, _Math.safe_f(gravity_vox, 180.0))
		var mb: float = maxf(0.0, _Math.safe_f(max_bank_rad, 0.95))
		var mp: float = maxf(0.0, _Math.safe_f(max_pitch_rad, 0.65))

		speed = safe_vel.length()
		if speed > 1e-4:
			heading_rad = safe_vel.angle()

		# Unified +X fwd / +Y rgt basis: +yaw_rate turns RIGHT -> bank into +rgt (+roll_rad).
		var target_roll: float = clampf(atan2(speed * safe_yr, g), -mb, mb)
		var target_pitch: float = clampf(
			atan2(safe_climb * _Math.safe_f(climb_pitch_gain, 1.0), maxf(1.0, speed)),
			-mp,
			mp
		)
		var k: float = 1.0 - exp(-maxf(0.1, _Math.safe_f(tilt_ease_rate, 8.0)) * safe_dt)
		roll_rad = lerpf(roll_rad, target_roll, k)
		pitch_rad = lerpf(pitch_rad, target_pitch, k)

		return {
			"roll_rad": roll_rad,
			"pitch_rad": pitch_rad,
			"target_roll_rad": target_roll,
			"target_pitch_rad": target_pitch,
			"speed": speed,
			"heading_rad": heading_rad,
		}

	static func audit_kinematics(
		samples: Array,
		p_max_bank_rad: float = 0.95,
		p_max_speed: float = 250.0
	) -> Dictionary:
		var nan_count: int = 0
		var bank_violations: int = 0
		var speed_violations: int = 0
		var max_seen_speed: float = 0.0
		var max_seen_bank: float = 0.0
		var max_seen_pitch: float = 0.0
		var issues: Array[String] = []

		for i in range(samples.size()):
			var s_var: Variant = samples[i]
			if not (s_var is Dictionary):
				continue
			var s: Dictionary = s_var
			var spd: float = 0.0
			if s.has("speed"):
				spd = float(s["speed"])
			elif s.has("vel_xy") and s["vel_xy"] is Vector2:
				spd = (s["vel_xy"] as Vector2).length()
			var rb: float = float(s.get("roll_rad", 0.0))
			var pb: float = float(s.get("pitch_rad", 0.0))
			if not is_finite(spd) or not is_finite(rb) or not is_finite(pb):
				nan_count += 1
				issues.append("sample %d has non-finite value" % i)
				continue
			max_seen_speed = maxf(max_seen_speed, spd)
			max_seen_bank = maxf(max_seen_bank, absf(rb))
			max_seen_pitch = maxf(max_seen_pitch, absf(pb))
			if absf(rb) > p_max_bank_rad + 1e-4:
				bank_violations += 1
				issues.append("sample %d bank %.3f > %.3f" % [i, absf(rb), p_max_bank_rad])
			if spd > p_max_speed + 1e-4:
				speed_violations += 1
				issues.append("sample %d speed %.2f > %.2f" % [i, spd, p_max_speed])

		return {
			"ok": nan_count == 0 and bank_violations == 0 and speed_violations == 0,
			"sample_count": samples.size(),
			"nan_count": nan_count,
			"bank_violations": bank_violations,
			"speed_violations": speed_violations,
			"max_seen_speed": max_seen_speed,
			"max_seen_bank_rad": max_seen_bank,
			"max_seen_pitch_rad": max_seen_pitch,
			"issues": issues,
		}


## ---------------------------------------------------------------------------
## 7. RotorBlurState — Smooth RPM & Nothke Blade Blur Cross-Fade
## ---------------------------------------------------------------------------
class RotorBlurState extends RefCounted:
	var spin_up_rate: float = 1.2
	var spin_down_rate: float = 0.55
	var max_omega_rad_s: float = 42.0
	var blur_start_rpm: float = 0.30
	var blur_full_rpm: float = 0.80

	var rpm_norm: float = 0.0
	var angle_rad: float = 0.0
	var blur_alpha: float = 0.0
	var solid_blade_alpha: float = 1.0

	func reset(initial_rpm_norm: float = 0.0) -> void:
		rpm_norm = clampf(_Math.safe_f(initial_rpm_norm, 0.0), 0.0, 1.0)
		angle_rad = 0.0
		blur_alpha = _Math.smoothstep(blur_start_rpm, blur_full_rpm, rpm_norm)
		solid_blade_alpha = 1.0 - blur_alpha * 0.85

	func step(target_rpm_norm: float, dt: float) -> Dictionary:
		var tgt: float = clampf(_Math.safe_f(target_rpm_norm, 0.0), 0.0, 1.0)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var rate: float = maxf(0.0, _Math.safe_f(spin_up_rate if tgt >= rpm_norm else spin_down_rate, 1.0))
		rpm_norm = move_toward(rpm_norm, tgt, rate * safe_dt)
		angle_rad = fposmod(angle_rad + rpm_norm * _Math.safe_f(max_omega_rad_s, 42.0) * safe_dt, TAU)
		blur_alpha = _Math.smoothstep(blur_start_rpm, blur_full_rpm, rpm_norm)
		solid_blade_alpha = 1.0 - blur_alpha * 0.85
		return {
			"rpm_norm": rpm_norm,
			"angle_rad": angle_rad,
			"blur_alpha": blur_alpha,
			"solid_blade_alpha": solid_blade_alpha,
		}


## ---------------------------------------------------------------------------
## 8. HoverFloat2D — Dual-Harmonic Hover Oscillation + Turn Bank + Accel Pitch
## ---------------------------------------------------------------------------
class HoverFloat2D extends RefCounted:
	var amp1_vox: float = 1.6
	var freq1_hz: float = 0.75
	var amp2_vox: float = 0.55
	var freq2_hz: float = 1.45
	var turn_bank_gain: float = 0.06
	var accel_pitch_gain: float = 0.008
	var max_tilt_rad: float = 0.45
	var tilt_ease_rate: float = 7.0

	var time_sec: float = 0.0
	var alt_offset_vox: float = 0.0
	var roll_rad: float = 0.0
	var pitch_rad: float = 0.0

	func reset() -> void:
		time_sec = 0.0
		alt_offset_vox = 0.0
		roll_rad = 0.0
		pitch_rad = 0.0

	func step(
		dt: float,
		speed_vox_s: float = 0.0,
		yaw_rate_rad: float = 0.0,
		longitudinal_accel: float = 0.0
	) -> Dictionary:
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var safe_spd: float = _Math.safe_f(speed_vox_s)
		var safe_yr: float = _Math.safe_f(yaw_rate_rad)
		var safe_acc: float = _Math.safe_f(longitudinal_accel)
		var mt: float = maxf(0.0, _Math.safe_f(max_tilt_rad, 0.45))

		time_sec = fposmod(time_sec + safe_dt, 10000.0)
		alt_offset_vox = (
			sin(time_sec * _Math.safe_f(freq1_hz, 0.75) * TAU) * _Math.safe_f(amp1_vox, 1.6)
			+ sin(time_sec * _Math.safe_f(freq2_hz, 1.45) * TAU + 1.3) * _Math.safe_f(amp2_vox, 0.55)
		)
		# Unified +X fwd / +Y rgt basis: +yaw_rate turns RIGHT -> bank into +rgt (+roll_rad).
		var target_roll: float = clampf(safe_yr * (1.0 + absf(safe_spd) * 0.02) * _Math.safe_f(turn_bank_gain, 0.06), -mt, mt)
		var target_pitch: float = clampf(safe_acc * _Math.safe_f(accel_pitch_gain, 0.008), -mt, mt)
		var k: float = 1.0 - exp(-maxf(0.1, _Math.safe_f(tilt_ease_rate, 7.0)) * safe_dt)
		roll_rad = lerpf(roll_rad, target_roll, k)
		pitch_rad = lerpf(pitch_rad, target_pitch, k)

		return {
			"alt_offset_vox": alt_offset_vox,
			"roll_rad": roll_rad,
			"pitch_rad": pitch_rad,
			"time_sec": time_sec,
		}


## ---------------------------------------------------------------------------
## 9. ChainBody2D — Dual Topology (Trailing Follow-Leader & PBD Verlet Tether)
## ---------------------------------------------------------------------------
class ChainBody2D extends RefCounted:
	const TOPOLOGY_TRAILING: int = 0
	const TOPOLOGY_TETHERED: int = 1

	var topology: int = TOPOLOGY_TRAILING
	var segment_lengths: Array[float] = []
	var max_turn_rad: float = 0.85
	var constraint_iters: int = 3
	var damping: float = 0.96
	var pin_tail: bool = false
	var tail_pos_xy: Vector2 = Vector2.ZERO

	var positions: Array[Vector2] = []
	var prev_positions: Array[Vector2] = []
	var yaws: Array[float] = []
	var _initialized: bool = false

	func _init(p_segment_lengths: Array = [], p_topology: int = TOPOLOGY_TRAILING) -> void:
		topology = p_topology
		segment_lengths.clear()
		if p_segment_lengths.is_empty():
			segment_lengths.append_array([10.0, 10.0, 10.0])
		else:
			for v in p_segment_lengths:
				segment_lengths.append(maxf(0.5, _Math.safe_f(float(v), 10.0)))
		reset(Vector2.ZERO, 0.0)

	func reset(head_xy: Vector2, head_yaw_rad: float = 0.0) -> void:
		var sh: Vector2 = _Math.safe_v2(head_xy)
		var sy: float = _Math.safe_f(head_yaw_rad)
		var fwd := Vector2(cos(sy), sin(sy))
		var node_count: int = segment_lengths.size() + 1
		positions.resize(node_count)
		prev_positions.resize(node_count)
		yaws.resize(node_count)
		positions[0] = sh
		prev_positions[0] = sh
		yaws[0] = sy
		if topology == TOPOLOGY_TETHERED and pin_tail and node_count > 1:
			var st: Vector2 = _Math.safe_v2(tail_pos_xy)
			for i in range(1, node_count):
				var t: float = float(i) / float(node_count - 1)
				positions[i] = sh.lerp(st, t)
				prev_positions[i] = positions[i]
				yaws[i] = (positions[i - 1] - positions[i]).angle() if (positions[i - 1] - positions[i]).length_squared() > 1e-8 else sy
		else:
			var cur: Vector2 = sh
			for i in range(1, node_count):
				cur = cur - fwd * maxf(0.5, segment_lengths[i - 1])
				positions[i] = cur
				prev_positions[i] = cur
				yaws[i] = sy
		_initialized = true

	func step(
		head_xy: Vector2,
		head_yaw_rad: float,
		dt: float,
		air_force_xy: Vector2 = Vector2.ZERO
	) -> Array[Dictionary]:
		var sh: Vector2 = _Math.safe_v2(head_xy)
		var sy: float = _Math.safe_f(head_yaw_rad)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var safe_air: Vector2 = _Math.safe_v2(air_force_xy)
		var node_count: int = segment_lengths.size() + 1
		if not _initialized or positions.size() != node_count:
			reset(sh, sy)

		if topology == TOPOLOGY_TRAILING:
			var eff_max_turn: float = clampf(_Math.safe_f(max_turn_rad, 0.85), 0.05, PI * 0.92)
			positions[0] = sh
			prev_positions[0] = sh
			yaws[0] = sy
			for i in range(1, node_count):
				var seg_len: float = maxf(0.5, segment_lengths[i - 1])
				var prev_dir := Vector2(cos(yaws[i - 1]), sin(yaws[i - 1]))
				var to_anchor: Vector2 = positions[i - 1] - positions[i]
				var seg_dir: Vector2
				if to_anchor.length_squared() < 1e-8:
					seg_dir = prev_dir
				else:
					seg_dir = to_anchor.normalized()
					if seg_dir.dot(prev_dir) < -0.95:
						# Deterministic perpendicular tie-breaker prevents 180-deg reverse snap
						var perp := Vector2(-prev_dir.y, prev_dir.x)
						var side: float = 1.0 if seg_dir.dot(perp) >= 0.0 else -1.0
						seg_dir = (prev_dir * cos(eff_max_turn) + perp * side * sin(eff_max_turn)).normalized()
					else:
						var ang_diff: float = wrapf(seg_dir.angle() - prev_dir.angle(), -PI, PI)
						if absf(ang_diff) > eff_max_turn:
							var clamped_ang: float = prev_dir.angle() + clampf(ang_diff, -eff_max_turn, eff_max_turn)
							seg_dir = Vector2(cos(clamped_ang), sin(clamped_ang))
				positions[i] = positions[i - 1] - seg_dir * seg_len
				prev_positions[i] = positions[i]
				yaws[i] = seg_dir.angle()
		else:
			# PBD Verlet tethered chain
			var damp: float = clampf(_Math.safe_f(damping, 0.96), 0.0, 1.0)
			var dt2: float = safe_dt * safe_dt
			var last_idx: int = node_count - 1
			var st: Vector2 = _Math.safe_v2(tail_pos_xy)

			positions[0] = sh
			prev_positions[0] = sh
			if pin_tail and last_idx >= 1:
				positions[last_idx] = st
				prev_positions[last_idx] = st
			if safe_dt > 0.0:
				for i in range(1, node_count):
					if pin_tail and i == last_idx:
						continue
					var vel: Vector2 = (positions[i] - prev_positions[i]) * damp
					prev_positions[i] = positions[i]
					positions[i] = positions[i] + vel + safe_air * dt2

				var iters: int = clampi(constraint_iters, 1, 8)
				var fallback_back := Vector2(-cos(sy), -sin(sy))
				for _it in range(iters):
					positions[0] = sh
					if pin_tail and last_idx >= 1:
						positions[last_idx] = st
					for i in range(1, node_count):
						var seg_len: float = maxf(0.5, segment_lengths[i - 1])
						var a_fixed: bool = (i - 1 == 0)
						var b_fixed: bool = (pin_tail and i == last_idx)
						var delta: Vector2 = positions[i] - positions[i - 1]
						var dist: float = delta.length()
						if dist < 1e-6:
							delta = fallback_back
							dist = 1.0
						var diff: float = (dist - seg_len) / dist
						if a_fixed and b_fixed:
							continue
						elif a_fixed:
							positions[i] -= delta * diff
						elif b_fixed:
							positions[i - 1] += delta * diff
						else:
							positions[i - 1] += delta * (diff * 0.5)
							positions[i] -= delta * (diff * 0.5)
				positions[0] = sh
				if pin_tail and last_idx >= 1:
					positions[last_idx] = st
			yaws[0] = sy
			for i in range(1, node_count):
				var v_seg: Vector2 = positions[i - 1] - positions[i]
				yaws[i] = v_seg.angle() if v_seg.length_squared() > 1e-8 else yaws[i - 1]

		var out: Array[Dictionary] = []
		for i in range(node_count):
			if not is_finite(positions[i].x) or not is_finite(positions[i].y):
				positions[i] = sh
			if not is_finite(yaws[i]):
				yaws[i] = sy
			out.append({"pos_xy": positions[i], "yaw_rad": yaws[i]})
		return out


## ---------------------------------------------------------------------------
## 10. BallisticHopBody2D — Jump / Dash / Drop-Pod / Debris Tumble & Bounce
## ---------------------------------------------------------------------------
class BallisticHopBody2D extends RefCounted:
	var gravity_vox_s2: float = 160.0
	var restitution: float = 0.45
	var bounce_friction: float = 0.72
	var angular_damping: float = 0.70
	var min_bounce_vel_z: float = 12.0
	var ground_drag: float = 8.0
	var anticipation_duration: float = 0.08
	var anticipation_squash_z: float = 0.78
	var stretch_vel_gain: float = 0.0045
	var max_stretch_z: float = 1.38
	var landing_squash_z: float = 0.72
	var squash_recover_rate: float = 12.0

	var pos_xy: Vector2 = Vector2.ZERO
	var vel_xy: Vector2 = Vector2.ZERO
	var alt_vox: float = 0.0
	var vel_z: float = 0.0
	var yaw_rad: float = 0.0
	var angular_vel: float = 0.0
	var squash_z: float = 1.0
	var airborne: bool = false
	var ground_z: float = 0.0

	var _anticipation_timer: float = 0.0
	var _pending_vel_xy: Vector2 = Vector2.ZERO
	var _pending_vel_z: float = 0.0
	var _pending_ang_vel: float = 0.0

	func reset(
		start_xy: Vector2 = Vector2.ZERO,
		start_alt: float = 0.0,
		start_yaw: float = 0.0
	) -> void:
		pos_xy = _Math.safe_v2(start_xy)
		vel_xy = Vector2.ZERO
		alt_vox = _Math.safe_f(start_alt)
		vel_z = 0.0
		yaw_rad = _Math.safe_f(start_yaw)
		angular_vel = 0.0
		squash_z = 1.0
		airborne = false
		ground_z = alt_vox
		_anticipation_timer = 0.0
		_pending_vel_xy = Vector2.ZERO
		_pending_vel_z = 0.0
		_pending_ang_vel = 0.0

	func launch(
		init_vel_xy: Vector2,
		init_vel_z: float,
		init_angular_vel: float = 0.0,
		use_anticipation: bool = false
	) -> void:
		var sv_xy: Vector2 = _Math.safe_v2(init_vel_xy)
		var sv_z: float = _Math.safe_f(init_vel_z)
		var s_ang: float = _Math.safe_f(init_angular_vel)
		if use_anticipation and _Math.safe_f(anticipation_duration, 0.0) > 1e-4:
			_anticipation_timer = _Math.safe_f(anticipation_duration, 0.08)
			_pending_vel_xy = sv_xy
			_pending_vel_z = sv_z
			_pending_ang_vel = s_ang
			squash_z = clampf(_Math.safe_f(anticipation_squash_z, 0.78), 0.25, 1.0)
		else:
			_anticipation_timer = 0.0
			vel_xy = sv_xy
			vel_z = sv_z
			angular_vel = s_ang
			airborne = true
			squash_z = clampf(1.0 + maxf(0.0, absf(sv_z)) * _Math.safe_f(stretch_vel_gain, 0.0045), 1.0, maxf(1.0, _Math.safe_f(max_stretch_z, 1.38)))

	func step(dt: float, height_fn: Callable = Callable()) -> Dictionary:
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var g: float = maxf(0.0, _Math.safe_f(gravity_vox_s2, 160.0))
		var rest: float = clampf(_Math.safe_f(restitution, 0.45), 0.0, 0.99)
		var bf: float = clampf(_Math.safe_f(bounce_friction, 0.72), 0.0, 1.0)
		var ad: float = clampf(_Math.safe_f(angular_damping, 0.70), 0.0, 1.0)
		var rec_k: float = 1.0 - exp(-maxf(0.1, _Math.safe_f(squash_recover_rate, 12.0)) * safe_dt)

		var landed: bool = false
		var bounce_speed: float = 0.0

		if _anticipation_timer > 0.0:
			_anticipation_timer -= safe_dt
			squash_z = lerpf(squash_z, clampf(_Math.safe_f(anticipation_squash_z, 0.78), 0.25, 1.0), rec_k)
			if _anticipation_timer <= 0.0:
				_anticipation_timer = 0.0
				vel_xy = _pending_vel_xy
				vel_z = _pending_vel_z
				angular_vel = _pending_ang_vel
				airborne = true
				squash_z = clampf(1.0 + absf(vel_z) * _Math.safe_f(stretch_vel_gain, 0.0045), 1.0, maxf(1.0, _Math.safe_f(max_stretch_z, 1.38)))
		else:
			pos_xy += vel_xy * safe_dt
			yaw_rad = wrapf(yaw_rad + angular_vel * safe_dt, -PI, PI)
			if height_fn.is_valid():
				ground_z = _Math.eval_height(height_fn, pos_xy.x, pos_xy.y, ground_z)

			if airborne or alt_vox > ground_z + 1e-4 or vel_z > 0.0:
				airborne = true
				vel_z -= g * safe_dt
				alt_vox += vel_z * safe_dt
				var target_sq: float = clampf(1.0 + absf(vel_z) * _Math.safe_f(stretch_vel_gain, 0.0045), 1.0, maxf(1.0, _Math.safe_f(max_stretch_z, 1.38)))
				squash_z = lerpf(squash_z, target_sq, rec_k)

				if alt_vox <= ground_z and vel_z < 0.0:
					alt_vox = ground_z
					bounce_speed = absf(vel_z)
					landed = true
					squash_z = clampf(_Math.safe_f(landing_squash_z, 0.72), 0.25, 1.0)
					if bounce_speed * rest >= maxf(0.0, _Math.safe_f(min_bounce_vel_z, 12.0)):
						vel_z = bounce_speed * rest
						vel_xy *= bf
						angular_vel *= ad
						airborne = true
					else:
						vel_z = 0.0
						vel_xy *= bf
						angular_vel *= 0.25
						airborne = false
			else:
				alt_vox = ground_z
				var drag_k: float = exp(-maxf(0.0, _Math.safe_f(ground_drag, 8.0)) * safe_dt)
				vel_xy *= drag_k
				angular_vel *= drag_k
				squash_z = lerpf(squash_z, 1.0, rec_k)

		squash_z = clampf(_Math.safe_f(squash_z, 1.0), 0.25, 2.5)
		var xy_scale: float = 1.0 / sqrt(maxf(0.25, squash_z))
		return {
			"pos_xy": pos_xy,
			"vel_xy": vel_xy,
			"alt_vox": alt_vox,
			"vel_z": vel_z,
			"yaw_rad": yaw_rad,
			"angular_vel": angular_vel,
			"squash_z": squash_z,
			"xy_scale": xy_scale,
			"airborne": airborne,
			"landed": landed,
			"bounce_speed": bounce_speed,
		}


## ---------------------------------------------------------------------------
## 11a. SignalBeacon2D — Periodic / Scan-Pause-Lock Pulse Scheduler
## ---------------------------------------------------------------------------
class SignalBeacon2D extends RefCounted:
	var interval_sec: float = 2.0
	var sweep_deg: float = 360.0
	var pause_sec: float = 0.5
	var burst_count: int = 1
	var burst_gap_sec: float = 0.15
	var blink_duty: float = 0.25

	var timer: float = 0.0
	var yaw_rad: float = 0.0
	var blink_on: bool = false

	var _total_time: float = 0.0
	var _in_pause: bool = false
	var _burst_remaining: int = 0
	var _burst_timer: float = 0.0
	var _burst_idx: int = 0
	var _sweep_dir: float = 1.0

	func reset() -> void:
		timer = 0.0
		yaw_rad = 0.0
		blink_on = false
		_total_time = 0.0
		_in_pause = false
		_burst_remaining = 0
		_burst_timer = 0.0
		_burst_idx = 0
		_sweep_dir = 1.0

	func step(dt: float) -> Dictionary:
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var eff_interval: float = maxf(0.05, _Math.safe_f(interval_sec, 2.0))
		var eff_pause: float = maxf(0.0, _Math.safe_f(pause_sec, 0.5))
		var eff_sweep: float = maxf(0.0, _Math.safe_f(sweep_deg, 360.0))
		var eff_burst: int = maxi(1, burst_count)
		var eff_gap: float = maxf(0.01, _Math.safe_f(burst_gap_sec, 0.15))
		var eff_duty: float = clampf(_Math.safe_f(blink_duty, 0.25), 0.01, 0.99)

		_total_time += safe_dt
		timer += safe_dt
		var pulses: Array[Dictionary] = []

		if _in_pause:
			if _burst_remaining > 0:
				_burst_timer -= safe_dt
				if _burst_timer <= 0.0:
					pulses.append({"idx": _burst_idx, "yaw_rad": yaw_rad, "time_sec": _total_time})
					_burst_idx += 1
					_burst_remaining -= 1
					_burst_timer += eff_gap
			if timer >= eff_pause:
				timer = 0.0
				_in_pause = false
				_burst_remaining = 0
				if eff_sweep < 359.5:
					_sweep_dir = -_sweep_dir
		else:
			var frac: float = clampf(timer / eff_interval, 0.0, 1.0)
			if eff_sweep >= 359.5:
				yaw_rad = fposmod(yaw_rad + (TAU / eff_interval) * safe_dt, TAU)
			else:
				var half_rad: float = deg_to_rad(eff_sweep * 0.5)
				yaw_rad = lerpf(-half_rad, half_rad, frac if _sweep_dir > 0.0 else (1.0 - frac))
			if timer >= eff_interval:
				timer = 0.0
				_in_pause = true
				_burst_idx = 0
				pulses.append({"idx": _burst_idx, "yaw_rad": yaw_rad, "time_sec": _total_time})
				_burst_idx += 1
				_burst_remaining = eff_burst - 1
				_burst_timer = eff_gap

		var cycle_dur: float = eff_interval + eff_pause
		var cycle_phase: float = fposmod(_total_time, cycle_dur) / cycle_dur
		blink_on = cycle_phase < eff_duty

		return {
			"pulses": pulses,
			"blink_on": blink_on,
			"yaw_rad": yaw_rad,
			"in_pause": _in_pause,
			"phase": clampf(timer / eff_interval, 0.0, 1.0) if not _in_pause else 1.0,
		}


## ---------------------------------------------------------------------------
## 11b. OrganicWave2D — Volume-Preserving Squash + Speed-Driven S-Wave
## ---------------------------------------------------------------------------
class OrganicWave2D extends RefCounted:
	var base_freq_hz: float = 1.4
	var speed_freq_gain: float = 0.06
	var base_amp_xy: float = 1.0
	var speed_amp_gain: float = 0.08
	var max_amp_xy: float = 6.0
	var squash_recover_rate: float = 10.0

	var wave_phase: float = 0.0
	var squash_z: float = 1.0
	var xy_scale: float = 1.0

	func reset() -> void:
		wave_phase = 0.0
		squash_z = 1.0
		xy_scale = 1.0

	func impulse_squash(target_squash_z: float) -> void:
		squash_z = clampf(_Math.safe_f(target_squash_z, 1.0), 0.25, 2.5)
		xy_scale = 1.0 / sqrt(maxf(0.25, squash_z))

	func step(speed_vox_s: float, dt: float) -> Dictionary:
		var safe_speed: float = absf(_Math.safe_f(speed_vox_s, 0.0))
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		var eff_freq: float = maxf(0.0, _Math.safe_f(base_freq_hz, 1.4)) + safe_speed * maxf(0.0, _Math.safe_f(speed_freq_gain, 0.06))
		wave_phase = fposmod(wave_phase + eff_freq * TAU * safe_dt, TAU)
		var wave_amp_xy: float = clampf(
			maxf(0.0, _Math.safe_f(base_amp_xy, 1.0)) + safe_speed * maxf(0.0, _Math.safe_f(speed_amp_gain, 0.08)),
			0.0,
			maxf(0.0, _Math.safe_f(max_amp_xy, 6.0))
		)
		var rec_k: float = 1.0 - exp(-maxf(0.1, _Math.safe_f(squash_recover_rate, 10.0)) * safe_dt)
		squash_z = clampf(lerpf(squash_z, 1.0, rec_k), 0.25, 2.5)
		xy_scale = 1.0 / sqrt(maxf(0.25, squash_z))
		return {
			"squash_z": squash_z,
			"xy_scale": xy_scale,
			"wave_amp_xy": wave_amp_xy,
			"wave_freq": eff_freq,
			"wave_phase": wave_phase,
		}


## ---------------------------------------------------------------------------
## 11c. OrbitPath2D — 3D Elliptical / Lissajous Orbit with Follow Lag
## ---------------------------------------------------------------------------
class OrbitPath2D extends RefCounted:
	var radius_x: float = 24.0
	var radius_y: float = 18.0
	var freq_x: float = 0.5
	var freq_y: float = 0.5
	var alt_base: float = 12.0
	var alt_amp: float = 3.0
	var alt_freq: float = 0.7
	var phase_offset_rad: float = 0.0
	var lag_freq: float = 3.0
	var lag_damp: float = 0.85
	var lag_resp: float = 0.0

	var time_sec: float = 0.0
	var _follow: SecondOrderVec2

	func _init() -> void:
		_follow = SecondOrderVec2.new(lag_freq, lag_damp, lag_resp, Vector2.ZERO)

	func reset(parent_xy: Vector2 = Vector2.ZERO) -> void:
		time_sec = 0.0
		_follow.set_params(lag_freq, lag_damp, lag_resp)
		_follow.reset(_Math.safe_v2(parent_xy))

	func step(parent_xy: Vector2, dt: float) -> Dictionary:
		var safe_parent: Vector2 = _Math.safe_v2(parent_xy)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		_follow.set_params(lag_freq, lag_damp, lag_resp)
		var anchor_xy: Vector2 = _follow.step(safe_parent, safe_dt)
		time_sec = fposmod(time_sec + safe_dt, 10000.0)
		var fx: float = _Math.safe_f(freq_x, 0.5)
		var fy: float = _Math.safe_f(freq_y, 0.5)
		var rx: float = _Math.safe_f(radius_x, 24.0)
		var ry: float = _Math.safe_f(radius_y, 18.0)
		var po: float = _Math.safe_f(phase_offset_rad, 0.0)
		var ox: float = cos(time_sec * fx * TAU + po) * rx
		var oy: float = sin(time_sec * fy * TAU) * ry
		var oz: float = _Math.safe_f(alt_base, 12.0) + sin(time_sec * _Math.safe_f(alt_freq, 0.7) * TAU) * _Math.safe_f(alt_amp, 3.0)
		var tangent := Vector2(
			-sin(time_sec * fx * TAU + po) * rx * fx,
			cos(time_sec * fy * TAU) * ry * fy
		)
		var yaw_rad: float = tangent.angle() if tangent.length_squared() > 1e-8 else 0.0
		return {
			"pos_xy": anchor_xy + Vector2(ox, oy),
			"anchor_xy": anchor_xy,
			"offset_xy": Vector2(ox, oy),
			"alt_vox": oz,
			"yaw_rad": yaw_rad,
		}


## ---------------------------------------------------------------------------
## 11d. Actuator2D — State-Driven 0.0 <-> 1.0 Articulated Mechanism
## ---------------------------------------------------------------------------
class Actuator2D extends RefCounted:
	var open_delta_xyz: Vector3 = Vector3.ZERO
	var open_delta_yaw_rad: float = 0.0
	var open_delta_xy_rad: float = 0.0
	var freq: float = 2.8
	var damp: float = 0.85
	var resp: float = 0.0
	var lock_eps: float = 0.01
	var lock_vel_eps: float = 0.05

	var target_open: float = 0.0
	var progress: float = 0.0

	var _spring: SecondOrderScalar

	func _init() -> void:
		_spring = SecondOrderScalar.new(freq, damp, resp, 0.0)

	func set_target(open_state: float) -> void:
		target_open = clampf(_Math.safe_f(open_state, 0.0), 0.0, 1.0)

	func reset(initial_progress: float = 0.0) -> void:
		var sp: float = clampf(_Math.safe_f(initial_progress, 0.0), 0.0, 1.0)
		target_open = sp
		progress = sp
		_spring.set_params(freq, damp, resp)
		_spring.reset(sp)

	func step(dt: float, target_override: float = NAN) -> Dictionary:
		if is_finite(target_override):
			target_open = clampf(target_override, 0.0, 1.0)
		var safe_dt: float = dt if (is_finite(dt) and dt > 0.0) else 0.0
		if safe_dt > 0.25:
			safe_dt = 0.25
		_spring.set_params(freq, damp, resp)
		progress = clampf(_spring.step(target_open, safe_dt), -0.25, 1.25)

		var eps: float = maxf(1e-4, _Math.safe_f(lock_eps, 0.01))
		var veps: float = maxf(1e-4, _Math.safe_f(lock_vel_eps, 0.05))
		var locked_open: bool = target_open >= 0.999 and absf(progress - 1.0) <= eps and absf(_spring.yd) <= veps
		var locked_closed: bool = target_open <= 0.001 and absf(progress) <= eps and absf(_spring.yd) <= veps
		if locked_open:
			progress = 1.0
		elif locked_closed:
			progress = 0.0

		return {
			"progress": progress,
			"delta_xyz": open_delta_xyz * progress,
			"delta_yaw_rad": open_delta_yaw_rad * progress,
			"delta_xy_rad": open_delta_xy_rad * progress,
			"locked_open": locked_open,
			"locked_closed": locked_closed,
		}


## ---------------------------------------------------------------------------
## 12. SubterraneanBurrow2D — 7-State Ground-Plane Burrowing State Machine
## ---------------------------------------------------------------------------
class SubterraneanBurrow2D extends RefCounted:
	const STATE_SURFACE: int = 0
	const STATE_TURNING: int = 1
	const STATE_DIGGING_IN: int = 2
	const STATE_SUBTERRANEAN: int = 3
	const STATE_ASCENDING: int = 4
	const STATE_EMERGING: int = 5
	const STATE_ABORTING: int = 6

	var unit_height_vox: float = 18.0
	var dive_speed_vox_s: float = 22.0
	var emerge_speed_vox_s: float = 34.0
	var subterranean_speed_vox_s: float = 48.0
	var turn_rate_rad_s: float = 4.5
	var max_pitch_shear_px: float = 5.5
	var dirt_trail_interval_s: float = 0.14
	var ascend_pre_depth_ratio: float = 0.15
	var ascend_duration_s: float = 0.18

	var state: int = STATE_SURFACE
	var pos_xy: Vector2 = Vector2.ZERO
	var target_xy: Vector2 = Vector2.ZERO
	var heading_rad: float = 0.0
	var desired_heading_rad: float = 0.0
	var burrow_depth_vox: float = 0.0
	var clip_z_offset: float = 0.0
	var pitch_shear_xy: Vector2 = Vector2.ZERO
	var squash_z: float = 1.0
	var hidden_body: bool = false

	var _trail_timer: float = 0.0
	var _ascend_timer: float = 0.0
	var _pending_events: Array[Dictionary] = []
	var _travel_active: bool = false
	var _travel_start_xy: Vector2 = Vector2.ZERO
	var _travel_dir: Vector2 = Vector2.RIGHT
	var _travel_elapsed_s: float = 0.0

	func reset(p_pos_xy: Vector2 = Vector2.ZERO, p_heading_rad: float = 0.0) -> void:
		state = STATE_SURFACE
		pos_xy = _Math.safe_v2(p_pos_xy, Vector2.ZERO)
		target_xy = pos_xy
		heading_rad = _Math.safe_f(p_heading_rad, 0.0)
		desired_heading_rad = heading_rad
		burrow_depth_vox = 0.0
		clip_z_offset = 0.0
		pitch_shear_xy = Vector2.ZERO
		squash_z = 1.0
		hidden_body = false
		_trail_timer = 0.0
		_ascend_timer = 0.0
		_pending_events.clear()
		_travel_active = false
		_travel_start_xy = pos_xy
		_travel_dir = Vector2(cos(heading_rad), sin(heading_rad))
		_travel_elapsed_s = 0.0

	func sync_height_from_stack(stack: Node2D) -> float:
		if stack != null and is_instance_valid(stack) and stack.has_method("get_effective_stack_height_vox"):
			var h_var: Variant = stack.call("get_effective_stack_height_vox")
			if h_var is int or h_var is float:
				var h: float = float(h_var)
				if is_finite(h) and h > 0.0:
					unit_height_vox = h
		return unit_height_vox

	func command_burrow_to(p_target_xy: Vector2) -> bool:
		if not (is_finite(p_target_xy.x) and is_finite(p_target_xy.y)):
			return false
		var dist: float = pos_xy.distance_to(p_target_xy)
		if not is_finite(dist) or dist <= 1e-4:
			return false
		target_xy = p_target_xy
		desired_heading_rad = (p_target_xy - pos_xy).angle()
		if state == STATE_SURFACE or state == STATE_TURNING:
			state = STATE_TURNING
		elif state == STATE_SUBTERRANEAN:
			heading_rad = desired_heading_rad
			_travel_active = false
		elif state == STATE_ABORTING:
			state = STATE_DIGGING_IN
		elif state == STATE_EMERGING:
			state = STATE_DIGGING_IN
		return true

	func command_abort() -> void:
		match state:
			STATE_SURFACE:
				return
			STATE_TURNING:
				state = STATE_SURFACE
				target_xy = pos_xy
				desired_heading_rad = heading_rad
				burrow_depth_vox = 0.0
				clip_z_offset = 0.0
				pitch_shear_xy = Vector2.ZERO
				squash_z = 1.0
				hidden_body = false
				_trail_timer = 0.0
				_ascend_timer = 0.0
			STATE_DIGGING_IN:
				state = STATE_ABORTING
				target_xy = pos_xy
				hidden_body = false
			STATE_SUBTERRANEAN:
				target_xy = pos_xy
				state = STATE_ASCENDING
				_ascend_timer = 0.0
				_pending_events.append({
					"type": "emerge_tremor",
					"pos_xy": pos_xy,
					"heading_rad": heading_rad,
				})
			STATE_ASCENDING, STATE_EMERGING, STATE_ABORTING:
				return

	func _snapshot(events: Array[Dictionary]) -> Dictionary:
		return {
			"state": state,
			"pos_xy": pos_xy,
			"heading_rad": heading_rad,
			"burrow_depth_vox": burrow_depth_vox,
			"clip_z_offset": clip_z_offset,
			"pitch_shear_xy": pitch_shear_xy,
			"squash_z": squash_z,
			"hidden_body": hidden_body,
			"events": events,
		}

	func step(dt: float) -> Dictionary:
		var safe_dt: float = clampf(_Math.safe_f(dt, 0.0), 0.0, 0.25)
		if safe_dt <= 0.0:
			var empty_events: Array[Dictionary] = []
			return _snapshot(empty_events)

		var events: Array[Dictionary] = []
		if not _pending_events.is_empty():
			events.append_array(_pending_events)
			_pending_events.clear()

		var base_h: float = maxf(1.0, _Math.safe_f(unit_height_vox, 18.0))
		var safe_dive: float = maxf(1e-4, _Math.safe_f(dive_speed_vox_s, 22.0))
		var safe_emerge: float = maxf(1e-4, _Math.safe_f(emerge_speed_vox_s, 34.0))
		var safe_spd: float = maxf(1e-4, _Math.safe_f(subterranean_speed_vox_s, 48.0))
		var safe_turn: float = maxf(1e-4, _Math.safe_f(turn_rate_rad_s, 4.5))
		var safe_max: float = maxf(0.0, _Math.safe_f(max_pitch_shear_px, 5.5))
		var safe_interval: float = maxf(1e-4, _Math.safe_f(dirt_trail_interval_s, 0.14))
		var safe_pre_ratio: float = clampf(_Math.safe_f(ascend_pre_depth_ratio, 0.15), 0.0, 0.5)
		var safe_asc_dur: float = maxf(0.0, _Math.safe_f(ascend_duration_s, 0.18))

		var rem: float = safe_dt
		var guard: int = 0
		while rem > 1e-9 and guard < 16:
			guard += 1
			match state:
				STATE_SURFACE:
					burrow_depth_vox = 0.0
					clip_z_offset = 0.0
					pitch_shear_xy = Vector2.ZERO
					squash_z = 1.0
					hidden_body = false
					rem = 0.0

				STATE_TURNING:
					var diff: float = wrapf(desired_heading_rad - heading_rad, -PI, PI)
					var abs_diff: float = absf(diff)
					if abs_diff <= 1e-6:
						heading_rad = desired_heading_rad
						state = STATE_DIGGING_IN
						events.append({
							"type": "dig_dust",
							"pos_xy": pos_xy,
							"heading_rad": heading_rad,
						})
					else:
						var t_need_turn: float = abs_diff / safe_turn
						if rem >= t_need_turn:
							heading_rad = desired_heading_rad
							rem -= t_need_turn
							state = STATE_DIGGING_IN
							events.append({
								"type": "dig_dust",
								"pos_xy": pos_xy,
								"heading_rad": heading_rad,
							})
						else:
							heading_rad = wrapf(heading_rad + signf(diff) * safe_turn * rem, -PI, PI)
							rem = 0.0

				STATE_DIGGING_IN:
					hidden_body = false
					var eff_sq_d: float = clampf(_Math.safe_f(squash_z, 1.0), 0.85, 1.0)
					var full_depth: float = base_h * maxf(1.0, eff_sq_d)
					var rem_d: float = maxf(0.0, full_depth - burrow_depth_vox)
					var t_need_dig: float = rem_d / safe_dive
					if rem >= t_need_dig:
						burrow_depth_vox = full_depth
						clip_z_offset = full_depth
						pitch_shear_xy = Vector2.ZERO
						squash_z = 1.0
						hidden_body = true
						_trail_timer = 0.0
						_travel_active = false
						rem -= t_need_dig
						state = STATE_SUBTERRANEAN
					else:
						burrow_depth_vox = minf(full_depth, burrow_depth_vox + safe_dive * rem)
						var prog_d: float = clampf(burrow_depth_vox / maxf(1e-4, full_depth), 0.0, 1.0)
						clip_z_offset = burrow_depth_vox
						squash_z = clampf(1.0 - 0.08 * sin(prog_d * PI), 0.85, 1.0)
						var fwd_d := Vector2(cos(heading_rad), sin(heading_rad))
						pitch_shear_xy = _Math.safe_v2(
							fwd_d * (safe_max * sin(prog_d * PI * 0.5)),
							Vector2.ZERO
						).limit_length(safe_max)
						rem = 0.0

				STATE_SUBTERRANEAN:
					hidden_body = true
					pitch_shear_xy = Vector2.ZERO
					squash_z = 1.0
					if not _travel_active:
						var init_to_tgt: Vector2 = target_xy - pos_xy
						var init_dist: float = init_to_tgt.length()
						_travel_start_xy = pos_xy
						_travel_elapsed_s = 0.0
						_travel_dir = (init_to_tgt / init_dist) if init_dist > 1e-9 else Vector2(cos(heading_rad), sin(heading_rad))
						_travel_active = true
					var total_dist: float = _travel_start_xy.distance_to(target_xy)
					var traveled: float = safe_spd * _travel_elapsed_s
					var rem_dist: float = maxf(0.0, total_dist - traveled)
					if rem_dist <= 1e-9:
						pos_xy = target_xy
						_travel_active = false
						state = STATE_ASCENDING
						_ascend_timer = 0.0
						events.append({
							"type": "emerge_tremor",
							"pos_xy": pos_xy,
							"heading_rad": heading_rad,
						})
					else:
						heading_rad = _travel_dir.angle()
						var t_need_sub: float = rem_dist / safe_spd
						var step_t: float = minf(rem, t_need_sub)
						var t_left: float = step_t
						var ev_guard: int = 0
						while t_left > 1e-12 and ev_guard < 64:
							ev_guard += 1
							var to_emit: float = safe_interval - _trail_timer
							if to_emit <= 1e-12:
								_trail_timer -= safe_interval
								if _trail_timer < 0.0:
									_trail_timer = 0.0
								pos_xy = _travel_start_xy + _travel_dir * (safe_spd * _travel_elapsed_s)
								events.append({
									"type": "surface_dirt_trail",
									"pos_xy": pos_xy,
									"heading_rad": heading_rad,
								})
								continue
							if t_left + 1e-12 >= to_emit:
								var dt_ev: float = minf(t_left, to_emit)
								_travel_elapsed_s += dt_ev
								pos_xy = _travel_start_xy + _travel_dir * (safe_spd * _travel_elapsed_s)
								_trail_timer = (_trail_timer + dt_ev) - safe_interval
								if _trail_timer < 0.0:
									_trail_timer = 0.0
								t_left -= dt_ev
								events.append({
									"type": "surface_dirt_trail",
									"pos_xy": pos_xy,
									"heading_rad": heading_rad,
								})
							else:
								_travel_elapsed_s += t_left
								pos_xy = _travel_start_xy + _travel_dir * (safe_spd * _travel_elapsed_s)
								_trail_timer += t_left
								t_left = 0.0
						if rem >= t_need_sub:
							pos_xy = target_xy
							_travel_active = false
							rem -= t_need_sub
							state = STATE_ASCENDING
							_ascend_timer = 0.0
							events.append({
								"type": "emerge_tremor",
								"pos_xy": pos_xy,
								"heading_rad": heading_rad,
							})
						else:
							rem = 0.0

				STATE_ASCENDING:
					hidden_body = true
					pitch_shear_xy = Vector2.ZERO
					squash_z = 1.0
					var pre_depth: float = base_h * safe_pre_ratio
					var t_need_asc: float = maxf(0.0, safe_asc_dur - _ascend_timer)
					if rem >= t_need_asc:
						_ascend_timer = safe_asc_dur
						rem -= t_need_asc
						burrow_depth_vox = base_h
						clip_z_offset = base_h
						hidden_body = false
						state = STATE_EMERGING
						events.append({
							"type": "emerge_dust_burst",
							"pos_xy": pos_xy,
							"heading_rad": heading_rad,
						})
					else:
						_ascend_timer += rem
						var p_asc: float = clampf(_ascend_timer / maxf(1e-4, safe_asc_dur), 0.0, 1.0)
						burrow_depth_vox = lerpf(base_h, base_h - pre_depth, p_asc)
						clip_z_offset = burrow_depth_vox
						rem = 0.0

				STATE_EMERGING:
					hidden_body = false
					var t_need_em: float = maxf(0.0, burrow_depth_vox) / safe_emerge
					if rem >= t_need_em:
						burrow_depth_vox = 0.0
						clip_z_offset = 0.0
						pitch_shear_xy = Vector2.ZERO
						squash_z = 1.0
						hidden_body = false
						rem -= t_need_em
						state = STATE_SURFACE
					else:
						burrow_depth_vox = maxf(0.0, burrow_depth_vox - safe_emerge * rem)
						var prog_e: float = clampf(burrow_depth_vox / base_h, 0.0, 1.0)
						clip_z_offset = burrow_depth_vox
						squash_z = clampf(1.0 - 0.08 * sin(prog_e * PI), 0.85, 1.0)
						var fwd_e := Vector2(cos(heading_rad), sin(heading_rad))
						pitch_shear_xy = _Math.safe_v2(
							-fwd_e * (safe_max * sin(prog_e * PI * 0.5)),
							Vector2.ZERO
						).limit_length(safe_max)
						rem = 0.0

				STATE_ABORTING:
					hidden_body = false
					var t_need_ab: float = maxf(0.0, burrow_depth_vox) / safe_emerge
					if rem >= t_need_ab:
						burrow_depth_vox = 0.0
						clip_z_offset = 0.0
						pitch_shear_xy = Vector2.ZERO
						squash_z = 1.0
						hidden_body = false
						rem -= t_need_ab
						state = STATE_SURFACE
					else:
						burrow_depth_vox = maxf(0.0, burrow_depth_vox - safe_emerge * rem)
						var prog_a: float = clampf(burrow_depth_vox / base_h, 0.0, 1.0)
						clip_z_offset = burrow_depth_vox
						squash_z = clampf(1.0 - 0.06 * sin(prog_a * PI), 0.85, 1.0)
						var fwd_a := Vector2(cos(heading_rad), sin(heading_rad))
						pitch_shear_xy = _Math.safe_v2(
							fwd_a * (safe_max * sin(prog_a * PI * 0.5)),
							Vector2.ZERO
						).limit_length(safe_max)
						rem = 0.0

		return _snapshot(events)

	func apply_to_stack(stack: Node2D, tag: String = "burrow") -> void:
		if stack == null or not is_instance_valid(stack):
			return
		# FoW-safe: NEVER touch stack.visible.
		if state == STATE_SURFACE and burrow_depth_vox <= 1e-6 and not hidden_body:
			if stack.has_method("clear_pose_layer"):
				stack.call("clear_pose_layer", tag)
		else:
			if stack.has_method("set_pose_layer"):
				stack.call("set_pose_layer", tag, pitch_shear_xy, squash_z, 0.0, 0.0, 1.0, false, false)
		stack.set("clip_z_offset", 128.0 if hidden_body else maxf(0.0, _Math.safe_f(clip_z_offset, 0.0)))


## ---------------------------------------------------------------------------
## 13. JumpjetBody2D — 5-State Terrain-Bound AGL Jumpjet Locomotion
## ---------------------------------------------------------------------------
class JumpjetBody2D extends RefCounted:
	const STATE_GROUNDED: int = 0
	const STATE_ASCENDING: int = 1
	const STATE_HOVERING: int = 2
	const STATE_CRUISING: int = 3
	const STATE_DESCENDING: int = 4

	var cruise_alt_vox: float = 26.0
	var ascent_speed_vox_s: float = 30.0
	var descent_speed_vox_s: float = 24.0
	var cruise_speed_vox_s: float = 68.0
	var turn_rate_rad_s: float = 6.0
	var hover_bob_amp_vox: float = 1.25
	var hover_bob_hz: float = 1.15
	var max_shear_px: float = 5.5
	var thruster_radius_vox: float = 24.0
	var ge_height_vox: float = 26.0
	var wash_gain: float = 1.8

	var state: int = STATE_GROUNDED
	var pos_xy: Vector2 = Vector2.ZERO
	var vel_xy: Vector2 = Vector2.ZERO
	var target_xy: Vector2 = Vector2.ZERO
	var heading_rad: float = 0.0
	var ground_z: float = 0.0
	var altitude_vox: float = 0.0
	var shear_xy: Vector2 = Vector2.ZERO
	var squash_z: float = 1.0
	var thruster_strength: float = 0.0
	var ground_effect_factor: float = 0.0

	var _base_alt_vox: float = 0.0
	var _bob_phase_s: float = 0.0
	var _has_pending_fly_target: bool = false
	var _cruise_active: bool = false
	var _cruise_start_xy: Vector2 = Vector2.ZERO
	var _cruise_dir: Vector2 = Vector2.RIGHT
	var _cruise_elapsed_s: float = 0.0
	var _wash_terrain_ref: WeakRef = null
	var _wash_registered_id: String = ""

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			# Inline cleanup: Godot 4.4.1 tears down self-method dispatch during RefCounted PREDELETE.
			if _wash_terrain_ref != null:
				var old_terrain: Variant = _wash_terrain_ref.get_ref()
				if old_terrain != null and is_instance_valid(old_terrain) and not _wash_registered_id.is_empty():
					if old_terrain.has_method("unregister_rotor_downwash_source"):
						old_terrain.call("unregister_rotor_downwash_source", _wash_registered_id)
			_wash_terrain_ref = null
			_wash_registered_id = ""

	func reset(p_pos_xy: Vector2 = Vector2.ZERO, p_heading_rad: float = 0.0) -> void:
		unregister_thruster_wash()
		state = STATE_GROUNDED
		pos_xy = _Math.safe_v2(p_pos_xy, Vector2.ZERO)
		vel_xy = Vector2.ZERO
		target_xy = pos_xy
		heading_rad = _Math.safe_f(p_heading_rad, 0.0)
		ground_z = 0.0
		altitude_vox = 0.0
		_base_alt_vox = 0.0
		_bob_phase_s = 0.0
		shear_xy = Vector2.ZERO
		squash_z = 1.0
		thruster_strength = 0.0
		ground_effect_factor = 0.0
		_has_pending_fly_target = false
		_cruise_active = false
		_cruise_start_xy = pos_xy
		_cruise_dir = Vector2(cos(heading_rad), sin(heading_rad))
		_cruise_elapsed_s = 0.0

	func command_takeoff() -> void:
		if state == STATE_GROUNDED or state == STATE_DESCENDING:
			state = STATE_ASCENDING
			_has_pending_fly_target = false

	func command_fly_to(p_target_xy: Vector2) -> bool:
		if not (is_finite(p_target_xy.x) and is_finite(p_target_xy.y)):
			return false
		var dist: float = pos_xy.distance_to(p_target_xy)
		if not is_finite(dist) or dist <= 1e-4:
			return false
		target_xy = p_target_xy
		_has_pending_fly_target = true
		_cruise_active = false
		if state == STATE_GROUNDED or state == STATE_DESCENDING:
			state = STATE_ASCENDING
		elif state == STATE_HOVERING:
			state = STATE_CRUISING
		return true

	func command_land() -> void:
		_has_pending_fly_target = false
		if state != STATE_GROUNDED:
			state = STATE_DESCENDING

	func _snapshot() -> Dictionary:
		var agl: float = maxf(0.0, _Math.safe_f(altitude_vox, 0.0))
		var gz: float = _Math.safe_f(ground_z, 0.0)
		return {
			"state": state,
			"pos_xy": pos_xy,
			"vel_xy": vel_xy,
			"heading_rad": heading_rad,
			"ground_z": gz,
			"altitude_vox": agl,
			"shadow_altitude_vox": agl,
			"world_pos": Vector3(pos_xy.x, pos_xy.y, gz + agl),
			"shear_xy": shear_xy,
			"squash_z": squash_z,
			"thruster_strength": thruster_strength,
			"thruster_radius_vox": maxf(1.0, _Math.safe_f(thruster_radius_vox, 24.0)),
			"ground_effect_factor": ground_effect_factor,
		}

	func step(dt: float, height_fn: Callable = Callable()) -> Dictionary:
		if height_fn.is_valid():
			ground_z = _Math.eval_height(height_fn, pos_xy.x, pos_xy.y, ground_z)
		var safe_dt: float = clampf(_Math.safe_f(dt, 0.0), 0.0, 0.25)
		if safe_dt <= 0.0:
			return _snapshot()

		var safe_cruise_alt: float = maxf(0.0, _Math.safe_f(cruise_alt_vox, 26.0))
		var safe_asc: float = maxf(1e-4, _Math.safe_f(ascent_speed_vox_s, 30.0))
		var safe_desc: float = maxf(1e-4, _Math.safe_f(descent_speed_vox_s, 24.0))
		var safe_cruise: float = maxf(1e-4, _Math.safe_f(cruise_speed_vox_s, 68.0))
		var safe_turn: float = maxf(1e-4, _Math.safe_f(turn_rate_rad_s, 6.0))
		var safe_bob_amp: float = maxf(0.0, _Math.safe_f(hover_bob_amp_vox, 1.25))
		var safe_bob_hz: float = maxf(0.0, _Math.safe_f(hover_bob_hz, 1.15))
		var safe_max: float = maxf(0.0, _Math.safe_f(max_shear_px, 5.5))
		var safe_ge: float = maxf(0.5, _Math.safe_f(ge_height_vox, 26.0))
		var safe_wg: float = maxf(0.0, _Math.safe_f(wash_gain, 1.8))

		var prev_vel_xy: Vector2 = vel_xy
		var yaw_rate_est: float = 0.0
		var rem: float = safe_dt
		var guard: int = 0
		while rem > 1e-9 and guard < 16:
			guard += 1
			match state:
				STATE_GROUNDED:
					_base_alt_vox = 0.0
					altitude_vox = 0.0
					vel_xy = Vector2.ZERO
					rem = 0.0

				STATE_ASCENDING:
					vel_xy = Vector2.ZERO
					var rem_alt: float = maxf(0.0, safe_cruise_alt - _base_alt_vox)
					var t_need_asc: float = rem_alt / safe_asc
					if rem >= t_need_asc:
						_base_alt_vox = safe_cruise_alt
						rem -= t_need_asc
						state = STATE_CRUISING if _has_pending_fly_target else STATE_HOVERING
					else:
						_base_alt_vox += safe_asc * rem
						rem = 0.0

				STATE_HOVERING:
					vel_xy = Vector2.ZERO
					_base_alt_vox = safe_cruise_alt
					_bob_phase_s = fposmod(_bob_phase_s + rem, 10000.0)
					rem = 0.0

				STATE_CRUISING:
					_base_alt_vox = safe_cruise_alt
					if not _cruise_active:
						var init_to_tgt: Vector2 = target_xy - pos_xy
						var init_dist: float = init_to_tgt.length()
						_cruise_start_xy = pos_xy
						_cruise_elapsed_s = 0.0
						_cruise_dir = (init_to_tgt / init_dist) if init_dist > 1e-9 else Vector2(cos(heading_rad), sin(heading_rad))
						_cruise_active = true
					var total_cr_dist: float = _cruise_start_xy.distance_to(target_xy)
					var rem_cr_dist: float = maxf(0.0, total_cr_dist - safe_cruise * _cruise_elapsed_s)
					if rem_cr_dist <= 1e-9:
						pos_xy = target_xy
						vel_xy = Vector2.ZERO
						_has_pending_fly_target = false
						_cruise_active = false
						state = STATE_HOVERING
					else:
						var desired_h: float = _cruise_dir.angle()
						var diff_h: float = wrapf(desired_h - heading_rad, -PI, PI)
						var max_step_h: float = safe_turn * rem
						var turn_step: float = clampf(diff_h, -max_step_h, max_step_h)
						heading_rad = wrapf(heading_rad + turn_step, -PI, PI)
						yaw_rate_est = turn_step / maxf(1e-6, rem)
						var t_need_cr: float = rem_cr_dist / safe_cruise
						if rem >= t_need_cr:
							pos_xy = target_xy
							vel_xy = _cruise_dir * safe_cruise
							rem -= t_need_cr
							_has_pending_fly_target = false
							_cruise_active = false
							state = STATE_HOVERING
						else:
							_cruise_elapsed_s += rem
							pos_xy = _cruise_start_xy + _cruise_dir * (safe_cruise * _cruise_elapsed_s)
							vel_xy = _cruise_dir * safe_cruise
							rem = 0.0

				STATE_DESCENDING:
					vel_xy = Vector2.ZERO
					var t_need_desc: float = maxf(0.0, _base_alt_vox) / safe_desc
					if rem >= t_need_desc:
						_base_alt_vox = 0.0
						altitude_vox = 0.0
						_bob_phase_s = 0.0
						_has_pending_fly_target = false
						rem -= t_need_desc
						state = STATE_GROUNDED
					else:
						_base_alt_vox = maxf(0.0, _base_alt_vox - safe_desc * rem)
						rem = 0.0

		var bob_vox: float = sin(_bob_phase_s * safe_bob_hz * TAU) * safe_bob_amp if state == STATE_HOVERING else 0.0
		altitude_vox = maxf(0.0, _base_alt_vox + bob_vox)
		if height_fn.is_valid():
			ground_z = _Math.eval_height(height_fn, pos_xy.x, pos_xy.y, ground_z)

		if state == STATE_GROUNDED:
			shear_xy = Vector2.ZERO
			squash_z = 1.0
			ground_effect_factor = 0.0
			thruster_strength = 0.0
			if not _wash_registered_id.is_empty():
				unregister_thruster_wash()
		else:
			var fwd := Vector2(cos(heading_rad), sin(heading_rad))
			var rgt := Vector2(-fwd.y, fwd.x)
			var fwd_spd: float = vel_xy.dot(fwd)
			var accel_est: float = (vel_xy - prev_vel_xy).dot(fwd) / maxf(1e-6, safe_dt)
			var pitch_lean: float = clampf(fwd_spd / safe_cruise, 0.0, 1.0) * 0.65 * safe_max + clampf(accel_est * 0.008, -0.35, 0.35) * safe_max
			var bank_lean: float = clampf(yaw_rate_est / safe_turn, -1.0, 1.0) * 0.55 * safe_max
			shear_xy = _Math.safe_v2(fwd * pitch_lean + rgt * bank_lean, Vector2.ZERO).limit_length(safe_max)
			squash_z = 1.08 if state == STATE_ASCENDING else (0.94 if state == STATE_DESCENDING else 1.0)
			ground_effect_factor = clampf(1.0 - altitude_vox / safe_ge, 0.0, 1.0)
			var state_mul: float = 1.25 if state == STATE_ASCENDING else (0.75 if state == STATE_DESCENDING else 1.0)
			thruster_strength = safe_wg * state_mul * (0.4 + 0.6 * ground_effect_factor)

		return _snapshot()

	func apply_to_stack(stack: Node2D, tag: String = "jumpjet") -> void:
		if stack == null or not is_instance_valid(stack):
			return
		if state == STATE_GROUNDED and altitude_vox <= 1e-6:
			if stack.has_method("clear_pose_layer"):
				stack.call("clear_pose_layer", tag)
		else:
			if stack.has_method("set_pose_layer"):
				stack.call("set_pose_layer", tag, shear_xy, squash_z, 0.0, maxf(0.0, altitude_vox), 1.0, false, false)

	func unregister_thruster_wash() -> void:
		if _wash_terrain_ref != null:
			var old_terrain: Variant = _wash_terrain_ref.get_ref()
			if old_terrain != null and is_instance_valid(old_terrain) and not _wash_registered_id.is_empty():
				if old_terrain.has_method("unregister_rotor_downwash_source"):
					old_terrain.call("unregister_rotor_downwash_source", _wash_registered_id)
		_wash_terrain_ref = null
		_wash_registered_id = ""

	func sync_thruster_wash(terrain: Node2D, source_id: String) -> bool:
		var clean_id: String = source_id.strip_edges()
		if _wash_terrain_ref != null:
			var old_terrain: Variant = _wash_terrain_ref.get_ref()
			if old_terrain != null and is_instance_valid(old_terrain) and not _wash_registered_id.is_empty():
				if old_terrain != terrain or _wash_registered_id != clean_id:
					if old_terrain.has_method("unregister_rotor_downwash_source"):
						old_terrain.call("unregister_rotor_downwash_source", _wash_registered_id)
					_wash_terrain_ref = null
					_wash_registered_id = ""
		if terrain == null or not is_instance_valid(terrain) or clean_id.is_empty():
			return false
		if state == STATE_GROUNDED or thruster_strength <= 1e-4:
			unregister_thruster_wash()
			return false
		if not terrain.has_method("register_rotor_downwash_source"):
			return false
		var ok: bool = bool(terrain.call(
			"register_rotor_downwash_source",
			clean_id,
			pos_xy,
			maxf(0.0, altitude_vox),
			thruster_strength,
			maxf(1.0, _Math.safe_f(thruster_radius_vox, 24.0)),
			maxf(0.5, _Math.safe_f(ge_height_vox, 26.0)),
			0.25
		))
		if ok:
			_wash_terrain_ref = weakref(terrain)
			_wash_registered_id = clean_id
		return ok


## ---------------------------------------------------------------------------
## 14. LocomotionOverrideStack2D — Priority Stack (Piggyback Pattern)
## ---------------------------------------------------------------------------
class LocomotionOverrideStack2D extends RefCounted:
	const KIND_SHOVE_SPIN: int = 1
	const KIND_MAGNETIC_PULL: int = 2
	const KIND_AIRLIFT_CARRY: int = 3
	const KIND_EMP_STALL: int = 4
	const MAX_STACK_DEPTH: int = 8

	var max_shear_px: float = 5.5

	var _entries: Array[Dictionary] = []
	var _next_id: int = 1
	var _next_seq: int = 1
	var _kin_active: bool = false
	var _kin_pos_xy: Vector2 = Vector2.ZERO
	var _kin_heading_rad: float = 0.0
	var _kin_alt_delta: float = 0.0
	var _kin_ground_z: float = 0.0
	var _kin_shear_xy: Vector2 = Vector2.ZERO
	var _kin_squash_z: float = 1.0

	func push_override(kind: int, priority: int, duration_s: float, params: Dictionary = {}) -> int:
		if kind != KIND_SHOVE_SPIN and kind != KIND_MAGNETIC_PULL and kind != KIND_AIRLIFT_CARRY and kind != KIND_EMP_STALL:
			return -1
		if is_nan(duration_s):
			return -1
		var is_inf_dur: bool = (duration_s <= 0.0 or is_inf(duration_s))
		if _entries.size() >= MAX_STACK_DEPTH:
			var evict_idx: int = 0
			for i in range(1, _entries.size()):
				var cur_p: int = int(_entries[i]["priority"])
				var best_p: int = int(_entries[evict_idx]["priority"])
				if cur_p < best_p or (cur_p == best_p and int(_entries[i]["seq"]) < int(_entries[evict_idx]["seq"])):
					evict_idx = i
			if priority < int(_entries[evict_idx]["priority"]):
				return -1
			_entries.remove_at(evict_idx)
		var oid: int = _next_id
		_next_id += 1
		var oseq: int = _next_seq
		_next_seq += 1
		var entry: Dictionary = {
			"id": oid,
			"kind": kind,
			"priority": priority,
			"duration_s": 0.0 if is_inf_dur else duration_s,
			"remaining_s": 0.0 if is_inf_dur else duration_s,
			"infinite": is_inf_dur,
			"seq": oseq,
			"params": params.duplicate(true),
			"age_s": 0.0,
		}
		_entries.append(entry)
		return oid

	func update_override_params(override_id: int, params: Dictionary) -> bool:
		for i in range(_entries.size()):
			if int(_entries[i]["id"]) == override_id:
				var p: Dictionary = _entries[i]["params"]
				for k in params.keys():
					var v: Variant = params[k]
					if v is Dictionary:
						p[k] = (v as Dictionary).duplicate(true)
					elif v is Array:
						p[k] = (v as Array).duplicate(true)
					else:
						p[k] = v
				_entries[i]["params"] = p
				return true
		return false

	func pop_override(override_id: int) -> bool:
		for i in range(_entries.size()):
			if int(_entries[i]["id"]) == override_id:
				_entries.remove_at(i)
				if _entries.is_empty():
					_kin_active = false
					_kin_shear_xy = Vector2.ZERO
					_kin_squash_z = 1.0
					_kin_alt_delta = 0.0
				return true
		return false

	func clear_overrides() -> void:
		_entries.clear()
		_kin_active = false
		_kin_shear_xy = Vector2.ZERO
		_kin_squash_z = 1.0
		_kin_alt_delta = 0.0

	func has_active_override() -> bool:
		return not _entries.is_empty()

	func _winner_idx() -> int:
		if _entries.is_empty():
			return -1
		var best: int = 0
		for i in range(1, _entries.size()):
			var cur_p: int = int(_entries[i]["priority"])
			var best_p: int = int(_entries[best]["priority"])
			if cur_p > best_p or (cur_p == best_p and int(_entries[i]["seq"]) > int(_entries[best]["seq"])):
				best = i
		return best

	func get_active_override() -> Dictionary:
		var idx: int = _winner_idx()
		if idx < 0:
			return {}
		var e: Dictionary = _entries[idx]
		return {
			"id": int(e["id"]),
			"kind": int(e["kind"]),
			"priority": int(e["priority"]),
			"duration_s": float(e["duration_s"]),
			"remaining_s": float(e["remaining_s"]),
			"infinite": bool(e["infinite"]),
			"age_s": float(e["age_s"]),
			"params": (e["params"] as Dictionary).duplicate(true),
		}

	func step(base_state: Dictionary, dt: float) -> Dictionary:
		var bp_var: Variant = base_state.get("pos_xy", Vector2.ZERO)
		var base_pos: Vector2 = _Math.safe_v2(bp_var as Vector2, Vector2.ZERO) if bp_var is Vector2 else Vector2.ZERO
		var base_heading: float = _Math.safe_f(float(base_state.get("heading_rad", 0.0)), 0.0)
		var base_gz: float = _Math.safe_f(float(base_state.get("ground_z", 0.0)), 0.0)
		var base_alt: float = maxf(0.0, _Math.safe_f(float(base_state.get("altitude_vox", 0.0)), 0.0))
		var bs_var: Variant = base_state.get("shear_xy", Vector2.ZERO)
		var base_shear: Vector2 = _Math.safe_v2(bs_var as Vector2, Vector2.ZERO) if bs_var is Vector2 else Vector2.ZERO
		var base_squash: float = _Math.safe_f(float(base_state.get("squash_z", 1.0)), 1.0)

		var safe_dt: float = clampf(_Math.safe_f(dt, 0.0), 0.0, 0.25)
		if safe_dt <= 0.0:
			var cur_idx: int = _winner_idx()
			if cur_idx < 0:
				return {
					"override_active": false,
					"active_kind": 0,
					"active_id": -1,
					"suppress_base_locomotion": false,
					"pos_xy": base_pos,
					"heading_rad": base_heading,
					"shear_xy": base_shear,
					"squash_z": base_squash,
					"alt_vox_delta": 0.0,
					"ground_z": base_gz,
					"world_pos": Vector3(base_pos.x, base_pos.y, base_gz + base_alt),
					"stack_depth": 0,
				}
			var cw: Dictionary = _entries[cur_idx]
			return {
				"override_active": true,
				"active_kind": int(cw["kind"]),
				"active_id": int(cw["id"]),
				"suppress_base_locomotion": true,
				"pos_xy": _kin_pos_xy if _kin_active else base_pos,
				"heading_rad": _kin_heading_rad if _kin_active else base_heading,
				"shear_xy": _kin_shear_xy if _kin_active else Vector2.ZERO,
				"squash_z": _kin_squash_z if _kin_active else 1.0,
				"alt_vox_delta": _kin_alt_delta if _kin_active else 0.0,
				"ground_z": _kin_ground_z if _kin_active else base_gz,
				"world_pos": Vector3(
					(_kin_pos_xy if _kin_active else base_pos).x,
					(_kin_pos_xy if _kin_active else base_pos).y,
					base_gz + base_alt + (_kin_alt_delta if _kin_active else 0.0)
				),
				"stack_depth": _entries.size(),
			}

		var i: int = _entries.size() - 1
		while i >= 0:
			var e: Dictionary = _entries[i]
			e["age_s"] = float(e["age_s"]) + safe_dt
			if not bool(e["infinite"]):
				var rem_e: float = float(e["remaining_s"]) - safe_dt
				if rem_e <= 1e-9:
					_entries.remove_at(i)
					i -= 1
					continue
				e["remaining_s"] = rem_e
			_entries[i] = e
			i -= 1

		var w_idx: int = _winner_idx()
		if w_idx < 0:
			_kin_active = false
			_kin_pos_xy = base_pos
			_kin_heading_rad = base_heading
			_kin_ground_z = base_gz
			_kin_alt_delta = 0.0
			_kin_shear_xy = Vector2.ZERO
			_kin_squash_z = 1.0
			return {
				"override_active": false,
				"active_kind": 0,
				"active_id": -1,
				"suppress_base_locomotion": false,
				"pos_xy": base_pos,
				"heading_rad": base_heading,
				"shear_xy": base_shear,
				"squash_z": base_squash,
				"alt_vox_delta": 0.0,
				"ground_z": base_gz,
				"world_pos": Vector3(base_pos.x, base_pos.y, base_gz + base_alt),
				"stack_depth": 0,
			}

		if not _kin_active:
			_kin_active = true
			_kin_pos_xy = base_pos
			_kin_heading_rad = base_heading
			_kin_ground_z = base_gz
			_kin_alt_delta = 0.0
			_kin_shear_xy = Vector2.ZERO
			_kin_squash_z = 1.0

		_kin_ground_z = base_gz
		var w: Dictionary = _entries[w_idx]
		var w_kind: int = int(w["kind"])
		var p: Dictionary = w["params"]
		var age: float = float(w["age_s"])
		var safe_max: float = maxf(0.0, _Math.safe_f(max_shear_px, 5.5))

		match w_kind:
			KIND_SHOVE_SPIN:
				var pv: Variant = p.get("vel_xy", Vector2.ZERO)
				var v_shove: Vector2 = _Math.safe_v2(pv as Vector2, Vector2.ZERO) if pv is Vector2 else Vector2.ZERO
				var spin_r: float = _Math.safe_f(float(p.get("spin_rad_s", 8.0)), 8.0)
				var drag: float = maxf(0.0, _Math.safe_f(float(p.get("drag", 2.5)), 2.5))
				var sgain: float = maxf(0.0, _Math.safe_f(float(p.get("shear_gain", 0.06)), 0.06))
				var drag_k: float = exp(-drag * age)
				_kin_pos_xy += v_shove * (drag_k * safe_dt)
				_kin_heading_rad = wrapf(_kin_heading_rad + spin_r * drag_k * safe_dt, -PI, PI)
				_kin_alt_delta = 0.0
				_kin_shear_xy = _Math.safe_v2(v_shove * (drag_k * sgain), Vector2.ZERO).limit_length(safe_max)
				_kin_squash_z = 1.0

			KIND_MAGNETIC_PULL:
				var pa: Variant = p.get("anchor_xy", _kin_pos_xy)
				var anchor: Vector2 = _Math.safe_v2(pa as Vector2, _kin_pos_xy) if pa is Vector2 else _kin_pos_xy
				var pull_spd: float = maxf(0.0, _Math.safe_f(float(p.get("pull_speed_vox_s", 52.0)), 52.0))
				var spin_m: float = _Math.safe_f(float(p.get("spin_rad_s", 2.0)), 2.0)
				var lift_m: float = maxf(0.0, _Math.safe_f(float(p.get("lift_alt_vox", 6.0)), 6.0))
				var dist: float = _kin_pos_xy.distance_to(anchor)
				if dist <= 1e-4:
					_kin_pos_xy = anchor
					_kin_shear_xy = Vector2.ZERO
				else:
					var dir: Vector2 = (anchor - _kin_pos_xy) / dist
					_kin_pos_xy = _kin_pos_xy.move_toward(anchor, pull_spd * safe_dt)
					_kin_shear_xy = _Math.safe_v2(dir * minf(safe_max, pull_spd * 0.06), Vector2.ZERO).limit_length(safe_max)
				_kin_heading_rad = wrapf(_kin_heading_rad + spin_m * safe_dt, -PI, PI)
				_kin_alt_delta = lift_m
				_kin_squash_z = 1.0

			KIND_AIRLIFT_CARRY:
				var pc: Variant = p.get("carrier_xy", _kin_pos_xy)
				var carrier_xy: Vector2 = _Math.safe_v2(pc as Vector2, _kin_pos_xy) if pc is Vector2 else _kin_pos_xy
				var carrier_alt: float = maxf(0.0, _Math.safe_f(float(p.get("carrier_alt_vox", 28.0)), 28.0))
				var sway_amp: float = maxf(0.0, _Math.safe_f(float(p.get("sway_amp_px", 2.4)), 2.4))
				var sway_hz: float = maxf(0.0, _Math.safe_f(float(p.get("sway_hz", 0.9)), 0.9))
				_kin_pos_xy = carrier_xy
				_kin_alt_delta = carrier_alt
				if p.has("carrier_heading_rad"):
					_kin_heading_rad = _Math.safe_f(float(p["carrier_heading_rad"]), _kin_heading_rad)
				var sway_ph: float = age * sway_hz * TAU
				var rgt := Vector2(-sin(_kin_heading_rad), cos(_kin_heading_rad))
				_kin_shear_xy = _Math.safe_v2(rgt * (sin(sway_ph) * sway_amp), Vector2.ZERO).limit_length(safe_max)
				_kin_squash_z = 1.0

			KIND_EMP_STALL:
				var j_amp: float = maxf(0.0, _Math.safe_f(float(p.get("jitter_amp_px", 1.2)), 1.2))
				var j_hz: float = maxf(0.0, _Math.safe_f(float(p.get("jitter_hz", 24.0)), 24.0))
				var j_ph: float = age * j_hz * TAU
				_kin_shear_xy = _Math.safe_v2(
					Vector2(sin(j_ph), cos(j_ph * 1.37)) * j_amp,
					Vector2.ZERO
				).limit_length(safe_max)
				_kin_alt_delta = 0.0
				_kin_squash_z = clampf(_Math.safe_f(float(p.get("squash_z", 0.94)), 0.94), 0.5, 1.5)

		return {
			"override_active": true,
			"active_kind": w_kind,
			"active_id": int(w["id"]),
			"suppress_base_locomotion": true,
			"pos_xy": _kin_pos_xy,
			"heading_rad": _kin_heading_rad,
			"shear_xy": _kin_shear_xy,
			"squash_z": _kin_squash_z,
			"alt_vox_delta": _kin_alt_delta,
			"ground_z": base_gz,
			"world_pos": Vector3(_kin_pos_xy.x, _kin_pos_xy.y, base_gz + base_alt + _kin_alt_delta),
			"stack_depth": _entries.size(),
		}

	func apply_to_stack(stack: Node2D, tag: String = "loco_override") -> void:
		if stack == null or not is_instance_valid(stack):
			return
		if not has_active_override():
			if stack.has_method("clear_pose_layer"):
				stack.call("clear_pose_layer", tag)
		else:
			if stack.has_method("set_pose_layer"):
				stack.call("set_pose_layer", tag, _kin_shear_xy, _kin_squash_z, 0.0, _kin_alt_delta, 1.0, false, false)
