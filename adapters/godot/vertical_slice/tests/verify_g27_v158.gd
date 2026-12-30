@tool
extends RefCounted

## VoxelStack Studio v1.5.8 — Gate G27-v158 (aliases G27, G27-TERRAIN2D) Verification
## Headless: G27-CPU-TRACK-A (standalone TileSet .tres + TileMapLayer .tscn without .import),
##           G27-CPU-TRACK-B (VoxelTerrainCanvas2D: 5 maps, corrupt rejection, 6-yaw roundtrip,
##                            crater flooding vs dry desert, foreground cliff occlusion).
## Live Vulkan: G27-VK-TERRAIN-2D (1280x720 showcase capture, rotation/crater pixel diffs,
##              360° PointLight2D NORMAL parity at 135°/270°, live occlusion check, Track A light delta).

const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _VoxelAtlasLRU := preload("res://voxel_path_b/VoxelAtlasLRU.gd")

const TEMP_ROOT := "/tmp/g27_tileset_test"
const MAPS_DIR := "res://rts_template/maps"
const SKIRMISH_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const DESERT_MAP := "res://rts_template/maps/desert_canyon.vsmap.json"
const ALL_MAPS: Array[String] = [
	"skirmish_valley.vsmap.json",
	"desert_canyon.vsmap.json",
	"arctic_ridge.vsmap.json",
	"archipelago_straits.vsmap.json",
	"urban_ruins.vsmap.json",
]
const ROUNDTRIP_YAWS: Array[float] = [0.0, 45.0, 90.0, 135.0, 225.0, 315.0]
const SHOWCASE_REL_PATH := "res://../../docs/media/v158_terrain2d_tileset_showcase.png"
const VP_W: int = 1280
const VP_H: int = 720

var _assert_fn: Callable = Callable()
var _root_node: Node = null

# Vulkan gate state
var _vk_phase: int = 0
var _vk_sub: int = 0
var _vk_wait: int = 0
var _vk_baseline_orphans: int = 0
var _vk_vp: SubViewport = null
var _vk_world: Node2D = null
var _vk_cam: Camera2D = null
var _vk_modulate: CanvasModulate = null
var _vk_terrain: Node2D = null
var _vk_batch: Node2D = null
var _vk_light: PointLight2D = null
var _vk_units: Array[Dictionary] = []
var _vk_occ_unit: Node2D = null
var _vk_track_a_root: Node2D = null
var _vk_track_a_center: Vector2 = Vector2.ZERO
var _vk_pa_paths: Dictionary = {}
var _vk_map2d_tscn: String = ""

var _vk_img_prev: Image = null
var _vk_img_pre_crater: Image = null
var _vk_img_lit_a: Image = null
var _vk_img_ta_off: Image = null
var _vk_img_m201_wall: Image = null
var _vk_m2_vp: SubViewport = null
var _vk_m2_unit: Node2D = null
var _vk_m2_ref_px: int = 0
var _vk_m2_occ_px: int = 0
var _vk_m2_zero_px: int = 0
var _vk_m201_diff: float = 0.0
var _vk_yaw_diffs: Array[float] = []
var _vk_crater_diff: float = 0.0
var _vk_norm_delta_135: float = 0.0
var _vk_norm_delta_270: float = 0.0
var _vk_ta_lum_delta: float = 0.0
var _vk_captured: bool = false
var _vk_terrain_dc: int = -1
var _vk_terrain_children: int = -1

# Handover telemetry
var _g27_cpu_maps_ok: int = 0
var _g27_cpu_rt_max_err: float = 999.0
var _g27_cpu_ts_tiles: int = 0
var _g27_cpu_map_cells: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


static func _repo_root_abs() -> String:
	return ProjectSettings.globalize_path("res://../..").simplify_path()


static func _rm_dir_recursive(abs_dir: String) -> void:
	if abs_dir.is_empty() or not DirAccess.dir_exists_absolute(abs_dir):
		return
	var da := DirAccess.open(abs_dir)
	if da == null:
		return
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if fn != "." and fn != "..":
			var p: String = abs_dir.path_join(fn)
			if da.current_is_dir():
				_rm_dir_recursive(p)
			else:
				DirAccess.remove_absolute(p)
		fn = da.get_next()
	da.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


static func _cleanup_temp_root() -> void:
	_rm_dir_recursive(TEMP_ROOT)


static func _make_radial_light_texture(size: int = 256) -> GradientTexture2D:
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.42, 1.0])
	grad.colors = PackedColorArray([
		Color(1.0, 1.0, 1.0, 1.0),
		Color(1.0, 0.96, 0.88, 0.48),
		Color(1.0, 0.90, 0.72, 0.0),
	])
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.width = size
	tex.height = size
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	return tex


## Build a deterministic synthetic vsmap/1 dictionary with a sharp central mesa
## of height `mesa_h` inside `[x0..x1, y0..y1]` (zero water, crisp 4-sided cliffs).
static func _make_synthetic_cliff_vsmap(
	x0: float, x1: float, y0: float, y1: float, mesa_h: float = 38.0
) -> Dictionary:
	var gw: int = 33
	var gd: int = 33
	var cell_sz: float = 8.0
	var hw: float = float(gw - 1) * cell_sz * 0.5
	var hd: float = float(gd - 1) * cell_sz * 0.5

	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	for iy in range(gd):
		var wy: float = float(iy) * cell_sz - hd
		for ix in range(gw):
			var wx: float = float(ix) * cell_sz - hw
			var h: float = mesa_h if (wx >= x0 and wx <= x1 and wy >= y0 and wy <= y1) else 0.0
			spb.put_32(int(round(h * 1024.0)))
	var raw_h: PackedByteArray = spb.data_array
	var comp_h: PackedByteArray = raw_h.compress(FileAccess.COMPRESSION_DEFLATE)

	var s_sz: int = 32
	var raw_s := PackedByteArray()
	raw_s.resize(s_sz * s_sz * 4)
	for i in range(s_sz * s_sz):
		var o: int = i * 4
		raw_s[o] = 220
		raw_s[o + 1] = 35
		raw_s[o + 2] = 0
		raw_s[o + 3] = 0
	var comp_s: PackedByteArray = raw_s.compress(FileAccess.COMPRESSION_DEFLATE)

	return {
		"schema": "vsmap/1",
		"name": "g27_synthetic_cliff",
		"biome": "desert",
		"grid_w": gw,
		"grid_d": gd,
		"cell_size_q10": int(round(cell_sz * 1024.0)),
		"water_level_q10": -999 * 1024,
		"heights_q10_bytes": raw_h.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(comp_h),
		"splat_size": s_sz,
		"splat_rgba8_bytes": raw_s.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(comp_s),
	}


static func _make_tall_thin_wall_vsmap(with_wall: bool) -> Dictionary:
	var gw: int = 33
	var gd: int = 33
	var cell_sz: float = 8.0
	var hw: float = float(gw - 1) * cell_sz * 0.5
	var hd: float = float(gd - 1) * cell_sz * 0.5

	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	for iy in range(gd):
		var wy: float = float(iy) * cell_sz - hd
		for ix in range(gw):
			var wx: float = float(ix) * cell_sz - hw
			var h: float = 0.0
			if ix == 0 and iy == 0:
				h = -48.0 # forces z_min_vox = -56.0
			elif ix == gw - 1 and iy == gd - 1:
				h = 176.0 # forces z_max_vox = 180.0 (z_span = 236.0)
			elif with_wall and absf(wx) <= 48.0 and wy >= 0.0 and wy <= 8.0:
				h = 40.0
			spb.put_32(int(round(h * 1024.0)))
	var raw_h: PackedByteArray = spb.data_array
	var comp_h: PackedByteArray = raw_h.compress(FileAccess.COMPRESSION_DEFLATE)

	var s_sz: int = 32
	var raw_s := PackedByteArray()
	raw_s.resize(s_sz * s_sz * 4)
	for i in range(s_sz * s_sz):
		var o: int = i * 4
		raw_s[o] = 220
		raw_s[o + 1] = 35
		raw_s[o + 2] = 0
		raw_s[o + 3] = 0
	var comp_s: PackedByteArray = raw_s.compress(FileAccess.COMPRESSION_DEFLATE)

	return {
		"schema": "vsmap/1",
		"name": "g27_tall_thin_wall",
		"biome": "desert",
		"grid_w": gw,
		"grid_d": gd,
		"cell_size_q10": int(round(cell_sz * 1024.0)),
		"water_level_q10": -999 * 1024,
		"heights_q10_bytes": raw_h.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(comp_h),
		"splat_size": s_sz,
		"splat_rgba8_bytes": raw_s.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(comp_s),
	}


static func _count_alpha_pixels(img: Image, min_a: float) -> int:
	if img == null or img.is_empty():
		return 0
	var cnt: int = 0
	for y in range(img.get_height()):
		for x in range(img.get_width()):
			if img.get_pixel(x, y).a > min_a:
				cnt += 1
	return cnt


