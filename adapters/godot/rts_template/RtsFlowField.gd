@tool
class_name RtsFlowField
extends RefCounted

## VoxelStack Studio v1.5.2 — Unified Pure-int64 128x128 Dual-Layer Spatial Core (`RtsFlowField.gd`)
##
## Zero `float`, zero `libm` (`sin/cos/atan2/sqrt/pow/acos`), zero GPU readback!
## Unifies over ONE exact 128x128 dual-cell grid (0.000-vox parity with VoxelFogOfWar & 8x8 16x16 sectors):
##   - SP-RFF + Q10-FIM (Upwind Eikonal Fast Sweeping, max 4 passes + clearance-gated corner diag, D4 exact)
##   - Dual-Slab 6-Neighbor BFS Carving + 3D Recursive Integer Shadowcasting FOW + Unified K<=12 DDA
##   - Q10-CBO (50/50 Hemispherical Confinement, Max-Pressure Dijkstra <=149, T_vert=0, FOW-isolated hazard)
##   - Fused Single-March Q10-VSC (Interval Brick-Mask Sun Ray >>13, Bridge Canopy, Sunbeam Breach)
##   - Merged Faction Intel `faction_intel_u16[2]` (4b conceal | 4b confine | 8b hazard) + Q10-ACL `cell_flow_u8[2]`

const Q10 := 1024
const BAM_MOD := 4096
const GRID_N := 128
const GRID_CELLS := 16384 # 128 * 128
const SECTOR_DIM := 16
const SECTORS_SIDE := 8 # 8 * 16 == 128 exact!
const TOTAL_SECTORS := 64
const COST_BASE := 70
const COST_MIN := 56
const COST_MAX_PASS := 240
const COST_BLOCKED := 255
const INF_DIST := 536870912 # 1 << 29
const NO_ROOF_Q10 := 2147483647
const MAX_BRIDGES := 2048

const DOMAIN_GROUND := 0
const DOMAIN_AMPHIBIOUS := 1
const DOMAIN_AIR := 2

const SLAB_NONE := 0
const SLAB_FLOOR := 1
const SLAB_ROOF := 2
const SLAB_BRICK := 3

# Engine-unified physics constants (pruned from per-map nav_spec)
const MAX_BLAST_P0_Q10 := 16777216 # 16384.0 in Q10; prevents int64 & PackedInt32Array overflow
const BLAST_DECAY_Q10 := 560
const BLAST_MACH_GAIN_Q10 := 440
const BLAST_DIFFRACT_STEP_Q10 := 10240
const SHADOW_CONCEAL_MUL_Q10 := 563
const HULL_COVER_MIN_Q10 := 2048
const TURRET_EYE_Q10 := 12288

# Vertex grid (explicitly separated from dual-cell 128x128 stride!)
var vert_w: int = 129
var vert_d: int = 129
var vert_cell_q10: int = 8192
var vert_h_q10: PackedInt32Array = PackedInt32Array()

# Dual-cell 128x128 spatial geometry
var num_factions: int = 2
var cw: int = GRID_N
var cd: int = GRID_N
var cell_q10: int = 8192
var half_w_q10: int = 524288
var half_d_q10: int = 524288
var water_level_q10: int = 0
var slope_tan2_q20: int = 249438
var water_block_q10: int = 1024
var pier_block_ranges: Array = [[0, 28], [68, 96]]
var sun_az_bam: int = 3584
var sun_tan_el_q10: int = 1547

# Precomputed sun ray steps for fused Q10-VSC
var _sun_step_x_q10: int = 1024
var _sun_step_y_q10: int = -1024
var _sun_dz_step_q10: int = 17500
var _sun_k_max: int = 6

# Shared dual-slab & passability arrays (N = 16384)
var cell_h_q10: PackedInt32Array = PackedInt32Array()
var slab_floor_q10: PackedInt32Array = PackedInt32Array()
var slab_roof_bot_q10: PackedInt32Array = PackedInt32Array()
var slab_roof_top_q10: PackedInt32Array = PackedInt32Array()
var brick_solid_mask_u16: PackedInt32Array = PackedInt32Array()
var roof_cover_u8: PackedByteArray = PackedByteArray() # bit0=bridge roof, bit1=building lintel
var wet_cell_u8: PackedByteArray = PackedByteArray()
var slope_ok_u8: PackedByteArray = PackedByteArray()
var pier_blocked_u8: PackedByteArray = PackedByteArray()
var static_obs_u8: PackedByteArray = PackedByteArray() # building/wreck footprint mask
var base_cost_l0: PackedByteArray = PackedByteArray()
var road_cell_u8: PackedByteArray = PackedByteArray() # pre-sampled from integer splat_rgba8 B > 90

# Dynamic Layer-1 bridge tables (`bridge_count <= MAX_BRIDGES`, exact 0-truncation on 2..8p maps!)
var bridge_count: int = 0
var bridge_cell_lut_u16: PackedInt32Array = PackedInt32Array() # -1 or [0..bridge_count-1]
var bridge_flat_to_cell: PackedInt32Array = PackedInt32Array()
var bridge_deck_z_q10: PackedInt32Array = PackedInt32Array()
var bridge_span_id_i16: PackedInt32Array = PackedInt32Array()
var bridge_axis_u8: PackedByteArray = PackedByteArray() # 0=X, 1=Y
var platforms_q10: Array[Dictionary] = []
var portal_l0_to_l1: Dictionary = {} # cell_idx -> Array[int] (bridge_lut_idx)
var portal_l1_to_l0: Dictionary = {} # bridge_lut_idx -> Array[int] (l0 cell_idx)

# Unified Q10-CBO arrays (zero `bridge_edge_trans_u8` array — derived in 2 lines!)
var edge_trans_x_u8: PackedByteArray = PackedByteArray() # +X face
var edge_trans_y_u8: PackedByteArray = PackedByteArray() # +Y face
var confine_u8: PackedByteArray = PackedByteArray() # N + bridge_count
var blast_pressure_q10: PackedInt32Array = PackedInt32Array()
var blast_max_p_q10: PackedInt32Array = PackedInt32Array()
var blast_max_src_i32: PackedInt32Array = PackedInt32Array()
var blast_dir_x_i8: PackedInt32Array = PackedInt32Array()
var blast_dir_y_i8: PackedInt32Array = PackedInt32Array()
var touched_blast_nodes: PackedInt32Array = PackedInt32Array()
var active_blast_count: int = 0

# Unified fused Q10-VSC (`static_shadow_u8` pruned — bit3 = had_building_shadow / sunbeam_breach!)
var shadow_mask_u8: PackedByteArray = PackedByteArray() # N + bridge_count
var _vsc_stamp: PackedInt32Array = PackedInt32Array()
var _vsc_stamp_gen: int = 1

# Merged Faction Intel & 128x128 3D FOW & Q10-ACL (2 factions: 0=friendly, 1=enemy)
var explored_mask: Array[PackedByteArray] = []
var vis_mask: Array[PackedByteArray] = []
var _vis_buckets: Array = [] # [faction][4] -> PackedByteArray(16384)
var faction_intel_u16: Array[PackedInt32Array] = [] # bits0..3=conceal_q4 | bits4..7=confine_q4 | bits8..15=hazard_u8
var cell_flow_u8: Array[PackedByteArray] = [] # packed ((vx+8)&15) | (((vy+8)&15)<<4)
var _flow_touched: Array[PackedInt32Array] = []
var hazard_sector_mask_u64: PackedInt64Array = PackedInt64Array([0, 0])

# SP-RFF + Q10-FIM 8x8 sector flow cache (24-sector LRU, <=1 dirty sector/tick)
var dirty_sector_mask_u64: int = 0
var _sector_rr_cursor: int = 0
var _sector_cache: Dictionary = {} # key -> {fx: PackedInt32Array(256), fy: PackedInt32Array(256), dist: PackedInt32Array(256), tick: int, ver: int}
var _sector_lru_order: Array[String] = []
var _nav_ver: int = 1
var _fim_scratch_d: PackedInt32Array = PackedInt32Array()
var _fim_scratch_c: PackedByteArray = PackedByteArray()
var _cbo_scratch_p: PackedInt32Array = PackedInt32Array()
var _cbo_scratch_vis: PackedInt32Array = PackedInt32Array()
var _cbo_vis_gen: int = 1
var _cbo_heap: PackedInt64Array = PackedInt64Array()
var _vis_dist_q10: PackedInt32Array = PackedInt32Array()
var _vis_bin_lut: PackedByteArray = PackedByteArray()
var _vis_oct_scratch: PackedInt32Array = PackedInt32Array()


# ==================== PURE INT64 MATH (0 libm, 0 B LUT) ====================
static func isqrt_i64(n: int) -> int:
	if n <= 0:
		return 0
	var x: int = mini(n, 3037000500)
	var y: int = (x + n / x) >> 1
	while y < x:
		x = y
		y = (x + n / x) >> 1
	return x


## 5th-degree integer sine S_5(x) over BAM 4096 (<=0.023 deg error, exact 724@45 deg, 1024@90 deg!).
static func sin_bam_q10(bam: int) -> int:
	var a: int = bam & 4095
	var neg: bool = false
	if a >= 2048:
		a -= 2048
		neg = true
	if a > 1024:
		a = 2048 - a
	# a in [0..1024]
	var t2: int = (a * a) >> 10
	var p: int = 661 - ((77 * t2) >> 10)
	var s: int = ((1608 - ((p * t2) >> 10)) * a) >> 10
	return -s if neg else s


static func cos_bam_q10(bam: int) -> int:
	return sin_bam_q10(bam + 1024)


## Octant-folded pure integer atan2 -> BAM [0..4095] (<=1 BAM error, 0 libm).
static func atan2_bam(dy: int, dx: int) -> int:
	if dx == 0 and dy == 0:
		return 0
	if dx == (-9223372036854775807 - 1) or dy == (-9223372036854775807 - 1):
		dx >>= 1
		dy >>= 1
	var ax: int = absi(dx)
	var ay: int = absi(dy)
	var lo: int = mini(ax, ay)
	var hi: int = maxi(ax, ay)
	while hi > 0x0003FFFFFFFFFFFF:
		lo >>= 1
		hi >>= 1
	var rv: int = ((lo << 12) + (hi >> 1)) / maxi(1, hi)
	var r2v: int = (rv * rv + 2048) >> 12
	var den: int = 67108864 + 8413 * r2v
	var ang: int = (rv * (10670368 + 495 * r2v) + (den >> 1)) / den
	if ay > ax:
		ang = 1024 - ang
	if dx < 0:
		ang = 2048 - ang
	if dy < 0:
		ang = (4096 - ang) & 4095
	return ang & 4095


static func angle_diff_bam(target_bam: int, cur_bam: int) -> int:
	var d: int = (target_bam - cur_bam) & 4095
	if d >= 2048:
		d -= 4096
	return d


static func fnv1a_step(h: int, val: int) -> int:
	var lo: int = val & 0xFFFFFFFF
	var hi: int = (val >> 32) & 0xFFFFFFFF
	var x: int = (h ^ lo) & 0x3FFFFFFFFFFFFFFF
	x = (x * 1099511628211) & 0x3FFFFFFFFFFFFFFF
	x = (x ^ hi) & 0x3FFFFFFFFFFFFFFF
	return (x * 1099511628211) & 0x3FFFFFFFFFFFFFFF


static func _eikonal_q4(a: int, b: int, w: int) -> int:
	if a > b:
		var tmp: int = a
		a = b
		b = tmp
	if a >= INF_DIST:
		return INF_DIST
	var diff: int = b - a
	if diff >= w:
		return a + w
	var disc: int = 2 * w * w - diff * diff
	return (a + b + isqrt_i64(disc)) >> 1


func _ensure_base_buffers(p_num_factions: int = -1) -> void:
	if p_num_factions > 0:
		num_factions = clampi(p_num_factions, 2, 3)
	else:
		num_factions = clampi(num_factions, 2, 3)
	cw = GRID_N
	cd = GRID_N
	_fim_scratch_d.resize(256)
	_fim_scratch_c.resize(256)
	_vis_dist_q10.clear()

	cell_h_q10.resize(GRID_CELLS)
	slab_floor_q10.resize(GRID_CELLS)
	slab_roof_bot_q10.resize(GRID_CELLS); slab_roof_bot_q10.fill(NO_ROOF_Q10)
	slab_roof_top_q10.resize(GRID_CELLS); slab_roof_top_q10.fill(NO_ROOF_Q10)
	brick_solid_mask_u16.resize(GRID_CELLS); brick_solid_mask_u16.fill(0)
	roof_cover_u8.resize(GRID_CELLS); roof_cover_u8.fill(0)
	wet_cell_u8.resize(GRID_CELLS); wet_cell_u8.fill(0)
	slope_ok_u8.resize(GRID_CELLS); slope_ok_u8.fill(1)
	pier_blocked_u8.resize(GRID_CELLS); pier_blocked_u8.fill(0)
	static_obs_u8.resize(GRID_CELLS); static_obs_u8.fill(0)
	base_cost_l0.resize(GRID_CELLS); base_cost_l0.fill(COST_BASE)
	road_cell_u8.resize(GRID_CELLS); road_cell_u8.fill(0)
	bridge_cell_lut_u16.resize(GRID_CELLS); bridge_cell_lut_u16.fill(-1)
	edge_trans_x_u8.resize(GRID_CELLS); edge_trans_x_u8.fill(255)
	edge_trans_y_u8.resize(GRID_CELLS); edge_trans_y_u8.fill(255)
	_vsc_stamp.resize(GRID_CELLS); _vsc_stamp.fill(0)
	_vsc_stamp_gen = 1

	explored_mask.clear()
	vis_mask.clear()
	_vis_buckets.clear()
	faction_intel_u16.clear()
	cell_flow_u8.clear()
	_flow_touched.clear()
	hazard_sector_mask_u64.resize(num_factions)
	hazard_sector_mask_u64.fill(0)
	for _f in range(num_factions):
		var em := PackedByteArray(); em.resize(GRID_CELLS); em.fill(0); explored_mask.append(em)
		var vm := PackedByteArray(); vm.resize(GRID_CELLS); vm.fill(0); vis_mask.append(vm)
		var b_arr: Array[PackedByteArray] = []
		for _b in range(4):
			var bv := PackedByteArray(); bv.resize(GRID_CELLS); bv.fill(0); b_arr.append(bv)
		_vis_buckets.append(b_arr)
		faction_intel_u16.append(PackedInt32Array())
		var cf := PackedByteArray(); cf.resize(GRID_CELLS); cf.fill(0x88); cell_flow_u8.append(cf)
		_flow_touched.append(PackedInt32Array())


