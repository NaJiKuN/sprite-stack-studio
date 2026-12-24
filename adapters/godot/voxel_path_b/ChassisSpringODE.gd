@tool
class_name ChassisSpringODE
extends RefCounted

## VoxelStack Studio v1.0 — Analytical 4-Point Track Suspension & Zero-Gimbal Gyro-Stabilizer
##
## Implements Trap #2 & Gates G1/G2/G5 of the frozen Vertical Slice contract:
## - Kinematic 2D ground-follower `(x, y, hull_yaw)` + O(1) 4-corner `HeightMapTerrain.sample_height`
##   -> ZERO RigidBody/VehicleBody solver micro-jitter!
## - Closed-Form Exact 2nd-Order Spring-Damper Propagator (under/critically/over-damped):
##     theta_ddot + 2 * zeta * omega_n * theta_dot + omega_n^2 * theta = omega_n^2 * theta_target + tau_drive
##   Unconditionally stable & cross-FPS deterministic across 20 / 60 / 144 Hz!
## - 3D Recoil Torque projected onto hull pitch & roll axes by turret relative angle Δψ and barrel pitch φ:
##     delta_pitch_vel = -I_recoil * cos(Δψ) * cos(φ)
##     delta_roll_vel  = -I_recoil * sin(Δψ) * cos(φ)
## - Unified Monotonic Lyapunov Energy-Envelope Wake/Sleep (`E_env(t) = E_env(0) * exp(-zeta * wn * t)`)
##   eliminates exponential tail AND phase-race across frame rates -> deterministic Spring Sleep, 0 Chatter!
## - Zero-Gimbal-Drift 80% Turret Gyro-Stabilizer via pure quaternion slerp (ZERO Euler composition!):
##     q_turret_world = R_z(hull_yaw) * slerp(q_tilt_local, IDENTITY, 0.80) * R_z(turret_rel_yaw)

const SLEEP_ANGLE_RAD := deg_to_rad(0.08)

# Tunable suspension parameters (armored torsion-bar: crisp kick + 0.25-0.37s Spring Sleep!)
var omega_n: float = 20.0        # Natural frequency (rad/s)
var zeta: float = 0.65           # Underdamped armored damping ratio
var track_half_w: float = 12.0   # Half track width along local X (voxels)
var track_half_l: float = 16.0   # Half wheelbase along local Y (voxels)
var stabilize_factor: float = 0.80 # 80% turret gyro stabilization
var accel_pitch_gain: float = 0.14 # Longitudinal Squat & Dive gain (rad/s^2 per voxel/s^2)
var max_accel_torque: float = 35.0 # Cap longitudinal pitch torque (~±5° max squat/dive)
var wheel_radius: float = 4.0      # Effective sprocket radius for discrete 4-phase tread_phase (voxels)

# Kinematic logical state in VoxelStack Z-up world coordinates
var pos_xy: Vector2 = Vector2.ZERO
var ground_z: float = 0.0
var hull_yaw_rad: float = 0.0
var turret_rel_yaw_rad: float = 0.0
var gun_elev_rad: float = 0.0
var fwd_speed: float = 0.0       # Signed longitudinal velocity along local +Y (voxels/s)
var last_longitudinal_accel: float = 0.0
var tread_phase: float = 0.0     # Signed wrapped [0, 4) mechanical lug phase
var _corner_dz := {"fl": 0.0, "fr": 0.0, "rl": 0.0, "rr": 0.0}

# Analytical ODE chassis tilt state (hull-local pitch around +X, roll around +Y)
var pitch_rad: float = 0.0
var roll_rad: float = 0.0
var pitch_vel: float = 0.0
var roll_vel: float = 0.0
var target_pitch_rad: float = 0.0
var target_roll_rad: float = 0.0
var is_sleeping: bool = true

# Barrel recoil curve state
var recoil_timer: float = -1.0
var recoil_duration: float = 0.22
var recoil_distance_px: float = 4.5
var current_recoil_px: float = 0.0