func _generate_track_a_bundle() -> Dictionary:
	_cleanup_temp_root()
	var ts_dir: String = TEMP_ROOT.path_join("tileset")
	var map_dir: String = TEMP_ROOT.path_join("map2d")
	DirAccess.make_dir_recursive_absolute(ts_dir)
	DirAccess.make_dir_recursive_absolute(map_dir)

	var repo_root: String = _repo_root_abs()
	var cli_py: String = repo_root.path_join("cli.py")
	var map_abs: String = repo_root.path_join("adapters/godot/rts_template/maps/skirmish_valley.vsmap.json")

	var out_ts: Array = []
	var rc_ts: int = OS.execute("python3", [
		cli_py, "export-tileset",
		"--biome", "desert",
		"--mode", "blob47",
		"--tile-vox", "16",
		"--floors", "2",
		"--elev-deg", "42.8",
		"--out", ts_dir,
	], out_ts, true)

	var out_m: Array = []
	var rc_m: int = OS.execute("python3", [
		cli_py, "export-map-2d",
		map_abs,
		"--mode", "blob47",
		"--tile-vox", "16",
		"--floors", "2",
		"--elev-deg", "42.8",
		"--out", map_dir,
	], out_m, true)

	return {
		"rc_ts": rc_ts,
		"log_ts": "\n".join(out_ts),
		"tres_path": ts_dir.path_join("desert_blob47_tileset.tres"),
		"rc_m": rc_m,
		"log_m": "\n".join(out_m),
		"tscn_path": map_dir.path_join("skirmish_valley_2d.tscn"),
	}


func _export_path_a_assets() -> Dictionary:
	var repo_root: String = _repo_root_abs()
	var cli_py: String = repo_root.path_join("cli.py")
	var assets_abs: String = repo_root.path_join("adapters/godot/vertical_slice/assets")
	var result: Dictionary = {}
	for asset_name in ["grizzly_v2", "pine_tree", "hover_skiff"]:
		var out_dir: String = TEMP_ROOT.path_join("pa_" + asset_name)
		var vsvox_p: String = assets_abs.path_join(asset_name + ".vsvox")
		var meta_p: String = out_dir.path_join("metadata.json")
		if not FileAccess.file_exists(meta_p):
			DirAccess.make_dir_recursive_absolute(out_dir)
			var log_arr: Array = []
			var rc: int = OS.execute("python3", [cli_py, "export-path-a", vsvox_p, "--out", out_dir], log_arr, true)
			_assert_true(rc == 0 and FileAccess.file_exists(meta_p), "G27-VK-TERRAIN-2D export-path-a failed for %s (rc=%d)" % [asset_name, rc])
		result[asset_name] = meta_p
	return result


static func _mean_abs_image_diff(a: Image, b: Image) -> float:
	if a == null or b == null or a.get_size() != b.get_size():
		return 0.0
	var w: int = a.get_width()
	var h: int = a.get_height()
	var step: int = 8
	var sum: float = 0.0
	var count: int = 0
	var y: int = 0
	while y < h:
		var x: int = 0
		while x < w:
			var ca: Color = a.get_pixel(x, y)
			var cb: Color = b.get_pixel(x, y)
			sum += (absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b)) / 3.0
			count += 1
			x += step
		y += step
	return (sum / float(count)) if count > 0 else 0.0


static func _patch_mean_luma(img: Image, center: Vector2, half_sz: int = 8) -> float:
	if img == null or img.is_empty():
		return 0.0
	var w: int = img.get_width()
	var h: int = img.get_height()
	var cx: int = clampi(int(round(center.x)), half_sz, w - 1 - half_sz)
	var cy: int = clampi(int(round(center.y)), half_sz, h - 1 - half_sz)
	var sum: float = 0.0
	var count: int = 0
	for y in range(cy - half_sz, cy + half_sz + 1):
		for x in range(cx - half_sz, cx + half_sz + 1):
			var c: Color = img.get_pixel(x, y)
			sum += 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			count += 1
	return (sum / float(count)) if count > 0 else 0.0


static func _measure_luma_stats(img: Image) -> Dictionary:
	if img == null or img.is_empty():
		return {"stddev": 0.0, "range": 0.0, "min": 0.0, "max": 0.0}
	var w: int = img.get_width()
	var h: int = img.get_height()
	var step: int = 16
	var vals: PackedFloat32Array = PackedFloat32Array()
	var sum: float = 0.0
	var lo: float = 1.0
	var hi: float = 0.0
	var y: int = 0
	while y < h:
		var x: int = 0
		while x < w:
			var c: Color = img.get_pixel(x, y)
			var l: float = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			vals.append(l)
			sum += l
			if l < lo:
				lo = l
			if l > hi:
				hi = l
			x += step
		y += step
	if vals.is_empty():
		return {"stddev": 0.0, "range": 0.0, "min": 0.0, "max": 0.0}
	var mean: float = sum / float(vals.size())
	var var_s: float = 0.0
	for v in vals:
		var d: float = v - mean
		var_s += d * d
	return {"stddev": sqrt(var_s / float(vals.size())), "range": hi - lo, "min": lo, "max": hi}


# ---------------------------------------------------------------------------
# Headless Gates Entry Point
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	_assert_fn = assert_cb
	_root_node = root_node
	_test_g27_cpu_track_a()
	_test_g27_cpu_track_b()
	_test_g27_m2_regressions()
	_test_g27_pb_math_regressions()
	_cleanup_temp_root()
	_root_node = null
	_assert_fn = Callable()


# ---------------------------------------------------------------------------
# Headless Gate 1: G27-CPU-TRACK-A
# ---------------------------------------------------------------------------

func _test_g27_cpu_track_a() -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var gen: Dictionary = _generate_track_a_bundle()
	_assert_true(int(gen["rc_ts"]) == 0 and FileAccess.file_exists(str(gen["tres_path"])), "G27-CPU-TRACK-A export-tileset failed (rc=%d): %s" % [int(gen["rc_ts"]), str(gen["log_ts"])])
	_assert_true(int(gen["rc_m"]) == 0 and FileAccess.file_exists(str(gen["tscn_path"])), "G27-CPU-TRACK-A export-map-2d failed (rc=%d): %s" % [int(gen["rc_m"]), str(gen["log_m"])])
	if int(gen["rc_ts"]) != 0 or int(gen["rc_m"]) != 0:
		return

	# Ensure zero .import sidecars exist anywhere in /tmp/g27_tileset_test
	var has_import: bool = false
	for sub in ["tileset", "map2d"]:
		var da := DirAccess.open(TEMP_ROOT.path_join(sub))
		if da != null:
			da.list_dir_begin()
			var fn: String = da.get_next()
			while not fn.is_empty():
				if fn.ends_with(".import"):
					has_import = true
				fn = da.get_next()
			da.list_dir_end()
	_assert_true(not has_import, "G27-CPU-TRACK-A found unexpected .import file in temp dir")

	# Load standalone .tres with CACHE_MODE_IGNORE
	var ts_res: Resource = ResourceLoader.load(str(gen["tres_path"]), "", ResourceLoader.CACHE_MODE_IGNORE)
	_assert_true(ts_res is TileSet, "G27-CPU-TRACK-A loaded resource is not a TileSet")
	if ts_res is TileSet:
		var ts := ts_res as TileSet
		_assert_true(ts.get_physics_layers_count() >= 1, "G27-CPU-TRACK-A TileSet physics_layers < 1")
		_assert_true(ts.get_navigation_layers_count() >= 1, "G27-CPU-TRACK-A TileSet navigation_layers < 1")
		_assert_true(ts.get_terrain_sets_count() >= 1, "G27-CPU-TRACK-A TileSet terrain_sets < 1")
		_assert_true(ts.get_source_count() >= 1, "G27-CPU-TRACK-A TileSet has no sources")
		if ts.get_source_count() >= 1:
			var src: TileSetSource = ts.get_source(ts.get_source_id(0))
			_assert_true(src is TileSetAtlasSource, "G27-CPU-TRACK-A source 0 is not TileSetAtlasSource")
			if src is TileSetAtlasSource:
				var atlas := src as TileSetAtlasSource
				var n_tiles: int = atlas.get_tiles_count()
				_g27_cpu_ts_tiles = n_tiles
				_assert_true(n_tiles >= 47, "G27-CPU-TRACK-A expected >=47 tiles in blob47 atlas, got %d" % n_tiles)
				_assert_true(atlas.texture is CanvasTexture, "G27-CPU-TRACK-A atlas texture is not CanvasTexture")
				if atlas.texture is CanvasTexture:
					var ct := atlas.texture as CanvasTexture
					_assert_true(ct.diffuse_texture != null, "G27-CPU-TRACK-A CanvasTexture.diffuse_texture is null")
					_assert_true(ct.normal_texture != null, "G27-CPU-TRACK-A CanvasTexture.normal_texture is null")
				var pos_origin_count: int = 0
				for ti in range(n_tiles):
					var coord: Vector2i = atlas.get_tile_id(ti)
					var td: TileData = atlas.get_tile_data(coord, 0)
					if td != null and td.texture_origin.y > 0:
						pos_origin_count += 1
				_assert_true(pos_origin_count > 0, "G27-CPU-TRACK-A expected texture_origin.y > 0 for upward lift (got 0/%d)" % n_tiles)

	# Load & instantiate standalone .tscn
	var sc_res: Resource = ResourceLoader.load(str(gen["tscn_path"]), "", ResourceLoader.CACHE_MODE_IGNORE)
	_assert_true(sc_res is PackedScene, "G27-CPU-TRACK-A failed to load skirmish_valley_2d.tscn as PackedScene")
	var total_cells: int = 0
	var layer_count: int = 0
	var road_nav_ok: bool = false
	if sc_res is PackedScene:
		var map_root: Node = (sc_res as PackedScene).instantiate()
		_assert_true(map_root is Node2D, "G27-CPU-TRACK-A scene root is not Node2D")
		if map_root is Node2D:
			_assert_true(not (map_root as Node2D).y_sort_enabled, "G27-CPU-TRACK-A scene root y_sort_enabled must be false")
		var road_node: Node = map_root.get_node_or_null("RoadLayer")
		_assert_true(road_node is TileMapLayer, "G27-CPU-TRACK-A missing RoadLayer TileMapLayer")
		if road_node is TileMapLayer:
			road_nav_ok = not (road_node as TileMapLayer).navigation_enabled
			_assert_true(road_nav_ok, "G27-CPU-TRACK-A RoadLayer.navigation_enabled must be false")
		for ch in map_root.get_children():
			if ch is TileMapLayer:
				layer_count += 1
				total_cells += (ch as TileMapLayer).get_used_cells().size()
		_g27_cpu_map_cells = total_cells
		_assert_true(layer_count >= 3, "G27-CPU-TRACK-A expected >=3 TileMapLayer nodes, got %d" % layer_count)
		_assert_true(total_cells > 100, "G27-CPU-TRACK-A expected >100 total used cells, got %d" % total_cells)
		map_root.free()

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_assert_true(orphans_d == 0, "G27-CPU-TRACK-A orphan leak: delta=%d" % orphans_d)
	print("PASS G27-CPU-TRACK-A: tileset=%d tiles (normal+diffuse+lift>0) | map=%d layers, %d cells | RoadLayer.nav=%s | no .import | orphans=%d" % [
		_g27_cpu_ts_tiles, layer_count, total_cells, str(not road_nav_ok), orphans_d,
	])