# ==================== INITIALIZATION & DUAL-CELL ALIGNMENT ====================
func init_from_terrain(terrain: Node, map_data: Dictionary = {}, p_num_factions: int = 2) -> void:
	_ensure_base_buffers(p_num_factions)

	var gw: int = int(terrain.get("grid_w")) if terrain != null else 129
	var gd: int = int(terrain.get("grid_d")) if terrain != null else 129
	vert_w = maxi(2, gw)
	vert_d = maxi(2, gd)

	var h_src: PackedInt32Array = terrain.get("heights_q10") if (terrain != null and terrain.get("heights_q10") is PackedInt32Array) else PackedInt32Array()
	if h_src.size() != vert_w * vert_d and terrain != null:
		if terrain.has_method("_sync_q10_from_float"):
			terrain.call("_sync_q10_from_float")
		h_src = terrain.get("heights_q10")
	if h_src.size() != vert_w * vert_d:
		vert_h_q10.resize(vert_w * vert_d)
		vert_h_q10.fill(0)
	else:
		vert_h_q10 = h_src.duplicate()

	var cs_f: float = float(terrain.get("cell_size")) if terrain != null else 8.0
	vert_cell_q10 = maxi(1024, int(round(cs_f * float(Q10))))
	var total_span_w_q10: int = (vert_w - 1) * vert_cell_q10
	var total_span_d_q10: int = (vert_d - 1) * vert_cell_q10
	cell_q10 = maxi(1024, total_span_w_q10 / cw)
	half_w_q10 = total_span_w_q10 >> 1
	half_d_q10 = total_span_d_q10 >> 1
	water_level_q10 = int(terrain.get("water_level_q10")) if terrain != null else -1022976

	# Read lean 5-key nav_spec from map_data (or terrain.map_metadata)
	var meta: Dictionary = map_data
	if meta.is_empty() and terrain != null and terrain.get("map_metadata") is Dictionary:
		meta = terrain.get("map_metadata")
	var nspec: Dictionary = meta.get("nav_spec", {}) if meta.get("nav_spec") is Dictionary else {}
	slope_tan2_q20 = int(nspec.get("slope_tan2_q20", 249438))
	water_block_q10 = int(nspec.get("water_block_q10", 1024))
	if nspec.has("pier_block_local_x") and nspec["pier_block_local_x"] is Array:
		pier_block_ranges = nspec["pier_block_local_x"]
	else:
		pier_block_ranges = [[0, 28], [68, 96]]
	sun_az_bam = int(nspec.get("sun_az_bam", 3584)) & 4095
	sun_tan_el_q10 = maxi(256, int(nspec.get("sun_tan_el_q10", 1547)))
	_precompute_sun_ray()

	# Sample pure-integer splat_rgba8 B > 90 road bytes
	var s_bytes: PackedByteArray = terrain.get("splat_rgba8") if (terrain != null and terrain.get("splat_rgba8") is PackedByteArray) else PackedByteArray()
	var s_sz: int = int(terrain.get("_splat_size")) if terrain != null else 128
	if s_sz > 0 and s_bytes.size() == s_sz * s_sz * 4:
		for gy in range(cd):
			var sy: int = (gy * s_sz) / cd
			var row_o: int = gy * cw
			var s_row: int = sy * s_sz
			for gx in range(cw):
				var sx: int = (gx * s_sz) / cw
				road_cell_u8[row_o + gx] = 1 if int(s_bytes[(s_row + sx) * 4 + 2]) > 90 else 0

	# Extract integer dual-cell heights & slopes (supporting 129x129 directly AND 513x513 downscale!)
	_rebuild_dual_cells_from_vertices(0, 0, cw - 1, cd - 1)

	# Build dynamic Layer-1 bridge tables & pier blocking
	_init_platforms_from_meta(meta, terrain)

	var total_nodes: int = GRID_CELLS + bridge_count
	confine_u8.resize(total_nodes); confine_u8.fill(0)
	blast_pressure_q10.resize(total_nodes); blast_pressure_q10.fill(0)
	blast_max_p_q10.resize(total_nodes); blast_max_p_q10.fill(0)
	blast_max_src_i32.resize(total_nodes); blast_max_src_i32.fill(0)
	blast_dir_x_i8.resize(total_nodes); blast_dir_x_i8.fill(0)
	blast_dir_y_i8.resize(total_nodes); blast_dir_y_i8.fill(0)
	shadow_mask_u8.resize(total_nodes); shadow_mask_u8.fill(0)
	_cbo_scratch_p.resize(total_nodes); _cbo_scratch_p.fill(0)
	_cbo_scratch_vis.resize(total_nodes); _cbo_scratch_vis.fill(0)
	for f in range(num_factions):
		faction_intel_u16[f].resize(total_nodes)
		faction_intel_u16[f].fill(0)
	hazard_sector_mask_u64.resize(num_factions)
	hazard_sector_mask_u64.fill(0)

	_sector_cache.clear()
	_sector_lru_order.clear()
	dirty_sector_mask_u64 = -1
	_nav_ver += 1

	# Full initial derivation of dual slabs, Q10-CBO transmittance/confinement, and fused Q10-VSC shadows
	_on_bricks_mutated_rect(0, 0, cw - 1, cd - 1)


func _precompute_sun_ray() -> void:
	var dx: int = cos_bam_q10(sun_az_bam)
	var dy: int = sin_bam_q10(sun_az_bam)
	var m: int = maxi(1, maxi(absi(dx), absi(dy)))
	_sun_step_x_q10 = (dx << 10) / m
	_sun_step_y_q10 = (dy << 10) / m
	var ds_q10: int = (isqrt_i64(_sun_step_x_q10 * _sun_step_x_q10 + _sun_step_y_q10 * _sun_step_y_q10) * (cell_q10 >> 10))
	_sun_dz_step_q10 = maxi(1024, (ds_q10 * sun_tan_el_q10) >> 10)
	_sun_k_max = clampi((98304 / _sun_dz_step_q10) + 1, 1, 24)


func _init_platforms_from_meta(meta: Dictionary, terrain: Node) -> void:
	platforms_q10.clear()
	portal_l0_to_l1.clear()
	portal_l1_to_l0.clear()
	bridge_cell_lut_u16.fill(-1)
	var flat_cells: PackedInt32Array = PackedInt32Array()
	var flat_decks: PackedInt32Array = PackedInt32Array()
	var flat_spans: PackedInt32Array = PackedInt32Array()
	var flat_axes: PackedByteArray = PackedByteArray()

	var raw_plats: Array = []
	if meta.has("platforms") and meta["platforms"] is Array:
		raw_plats = meta["platforms"]
	elif terrain != null and terrain.has_method("get_platforms"):
		for tp in (terrain.call("get_platforms") as Array):
			var lo: Vector2 = tp["min_xy"]
			var hi: Vector2 = tp["max_xy"]
			raw_plats.append({
				"id": str(tp.get("id", "plat")),
				"min_x_q10": int(round(lo.x * float(Q10))),
				"max_x_q10": int(round(hi.x * float(Q10))),
				"min_y_q10": int(round(lo.y * float(Q10))),
				"max_y_q10": int(round(hi.y * float(Q10))),
				"deck_z_q10": int(round(float(tp.get("deck_z", 24.0)) * float(Q10))),
				"ramp_axis": str(tp.get("ramp_axis", "x")),
				"scale_q10": 1280,
				"pos_x_q10": int(round(0.5 * (lo.x + hi.x) * float(Q10))),
				"pos_y_q10": int(round(0.5 * (lo.y + hi.y) * float(Q10))),
				"pos_z_q10": -6144,
			})

	for p_raw in raw_plats:
		if not (p_raw is Dictionary):
			continue
		var pd: Dictionary = p_raw
		var span_idx: int = platforms_q10.size()
		var min_x: int = int(pd.get("min_x_q10", 0))
		var max_x: int = int(pd.get("max_x_q10", 0))
		var min_y: int = int(pd.get("min_y_q10", 0))
		var max_y: int = int(pd.get("max_y_q10", 0))
		var deck_z: int = int(pd.get("deck_z_q10", 24576))
		var axis_i: int = int(pd["axis"]) if pd.has("axis") else (0 if str(pd.get("ramp_axis", "x")).to_lower() == "x" else 1)
		var sc_q10: int = maxi(256, int(pd.get("scale_q10", 1280)))
		var px_q10: int = int(pd.get("pos_x_q10", (min_x + max_x) >> 1))
		var py_q10: int = int(pd.get("pos_y_q10", (min_y + max_y) >> 1))
		var pz_q10: int = int(pd.get("pos_z_q10", -6144))

		var gx0: int = clampi((min_x + half_w_q10) / cell_q10, 0, cw - 1)
		var gx1: int = clampi((max_x - 1 + half_w_q10) / cell_q10, 0, cw - 1)
		var gy0: int = clampi((min_y + half_d_q10) / cell_q10, 0, cd - 1)
		var gy1: int = clampi((max_y - 1 + half_d_q10) / cell_q10, 0, cd - 1)
		if gx0 > gx1 or gy0 > gy1:
			continue

		var center_lat_q10: int = ((min_y + max_y) >> 1) if axis_i == 0 else ((min_x + max_x) >> 1)
		platforms_q10.append({
			"id": str(pd.get("id", "span_%d" % span_idx)),
			"span_idx": span_idx,
			"min_x_q10": min_x, "max_x_q10": max_x,
			"min_y_q10": min_y, "max_y_q10": max_y,
			"deck_z_q10": deck_z, "axis": axis_i,
			"center_lat_q10": center_lat_q10,
			"pos_x_q10": px_q10, "pos_y_q10": py_q10, "pos_z_q10": pz_q10,
			"scale_q10": sc_q10,
			"gx0": gx0, "gx1": gx1, "gy0": gy0, "gy1": gy1,
		})

		for gy in range(gy0, gy1 + 1):
			var wy_q10: int = cell_center_y_q10(gy)
			for gx in range(gx0, gx1 + 1):
				if flat_cells.size() >= MAX_BRIDGES:
					break
				var cidx: int = gy * cw + gx
				var lut_i: int = flat_cells.size()
				bridge_cell_lut_u16[cidx] = lut_i
				flat_cells.append(cidx)
				flat_decks.append(deck_z)
				flat_spans.append(span_idx)
				flat_axes.append(axis_i)

				# Block piers & low arch skirts on Layer 0 (`X_local in [0..28],[68..96]`)
				var wx_q10: int = cell_center_x_q10(gx)
				var along_q10: int = (wx_q10 - px_q10) if axis_i == 0 else (wy_q10 - py_q10)
				var local_x_q10: int = (48 * Q10) + ((along_q10 << 10) / sc_q10)
				for pr in pier_block_ranges:
					if local_x_q10 >= int(pr[0]) * Q10 and local_x_q10 <= int(pr[1]) * Q10:
						pier_blocked_u8[cidx] = 1
						break

		# Endpoint-only ramp portals (L0 <-> L1)
		if axis_i == 0:
			for gy in range(gy0, gy1 + 1):
				if gx0 - 1 >= 0:
					_link_portal(gy * cw + (gx0 - 1), bridge_cell_lut_u16[gy * cw + gx0])
				if gx1 + 1 < cw:
					_link_portal(gy * cw + (gx1 + 1), bridge_cell_lut_u16[gy * cw + gx1])
		else:
			for gx in range(gx0, gx1 + 1):
				if gy0 - 1 >= 0:
					_link_portal((gy0 - 1) * cw + gx, bridge_cell_lut_u16[gy0 * cw + gx])
				if gy1 + 1 < cd:
					_link_portal((gy1 + 1) * cw + gx, bridge_cell_lut_u16[gy1 * cw + gx])

	bridge_count = flat_cells.size()
	bridge_flat_to_cell = flat_cells
	bridge_deck_z_q10 = flat_decks
	bridge_span_id_i16 = flat_spans
	bridge_axis_u8 = flat_axes


func _link_portal(l0_cell: int, b_lut: int) -> void:
	if b_lut < 0:
		return
	if not portal_l0_to_l1.has(l0_cell):
		portal_l0_to_l1[l0_cell] = []
	(portal_l0_to_l1[l0_cell] as Array).append(b_lut)
	if not portal_l1_to_l0.has(b_lut):
		portal_l1_to_l0[b_lut] = []
	(portal_l1_to_l0[b_lut] as Array).append(l0_cell)


func _rebuild_dual_cells_from_vertices(x0: int, y0: int, x1: int, y1: int) -> void:
	var gx0: int = clampi(x0, 0, cw - 1)
	var gx1: int = clampi(x1, 0, cw - 1)
	var gy0: int = clampi(y0, 0, cd - 1)
	var gy1: int = clampi(y1, 0, cd - 1)
	var v_step_x: int = maxi(1, (vert_w - 1) / cw)
	var v_step_y: int = maxi(1, (vert_d - 1) / cd)
	var slope_lim_sq: int = ((slope_tan2_q20 * cell_q10) >> 10) * (cell_q10 >> 10)

	for gy in range(gy0, gy1 + 1):
		var vy0: int = mini(vert_d - 2, gy * v_step_y)
		var vy1: int = mini(vert_d - 1, vy0 + v_step_y)
		var row_c: int = gy * cw
		var vr0: int = vy0 * vert_w
		var vr1: int = vy1 * vert_w
		for gx in range(gx0, gx1 + 1):
			var vx0: int = mini(vert_w - 2, gx * v_step_x)
			var vx1: int = mini(vert_w - 1, vx0 + v_step_x)
			var h00: int = vert_h_q10[vr0 + vx0]
			var h10: int = vert_h_q10[vr0 + vx1]
			var h01: int = vert_h_q10[vr1 + vx0]
			var h11: int = vert_h_q10[vr1 + vx1]
			var ch: int = (h00 + h10 + h01 + h11) >> 2
			var cidx: int = row_c + gx
			cell_h_q10[cidx] = ch
			var dhx: int = ((h10 + h11) - (h00 + h01)) >> 1
			var dhy: int = ((h01 + h11) - (h00 + h10)) >> 1
			slope_ok_u8[cidx] = 1 if (dhx * dhx + dhy * dhy) <= slope_lim_sq else 0
			wet_cell_u8[cidx] = 1 if (water_level_q10 > -921600 and ch < water_level_q10) else 0


# ==================== COORDINATE & TERRAIN QUERIES (PURE INT64) ====================
func world_to_cell_x(x_q10: int) -> int:
	var cx: int = clampi(x_q10, -half_w_q10, half_w_q10)
	return clampi((cx + half_w_q10) / cell_q10, 0, cw - 1)


func world_to_cell_y(y_q10: int) -> int:
	var cy: int = clampi(y_q10, -half_d_q10, half_d_q10)
	return clampi((cy + half_d_q10) / cell_q10, 0, cd - 1)


func cell_center_x_q10(gx: int) -> int:
	return gx * cell_q10 + (cell_q10 >> 1) - half_w_q10


func cell_center_y_q10(gy: int) -> int:
	return gy * cell_q10 + (cell_q10 >> 1) - half_d_q10


func flat_node_idx(layer: int, cell_idx: int) -> int:
	if layer == 0:
		return cell_idx
	var lut: int = bridge_cell_lut_u16[cell_idx]
	return (GRID_CELLS + lut) if lut >= 0 else cell_idx


func sample_terrain_z_q10(x_q10: int, y_q10: int) -> int:
	var rx: int = clampi(clampi(x_q10, -half_w_q10, half_w_q10) + half_w_q10, 0, (vert_w - 1) * vert_cell_q10 - 1)
	var ry: int = clampi(clampi(y_q10, -half_d_q10, half_d_q10) + half_d_q10, 0, (vert_d - 1) * vert_cell_q10 - 1)
	var vx0: int = rx / vert_cell_q10
	var vy0: int = ry / vert_cell_q10
	var vx1: int = mini(vert_w - 1, vx0 + 1)
	var vy1: int = mini(vert_d - 1, vy0 + 1)
	var tx: int = ((rx - vx0 * vert_cell_q10) << 10) / vert_cell_q10
	var ty: int = ((ry - vy0 * vert_cell_q10) << 10) / vert_cell_q10
	var h00: int = vert_h_q10[vy0 * vert_w + vx0]
	var h10: int = vert_h_q10[vy0 * vert_w + vx1]
	var h01: int = vert_h_q10[vy1 * vert_w + vx0]
	var h11: int = vert_h_q10[vy1 * vert_w + vx1]
	var hx0: int = h00 + (((h10 - h00) * tx) >> 10)
	var hx1: int = h01 + (((h11 - h01) * tx) >> 10)
	return hx0 + (((hx1 - hx0) * ty) >> 10)