## Sample the 4 track corners on `terrain` (`HeightMapTerrain` or any Callable `fn(x, y) -> float`)
## to compute exact ground height & target slope `(target_pitch_rad, target_roll_rad)`.
func sample_ground_targets(height_fn: Callable) -> void:
	var cy: float = cos(hull_yaw_rad)
	var sy: float = sin(hull_yaw_rad)
	# Local +X right = (cy, sy), Local +Y forward = (-sy, cy)
	var rx := Vector2(cy, sy) * track_half_w
	var fy := Vector2(-sy, cy) * track_half_l

	var p_fl: Vector2 = pos_xy - rx + fy
	var p_fr: Vector2 = pos_xy + rx + fy
	var p_rl: Vector2 = pos_xy - rx - fy
	var p_rr: Vector2 = pos_xy + rx - fy

	var z_fl: float = float(height_fn.call(p_fl.x, p_fl.y))
	var z_fr: float = float(height_fn.call(p_fr.x, p_fr.y))
	var z_rl: float = float(height_fn.call(p_rl.x, p_rl.y))
	var z_rr: float = float(height_fn.call(p_rr.x, p_rr.y))

	ground_z = 0.25 * (z_fl + z_fr + z_rl + z_rr)
	_corner_dz["fl"] = z_fl - ground_z
	_corner_dz["fr"] = z_fr - ground_z
	_corner_dz["rl"] = z_rl - ground_z
	_corner_dz["rr"] = z_rr - ground_z
	var z_front: float = 0.5 * (z_fl + z_fr)
	var z_rear: float = 0.5 * (z_rl + z_rr)
	var z_left: float = 0.5 * (z_fl + z_rl)
	var z_right: float = 0.5 * (z_fr + z_rr)

	# +pitch lifts nose (+Y -> +Z); +roll dips right track (+X -> -Z)
	target_pitch_rad = atan2(z_front - z_rear, 2.0 * track_half_l)
	target_roll_rad = atan2(z_left - z_right, 2.0 * track_half_w)


## Monotonic Lyapunov energy envelope in radians:
## For zeta < 1, E_env(t) = E_env(0) * exp(-zeta * omega_n * t) strictly decays with ZERO oscillation
## and ZERO sampling-phase race across 20 / 60 / 144 Hz!
static func _spring_envelope(x: float, v: float, wn: float, z: float) -> float:
	var wn_s: float = maxf(1e-4, wn)
	if z < 0.9999:
		var vn: float = v / wn_s
		return sqrt(maxf(0.0, x * x + 2.0 * z * x * vn + vn * vn))
	return maxf(absf(x), absf(v) / wn_s)


## Exact closed-form analytical propagator for x'' + 2*z*wn*x' + wn^2*x = 0 over arbitrary dt > 0.
## Satisfies semigroup identity P(dt1 + dt2) == P(dt2) o P(dt1) across all 3 damping regimes.
static func _propagate_spring_1d(x0: float, v0: float, dt: float, wn: float, z: float) -> Vector2:
	if dt <= 0.0:
		return Vector2(x0, v0)
	var wn_s: float = maxf(1e-4, wn)
	var z_s: float = maxf(0.0, z)
	if z_s < 0.9999:
		var alpha: float = z_s * wn_s
		var wd: float = wn_s * sqrt(maxf(1e-8, 1.0 - z_s * z_s))
		var e_dec: float = exp(-alpha * dt)
		var c: float = cos(wd * dt)
		var s: float = sin(wd * dt)
		var a: float = x0
		var b: float = (v0 + alpha * x0) / wd
		var x1: float = e_dec * (a * c + b * s)
		var v1: float = e_dec * ((-alpha * a + wd * b) * c + (-alpha * b - wd * a) * s)
		return Vector2(x1, v1)
	elif absf(z_s - 1.0) <= 0.0001:
		var e_dec: float = exp(-wn_s * dt)
		var b: float = v0 + wn_s * x0
		return Vector2(e_dec * (x0 + b * dt), e_dec * (v0 - wn_s * b * dt))
	else:
		var beta: float = wn_s * sqrt(maxf(1e-8, z_s * z_s - 1.0))
		var r1: float = -z_s * wn_s + beta
		var r2: float = -z_s * wn_s - beta
		var c1: float = (v0 - r2 * x0) / (2.0 * beta)
		var c2: float = x0 - c1
		var e1: float = exp(r1 * dt)
		var e2: float = exp(r2 * dt)
		return Vector2(c1 * e1 + c2 * e2, c1 * r1 * e1 + c2 * r2 * e2)


