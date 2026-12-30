@tool
class_name VoxelAtlasLRU
extends RefCounted

## VoxelStack Studio v1.0 — Godot 4.3+ Pure-CPU Bucketed Fixed-Tile Slabs 2048² LRU & Two-Stage Culler
##
## 100% CPU-testable in `--headless` (Dummy renderer) with exact parity to `runtime/voxel_atlas_lru.js`:
## - 2048×2048 pages subdivided into 16 Super-Blocks of 512×512.
## - Fixed tile tiers: 64 / 96 / 128 / 192 / 256 px (including 1px transparent gutter)
##   guaranteeing O(1) allocation, O(1) LRU eviction, and 0% fragmentation.
## - View-Relative Impostor keys & Sun-Relative Shadow keys -> 0% invalidation on camera rotation.
## - Two-Stage Frustum Culling (Bounding Sphere -> Projected Screen AABB) before LRU lookup.

const ATLAS_PAGE_SIZE := 2048
const SUPER_BLOCK_SIZE := 512
const SUPER_BLOCKS_PER_AXIS := 4
const SUPER_BLOCKS_PER_PAGE := 16
const GUTTER_PX := 1
const SLAB_TIERS := [32, 64, 96, 128, 192, 256]

var max_pages: int = 4
var max_bake_cells_per_frame: int = 8
var max_bake_ms_per_frame: float = 1.5

var pages: Array[Dictionary] = []
var _by_key: Dictionary = {} # key -> slot dict
var _tiers: Dictionary = {}  # tier int -> { head, tail, free: Array, count: int, capacity: int }

var _frame_baked_cells: int = 0
var _frame_bake_ms: float = 0.0

var stats: Dictionary = {
	"hits": 0,
	"misses": 0,
	"evictions": 0,
	"bakes": 0,
	"deferred_to_raymarch": 0,
	"culled_stage1": 0,
	"culled_stage2": 0,
	"pages_allocated": 0,
	"super_blocks_allocated": 0,
	"super_blocks_recycled": 0,
}

var _on_create_page: Callable = Callable()
var _on_destroy_page: Callable = Callable()


func _init(
	p_max_pages: int = 4,
	p_max_bake_cells: int = 8,
	p_max_bake_ms: float = 1.5,
	p_on_create_page: Callable = Callable(),
	p_on_destroy_page: Callable = Callable()
) -> void:
	max_pages = maxi(1, p_max_pages)
	max_bake_cells_per_frame = maxi(1, p_max_bake_cells)
	max_bake_ms_per_frame = maxf(0.1, p_max_bake_ms)
	_on_create_page = p_on_create_page
	_on_destroy_page = p_on_destroy_page
	_reset_tiers()


func _reset_tiers() -> void:
	_tiers.clear()
	for tier in SLAB_TIERS:
		_tiers[tier] = {
			"head": null,
			"tail": null,
			"free": [],
			"count": 0,
			"capacity": 0,
		}


static func select_slab_tier(cell_w: float, cell_h: float) -> int:
	var need: int = int(ceil(maxf(cell_w, cell_h))) + 2 * GUTTER_PX
	for tier in SLAB_TIERS:
		if need <= tier:
			return tier
	return 256


static func resolve_facing_count(radius_px: float, is_static: bool = false, adaptive: bool = false, is_animated: bool = false) -> int:
	if is_static:
		return 384
	if is_animated:
		# Exact divisors of 384 -> 0.0000 deg rel_yaw_384 drift!
		if radius_px <= 18.0:
			return 16
		if radius_px <= 28.0:
			return 24
		return 32
	if not adaptive:
		return 48
	if radius_px <= 18.0:
		return 32
	if radius_px <= 36.0:
		return 48
	return 64


static func quantize_facing_rad(angle_rad: float, n_facings: int) -> Dictionary:
	var n: int = maxi(1, n_facings)
	var step: float = TAU / float(n)
	var wrapped: float = fposmod(angle_rad, TAU)
	var idx: int = int(round(wrapped / step)) % n
	return {
		"idx": idx,
		"snapped_rad": float(idx) * step,
		"step_rad": step,
	}


static func make_impostor_key(asset_id: String, part_id: String, rel_facing_idx: int, elev_deg: float, state_id: int = 0) -> String:
	var elev_bucket: int = int(round(elev_deg * 2.0))
	if state_id == 0:
		return "imp|%s|%s|%d|%d" % [asset_id, part_id, rel_facing_idx, elev_bucket]
	return "imp|%s|%s|%d|%d|s%d" % [asset_id, part_id, rel_facing_idx, elev_bucket, state_id]