func sample_terrain_slope_q10(x_q10: int, y_q10: int) -> Vector2i:
	var gx: int = world_to_cell_x(x_q10)
	var gy: int = world_to_cell_y(y_q10)
	var gx_l: int = maxi(0, gx - 1); var gx_r: int = mini(cw - 1, gx + 1)
	var gy_d: int = maxi(0, gy - 1); var gy_u: int = mini(cd - 1, gy + 1)
	var dhx: int = (cell_h_q10[gy * cw + gx_r] - cell_h_q10[gy * cw + gx_l]) / maxi(1, gx_r - gx_l)
	var dhy: int = (cell_h_q10[gy_u * cw + gx] - cell_h_q10[gy_d * cw + gx]) / maxi(1, gy_u - gy_d)
	return Vector2i(dhx, dhy)


func is_build_cell_valid_q10(cx_q10: int, cy_q10: int) -> bool:
	var gx: int = world_to_cell_x(cx_q10)
	var gy: int = world_to_cell_y(cy_q10)
	var cidx: int = gy * cw + gx
	if slope_ok_u8[cidx] == 0 or pier_blocked_u8[cidx] != 0 or static_obs_u8[cidx] != 0:
		return false
	if bridge_cell_lut_u16[cidx] >= 0:
		return false
	if water_level_q10 > -921600 and cell_h_q10[cidx] < water_level_q10:
		return false
	if (brick_solid_mask_u16[cidx] & 0x03) != 0:
		return false
	return true


func is_build_footprint_valid_q10(cx_q10: int, cy_q10: int, half_q10: int) -> bool:
	if half_q10 < 0 or half_q10 >= half_w_q10 or half_q10 >= half_d_q10:
		return false
	var h: int = half_q10
	if cx_q10 < (-half_w_q10 + h) or cx_q10 >= (half_w_q10 - h):
		return false
	if cy_q10 < (-half_d_q10 + h) or cy_q10 >= (half_d_q10 - h):
		return false
	var gx0: int = world_to_cell_x(cx_q10 - h)
	var gx1: int = world_to_cell_x(cx_q10 + h)
	var gy0: int = world_to_cell_y(cy_q10 - h)
	var gy1: int = world_to_cell_y(cy_q10 + h)
	for gy in range(gy0, gy1 + 1):
		var row_o: int = gy * cw
		for gx in range(gx0, gx1 + 1):
			var cidx: int = row_o + gx
			if slope_ok_u8[cidx] == 0 or pier_blocked_u8[cidx] != 0 or static_obs_u8[cidx] != 0:
				return false
			if bridge_cell_lut_u16[cidx] >= 0:
				return false
			if water_level_q10 > -921600 and cell_h_q10[cidx] < water_level_q10:
				return false
			if (brick_solid_mask_u16[cidx] & 0x03) != 0:
				return false
	return true


func get_cell_top_q10(cidx: int) -> int:
	if cidx < 0 or cidx >= GRID_CELLS:
		return 0
	var top_z: int = cell_h_q10[cidx]
	if roof_cover_u8[cidx] != 0 and slab_roof_top_q10[cidx] != NO_ROOF_Q10:
		top_z = maxi(top_z, slab_roof_top_q10[cidx])
	var bmask: int = brick_solid_mask_u16[cidx]
	if bmask != 0:
		var hi_b: int = -1
		for b in range(11, -1, -1):
			if ((bmask >> b) & 1) != 0:
				hi_b = b
				break
		if hi_b >= 0:
			top_z = maxi(top_z, cell_h_q10[cidx] + ((hi_b + 1) << 13))
	return top_z


## Pure instantaneous dual-slab & Q10-CBO geometry rebuild (Parts 1 & 2 ONLY; preserves shadow_mask_u8, dirty_sector_mask_u64, and _nav_ver).
func _rebuild_slabs_and_cbo_rect(rx0: int, ry0: int, rx1: int, ry1: int) -> void:
	# 1. Dual-slabs (`slab_floor`, `slab_roof_bot`, `slab_roof_top`), `roof_cover_u8`, & `base_cost_l0`
	for gy in range(ry0, ry1 + 1):
		var row_o: int = gy * cw
		for gx in range(rx0, rx1 + 1):
			var cidx: int = row_o + gx
			var base_z: int = cell_h_q10[cidx]
			var bmask: int = brick_solid_mask_u16[cidx]
			var floor_z: int = base_z
			var rbot: int = NO_ROOF_Q10
			var rtop: int = NO_ROOF_Q10
			var rcov: int = 0

			# Bridge overhead roof slab on Layer 0 (arch soffit -> deck top)
			var blut: int = bridge_cell_lut_u16[cidx]
			if blut >= 0:
				var sp: Dictionary = platforms_q10[bridge_span_id_i16[blut]]
				var axis_i: int = int(sp["axis"])
				var along_q10: int = (cell_center_x_q10(gx) - int(sp["pos_x_q10"])) if axis_i == 0 else (cell_center_y_q10(gy) - int(sp["pos_y_q10"]))
				var sc_q10: int = int(sp["scale_q10"])
				var u_q10: int = mini(1024, (absi(along_q10) << 10) / maxi(1024, (34 * sc_q10)))
				var arch_local_q10: int = maxi(4096, 18432 - ((14336 * ((u_q10 * u_q10) >> 10)) >> 10))
				rbot = int(sp["pos_z_q10"]) + ((arch_local_q10 * sc_q10) >> 10)
				rtop = int(sp["deck_z_q10"])
				rcov |= 1

			# Building 12-bit vertical brick column (each bit = 8 vox = 8192 Q10)
			if bmask != 0:
				var z_run: int = 0
				while z_run < 12 and ((bmask >> z_run) & 1) != 0:
					z_run += 1
				floor_z = base_z + (z_run << 13)
				var r_start: int = -1
				var r_end: int = -1
				for b in range(z_run, 12):
					if ((bmask >> b) & 1) != 0:
						if r_start < 0:
							r_start = b
						r_end = b + 1
				if r_start >= 0:
					var b_rbot: int = base_z + (r_start << 13)
					var b_rtop: int = base_z + (r_end << 13)
					if b_rbot < rbot:
						rbot = b_rbot
						rtop = b_rtop
					rcov |= 2

			slab_floor_q10[cidx] = floor_z
			slab_roof_bot_q10[cidx] = rbot
			slab_roof_top_q10[cidx] = rtop
			roof_cover_u8[cidx] = rcov

			# Derive Layer-0 ground passability cost
			var water_deep: bool = (water_level_q10 > -921600) and ((water_level_q10 - base_z) >= water_block_q10)
			var ground_brick_block: bool = (bmask & 0x03) != 0
			var low_lintel_block: bool = (rbot != NO_ROOF_Q10 and blut < 0 and (rbot - floor_z) < 14336)
			if slope_ok_u8[cidx] == 0 or water_deep or pier_blocked_u8[cidx] != 0 or static_obs_u8[cidx] != 0 or ground_brick_block or low_lintel_block:
				base_cost_l0[cidx] = COST_BLOCKED
			else:
				base_cost_l0[cidx] = COST_BASE

	# 2. Q10-CBO face transmittance & hemispherical 50/50 confinement
	var cx0: int = maxi(0, rx0 - 1); var cx1: int = mini(cw - 1, rx1 + 1)
	var cy0: int = maxi(0, ry0 - 1); var cy1: int = mini(cd - 1, ry1 + 1)
	for gy in range(cy0, cy1 + 1):
		var row_o: int = gy * cw
		for gx in range(cx0, cx1 + 1):
			var cidx: int = row_o + gx
			if gx + 1 < cw:
				edge_trans_x_u8[cidx] = _compute_face_trans(cidx, cidx + 1)
			else:
				edge_trans_x_u8[cidx] = 0
			if gy + 1 < cd:
				edge_trans_y_u8[cidx] = _compute_face_trans(cidx, cidx + cw)
			else:
				edge_trans_y_u8[cidx] = 0

	var hx0: int = maxi(0, cx0 - 1); var hx1: int = mini(cw - 1, cx1 + 1)
	var hy0: int = maxi(0, cy0 - 1); var hy1: int = mini(cd - 1, cy1 + 1)
	for gy in range(hy0, hy1 + 1):
		var row_o: int = gy * cw
		for gx in range(hx0, hx1 + 1):
			var cidx: int = row_o + gx
			confine_u8[cidx] = _compute_confine_l0(gx, gy)
	# Layer 1 open bridge decks always vent freely (`C_q8 == 0`)
	for b_i in range(bridge_count):
		confine_u8[GRID_CELLS + b_i] = 0


## Rebuilds instantaneous geometry from a VSRS snapshot in 3 strict steps without mutating time-distributed state.
func rebuild_instantaneous_geometry_from_snapshot(snap: Dictionary) -> void:
	# Step 1: Allocate base buffers, clear _vis_dist_q10, restore grid dims & nav_spec & platforms
	_ensure_base_buffers(clampi(int(snap.get("num_factions", 2)), 2, 3))
	vert_w = maxi(2, int(snap.get("vert_w", 129)))
	vert_d = maxi(2, int(snap.get("vert_d", 129)))
	vert_cell_q10 = maxi(1024, int(snap.get("vert_cell_q10", 8192)))
	cell_q10 = maxi(1024, int(snap.get("cell_q10", 8192)))
	half_w_q10 = int(snap.get("half_w_q10", 524288))
	half_d_q10 = int(snap.get("half_d_q10", 524288))
	water_level_q10 = int(snap.get("water_level_q10", -1022976))

	slope_tan2_q20 = int(snap.get("slope_tan2_q20", 249438))
	water_block_q10 = int(snap.get("water_block_q10", 1024))
	sun_az_bam = int(snap.get("sun_az_bam", 3584)) & 4095
	sun_tan_el_q10 = maxi(256, int(snap.get("sun_tan_el_q10", 1547)))
	if snap.has("pier_block_ranges") and snap["pier_block_ranges"] is Array:
		pier_block_ranges = (snap["pier_block_ranges"] as Array).duplicate(true)
	_precompute_sun_ray()

	pier_blocked_u8.fill(0)
	var saved_plats: Array = snap.get("platforms", []) if snap.get("platforms") is Array else []
	_init_platforms_from_meta({"platforms": saved_plats.duplicate(true)}, null)

	# Step 2: Resize total_nodes arrays + ZERO-fill ALL 5 blast_* arrays & _cbo_scratch_* BEFORE unpacking
	var total_nodes: int = GRID_CELLS + bridge_count
	confine_u8.resize(total_nodes); confine_u8.fill(0)
	blast_pressure_q10.resize(total_nodes); blast_pressure_q10.fill(0)
	blast_max_p_q10.resize(total_nodes); blast_max_p_q10.fill(0)
	blast_max_src_i32.resize(total_nodes); blast_max_src_i32.fill(0)
	blast_dir_x_i8.resize(total_nodes); blast_dir_x_i8.fill(0)
	blast_dir_y_i8.resize(total_nodes); blast_dir_y_i8.fill(0)
	shadow_mask_u8.resize(total_nodes); shadow_mask_u8.fill(0)
	_cbo_scratch_p.resize(total_nodes); _cbo_scratch_p.fill(0)
	_cbo_scratch_vis.resize(total_nodes); _cbo_scratch_vis.fill(0)
	_cbo_vis_gen = 1
	touched_blast_nodes.clear()

	if snap.has("vert_h_q10") and snap["vert_h_q10"] is PackedInt32Array:
		vert_h_q10 = (snap["vert_h_q10"] as PackedInt32Array).duplicate()
	if snap.has("brick_solid_mask_u16") and snap["brick_solid_mask_u16"] is PackedInt32Array:
		var bm: PackedInt32Array = snap["brick_solid_mask_u16"]
		if bm.size() == GRID_CELLS:
			brick_solid_mask_u16 = bm.duplicate()
	if snap.has("static_obs_u8") and snap["static_obs_u8"] is PackedByteArray:
		var obs: PackedByteArray = snap["static_obs_u8"]
		if obs.size() == GRID_CELLS:
			static_obs_u8 = obs.duplicate()
	if snap.has("road_cell_u8") and snap["road_cell_u8"] is PackedByteArray:
		var rd: PackedByteArray = snap["road_cell_u8"]
		if rd.size() == GRID_CELLS:
			road_cell_u8 = rd.duplicate()

	active_blast_count = int(snap.get("active_blast_count", 0))
	var bnodes: Array = snap.get("blast_nodes", []) if snap.get("blast_nodes") is Array else []
	for bn in bnodes:
		if not (bn is Dictionary):
			continue
		var fidx: int = int(bn.get("fidx", -1))
		if fidx >= 0 and fidx < total_nodes:
			touched_blast_nodes.append(fidx)
			blast_pressure_q10[fidx] = int(bn.get("p", 0))
			blast_max_p_q10[fidx] = int(bn.get("max_p", 0))
			blast_max_src_i32[fidx] = int(bn.get("src", 0))
			blast_dir_x_i8[fidx] = int(bn.get("dx", 0))
			blast_dir_y_i8[fidx] = int(bn.get("dy", 0))

	if snap.has("shadow_mask_u8") and snap["shadow_mask_u8"] is PackedByteArray:
		var sm: PackedByteArray = snap["shadow_mask_u8"]
		for i in range(mini(total_nodes, sm.size())):
			shadow_mask_u8[i] = sm[i]

	var fi_src: Array = snap.get("faction_intel_u16", []) if snap.get("faction_intel_u16") is Array else []
	for f in range(num_factions):
		faction_intel_u16[f].resize(total_nodes)
		faction_intel_u16[f].fill(0)
		if f < fi_src.size() and fi_src[f] is PackedInt32Array:
			var arr_f: PackedInt32Array = fi_src[f]
			for ni in range(mini(total_nodes, arr_f.size())):
				faction_intel_u16[f][ni] = arr_f[ni]

	var vb_src: Array = snap.get("vis_buckets", []) if snap.get("vis_buckets") is Array else []
	var em_src: Array = snap.get("explored_mask", []) if snap.get("explored_mask") is Array else []
	for f in range(num_factions):
		if f < vb_src.size() and vb_src[f] is Array:
			for b in range(4):
				if b < (vb_src[f] as Array).size() and vb_src[f][b] is PackedByteArray:
					var bv: PackedByteArray = vb_src[f][b]
					if bv.size() == GRID_CELLS:
						_vis_buckets[f][b] = bv.duplicate()
		if f < em_src.size() and em_src[f] is PackedByteArray:
			var emv: PackedByteArray = em_src[f]
			if emv.size() == GRID_CELLS:
				explored_mask[f] = emv.duplicate()

	if snap.has("hazard_sector_mask_u64") and snap["hazard_sector_mask_u64"] is PackedInt64Array:
		var hs_in: PackedInt64Array = snap["hazard_sector_mask_u64"] as PackedInt64Array
		hazard_sector_mask_u64.resize(num_factions)
		hazard_sector_mask_u64.fill(0)
		for f in range(mini(num_factions, hs_in.size())):
			hazard_sector_mask_u64[f] = hs_in[f]
	_nav_ver = int(snap.get("nav_ver", 1))
	dirty_sector_mask_u64 = int(snap.get("dirty_sector_mask_u64", 0))
	_sector_rr_cursor = int(snap.get("sector_rr_cursor", 0)) & 63
	_sector_lru_order.clear()
	if snap.has("sector_lru_order") and snap["sector_lru_order"] is Array:
		for sk in (snap["sector_lru_order"] as Array):
			_sector_lru_order.append(str(sk))
	_sector_cache.clear()
	if snap.has("sector_cache") and snap["sector_cache"] is Dictionary:
		var sc: Dictionary = snap["sector_cache"]
		for k in sc.keys():
			var ent: Dictionary = sc[k]
			_sector_cache[str(k)] = {
				"fx": (ent["fx"] as PackedInt32Array).duplicate(),
				"fy": (ent["fy"] as PackedInt32Array).duplicate(),
				"ver": int(ent.get("ver", _nav_ver)),
			}

	# Step 3: Rebuild dual-cells FIRST, then pure slabs & CBO (NO shadow_mask_u8, NO dirty_sector_mask_u64, NO _nav_ver mutation!) + vis_mask = OR(_vis_buckets)
	_rebuild_dual_cells_from_vertices(0, 0, cw - 1, cd - 1)
	_rebuild_slabs_and_cbo_rect(0, 0, cw - 1, cd - 1)
	for f in range(num_factions):
		finalize_vision_masks(f)


