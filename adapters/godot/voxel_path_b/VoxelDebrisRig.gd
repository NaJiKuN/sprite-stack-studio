@tool
class_name VoxelDebrisRig
extends RefCounted

## VoxelStack Studio v1.3 (Phase 5D) — 6-DOF Detached Part Ballistics & Persistent Battlefield Memory
##
## Launches real `.vsvox` articulated parts (e.g. a destroyed tank's `"grizzly-turret"`) as tumbling
## 6-DOF rigid bodies reusing existing `VoxelWorldBatch3D` OBB/Impostor batches via `"only_part_id"`:
## - ZERO `.vsvox` binary edits, ZERO `Grid3D` mutations, ZERO extra Draw Calls, ZERO LRU Atlas pollution!
## - Bounces off `HeightMapTerrain.sample_height()` & `sample_normal_vs()` with real impulse restitution.
## - Injects wave splash emitters + voxel debris bursts into `VoxelEnvironmentModule` upon hitting flooded water.
## - Persistent Battlefield Memory: upon settling to rest, aligns cleanly to terrain normal (returning to
##   `2048² LRU Impostor` on flat ground!) and registers tactical cover in `HeightMapTerrain.register_wreck_footprint()`.

const MAX_DEBRIS := 32
const GRAVITY_Z := 120.0
const FIXED_DT := 1.0 / 60.0
const MAX_SUBSTEPS := 4
const DRAG_STEP := 0.992

var items: Array[Dictionary] = []
var _next_seq: int = 1
var _accum_sec: float = 0.0
var _terrain_ref: Node = null


func _release_item_cover(item: Dictionary, terrain: Node = null) -> void:
	if not bool(item.get("cover_registered", false)):
		return
	var t_node: Node = terrain if (terrain != null and is_instance_valid(terrain)) else _terrain_ref
	if t_node != null and is_instance_valid(t_node) and t_node.has_method("unregister_wreck_footprint"):
		t_node.call("unregister_wreck_footprint", item["registered_cover_xy"] as Vector2, float(item["cover_radius"]))
	item["cover_registered"] = false