static func make_shadow_key(asset_id: String, part_id: String, sun_rel_facing_idx: int, sun_elev_deg: float, state_id: int = 0) -> String:
	var elev_bucket: int = int(round(sun_elev_deg))
	if state_id == 0:
		return "shd|%s|%s|%d|%d" % [asset_id, part_id, sun_rel_facing_idx, elev_bucket]
	return "shd|%s|%s|%d|%d|s%d" % [asset_id, part_id, sun_rel_facing_idx, elev_bucket, state_id]


## Two-Stage Frustum Culling (Stage 1 Bounding Sphere -> Stage 2 Projected Cell AABB).
static func cull_part_two_stage(
	world_pos_vs: Vector3,
	bounding_radius: float,
	cell_half_w: float,
	cell_half_h: float,
	cam_center_xy: Vector2,
	cam_yaw_rad: float,
	cam_elev_rad: float,
	view_half_w: float,
	view_half_h: float,
	expand_l: float = 0.0,
	expand_r: float = 0.0,
	expand_t: float = 0.0,
	expand_b: float = 0.0
) -> Dictionary:
	var dx: float = world_pos_vs.x - cam_center_xy.x
	var dy: float = world_pos_vs.y - cam_center_xy.y
	var cy: float = cos(cam_yaw_rad)
	var sy: float = sin(cam_yaw_rad)
	var rx: float = dx * cy - dy * sy
	var ry: float = dx * sy + dy * cy

	var sin_e: float = maxf(0.15, sin(cam_elev_rad))
	var cos_e: float = cos(cam_elev_rad)
	var sx: float = rx
	var sy_up: float = -ry * sin_e + world_pos_vs.z * cos_e

	var min_x: float = -view_half_w - expand_l
	var max_x: float = view_half_w + expand_r
	var min_y: float = -view_half_h - expand_b
	var max_y: float = view_half_h + expand_t

	# Stage 1: Coarse Bounding Sphere reject
	var r: float = maxf(4.0, bounding_radius)
	if (sx + r < min_x) or (sx - r > max_x) or (sy_up + r < min_y) or (sy_up - r > max_y):
		return {"visible": false, "stage_culled": 1, "screen_x": sx, "screen_y": sy_up}

	# Stage 2: Tight projected cell AABB reject
	if (sx + cell_half_w < min_x) or (sx - cell_half_w > max_x) or (sy_up + cell_half_h < min_y) or (sy_up - cell_half_h > max_y):
		return {"visible": false, "stage_culled": 2, "screen_x": sx, "screen_y": sy_up}

	return {"visible": true, "stage_culled": 0, "screen_x": sx, "screen_y": sy_up}


func begin_frame() -> void:
	_frame_baked_cells = 0
	_frame_bake_ms = 0.0


func record_bake_duration(ms: float) -> void:
	_frame_baked_cells += 1
	_frame_bake_ms += maxf(0.0, ms)
	stats["bakes"] = int(stats["bakes"]) + 1


func has_bake_budget() -> bool:
	return _frame_baked_cells < max_bake_cells_per_frame and _frame_bake_ms < max_bake_ms_per_frame


func has_key(key: String) -> bool:
	return _by_key.has(key)


func peek(key: String) -> Variant:
	return _by_key.get(key, null)


func _unlink_lru(tier_obj: Dictionary, node: Dictionary) -> void:
	var prev_n = node["prev"]
	var next_n = node["next"]
	if prev_n != null:
		prev_n["next"] = next_n
	elif tier_obj["head"] == node:
		tier_obj["head"] = next_n
	if next_n != null:
		next_n["prev"] = prev_n
	elif tier_obj["tail"] == node:
		tier_obj["tail"] = prev_n
	node["prev"] = null
	node["next"] = null


func _touch_lru(tier_obj: Dictionary, node: Dictionary) -> void:
	if tier_obj["head"] == node:
		return
	_unlink_lru(tier_obj, node)
	node["prev"] = null
	node["next"] = tier_obj["head"]
	if tier_obj["head"] != null:
		tier_obj["head"]["prev"] = node
	tier_obj["head"] = node
	if tier_obj["tail"] == null:
		tier_obj["tail"] = node


func _allocate_page() -> Variant:
	if pages.size() >= max_pages:
		return null
	var page_id: int = pages.size()
	var gpu_handle = _on_create_page.call(page_id) if _on_create_page.is_valid() else null
	var sbs: Array[Dictionary] = []
	sbs.resize(SUPER_BLOCKS_PER_PAGE)
	for sb_idx in range(SUPER_BLOCKS_PER_PAGE):
		sbs[sb_idx] = {
			"sb_idx": sb_idx,
			"x": (sb_idx % SUPER_BLOCKS_PER_AXIS) * SUPER_BLOCK_SIZE,
			"y": (sb_idx / SUPER_BLOCKS_PER_AXIS) * SUPER_BLOCK_SIZE,
			"tier": 0,
			"used": 0,
		}
	var page := {
		"id": page_id,
		"gpu_handle": gpu_handle,
		"super_blocks": sbs,
	}
	pages.append(page)
	stats["pages_allocated"] = pages.size()
	return page