# ---------------------------------------------------------------------------
# Headless Gate 2: G27-CPU-TRACK-B
# ---------------------------------------------------------------------------

func _test_g27_cpu_track_b() -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var terr := _VoxelTerrainCanvas2D.new()
	var maps_ok: int = 0
	var max_vram: int = 0

	# 1. Load all 5 maps
	for mfile in ALL_MAPS:
		var res: Dictionary = terr.load_vsmap(MAPS_DIR.path_join(mfile))
		var ok: bool = bool(res.get("ok", false))
		var tel: Dictionary = terr.get_telemetry()
		var dc: int = int(tel.get("draw_calls", -1))
		var cc: int = int(tel.get("child_count", -1))
		var vram: int = int(tel.get("vram_bytes", 9999999))
		if vram > max_vram:
			max_vram = vram
		_assert_true(ok, "G27-CPU-TRACK-B failed to load %s: %s" % [mfile, str(res.get("error", ""))])
		_assert_true(dc == 1, "G27-CPU-TRACK-B %s draw_calls=%d != 1" % [mfile, dc])
		_assert_true(cc == 0, "G27-CPU-TRACK-B %s child_count=%d != 0" % [mfile, cc])
		_assert_true(vram > 0 and vram <= 262144, "G27-CPU-TRACK-B %s vram_bytes=%d > 262144" % [mfile, vram])
		if ok and dc == 1 and cc == 0 and vram <= 262144:
			maps_ok += 1
	_g27_cpu_maps_ok = maps_ok

	# 2. Negative controls: missing, bad schema, truncated heights, mismatched byte counts
	_assert_true(not bool(terr.load_vsmap("res://rts_template/maps/__does_not_exist__.vsmap.json").get("ok", true)), "G27-CPU-TRACK-B missing map must return ok=false")
	_assert_true(not bool(terr.load_vsmap_dict({"schema": "bad/9"}).get("ok", true)), "G27-CPU-TRACK-B bad schema must return ok=false")
	_assert_true(not bool(terr.load_vsmap_dict({
		"schema": "vsmap/1", "grid_w": 17, "grid_d": 17, "cell_size_q10": 8192,
		"splat_size": 16, "heights_q10_bytes": 17 * 17 * 4,
		"heights_q10_i32_zlib_b64": "eJz/", "splat_rgba8_bytes": 16 * 16 * 4, "splat_rgba8_zlib_b64": "eJz/",
	}).get("ok", true)), "G27-CPU-TRACK-B corrupt zlib payload must return ok=false")
	_assert_true(not bool(terr.load_vsmap_dict({
		"schema": "vsmap/1", "grid_w": 17, "grid_d": 17, "cell_size_q10": 8192,
		"splat_size": 16, "heights_q10_bytes": 4, "heights_q10_i32_zlib_b64": "AAAA",
		"splat_rgba8_bytes": 16 * 16 * 4, "splat_rgba8_zlib_b64": "AAAA",
	}).get("ok", true)), "G27-CPU-TRACK-B mismatched byte count must return ok=false")

	# 3. Coordinate roundtrip across 6 yaws + non-zero camera pan & zoom
	var res_sk: Dictionary = terr.load_vsmap(SKIRMISH_MAP)
	_assert_true(bool(res_sk.get("ok", false)), "G27-CPU-TRACK-B reload skirmish_valley failed")
	var cam := Camera2D.new()
	cam.offset = Vector2(43.0, -29.0)
	cam.zoom = Vector2(1.35, 1.35)
	if _root_node != null:
		_root_node.add_child(cam)
		_root_node.add_child(terr)
		cam.enabled = true

	var max_rt_err: float = 0.0
	var probes: Array[Vector2] = [
		Vector2(-140.0, -80.0),
		Vector2(-80.0, 20.0),
		Vector2(0.0, 0.0),
		Vector2(110.0, -16.0),
		Vector2(144.0, -216.0),
	]
	for yaw in ROUNDTRIP_YAWS:
		terr.camera_yaw_deg = yaw
		terr.camera_center_vs = Vector2(36.0, -24.0)
		terr.pixel_scale = 2.0 if int(yaw) % 90 == 0 else 3.0
		for pxy in probes:
			var wz: float = terr.sample_height(pxy.x, pxy.y)
			var w_orig := Vector3(pxy.x, pxy.y, wz)
			var cpos: Vector2 = terr.world_to_canvas_pos(w_orig)
			var w_rt: Vector3 = terr.canvas_to_world_pos(cpos)
			var err: float = w_rt.distance_to(w_orig)
			if err > max_rt_err:
				max_rt_err = err
			_assert_true(err <= 0.50, "G27-CPU-TRACK-B roundtrip yaw=%.0f pt=%s err=%.4f > 0.50 (got %s)" % [yaw, str(w_orig), err, str(w_rt)])
	_g27_cpu_rt_max_err = max_rt_err

	if _root_node != null:
		if terr.get_parent() == _root_node:
			_root_node.remove_child(terr)
		if cam.get_parent() == _root_node:
			_root_node.remove_child(cam)
	cam.free()

	# 4. Crater deformation: near-river breaches & floods; dry desert stays dry
	terr.load_vsmap(SKIRMISH_MAP)
	var h_riv_before: float = terr.sample_height(-56.0, 0.0)
	var c_riv: Dictionary = terr.carve_crater(Vector2(-56.0, 0.0), 24.0, 28.0, 1.5)
	var h_riv_after: float = terr.sample_height(-56.0, 0.0)
	_assert_true(bool(c_riv.get("ok", false)), "G27-CPU-TRACK-B river crater failed")
	_assert_true(h_riv_after < h_riv_before - 10.0, "G27-CPU-TRACK-B river crater did not drop height (%.2f -> %.2f)" % [h_riv_before, h_riv_after])
	_assert_true(bool(c_riv.get("breached_water", false)) and terr.is_flooded(-56.0, 0.0), "G27-CPU-TRACK-B near-river crater must breach & flood")

	terr.load_vsmap(DESERT_MAP)
	var h_dry_before: float = terr.sample_height(-192.0, -192.0)
	var c_dry: Dictionary = terr.carve_crater(Vector2(-192.0, -192.0), 18.0, 26.0, 1.5)
	var h_dry_after: float = terr.sample_height(-192.0, -192.0)
	_assert_true(bool(c_dry.get("ok", false)), "G27-CPU-TRACK-B dry desert crater failed")
	_assert_true(h_dry_after < h_dry_before - 10.0, "G27-CPU-TRACK-B dry crater did not drop height (%.2f -> %.2f)" % [h_dry_before, h_dry_after])
	_assert_true(not bool(c_dry.get("breached_water", true)) and not terr.is_flooded(-192.0, -192.0), "G27-CPU-TRACK-B isolated dry desert crater must stay dry")

	# 5. Foreground cliff occlusion & sync_sprite_stack_units()
	var cliff_dict: Dictionary = _make_synthetic_cliff_vsmap(-56.0, 56.0, 20.0, 76.0, 38.0)
	_assert_true(bool(terr.load_vsmap_dict(cliff_dict).get("ok", false)), "G27-CPU-TRACK-B synthetic cliff load failed")
	var dummy_u := _SpriteStack2D.new()
	dummy_u.auto_animate = false
	var unit_pos := Vector3(0.0, 12.0, 0.0)

	terr.camera_yaw_deg = 0.0
	var occ0: Dictionary = terr.compute_unit_occlusion(unit_pos, 12.0)
	var sync0_in: Array[Dictionary] = [{"node": dummy_u, "world_pos": unit_pos, "unit_height_vox": 12.0}]
	var sync0: Array[Dictionary] = terr.sync_sprite_stack_units(sync0_in)
	_assert_true(bool(occ0.get("occluded", false)) and float(occ0.get("occluded_z_vox", 0.0)) > 0.0, "G27-CPU-TRACK-B yaw=0 unit behind cliff must be occluded: %s" % str(occ0))
	_assert_true(sync0.size() == 1 and float(dummy_u.terrain_occlude_z_vox) > 0.0, "G27-CPU-TRACK-B sync_sprite_stack_units did not apply occlusion at yaw=0")

	terr.camera_yaw_deg = 180.0
	var occ180: Dictionary = terr.compute_unit_occlusion(unit_pos, 12.0)
	var sync180_in: Array[Dictionary] = [{"node": dummy_u, "world_pos": unit_pos, "unit_height_vox": 12.0}]
	var sync180: Array[Dictionary] = terr.sync_sprite_stack_units(sync180_in)
	_assert_true(not bool(occ180.get("occluded", true)) and is_equal_approx(float(occ180.get("occluded_z_vox", -1.0)), 0.0), "G27-CPU-TRACK-B yaw=180 unit must NOT be occluded: %s" % str(occ180))
	_assert_true(sync180.size() == 1 and is_equal_approx(float(dummy_u.terrain_occlude_z_vox), 0.0), "G27-CPU-TRACK-B sync_sprite_stack_units did not clear occlusion at yaw=180")
	_assert_true(terr.get_child_count() == 0, "G27-CPU-TRACK-B VoxelTerrainCanvas2D must maintain child_count==0")

	dummy_u.free()
	terr.free()
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_assert_true(orphans_d == 0, "G27-CPU-TRACK-B orphan leak: delta=%d" % orphans_d)
	print("PASS G27-CPU-TRACK-B: maps=%d/5 (max_vram=%d<=262144) | roundtrip_max_err=%.4f<=0.50 | flood/dry craters OK | occ 0°=%.1f 180°=%.1f | orphans=%d" % [
		maps_ok, max_vram, max_rt_err, float(occ0.get("occluded_z_vox", 0.0)), float(occ180.get("occluded_z_vox", 0.0)), orphans_d,
	])