func spawn_detached_part(spec: Dictionary, terrain: Node = null) -> String:
	if terrain != null and is_instance_valid(terrain):
		_terrain_ref = terrain
	if items.size() >= MAX_DEBRIS:
		# Evict oldest settled item first, else oldest active item, AND release its ref-counted wreck_mask!
		var evict_idx: int = 0
		for i in range(items.size()):
			if bool(items[i]["settled"]):
				evict_idx = i
				break
		_release_item_cover(items[evict_idx], terrain)
		items.remove_at(evict_idx)

	var did: String = str(spec.get("id", "debris_%d" % _next_seq))
	_next_seq += 1
	var item := {
		"id": did,
		"asset_id": str(spec.get("asset_id", "default")),
		"part_id": str(spec.get("part_id", "")),
		"pos_vs": spec.get("pos_vs", Vector3.ZERO) as Vector3,
		"quat_vs": (spec.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized(),
		"vel_vs": spec.get("vel_vs", Vector3(12.0, -18.0, 68.0)) as Vector3,
		"ang_vel_vs": spec.get("ang_vel_vs", Vector3(4.5, -3.2, 3.8)) as Vector3,
		"scale": maxf(0.1, float(spec.get("scale", 1.0))),
		"use_team": bool(spec.get("use_team", true)),
		"team_color": spec.get("team_color", Color(0.55, 0.52, 0.48, 1.0)) as Color,
		"damage_level": clampf(float(spec.get("damage_level", 0.9)), 0.0, 1.0),
		"register_cover_on_rest": bool(spec.get("register_cover_on_rest", true)),
		"cover_radius": maxf(2.0, float(spec.get("cover_radius", 10.0))),
		"cover_registered": false,
		"registered_cover_xy": Vector2.ZERO,
		"bounces": 0,
		"splashed_water": false,
		"settled": false,
		"age_sec": 0.0,
	}
	items.append(item)
	return did


func clear(terrain: Node = null) -> void:
	for it in items:
		_release_item_cover(it, terrain)
	items.clear()
	_accum_sec = 0.0


func get_item(debris_id: String) -> Dictionary:
	for it in items:
		if str(it["id"]) == debris_id:
			return it
	return {}


## Lockstep-grade fixed 1/60 s integration (bit-identical landing coordinates across 20 / 30 / 60 / 144 Hz!).
func step(dt_sec: float, terrain: Node = null, env_module: Node = null) -> void:
	if terrain != null and is_instance_valid(terrain):
		_terrain_ref = terrain
	var dt_in: float = clampf(dt_sec, 0.0, 0.1)
	if dt_in <= 0.0 or items.is_empty():
		return
	_accum_sec = minf(_accum_sec + dt_in, FIXED_DT * float(MAX_SUBSTEPS))
	var steps: int = 0
	while _accum_sec >= FIXED_DT - 1e-6 and steps < MAX_SUBSTEPS:
		_accum_sec = maxf(0.0, _accum_sec - FIXED_DT)
		_step_fixed(FIXED_DT, terrain, env_module)
		steps += 1


func _step_fixed(dt: float, terrain: Node, env_module: Node) -> void:
	var has_h: bool = terrain != null and terrain.has_method("sample_height")
	var has_n: bool = terrain != null and terrain.has_method("sample_normal_vs")
	var has_fl: bool = terrain != null and terrain.has_method("is_flooded")
	var water_z: float = float(terrain.get("water_level_z")) if terrain != null else -999.0

	for it in items:
		it["age_sec"] = float(it["age_sec"]) + dt
		if bool(it["settled"]):
			continue

		var pos: Vector3 = it["pos_vs"]
		var vel: Vector3 = it["vel_vs"]
		var ang_v: Vector3 = it["ang_vel_vs"]
		var q: Quaternion = it["quat_vs"]
		var prev_z: float = pos.z

		# 6-DOF deterministic fixed-step ballistic integration
		vel.z -= GRAVITY_Z * dt
		vel *= DRAG_STEP
		pos += vel * dt

		var w_mag: float = ang_v.length()
		if w_mag > 1e-4:
			var dq := Quaternion(ang_v / w_mag, w_mag * dt)
			q = (dq * q).normalized()

		# River / flooded crater splash coupling into `env_wave` + foam burst!
		if (not bool(it["splashed_water"])) and water_z > -900.0 and prev_z >= water_z and pos.z < water_z:
			if has_fl and bool(terrain.call("is_flooded", pos.x, pos.y)):
				it["splashed_water"] = true
				vel *= 0.35
				ang_v *= 0.40
				if env_module != null:
					if env_module.has_method("push_emitter"):
						env_module.call("push_emitter", {
							"pos_vs": Vector3(pos.x, pos.y, water_z),
							"radius": 18.0, "dir_xy": Vector2.ZERO,
							"strength": 1.65, "type": 3, "scorch": 0.0,
						})
					if env_module.has_method("spawn_particles"):
						env_module.call("spawn_particles", {
							"count": 20, "pos_vs": Vector3(pos.x, pos.y, water_z + 1.0),
							"speed": 26.0, "spread_z": 36.0, "life": 1.1, "size": 1,
							"color": Color(0.72, 0.84, 0.88, 1.0),
						})

		# Exact terrain surface bounce & rest settlement
		var gz: float = float(terrain.call("sample_height", pos.x, pos.y)) if has_h else 0.0
		var gn: Vector3 = (terrain.call("sample_normal_vs", pos.x, pos.y) as Vector3) if has_n else Vector3(0.0, 0.0, 1.0)
		if pos.z <= gz + 1.0:
			pos.z = gz + 1.0
			it["bounces"] = int(it["bounces"]) + 1
			var vn: float = vel.dot(gn)
			if vn < -8.0:
				vel = (vel - 1.38 * vn * gn) * 0.72
				ang_v *= 0.62
				if env_module != null and env_module.has_method("push_emitter"):
					env_module.call("push_emitter", {
						"pos_vs": Vector3(pos.x, pos.y, gz),
						"radius": 9.0, "dir_xy": Vector2.ZERO,
						"strength": 0.75, "type": 3, "scorch": 0.65,
					})
			else:
				vel.z = 0.0
				vel *= 0.55
				ang_v *= 0.45

			# Settle cleanly onto terrain normal (flat ground -> pitch=roll=0 -> returns to 2048^2 LRU Impostor!)
			if vel.length() < 6.0 and int(it["bounces"]) >= 1:
				var fwd: Vector3 = q * Vector3(0.0, 1.0, 0.0)
				var rest_yaw: float = atan2(-fwd.x, fwd.y)
				var q_yaw := Quaternion(Vector3(0.0, 0.0, 1.0), rest_yaw)
				var q_slope := Quaternion(Vector3(0.0, 0.0, 1.0), gn.normalized()) if gn.z < 0.9999 else Quaternion.IDENTITY
				q = (q_slope * q_yaw).normalized()
				vel = Vector3.ZERO
				ang_v = Vector3.ZERO
				it["settled"] = true
				if bool(it["register_cover_on_rest"]) and terrain != null and terrain.has_method("register_wreck_footprint"):
					var cover_xy := Vector2(pos.x, pos.y)
					terrain.call("register_wreck_footprint", cover_xy, float(it["cover_radius"]))
					it["cover_registered"] = true
					it["registered_cover_xy"] = cover_xy

		it["pos_vs"] = pos
		it["vel_vs"] = vel
		it["ang_vel_vs"] = ang_v
		it["quat_vs"] = q


## Export active & settled detached parts directly as standard `VoxelWorldBatch3D` entities (`only_part_id`).
func to_batch_entities() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for it in items:
		if str(it["part_id"]).is_empty():
			continue
		out.append({
			"id": str(it["id"]),
			"asset_id": str(it["asset_id"]),
			"only_part_id": str(it["part_id"]),
			"pos_vs": it["pos_vs"],
			"quat_vs": it["quat_vs"],
			"scale": float(it["scale"]),
			"use_team": bool(it["use_team"]),
			"team_color": it["team_color"],
			"damage_level": float(it.get("damage_level", 0.9)),
			"caster_layer": 0,
			"contact_ao": bool(it["settled"]),
			"force_raymarch": not bool(it["settled"]),
			"force_water_reflection": true,
		})
	return out