func _allocate_super_block_for_tier(tier: int) -> bool:
	var target_page = null
	var target_sb = null
	for page in pages:
		for sb in page["super_blocks"]:
			if int(sb["tier"]) == 0:
				target_page = page
				target_sb = sb
				break
		if target_sb != null:
			break

	if target_sb == null:
		target_page = _allocate_page()
		if target_page != null:
			target_sb = target_page["super_blocks"][0]

	# Atomic Super-Block Recycling: reclaim any completely empty (used == 0) SB from another tier!
	if target_sb == null:
		for page in pages:
			for sb in page["super_blocks"]:
				var old_t: int = int(sb["tier"])
				if old_t != 0 and old_t != tier and int(sb.get("used", 0)) == 0:
					target_page = page
					target_sb = sb
					var old_tier_obj: Dictionary = _tiers[old_t]
					var pid_t: int = int(page["id"])
					var sbi_t: int = int(sb["sb_idx"])
					var kept: Array = []
					var removed_cnt: int = 0
					for s_free in old_tier_obj["free"]:
						if int(s_free["page_id"]) == pid_t and int(s_free["sb_idx"]) == sbi_t:
							removed_cnt += 1
						else:
							kept.append(s_free)
					old_tier_obj["free"] = kept
					old_tier_obj["capacity"] = maxi(0, int(old_tier_obj["capacity"]) - removed_cnt)
					stats["super_blocks_recycled"] = int(stats["super_blocks_recycled"]) + 1
					break
			if target_sb != null:
				break

	if target_sb == null:
		return false

	target_sb["tier"] = tier
	target_sb["used"] = 0
	stats["super_blocks_allocated"] = int(stats["super_blocks_allocated"]) + 1

	var cols: int = SUPER_BLOCK_SIZE / tier
	var usable: int = tier - 2 * GUTTER_PX
	var tier_obj: Dictionary = _tiers[tier]
	var free_arr: Array = tier_obj["free"]
	for row in range(cols):
		for col in range(cols):
			var ox: int = int(target_sb["x"]) + col * tier
			var oy: int = int(target_sb["y"]) + row * tier
			free_arr.append({
				"key": "",
				"page_id": int(target_page["id"]),
				"sb_idx": int(target_sb["sb_idx"]),
				"tier": tier,
				"outer_x": ox,
				"outer_y": oy,
				"outer_size": tier,
				"x": ox + GUTTER_PX,
				"y": oy + GUTTER_PX,
				"usable_size": usable,
				"cell_w": usable,
				"cell_h": usable,
				"z_min_phys": 0.0,
				"center_offset_x": float(usable) * 0.5,
				"center_offset_y": float(usable) * 0.5,
				"shd_offset_u": 0.0,
				"shd_offset_v": 0.0,
				"prev": null,
				"next": null,
			})
			tier_obj["capacity"] = int(tier_obj["capacity"]) + 1
	return true