## Apply instantaneous 3D cannon Recoil Torque impulse onto chassis ODE + trigger barrel recoil!
func apply_recoil_impulse(impulse_rad_s: float = 2.0) -> void:
	var c_el: float = cos(gun_elev_rad)
	pitch_vel += -impulse_rad_s * cos(turret_rel_yaw_rad) * c_el
	roll_vel += -impulse_rad_s * sin(turret_rel_yaw_rad) * c_el
	if (
		_spring_envelope(pitch_rad - target_pitch_rad, pitch_vel, omega_n, zeta) >= SLEEP_ANGLE_RAD
		or _spring_envelope(roll_rad - target_roll_rad, roll_vel, omega_n, zeta) >= SLEEP_ANGLE_RAD
	):
		is_sleeping = false
	recoil_timer = 0.0


## Step exact closed-form 2nd-order suspension ODE + longitudinal Squat/Dive + barrel recoil.
## Unconditionally stable & cross-FPS deterministic for impulses/ramps; call from `_physics_process`
## when driving continuously over curved hills so `target_pitch_rad` sampling stays fixed-step.
## `longitudinal_accel` (voxels/s^2 along local +Y):
##   > 0 (launch/acceleration) -> +pitch torque -> nose lifts (Squat)
##   < 0 (braking/stop)        -> -pitch torque -> nose dips  (Dive)
func step_physics(dt: float, height_fn: Callable = Callable(), longitudinal_accel: float = 0.0) -> void:
	if height_fn.is_valid():
		sample_ground_targets(height_fn)

	last_longitudinal_accel = longitudinal_accel
	var pitch_drive_torque: float = clampf(accel_pitch_gain * longitudinal_accel, -max_accel_torque, max_accel_torque)
	var wn2: float = maxf(1e-6, omega_n * omega_n)
	var eq_p: float = target_pitch_rad + pitch_drive_torque / wn2

	var xp: float = pitch_rad - eq_p
	var xr: float = roll_rad - target_roll_rad
	if is_sleeping:
		if (
			absf(pitch_drive_torque) > 0.25
			or _spring_envelope(xp, pitch_vel, omega_n, zeta) >= SLEEP_ANGLE_RAD
			or _spring_envelope(xr, roll_vel, omega_n, zeta) >= SLEEP_ANGLE_RAD
		):
			is_sleeping = false

	if not is_sleeping:
		var res_p: Vector2 = _propagate_spring_1d(xp, pitch_vel, dt, omega_n, zeta)
		var res_r: Vector2 = _propagate_spring_1d(xr, roll_vel, dt, omega_n, zeta)
		pitch_rad = eq_p + res_p.x
		pitch_vel = res_p.y
		roll_rad = target_roll_rad + res_r.x
		roll_vel = res_r.y

		# Unified Monotonic Lyapunov Energy-Envelope Spring Sleep (zero phase race, zero chatter!)
		if (
			absf(pitch_drive_torque) <= 0.25
			and _spring_envelope(pitch_rad - target_pitch_rad, pitch_vel, omega_n, zeta) < SLEEP_ANGLE_RAD
			and _spring_envelope(roll_rad - target_roll_rad, roll_vel, omega_n, zeta) < SLEEP_ANGLE_RAD
		):
			pitch_rad = target_pitch_rad
			roll_rad = target_roll_rad
			pitch_vel = 0.0
			roll_vel = 0.0
			is_sleeping = true

	# Barrel recoil envelope (fast kick back 16%, smooth hydraulic recovery 84%)
	if recoil_timer >= 0.0:
		recoil_timer += dt
		var u: float = recoil_timer / maxf(0.01, recoil_duration)
		if u >= 1.0:
			recoil_timer = -1.0
			current_recoil_px = 0.0
		elif u < 0.16:
			var t_kick: float = u / 0.16
			current_recoil_px = recoil_distance_px * (1.0 - (1.0 - t_kick) * (1.0 - t_kick))
		else:
			var t_rec: float = (u - 0.16) / 0.84
			current_recoil_px = recoil_distance_px * (1.0 - t_rec) * (1.0 - t_rec)
	else:
		current_recoil_px = 0.0

	# Signed mechanical 4-phase tread/wheel integration (forward +v, reverse -v)
	if absf(fwd_speed) > 1e-4 and dt > 0.0:
		tread_phase = fposmod(tread_phase + fwd_speed * dt / maxf(0.5, wheel_radius), 4.0)