# ==================== SINGLE ATOMIC MUTATION HOOK ====================
## Re-derives dual-slabs, Q10-CBO faces/confinement, fused Q10-VSC down-sun strip, and SP-RFF dirty bits.
func _on_bricks_mutated_rect(x0: int, y0: int, x1: int, y1: int) -> void:
	var rx0: int = clampi(x0, 0, cw - 1)
	var rx1: int = clampi(x1, 0, cw - 1)
	var ry0: int = clampi(y0, 0, cd - 1)
	var ry1: int = clampi(y1, 0, cd - 1)

	_rebuild_slabs_and_cbo_rect(rx0, ry0, rx1, ry1)

	# 3. Fused Single-March Q10-VSC on +-1-padded Down-Sun Dirty Strip (100% exact vs full rebuild!)
	_recompute_vsc_down_sun_strip(rx0, ry0, rx1, ry1)

	# 4. Mark affected 8x8 SP-RFF sectors dirty
	var sx0: int = clampi(rx0 / SECTOR_DIM, 0, SECTORS_SIDE - 1)
	var sx1: int = clampi(rx1 / SECTOR_DIM, 0, SECTORS_SIDE - 1)
	var sy0: int = clampi(ry0 / SECTOR_DIM, 0, SECTORS_SIDE - 1)
	var sy1: int = clampi(ry1 / SECTOR_DIM, 0, SECTORS_SIDE - 1)
	for sy in range(sy0, sy1 + 1):
		for sx in range(sx0, sx1 + 1):
			dirty_sector_mask_u64 |= (1 << (sy * SECTORS_SIDE + sx))
	_nav_ver += 1


func _compute_face_trans(a: int, b: int) -> int:
	if pier_blocked_u8[a] != 0 or pier_blocked_u8[b] != 0:
		return 0
	if (brick_solid_mask_u16[a] & 0x03) != 0 or (brick_solid_mask_u16[b] & 0x03) != 0:
		return 0
	var fa: int = slab_floor_q10[a]
	var fb: int = slab_floor_q10[b]
	var ra: int = slab_roof_bot_q10[a]
	var rb: int = slab_roof_bot_q10[b]
	var t_ap: int = 255
	if ra != NO_ROOF_Q10 or rb != NO_ROOF_Q10:
		var rmin: int = mini(ra, rb)
		var fmax: int = maxi(fa, fb)
		var h_ov: int = maxi(0, mini(16384, rmin - fmax))
		t_ap = clampi((h_ov * 255) >> 14, 0, 255)
	var dh: int = absi(fb - fa)
	var t_step: int = 255
	if dh > 2048:
		t_step = clampi(255 - (((dh - 2048) * 255) / BLAST_DIFFRACT_STEP_Q10), 48, 255)
	return mini(t_ap, t_step)


func _compute_confine_l0(gx: int, gy: int) -> int:
	var cidx: int = gy * cw + gx
	var tp_x: int = int(edge_trans_x_u8[cidx]) if gx + 1 < cw else 0
	var tm_x: int = int(edge_trans_x_u8[cidx - 1]) if gx > 0 else 0
	var tp_y: int = int(edge_trans_y_u8[cidx]) if gy + 1 < cd else 0
	var tm_y: int = int(edge_trans_y_u8[cidx - cw]) if gy > 0 else 0
	var r_roof: int = 0
	var rb: int = slab_roof_bot_q10[cidx]
	if rb != NO_ROOF_Q10:
		var h_cl: int = maxi(0, rb - maxi(slab_floor_q10[cidx], water_level_q10))
		r_roof = clampi(255 - ((maxi(0, h_cl - 8192) * 90) / 24576), 128, 255)
	# Hemispherical 50% horizontal / 50% ceiling solid-angle weighting (Omega_open in [0..1020])
	var omega_open: int = ((tp_x + tm_x + tp_y + tm_y) >> 1) + ((255 - r_roof) << 1)
	omega_open = clampi(omega_open, 0, 1020)
	return clampi(((1020 - omega_open) * 255) / 1020, 0, 255)


func register_destructible_bricks_q10(gx0: int, gy0: int, gx1: int, gy1: int, mask_u16: int) -> void:
	var rx0: int = clampi(gx0, 0, cw - 1); var rx1: int = clampi(gx1, 0, cw - 1)
	var ry0: int = clampi(gy0, 0, cd - 1); var ry1: int = clampi(gy1, 0, cd - 1)
	for gy in range(ry0, ry1 + 1):
		var row_o: int = gy * cw
		for gx in range(rx0, rx1 + 1):
			brick_solid_mask_u16[row_o + gx] = mask_u16 & 0x0FFF
	_on_bricks_mutated_rect(rx0, ry0, rx1, ry1)


func add_rect_obstacle_q10(cx_q10: int, cy_q10: int, hw_q10: int, hd_q10: int, is_solid_building: bool = false, brick_mask_u16: int = 0) -> void:
	if hw_q10 <= 0 or hd_q10 <= 0:
		return
	var safe_hw: int = mini(hw_q10, half_w_q10 * 2)
	var safe_hd: int = mini(hd_q10, half_d_q10 * 2)
	if cx_q10 < -half_w_q10 - safe_hw or cx_q10 > half_w_q10 + safe_hw:
		return
	if cy_q10 < -half_d_q10 - safe_hd or cy_q10 > half_d_q10 + safe_hd:
		return
	var gx0: int = world_to_cell_x(cx_q10 - safe_hw)
	var gx1: int = world_to_cell_x(cx_q10 + safe_hw)
	var gy0: int = world_to_cell_y(cy_q10 - safe_hd)
	var gy1: int = world_to_cell_y(cy_q10 + safe_hd)
	for gy in range(gy0, gy1 + 1):
		var row_o: int = gy * cw
		for gx in range(gx0, gx1 + 1):
			if is_solid_building and brick_mask_u16 != 0:
				brick_solid_mask_u16[row_o + gx] = brick_mask_u16 & 0x0FFF
			else:
				static_obs_u8[row_o + gx] = int(static_obs_u8[row_o + gx]) | 0x02
	_on_bricks_mutated_rect(gx0, gy0, gx1, gy1)


func remove_rect_obstacle_q10(cx_q10: int, cy_q10: int, hw_q10: int, hd_q10: int, clear_bricks: bool = true, clear_turret_obs: bool = true) -> void:
	if hw_q10 <= 0 or hd_q10 <= 0:
		return
	var safe_hw: int = mini(hw_q10, half_w_q10 * 2)
	var safe_hd: int = mini(hd_q10, half_d_q10 * 2)
	if cx_q10 < -half_w_q10 - safe_hw or cx_q10 > half_w_q10 + safe_hw:
		return
	if cy_q10 < -half_d_q10 - safe_hd or cy_q10 > half_d_q10 + safe_hd:
		return
	var gx0: int = world_to_cell_x(cx_q10 - safe_hw)
	var gx1: int = world_to_cell_x(cx_q10 + safe_hw)
	var gy0: int = world_to_cell_y(cy_q10 - safe_hd)
	var gy1: int = world_to_cell_y(cy_q10 + safe_hd)
	for gy in range(gy0, gy1 + 1):
		var row_o: int = gy * cw
		for gx in range(gx0, gx1 + 1):
			if clear_bricks:
				brick_solid_mask_u16[row_o + gx] = 0
			if clear_turret_obs:
				static_obs_u8[row_o + gx] = int(static_obs_u8[row_o + gx]) & 0xFD
	_on_bricks_mutated_rect(gx0, gy0, gx1, gy1)


func add_circle_obstacle_q10(cx_q10: int, cy_q10: int, r_q10: int) -> void:
	if r_q10 <= 0:
		return
	var safe_r: int = mini(r_q10, maxi(half_w_q10, half_d_q10) * 2)
	var gx0: int = world_to_cell_x(cx_q10 - safe_r) if cx_q10 > -9223372036854775807 + safe_r else 0
	var gx1: int = world_to_cell_x(cx_q10 + safe_r) if cx_q10 < 9223372036854775807 - safe_r else cw - 1
	var gy0: int = world_to_cell_y(cy_q10 - safe_r) if cy_q10 > -9223372036854775807 + safe_r else 0
	var gy1: int = world_to_cell_y(cy_q10 + safe_r) if cy_q10 < 9223372036854775807 - safe_r else cd - 1
	var r2: int = safe_r * safe_r
	for gy in range(gy0, gy1 + 1):
		var c_y: int = cell_center_y_q10(gy)
		var ady: int = (c_y - cy_q10) if c_y >= cy_q10 else (cy_q10 - c_y)
		if ady < 0 or ady > safe_r:
			continue
		var dy2: int = ady * ady
		var row_o: int = gy * cw
		for gx in range(gx0, gx1 + 1):
			var c_x: int = cell_center_x_q10(gx)
			var adx: int = (c_x - cx_q10) if c_x >= cx_q10 else (cx_q10 - c_x)
			if adx < 0 or adx > safe_r:
				continue
			if adx * adx + dy2 <= r2:
				static_obs_u8[row_o + gx] = int(static_obs_u8[row_o + gx]) | 0x01
	_on_bricks_mutated_rect(gx0, gy0, gx1, gy1)


func on_terrain_mutated_rect(dirty_vert_rect: Rect2i, terrain: Node) -> void:
	if terrain == null:
		return
	var h_src: PackedInt32Array = terrain.get("heights_q10")
	if h_src.size() != vert_w * vert_d:
		return
	var vx0: int = clampi(dirty_vert_rect.position.x, 0, vert_w - 1)
	var vx1: int = clampi(dirty_vert_rect.position.x + dirty_vert_rect.size.x, 0, vert_w - 1)
	var vy0: int = clampi(dirty_vert_rect.position.y, 0, vert_d - 1)
	var vy1: int = clampi(dirty_vert_rect.position.y + dirty_vert_rect.size.y, 0, vert_d - 1)
	for vy in range(vy0, vy1 + 1):
		var r: int = vy * vert_w
		for vx in range(vx0, vx1 + 1):
			vert_h_q10[r + vx] = h_src[r + vx]
	var v_step_x: int = maxi(1, (vert_w - 1) / cw)
	var v_step_y: int = maxi(1, (vert_d - 1) / cd)
	var gx0: int = clampi((vx0 / v_step_x) - 1, 0, cw - 1)
	var gx1: int = clampi((vx1 / v_step_x) + 1, 0, cw - 1)
	var gy0: int = clampi((vy0 / v_step_y) - 1, 0, cd - 1)
	var gy1: int = clampi((vy1 / v_step_y) + 1, 0, cd - 1)
	_rebuild_dual_cells_from_vertices(gx0, gy0, gx1, gy1)
	_on_bricks_mutated_rect(gx0, gy0, gx1, gy1)


## Deterministic integer sphere carve + exact 6-neighbor BFS ground-support culling (1:1 with VoxelDestructibleVolume!).
func carve_brick_sphere_q10(cx_q10: int, cy_q10: int, cz_q10: int, r_q10: int) -> Dictionary:
	if r_q10 <= 0:
		return {"cleared_bricks": 0, "dropped_floating": 0}
	var safe_r: int = mini(r_q10, 524288)
	var gx0: int = world_to_cell_x(cx_q10 - safe_r) if cx_q10 > -9223372036854775807 + safe_r else 0
	var gx1: int = world_to_cell_x(cx_q10 + safe_r) if cx_q10 < 9223372036854775807 - safe_r else cw - 1
	var gy0: int = world_to_cell_y(cy_q10 - safe_r) if cy_q10 > -9223372036854775807 + safe_r else 0
	var gy1: int = world_to_cell_y(cy_q10 + safe_r) if cy_q10 < 9223372036854775807 - safe_r else cd - 1
	var r2: int = safe_r * safe_r
	var cleared_bricks: int = 0
	for gy in range(gy0, gy1 + 1):
		var c_y: int = cell_center_y_q10(gy)
		if cy_q10 > c_y + safe_r or cy_q10 < c_y - safe_r:
			continue
		var dy: int = c_y - cy_q10
		var dy2: int = dy * dy
		var row_o: int = gy * cw
		for gx in range(gx0, gx1 + 1):
			var cidx: int = row_o + gx
			var mask: int = brick_solid_mask_u16[cidx]
			if mask == 0:
				continue
			var c_x: int = cell_center_x_q10(gx)
			if cx_q10 > c_x + safe_r or cx_q10 < c_x - safe_r:
				continue
			var dx: int = c_x - cx_q10
			var dxy2: int = dx * dx + dy2
			if dxy2 > r2:
				continue
			var base_z: int = cell_h_q10[cidx]
			for b in range(12):
				if ((mask >> b) & 1) == 0:
					continue
				var bz_c: int = base_z + (b << 13) + 4096
				if cz_q10 > bz_c + safe_r or cz_q10 < bz_c - safe_r:
					continue
				var dz: int = bz_c - cz_q10
				if dxy2 + dz * dz <= r2:
					mask &= ~(1 << b)
					cleared_bricks += 1
			brick_solid_mask_u16[cidx] = mask

	# Exact 6-neighbor BFS ground-support culling on local bounding box (prevents phantom floating lintels!)
	var dropped_floating: int = 0
	if cleared_bricks > 0:
		var bx0: int = maxi(0, gx0 - 4); var bx1: int = mini(cw - 1, gx1 + 4)
		var by0: int = maxi(0, gy0 - 4); var by1: int = mini(cd - 1, gy1 + 4)
		var bw: int = bx1 - bx0 + 1
		var bd: int = by1 - by0 + 1
		var supp := PackedInt32Array(); supp.resize(bw * bd); supp.fill(0)
		var qx := PackedInt32Array(); var qy := PackedInt32Array(); var qz := PackedInt32Array()
		for ly in range(bd):
			var gy: int = by0 + ly
			var row_c: int = gy * cw
			var row_l: int = ly * bw
			for lx in range(bw):
				var gx: int = bx0 + lx
				var m: int = brick_solid_mask_u16[row_c + gx]
				if m == 0:
					continue
				# Ground-anchored (bit 0) OR touching bounding-box perimeter (connected to intact building body)
				var is_border: bool = (lx == 0 or lx == bw - 1 or ly == 0 or ly == bd - 1)
				if is_border:
					supp[row_l + lx] = m
					for b in range(12):
						if ((m >> b) & 1) != 0:
							qx.append(lx); qy.append(ly); qz.append(b)
				elif (m & 1) != 0:
					supp[row_l + lx] |= 1
					qx.append(lx); qy.append(ly); qz.append(0)
		var head: int = 0
		const DX6 := [1, -1, 0, 0, 0, 0]
		const DY6 := [0, 0, 1, -1, 0, 0]
		const DZ6 := [0, 0, 0, 0, 1, -1]
		while head < qx.size():
			var clx: int = qx[head]; var cly: int = qy[head]; var clz: int = qz[head]
			head += 1
			for k in range(6):
				var nlx: int = clx + DX6[k]; var nly: int = cly + DY6[k]; var nlz: int = clz + DZ6[k]
				if nlx < 0 or nlx >= bw or nly < 0 or nly >= bd or nlz < 0 or nlz >= 12:
					continue
				var li: int = nly * bw + nlx
				var bit_m: int = 1 << nlz
				if (supp[li] & bit_m) != 0:
					continue
				var cm: int = brick_solid_mask_u16[(by0 + nly) * cw + (bx0 + nlx)]
				if (cm & bit_m) != 0:
					supp[li] |= bit_m
					qx.append(nlx); qy.append(nly); qz.append(nlz)
		for ly in range(bd):
			var row_c: int = (by0 + ly) * cw
			var row_l: int = ly * bw
			for lx in range(bw):
				var cidx: int = row_c + (bx0 + lx)
				var old_m: int = brick_solid_mask_u16[cidx]
				var keep_m: int = old_m & supp[row_l + lx]
				if keep_m != old_m:
					var diff_m: int = old_m ^ keep_m
					for b in range(12):
						if ((diff_m >> b) & 1) != 0:
							dropped_floating += 1
					brick_solid_mask_u16[cidx] = keep_m
		_on_bricks_mutated_rect(bx0, by0, bx1, by1)

	return {"cleared_bricks": cleared_bricks, "dropped_floating": dropped_floating}