## Look up a cached slot; if absent, allocate/evict O(1) slot if per-frame budget permits.
## Returns `{ status: "hit"|"bake_now"|"defer_raymarch", slot: Dictionary|null }`.
func acquire(key: String, cell_w: float, cell_h: float) -> Dictionary:
	var req_px: int = int(ceil(maxf(cell_w, cell_h)))
	var max_usable: int = int(SLAB_TIERS[SLAB_TIERS.size() - 1]) - 2 * GUTTER_PX
	if req_px > max_usable:
		# Shadow keys have no raymarch fallback in VoxelWorldBatch3D; clamp to max tier usable size
		# so oversize shadows still allocate and hit cache cleanly without invalidation churn.
		if key.begins_with("shd|"):
			req_px = max_usable
		else:
			stats["deferred_to_raymarch"] = int(stats["deferred_to_raymarch"]) + 1
			return {"status": "defer_raymarch", "slot": null}

	if _by_key.has(key):
		var existing: Dictionary = _by_key[key]
		if int(existing.get("usable_size", 0)) >= req_px:
			stats["hits"] = int(stats["hits"]) + 1
			_touch_lru(_tiers[int(existing["tier"])], existing)
			return {"status": "hit", "slot": existing}
		if not has_bake_budget():
			stats["misses"] = int(stats["misses"]) + 1
			stats["deferred_to_raymarch"] = int(stats["deferred_to_raymarch"]) + 1
			return {"status": "defer_raymarch", "slot": null}
		invalidate_key(key)

	stats["misses"] = int(stats["misses"]) + 1
	if not has_bake_budget():
		stats["deferred_to_raymarch"] = int(stats["deferred_to_raymarch"]) + 1
		return {"status": "defer_raymarch", "slot": null}

	var tier: int = select_slab_tier(cell_w, cell_h)
	var tier_obj: Dictionary = _tiers[tier]
	var free_arr: Array = tier_obj["free"]
	var slot = null

	if not free_arr.is_empty():
		slot = free_arr.pop_back()
		tier_obj["count"] = int(tier_obj["count"]) + 1
		var sb_ref: Dictionary = pages[int(slot["page_id"])]["super_blocks"][int(slot["sb_idx"])]
		sb_ref["used"] = int(sb_ref["used"]) + 1
	elif _allocate_super_block_for_tier(tier):
		slot = free_arr.pop_back()
		tier_obj["count"] = int(tier_obj["count"]) + 1
		var sb_ref: Dictionary = pages[int(slot["page_id"])]["super_blocks"][int(slot["sb_idx"])]
		sb_ref["used"] = int(sb_ref["used"]) + 1
	elif tier_obj["tail"] != null:
		# Strictly O(1) LRU eviction inside exact same slab tier -> 0% fragmentation!
		slot = tier_obj["tail"]
		_unlink_lru(tier_obj, slot)
		var old_key: String = str(slot["key"])
		if not old_key.is_empty():
			_by_key.erase(old_key)
		stats["evictions"] = int(stats["evictions"]) + 1
	else:
		stats["deferred_to_raymarch"] = int(stats["deferred_to_raymarch"]) + 1
		return {"status": "defer_raymarch", "slot": null}

	slot["key"] = key
	slot["cell_w"] = mini(int(slot["usable_size"]), maxi(1, int(ceil(cell_w))))
	slot["cell_h"] = mini(int(slot["usable_size"]), maxi(1, int(ceil(cell_h))))
	_by_key[key] = slot
	_touch_lru(tier_obj, slot)
	return {"status": "bake_now", "slot": slot}


func invalidate_key(key: String) -> bool:
	if not _by_key.has(key):
		return false
	var slot: Dictionary = _by_key[key]
	var tier_obj: Dictionary = _tiers[int(slot["tier"])]
	_unlink_lru(tier_obj, slot)
	slot["key"] = ""
	tier_obj["free"].append(slot)
	tier_obj["count"] = maxi(0, int(tier_obj["count"]) - 1)
	var pid_i: int = int(slot["page_id"])
	var sbi_i: int = int(slot["sb_idx"])
	if pid_i >= 0 and pid_i < pages.size():
		var sb_ref: Dictionary = pages[pid_i]["super_blocks"][sbi_i]
		sb_ref["used"] = maxi(0, int(sb_ref["used"]) - 1)
	_by_key.erase(key)
	return true


func invalidate_prefix(prefix: String) -> int:
	var removed: int = 0
	var to_drop: Array[String] = []
	for k in _by_key.keys():
		if str(k).begins_with(prefix):
			to_drop.append(str(k))
	for k in to_drop:
		if invalidate_key(k):
			removed += 1
	return removed


func invalidate_part(asset_id: String, part_id: String) -> int:
	var n1: int = invalidate_prefix("imp|%s|%s|" % [asset_id, part_id])
	var n2: int = invalidate_prefix("shd|%s|%s|" % [asset_id, part_id])
	return n1 + n2


func get_telemetry() -> Dictionary:
	var used_slots: int = 0
	var total_slots: int = 0
	var tier_occ: Dictionary = {}
	for tier in SLAB_TIERS:
		var t: Dictionary = _tiers[tier]
		used_slots += int(t["count"])
		total_slots += int(t["capacity"])
		tier_occ[tier] = {"used": int(t["count"]), "capacity": int(t["capacity"])}
	var hits: int = int(stats["hits"])
	var misses: int = int(stats["misses"])
	var hit_rate: float = float(hits) / float(hits + misses) if (hits + misses) > 0 else 1.0
	var page_sbs: Array = []
	for p in pages:
		var row: Array[int] = []
		for sb in p["super_blocks"]:
			row.append(int(sb["tier"]))
		page_sbs.append(row)
	var out: Dictionary = stats.duplicate()
	out["used_slots"] = used_slots
	out["total_slots"] = total_slots
	out["hit_rate"] = hit_rate
	out["tier_occupancy"] = tier_occ
	out["page_super_blocks"] = page_sbs
	return out


func clear() -> void:
	_by_key.clear()
	_reset_tiers()
	if _on_destroy_page.is_valid():
		for p in pages:
			_on_destroy_page.call(p["gpu_handle"])
	pages.clear()
	stats["pages_allocated"] = 0
	stats["super_blocks_allocated"] = 0
	stats["super_blocks_recycled"] = 0