## Quantized 4-corner axle deflection offsets (`±1` voxel along +Z) for wheeled/tracked suspension
## that stays 100% IMPOSTOR with zero LRU Atlas pollution!
func get_axle_offsets_vs() -> Dictionary:
	return {
		"fl": Vector3(0.0, 0.0, clampf(round(float(_corner_dz["fl"])), -1.0, 1.0)),
		"fr": Vector3(0.0, 0.0, clampf(round(float(_corner_dz["fr"])), -1.0, 1.0)),
		"rl": Vector3(0.0, 0.0, clampf(round(float(_corner_dz["rl"])), -1.0, 1.0)),
		"rr": Vector3(0.0, 0.0, clampf(round(float(_corner_dz["rr"])), -1.0, 1.0)),
	}


## Quantize front-wheel steering strictly to 3 discrete LRU angles (`-25°, 0°, +25°`).
static func quantize_steering_rad(steer_rad: float, max_angle_deg: float = 25.0) -> float:
	var dead_rad: float = deg_to_rad(max_angle_deg * 0.35)
	if steer_rad > dead_rad:
		return deg_to_rad(max_angle_deg)
	if steer_rad < -dead_rad:
		return -deg_to_rad(max_angle_deg)
	return 0.0


## Hull tilt quaternion in hull-local space (pure horizontal swing with strictly zero Z-twist!).
## Reduces identically to R_x(pitch) when roll==0 and R_y(roll) when pitch==0, and keeps q.z == 0
## on compound pitch+roll slopes so slerp(q_tilt, IDENTITY, 0.80) has zero yaw drift!
func get_hull_tilt_quat_vs() -> Quaternion:
	var mag: float = sqrt(pitch_rad * pitch_rad + roll_rad * roll_rad)
	if mag < 1e-7:
		return Quaternion.IDENTITY
	var axis := Vector3(pitch_rad / mag, roll_rad / mag, 0.0)
	return Quaternion(axis, mag)


## Hull world quaternion in VoxelStack Z-up space.
func get_hull_world_quat_vs() -> Quaternion:
	var q_yaw := Quaternion(Vector3(0.0, 0.0, 1.0), hull_yaw_rad)
	return (q_yaw * get_hull_tilt_quat_vs()).normalized()


## Zero-Gimbal-Drift 80% Turret Gyro-Stabilizer world quaternion (Trap #2 & Gate G2!):
## Pure quaternion slerp absorbs `stabilize_factor` (80%) of hull tilt with ZERO Euler drift!
func get_turret_world_quat_vs() -> Quaternion:
	var q_yaw_hull := Quaternion(Vector3(0.0, 0.0, 1.0), hull_yaw_rad)
	var q_tilt_damped: Quaternion = get_hull_tilt_quat_vs().slerp(Quaternion.IDENTITY, clampf(stabilize_factor, 0.0, 1.0))
	var q_turret_rel := Quaternion(Vector3(0.0, 0.0, 1.0), turret_rel_yaw_rad)
	return (q_yaw_hull * q_tilt_damped * q_turret_rel).normalized()