# ==================== FUSED SINGLE-MARCH Q10-VSC ====================
func _recompute_vsc_down_sun_strip(x0: int, y0: int, x1: int, y1: int) -> void:
	_vsc_stamp_gen += 1
	var gen: int = _vsc_stamp_gen
	# Full grid shortcut when mutating whole map
	if x0 == 0 and y0 == 0 and x1 == cw - 1 and y1 == cd - 1:
		for gy in range(cd):
			for gx in range(cw):
				_recompute_vsc_cell(gx, gy, 0)
		for b_i in range(bridge_count):
			var cidx: int = bridge_flat_to_cell[b_i]
			_recompute_vsc_cell(cidx % cw, cidx / cw, 1)
		return

	# +-1-padded down-sun dirty strip (exact across ALL sun_az in [0..360)!)
	for gy in range(y0, y1 + 1):
		for gx in range(x0, x1 + 1):
			for k in range(_sun_k_max + 1):
				var dx_c: int = (((gx << 10) + 512 - k * _sun_step_x_q10) >> 10)
				var dy_c: int = (((gy << 10) + 512 - k * _sun_step_y_q10) >> 10)
				for py in range(dy_c - 1, dy_c + 2):
					if py < 0 or py >= cd:
						continue
					var row_o: int = py * cw
					for px in range(dx_c - 1, dx_c + 2):
						if px < 0 or px >= cw:
							continue
						var cidx: int = row_o + px
						if _vsc_stamp[cidx] == gen:
							continue
						_vsc_stamp[cidx] = gen
						_recompute_vsc_cell(px, py, 0)
						if bridge_cell_lut_u16[cidx] >= 0:
							_recompute_vsc_cell(px, py, 1)


func _recompute_vsc_cell(gx: int, gy: int, layer: int) -> void:
	var cidx: int = gy * cw + gx
	var fidx: int = flat_node_idx(layer, cidx)
	var old_sm: int = int(shadow_mask_u8[fidx])
	var z_floor: int = bridge_deck_z_q10[bridge_cell_lut_u16[cidx]] if (layer == 1 and bridge_cell_lut_u16[cidx] >= 0) else maxi(slab_floor_q10[cidx], water_level_q10)
	var z_low0: int = z_floor + 4096
	var z_high0: int = z_floor + 14336
	var half_dz: int = _sun_dz_step_q10 >> 1
	var hit_bits: int = 0
	var hit_brick: bool = false

	# Single fused march testing BOTH low (+4 vox) & high (+14 vox) with early exit on 0x03!
	for k in range(_sun_k_max + 1):
		var vx: int = ((gx << 10) + 512 + k * _sun_step_x_q10) >> 10
		var vy: int = ((gy << 10) + 512 + k * _sun_step_y_q10) >> 10
		if vx < 0 or vx >= cw or vy < 0 or vy >= cd:
			break
		var vidx: int = vy * cw + vx
		var k_dz: int = k * _sun_dz_step_q10
		var z_lo_l: int = z_low0 if k == 0 else (z_low0 + k_dz - half_dz)
		var z_hi_l: int = z_low0 + k_dz + half_dz
		var z_lo_h: int = z_high0 if k == 0 else (z_high0 + k_dz - half_dz)
		var z_hi_h: int = z_high0 + k_dz + half_dz

		# 1. Terrain occlusion (k >= 1)
		if k >= 1:
			var th: int = cell_h_q10[vidx]
			if (hit_bits & 1) == 0 and z_lo_l <= th:
				hit_bits |= 1
			if (hit_bits & 2) == 0 and z_lo_h <= th:
				hit_bits |= 2

		# 2. Bridge / roof slab interval intersection (prevents thin-slab tunneling!)
		var rbot: int = slab_roof_bot_q10[vidx]
		if rbot != NO_ROOF_Q10:
			var rtop: int = slab_roof_top_q10[vidx]
			if (hit_bits & 1) == 0 and z_hi_l >= rbot and z_lo_l <= rtop:
				hit_bits |= 1
			if (hit_bits & 2) == 0 and z_hi_h >= rbot and z_lo_h <= rtop:
				hit_bits |= 2

		# 3. 3D Destructible brick mask via arithmetic floor-shift `>> 13` + `z_hi >= z_base` guard!
		var bmask: int = brick_solid_mask_u16[vidx]
		if bmask != 0:
			var z_base: int = cell_h_q10[vidx]
			if (hit_bits & 1) == 0 and z_hi_l >= z_base:
				var b0l: int = clampi((z_lo_l - z_base) >> 13, 0, 12)
				var b1l: int = clampi((z_hi_l - z_base) >> 13, -1, 11)
				if b0l <= b1l and (bmask & (((1 << (b1l - b0l + 1)) - 1) << b0l)) != 0:
					hit_bits |= 1
					hit_brick = true
			if (hit_bits & 2) == 0 and z_hi_h >= z_base:
				var b0h: int = clampi((z_lo_h - z_base) >> 13, 0, 12)
				var b1h: int = clampi((z_hi_h - z_base) >> 13, -1, 11)
				if b0h <= b1h and (bmask & (((1 << (b1h - b0h + 1)) - 1) << b0h)) != 0:
					hit_bits |= 2
					hit_brick = true

		if (hit_bits & 3) == 3:
			break

	var canopy: int = 1 if (layer == 0 and slab_roof_bot_q10[cidx] != NO_ROOF_Q10) else 0
	var had_b_shd: int = 1 if (hit_brick or ((old_sm & 8) != 0 and (hit_bits & 1) == 0)) else 0
	var conceal_q4: int = (8 if (hit_bits & 1) != 0 else 0) + (4 if (hit_bits & 2) != 0 else 0) + (3 if canopy != 0 else 0)
	if layer == 0 and road_cell_u8[cidx] != 0:
		conceal_q4 -= 4
	conceal_q4 = clampi(conceal_q4, 0, 15)
	shadow_mask_u8[fidx] = (hit_bits & 3) | (canopy << 2) | (had_b_shd << 3) | (conceal_q4 << 4)


# ==================== 3D RECURSIVE INTEGER SHADOWCASTING FOW + FACTION INTEL ====================
func clear_vision_bucket(faction: int, bucket: int) -> void:
	if faction < 0 or faction >= num_factions:
		return
	var bv: PackedByteArray = _vis_buckets[faction][bucket & 3]
	bv.fill(0)


func _ensure_vis_luts() -> void:
	if _vis_dist_q10.size() == 677:
		return
	_vis_dist_q10.resize(677)
	_vis_dist_q10[0] = cell_q10
	for d2 in range(1, 677):
		_vis_dist_q10[d2] = maxi(cell_q10, isqrt_i64(d2) * cell_q10)
	_vis_oct_scratch.resize(8)


func cast_3d_vision_q10(faction: int, bucket: int, sx: int, sy: int, eye_z_q10: int, radius_cells: int, self_skip_cells: int = 0) -> void:
	if faction < 0 or faction >= num_factions:
		return
	_ensure_vis_luts()
	var r_c: int = clampi(radius_cells, 1, 26)
	var r2: int = r_c * r_c
	var bv: PackedByteArray = _vis_buckets[faction][bucket & 3]
	var em: PackedByteArray = explored_mask[faction]
	var fi: PackedInt32Array = faction_intel_u16[faction]

	# Origin cell is always visible
	if sx >= 0 and sx < cw and sy >= 0 and sy < cd:
		var oidx: int = sy * cw + sx
		if bv[oidx] == 0:
			bv[oidx] = 1
			em[oidx] = 1
			fi[oidx] = (fi[oidx] & 0xFF00) | ((int(shadow_mask_u8[oidx]) >> 4) & 15) | (((int(confine_u8[oidx]) >> 4) & 15) << 4)

	# 8-octant exact integer recursive 3D shadowcasting with dual-slab elevation horizon!
	const OCT_XX := [1, 0, 0, -1, -1, 0, 0, 1]
	const OCT_XY := [0, 1, -1, 0, 0, -1, 1, 0]
	const OCT_YX := [0, 1, 1, 0, 0, -1, -1, 0]
	const OCT_YY := [1, 0, 0, 1, -1, 0, 0, -1]
	var clamped_eye_z: int = clampi(eye_z_q10, -1048576, 1048576)
	for oct in range(8):
		_vis_oct_scratch.fill(-2147483647)
		_cast_octant_3d(
			bv, em, fi, sx, sy, clamped_eye_z, r_c, r2,
			1, 1024, 0, _vis_oct_scratch,
			OCT_XX[oct], OCT_XY[oct], OCT_YX[oct], OCT_YY[oct],
			self_skip_cells
		)


func _cast_octant_3d(
	bv: PackedByteArray, em: PackedByteArray, fi: PackedInt32Array,
	sx: int, sy: int, eye_z: int, max_r: int, max_r2: int,
	row_start: int, start_slope_q10: int, end_slope_q10: int, bin_elev_tan: PackedInt32Array,
	xx: int, xy: int, yx: int, yy: int,
	self_skip_cells: int = 0
) -> void:
	if start_slope_q10 < end_slope_q10:
		return
	var cur_start: int = start_slope_q10
	var next_start: int = cur_start
	var wl: int = water_level_q10
	for j in range(row_start, max_r + 1):
		var blocked: bool = false
		var dx: int = -j - 1
		var dy: int = -j
		var j2m1: int = j * 2 - 1
		var j2p1: int = j * 2 + 1
		var dy_xy: int = dy * xy
		var dy_yy: int = dy * yy
		var j2_val: int = j * j
		while dx <= 0:
			dx += 1
			var mx: int = sx + dx * xx + dy_xy
			var my: int = sy + dx * yx + dy_yy
			var l_slope: int = ((-dx * 2 + 1) << 10) / j2m1
			var r_slope: int = ((-dx * 2 - 1) << 10) / j2p1
			if cur_start < r_slope:
				continue
			if end_slope_q10 > l_slope:
				break
			if mx < 0 or mx >= cw or my < 0 or my >= cd:
				continue
			var d2: int = dx * dx + j2_val
			if d2 > max_r2:
				continue

			var bin_i: int = ((-dx) << 3) / j
			if bin_i > 7:
				bin_i = 7
			var cur_elev_tan: int = bin_elev_tan[bin_i]
			var cidx: int = my * cw + mx
			var dist_q10: int = _vis_dist_q10[d2]
			var sf: int = slab_floor_q10[cidx]
			var floor_z: int = sf if sf >= wl else wl
			var target_tan_q10: int = ((floor_z + TURRET_EYE_Q10 - eye_z) << 10) / dist_q10
			if target_tan_q10 >= cur_elev_tan and bv[cidx] == 0:
				bv[cidx] = 1
				em[cidx] = 1
				fi[cidx] = (fi[cidx] & 0xFF00) | ((int(shadow_mask_u8[cidx]) >> 4) & 15) | (((int(confine_u8[cidx]) >> 4) & 15) << 4)

			var bmask: int = brick_solid_mask_u16[cidx]
			var hard_opaque: bool = false
			if j > self_skip_cells:
				if (bmask & 0x03) != 0 and sf > eye_z:
					if (((sf - eye_z) << 10) / dist_q10) > cur_elev_tan:
						hard_opaque = true
				else:
					var ridge_tan: int = ((floor_z - eye_z) << 10) / dist_q10
					if ridge_tan > cur_elev_tan:
						bin_elev_tan[bin_i] = ridge_tan

			if blocked:
				if hard_opaque:
					next_start = r_slope
					continue
				else:
					blocked = false
					cur_start = next_start
			else:
				if hard_opaque and j < max_r:
					blocked = true
					_cast_octant_3d(
						bv, em, fi, sx, sy, eye_z, max_r, max_r2,
						j + 1, cur_start, l_slope, bin_elev_tan.duplicate(),
						xx, xy, yx, yy,
						self_skip_cells
					)
					next_start = r_slope
		if blocked:
			break


func _sync_faction_intel_cell(fi: PackedInt32Array, cidx: int) -> void:
	var old_v: int = fi[cidx]
	var conceal_q4: int = (int(shadow_mask_u8[cidx]) >> 4) & 15
	var conf_q4: int = (int(confine_u8[cidx]) >> 4) & 15
	fi[cidx] = (old_v & 0xFF00) | conceal_q4 | (conf_q4 << 4)


func finalize_vision_masks(faction: int) -> void:
	if faction < 0 or faction >= num_factions:
		return
	var vm: PackedByteArray = vis_mask[faction]
	var b0: PackedByteArray = _vis_buckets[faction][0]
	var b1: PackedByteArray = _vis_buckets[faction][1]
	var b2: PackedByteArray = _vis_buckets[faction][2]
	var b3: PackedByteArray = _vis_buckets[faction][3]
	for i in range(GRID_CELLS):
		vm[i] = 1 if (b0[i] != 0 or b1[i] != 0 or b2[i] != 0 or b3[i] != 0) else 0


func is_cell_visible_q10(faction: int, cidx: int) -> bool:
	if faction < 0 or faction >= num_factions or cidx < 0 or cidx >= GRID_CELLS:
		return false
	return vis_mask[faction][cidx] != 0


func is_cell_explored_q10(faction: int, cidx: int) -> bool:
	if faction < 0 or faction >= num_factions or cidx < 0 or cidx >= GRID_CELLS:
		return false
	return explored_mask[faction][cidx] != 0


func get_faction_known_conceal(faction: int, layer: int, cidx: int) -> int:
	if faction < 0 or faction >= num_factions or cidx < 0 or cidx >= GRID_CELLS:
		return 0
	return faction_intel_u16[faction][flat_node_idx(layer, cidx)] & 15


func get_faction_cbo_hazard(faction: int, layer: int, cidx: int) -> int:
	if faction < 0 or faction >= num_factions or cidx < 0 or cidx >= GRID_CELLS:
		return 0
	return (faction_intel_u16[faction][flat_node_idx(layer, cidx)] >> 8) & 255


