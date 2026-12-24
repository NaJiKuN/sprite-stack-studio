@tool
extends RefCounted

## VoxelStack Studio v1.4.2 — Canonical RTS Unit & Squad Simulation (`RtsUnitSim.gd`)
##
## Strictly kinematic (`1/60 s` lockstep-friendly, ZERO RigidBody3D!) driving Grizzly tanks via
## `ChassisSpringODE`, volumetric `trooper` infantry, factorized `mech_walker`, hovering `gunship`,
## static `power_factory`, and FOW-gated enemy targets.

var _ChassisSpringODE: GDScript = null
var units: Array[Dictionary] = []
var sim_time: float = 0.0
var move_marker_xy: Vector2 = Vector2.ZERO
var move_marker_ttl: float = 0.0


func init_sim(sdk_dir: String, terrain: Node) -> void:
	_ChassisSpringODE = load(sdk_dir.path_join("ChassisSpringODE.gd"))
	units.clear()
	sim_time = 0.0

	# 1. Friendly Base Factory
	var f_z: float = float(terrain.call("sample_height", -110.0, 72.0)) if terrain != null else 2.0
	units.append({
		"id": "ally_factory", "asset_id": "power_factory", "team": "friendly",
		"pos_vs": Vector3(-110.0, 72.0, f_z - 1.5), "yaw_rad": 0.0,
		"is_static_building": true, "hp": 1000.0, "max_hp": 1000.0,
		"selected": false, "vision_r": 160.0, "range_r": 0.0,
	})

	# 2. Friendly Heavy Grizzly Tanks (ChassisSpringODE)
	var tank_spawns := [Vector2(-38.0, 26.0), Vector2(-12.0, -8.0), Vector2(24.0, 18.0)]
	for i in range(tank_spawns.size()):
		var p2: Vector2 = tank_spawns[i]
		var ode = _ChassisSpringODE.new()
		ode.pos_xy = p2
		ode.hull_yaw_rad = deg_to_rad(-20.0 + float(i) * 18.0)
		ode.ground_z = float(terrain.call("sample_height", p2.x, p2.y)) if terrain != null else 2.0
		units.append({
			"id": "ally_tank_%d" % i, "asset_id": "grizzly", "team": "friendly",
			"ode": ode, "target_xy": p2, "speed": 36.0,
			"hp": 320.0, "max_hp": 320.0, "selected": (i == 0),
			"stealth_dither": 0.48 if i == 2 else 0.0,
			"hit_flash": 0.0, "vision_r": 135.0, "range_r": 78.0,
		})

	# 3. Friendly Infantry Squad (trooper.vsvox animated clips!)
	for ti in range(4):
		var tx: float = -54.0 + float(ti) * 14.0
		var ty: float = -24.0
		var tz: float = float(terrain.call("sample_height", tx, ty)) if terrain != null else 2.0
		units.append({
			"id": "ally_inf_%d" % ti, "asset_id": "trooper", "team": "friendly",
			"pos_vs": Vector3(tx, ty, tz), "target_xy": Vector2(tx, ty), "yaw_rad": 0.25,
			"speed": 22.0, "clip": "idle", "clip_time": float(ti) * 0.14,
			"hp": 90.0, "max_hp": 90.0, "selected": false, "vision_r": 105.0, "range_r": 52.0,
		})

	# 4. Friendly Factorized Mech Walker
	var mx: float = 52.0; var my: float = 46.0
	var mz: float = float(terrain.call("sample_height", mx, my)) if terrain != null else 2.0
	units.append({
		"id": "ally_mech_0", "asset_id": "mech_walker", "team": "friendly",
		"pos_vs": Vector3(mx, my, mz), "target_xy": Vector2(mx, my), "yaw_rad": -0.35,
		"speed": 26.0, "clip": "walk", "clip_time": 0.0,
		"hp": 420.0, "max_hp": 420.0, "selected": false, "vision_r": 140.0, "range_r": 88.0,
	})

	# 5. Friendly Hovering Assault Gunship
	units.append({
		"id": "ally_gunship_0", "asset_id": "gunship", "team": "friendly",
		"pos_vs": Vector3(8.0, -58.0, 28.0), "target_xy": Vector2(8.0, -58.0), "yaw_rad": -0.4,
		"caster_layer": 1, "speed": 52.0, "hp": 260.0, "max_hp": 260.0,
		"selected": false, "vision_r": 165.0, "range_r": 95.0,
	})

	# 6. Enemy Units (visible near front + hidden in distant FOW shroud!)
	var ez0: float = float(terrain.call("sample_height", 112.0, 42.0)) if terrain != null else 2.0
	units.append({
		"id": "enemy_tank_near", "asset_id": "grizzly", "team": "enemy",
		"pos_vs": Vector3(112.0, 42.0, ez0), "yaw_rad": deg_to_rad(155.0),
		"hp": 240.0, "max_hp": 320.0, "damage_level": 0.35, "hit_flash": 0.0, "status_tint": "cryo",
	})
	var ez1: float = float(terrain.call("sample_height", 280.0, 220.0)) if terrain != null else 2.0
	units.append({
		"id": "enemy_tank_fog", "asset_id": "grizzly", "team": "enemy",
		"pos_vs": Vector3(280.0, 220.0, ez1), "yaw_rad": deg_to_rad(180.0),
		"hp": 320.0, "max_hp": 320.0, "damage_level": 0.0, "hit_flash": 0.0,
	})