func _test_g27_m2_regressions() -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	# M2-01: Dynamic march budget & tall thin-wall CPU parity at low pitch
	var sh_code: String = FileAccess.get_file_as_string("res://voxel_terrain_canvas2d.gdshader")
	var mms_re := RegEx.new()
	mms_re.compile("const\\s+int\\s+MAX_MARCH_STEPS\\s*=\\s*(\\d+)\\s*;")
	var mms_match: RegExMatch = mms_re.search(sh_code)
	_assert_true(mms_match != null and int(mms_match.get_string(1)) >= 256, "G27-M2-01 shader MAX_MARCH_STEPS must be >= 256")
	_assert_true(sh_code.contains("max_dz_xy") and sh_code.contains("eff_step_z"), "G27-M2-01 shader must compute horizontal-safe dynamic step_count")
	var terr := _VoxelTerrainCanvas2D.new()
	terr.pitch_deg = 15.0
	terr.camera_yaw_deg = 0.0
	terr.camera_center_vs = Vector2.ZERO
	terr.pixel_scale = 2.0
	_assert_true(bool(terr.load_vsmap_dict(_make_tall_thin_wall_vsmap(true)).get("ok", false)), "G27-M2-01 tall thin wall vsmap failed to load")
	var wall_cpos: Vector2 = terr.world_to_canvas_pos(Vector3(0.0, 4.0, 20.0))
	var wall_hit: Vector3 = terr.canvas_to_world_pos(wall_cpos)
	_assert_true(wall_hit.z >= 18.0, "G27-M2-01 CPU canvas_to_world_pos missed tall thin wall at pitch=15° (hit_z=%.2f)" % wall_hit.z)
	terr.free()

	# M2-02: LEGACY_PER_SLICE occlusion uses Bayer dither uniform instead of pow(..., 1/occ_layers)
	var pa_paths: Dictionary = _export_path_a_assets()
	var grizzly_meta: String = str(pa_paths.get("grizzly_v2", ""))
	var u_leg := _SpriteStack2D.new()
	u_leg.auto_animate = false
	u_leg.render_mode = _SpriteStack2D.RenderMode.LEGACY_PER_SLICE
	_assert_true(u_leg.load_manifest(grizzly_meta) == OK, "G27-M2-02 failed to load grizzly_v2")
	u_leg.terrain_occlusion_alpha = 0.28
	u_leg.terrain_occlude_z_vox = 999.0
	u_leg._render_stack()
	var mat0: ShaderMaterial = u_leg._parts[0]["material"] as ShaderMaterial
	_assert_true(bool(mat0.get_shader_parameter("occlusion_dither_enabled")), "G27-M2-02 occlusion_dither_enabled must be true when occluded")
	_assert_true(not bool(u_leg._has_active_shadow), "G27-M2-02 shadow must be suppressed when terrain_occlude_z_vox > 0.5")
	u_leg.terrain_occlusion_alpha = 0.0
	u_leg._render_stack()
	_assert_true(not bool(u_leg._has_active_shadow), "G27-M2-02 shadow must stay suppressed at alpha=0.0")
	u_leg.terrain_occlude_z_vox = 0.0
	u_leg._render_stack()
	_assert_true(not bool(mat0.get_shader_parameter("occlusion_dither_enabled")), "G27-M2-02 occlusion_dither_enabled must reset to false when unoccluded")

	# M2-03: SpriteStackBatch2D keeps mmi.z_index == 0 when y_band_height > 0
	var batch := _SpriteStackBatch2D.new()
	batch.y_band_height = 64
	if _root_node != null:
		_root_node.add_child(batch)
	_assert_true(batch.register_swarm_asset("m2_swarm", grizzly_meta) == OK, "G27-M2-03 failed to register swarm asset")
	var insts: Array[Dictionary] = [
		{"pos": Vector2(0.0, -10.0), "pixel_scale": 1.0, "color": Color.WHITE},
		{"pos": Vector2(0.0, 100.0), "pixel_scale": 1.0, "color": Color.WHITE},
	]
	batch.set_swarm_instances("m2_swarm", insts)
	var bands: Dictionary = batch._swarm_batches["m2_swarm"]["bands"]
	_assert_true(bands.has(-1) and bands.has(1), "G27-M2-03 expected bands -1 and 1 for y=-10 and y=100")
	for bk in [-1, 1]:
		if bands.has(bk):
			var mmi: MultiMeshInstance2D = bands[bk]["mmi_main"]
			_assert_true(mmi.z_index == 0, "G27-M2-03 band %d mmi.z_index=%d != 0 (breaks sort_children_by_y)" % [bk, mmi.z_index])
	batch.y_band_height = 0
	batch.set_swarm_instances("m2_swarm", insts)
	var bands0: Dictionary = batch._swarm_batches["m2_swarm"]["bands"]
	_assert_true(bands0.has(0) and (bands0[0]["mmi_main"] as MultiMeshInstance2D).z_index == -1, "G27-M2-03 y_band_height=0 must keep mmi.z_index==-1")
	batch.clear_swarm_batch()
	if _root_node != null and batch.get_parent() == _root_node:
		_root_node.remove_child(batch)
	batch.free()
	u_leg.free()

	# M2-04: 12-bit LUT packing rejects atlas/coordinate > 4095 without silent clamping
	var lut_bad_w: ImageTexture = _SpriteStack2D._build_slice_lut_tex(64, 64, 1, 1, {
		"width": 4200, "height": 64, "cols": 65, "origin_x": 0, "origin_y": 0, "stride_x": 64, "stride_y": 64,
	})
	var lut_bad_h: ImageTexture = _SpriteStack2D._build_slice_lut_tex(64, 64, 1, 1, {
		"width": 64, "height": 4100, "cols": 1, "origin_x": 0, "origin_y": 0, "stride_x": 64, "stride_y": 64,
	})
	var lut_bad_ox: ImageTexture = _SpriteStack2D._build_slice_lut_tex(64, 64, 1, 1, {
		"cols": 2, "origin_x": 4100, "origin_y": 0, "stride_x": 64, "stride_y": 64,
	})
	_assert_true(lut_bad_w == null and lut_bad_h == null and lut_bad_ox == null, "G27-M2-04 _build_slice_lut_tex must return null on coords/dims > 4095")

	var big_dir: String = TEMP_ROOT.path_join("m2_big_atlas")
	DirAccess.make_dir_recursive_absolute(big_dir)
	var big_png: String = big_dir.path_join("big.png")
	var big_img := Image.create(4100, 16, false, Image.FORMAT_RGBA8)
	big_img.fill(Color(0.8, 0.2, 0.2, 1.0))
	_assert_true(big_img.save_png(big_png) == OK, "G27-M2-04 failed to save synthetic 4100x16 atlas")
	var big_meta_path: String = big_dir.path_join("metadata.json")
	var big_meta := {
		"asset_id": "m2_big_atlas",
		"canonical_size": [16, 16, 1],
		"working_size": [16, 16, 1],
		"slice_count": 1,
		"parts": [{
			"id": "base_hull",
			"slice_size": [16, 16],
			"slice_count": 1,
			"frame_count": 1,
			"slices_per_frame": 1,
			"z_offset": 0,
			"atlas": {"cols": 1, "rows": 1, "width": 4100, "height": 16, "cell_padding": 0, "stride_x": 16, "stride_y": 16},
			"files": {"color": "big.png"},
		}],
	}
	var f_big := FileAccess.open(big_meta_path, FileAccess.WRITE)
	_assert_true(f_big != null, "G27-M2-04 failed to write synthetic metadata.json")
	if f_big != null:
		f_big.store_string(JSON.stringify(big_meta))
		f_big.close()
	var u_big := _SpriteStack2D.new()
	u_big.auto_animate = false
	u_big.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_assert_true(u_big.load_manifest(big_meta_path) == OK, "G27-M2-04 load_manifest on 4100px atlas should still succeed via fallback")
	_assert_true(not bool(u_big._fast_ready), "G27-M2-04 4100px atlas must disable _fast_ready")
	_assert_true(u_big._parts.size() == 1 and u_big._parts[0]["fast_material"] == null, "G27-M2-04 4100px atlas must not build corrupted fast_material")
	u_big._render_stack()
	u_big.free()

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_assert_true(orphans_d == 0, "G27-M2 orphan leak: delta=%d" % orphans_d)
	print("PASS G27-M2-CPU: M2-01 wall_hit_z=%.2f | M2-02 dither_toggle=OK | M2-03 band_z_index=0 | M2-04 lut_4095_guard=OK | orphans=%d" % [wall_hit.z, orphans_d])