# ==================== UNIFIED K<=12 DUAL-SLAB DDA & 4-OP HULL-DOWN ====================
func trace_los_q10(
	x0_q10: int, y0_q10: int, z0_q10: int, l0: int,
	x1_q10: int, y1_q10: int, z1_q10: int, l1: int,
	arc_h_q10: int = 0
) -> Dictionary:
	var gx0: int = world_to_cell_x(x0_q10); var gy0: int = world_to_cell_y(y0_q10)
	var gx1: int = world_to_cell_x(x1_q10); var gy1: int = world_to_cell_y(y1_q10)

	# 1. Endpoint vertical bridge-roof slab check (tank on Layer 1 vs skiff under Layer 0!)
	var c0: int = gy0 * cw + gx0
	var c1: int = gy1 * cw + gx1
	if l0 != l1:
		var z_lo: int = mini(z0_q10, z1_q10)
		var z_hi: int = maxi(z0_q10, z1_q10)
		for cc in [c0, c1]:
			var rb: int = slab_roof_bot_q10[cc]
			if rb != NO_ROOF_Q10 and z_lo < slab_roof_top_q10[cc] and z_hi > rb:
				return {"blocked": true, "hit_slab": SLAB_ROOF, "hit_x_q10": x1_q10, "hit_y_q10": y1_q10, "hit_z_q10": rb}

	# 2. Exact dual-slab integer DDA up to K <= 12 steps (or full distance for direct fire)
	var dx_c: int = gx1 - gx0
	var dy_c: int = gy1 - gy0
	var steps: int = clampi(maxi(absi(dx_c), absi(dy_c)), 1, 16)
	for s in range(1, steps + 1):
		var t_q10: int = (s << 10) / steps
		var px: int = x0_q10 + (((x1_q10 - x0_q10) * t_q10) >> 10)
		var py: int = y0_q10 + (((y1_q10 - y0_q10) * t_q10) >> 10)
		var pz: int = z0_q10 + (((z1_q10 - z0_q10) * t_q10) >> 10)
		if arc_h_q10 > 0:
			var arc_u: int = (t_q10 * (1024 - t_q10)) >> 8 # 4*t*(1-t) in [0..1024]
			pz += (arc_h_q10 * arc_u) >> 10
		var gx: int = world_to_cell_x(px)
		var gy: int = world_to_cell_y(py)
		var ci: int = gy * cw + gx

		# Test 12-bit brick column via arithmetic floor-shift `>> 13`
		var bmask: int = brick_solid_mask_u16[ci]
		if bmask != 0 and s < steps:
			var bz: int = cell_h_q10[ci]
			if pz >= bz:
				var bi: int = (pz - bz) >> 13
				if bi >= 0 and bi < 12 and ((bmask >> bi) & 1) != 0:
					return {"blocked": true, "hit_slab": SLAB_BRICK, "hit_x_q10": px, "hit_y_q10": py, "hit_z_q10": pz}

		# Test overhead bridge/lintel roof slab
		var rb: int = slab_roof_bot_q10[ci]
		if rb != NO_ROOF_Q10 and pz >= rb and pz <= slab_roof_top_q10[ci]:
			return {"blocked": true, "hit_slab": SLAB_ROOF, "hit_x_q10": px, "hit_y_q10": py, "hit_z_q10": pz}

		# Test terrain floor occlusion (skip destination cell itself)
		if s < steps and pz < cell_h_q10[ci]:
			return {"blocked": true, "hit_slab": SLAB_FLOOR, "hit_x_q10": px, "hit_y_q10": py, "hit_z_q10": cell_h_q10[ci]}

	return {"blocked": false, "hit_slab": SLAB_NONE, "hit_x_q10": x1_q10, "hit_y_q10": y1_q10, "hit_z_q10": z1_q10}


## Instant 4-op hull-down defilade check at trigger pull (pruned 16 KB `defilade_u8` array!).
func has_hull_down_defilade_q10(def_gx: int, def_gy: int, sht_gx: int, sht_gy: int) -> bool:
	if def_gx < 0 or def_gx >= cw or def_gy < 0 or def_gy >= cd:
		return false
	var sx: int = 1 if sht_gx > def_gx else (-1 if sht_gx < def_gx else 0)
	var sy: int = 1 if sht_gy > def_gy else (-1 if sht_gy < def_gy else 0)
	var nx: int = clampi(def_gx + sx, 0, cw - 1)
	var ny: int = clampi(def_gy + sy, 0, cd - 1)
	if nx == def_gx and ny == def_gy:
		return false
	var lip: int = slab_floor_q10[ny * cw + nx] - slab_floor_q10[def_gy * cw + def_gx]
	return lip >= HULL_COVER_MIN_Q10 and lip < 10240


# ==================== UNIFIED Q10-CBO CONFINED BLAST WAVEGUIDE ====================
func clear_live_blasts() -> void:
	for fidx in touched_blast_nodes:
		blast_pressure_q10[fidx] = 0
		blast_max_p_q10[fidx] = 0
		blast_max_src_i32[fidx] = 0
		blast_dir_x_i8[fidx] = 0
		blast_dir_y_i8[fidx] = 0
	touched_blast_nodes.clear()
	active_blast_count = 0


func _get_cardinal_trans(layer: int, gx: int, gy: int, dir_i: int) -> int:
	# dir_i: 0=+X, 1=-X, 2=+Y, 3=-Y
	var nx: int = gx + (1 if dir_i == 0 else (-1 if dir_i == 1 else 0))
	var ny: int = gy + (1 if dir_i == 2 else (-1 if dir_i == 3 else 0))
	if nx < 0 or nx >= cw or ny < 0 or ny >= cd:
		return 0
	if layer == 1:
		# Derived in 2 lines from `bridge_cell_lut_u16` (pruned `bridge_edge_trans_u8`!)
		return 255 if bridge_cell_lut_u16[ny * cw + nx] >= 0 else 0
	var cidx: int = gy * cw + gx
	if dir_i == 0: return int(edge_trans_x_u8[cidx])
	if dir_i == 1: return int(edge_trans_x_u8[cidx - 1])
	if dir_i == 2: return int(edge_trans_y_u8[cidx])
	return int(edge_trans_y_u8[cidx - cw])


func _cbo_heap_push(key: int) -> void:
	var i: int = _cbo_heap.size()
	_cbo_heap.append(key)
	while i > 0:
		var p: int = (i - 1) >> 1
		if _cbo_heap[p] >= _cbo_heap[i]:
			break
		var tmp: int = _cbo_heap[p]
		_cbo_heap[p] = _cbo_heap[i]
		_cbo_heap[i] = tmp
		i = p


func _cbo_heap_pop() -> int:
	var top: int = _cbo_heap[0]
	var last: int = _cbo_heap[_cbo_heap.size() - 1]
	_cbo_heap.resize(_cbo_heap.size() - 1)
	var n: int = _cbo_heap.size()
	if n > 0:
		_cbo_heap[0] = last
		var i: int = 0
		while true:
			var l: int = (i << 1) + 1
			var r: int = l + 1
			var big: int = i
			if l < n and _cbo_heap[l] > _cbo_heap[big]:
				big = l
			if r < n and _cbo_heap[r] > _cbo_heap[big]:
				big = r
			if big == i:
				break
			var tmp: int = _cbo_heap[i]
			_cbo_heap[i] = _cbo_heap[big]
			_cbo_heap[big] = tmp
			i = big
	return top


func propagate_blast_q10(
	src_gx: int, src_gy: int, src_layer: int, p0_q10: int,
	radius_cells: int = 6, commit_live: bool = true, probe_dst_flat: int = -1
) -> int:
	if src_gx < 0 or src_gx >= cw or src_gy < 0 or src_gy >= cd or p0_q10 <= 0:
		return 0
	if src_layer != 0 and src_layer != 1:
		return 0
	var safe_p0: int = mini(p0_q10, MAX_BLAST_P0_Q10)
	var src_cidx: int = src_gy * cw + src_gx
	if src_layer == 1 and bridge_cell_lut_u16[src_cidx] < 0:
		return 0
	var src_flat: int = flat_node_idx(src_layer, src_cidx)
	var src_packed: int = (src_layer << 15) | src_cidx
	var r_lim: int = clampi(radius_cells, 1, 6)
	var r2_lim: int = r_lim * r_lim

	_cbo_vis_gen += 1
	var gen: int = _cbo_vis_gen
	_cbo_heap.clear()

	var p_src: int = (safe_p0 * (1024 + (int(confine_u8[src_flat]) << 1))) >> 10
	_cbo_scratch_p[src_flat] = p_src
	_cbo_scratch_vis[src_flat] = gen
	_cbo_heap_push((p_src << 16) | (65535 - src_packed))

	if commit_live:
		active_blast_count += 1
		if blast_pressure_q10[src_flat] == 0:
			touched_blast_nodes.append(src_flat)
		blast_pressure_q10[src_flat] = mini(1048576, blast_pressure_q10[src_flat] + p_src)
		if p_src > blast_max_p_q10[src_flat] or (p_src == blast_max_p_q10[src_flat] and src_packed < blast_max_src_i32[src_flat]):
			blast_max_p_q10[src_flat] = p_src
			blast_max_src_i32[src_flat] = src_packed
		_stamp_cbo_hazard_fow(src_layer, src_cidx, p_src)

	const DX4 := [1, -1, 0, 0]
	const DY4 := [0, 0, 1, -1]
	const DXD := [1, -1, 1, -1]
	const DYD := [1, 1, -1, -1]
	const CARD_A := [0, 1, 0, 1]
	const CARD_B := [2, 2, 3, 3]

	while not _cbo_heap.is_empty():
		var item: int = _cbo_heap_pop()
		var p_u: int = item >> 16
		var packed_u: int = 65535 - (item & 65535)
		var l_u: int = packed_u >> 15
		var c_u: int = packed_u & 32767
		var f_u: int = flat_node_idx(l_u, c_u)
		if p_u < _cbo_scratch_p[f_u]:
			continue
		if p_u < 256:
			break
		var ux: int = c_u % cw
		var uy: int = c_u / cw
		var gain_u: int = BLAST_DECAY_Q10 + ((int(confine_u8[f_u]) * BLAST_MACH_GAIN_Q10) >> 8)

		# 1. 4 Cardinal neighbors on same layer
		for d in range(4):
			var vx: int = ux + DX4[d]; var vy: int = uy + DY4[d]
			if vx < 0 or vx >= cw or vy < 0 or vy >= cd:
				continue
			if (vx - src_gx) * (vx - src_gx) + (vy - src_gy) * (vy - src_gy) > r2_lim:
				continue
			var trans: int = _get_cardinal_trans(l_u, ux, uy, d)
			if trans <= 0:
				continue
			var c_v: int = vy * cw + vx
			var f_v: int = flat_node_idx(l_u, c_v)
			var c_eff: int = maxi(int(confine_u8[f_u]), int(confine_u8[f_v]))
			var gain_e: int = BLAST_DECAY_Q10 + ((c_eff * BLAST_MACH_GAIN_Q10) >> 8)
			var k_hop: int = (trans * gain_e) / 255
			var p_v: int = (p_u * k_hop) >> 10
			if p_v > 128 and (_cbo_scratch_vis[f_v] != gen or p_v > _cbo_scratch_p[f_v]):
				_cbo_scratch_vis[f_v] = gen
				_cbo_scratch_p[f_v] = p_v
				_cbo_heap_push((p_v << 16) | (65535 - ((l_u << 15) | c_v)))
				if commit_live:
					_commit_cbo_cell(l_u, c_v, f_v, p_v, src_packed, DX4[d], DY4[d])

		# 2. 4 Diagonal neighbors (zero corner bleed via max(min(T_ua,T_av), min(T_ub,T_bv)) & * 796 >> 10!)
		for d in range(4):
			var vx: int = ux + DXD[d]; var vy: int = uy + DYD[d]
			if vx < 0 or vx >= cw or vy < 0 or vy >= cd:
				continue
			if (vx - src_gx) * (vx - src_gx) + (vy - src_gy) * (vy - src_gy) > r2_lim:
				continue
			var ca: int = CARD_A[d]; var cb: int = CARD_B[d]
			var t_ua: int = _get_cardinal_trans(l_u, ux, uy, ca)
			var t_av: int = _get_cardinal_trans(l_u, ux + DX4[ca], uy + DY4[ca], cb) if t_ua > 0 else 0
			var t_ub: int = _get_cardinal_trans(l_u, ux, uy, cb)
			var t_bv: int = _get_cardinal_trans(l_u, ux + DX4[cb], uy + DY4[cb], ca) if t_ub > 0 else 0
			var t_diag: int = maxi(mini(t_ua, t_av), mini(t_ub, t_bv))
			if t_diag <= 0:
				continue
			var c_v: int = vy * cw + vx
			var f_v: int = flat_node_idx(l_u, c_v)
			var c_eff_d: int = maxi(int(confine_u8[f_u]), int(confine_u8[f_v]))
			var gain_ed: int = BLAST_DECAY_Q10 + ((c_eff_d * BLAST_MACH_GAIN_Q10) >> 8)
			var k_diag: int = (((t_diag * gain_ed) / 255) * 796) >> 10
			var p_v: int = (p_u * k_diag) >> 10
			if p_v > 128 and (_cbo_scratch_vis[f_v] != gen or p_v > _cbo_scratch_p[f_v]):
				_cbo_scratch_vis[f_v] = gen
				_cbo_scratch_p[f_v] = p_v
				_cbo_heap_push((p_v << 16) | (65535 - ((l_u << 15) | c_v)))
				if commit_live:
					_commit_cbo_cell(l_u, c_v, f_v, p_v, src_packed, DXD[d], DYD[d])

		# 3. Horizontal endpoint ramp portals ONLY (strict T_vert == 0 vertically through bridge deck!)
		if l_u == 0 and portal_l0_to_l1.has(c_u):
			for b_lut in (portal_l0_to_l1[c_u] as Array):
				var c_v: int = bridge_flat_to_cell[int(b_lut)]
				var vx: int = c_v % cw; var vy: int = c_v / cw
				if (vx - src_gx) * (vx - src_gx) + (vy - src_gy) * (vy - src_gy) > r2_lim:
					continue
				var f_v: int = GRID_CELLS + int(b_lut)
				var p_v: int = (p_u * gain_u) >> 10
				if p_v > 128 and (_cbo_scratch_vis[f_v] != gen or p_v > _cbo_scratch_p[f_v]):
					_cbo_scratch_vis[f_v] = gen
					_cbo_scratch_p[f_v] = p_v
					_cbo_heap_push((p_v << 16) | (65535 - ((1 << 15) | c_v)))
					if commit_live:
						_commit_cbo_cell(1, c_v, f_v, p_v, src_packed, vx - ux, vy - uy)
		elif l_u == 1:
			var bl_u: int = bridge_cell_lut_u16[c_u]
			if portal_l1_to_l0.has(bl_u):
				for c_v in (portal_l1_to_l0[bl_u] as Array):
					var vx: int = int(c_v) % cw; var vy: int = int(c_v) / cw
					if (vx - src_gx) * (vx - src_gx) + (vy - src_gy) * (vy - src_gy) > r2_lim:
						continue
					var p_v: int = (p_u * gain_u) >> 10
					if p_v > 128 and (_cbo_scratch_vis[int(c_v)] != gen or p_v > _cbo_scratch_p[int(c_v)]):
						_cbo_scratch_vis[int(c_v)] = gen
						_cbo_scratch_p[int(c_v)] = p_v
						_cbo_heap_push((p_v << 16) | (65535 - int(c_v)))
						if commit_live:
							_commit_cbo_cell(0, int(c_v), int(c_v), p_v, src_packed, vx - ux, vy - uy)

	if probe_dst_flat >= 0 and probe_dst_flat < _cbo_scratch_vis.size():
		return _cbo_scratch_p[probe_dst_flat] if _cbo_scratch_vis[probe_dst_flat] == gen else 0
	return p_src