func command_move_selected(dest_xy: Vector2) -> void:
	var sel_u: Array[Dictionary] = []
	for u in units:
		if bool(u.get("selected", false)) and str(u.get("team", "")) == "friendly" and not bool(u.get("is_static_building", false)):
			sel_u.append(u)
	if sel_u.is_empty():
		return
	var cols: int = maxi(1, int(ceil(sqrt(float(sel_u.size())))))
	for i in range(sel_u.size()):
		var ox: float = (float(i % cols) - 0.5 * float(cols - 1)) * 28.0
		var oy: float = (float(i / cols) - 0.5 * float((sel_u.size() - 1) / cols)) * 28.0
		sel_u[i]["target_xy"] = dest_xy + Vector2(ox, oy)
	move_marker_xy = dest_xy
	move_marker_ttl = 1.6


func step(dt: float, terrain: Node, env: Node, fow: RefCounted) -> void:
	sim_time += dt
	if move_marker_ttl > 0.0:
		move_marker_ttl = maxf(0.0, move_marker_ttl - dt)
	var h_fn := Callable(terrain, "sample_height") if (terrain != null and terrain.has_method("sample_height")) else Callable()

	if fow != null:
		fow.call("begin_vision_update")

	for u in units:
		if float(u.get("hit_flash", 0.0)) > 0.0:
			u["hit_flash"] = maxf(0.0, float(u["hit_flash"]) - dt * 3.5)

		if u.has("ode") and u["ode"] != null:
			var ode = u["ode"]
			var tgt: Vector2 = u.get("target_xy", ode.pos_xy)
			var delta: Vector2 = tgt - ode.pos_xy
			var dist: float = delta.length()
			if dist > 4.0:
				var desired_yaw: float = atan2(-delta.x, delta.y)
				ode.hull_yaw_rad = lerp_angle(ode.hull_yaw_rad, desired_yaw, clampf(dt * 4.5, 0.0, 1.0))
				ode.fwd_speed = minf(float(u.get("speed", 36.0)), dist * 2.5)
				var step_v: Vector2 = Vector2(-sin(ode.hull_yaw_rad), cos(ode.hull_yaw_rad)) * ode.fwd_speed * dt
				ode.pos_xy += step_v
			else:
				ode.fwd_speed = move_toward(ode.fwd_speed, 0.0, dt * 80.0)
			ode.turret_rel_yaw_rad = sin(sim_time * 0.7) * 0.45
			ode.step_physics(dt, h_fn)
			if env != null:
				ode.push_tread_emitter(env, str(u["id"]), 9.0, 1.0, str(u.get("team", "friendly")))
			u["pos_vs"] = Vector3(ode.pos_xy.x, ode.pos_xy.y, ode.ground_z)
		elif u.has("target_xy") and not bool(u.get("is_static_building", false)):
			var p: Vector3 = u["pos_vs"]
			var tgt2: Vector2 = u["target_xy"]
			var d2: Vector2 = tgt2 - Vector2(p.x, p.y)
			var dist2: float = d2.length()
			var moving: bool = dist2 > 3.0
			if moving:
				var spd: float = float(u.get("speed", 24.0))
				var mv: Vector2 = d2.normalized() * minf(dist2, spd * dt)
				p.x += mv.x
				p.y += mv.y
				u["yaw_rad"] = atan2(-d2.x, d2.y)
			if int(u.get("caster_layer", 0)) == 0 and h_fn.is_valid():
				p.z = float(h_fn.call(p.x, p.y))
			u["pos_vs"] = p
			if str(u["asset_id"]) == "trooper":
				u["clip"] = "walk" if moving else "idle"
				u["clip_time"] = float(u.get("clip_time", 0.0)) + dt
			elif str(u["asset_id"]) == "mech_walker":
				u["clip_time"] = float(u.get("clip_time", 0.0)) + (dt if moving else dt * 0.5)
			elif str(u["asset_id"]) == "gunship" and env != null:
				env.call("push_emitter", {
					"id": str(u["id"]) + "_dw", "pos_vs": Vector3(p.x, p.y, 0.0),
					"radius": 36.0, "dir_xy": Vector2.ZERO, "strength": 1.0, "type": 2,
					"fow_team": str(u.get("team", "friendly")),
				})

		if fow != null and str(u.get("team", "")) == "friendly":
			var pv: Vector3 = u["pos_vs"]
			fow.call("reveal_circle_vs", Vector2(pv.x, pv.y), float(u.get("vision_r", 120.0)))

	if fow != null:
		fow.call("commit_texture", dt)


