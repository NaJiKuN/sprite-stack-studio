@tool
class_name SpriteStackAngleCache2D
extends Node2D

## VoxelStack Studio v1.5.5 — Lazy Quantized Angle-Ring Cache for Path A 2D Sprite-Stacking.
## Bakes quantized yaw angles (`32 / 48 / 72`) on demand into crisp 1:1 ImageTextures using
## symmetric `(w - 1) * 0.5` nearest-neighbor sampling, optional 1px post-stack outline, and
## optional projected ground shadow — turning 48-slice stacks into 1 standard Sprite2D quad
## for weak/mobile GPUs with zero extra SubViewports and zero leaked RIDs.

@export_range(4, 144, 1) var steps: int = 48:
	set(value):
		var nv: int = clampi(value, 4, 144)
		if steps == nv:
			return
		steps = nv
		clear_cache()

@export_range(15.0, 80.0, 0.5) var pitch_deg: float = 45.0:
	set(value):
		if not is_finite(value):
			value = 45.0
		var nv: float = clampf(value, 15.0, 80.0)
		if is_equal_approx(pitch_deg, nv):
			return
		pitch_deg = nv
		clear_cache()

@export_range(0.25, 3.0, 0.05) var z_scale: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		var nv: float = clampf(value, 0.25, 3.0)
		if is_equal_approx(z_scale, nv):
			return
		z_scale = nv
		clear_cache()

@export_range(0, 2, 1) var outline_mode: int = 1:
	set(value):
		var nv: int = clampi(value, 0, 2)
		if outline_mode == nv:
			return
		outline_mode = nv
		clear_cache()

@export var outline_color: Color = Color(0.043, 0.055, 0.078, 1.0):
	set(value):
		outline_color = value
		clear_cache()

@export var include_shadow: bool = true:
	set(value):
		if include_shadow == value:
			return
		include_shadow = value
		clear_cache()

@export var shadow_color: Color = Color(0.0, 0.0, 0.0, 0.36):
	set(value):
		shadow_color = value
		clear_cache()

@export_range(8, 256, 4) var max_cached_angles: int = 72

var _asset_id: String = ""
var _parts_cpu: Array[Dictionary] = []
var _canonical_dz: float = 1.0
var _cache: Dictionary = {} # angle_idx -> {tex: ImageTexture, pivot_px: Vector2, size: Vector2i, last_used: int}
var _use_clock: int = 0
var _hits: int = 0
var _misses: int = 0
var _evictions: int = 0


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		clear_cache()
		_parts_cpu.clear()


func clear_cache() -> void:
	_cache.clear()
	_hits = 0
	_misses = 0
	_evictions = 0
	_use_clock = 0


func get_stats() -> Dictionary:
	return {
		"asset_id": _asset_id,
		"steps": steps,
		"cached_angles": _cache.size(),
		"max_cached_angles": max_cached_angles,
		"hits": _hits,
		"misses": _misses,
		"evictions": _evictions,
	}


func quantize_angle_idx(yaw_deg: float) -> int:
	if not is_finite(yaw_deg):
		return 0
	var wrapped: float = fposmod(yaw_deg, 360.0)
	return int(round((wrapped / 360.0) * float(steps))) % steps