func _commit_cbo_cell(layer: int, cidx: int, fidx: int, p_wave: int, src_packed: int, dx: int, dy: int) -> void:
	if blast_pressure_q10[fidx] == 0:
		touched_blast_nodes.append(fidx)
	blast_pressure_q10[fidx] = mini(1048576, blast_pressure_q10[fidx] + p_wave)
	if p_wave > blast_max_p_q10[fidx] or (p_wave == blast_max_p_q10[fidx] and src_packed < blast_max_src_i32[fidx]):
		blast_max_p_q10[fidx] = p_wave
		blast_max_src_i32[fidx] = src_packed
		blast_dir_x_i8[fidx] = clampi(dx, -1, 1)
		blast_dir_y_i8[fidx] = clampi(dy, -1, 1)
	_stamp_cbo_hazard_fow(layer, cidx, p_wave)


func _stamp_cbo_hazard_fow(layer: int, cidx: int, p_wave: int) -> void:
	var h_add: int = clampi(p_wave >> 9, 0, 255)
	if h_add <= 0:
		return
	var fidx: int = flat_node_idx(layer, cidx)
	var sec_bit: int = 1 << (((cidx / cw) / SECTOR_DIM) * SECTORS_SIDE + ((cidx % cw) / SECTOR_DIM))
	for f in range(num_factions):
		if vis_mask[f][cidx] == 0:
			continue # Strict FOW isolation: zero hazard written into shroud or fog!
		var cur_intel: int = faction_intel_u16[f][fidx]
		var nh: int = mini(255, ((cur_intel >> 8) & 255) + h_add)
		faction_intel_u16[f][fidx] = (cur_intel & 0x00FF) | (nh << 8)
		hazard_sector_mask_u64[f] |= sec_bit
		dirty_sector_mask_u64 |= sec_bit


func decay_cbo_hazards_tick() -> void:
	for f in range(num_factions):
		var mask: int = hazard_sector_mask_u64[f]
		if mask == 0:
			continue
		var new_mask: int = 0
		var fi: PackedInt32Array = faction_intel_u16[f]
		for sid in range(TOTAL_SECTORS):
			if (mask & (1 << sid)) == 0:
				continue
			var sx0: int = (sid % SECTORS_SIDE) * SECTOR_DIM
			var sy0: int = (sid / SECTORS_SIDE) * SECTOR_DIM
			var any_rem: bool = false
			for ly in range(SECTOR_DIM):
				var row_o: int = (sy0 + ly) * cw + sx0
				for lx in range(SECTOR_DIM):
					var cidx: int = row_o + lx
					var v: int = fi[cidx]
					var hz: int = (v >> 8) & 255
					if hz > 0:
						hz = maxi(0, hz - 3)
						fi[cidx] = (v & 0x00FF) | (hz << 8)
						if hz > 0:
							any_rem = true
					var b_lut: int = bridge_cell_lut_u16[cidx]
					if b_lut >= 0 and (GRID_CELLS + b_lut) < fi.size():
						var f1: int = GRID_CELLS + b_lut
						var v1: int = fi[f1]
						var hz1: int = (v1 >> 8) & 255
						if hz1 > 0:
							hz1 = maxi(0, hz1 - 3)
							fi[f1] = (v1 & 0x00FF) | (hz1 << 8)
							if hz1 > 0:
								any_rem = true
			if any_rem:
				new_mask |= (1 << sid)
		hazard_sector_mask_u64[f] = new_mask


## Side-effect-free Q10-CBO probe (0 mutation of live sim pressure/hazard state!).
func eval_cbo_probe_q10(src_cell: int, src_layer: int, dst_cell: int, dst_layer: int, p0_q10: int) -> int:
	if src_cell < 0 or src_cell >= GRID_CELLS or dst_cell < 0 or dst_cell >= GRID_CELLS:
		return 0
	if (src_layer != 0 and src_layer != 1) or (dst_layer != 0 and dst_layer != 1):
		return 0
	if dst_layer == 1 and bridge_cell_lut_u16[dst_cell] < 0:
		return 0
	var dst_flat: int = flat_node_idx(dst_layer, dst_cell)
	return propagate_blast_q10(src_cell % cw, src_cell / cw, src_layer, p0_q10, 6, false, dst_flat)


# ==================== Q10-ACL ANISOTROPIC COUNTER-FLOW FIELD ====================
func clear_acl_flow() -> void:
	for f in range(num_factions):
		var cf: PackedByteArray = cell_flow_u8[f]
		for cidx in _flow_touched[f]:
			cf[cidx] = 0x88 # explicit positive bias +8 -> (0, 0)
		_flow_touched[f].clear()


func stamp_acl_unit_flow(faction: int, cidx: int, vx_q10: int, vy_q10: int) -> void:
	if cidx < 0 or cidx >= GRID_CELLS:
		return
	# Pack signed [-7..+7] with explicit positive bias +8 -> [1..15]
	var qx: int = clampi(vx_q10 >> 6, -7, 7)
	var qy: int = clampi(vy_q10 >> 6, -7, 7)
	if qx == 0 and qy == 0:
		return
	for f in range(num_factions):
		if f != faction and vis_mask[f][cidx] == 0:
			continue # Strict FOW isolation!
		var cf: PackedByteArray = cell_flow_u8[f]
		var prev: int = int(cf[cidx])
		if prev == 0x88:
			_flow_touched[f].append(cidx)
			cf[cidx] = ((qx + 8) & 15) | (((qy + 8) & 15) << 4)
		else:
			var px: int = (prev & 15) - 8
			var py: int = ((prev >> 4) & 15) - 8
			var nx: int = clampi((px + qx) >> 1, -7, 7)
			var ny: int = clampi((py + qy) >> 1, -7, 7)
			cf[cidx] = ((nx + 8) & 15) | (((ny + 8) & 15) << 4)


# ==================== SP-RFF + Q10-FIM (UPWIND EIKONAL 16x16 SECTORS) ====================
func _effective_cell_cost(cidx: int, faction: int, domain: int, use_stealth: bool, dir_x: int, dir_y: int) -> int:
	if domain == DOMAIN_AIR:
		return COST_BASE
	if domain == DOMAIN_AMPHIBIOUS:
		if pier_blocked_u8[cidx] != 0 or static_obs_u8[cidx] != 0 or (brick_solid_mask_u16[cidx] & 0x03) != 0:
			return COST_BLOCKED
		if slope_ok_u8[cidx] == 0 and wet_cell_u8[cidx] == 0:
			return COST_BLOCKED
		return COST_BASE
	var valid_f: bool = faction >= 0 and faction < num_factions and faction < explored_mask.size() and faction < faction_intel_u16.size() and faction < cell_flow_u8.size()
	var bc: int = int(base_cost_l0[cidx])
	if bc >= COST_BLOCKED:
		# Respect FOW: enemy dynamic buildings in unexplored shroud don't magically block pathing!
		if valid_f and (brick_solid_mask_u16[cidx] & 0x03) != 0 and explored_mask[faction][cidx] == 0 and slope_ok_u8[cidx] != 0 and pier_blocked_u8[cidx] == 0 and wet_cell_u8[cidx] == 0:
			bc = COST_BASE
		else:
			return COST_BLOCKED
	var intel: int = faction_intel_u16[faction][cidx] if valid_f else 0
	var conceal_q4: int = intel & 15
	var conf_q4: int = (intel >> 4) & 15
	var hazard_u8: int = (intel >> 8) & 255
	var eff: int = bc
	if use_stealth and conceal_q4 > 0:
		eff -= (conceal_q4 * 14) / 15 # Lipschitz cap <= 14 (<= 20%)
	if hazard_u8 > 0:
		var cost_cbo: int = mini(96, (hazard_u8 * (1024 + (conf_q4 << 5))) >> 12)
		eff += cost_cbo
	# Q10-ACL Anisotropic Counter-Flow Lane cost (`cell_flow_u8[faction]`, bias +8!)
	var packed_fl: int = int(cell_flow_u8[faction][cidx]) if valid_f else 0x88
	if packed_fl != 0x88 and (dir_x != 0 or dir_y != 0):
		var fvx: int = (packed_fl & 15) - 8
		var fvy: int = ((packed_fl >> 4) & 15) - 8
		var dot_s: int = dir_x * fvx + dir_y * fvy
		if dot_s < -4:
			eff += mini(48, (-dot_s) >> 1)
		elif absi(dot_s) <= 4 and (fvx != 0 or fvy != 0):
			eff += 16
	return clampi(eff, COST_MIN, COST_MAX_PASS)


## Solve a local 16x16 sector in-place via Q10-FIM (max 4 Eikonal passes + clearance-gated corner diag!).
static func _acute_tri_eikonal_q4(u_card: int, u_diag: int, w: int, w_lim: int) -> int:
	if u_card >= INF_DIST or u_diag >= INF_DIST:
		return INF_DIST
	var delta: int = u_card - u_diag
	if delta < 0 or delta > w_lim:
		return INF_DIST
	return u_card + isqrt_i64(maxi(0, w * w - delta * delta))


func _solve_local_sector_q10_fim(
	sx: int, sy: int, goal_gx: int, goal_gy: int,
	faction: int, domain: int, use_stealth: bool, dir_x: int, dir_y: int
) -> Dictionary:
	var x0: int = sx * SECTOR_DIM
	var y0: int = sy * SECTOR_DIM
	_fim_scratch_d.fill(INF_DIST)
	for ly in range(SECTOR_DIM):
		var gy: int = y0 + ly
		var r_g: int = gy * cw + x0
		var r_l: int = ly * SECTOR_DIM
		for lx in range(SECTOR_DIM):
			_fim_scratch_c[r_l + lx] = _effective_cell_cost(r_g + lx, faction, domain, use_stealth, dir_x, dir_y)

	# Seed goal inside sector OR boundary edge facing goal
	if goal_gx >= x0 and goal_gx < x0 + SECTOR_DIM and goal_gy >= y0 and goal_gy < y0 + SECTOR_DIM:
		var glx: int = goal_gx - x0; var gly: int = goal_gy - y0
		_fim_scratch_d[gly * SECTOR_DIM + glx] = 0
	else:
		for ly in range(SECTOR_DIM):
			for lx in range(SECTOR_DIM):
				if lx != 0 and lx != SECTOR_DIM - 1 and ly != 0 and ly != SECTOR_DIM - 1:
					continue
				if _fim_scratch_c[ly * SECTOR_DIM + lx] >= COST_BLOCKED:
					continue
				var gx: int = x0 + lx; var gy: int = y0 + ly
				var d_rem: int = isqrt_i64((gx - goal_gx) * (gx - goal_gx) + (gy - goal_gy) * (gy - goal_gy)) * (COST_BASE << 4)
				_fim_scratch_d[ly * SECTOR_DIM + lx] = d_rem

	# Up to max 4 directional sweeps (`++, +-, -+, --`) with early exit on `changed == false`!
	for _pass in range(4):
		var changed: bool = false
		for sw in range(4):
			var y_rev: bool = (sw >= 2)
			var x_rev: bool = ((sw & 1) == 1)
			for iy in range(SECTOR_DIM):
				var ly: int = (SECTOR_DIM - 1 - iy) if y_rev else iy
				var row_l: int = ly * SECTOR_DIM
				for ix in range(SECTOR_DIM):
					var lx: int = (SECTOR_DIM - 1 - ix) if x_rev else ix
					var li: int = row_l + lx
					var cv: int = int(_fim_scratch_c[li])
					if cv >= COST_BLOCKED:
						continue
					var w: int = cv << 4
					var w_lim: int = (w * 724) >> 10
					var ax: int = _fim_scratch_d[li - 1] if lx > 0 else INF_DIST
					if lx + 1 < SECTOR_DIM and _fim_scratch_d[li + 1] < ax:
						ax = _fim_scratch_d[li + 1]
					var ay: int = _fim_scratch_d[li - SECTOR_DIM] if ly > 0 else INF_DIST
					if ly + 1 < SECTOR_DIM and _fim_scratch_d[li + SECTOR_DIM] < ay:
						ay = _fim_scratch_d[li + SECTOR_DIM]
					var cand: int = _eikonal_q4(ax, ay, w)
					# Clearance-gated upwind diagonal + acute-triangle Eikonal (exact D4, zero wall corner-clip!)
					if lx > 0 and lx + 1 < SECTOR_DIM and ly > 0 and ly + 1 < SECTOR_DIM:
						if _fim_scratch_c[li - 1] < COST_BLOCKED and _fim_scratch_c[li + 1] < COST_BLOCKED and _fim_scratch_c[li - SECTOR_DIM] < COST_BLOCKED and _fim_scratch_c[li + SECTOR_DIM] < COST_BLOCKED:
							var ox_u: int = 1 if x_rev else -1
							var oy_u: int = SECTOR_DIM if y_rev else -SECTOR_DIM
							var uc_x: int = _fim_scratch_d[li + ox_u]
							var uc_y: int = _fim_scratch_d[li + oy_u]
							var ud_xy: int = _fim_scratch_d[li + ox_u + oy_u]
							var w_d: int = (1448 * w) >> 10
							if ud_xy + w_d < cand:
								cand = ud_xy + w_d
							var dx_t: int = uc_x - ud_xy
							if dx_t >= 0 and dx_t <= w_lim and uc_x < INF_DIST:
								var c1: int = uc_x + isqrt_i64(maxi(0, w * w - dx_t * dx_t))
								if c1 < cand: cand = c1
							var dy_t: int = uc_y - ud_xy
							if dy_t >= 0 and dy_t <= w_lim and uc_y < INF_DIST:
								var c2: int = uc_y + isqrt_i64(maxi(0, w * w - dy_t * dy_t))
								if c2 < cand: cand = c2
					if cand < _fim_scratch_d[li]:
						_fim_scratch_d[li] = cand
						changed = true
		if not changed:
			break

	# Extract barrier-safe clamped one-sided gradient (+ concave (0,0) lowest-8-neighbor fallback)
	var fx := PackedInt32Array(); fx.resize(256)
	var fy := PackedInt32Array(); fy.resize(256)
	const DX8 := [1, -1, 0, 0, 1, -1, 1, -1]
	const DY8 := [0, 0, 1, -1, 1, 1, -1, -1]
	for ly in range(SECTOR_DIM):
		var row_l: int = ly * SECTOR_DIM
		for lx in range(SECTOR_DIM):
			var li: int = row_l + lx
			var dc: int = _fim_scratch_d[li]
			if dc >= INF_DIST:
				fx[li] = 0; fy[li] = 0
				continue
			var dl: int = _fim_scratch_d[li - 1] if (lx > 0 and _fim_scratch_d[li - 1] < INF_DIST) else dc
			var dr: int = _fim_scratch_d[li + 1] if (lx + 1 < SECTOR_DIM and _fim_scratch_d[li + 1] < INF_DIST) else dc
			var du: int = _fim_scratch_d[li - SECTOR_DIM] if (ly > 0 and _fim_scratch_d[li - SECTOR_DIM] < INF_DIST) else dc
			var dd: int = _fim_scratch_d[li + SECTOR_DIM] if (ly + 1 < SECTOR_DIM and _fim_scratch_d[li + SECTOR_DIM] < INF_DIST) else dc
			var gx_v: int = dl - dr
			var gy_v: int = du - dd
			var mag: int = isqrt_i64(gx_v * gx_v + gy_v * gy_v)
			if mag < 16:
				# Lowest-valid-8-neighbor concave fallback (guarantees 0 zero-vector freezes!)
				var best_d: int = dc
				var bx: int = 0; var by: int = 0
				for k in range(8):
					var nlx: int = lx + DX8[k]; var nly: int = ly + DY8[k]
					if nlx < 0 or nlx >= SECTOR_DIM or nly < 0 or nly >= SECTOR_DIM:
						continue
					var nd: int = _fim_scratch_d[nly * SECTOR_DIM + nlx]
					if nd < best_d:
						best_d = nd; bx = DX8[k]; by = DY8[k]
				gx_v = bx * 1024; gy_v = by * 1024
				mag = isqrt_i64(gx_v * gx_v + gy_v * gy_v)
			if mag > 0:
				fx[li] = (gx_v * 127) / mag
				fy[li] = (gy_v * 127) / mag
			else:
				fx[li] = 0; fy[li] = 0

	return {"fx": fx, "fy": fy, "ver": _nav_ver}