func build_batch_entities() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for u in units:
		var is_ally: bool = str(u.get("team", "friendly")) == "friendly"
		var team_col: Color = Color(0.24, 0.68, 0.96) if is_ally else Color(0.92, 0.28, 0.22)
		if u.has("ode") and u["ode"] != null:
			var ode = u["ode"]
			var opts := {
				"fow_team": str(u.get("team", "friendly")),
				"stealth_dither": float(u.get("stealth_dither", 0.0)),
				"hit_flash": float(u.get("hit_flash", 0.0)),
				"damage_level": clampf(1.0 - float(u["hp"]) / maxf(1.0, float(u["max_hp"])), 0.0, 1.0),
			}
			out.append(ode.to_batch_entity(
				str(u["id"]), str(u["asset_id"]), team_col, true, bool(u.get("selected", false)),
				"grizzly-turret", "grizzly-gun-0", opts
			))
		else:
			var ent := {
				"id": str(u["id"]),
				"asset_id": str(u["asset_id"]),
				"pos_vs": u["pos_vs"],
				"quat_vs": Quaternion(Vector3(0.0, 0.0, 1.0), float(u.get("yaw_rad", 0.0))),
				"use_team": true,
				"team_color": team_col,
				"selected": bool(u.get("selected", false)),
				"is_static_building": bool(u.get("is_static_building", false)),
				"caster_layer": int(u.get("caster_layer", 0)),
				"fow_team": str(u.get("team", "friendly")),
				"damage_level": float(u.get("damage_level", 0.0)),
				"hit_flash": float(u.get("hit_flash", 0.0)),
			}
			if u.has("status_tint"):
				ent["status_tint"] = u["status_tint"]
			if u.has("clip"):
				ent["clip"] = str(u["clip"])
				ent["clip_time"] = float(u.get("clip_time", 0.0))
			if str(u["asset_id"]) == "gunship":
				ent["part_poses"] = {"gunship-rotor": {"yaw_rad": fposmod(sim_time * 9.0, TAU), "rotor_blur": 0.85, "cast_shadow": false}}
			elif str(u["asset_id"]) == "mech_walker":
				ent["part_poses"] = {"mech-torso": {"yaw_rad": sin(sim_time * 0.9) * 0.4}}
			out.append(ent)
	return out


func build_ground_decals() -> Array[Dictionary]:
	var decals: Array[Dictionary] = []
	for u in units:
		if not bool(u.get("selected", false)) or str(u.get("team", "")) != "friendly":
			continue
		var p: Vector3 = u["pos_vs"]
		decals.append({"pos_xy": Vector2(p.x, p.y), "radius": 22.0, "type": 0, "color": Color(0.20, 0.96, 0.44, 0.92)})
		var rr: float = float(u.get("range_r", 0.0))
		if rr > 1.0:
			decals.append({"pos_xy": Vector2(p.x, p.y), "radius": rr, "type": 1, "color": Color(0.96, 0.84, 0.24, 0.65)})
	if move_marker_ttl > 0.0:
		var pulse_r: float = lerpf(8.0, 18.0, 1.0 - move_marker_ttl / 1.6)
		decals.append({"pos_xy": move_marker_xy, "radius": pulse_r, "type": 2, "color": Color(0.24, 0.96, 0.56, clampf(move_marker_ttl, 0.0, 1.0))})
	return decals