func load_manifest(path: String) -> Error:
	clear_cache()
	_parts_cpu.clear()
	_asset_id = ""
	if path.is_empty() or not FileAccess.file_exists(path):
		return ERR_FILE_NOT_FOUND
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return ERR_PARSE_ERROR
	var meta: Dictionary = parsed
	_asset_id = str(meta.get("asset_id", path.get_file().get_basename()))
	_canonical_dz = maxf(0.1, float(meta.get("canonical_dz", 1.0)))
	var base_dir: String = path.get_base_dir()
	var raw_parts: Variant = meta.get("parts", [])
	if typeof(raw_parts) != TYPE_ARRAY or (raw_parts as Array).is_empty():
		return ERR_INVALID_DATA

	for raw_p in (raw_parts as Array):
		if typeof(raw_p) != TYPE_DICTIONARY:
			continue
		var p: Dictionary = raw_p
		var files_d: Dictionary = p.get("files", p.get("maps", {}))
		var color_rel: String = str(files_d.get("color", ""))
		if color_rel.is_empty():
			continue
		var color_path: String = base_dir.path_join(color_rel)
		if not FileAccess.file_exists(color_path):
			continue
		var img := Image.load_from_file(color_path)
		if img == null or img.is_empty():
			continue
		if img.get_format() != Image.FORMAT_RGBA8:
			img.convert(Image.FORMAT_RGBA8)

		var ss: Array = p.get("slice_size", [int(p.get("slice_w", 16)), int(p.get("slice_h", 16))])
		var sw: int = maxi(1, int(ss[0]))
		var sh: int = maxi(1, int(ss[1]))
		var atlas: Dictionary = p.get("atlas", {})
		var cols: int = maxi(1, int(atlas.get("cols", 1)))
		var rows: int = maxi(1, int(atlas.get("rows", 1)))
		var pad: int = maxi(0, int(atlas.get("cell_padding", 0)))
		var stride_x: int = maxi(sw, int(atlas.get("stride_x", sw + pad)))
		var stride_y: int = maxi(sh, int(atlas.get("stride_y", sh + pad)))
		var img_w: int = img.get_width()
		var img_h: int = img.get_height()
		var ox: int = pad if (pad > 0 and img_w >= cols * sw + (cols + 1) * pad) else 0
		var oy: int = pad if (pad > 0 and img_h >= rows * sh + (rows + 1) * pad) else 0
		var spf: int = maxi(1, int(p.get("slices_per_frame", p.get("slice_count", 1))))
		var piv_arr: Array = p.get("pivot_xy", [float(sw) * 0.5, float(sh) * 0.5])
		var z_lut_raw: Array = atlas.get("z_remap_lut", [])
		var z_lut := PackedInt32Array()
		for v in z_lut_raw:
			z_lut.append(int(v))

		var tr_raw: Array = atlas.get("tight_rects", [])
		var tight_rects: Array[Vector4i] = []
		for r in tr_raw:
			if typeof(r) == TYPE_ARRAY and (r as Array).size() >= 4:
				var ra: Array = r
				tight_rects.append(Vector4i(int(ra[0]), int(ra[1]), int(ra[2]), int(ra[3])))

		var att_arr: Array = p.get("attach_offset_xy", [0.0, 0.0])
		var par_raw: Variant = p.get("parent_id", null)
		var par_id: String = "" if (par_raw == null or str(par_raw).is_empty()) else str(par_raw)
		_parts_cpu.append({
			"id": str(p.get("id", "part")),
			"parent_id": par_id,
			"base_yaw_deg": float(p.get("base_yaw_deg", 0.0)),
			"img": img,
			"sw": sw,
			"sh": sh,
			"cols": cols,
			"origin_x": ox,
			"origin_y": oy,
			"stride_x": stride_x,
			"stride_y": stride_y,
			"spf": spf,
			"z_offset": int(p.get("z_offset", 0)),
			"pivot_xy": Vector2(float(piv_arr[0]), float(piv_arr[1])),
			"attach_xy": Vector2(float(att_arr[0]), float(att_arr[1])),
			"world_attach_xy": Vector2(float(att_arr[0]), float(att_arr[1])),
			"world_base_yaw_deg": float(p.get("base_yaw_deg", 0.0)),
			"z_lut": z_lut,
			"tight_rects": tight_rects,
		})

	# Resolve cumulative parent_id attach_offset_xy & base_yaw_deg for hierarchical rigs
	var idx_by_id: Dictionary = {}
	for i in range(_parts_cpu.size()):
		idx_by_id[str(_parts_cpu[i]["id"])] = i
	var resolved: Array[bool] = []
	resolved.resize(_parts_cpu.size())
	resolved.fill(false)
	for i in range(_parts_cpu.size()):
		var chain: Array[int] = []
		var cur: int = i
		var guard: int = 0
		while cur >= 0 and not resolved[cur] and guard < 32:
			chain.append(cur)
			var pid_s: String = str(_parts_cpu[cur]["parent_id"])
			cur = int(idx_by_id.get(pid_s, -1)) if not pid_s.is_empty() else -1
			guard += 1
		for k in range(chain.size() - 1, -1, -1):
			var ci: int = chain[k]
			var pc: Dictionary = _parts_cpu[ci]
			var pid_s2: String = str(pc["parent_id"])
			var pi: int = int(idx_by_id.get(pid_s2, -1)) if not pid_s2.is_empty() else -1
			if pi >= 0 and pi != ci and resolved[pi]:
				var pp: Dictionary = _parts_cpu[pi]
				var pyaw: float = deg_to_rad(float(pp["world_base_yaw_deg"]))
				var att_loc: Vector2 = pc["attach_xy"]
				var rot_att := Vector2(att_loc.x * cos(pyaw) - att_loc.y * sin(pyaw), att_loc.x * sin(pyaw) + att_loc.y * cos(pyaw))
				pc["world_attach_xy"] = (pp["world_attach_xy"] as Vector2) + rot_att
				pc["world_base_yaw_deg"] = float(pp["world_base_yaw_deg"]) + float(pc["base_yaw_deg"])
			else:
				pc["world_attach_xy"] = pc["attach_xy"]
				pc["world_base_yaw_deg"] = float(pc["base_yaw_deg"])
			resolved[ci] = true

	return OK if not _parts_cpu.is_empty() else ERR_INVALID_DATA