## Gun barrel world quaternion (turret stabilized frame + local +X elevation pitch).
func get_gun_world_quat_vs() -> Quaternion:
	var q_elev := Quaternion(Vector3(1.0, 0.0, 0.0), gun_elev_rad)
	return (get_turret_world_quat_vs() * q_elev).normalized()


## Export ready-to-render entity dictionary for `VoxelWorldBatch3D.update_frame(...)`.
## Pass exact `turret_part_id` and `gun_part_id` from `<asset>.vsvox.json` or `batch.get_asset_schema(asset_id)`
## (leave empty for single-part or non-turreted vehicles). Optional `opts` merges gameplay keys (`scale`,
## `damage_level`, `hidden_parts`, `contact_ao`, `hit_flash`, `stealth_dither`, `status_tint`, `fow_team`,
## `shadow_caster_z_override`, plus extra `part_poses` / `recoil_by_part` entries without clobbering turret/gun!).
func to_batch_entity(
	entity_id: String,
	asset_id: String,
	team_color: Color = Color(0.95, 0.76, 0.16, 1.0),
	use_team: bool = true,
	selected: bool = false,
	turret_part_id: String = "",
	gun_part_id: String = "",
	opts: Dictionary = {}
) -> Dictionary:
	var part_poses: Dictionary = {}
	var recoil_by_part: Dictionary = {}
	if not turret_part_id.is_empty():
		part_poses[turret_part_id] = {"world_quat_vs": get_turret_world_quat_vs()}
	if not gun_part_id.is_empty():
		part_poses[gun_part_id] = {"world_quat_vs": get_gun_world_quat_vs()}
		recoil_by_part[gun_part_id] = {"offset_px": current_recoil_px}
	if opts.has("part_poses") and opts["part_poses"] is Dictionary:
		for pk in (opts["part_poses"] as Dictionary).keys():
			if part_poses.has(pk):
				var merged_p: Dictionary = (part_poses[pk] as Dictionary).duplicate()
				merged_p.merge(opts["part_poses"][pk], true)
				part_poses[pk] = merged_p
			else:
				part_poses[pk] = opts["part_poses"][pk]
	if opts.has("recoil_by_part") and opts["recoil_by_part"] is Dictionary:
		for rk in (opts["recoil_by_part"] as Dictionary).keys():
			recoil_by_part[rk] = opts["recoil_by_part"][rk]
	var out := {
		"id": entity_id,
		"asset_id": asset_id,
		"pos_vs": Vector3(pos_xy.x, pos_xy.y, ground_z),
		"quat_vs": get_hull_world_quat_vs(),
		"scale": float(opts.get("scale", 1.0)),
		"use_team": use_team,
		"team_color": team_color,
		"selected": selected,
		"caster_layer": int(opts.get("caster_layer", 0)),
		"part_poses": part_poses,
		"recoil_by_part": recoil_by_part,
	}
	if absf(fwd_speed) > 1e-4 or tread_phase > 0.0:
		out["tread_phase"] = tread_phase
	for k in opts.keys():
		if k == "part_poses" or k == "recoil_by_part" or k == "scale" or k == "caster_layer":
			continue
		out[k] = opts[k]
	return out


## One-line helper to push moving vehicle tread ruts / grass flattening into `VoxelEnvironmentModule`.
func push_tread_emitter(
	env: Node,
	entity_id: String,
	radius: float = 9.0,
	strength: float = 1.0,
	fow_team: String = "friendly"
) -> void:
	if env == null or not env.has_method("push_emitter"):
		return
	if absf(fwd_speed) < 0.5:
		return
	var fwd_xy := Vector2(-sin(hull_yaw_rad), cos(hull_yaw_rad))
	env.call("push_emitter", {
		"id": entity_id + "_tread",
		"pos_vs": Vector3(pos_xy.x, pos_xy.y, ground_z),
		"radius": radius,
		"dir_xy": fwd_xy * signf(fwd_speed),
		"strength": strength,
		"type": 0,
		"fow_team": fow_team,
	})