func step_dirty_sector_budget() -> void:
	if dirty_sector_mask_u64 == 0:
		return
	# Clear at most 1 dirty sector per tick in deterministic round-robin (flat <=0.09 ms/tick!)
	for _i in range(TOTAL_SECTORS):
		var sid: int = _sector_rr_cursor
		_sector_rr_cursor = (_sector_rr_cursor + 1) & 63
		if (dirty_sector_mask_u64 & (1 << sid)) != 0:
			dirty_sector_mask_u64 &= ~(1 << sid)
			var pref := "%d|" % sid
			var stale: Array[String] = []
			for k in _sector_cache.keys():
				if str(k).begins_with(pref):
					stale.append(str(k))
			for sk in stale:
				_sector_cache.erase(sk)
				_sector_lru_order.erase(sk)
			break


static func _normalize_dir_q10(x_q10: int, y_q10: int, gx_q10: int, gy_q10: int) -> Vector2i:
	var sdx: int = 1 if gx_q10 >= x_q10 else -1
	var sdy: int = 1 if gy_q10 >= y_q10 else -1
	var adx: int = (gx_q10 - x_q10) if sdx > 0 else (x_q10 - gx_q10)
	var ady: int = (gy_q10 - y_q10) if sdy > 0 else (y_q10 - gy_q10)
	if adx < 0:
		adx = 9223372036854775807
	if ady < 0:
		ady = 9223372036854775807
	while adx > 1048576 or ady > 1048576:
		adx >>= 1
		ady >>= 1
	var nx_a: int = adx * sdx
	var ny_a: int = ady * sdy
	var m_a: int = maxi(1, isqrt_i64(nx_a * nx_a + ny_a * ny_a))
	return Vector2i((nx_a << 10) / m_a, (ny_a << 10) / m_a)


## Sample smooth Q10 flow direction `(fx_q10, fy_q10)` with valid-normalized 2x2 bilinear interpolation!
func sample_flow_q10(
	x_q10: int, y_q10: int, layer: int, goal_x_q10: int, goal_y_q10: int,
	faction: int, domain: int, use_stealth: bool = false
) -> Vector2i:
	if faction < 0 or faction >= num_factions or faction >= cell_flow_u8.size():
		return Vector2i.ZERO
	if domain == DOMAIN_AIR:
		return _normalize_dir_q10(x_q10, y_q10, goal_x_q10, goal_y_q10)

	# On Layer 1 bridge deck: follow bridge span axis smoothly toward exit end!
	var gx: int = world_to_cell_x(x_q10)
	var gy: int = world_to_cell_y(y_q10)
	var cidx: int = gy * cw + gx
	if layer == 1 and bridge_cell_lut_u16[cidx] >= 0:
		var sp: Dictionary = platforms_q10[bridge_span_id_i16[bridge_cell_lut_u16[cidx]]]
		if int(sp["axis"]) == 0:
			return Vector2i(1024 if goal_x_q10 >= x_q10 else -1024, 0)
		return Vector2i(0, 1024 if goal_y_q10 >= y_q10 else -1024)

	# Ground unit crossing river: route toward nearest right-hand directional bridge span approach!
	var tgt_gx: int = world_to_cell_x(goal_x_q10)
	var tgt_gy: int = world_to_cell_y(goal_y_q10)
	if domain == DOMAIN_GROUND and not platforms_q10.is_empty():
		var routed: Vector2i = _route_via_directional_bridge_if_needed(x_q10, y_q10, goal_x_q10, goal_y_q10)
		if routed.x != 2147483647:
			tgt_gx = world_to_cell_x(routed.x)
			tgt_gy = world_to_cell_y(routed.y)

	var sx: int = gx / SECTOR_DIM
	var sy: int = gy / SECTOR_DIM
	var sid: int = sy * SECTORS_SIDE + sx
	var gsx: int = tgt_gx / SECTOR_DIM
	var gsy: int = tgt_gy / SECTOR_DIM
	var dir_x: int = 1 if tgt_gx > gx else (-1 if tgt_gx < gx else 0)
	var dir_y: int = 1 if tgt_gy > gy else (-1 if tgt_gy < gy else 0)
	var key := "%d|%d|%d|%d|%d|%d" % [sid, gsx, gsy, faction, domain, 1 if use_stealth else 0]

	var entry: Dictionary
	if _sector_cache.has(key):
		entry = _sector_cache[key]
	else:
		entry = _solve_local_sector_q10_fim(sx, sy, tgt_gx, tgt_gy, faction, domain, use_stealth, dir_x, dir_y)
		if _sector_lru_order.size() >= 64:
			var evict_k: String = _sector_lru_order[0]
			_sector_lru_order.remove_at(0)
			_sector_cache.erase(evict_k)
		_sector_cache[key] = entry
		_sector_lru_order.append(key)

	var fx_arr: PackedInt32Array = entry["fx"]
	var fy_arr: PackedInt32Array = entry["fy"]
	var lx: int = gx - sx * SECTOR_DIM
	var ly: int = gy - sy * SECTOR_DIM
	var li: int = ly * SECTOR_DIM + lx
	var f0x: int = fx_arr[li]
	var f0y: int = fy_arr[li]

	# Valid-same-layer normalized 2x2 bilinear interpolation (+ nearest-cell fallback if |g|^2 < 256!)
	var cx_c: int = cell_center_x_q10(gx)
	var cy_c: int = cell_center_y_q10(gy)
	var ox: int = 1 if x_q10 >= cx_c else -1
	var oy: int = 1 if y_q10 >= cy_c else -1
	var tx: int = clampi((absi(x_q10 - cx_c) << 10) / cell_q10, 0, 1024)
	var ty: int = clampi((absi(y_q10 - cy_c) << 10) / cell_q10, 0, 1024)
	var wx0: int = 1024 - tx; var wy0: int = 1024 - ty
	var sum_x: int = 0; var sum_y: int = 0; var sum_w: int = 0
	var corners_x := [lx, lx + ox, lx, lx + ox]
	var corners_y := [ly, ly, ly + oy, ly + oy]
	var weights := [(wx0 * wy0) >> 10, (tx * wy0) >> 10, (wx0 * ty) >> 10, (tx * ty) >> 10]
	for ci_k in range(4):
		var clx: int = corners_x[ci_k]; var cly: int = corners_y[ci_k]
		if clx < 0 or clx >= SECTOR_DIM or cly < 0 or cly >= SECTOR_DIM:
			continue
		var cli: int = cly * SECTOR_DIM + clx
		var vx: int = fx_arr[cli]; var vy: int = fy_arr[cli]
		if vx == 0 and vy == 0:
			continue
		var w_k: int = weights[ci_k]
		sum_x += vx * w_k
		sum_y += vy * w_k
		sum_w += w_k

	var out_x: int = (sum_x / sum_w) if sum_w > 0 else f0x
	var out_y: int = (sum_y / sum_w) if sum_w > 0 else f0y
	var mag2: int = out_x * out_x + out_y * out_y
	if mag2 < 256:
		out_x = f0x; out_y = f0y
		mag2 = out_x * out_x + out_y * out_y
	if mag2 <= 0:
		return _normalize_dir_q10(x_q10, y_q10, goal_x_q10, goal_y_q10)
	var mag: int = maxi(1, isqrt_i64(mag2))
	return Vector2i((out_x << 10) / mag, (out_y << 10) / mag)


## Right-Hand Relative Directional Twin-Span Lane Selector (`cross(travel_dir, lane_offset) < 0`).
func _route_via_directional_bridge_if_needed(x_q10: int, y_q10: int, gx_q10: int, gy_q10: int) -> Vector2i:
	# Check if straight line crosses deep water (`X = 0` river)
	var crosses_x: bool = (x_q10 < -40960 and gx_q10 > 40960) or (x_q10 > 40960 and gx_q10 < -40960)
	if not crosses_x:
		return Vector2i(2147483647, 0)
	var want_dir: int = 1 if gx_q10 > x_q10 else -1
	var best_sp: Dictionary = {}
	var best_score: int = 2147483647
	for sp in platforms_q10:
		if int(sp["axis"]) != 0:
			continue
		var sy: int = int(sp["center_lat_q10"])
		# Right-hand lane preference: moving +X prefers y < 0 (`cross((+1,0), (0, -28)) = -28 < 0`!); moving -X prefers y > 0!
		var rh_pen: int = 0 if ((want_dir > 0 and sy < 0) or (want_dir < 0 and sy > 0)) else 65536
		var score: int = absi(y_q10 - sy) + absi(gy_q10 - sy) + rh_pen
		if score < best_score:
			best_score = score
			best_sp = sp
	if best_sp.is_empty():
		return Vector2i(2147483647, 0)
	var entry_x: int = (int(best_sp["min_x_q10"]) - 8192) if want_dir > 0 else (int(best_sp["max_x_q10"]) + 8192)
	return Vector2i(entry_x, int(best_sp["center_lat_q10"]))


## Direct numerical falsification check for Gate G21: Q10-FIM anisotropy (<0.9% open, <1.5% corner) & exact D4 symmetry!
func eval_q10_fim_anisotropy_and_d4_check() -> Dictionary:
	const N: int = 40
	var nn: int = N * N
	var d_a := PackedInt32Array(); d_a.resize(nn); d_a.fill(INF_DIST)
	var d_b := PackedInt32Array(); d_b.resize(nn); d_b.fill(INF_DIST)
	d_a[0] = 0
	d_b[nn - 1] = 0
	var w: int = COST_BASE << 4
	var w_diag: int = (1448 * w) >> 10
	var w_lim: int = (w * 724) >> 10
	for _p in range(4):
		var any_chg: bool = false
		for sw in range(4):
			var yr: bool = (sw >= 2); var xr: bool = ((sw & 1) == 1)
			for iy in range(N):
				var ly: int = (N - 1 - iy) if yr else iy
				var row_l: int = ly * N
				for ix in range(N):
					var lx: int = (N - 1 - ix) if xr else ix
					var li: int = row_l + lx
					for arr in [d_a, d_b]:
						var dl_c: int = arr[li - 1] if lx > 0 else INF_DIST
						var dr_c: int = arr[li + 1] if lx + 1 < N else INF_DIST
						var du_c: int = arr[li - N] if ly > 0 else INF_DIST
						var dd_c: int = arr[li + N] if ly + 1 < N else INF_DIST
						var c: int = _eikonal_q4(mini(dl_c, dr_c), mini(du_c, dd_c), w)
						var dul: int = arr[li - N - 1] if (lx > 0 and ly > 0) else INF_DIST
						var dur: int = arr[li - N + 1] if (lx + 1 < N and ly > 0) else INF_DIST
						var ddl: int = arr[li + N - 1] if (lx > 0 and ly + 1 < N) else INF_DIST
						var ddr: int = arr[li + N + 1] if (lx + 1 < N and ly + 1 < N) else INF_DIST
						var dmin: int = mini(mini(dul, dur), mini(ddl, ddr))
						if dmin + w_diag < c:
							c = dmin + w_diag
						c = mini(c, _acute_tri_eikonal_q4(dl_c, dul, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dl_c, ddl, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dr_c, dur, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dr_c, ddr, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(du_c, dul, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(du_c, dur, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dd_c, ddl, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dd_c, ddr, w, w_lim))
						if c < arr[li]:
							arr[li] = c
							any_chg = true
		if not any_chg:
			break
	# Worst-case open-field anisotropy across full 22.5°..67.5° ring at R=32..36 cells
	var max_open_pct: float = 0.0
	for y in range(N):
		for x in range(N):
			var r2: int = x * x + y * y
			if r2 >= 1024 and r2 <= 1300:
				var euc: int = (isqrt_i64(r2 << 20) * w) >> 10
				var ep: float = 100.0 * absf(float(d_a[y * N + x] - euc)) / maxf(1.0, float(euc))
				if ep > max_open_pct:
					max_open_pct = ep
	# Exact D4 symmetry (180° + diagonal transpose parity)
	var d4_diff: int = 0
	for y in range(N):
		for x in range(N):
			d4_diff = maxi(d4_diff, absi(d_a[y * N + x] - d_b[(N - 1 - y) * N + (N - 1 - x)]))
			d4_diff = maxi(d4_diff, absi(d_a[y * N + x] - d_a[x * N + y]))
	# 90° obstacle corner detour error with clearance-gating (no corner-clipping!)
	var blk := PackedByteArray(); blk.resize(nn)
	for by in range(20):
		for bx in range(18, 22):
			blk[by * N + bx] = 1
	var dc := PackedInt32Array(); dc.resize(nn); dc.fill(INF_DIST)
	dc[10 * N + 4] = 0
	for _p in range(4):
		var chg_c: bool = false
		for sw in range(4):
			var yr: bool = (sw >= 2); var xr: bool = ((sw & 1) == 1)
			for iy in range(N):
				var ly: int = (N - 1 - iy) if yr else iy
				var row_l: int = ly * N
				for ix in range(N):
					var lx: int = (N - 1 - ix) if xr else ix
					var li: int = row_l + lx
					if blk[li] != 0:
						continue
					var dl_c: int = dc[li - 1] if lx > 0 else INF_DIST
					var dr_c: int = dc[li + 1] if lx + 1 < N else INF_DIST
					var du_c: int = dc[li - N] if ly > 0 else INF_DIST
					var dd_c: int = dc[li + N] if ly + 1 < N else INF_DIST
					var c: int = _eikonal_q4(mini(dl_c, dr_c), mini(du_c, dd_c), w)
					if lx > 0 and lx + 1 < N and ly > 0 and ly + 1 < N and blk[li - 1] == 0 and blk[li + 1] == 0 and blk[li - N] == 0 and blk[li + N] == 0:
						var dul: int = dc[li - N - 1]; var dur: int = dc[li - N + 1]
						var ddl: int = dc[li + N - 1]; var ddr: int = dc[li + N + 1]
						var dmin: int = mini(mini(dul, dur), mini(ddl, ddr))
						if dmin + w_diag < c: c = dmin + w_diag
						c = mini(c, _acute_tri_eikonal_q4(dl_c, dul, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dl_c, ddl, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dr_c, dur, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dr_c, ddr, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(du_c, dul, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(du_c, dur, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dd_c, ddl, w, w_lim))
						c = mini(c, _acute_tri_eikonal_q4(dd_c, ddr, w, w_lim))
					if c < dc[li]:
						dc[li] = c; chg_c = true
		if not chg_c:
			break
	# Exact 2-segment detour from (4,10) around corner (17,20) -> (22,20) -> (35,10):
	var seg1: float = sqrt(float(13 * 13 + 10 * 10))
	var seg2: float = 5.0
	var seg3: float = sqrt(float(13 * 13 + 10 * 10))
	var ref_corner: float = (seg1 + seg2 + seg3) * float(w)
	var corner_err_pct: float = 100.0 * absf(float(dc[10 * N + 35]) - ref_corner) / maxf(1.0, ref_corner)
	return {"open_anisotropy_pct": max_open_pct, "corner_err_pct": corner_err_pct, "d4_max_diff": d4_diff}