func _evict_if_needed() -> void:
	while _cache.size() >= maxi(1, max_cached_angles):
		var oldest_key: int = -1
		var oldest_tick: int = 2147483647
		for k in _cache.keys():
			var lt: int = int((_cache[k] as Dictionary).get("last_used", 0))
			if lt < oldest_tick:
				oldest_tick = lt
				oldest_key = int(k)
		if oldest_key >= 0:
			_cache.erase(oldest_key)
			_evictions += 1
		else:
			break


func _bake_angle_entry(angle_idx: int) -> Dictionary:
	var yaw_rad: float = (float(angle_idx) / float(steps)) * TAU
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var pitch_rad: float = deg_to_rad(pitch_deg)
	var squash_y: float = sin(pitch_rad)
	var step_z: float = _canonical_dz * z_scale * cos(pitch_rad)

	var min_z: int = 0
	var max_z: int = 1
	var max_r: float = 8.0
	for p in _parts_cpu:
		var zo: int = int(p["z_offset"])
		var spf: int = int(p["spf"])
		min_z = mini(min_z, zo)
		max_z = maxi(max_z, zo + spf)
		var sw: float = float(p["sw"])
		var sh: float = float(p["sh"])
		var piv: Vector2 = p["pivot_xy"]
		var att: Vector2 = p["world_attach_xy"]
		var r_p: float = att.length() + Vector2(maxf(piv.x, sw - piv.x), maxf(piv.y, sh - piv.y)).length()
		max_r = maxf(max_r, r_p)

	var sh_pad_x: int = int(ceilf(float(maxi(1, max_z)) * 0.45)) if include_shadow else 0
	var pad: int = 4 + (1 if outline_mode > 0 else 0)
	var half_w: int = int(ceilf(max_r)) + sh_pad_x + pad
	var up_h: int = int(ceilf(max_r * squash_y + float(maxi(1, max_z)) * step_z)) + pad
	var down_h: int = int(ceilf(max_r * squash_y + float(maxi(0, -min_z)) * step_z)) + sh_pad_x + pad
	var buf_w: int = maxi(8, half_w * 2)
	var buf_h: int = maxi(8, up_h + down_h)
	var cx: float = float(half_w)
	var cy: float = float(up_h)

	var out_img := Image.create(buf_w, buf_h, false, Image.FORMAT_RGBA8)
	out_img.fill(Color(0.0, 0.0, 0.0, 0.0))

	var occ := PackedByteArray()
	occ.resize(buf_w * buf_h)
	var sh_mask := PackedByteArray()
	if include_shadow:
		sh_mask.resize(buf_w * buf_h)

	var sub_draws: int = clampi(int(ceilf(step_z / 0.85)), 1, 4) if step_z > 0.001 else 1

	for z in range(min_z, max_z):
		for p in _parts_cpu:
			var local_z: int = z - int(p["z_offset"])
			var spf: int = int(p["spf"])
			if local_z < 0 or local_z >= spf:
				continue
			var z_lut: PackedInt32Array = p["z_lut"]
			var phys_idx: int = z_lut[local_z] if (local_z < z_lut.size()) else local_z
			var trs: Array = p["tight_rects"]
			var tx: int = 0
			var ty: int = 0
			var tw: int = int(p["sw"])
			var th: int = int(p["sh"])
			if phys_idx >= 0 and phys_idx < trs.size():
				var tr: Vector4i = trs[phys_idx]
				if tr.z <= 0 or tr.w <= 0:
					continue
				tx = tr.x
				ty = tr.y
				tw = tr.z
				th = tr.w

			var cols: int = int(p["cols"])
			var cell_x: int = int(p["origin_x"]) + (phys_idx % cols) * int(p["stride_x"])
			var cell_y: int = int(p["origin_y"]) + (phys_idx / cols) * int(p["stride_y"])
			var src_img: Image = p["img"]
			var src_w: int = src_img.get_width()
			var src_h: int = src_img.get_height()
			var piv_p: Vector2 = p["pivot_xy"]
			# Symmetric CPU rotation center: pivot_xy - 0.5 == (w - 1) * 0.5 for centered parts
			var sym_cx: float = piv_p.x - 0.5
			var sym_cy: float = piv_p.y - 0.5
			var att: Vector2 = p["world_attach_xy"]
			var ax: float = att.x * cos_y - att.y * sin_y
			var ay: float = (att.x * sin_y + att.y * cos_y) * squash_y
			var p_yaw: float = yaw_rad + deg_to_rad(float(p["world_base_yaw_deg"]))
			var p_cos: float = cos(p_yaw)
			var p_sin: float = sin(p_yaw)

			var min_bx: int = maxi(0, int(floor(cx + ax - max_r)))
			var max_bx: int = mini(buf_w - 1, int(ceil(cx + ax + max_r)))
			var base_sy: float = cy + ay - float(z) * step_z
			var min_by: int = maxi(0, int(floor(base_sy - max_r * squash_y - step_z)))
			var max_by: int = mini(buf_h - 1, int(ceil(base_sy + max_r * squash_y + 1.0)))

			for s in range(sub_draws):
				var sub_off: float = (float(s) / float(sub_draws)) * step_z
				var draw_y: float = base_sy - sub_off
				for py in range(min_by, max_by + 1):
					var ry: float = (float(py) - draw_y) / maxf(0.08, squash_y)
					for px in range(min_bx, max_bx + 1):
						var rx: float = float(px) - (cx + ax)
						var lx: int = int(round(rx * p_cos + ry * p_sin + sym_cx))
						var ly: int = int(round(-rx * p_sin + ry * p_cos + sym_cy))
						if lx < tx or ly < ty or lx >= tx + tw or ly >= ty + th:
							continue
						var gx: int = cell_x + lx
						var gy: int = cell_y + ly
						if gx < 0 or gy < 0 or gx >= src_w or gy >= src_h:
							continue
						var col: Color = src_img.get_pixel(gx, gy)
						if col.a >= 0.5:
							out_img.set_pixel(px, py, Color(col.r, col.g, col.b, 1.0))
							occ[py * buf_w + px] = 1
							if include_shadow and s == 0:
								var shx: int = int(round(float(px) + float(maxi(0, z)) * 0.35 + 2.0))
								var shy: int = int(round(cy + ay + (float(py) - draw_y) + float(maxi(0, z)) * 0.18 + 2.0))
								if shx >= 0 and shx < buf_w and shy >= 0 and shy < buf_h:
									sh_mask[shy * buf_w + shx] = 1

	# Composite non-double-darkened shadow strictly behind opaque silhouette
	if include_shadow:
		for py in range(buf_h):
			var row: int = py * buf_w
			for px in range(buf_w):
				if occ[row + px] == 0 and sh_mask[row + px] != 0:
					out_img.set_pixel(px, py, shadow_color)

	# Post-stack crisp 4n/8n outline strictly outside opaque silhouette
	if outline_mode > 0:
		var dirs: Array[Vector2i] = [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]
		if outline_mode == 2:
			dirs.append_array([Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1)])
		for py in range(1, buf_h - 1):
			var row: int = py * buf_w
			for px in range(1, buf_w - 1):
				if occ[row + px] != 0:
					continue
				var near: bool = false
				for d in dirs:
					if occ[(py + d.y) * buf_w + (px + d.x)] != 0:
						near = true
						break
				if near:
					out_img.set_pixel(px, py, outline_color)

	var tex := ImageTexture.create_from_image(out_img)
	return {
		"tex": tex,
		"pivot_px": Vector2(cx, cy),
		"size": Vector2i(buf_w, buf_h),
		"angle_idx": angle_idx,
		"last_used": _use_clock,
	}