func _test_g27_pb_math_regressions() -> void:
	# PB-MATH-01..03 shader zero-length normalize guards
	var env_glsl: String = FileAccess.get_file_as_string("res://voxel_path_b/rd/voxel_env_surf.glsl")
	_assert_true(env_glsl.contains("dot(pm, pm) > 1e-6"), "G27-PB-MATH-01 voxel_env_surf.glsl missing zero-length pm guard")
	var rm_sh: String = FileAccess.get_file_as_string("res://voxel_path_b/voxel_raymarch.gdshader")
	_assert_true(rm_sh.contains("dot(h_raw, h_raw) > 1e-6"), "G27-PB-MATH-02 voxel_raymarch.gdshader missing zero-length h_raw guard")
	_assert_true(rm_sh.contains("dot(lh_raw, lh_raw) > 1e-6"), "G27-PB-MATH-03 voxel_raymarch.gdshader missing zero-length lh_raw guard")
	var imp_sh: String = FileAccess.get_file_as_string("res://voxel_path_b/voxel_impostor.gdshader")
	_assert_true(imp_sh.contains("dot(lh_raw, lh_raw) > 1e-6"), "G27-PB-MATH-03 voxel_impostor.gdshader missing zero-length lh_raw guard")

	# PB-MATH-07 VoxelAtlasLRU oversize reject & same-key tier upgrade
	var lru := _VoxelAtlasLRU.new(2, 8, 5.0)
	lru.begin_frame()
	var big_res: Dictionary = lru.acquire("pb07_big", 255.0, 255.0)
	_assert_true(str(big_res.get("status", "")) == "defer_raymarch" and big_res.get("slot") == null, "G27-PB-MATH-07 oversize 255x255 must defer_raymarch with null slot")
	var big_frac: Dictionary = lru.acquire("pb07_big_frac", 254.1, 10.0)
	_assert_true(str(big_frac.get("status", "")) == "defer_raymarch" and big_frac.get("slot") == null, "G27-PB-MATH-07 oversize 254.1x10 must defer_raymarch with null slot")
	var tel0: Dictionary = lru.get_telemetry()
	_assert_true(int(tel0.get("used_slots", -1)) == 0, "G27-PB-MATH-07 oversize rejects must not consume slots")

	var shd_big: Dictionary = lru.acquire("shd|pb07_fac|part|0|52", 261.0, 186.0)
	_assert_true(str(shd_big.get("status", "")) == "bake_now" and shd_big.get("slot") != null, "G27-PB-MATH-07 oversize shd| key must clamp & bake_now in tier 256")
	if shd_big.get("slot") != null:
		_assert_true(int(shd_big["slot"]["tier"]) == 256 and int(shd_big["slot"]["usable_size"]) == 254, "G27-PB-MATH-07 oversize shd| slot must use tier 256 (usable 254)")
	var shd_big_hit: Dictionary = lru.acquire("shd|pb07_fac|part|0|52", 261.0, 186.0)
	_assert_true(str(shd_big_hit.get("status", "")) == "hit", "G27-PB-MATH-07 repeat oversize shd| acquire must hit cache without churn")
	lru.invalidate_key("shd|pb07_fac|part|0|52")

	var sm_res: Dictionary = lru.acquire("pb07_same", 20.0, 20.0)
	_assert_true(str(sm_res.get("status", "")) == "bake_now" and sm_res.get("slot") != null, "G27-PB-MATH-07 initial 20x20 acquire must bake_now")
	_assert_true(sm_res.get("slot") != null and int(sm_res["slot"]["tier"]) == 32, "G27-PB-MATH-07 initial 20x20 must use tier 32")

	var up_res: Dictionary = lru.acquire("pb07_same", 200.0, 200.0)
	_assert_true(str(up_res.get("status", "")) == "bake_now" and up_res.get("slot") != null, "G27-PB-MATH-07 upgrade 200x200 must bake_now")
	if up_res.get("slot") != null:
		_assert_true(int(up_res["slot"]["tier"]) == 256, "G27-PB-MATH-07 upgrade 200x200 must allocate tier 256")
		_assert_true(int(up_res["slot"]["usable_size"]) >= 200, "G27-PB-MATH-07 upgrade usable_size must be >= 200")
	var tel1: Dictionary = lru.get_telemetry()
	var occ1: Dictionary = tel1["tier_occupancy"]
	_assert_true(int(tel1["used_slots"]) == 1 and int(occ1[32]["used"]) == 0 and int(occ1[256]["used"]) == 1, "G27-PB-MATH-07 tier upgrade leaked slot accounting: %s" % str(occ1))
	var sb_used_sum: int = 0
	for p in lru.pages:
		for sb in p["super_blocks"]:
			sb_used_sum += int(sb["used"])
	_assert_true(sb_used_sum == 1, "G27-PB-MATH-07 SB used_sum=%d != 1 after upgrade" % sb_used_sum)

	# Budget-exhausted tier upgrade must defer cleanly without dropping the existing undersized entry
	var lru_b := _VoxelAtlasLRU.new(1, 1, 5.0)
	lru_b.begin_frame()
	var b0: Dictionary = lru_b.acquire("pb07_bud", 20.0, 20.0)
	_assert_true(str(b0.get("status", "")) == "bake_now", "G27-PB-MATH-07 budget seed must bake_now")
	lru_b.record_bake_duration(0.1)
	var b1: Dictionary = lru_b.acquire("pb07_bud", 200.0, 200.0)
	_assert_true(str(b1.get("status", "")) == "defer_raymarch" and b1.get("slot") == null, "G27-PB-MATH-07 budget-exhausted upgrade must defer_raymarch")
	_assert_true(lru_b.has_key("pb07_bud") and int(lru_b.get_telemetry()["used_slots"]) == 1, "G27-PB-MATH-07 budget-exhausted upgrade must preserve existing slot")

	lru_b.clear()
	lru.clear()
	print("PASS G27-PB-MATH: PB-MATH-01..03 guards=OK | PB-MATH-07 oversize=defer tier_upgrade=32->256 budget_defer=OK")


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G27-VK-TERRAIN-2D (1280x720)
# ---------------------------------------------------------------------------