func get_angle_entry(yaw_deg: float) -> Dictionary:
	if _parts_cpu.is_empty():
		return {}
	_use_clock += 1
	var idx: int = quantize_angle_idx(yaw_deg)
	if _cache.has(idx):
		_hits += 1
		var hit_entry: Dictionary = _cache[idx]
		hit_entry["last_used"] = _use_clock
		return {
			"tex": hit_entry["tex"],
			"pivot_px": hit_entry["pivot_px"],
			"size": hit_entry["size"],
			"angle_idx": idx,
			"cache_hit": true,
		}
	_misses += 1
	_evict_if_needed()
	var baked: Dictionary = _bake_angle_entry(idx)
	_cache[idx] = baked
	return {
		"tex": baked["tex"],
		"pivot_px": baked["pivot_px"],
		"size": baked["size"],
		"angle_idx": idx,
		"cache_hit": false,
	}


func prewarm_angles(count: int = -1) -> int:
	if _parts_cpu.is_empty():
		return 0
	var n: int = steps if count <= 0 else mini(count, steps)
	var baked_n: int = 0
	for i in range(n):
		var deg: float = (float(i) / float(n)) * 360.0
		var e: Dictionary = get_angle_entry(deg)
		if not e.is_empty():
			baked_n += 1
	return baked_n


## Bind cached 1-Quad texture onto a standard Sprite2D with exact pivot alignment.
func apply_to_sprite(sprite: Sprite2D, yaw_deg: float, pixel_scale: float = 2.0) -> Dictionary:
	var entry: Dictionary = get_angle_entry(yaw_deg)
	if entry.is_empty() or sprite == null or not is_instance_valid(sprite):
		return entry
	sprite.texture = entry["tex"]
	sprite.centered = false
	sprite.offset = -(entry["pivot_px"] as Vector2)
	sprite.scale = Vector2(pixel_scale, pixel_scale)
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	return entry