func _build_vk_showcase_scene() -> void:
	var gen: Dictionary = _generate_track_a_bundle()
	_assert_true(int(gen["rc_m"]) == 0 and FileAccess.file_exists(str(gen["tscn_path"])), "G27-VK-TERRAIN-2D failed to generate skirmish_valley_2d.tscn")
	_vk_map2d_tscn = str(gen["tscn_path"])
	_vk_pa_paths = _export_path_a_assets()

	_vk_vp = SubViewport.new()
	_vk_vp.size = Vector2i(VP_W, VP_H)
	_vk_vp.disable_3d = true
	_vk_vp.transparent_bg = false
	_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vk_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_root_node.add_child(_vk_vp)

	_vk_world = Node2D.new()
	_vk_vp.add_child(_vk_world)

	_vk_cam = Camera2D.new()
	_vk_cam.position = Vector2.ZERO
	_vk_cam.zoom = Vector2.ONE
	_vk_cam.enabled = true
	_vk_world.add_child(_vk_cam)

	_vk_modulate = CanvasModulate.new()
	_vk_modulate.color = Color(0.74, 0.76, 0.84, 1.0)
	_vk_world.add_child(_vk_modulate)

	_vk_terrain = _VoxelTerrainCanvas2D.new()
	_vk_terrain.z_index = -2
	_vk_terrain.pixel_scale = 2.0
	_vk_terrain.camera_center_vs = Vector2(-14.0, -10.0)
	_vk_terrain.camera_yaw_deg = 0.0
	_vk_terrain.pitch_deg = 42.8
	_vk_terrain.sun_az_deg = 320.0
	_vk_terrain.sun_elev_deg = 42.0
	_vk_terrain.shadow_strength = 0.68
	_vk_terrain.animate_water = false
	var lres: Dictionary = _vk_terrain.load_vsmap(SKIRMISH_MAP)
	_assert_true(bool(lres.get("ok", false)), "G27-VK-TERRAIN-2D failed to load skirmish_valley")
	_vk_world.add_child(_vk_terrain)

	_vk_batch = _SpriteStackBatch2D.new()
	_vk_batch.z_index = 0
	_vk_batch.outline_mode = 1
	_vk_batch.shadow_alpha = 0.42
	_vk_world.add_child(_vk_batch)

	_vk_units.clear()
	var placements: Array[Dictionary] = [
		{"asset": "grizzly_v2", "xy": Vector2(-108.0, -8.0), "h": 14.0},
		{"asset": "grizzly_v2", "xy": Vector2(88.0, 12.0), "h": 14.0},
		{"asset": "hover_skiff", "xy": Vector2(-4.0, 32.0), "h": 10.0},
		{"asset": "pine_tree", "xy": Vector2(-132.0, -68.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(-92.0, -82.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(-124.0, 62.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(96.0, -64.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(138.0, -40.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(118.0, 76.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(-78.0, 88.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(-176.0, -12.0), "h": 18.0},
		{"asset": "pine_tree", "xy": Vector2(158.0, 38.0), "h": 18.0},
	]
	for p in placements:
		var u := _SpriteStack2D.new()
		u.auto_animate = false
		u.use_shared_outline_batch = true
		_vk_batch.add_child(u)
		var meta_p: String = str(_vk_pa_paths.get(str(p["asset"]), ""))
		if not meta_p.is_empty() and FileAccess.file_exists(meta_p):
			u.load_manifest(meta_p)
		_vk_units.append({"node": u, "world_xy": p["xy"], "unit_height_vox": float(p["h"])})

	_vk_terrain.sync_sprite_stack_units(_vk_units)

	_vk_light = PointLight2D.new()
	_vk_light.texture = _make_radial_light_texture(256)
	_vk_light.color = Color(1.0, 0.76, 0.42, 1.0)
	_vk_light.energy = 1.85
	_vk_light.height = 24.0
	_vk_light.texture_scale = 3.2
	_vk_light.position = _vk_terrain.world_to_canvas_pos(Vector3(-58.0, -4.0, 22.0))
	_vk_world.add_child(_vk_light)


func _capture_vk_vp() -> Image:
	if _vk_vp == null:
		return null
	var img: Image = _vk_vp.get_texture().get_image()
	return img


func _sync_showcase_light(world_xy: Vector2, z_lift: float = 22.0) -> void:
	if _vk_light != null and _vk_terrain != null:
		var hz: float = float(_vk_terrain.sample_height(world_xy.x, world_xy.y))
		_vk_light.position = _vk_terrain.world_to_canvas_pos(Vector3(world_xy.x, world_xy.y, maxf(0.0, hz) + z_lift))


func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_phase = 0
	_vk_sub = 0
	_vk_wait = 0
	_vk_yaw_diffs.clear()
	_vk_crater_diff = 0.0
	_vk_norm_delta_135 = 0.0
	_vk_norm_delta_270 = 0.0
	_vk_ta_lum_delta = 0.0
	_vk_captured = false
	_vk_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_build_vk_showcase_scene()


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn

	# Phase 0: Yaw rotations 0 -> 45 -> 135 -> 270 + live crater + showcase capture
	if _vk_phase == 0:
		_vk_wait += 1
		if _vk_wait < 3:
			return false
		_vk_wait = 0
		var img: Image = _capture_vk_vp()
		_assert_true(img != null and not img.is_empty(), "G27-VK-TERRAIN-2D viewport capture empty (phase0 sub=%d)" % _vk_sub)

		if _vk_sub == 0:
			var tel: Dictionary = _vk_terrain.get_telemetry()
			_vk_terrain_dc = int(tel.get("draw_calls", -1))
			_vk_terrain_children = int(tel.get("child_count", -1))
			_assert_true(_vk_terrain_dc == 1, "G27-VK-TERRAIN-2D draw_calls=%d != 1" % _vk_terrain_dc)
			_assert_true(_vk_terrain_children == 0, "G27-VK-TERRAIN-2D child_count=%d != 0" % _vk_terrain_children)
			_vk_img_prev = img
			_vk_terrain.camera_yaw_deg = 45.0
			_vk_terrain.sync_sprite_stack_units(_vk_units)
			_sync_showcase_light(Vector2(-56.0, -4.0))
			_vk_sub = 1
		elif _vk_sub == 1:
			var d01: float = _mean_abs_image_diff(_vk_img_prev, img)
			_vk_yaw_diffs.append(d01)
			_assert_true(d01 > 0.01, "G27-VK-TERRAIN-2D yaw 0->45 diff=%.5f too small" % d01)
			_vk_img_prev = img
			_vk_terrain.camera_yaw_deg = 135.0
			_vk_terrain.sync_sprite_stack_units(_vk_units)
			_sync_showcase_light(Vector2(-56.0, -4.0))
			_vk_sub = 2
		elif _vk_sub == 2:
			var d12: float = _mean_abs_image_diff(_vk_img_prev, img)
			_vk_yaw_diffs.append(d12)
			_assert_true(d12 > 0.01, "G27-VK-TERRAIN-2D yaw 45->135 diff=%.5f too small" % d12)
			_vk_img_prev = img
			_vk_terrain.camera_yaw_deg = 270.0
			_vk_terrain.sync_sprite_stack_units(_vk_units)
			_sync_showcase_light(Vector2(-56.0, -4.0))
			_vk_sub = 3
		elif _vk_sub == 3:
			var d23: float = _mean_abs_image_diff(_vk_img_prev, img)
			_vk_yaw_diffs.append(d23)
			_assert_true(d23 > 0.01, "G27-VK-TERRAIN-2D yaw 135->270 diff=%.5f too small" % d23)
			# Frame handsome 35° showcase angle before carving crater
			_vk_terrain.camera_yaw_deg = 35.0
			_vk_terrain.camera_center_vs = Vector2(-18.0, -6.0)
			_vk_terrain.pixel_scale = 2.0
			_vk_terrain.sync_sprite_stack_units(_vk_units)
			_sync_showcase_light(Vector2(-56.0, -6.0), 20.0)
			_vk_sub = 4
		elif _vk_sub == 4:
			_vk_img_pre_crater = img
			var cr: Dictionary = _vk_terrain.carve_crater(Vector2(-58.0, -4.0), 26.0, 30.0, 2.0)
			_assert_true(bool(cr.get("ok", false)) and bool(cr.get("breached_water", false)), "G27-VK-TERRAIN-2D live river-breach crater failed")
			_vk_terrain.sync_sprite_stack_units(_vk_units)
			_sync_showcase_light(Vector2(-58.0, -4.0), 20.0)
			_vk_sub = 5
		elif _vk_sub == 5:
			_vk_crater_diff = _mean_abs_image_diff(_vk_img_pre_crater, img)
			_assert_true(_vk_crater_diff > 0.002, "G27-VK-TERRAIN-2D crater pixel diff=%.5f too small" % _vk_crater_diff)
			var lstats: Dictionary = _measure_luma_stats(img)
			var lum_sd: float = float(lstats["stddev"])
			var lum_rng: float = float(lstats["range"])
			_assert_true(lum_sd > 0.045 and lum_rng > 0.45, "G27-VK-TERRAIN-2D showcase contrast too flat (stddev=%.4f, range=%.3f)" % [lum_sd, lum_rng])
			# Save 1280x720 RGB showcase PNG
			var save_img: Image = img.duplicate()
			if save_img.get_width() != VP_W or save_img.get_height() != VP_H:
				save_img.resize(VP_W, VP_H, Image.INTERPOLATE_NEAREST)
			save_img.convert(Image.FORMAT_RGB8)
			var out_abs: String = ProjectSettings.globalize_path(SHOWCASE_REL_PATH).simplify_path()
			DirAccess.make_dir_recursive_absolute(out_abs.get_base_dir())
			var serr: Error = save_img.save_png(out_abs)
			_assert_true(serr == OK and FileAccess.file_exists(out_abs), "G27-VK-TERRAIN-2D failed to save showcase PNG (err=%d)" % serr)
			_vk_captured = (serr == OK)

			# Transition to Phase 1: 360° PointLight2D NORMAL parity at yaw=135° and 270°
			_vk_batch.visible = false
			_vk_terrain.load_vsmap_dict(_make_synthetic_cliff_vsmap(-48.0, 48.0, -48.0, 48.0, 38.0))
			_vk_terrain.shadow_strength = 0.0
			_vk_terrain.shading_bands = 0
			_vk_terrain.hue_shift_strength = 0.0
			_vk_terrain.camera_center_vs = Vector2.ZERO
			_vk_terrain.pixel_scale = 2.0
			_vk_modulate.color = Color(0.10, 0.10, 0.12, 1.0)
			_vk_light.color = Color(1.0, 1.0, 1.0, 1.0)
			_vk_light.energy = 3.2
			_vk_light.height = 14.0
			_vk_light.texture_scale = 2.2
			_setup_normal_probe(135.0, true)
			_vk_phase = 1
			_vk_sub = 0
		return false

	# Phase 1: 360° PointLight2D NORMAL check (symmetric distance ±60px on cliff face at 135° and 270°)
	if _vk_phase == 1:
		_vk_wait += 1
		if _vk_wait < 3:
			return false
		_vk_wait = 0
		var img: Image = _capture_vk_vp()
		var probe_xy: Vector2 = _normal_probe_screen_px(135.0 if _vk_sub < 2 else 270.0)
		if _vk_sub == 0:
			_vk_img_lit_a = img
			_setup_normal_probe(135.0, false)
			_vk_sub = 1
		elif _vk_sub == 1:
			var l_front: float = _patch_mean_luma(_vk_img_lit_a, probe_xy, 6)
			var l_back: float = _patch_mean_luma(img, probe_xy, 6)
			_vk_norm_delta_135 = l_front - l_back
			_assert_true(_vk_norm_delta_135 > 0.05, "G27-VK-TERRAIN-2D NORMAL yaw=135° front=%.3f back=%.3f delta=%.3f <= 0.05" % [l_front, l_back, _vk_norm_delta_135])
			_setup_normal_probe(270.0, true)
			_vk_sub = 2
		elif _vk_sub == 2:
			_vk_img_lit_a = img
			_setup_normal_probe(270.0, false)
			_vk_sub = 3
		elif _vk_sub == 3:
			var l_front: float = _patch_mean_luma(_vk_img_lit_a, probe_xy, 6)
			var l_back: float = _patch_mean_luma(img, probe_xy, 6)
			_vk_norm_delta_270 = l_front - l_back
			_assert_true(_vk_norm_delta_270 > 0.05, "G27-VK-TERRAIN-2D NORMAL yaw=270° front=%.3f back=%.3f delta=%.3f <= 0.05" % [l_front, l_back, _vk_norm_delta_270])

			# Transition to Phase 2: Live foreground cliff occlusion check
			_vk_light.visible = false
			_vk_modulate.color = Color.WHITE
			_vk_terrain.shadow_strength = 0.56
			_vk_terrain.load_vsmap_dict(_make_synthetic_cliff_vsmap(-56.0, 56.0, 20.0, 76.0, 38.0))
			_vk_terrain.camera_center_vs = Vector2(0.0, 24.0)
			_vk_terrain.camera_yaw_deg = 0.0
			_vk_batch.visible = true
			for e in _vk_units:
				(e["node"] as Node2D).visible = false
			_vk_occ_unit = _SpriteStack2D.new()
			_vk_occ_unit.auto_animate = false
			_vk_occ_unit.use_shared_outline_batch = true
			_vk_occ_unit.terrain_occlusion_alpha = 0.28
			_vk_batch.add_child(_vk_occ_unit)
			_vk_occ_unit.load_manifest(str(_vk_pa_paths["grizzly_v2"]))
			var occ_specs0: Array[Dictionary] = [{"node": _vk_occ_unit, "world_pos": Vector3(0.0, 12.0, 0.0), "unit_height_vox": 12.0}]
			var s0: Array[Dictionary] = _vk_terrain.sync_sprite_stack_units(occ_specs0)
			_vk_occ_unit._render_stack()
			_assert_true(s0.size() == 1 and bool(s0[0]["occluded"]), "G27-VK-TERRAIN-2D live occ yaw=0 must be occluded")
			_assert_true(float(_vk_occ_unit.terrain_occlude_z_vox) > 0.0, "G27-VK-TERRAIN-2D live occ yaw=0 terrain_occlude_z_vox must be > 0")
			_assert_true(not bool(_vk_occ_unit._has_active_shadow), "G27-VK-TERRAIN-2D live occ yaw=0 must suppress floating shadow")
			_vk_phase = 2
			_vk_sub = 0
		return false

	# Phase 2: Restore occlusion at yaw=180° + set up Phase 3 Track A TileMapLayer lighting
	if _vk_phase == 2:
		_vk_wait += 1
		if _vk_wait < 2:
			return false
		_vk_wait = 0
		if _vk_sub == 0:
			_vk_terrain.camera_yaw_deg = 180.0
			var occ_specs180: Array[Dictionary] = [{"node": _vk_occ_unit, "world_pos": Vector3(0.0, 12.0, 0.0), "unit_height_vox": 12.0}]
			var s180: Array[Dictionary] = _vk_terrain.sync_sprite_stack_units(occ_specs180)
			_vk_occ_unit._render_stack()
			_assert_true(s180.size() == 1 and not bool(s180[0]["occluded"]), "G27-VK-TERRAIN-2D live occ yaw=180 must NOT be occluded")
			_assert_true(is_equal_approx(float(_vk_occ_unit.terrain_occlude_z_vox), 0.0), "G27-VK-TERRAIN-2D live occ yaw=180 terrain_occlude_z_vox must be 0")
			_assert_true(bool(_vk_occ_unit._has_active_shadow), "G27-VK-TERRAIN-2D live occ yaw=180 must restore ground shadow")
			_vk_sub = 1
		else:
			# Transition to Phase 3: Track A TileMapLayer + PointLight2D ON vs OFF
			_vk_terrain.visible = false
			_vk_batch.visible = false
			var sc_res: Resource = ResourceLoader.load(_vk_map2d_tscn, "", ResourceLoader.CACHE_MODE_IGNORE)
			_assert_true(sc_res is PackedScene, "G27-VK-TERRAIN-2D failed to load Track A scene")
			if sc_res is PackedScene:
				_vk_track_a_root = (sc_res as PackedScene).instantiate() as Node2D
				_vk_world.add_child(_vk_track_a_root)
				var gl: TileMapLayer = _vk_track_a_root.get_node_or_null("GroundLayer") as TileMapLayer
				if gl != null and gl.tile_set != null:
					var ur: Rect2i = gl.get_used_rect()
					var ts_sz := Vector2(gl.tile_set.tile_size)
					_vk_track_a_center = (Vector2(ur.position) + Vector2(ur.size) * 0.5) * ts_sz
				_vk_cam.position = _vk_track_a_center
				_vk_cam.zoom = Vector2(2.0, 2.0)
			_vk_modulate.color = Color(0.14, 0.14, 0.18, 1.0)
			_vk_light.position = _vk_track_a_center
			_vk_light.color = Color(1.0, 0.90, 0.72, 1.0)
			_vk_light.energy = 3.2
			_vk_light.height = 24.0
			_vk_light.texture_scale = 2.6
			_vk_light.visible = false
			_vk_phase = 3
			_vk_sub = 0
		return false

	# Phase 3: Track A PointLight2D OFF vs ON delta
	if _vk_phase == 3:
		_vk_wait += 1
		if _vk_wait < 3:
			return false
		_vk_wait = 0
		var img: Image = _capture_vk_vp()
		if _vk_sub == 0:
			_vk_img_ta_off = img
			_vk_light.visible = true
			_vk_sub = 1
		else:
			var sc_center := Vector2(float(VP_W) * 0.5, float(VP_H) * 0.5)
			var lum_off: float = _patch_mean_luma(_vk_img_ta_off, sc_center, 48)
			var lum_on: float = _patch_mean_luma(img, sc_center, 48)
			_vk_ta_lum_delta = lum_on - lum_off
			_assert_true(_vk_ta_lum_delta > 0.04, "G27-VK-TERRAIN-2D Track A PointLight2D delta=%.4f <= 0.04 (off=%.3f on=%.3f)" % [_vk_ta_lum_delta, lum_off, lum_on])
			# Transition to Phase 5: M2-01 tall thin-wall Vulkan check
			if _vk_track_a_root != null and is_instance_valid(_vk_track_a_root):
				_vk_track_a_root.visible = false
			_vk_light.visible = false
			_vk_modulate.color = Color.WHITE
			_vk_cam.position = Vector2.ZERO
			_vk_cam.zoom = Vector2.ONE
			_vk_terrain.visible = true
			_vk_terrain.pitch_deg = 15.0
			_vk_terrain.camera_yaw_deg = 0.0
			_vk_terrain.camera_center_vs = Vector2.ZERO
			_vk_terrain.pixel_scale = 2.0
			_vk_terrain.load_vsmap_dict(_make_tall_thin_wall_vsmap(true))
			_vk_phase = 5
			_vk_sub = 0
		return false

	# Phase 5: M2-01 live Vulkan tall z_span=236 low-pitch thin-wall render (wall vs flat control)
	if _vk_phase == 5:
		_vk_wait += 1
		if _vk_wait < 3:
			return false
		_vk_wait = 0
		var img: Image = _capture_vk_vp()
		if _vk_sub == 0:
			_vk_img_m201_wall = img
			_vk_terrain.load_vsmap_dict(_make_tall_thin_wall_vsmap(false))
			_vk_sub = 1
		else:
			var wall_cpos: Vector2 = _vk_terrain.world_to_canvas_pos(Vector3(0.0, 4.0, 20.0))
			var sc_pt: Vector2 = wall_cpos + Vector2(float(VP_W) * 0.5, float(VP_H) * 0.5)
			var l_wall: float = _patch_mean_luma(_vk_img_m201_wall, sc_pt, 4)
			var l_flat: float = _patch_mean_luma(img, sc_pt, 4)
			_vk_m201_diff = absf(l_wall - l_flat)
			_assert_true(_vk_m201_diff > 0.03, "G27-M2-01 Vulkan tall thin wall tunneled through (wall=%.3f flat=%.3f diff=%.4f <= 0.03)" % [l_wall, l_flat, _vk_m201_diff])

			# Transition to Phase 6: M2-02 live Vulkan LEGACY_PER_SLICE occlusion in transparent 256x256 SubViewport
			_vk_m2_vp = SubViewport.new()
			_vk_m2_vp.size = Vector2i(256, 256)
			_vk_m2_vp.disable_3d = true
			_vk_m2_vp.transparent_bg = true
			_vk_m2_vp.use_hdr_2d = false
			_vk_m2_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
			_vk_m2_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
			_root_node.add_child(_vk_m2_vp)

			_vk_m2_unit = _SpriteStack2D.new()
			_vk_m2_unit.auto_animate = false
			_vk_m2_unit.render_mode = _SpriteStack2D.RenderMode.LEGACY_PER_SLICE
			_vk_m2_unit.use_shared_outline_batch = false
			_vk_m2_unit.position = Vector2(128.0, 192.0)
			_vk_m2_unit.z_scale = 2.0
			_vk_m2_vp.add_child(_vk_m2_unit)
			_vk_m2_unit.load_manifest(str(_vk_pa_paths["grizzly_v2"]))
			_vk_m2_unit.terrain_occlude_z_vox = 999.0
			_vk_m2_unit.terrain_occlusion_alpha = 1.0
			_vk_m2_unit._render_stack()
			_vk_phase = 6
			_vk_sub = 0
		return false

	# Phase 6: M2-02 alpha=1.0 reference vs alpha=0.28 Bayer dither vs alpha=0.0 zero leak
	if _vk_phase == 6:
		_vk_wait += 1
		if _vk_wait < 3:
			return false
		_vk_wait = 0
		var img_m2: Image = _vk_m2_vp.get_texture().get_image()
		if _vk_sub == 0:
			_vk_m2_ref_px = _count_alpha_pixels(img_m2, 0.5)
			_assert_true(_vk_m2_ref_px > 100, "G27-M2-02 reference alpha=1.0 occluded pixel count too small: %d" % _vk_m2_ref_px)
			_vk_m2_unit.terrain_occlusion_alpha = 0.28
			_vk_m2_unit._render_stack()
			_vk_sub = 1
		elif _vk_sub == 1:
			_vk_m2_occ_px = _count_alpha_pixels(img_m2, 0.5)
			var ratio: float = float(_vk_m2_occ_px) / maxf(1.0, float(_vk_m2_ref_px))
			_assert_true(_vk_m2_occ_px > 0 and ratio >= 0.12 and ratio <= 0.45, "G27-M2-02 LEGACY_PER_SLICE alpha=0.28 ratio=%.3f out of [0.12..0.45] (occ=%d ref=%d)" % [ratio, _vk_m2_occ_px, _vk_m2_ref_px])
			_vk_m2_unit.terrain_occlusion_alpha = 0.0
			_vk_m2_unit._render_stack()
			_vk_sub = 2
		else:
			_vk_m2_zero_px = _count_alpha_pixels(img_m2, 0.01)
			_assert_true(_vk_m2_zero_px == 0, "G27-M2-02 LEGACY_PER_SLICE alpha=0.0 leaked %d px" % _vk_m2_zero_px)
			_assert_true(not bool(_vk_m2_unit._has_active_shadow), "G27-M2-02 LEGACY_PER_SLICE alpha=0.0 must suppress shadow")
			_dispose_vk_scene()
			_vk_phase = 4
			_vk_sub = 0
		return false

	# Phase 4: 2-frame orphan drain
	if _vk_phase == 4:
		_vk_wait += 1
		if _vk_wait >= 2:
			var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_baseline_orphans)
			_assert_true(orphans_d == 0, "G27-VK-TERRAIN-2D orphan leak after dispose: delta=%d" % orphans_d)
			print("PASS G27-VK-TERRAIN-2D: dc=%d ch=%d | yaw_diffs=[%.3f,%.3f,%.3f] | crater_diff=%.3f | NORM135=+%.3f NORM270=+%.3f | TrackA_light=+%.3f | M2-01_diff=%.3f M2-02=%d/%d/%d | occ=OK | captured=%s | orphans=%d" % [
				_vk_terrain_dc, _vk_terrain_children,
				_vk_yaw_diffs[0] if _vk_yaw_diffs.size() > 0 else 0.0,
				_vk_yaw_diffs[1] if _vk_yaw_diffs.size() > 1 else 0.0,
				_vk_yaw_diffs[2] if _vk_yaw_diffs.size() > 2 else 0.0,
				_vk_crater_diff, _vk_norm_delta_135, _vk_norm_delta_270, _vk_ta_lum_delta,
				_vk_m201_diff, _vk_m2_occ_px, _vk_m2_ref_px, _vk_m2_zero_px,
				str(_vk_captured), orphans_d,
			])
			return true
		return false

	return true


func _normal_probe_world_pos(yaw_deg: float) -> Vector3:
	if absf(yaw_deg - 135.0) < 1.0:
		# East (+X) vertical wall midpoint of [-48..48]^2 x [0..38] mesa
		return Vector3(48.0, 0.0, 19.0)
	# At yaw=270°, West (-X) vertical wall faces camera (+Y screen)
	return Vector3(-48.0, 0.0, 19.0)


func _normal_probe_screen_px(yaw_deg: float) -> Vector2:
	var cpos: Vector2 = _vk_terrain.world_to_canvas_pos(_normal_probe_world_pos(yaw_deg))
	return cpos + Vector2(float(VP_W) * 0.5, float(VP_H) * 0.5)


func _setup_normal_probe(yaw_deg: float, front_side: bool) -> void:
	_vk_terrain.camera_yaw_deg = yaw_deg
	var wp: Vector3 = _normal_probe_world_pos(yaw_deg)
	var wall_c: Vector2 = _vk_terrain.world_to_canvas_pos(wp)
	var n_w: Vector3 = Vector3(1.0, 0.0, 0.0) if absf(yaw_deg - 135.0) < 1.0 else Vector3(-1.0, 0.0, 0.0)
	var yr: float = deg_to_rad(yaw_deg)
	var squash_y: float = sin(deg_to_rad(_vk_terrain.pitch_deg))
	var nrx: float = n_w.x * cos(yr) - n_w.y * sin(yr)
	var nry: float = n_w.x * sin(yr) + n_w.y * cos(yr)
	var dir_2d: Vector2 = Vector2(nrx, nry * squash_y).normalized()
	var sign_f: float = 1.0 if front_side else -1.0
	_vk_light.visible = true
	_vk_light.position = wall_c + dir_2d * (60.0 * sign_f)


func _dispose_vk_scene() -> void:
	_vk_img_prev = null
	_vk_img_pre_crater = null
	_vk_img_lit_a = null
	_vk_img_ta_off = null
	_vk_img_m201_wall = null
	_vk_m2_unit = null
	if _vk_m2_vp != null and is_instance_valid(_vk_m2_vp):
		if _vk_m2_vp.get_parent() != null:
			_vk_m2_vp.get_parent().remove_child(_vk_m2_vp)
		_vk_m2_vp.free()
	_vk_m2_vp = null
	_vk_units.clear()
	_vk_occ_unit = null
	_vk_track_a_root = null
	_vk_light = null
	_vk_batch = null
	_vk_terrain = null
	_vk_modulate = null
	_vk_cam = null
	_vk_world = null
	if _vk_vp != null and is_instance_valid(_vk_vp):
		if _vk_vp.get_parent() != null:
			_vk_vp.get_parent().remove_child(_vk_vp)
		_vk_vp.free()
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g27_cpu_maps_ok": _g27_cpu_maps_ok,
		"g27_cpu_rt_max_err": _g27_cpu_rt_max_err,
		"g27_cpu_ts_tiles": _g27_cpu_ts_tiles,
		"g27_cpu_map_cells": _g27_cpu_map_cells,
		"g27_terrain_dc": _vk_terrain_dc,
		"g27_crater_diff": _vk_crater_diff,
		"g27_norm_delta_135": _vk_norm_delta_135,
		"g27_norm_delta_270": _vk_norm_delta_270,
		"g27_ta_lum_delta": _vk_ta_lum_delta,
	}


func cleanup() -> void:
	_dispose_vk_scene()
	_cleanup_temp_root()
	_root_node = null
	_assert_fn = Callable()
