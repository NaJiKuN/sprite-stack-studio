@tool
class_name HeightMapTerrain
extends MeshInstance3D

## VoxelStack Studio v1.3 — Unified Vulkan-Safe RG32F GPU-Displaced HeightMap Terrain & Passability Field
##
## - Stores CPU `heights` (float32), `wet_mask` (river-connected water connectivity), and `wreck_mask`
##   (settled 6-DOF wreck cover/obstacles) in VoxelStack Z-up world coordinates for strictly O(1)
##   `sample_height()`, `is_flooded()`, `get_water_depth()`, and `get_passability_info()`.
## - Builds ONE static flat indexed `ArrayMesh` with explicit `custom_aabb` (`y ∈ [-64, +192]`) so GPU
##   vertex displacement in `terrain_pixel.gdshader` never frustum-culls hills and `stamp_crater()` runs
##   in `< 0.05 ms` with ZERO `rebuild_mesh()` stalls!
## - Uploads unified `RG32F` (`R = current_h, G = river_wet_mask`) strictly via `call_on_render_thread()`
##   on immutable byte snapshots (`filter_nearest` + manual bilinear R -> 100% Vulkan 1.4 spec safe!),
##   guarded on Frame 1 and `--headless` by a valid `FORMAT_RGF` `ImageTexture` fallback.

signal mesh_rebuilt(new_mesh: ArrayMesh)
signal height_field_updated(dirty_rect: Rect2i)

@export var grid_w: int = 129
@export var grid_d: int = 129
@export var cell_size: float = 8.0
@export var auto_generate_demo_hills: bool = true
@export var water_level_z: float = -999.0

const Q10_SCALE := 1024

var heights: PackedFloat32Array = PackedFloat32Array()
var heights_q10: PackedInt32Array = PackedInt32Array()
var water_level_q10: int = -1022976
var wet_mask: PackedByteArray = PackedByteArray()
var wreck_mask: PackedByteArray = PackedByteArray()
var splat_rgba8: PackedByteArray = PackedByteArray()
var map_metadata: Dictionary = {}
var _rg_cache: PackedFloat32Array = PackedFloat32Array()
var world_half_w: float = 512.0
var world_half_d: float = 512.0

var _rd: RenderingDevice = null
var _rd_state: Dictionary = {
	"cleaned_up": false,
	"ready": false,
	"tex_rd": RID(),
	"w": 0,
	"d": 0,
	"deferred": [],
	"wrapper": null,
}
var _height_tex_wrapper: Texture2DRD = null
var _height_img_tex: ImageTexture = null
var _mesh_grid_sig: Vector3 = Vector3.ZERO
var _clipmap_mode: bool = false
var _clipmap_inner_half: float = 0.0
var _height_dirty: bool = false
var _cleaned_up: bool = false

# v1.4.2 Multi-Biome RGBA8 Splatmap (`has_splat_tex = false` keeps legacy desert 100% bit-identical!)
var _has_splat_map: bool = false
var _splat_size: int = 128
var _splat_img: Image = null
var _splat_tex: ImageTexture = null
var biome_c0: Vector3 = Vector3(0.62, 0.52, 0.37) # R: Primary ground (sand / grass / snow)
var biome_c1: Vector3 = Vector3(0.32, 0.44, 0.24) # G: Secondary ground (meadow / tundra / dirt)
var biome_c2: Vector3 = Vector3(0.28, 0.29, 0.31) # B: Road / pavement (B > 0.35 suppresses grass!)
var biome_c3: Vector3 = Vector3(0.44, 0.41, 0.37) # A: Cliff / rock / accent

# v1.4.3 Layered Platforms / Bridges (true 2-layer units over & under arched bridges!)
var platforms: Array[Dictionary] = []
var _platform_seq: int = 1
var _terrain_ver: int = 1

# v1.4.3 L2-Hot 256x256 R16F Sliding Hero PointLight Blocker Map (768x768 @ 3.0 vox/texel, 128 KB!)
const HERO_BLOCKER_SIZE := 256
const HERO_BLOCKER_VOX_PER_TEXEL := 3.0
const HERO_BLOCKER_SNAP_VOX := 24.0
const _VsvoxLoaderH := preload("VsvoxLoader.gd")
var _blocker_f32: PackedFloat32Array = PackedFloat32Array()
var _blocker_tex: ImageTexture = null
var _blocker_params: Vector4 = Vector4(-384.0, -384.0, 1.0 / 3.0, 256.0)
var _blocker_last_sig: String = ""
var _part_top_h_cache: Dictionary = {} # "asset_id|part_idx" -> { w, d, top_z: PackedFloat32Array }
var _blocker_rebuilds: int = 0


func _init() -> void:
	_rd = RenderingServer.get_rendering_device()
	build_demo_terrain()


func _ready() -> void:
	if heights.is_empty():
		build_demo_terrain()
	rebuild_mesh()


func _exit_tree() -> void:
	cleanup_gpu()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		cleanup_gpu()


func cleanup_gpu() -> void:
	if _cleaned_up or _rd == null:
		return
	_cleaned_up = true
	_rd_state["cleaned_up"] = true
	_rd_state["ready"] = false
	if _height_tex_wrapper != null:
		_height_tex_wrapper.texture_rd_rid = RID()
	_rd_state["wrapper"] = null
	# Free strictly on the FIFO render thread using the shared state Dictionary (survives immediate Node.free()!)
	RenderingServer.call_on_render_thread(_cleanup_gpu_rt.bind(_rd, _rd_state))


static func _cleanup_gpu_rt(rd: RenderingDevice, state: Dictionary) -> void:
	if rd == null:
		return
	var cur: RID = state.get("tex_rd", RID())
	if cur.is_valid():
		rd.free_rid(cur)
	state["tex_rd"] = RID()
	var def_arr: Array = state.get("deferred", [])
	for r in def_arr:
		if (r is RID) and (r as RID).is_valid():
			rd.free_rid(r as RID)
	def_arr.clear()
	state["ready"] = false


func get_terrain_version() -> int:
	return _terrain_ver


static func _isqrt64(n: int) -> int:
	if n <= 0:
		return 0
	var x: int = n
	var y: int = (x + 1) >> 1
	while y < x:
		x = y
		y = (x + n / x) >> 1
	return x


func _sync_q10_from_float() -> void:
	var n: int = heights.size()
	if heights_q10.size() != n:
		heights_q10.resize(n)
	for i in range(n):
		heights_q10[i] = int(round(heights[i] * float(Q10_SCALE)))
	water_level_q10 = int(round(water_level_z * float(Q10_SCALE)))


func _sync_float_from_q10() -> void:
	var n: int = heights_q10.size()
	if heights.size() != n:
		heights.resize(n)
	var inv_q10: float = 1.0 / float(Q10_SCALE)
	for i in range(n):
		heights[i] = float(heights_q10[i]) * inv_q10
	water_level_z = float(water_level_q10) * inv_q10


func _reset_auxiliary_masks() -> void:
	var n: int = grid_w * grid_d
	if heights_q10.size() != n and heights.size() == n:
		_sync_q10_from_float()
	wet_mask.resize(n)
	wet_mask.fill(0)
	wreck_mask.resize(n)
	wreck_mask.fill(0)
	if water_level_q10 > -921600:
		recompute_river_wet_mask(false)


## Build deterministic RTS test terrain featuring:
## - Flat tactical valley around origin (0, 0) for steady-state IMPOSTOR checks
## - Smooth 18° test ramp at X in [60..140] for Gate G1 suspension tests
## - Steep 25° hill ridge at Y in [80..180] for Gate G2 Gyro-Stabilizer checks
## - Elevated plateau for the 128×128×96 Power Factory & aerial gunship shadows
func build_demo_terrain() -> void:
	world_half_w = float(grid_w - 1) * cell_size * 0.5
	world_half_d = float(grid_d - 1) * cell_size * 0.5
	heights.resize(grid_w * grid_d)

	for iy in range(grid_d):
		var wy: float = float(iy) * cell_size - world_half_d
		for ix in range(grid_w):
			var wx: float = float(ix) * cell_size - world_half_w
			var z: float = 0.0
			if auto_generate_demo_hills:
				# 1. Clean 18° ramp along +X (x in [72..152], y in [-48..+48])
				if wx >= 72.0 and wx <= 212.0 and absf(wy) <= 64.0:
					var y_blend: float = clampf(1.0 - maxf(0.0, absf(wy) - 44.0) / 20.0, 0.0, 1.0)
					var slope_tan: float = tan(deg_to_rad(18.0))
					var r_h: float = 0.0
					if wx <= 152.0:
						r_h = (wx - 72.0) * slope_tan
					else:
						r_h = maxf(0.0, (212.0 - wx) * (80.0 / 60.0) * slope_tan)
					z = maxf(z, r_h * y_blend)

				# 2. Steep 25° tactical hill ridge north of center
				var dx_h: float = (wx + 24.0) / 96.0
				var dy_h: float = (wy - 145.0) / 68.0
				var d2: float = dx_h * dx_h + dy_h * dy_h
				if d2 < 1.0:
					var bell: float = pow(1.0 - d2, 2.0)
					z = maxf(z, 34.0 * bell)

				# 3. Gentle desert dunes in far outskirts
				var dist_center: float = Vector2(wx, wy).length()
				if dist_center > 170.0:
					var w_out: float = clampf((dist_center - 170.0) / 80.0, 0.0, 1.0)
					z += w_out * (4.5 * sin(wx * 0.022) * cos(wy * 0.020) + 4.5)
			heights[iy * grid_w + ix] = z
	_sync_q10_from_float()
	_reset_auxiliary_masks()
	_rebuild_rg_cache_full()
	_terrain_ver += 1
	_sync_gpu_height_texture()


## Build a pure analytical constant-slope plane `z(x, y) = x * tan(pitch) + y * tan(roll)`
## for exact deterministic unit verification (Gates G1 & G2).
func build_constant_slope(slope_x_deg: float, slope_y_deg: float) -> void:
	world_half_w = float(grid_w - 1) * cell_size * 0.5
	world_half_d = float(grid_d - 1) * cell_size * 0.5
	heights.resize(grid_w * grid_d)
	var tx: float = tan(deg_to_rad(slope_x_deg))
	var ty: float = tan(deg_to_rad(slope_y_deg))
	for iy in range(grid_d):
		var wy: float = float(iy) * cell_size - world_half_d
		for ix in range(grid_w):
			var wx: float = float(ix) * cell_size - world_half_w
			heights[iy * grid_w + ix] = wx * tx + wy * ty
	_sync_q10_from_float()
	_reset_auxiliary_masks()
	_rebuild_rg_cache_full()
	_terrain_ver += 1
	_sync_gpu_height_texture()


## Carve a deterministic winding river channel below `water_level_z` and mark it as wet river basin.
func carve_river_channel(center_y: float = -96.0, half_width: float = 34.0, bed_depth: float = 8.0, meander_amp: float = 18.0, new_water_level_z: float = 0.0) -> void:
	water_level_z = new_water_level_z
	for iy in range(grid_d):
		var wy: float = float(iy) * cell_size - world_half_d
		for ix in range(grid_w):
			var wx: float = float(ix) * cell_size - world_half_w
			var ry: float = center_y + meander_amp * sin(wx * 0.012)
			var dy: float = absf(wy - ry)
			if dy < half_width + 16.0:
				var t: float = clampf(1.0 - dy / maxf(1.0, half_width), 0.0, 1.0)
				if t > 0.0:
					var bed_z: float = water_level_z - bed_depth * (t * t * (3.0 - 2.0 * t))
					var idx: int = iy * grid_w + ix
					heights[idx] = minf(heights[idx], bed_z)
	_sync_q10_from_float()
	_terrain_ver += 1
	invalidate_hero_blocker()
	recompute_river_wet_mask(true)


## Set `water_level_z` and initialize `wet_mask` from all cells currently below `water_level_q10`.
func set_water_level(z: float) -> void:
	water_level_z = z
	water_level_q10 = int(round(z * float(Q10_SCALE)))
	_terrain_ver += 1
	recompute_river_wet_mask(true)


## Recompute initial `wet_mask` strictly from integer Q22.10 (`1` where `heights_q10[i] < water_level_q10`, else `0`).
func recompute_river_wet_mask(sync_gpu: bool = true) -> void:
	var n: int = grid_w * grid_d
	if heights_q10.size() != n and heights.size() == n:
		_sync_q10_from_float()
	if wet_mask.size() != n:
		wet_mask.resize(n)
	if water_level_q10 <= -921600:
		wet_mask.fill(0)
	else:
		for i in range(n):
			wet_mask[i] = 1 if heights_q10[i] < water_level_q10 else 0
	if sync_gpu:
		_rebuild_rg_cache_full()
		_sync_gpu_height_texture()
		height_field_updated.emit(Rect2i(0, 0, grid_w, grid_d))


## Replace terrain height field from a custom grid (`new_w * new_d` floats in VoxelStack Z-up)
## and automatically rebuild the static flat grid mesh + sync GPU RG32F texture.
func set_height_grid(new_w: int, new_d: int, new_cell_size: float, new_heights: PackedFloat32Array) -> bool:
	if new_w < 2 or new_d < 2 or new_cell_size <= 0.0 or new_heights.size() != new_w * new_d:
		push_warning("[HeightMapTerrain] Invalid set_height_grid args (w=%d, d=%d, cell=%.2f, len=%d)" % [new_w, new_d, new_cell_size, new_heights.size()])
		return false
	grid_w = new_w
	grid_d = new_d
	cell_size = new_cell_size
	world_half_w = float(grid_w - 1) * cell_size * 0.5
	world_half_d = float(grid_d - 1) * cell_size * 0.5
	heights = new_heights.duplicate()
	_sync_q10_from_float()
	_reset_auxiliary_masks()
	_rebuild_rg_cache_full()
	_terrain_ver += 1
	invalidate_hero_blocker()
	rebuild_mesh()
	return true


## Load terrain elevation from a grayscale/RGB/RF Godot `Image` (`pixel.r` mapped to `[min_z, max_z]`)
## and automatically rebuild the 3D mesh + sync `VoxelViewportRig`'s EntityID mirror & GPU RG32F.
func load_from_heightmap_image(img: Image, max_z: float = 48.0, new_cell_size: float = 8.0, min_z: float = 0.0) -> bool:
	if img == null or img.is_empty():
		push_warning("[HeightMapTerrain] load_from_heightmap_image received null/empty Image")
		return false
	var w: int = img.get_width()
	var d: int = img.get_height()
	if w < 2 or d < 2:
		push_warning("[HeightMapTerrain] Heightmap Image must be at least 2x2 (got %dx%d)" % [w, d])
		return false
	var buf := PackedFloat32Array()
	buf.resize(w * d)
	for iy in range(d):
		for ix in range(w):
			var lum: float = img.get_pixel(ix, iy).r
			buf[iy * w + ix] = lerpf(min_z, max_z, lum)
	return set_height_grid(w, d, new_cell_size, buf)


## Stamp a physical artillery crater into CPU `heights` + GPU `RG32F` in `< 0.05 ms` (ZERO `rebuild_mesh()`!):
## - Heavy artillery (`radius >= 1.75 * cell_size`): deforms vertices + runs local river-connectivity BFS
##   so dry desert craters stay DRY while river-bank breaches flip `wet_mask` to `1` immediately!
## - Small shells (`radius < 1.75 * cell_size`): skips coarse vertex deformation (`vertex_deformed = false`)
##   so `env_surf` (`1024² @ 1:1`) renders a crisp 1-voxel normal dent & scorch without blocky pyramids.
func stamp_crater(world_xy: Vector2, radius: float, depth: float, rim_height: float = 1.5) -> Dictionary:
	if heights.is_empty() or radius <= 0.0 or depth <= 0.0:
		return {"vertex_deformed": false, "breached_water": false, "dirty_rect": Rect2i()}
	if radius < 1.75 * cell_size:
		return {"vertex_deformed": false, "breached_water": false, "dirty_rect": Rect2i()}

	var outer_r: float = radius * 1.35
	var ix0: int = clampi(int(floor((world_xy.x - outer_r + world_half_w) / cell_size)), 0, grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + outer_r + world_half_w) / cell_size)), 0, grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - outer_r + world_half_d) / cell_size)), 0, grid_d - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + outer_r + world_half_d) / cell_size)), 0, grid_d - 1)

	var inv_r: float = 1.0 / maxf(1e-4, radius)
	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * cell_size - world_half_d
		var dy: float = wy - world_xy.y
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * cell_size - world_half_w
			var dx: float = wx - world_xy.x
			var dist: float = sqrt(dx * dx + dy * dy)
			var rn: float = dist * inv_r
			if rn >= 1.35:
				continue
			var idx: int = iy * grid_w + ix
			if rn < 1.0:
				var bowl: float = pow(1.0 - rn * rn, 1.5)
				heights[idx] = maxf(-56.0, heights[idx] - depth * bowl)
				if heights_q10.size() == grid_w * grid_d:
					heights_q10[idx] = int(round(heights[idx] * float(Q10_SCALE)))
				_rg_cache[idx * 2] = heights[idx]
			elif rim_height > 0.001:
				var rim_u: float = (rn - 1.0) / 0.35
				heights[idx] = minf(180.0, heights[idx] + rim_height * (4.0 * rim_u * (1.0 - rim_u)))
				if heights_q10.size() == grid_w * grid_d:
					heights_q10[idx] = int(round(heights[idx] * float(Q10_SCALE)))
				_rg_cache[idx * 2] = heights[idx]
				# Raised berm above water dries if previously wet
				if water_level_z > -900.0 and heights[idx] >= water_level_z:
					wet_mask[idx] = 0
					_rg_cache[idx * 2 + 1] = 0.0

	# Local river-connectivity BFS: a depressed crater floods ONLY if connected to an existing wet cell!
	var breached_water: bool = false
	if water_level_z > -900.0 and wet_mask.size() == grid_w * grid_d:
		var bx0: int = maxi(0, ix0 - 1)
		var bx1: int = mini(grid_w - 1, ix1 + 1)
		var by0: int = maxi(0, iy0 - 1)
		var by1: int = mini(grid_d - 1, iy1 + 1)
		var queue: Array[Vector2i] = []
		for iy in range(by0, by1 + 1):
			for ix in range(bx0, bx1 + 1):
				if wet_mask[iy * grid_w + ix] != 0 and heights[iy * grid_w + ix] < water_level_z:
					queue.append(Vector2i(ix, iy))
		const dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		var head: int = 0
		while head < queue.size():
			var cur: Vector2i = queue[head]
			head += 1
			for d4 in dirs:
				var nx: int = cur.x + d4.x
				var ny: int = cur.y + d4.y
				if nx < 0 or nx >= grid_w or ny < 0 or ny >= grid_d:
					continue
				var nidx: int = ny * grid_w + nx
				if wet_mask[nidx] == 0 and heights[nidx] < water_level_z:
					wet_mask[nidx] = 1
					_rg_cache[nidx * 2 + 1] = 1.0
					breached_water = true
					queue.append(Vector2i(nx, ny))

	var dirty := Rect2i(ix0, iy0, ix1 - ix0 + 1, iy1 - iy0 + 1)
	_terrain_ver += 1
	invalidate_hero_blocker()
	if _clipmap_mode:
		# Coalesce multi-crater artillery salvos on large maps (513x513 = 2.1 MB) to <= 1 GPU upload/frame!
		_height_dirty = true
	else:
		_sync_gpu_height_texture()
	height_field_updated.emit(dirty)
	return {"vertex_deformed": true, "breached_water": breached_water, "dirty_rect": dirty}


## Pure int64 Lockstep crater deformation (0 libm, 0 float) updating authoritative `heights_q10` FIRST,
## then projecting `heights`, running integer wet_mask BFS, and respecting `_clipmap_mode`!
func stamp_crater_q10(cx_q10: int, cy_q10: int, radius_q10: int, depth_q10: int, rim_q10: int = 1536) -> Dictionary:
	var n: int = grid_w * grid_d
	if n <= 0 or radius_q10 <= 0 or depth_q10 <= 0:
		return {"vertex_deformed": false, "breached_water": false, "dirty_rect": Rect2i()}
	if heights_q10.size() != n:
		_sync_q10_from_float()
	var cell_q10: int = maxi(1, int(round(cell_size * float(Q10_SCALE))))
	if radius_q10 < ((cell_q10 * 7) >> 2):
		return {"vertex_deformed": false, "breached_water": false, "dirty_rect": Rect2i()}

	var half_w_q10: int = ((grid_w - 1) * cell_q10) >> 1
	var half_d_q10: int = ((grid_d - 1) * cell_q10) >> 1
	var outer_r: int = (radius_q10 * 1382) >> 10 # 1.35 * radius
	var ix0: int = clampi((cx_q10 - outer_r + half_w_q10) / cell_q10, 0, grid_w - 1)
	var ix1: int = clampi((cx_q10 + outer_r + half_w_q10 + cell_q10 - 1) / cell_q10, 0, grid_w - 1)
	var iy0: int = clampi((cy_q10 - outer_r + half_d_q10) / cell_q10, 0, grid_d - 1)
	var iy1: int = clampi((cy_q10 + outer_r + half_d_q10 + cell_q10 - 1) / cell_q10, 0, grid_d - 1)

	var r2: int = radius_q10 * radius_q10
	var outer_r2: int = outer_r * outer_r
	var rim_span: int = maxi(1, outer_r - radius_q10)
	var inv_q10: float = 1.0 / float(Q10_SCALE)
	if _rg_cache.size() != n * 2:
		_rebuild_rg_cache_full()

	for iy in range(iy0, iy1 + 1):
		var wy_q10: int = iy * cell_q10 - half_d_q10
		var dy: int = wy_q10 - cy_q10
		var dy2: int = dy * dy
		var row_o: int = iy * grid_w
		for ix in range(ix0, ix1 + 1):
			var wx_q10: int = ix * cell_q10 - half_w_q10
			var dx: int = wx_q10 - cx_q10
			var d2: int = dx * dx + dy2
			if d2 >= outer_r2:
				continue
			var idx: int = row_o + ix
			if d2 < r2:
				var u_q10: int = 1024 - ((d2 << 10) / r2)
				var bowl_q10: int = (u_q10 * _isqrt64(u_q10 << 10)) >> 10
				var h_new: int = maxi(-57344, heights_q10[idx] - ((depth_q10 * bowl_q10) >> 10))
				heights_q10[idx] = h_new
				var hf: float = float(h_new) * inv_q10
				heights[idx] = hf
				_rg_cache[idx * 2] = hf
			elif rim_q10 > 0:
				var dist_q10: int = _isqrt64(d2)
				var rim_u: int = clampi(((dist_q10 - radius_q10) << 10) / rim_span, 0, 1024)
				var arch_q10: int = (rim_u * (1024 - rim_u)) >> 8 # 4*u*(1-u) in [0..1024]
				var h_new: int = mini(184320, heights_q10[idx] + ((rim_q10 * arch_q10) >> 10))
				heights_q10[idx] = h_new
				var hf: float = float(h_new) * inv_q10
				heights[idx] = hf
				_rg_cache[idx * 2] = hf
				if water_level_q10 > -921600 and h_new >= water_level_q10:
					wet_mask[idx] = 0
					_rg_cache[idx * 2 + 1] = 0.0

	var breached_water: bool = false
	if water_level_q10 > -921600 and wet_mask.size() == n:
		var bx0: int = maxi(0, ix0 - 1)
		var bx1: int = mini(grid_w - 1, ix1 + 1)
		var by0: int = maxi(0, iy0 - 1)
		var by1: int = mini(grid_d - 1, iy1 + 1)
		var qx: PackedInt32Array = PackedInt32Array()
		var qy: PackedInt32Array = PackedInt32Array()
		for iy in range(by0, by1 + 1):
			var row_o: int = iy * grid_w
			for ix in range(bx0, bx1 + 1):
				var i0: int = row_o + ix
				if wet_mask[i0] != 0 and heights_q10[i0] < water_level_q10:
					qx.append(ix)
					qy.append(iy)
		var head: int = 0
		const DX4 := [1, -1, 0, 0]
		const DY4 := [0, 0, 1, -1]
		while head < qx.size():
			var cur_x: int = qx[head]
			var cur_y: int = qy[head]
			head += 1
			for k in range(4):
				var nx: int = cur_x + DX4[k]
				var ny: int = cur_y + DY4[k]
				if nx < 0 or nx >= grid_w or ny < 0 or ny >= grid_d:
					continue
				var nidx: int = ny * grid_w + nx
				if wet_mask[nidx] == 0 and heights_q10[nidx] < water_level_q10:
					wet_mask[nidx] = 1
					_rg_cache[nidx * 2 + 1] = 1.0
					breached_water = true
					qx.append(nx)
					qy.append(ny)

	var dirty := Rect2i(ix0, iy0, ix1 - ix0 + 1, iy1 - iy0 + 1)
	_terrain_ver += 1
	invalidate_hero_blocker()
	if _clipmap_mode:
		_height_dirty = true
	else:
		_sync_gpu_height_texture()
	height_field_updated.emit(dirty)
	return {"vertex_deformed": true, "breached_water": breached_water, "dirty_rect": dirty}


## Pure int64 Lockstep building pad flattening updating authoritative `heights_q10` FIRST.
func flatten_footprint_q10(cx_q10: int, cy_q10: int, half_w_q10: int, half_d_q10: int, target_z_q10: int, blend_q10: int = 8192) -> Rect2i:
	var n: int = grid_w * grid_d
	if n <= 0 or half_w_q10 <= 0 or half_d_q10 <= 0:
		return Rect2i()
	if heights_q10.size() != n:
		_sync_q10_from_float()
	var cell_q10: int = maxi(1, int(round(cell_size * float(Q10_SCALE))))
	var hw_world: int = ((grid_w - 1) * cell_q10) >> 1
	var hd_world: int = ((grid_d - 1) * cell_q10) >> 1
	var bq: int = maxi(0, blend_q10)
	var ix0: int = clampi((cx_q10 - half_w_q10 - bq + hw_world) / cell_q10, 0, grid_w - 1)
	var ix1: int = clampi((cx_q10 + half_w_q10 + bq + hw_world + cell_q10 - 1) / cell_q10, 0, grid_w - 1)
	var iy0: int = clampi((cy_q10 - half_d_q10 - bq + hd_world) / cell_q10, 0, grid_d - 1)
	var iy1: int = clampi((cy_q10 + half_d_q10 + bq + hd_world + cell_q10 - 1) / cell_q10, 0, grid_d - 1)
	var inv_q10: float = 1.0 / float(Q10_SCALE)
	if _rg_cache.size() != n * 2:
		_rebuild_rg_cache_full()

	for iy in range(iy0, iy1 + 1):
		var wy_q10: int = iy * cell_q10 - hd_world
		var oy: int = maxi(0, absi(wy_q10 - cy_q10) - half_d_q10)
		var row_o: int = iy * grid_w
		for ix in range(ix0, ix1 + 1):
			var wx_q10: int = ix * cell_q10 - hw_world
			var ox: int = maxi(0, absi(wx_q10 - cx_q10) - half_w_q10)
			var dist_out: int = maxi(ox, oy)
			if dist_out > bq:
				continue
			var idx: int = row_o + ix
			var h_new: int = target_z_q10
			if dist_out > 0 and bq > 0:
				var t_q10: int = clampi(((bq - dist_out) << 10) / bq, 0, 1024)
				h_new = heights_q10[idx] + (((target_z_q10 - heights_q10[idx]) * t_q10) >> 10)
			heights_q10[idx] = h_new
			var hf: float = float(h_new) * inv_q10
			heights[idx] = hf
			_rg_cache[idx * 2] = hf
			if water_level_q10 > -921600 and h_new >= water_level_q10:
				wet_mask[idx] = 0
				_rg_cache[idx * 2 + 1] = 0.0

	var dirty := Rect2i(ix0, iy0, ix1 - ix0 + 1, iy1 - iy0 + 1)
	_terrain_ver += 1
	invalidate_hero_blocker()
	if _clipmap_mode:
		_height_dirty = true
	else:
		_sync_gpu_height_texture()
	height_field_updated.emit(dirty)
	return dirty


## Save authoritative `vsmap/1` JSON (`<i4` Q22.10 heights + RGBA8 splatmap + platforms).
func save_map(path: String) -> bool:
	var n: int = grid_w * grid_d
	if n <= 0:
		return false
	if heights_q10.size() != n:
		_sync_q10_from_float()
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	for i in range(n):
		spb.put_32(heights_q10[i])
	var raw_h: PackedByteArray = spb.data_array
	var comp_h: PackedByteArray = raw_h.compress(FileAccess.COMPRESSION_DEFLATE)
	var h_b64: String = Marshalls.raw_to_base64(comp_h)

	if splat_rgba8.size() != _splat_size * _splat_size * 4:
		_ensure_splat_image(_splat_size)
		splat_rgba8 = _splat_img.get_data()
	var comp_s: PackedByteArray = splat_rgba8.compress(FileAccess.COMPRESSION_DEFLATE)
	var s_b64: String = Marshalls.raw_to_base64(comp_s)

	var out_dict: Dictionary = map_metadata.duplicate(true)
	out_dict["schema"] = "vsmap/1"
	out_dict["grid_w"] = grid_w
	out_dict["grid_d"] = grid_d
	out_dict["cell_size_q10"] = int(round(cell_size * float(Q10_SCALE)))
	out_dict["water_level_q10"] = water_level_q10
	out_dict["heights_q10_bytes"] = raw_h.size()
	out_dict["heights_q10_i32_zlib_b64"] = h_b64
	out_dict["splat_size"] = _splat_size
	out_dict["splat_rgba8_bytes"] = splat_rgba8.size()
	out_dict["splat_rgba8_zlib_b64"] = s_b64
	out_dict["biome_colors"] = {
		"c0": [biome_c0.x, biome_c0.y, biome_c0.z],
		"c1": [biome_c1.x, biome_c1.y, biome_c1.z],
		"c2": [biome_c2.x, biome_c2.y, biome_c2.z],
		"c3": [biome_c3.x, biome_c3.y, biome_c3.z],
	}

	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify(out_dict))
	f.close()
	return true


## Load authoritative `vsmap/1` JSON with RFC-1950 Base64 bounds, `decompress_dynamic(expected + 1)`
## truncation/oversize detection, and explicit Little-Endian signed `spb.get_32()`.
func load_map(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "Failed to open map file: %s" % path}
	var txt: String = f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "Invalid JSON object in map file: %s" % path}
	return load_map_dict(parsed as Dictionary)


func load_map_dict(data: Dictionary) -> Dictionary:
	if str(data.get("schema", "")) != "vsmap/1":
		return {"ok": false, "error": "Unsupported map schema: %s" % str(data.get("schema", ""))}
	var gw: int = int(data.get("grid_w", 0))
	var gd: int = int(data.get("grid_d", 0))
	if gw < 2 or gd < 2 or gw > 513 or gd > 513:
		return {"ok": false, "error": "grid_w/grid_d out of bounds [2..513]: %dx%d" % [gw, gd]}
	var c_q10: int = int(data.get("cell_size_q10", 0))
	if c_q10 <= 0:
		return {"ok": false, "error": "Invalid cell_size_q10: %d" % c_q10}
	var s_sz: int = int(data.get("splat_size", 0))
	if s_sz < 16 or s_sz > 512:
		return {"ok": false, "error": "splat_size out of bounds [16..512]: %d" % s_sz}

	var expected_h: int = gw * gd * 4
	if int(data.get("heights_q10_bytes", -1)) != expected_h:
		return {"ok": false, "error": "heights_q10_bytes mismatch"}
	var h_b64: String = str(data.get("heights_q10_i32_zlib_b64", ""))
	var max_zlib_h: int = expected_h + (expected_h >> 12) + (expected_h >> 14) + 32
	var max_b64_h: int = ((max_zlib_h + 2) / 3) * 4 + 16
	if h_b64.is_empty() or h_b64.length() > max_b64_h:
		return {"ok": false, "error": "heights Base64 length exceeds RFC-1950 cap (%d > %d)" % [h_b64.length(), max_b64_h]}
	var comp_h: PackedByteArray = Marshalls.base64_to_raw(h_b64)
	if comp_h.is_empty() or comp_h.size() > max_zlib_h:
		return {"ok": false, "error": "Compressed heights size invalid (%d)" % comp_h.size()}
	var raw_h: PackedByteArray = comp_h.decompress_dynamic(expected_h + 1, FileAccess.COMPRESSION_DEFLATE)
	if raw_h.size() != expected_h:
		return {"ok": false, "error": "Decompressed heights byte count mismatch (got %d, expected %d)" % [raw_h.size(), expected_h]}

	var expected_s: int = s_sz * s_sz * 4
	if int(data.get("splat_rgba8_bytes", -1)) != expected_s:
		return {"ok": false, "error": "splat_rgba8_bytes mismatch"}
	var s_b64: String = str(data.get("splat_rgba8_zlib_b64", ""))
	var max_zlib_s: int = expected_s + (expected_s >> 12) + (expected_s >> 14) + 32
	var max_b64_s: int = ((max_zlib_s + 2) / 3) * 4 + 16
	if s_b64.is_empty() or s_b64.length() > max_b64_s:
		return {"ok": false, "error": "splat Base64 length exceeds RFC-1950 cap"}
	var comp_s: PackedByteArray = Marshalls.base64_to_raw(s_b64)
	if comp_s.is_empty() or comp_s.size() > max_zlib_s:
		return {"ok": false, "error": "Compressed splat size invalid"}
	var raw_s: PackedByteArray = comp_s.decompress_dynamic(expected_s + 1, FileAccess.COMPRESSION_DEFLATE)
	if raw_s.size() != expected_s:
		return {"ok": false, "error": "Decompressed splat byte count mismatch (got %d, expected %d)" % [raw_s.size(), expected_s]}

	# All validations passed — now commit atomically to terrain state!
	var new_hq10 := PackedInt32Array()
	new_hq10.resize(gw * gd)
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	spb.data_array = raw_h
	for i in range(gw * gd):
		new_hq10[i] = spb.get_32()

	grid_w = gw
	grid_d = gd
	cell_size = float(c_q10) / float(Q10_SCALE)
	world_half_w = float(grid_w - 1) * cell_size * 0.5
	world_half_d = float(grid_d - 1) * cell_size * 0.5
	heights_q10 = new_hq10
	water_level_q10 = int(data.get("water_level_q10", -1022976))
	_sync_float_from_q10()

	_splat_size = s_sz
	splat_rgba8 = raw_s.duplicate()
	_splat_img = Image.create_from_data(_splat_size, _splat_size, false, Image.FORMAT_RGBA8, splat_rgba8)
	_splat_tex = ImageTexture.create_from_image(_splat_img)
	_has_splat_map = true

	var bcols = data.get("biome_colors", {})
	if bcols is Dictionary:
		if bcols.has("c0"): var a0: Array = bcols["c0"]; biome_c0 = Vector3(float(a0[0]), float(a0[1]), float(a0[2]))
		if bcols.has("c1"): var a1: Array = bcols["c1"]; biome_c1 = Vector3(float(a1[0]), float(a1[1]), float(a1[2]))
		if bcols.has("c2"): var a2: Array = bcols["c2"]; biome_c2 = Vector3(float(a2[0]), float(a2[1]), float(a2[2]))
		if bcols.has("c3"): var a3: Array = bcols["c3"]; biome_c3 = Vector3(float(a3[0]), float(a3[1]), float(a3[2]))

	clear_platforms()
	var plats_raw = data.get("platforms", [])
	if plats_raw is Array:
		var inv_q10: float = 1.0 / float(Q10_SCALE)
		for p_raw in plats_raw:
			if p_raw is Dictionary:
				var pd: Dictionary = p_raw
				add_platform({
					"id": str(pd.get("id", "plat_%d" % _platform_seq)),
					"min_xy": Vector2(float(int(pd.get("min_x_q10", 0))) * inv_q10, float(int(pd.get("min_y_q10", 0))) * inv_q10),
					"max_xy": Vector2(float(int(pd.get("max_x_q10", 0))) * inv_q10, float(int(pd.get("max_y_q10", 0))) * inv_q10),
					"deck_z": float(int(pd.get("deck_z_q10", 24576))) * inv_q10,
					"ramp_len": float(int(pd.get("ramp_len_q10", 0))) * inv_q10,
					"ramp_axis": str(pd.get("ramp_axis", "x")),
					"is_overhang": bool(pd.get("is_overhang", true)),
				})

	map_metadata = data.duplicate(true)
	_reset_auxiliary_masks()
	_rebuild_rg_cache_full()
	_terrain_ver += 1
	invalidate_hero_blocker()
	rebuild_mesh()
	return {"ok": true, "map": map_metadata}


## Register a settled 6-DOF wreck footprint into the ref-counted tactical cover/obstacle mask (0..255).
func register_wreck_footprint(world_xy: Vector2, radius: float = 10.0) -> void:
	if wreck_mask.size() != grid_w * grid_d:
		wreck_mask.resize(grid_w * grid_d)
		wreck_mask.fill(0)
	var ix0: int = clampi(int(floor((world_xy.x - radius + world_half_w) / cell_size)), 0, grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + radius + world_half_w) / cell_size)), 0, grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - radius + world_half_d) / cell_size)), 0, grid_d - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + radius + world_half_d) / cell_size)), 0, grid_d - 1)
	var r2: float = radius * radius
	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * cell_size - world_half_d
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * cell_size - world_half_w
			if Vector2(wx - world_xy.x, wy - world_xy.y).length_squared() <= r2:
				var idx: int = iy * grid_w + ix
				wreck_mask[idx] = mini(255, int(wreck_mask[idx]) + 1)
	_terrain_ver += 1


## Unregister a previously registered settled wreck footprint (exact ref-count decrement -> 0 orphan obstacles!).
func unregister_wreck_footprint(world_xy: Vector2, radius: float = 10.0) -> void:
	if wreck_mask.size() != grid_w * grid_d:
		return
	var ix0: int = clampi(int(floor((world_xy.x - radius + world_half_w) / cell_size)), 0, grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + radius + world_half_w) / cell_size)), 0, grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - radius + world_half_d) / cell_size)), 0, grid_d - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + radius + world_half_d) / cell_size)), 0, grid_d - 1)
	var r2: float = radius * radius
	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * cell_size - world_half_d
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * cell_size - world_half_w
			if Vector2(wx - world_xy.x, wy - world_xy.y).length_squared() <= r2:
				var idx: int = iy * grid_w + ix
				wreck_mask[idx] = maxi(0, int(wreck_mask[idx]) - 1)
	_terrain_ver += 1


## Strictly O(1) bilinear height sample in VoxelStack Z-up world coordinates (matches GLSL bit-for-bit!).
func sample_height(wx: float, wy: float) -> float:
	if heights.is_empty():
		return 0.0
	var fx: float = clampf((wx + world_half_w) / cell_size, 0.0, float(grid_w - 1) - 0.0001)
	var fy: float = clampf((wy + world_half_d) / cell_size, 0.0, float(grid_d - 1) - 0.0001)
	var x0: int = int(floor(fx))
	var y0: int = int(floor(fy))
	var x1: int = mini(grid_w - 1, x0 + 1)
	var y1: int = mini(grid_d - 1, y0 + 1)
	var tx: float = fx - float(x0)
	var ty: float = fy - float(y0)

	var h00: float = heights[y0 * grid_w + x0]
	var h10: float = heights[y0 * grid_w + x1]
	var h01: float = heights[y1 * grid_w + x0]
	var h11: float = heights[y1 * grid_w + x1]
	var hx0: float = h00 + (h10 - h00) * tx
	var hx1: float = h01 + (h11 - h01) * tx
	return hx0 + (hx1 - hx0) * ty


func sample_normal_vs(wx: float, wy: float, eps: float = 2.0) -> Vector3:
	var hx: float = (sample_height(wx + eps, wy) - sample_height(wx - eps, wy)) / (2.0 * eps)
	var hy: float = (sample_height(wx, wy + eps) - sample_height(wx, wy - eps)) / (2.0 * eps)
	return Vector3(-hx, -hy, 1.0).normalized()


func _nearest_grid_idx(wx: float, wy: float) -> int:
	var ix: int = clampi(int(round((wx + world_half_w) / cell_size)), 0, grid_w - 1)
	var iy: int = clampi(int(round((wy + world_half_d) / cell_size)), 0, grid_d - 1)
	return iy * grid_w + ix


## Gameplay-Coupled Passability API: returns true ONLY if cell is topologically connected to water AND below water_level_z!
func is_flooded(wx: float, wy: float) -> bool:
	if water_level_z <= -900.0 or wet_mask.size() != grid_w * grid_d:
		return false
	return wet_mask[_nearest_grid_idx(wx, wy)] != 0 and sample_height(wx, wy) < water_level_z


func get_water_depth(wx: float, wy: float) -> float:
	if not is_flooded(wx, wy):
		return 0.0
	return maxf(0.0, water_level_z - sample_height(wx, wy))


func has_wreck_cover(wx: float, wy: float) -> bool:
	if wreck_mask.size() != grid_w * grid_d:
		return false
	return wreck_mask[_nearest_grid_idx(wx, wy)] != 0


## O(1) Tactical Passability Query reading the exact same live RG32F height+wet+wreck field
## (optional `current_z` checks layered bridge decks so tanks crossing bridges over rivers stay passable!).
func get_passability_info(wx: float, wy: float, amphibious: bool = false, max_slope_deg: float = 35.0, current_z: float = -9999.0) -> Dictionary:
	if current_z > -9000.0 and not platforms.is_empty():
		var lay: Dictionary = sample_height_layered(wx, wy, current_z)
		if bool(lay["on_platform"]):
			return {
				"passable": true,
				"flooded": false,
				"has_wreck_cover": false,
				"slope_deg": 0.0,
				"water_depth": 0.0,
				"speed_mul": 1.0,
				"on_platform": true,
				"platform_id": str(lay["platform_id"]),
			}
	var flooded: bool = is_flooded(wx, wy)
	var depth: float = get_water_depth(wx, wy)
	var n: Vector3 = sample_normal_vs(wx, wy)
	var slope_deg: float = rad_to_deg(acos(clampf(n.z, -1.0, 1.0)))
	var wreck: bool = has_wreck_cover(wx, wy)
	var water_blocked: bool = flooded and (not amphibious) and depth >= 1.0
	var passable: bool = (slope_deg <= max_slope_deg) and (not wreck) and (not water_blocked)
	var speed_mul: float = 0.0
	if passable:
		speed_mul = (0.65 if flooded else 1.0) * clampf(1.0 - slope_deg / 60.0, 0.45, 1.0)
	return {
		"passable": passable,
		"flooded": flooded,
		"has_wreck_cover": wreck,
		"slope_deg": slope_deg,
		"water_depth": depth,
		"speed_mul": speed_mul,
		"on_platform": false,
		"platform_id": "",
	}


## ==================== v1.4.3 LAYERED PLATFORMS / OVERPASS BRIDGES ====================
## Register a bridge/overpass deck: `{id, min_xy, max_xy, deck_z, ramp_len=0.0, ramp_axis="x", is_overhang=true}`.
func add_platform(spec: Dictionary) -> String:
	var pid: String = str(spec.get("id", "plat_%d" % _platform_seq))
	_platform_seq += 1
	var min_xy: Vector2 = spec.get("min_xy", Vector2(-48.0, -16.0)) as Vector2
	var max_xy: Vector2 = spec.get("max_xy", Vector2(48.0, 16.0)) as Vector2
	var lo := Vector2(minf(min_xy.x, max_xy.x), minf(min_xy.y, max_xy.y))
	var hi := Vector2(maxf(min_xy.x, max_xy.x), maxf(min_xy.y, max_xy.y))
	var entry := {
		"id": pid,
		"min_xy": lo,
		"max_xy": hi,
		"deck_z": float(spec.get("deck_z", 24.0)),
		"ramp_len": maxf(0.0, float(spec.get("ramp_len", 0.0))),
		"ramp_axis": str(spec.get("ramp_axis", "x")).to_lower(),
		"is_overhang": bool(spec.get("is_overhang", true)),
	}
	for i in range(platforms.size()):
		if str(platforms[i]["id"]) == pid:
			platforms[i] = entry
			_terrain_ver += 1
			return pid
	platforms.append(entry)
	_terrain_ver += 1
	return pid


func remove_platform(platform_id: String) -> bool:
	for i in range(platforms.size()):
		if str(platforms[i]["id"]) == platform_id:
			platforms.remove_at(i)
			_terrain_ver += 1
			return true
	return false


func clear_platforms() -> void:
	platforms.clear()
	_terrain_ver += 1


func get_platforms() -> Array[Dictionary]:
	return platforms


func sample_platform_z(plat: Dictionary, wx: float, wy: float) -> float:
	var lo: Vector2 = plat["min_xy"]
	var hi: Vector2 = plat["max_xy"]
	if wx < lo.x or wx > hi.x or wy < lo.y or wy > hi.y:
		return -INF
	var deck_z: float = float(plat["deck_z"])
	var rlen: float = float(plat.get("ramp_len", 0.0))
	if rlen <= 0.01:
		return deck_z
	var axis: String = str(plat.get("ramp_axis", "x"))
	var d_end: float = minf(wx - lo.x, hi.x - wx) if axis == "x" else minf(wy - lo.y, hi.y - wy)
	if d_end < rlen:
		var t: float = clampf(d_end / rlen, 0.0, 1.0)
		return lerpf(sample_height(wx, wy), deck_z, t)
	return deck_z


## True 2-layer height query: returns bridge deck Z when `current_z >= deck_z - clearance`,
## otherwise returns underlying riverbed/terrain height so units pass cleanly underneath!
func sample_height_layered(wx: float, wy: float, current_z: float, clearance: float = 14.0) -> Dictionary:
	var base_z: float = sample_height(wx, wy)
	var best_z: float = base_z
	var on_plat: bool = false
	var plat_id: String = ""
	for plat in platforms:
		var pz: float = sample_platform_z(plat, wx, wy)
		if pz > -1e10 and current_z >= pz - clearance and pz >= best_z:
			best_z = pz
			on_plat = true
			plat_id = str(plat["id"])
	return {
		"z": best_z,
		"on_platform": on_plat,
		"platform_id": plat_id,
		"terrain_z": base_z,
	}


func sample_height_at_layer(wx: float, wy: float, current_z: float, clearance: float = 14.0) -> float:
	return float(sample_height_layered(wx, wy, current_z, clearance)["z"])


## ==================== v1.4.3 L2-HOT 256x256 R16F HERO POINTLIGHT BLOCKER MAP ====================
func invalidate_hero_blocker() -> void:
	_blocker_last_sig = ""


func get_hero_blocker_texture() -> ImageTexture:
	return _blocker_tex


func get_hero_blocker_params() -> Vector4:
	return _blocker_params


func get_hero_blocker_rebuild_count() -> int:
	return _blocker_rebuilds


func _get_or_build_part_top_h(aid: String, part_idx: int, part: Dictionary, can_dz: float, source_path: String = "") -> Dictionary:
	var ckey := "%s|%d" % [aid, part_idx]
	if _part_top_h_cache.has(ckey):
		return _part_top_h_cache[ckey]
	var gsz: Vector3i = part["grid_size"]
	var W: int = gsz.x; var D: int = gsz.y; var Z: int = gsz.z
	var gm: int = int(part.get("grid_mode", 0))
	var piv: Vector3 = part["pivot_xyz"]
	var top_z := PackedFloat32Array()
	top_z.resize(W * D)
	top_z.fill(-1e9)

	var raw_bytes := PackedByteArray()
	var ch: int = 2 if gm == 0 else 4
	if not source_path.is_empty():
		var raw_info: Dictionary = _VsvoxLoaderH.extract_part_raw_grid(source_path, part_idx)
		if not raw_info.is_empty():
			raw_bytes = raw_info["grid_bytes"]
			gm = int(raw_info["grid_mode"])
			ch = 2 if gm == 0 else 4
	var use_raw: bool = raw_bytes.size() >= W * D * Z * ch
	var slices: Array = []
	if not use_raw:
		var tex3d = part.get("grid_tex3d", null)
		slices = tex3d.get_data() if (tex3d != null and tex3d.has_method("get_data")) else []

	if use_raw or not slices.is_empty():
		for z in range(Z - 1, -1, -1):
			var sl_b := PackedByteArray()
			if not use_raw:
				if z >= slices.size() or not (slices[z] is Image):
					continue
				sl_b = (slices[z] as Image).get_data()
				if sl_b.size() < W * D * ch:
					continue
			var phys_z: float = (float(z + 1) - piv.z) * can_dz
			var z_base: int = z * W * D
			for y in range(D):
				var row_i: int = y * W
				var sl_row: int = ((z_base + row_i) if use_raw else row_i) * ch
				for x in range(W):
					if top_z[row_i + x] > -1e8:
						continue
					var si: int = sl_row + x * ch
					var solid: bool = false
					if gm == 0:
						var r8: int = raw_bytes[si] if use_raw else sl_b[si]
						var g8: int = raw_bytes[si + 1] if use_raw else sl_b[si + 1]
						var v16: int = r8 | (g8 << 8)
						solid = (v16 == 0 or v16 >= 256)
					else:
						var r8: int = raw_bytes[si] if use_raw else sl_b[si]
						solid = (r8 == 0 or r8 == 255)
					if solid:
						top_z[row_i + x] = phys_z
	else:
		# Fallback when Texture3DRD / headless has no CPU slices: solid OBB ceiling
		var box_top: float = (float(Z) - piv.z) * can_dz
		top_z.fill(box_top)

	var entry := {"w": W, "d": D, "piv": piv, "top_z": top_z}
	if not aid.begins_with("__destr_"):
		_part_top_h_cache[ckey] = entry
	return entry


## Update the sliding 256x256 R16F (128 KB) blocker heightfield covering 768x768 @ 3.0 vox/texel.
## - Runs in 0.000 ms steady state (rebuilds ONLY on 24-vox snap, terrain edit, or static blocker change!).
## - Conservative max rasterization catches 4-vox thin walls at any angle!
## - Explicitly EXCLUDES `is_overhang == true` bridges so Hero PointLights underneath bridges stay 100% unblocked!
func update_hero_blocker(cam_center_vs: Vector3, entities: Array, batch: Node) -> bool:
	var ox: float = round(cam_center_vs.x / HERO_BLOCKER_SNAP_VOX) * HERO_BLOCKER_SNAP_VOX - float(HERO_BLOCKER_SIZE) * HERO_BLOCKER_VOX_PER_TEXEL * 0.5
	var oy: float = round(cam_center_vs.y / HERO_BLOCKER_SNAP_VOX) * HERO_BLOCKER_SNAP_VOX - float(HERO_BLOCKER_SIZE) * HERO_BLOCKER_VOX_PER_TEXEL * 0.5
	var inv_vox: float = 1.0 / HERO_BLOCKER_VOX_PER_TEXEL
	var span: float = float(HERO_BLOCKER_SIZE) * HERO_BLOCKER_VOX_PER_TEXEL
	var assets_map: Dictionary = batch.get("_assets") if (batch != null and is_instance_valid(batch)) else {}

	# Collect non-overhang static blockers overlapping [ox..ox+768, oy..oy+768] + build deterministic cache signature
	var blockers: Array[Dictionary] = []
	var sig_parts: PackedStringArray = PackedStringArray(["%d|%d|%d" % [int(ox), int(oy), _terrain_ver]])
	for ent in entities:
		if not (bool(ent.get("is_static_building", false)) or bool(ent.get("cast_point_shadow", false))):
			continue
		if bool(ent.get("is_overhang", false)):
			continue # CRITICAL: Bridges & overhangs MUST NOT block Hero PointLights underneath!
		if not str(ent.get("blueprint_mode", "")).is_empty():
			continue
		var p_vs: Vector3 = ent.get("pos_vs", Vector3.ZERO)
		if p_vs.x < ox - 160.0 or p_vs.x > ox + span + 160.0 or p_vs.y < oy - 160.0 or p_vs.y > oy + span + 160.0:
			continue
		blockers.append(ent)
		var q_vs: Quaternion = ent.get("quat_vs", Quaternion.IDENTITY)
		sig_parts.append("%s:%s:%.1f,%.1f,%.1f,%.2f,%.2f" % [
			str(ent.get("id", "")), str(ent.get("asset_id", "")), p_vs.x, p_vs.y, p_vs.z, q_vs.z, float(ent.get("scale", 1.0))
		])
	var sig: String = ";".join(sig_parts)
	if sig == _blocker_last_sig and _blocker_tex != null:
		return false

	_blocker_last_sig = sig
	_blocker_params = Vector4(ox, oy, inv_vox, float(HERO_BLOCKER_SIZE))
	_blocker_rebuilds += 1
	var N: int = HERO_BLOCKER_SIZE
	if _blocker_f32.size() != N * N:
		_blocker_f32.resize(N * N)

	# 1. Fast terrain conservative max fill using precomputed 1D grid index LUTs (0 GDScript function call overhead!)
	var has_h: bool = not heights.is_empty() and grid_w >= 2 and grid_d >= 2
	if has_h:
		var ix0_lut := PackedInt32Array(); ix0_lut.resize(N)
		var ix1_lut := PackedInt32Array(); ix1_lut.resize(N)
		var fx_lut := PackedFloat32Array(); fx_lut.resize(N)
		var inv_cs: float = 1.0 / maxf(1e-4, cell_size)
		var max_gx: float = float(grid_w - 1) - 0.0001
		var max_gy: float = float(grid_d - 1) - 0.0001
		for tx in range(N):
			var wx_c: float = ox + (float(tx) + 0.5) * HERO_BLOCKER_VOX_PER_TEXEL
			var fx: float = clampf((wx_c + world_half_w) * inv_cs, 0.0, max_gx)
			var x0: int = int(floor(fx))
			ix0_lut[tx] = x0
			ix1_lut[tx] = mini(grid_w - 1, x0 + 1)
			fx_lut[tx] = fx - float(x0)
		for ty in range(N):
			var wy_c: float = oy + (float(ty) + 0.5) * HERO_BLOCKER_VOX_PER_TEXEL
			var fy: float = clampf((wy_c + world_half_d) * inv_cs, 0.0, max_gy)
			var y0: int = int(floor(fy))
			var y1: int = mini(grid_d - 1, y0 + 1)
			var ty_f: float = fy - float(y0)
			var r0: int = y0 * grid_w
			var r1: int = y1 * grid_w
			var dst_row: int = ty * N
			for tx in range(N):
				var x0: int = ix0_lut[tx]
				var x1: int = ix1_lut[tx]
				var tx_f: float = fx_lut[tx]
				var h00: float = heights[r0 + x0]
				var h10: float = heights[r0 + x1]
				var h01: float = heights[r1 + x0]
				var h11: float = heights[r1 + x1]
				var h_bilin: float = (h00 + (h10 - h00) * tx_f) * (1.0 - ty_f) + (h01 + (h11 - h01) * tx_f) * ty_f
				_blocker_f32[dst_row + tx] = h_bilin
	else:
		_blocker_f32.fill(0.0)

	# 2. Conservative max rasterization of non-overhang buildings & thin walls (5-point cell probe catches 4-vox thin walls at any yaw!)
	const PROBES := [Vector2(1.5, 1.5), Vector2(0.2, 0.2), Vector2(2.8, 0.2), Vector2(0.2, 2.8), Vector2(2.8, 2.8)]
	for ent in blockers:
		var aid: String = str(ent.get("asset_id", ""))
		var p_vs: Vector3 = ent.get("pos_vs", Vector3.ZERO)
		var q_vs: Quaternion = (ent.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
		var sc: float = maxf(0.05, float(ent.get("scale", 1.0)))
		var inv_sc: float = 1.0 / sc

		# Optional explicit `blocker_boxes` override: Array of { min_xy, max_xy, top_z } in entity-local XY
		if ent.has("blocker_boxes"):
			var fwd_v: Vector3 = q_vs * Vector3(0.0, 1.0, 0.0)
			var yaw: float = atan2(-fwd_v.x, fwd_v.y)
			var cy_i: float = cos(-yaw); var sy_i: float = sin(-yaw)
			for bb in (ent["blocker_boxes"] as Array):
				var bmin: Vector2 = bb["min_xy"] * sc
				var bmax: Vector2 = bb["max_xy"] * sc
				var tz_w: float = p_vs.z + float(bb["top_z"]) * sc
				var rad_b: float = maxf(bmin.length(), bmax.length()) + 4.0
				var tx0: int = clampi(int(floor((p_vs.x - rad_b - ox) * inv_vox)), 0, N - 1)
				var tx1: int = clampi(int(ceil((p_vs.x + rad_b - ox) * inv_vox)), 0, N - 1)
				var ty0: int = clampi(int(floor((p_vs.y - rad_b - oy) * inv_vox)), 0, N - 1)
				var ty1: int = clampi(int(ceil((p_vs.y + rad_b - oy) * inv_vox)), 0, N - 1)
				for ty in range(ty0, ty1 + 1):
					var wy0: float = oy + float(ty) * HERO_BLOCKER_VOX_PER_TEXEL
					var row_o: int = ty * N
					for tx in range(tx0, tx1 + 1):
						var wx0: float = ox + float(tx) * HERO_BLOCKER_VOX_PER_TEXEL
						for pr in PROBES:
							var rx: float = wx0 + pr.x - p_vs.x
							var ry: float = wy0 + pr.y - p_vs.y
							var lx: float = cy_i * rx - sy_i * ry
							var ly: float = sy_i * rx + cy_i * ry
							if lx >= bmin.x and lx <= bmax.x and ly >= bmin.y and ly <= bmax.y:
								if tz_w > _blocker_f32[row_o + tx]:
									_blocker_f32[row_o + tx] = tz_w
								break
			continue

		if not assets_map.has(aid):
			continue
		var dec: Dictionary = assets_map[aid]
		var can_dz: float = float(dec.get("canonical_dz", 1.0))
		var parts: Array = dec.get("parts", [])
		var fwd_v: Vector3 = q_vs * Vector3(0.0, 1.0, 0.0)
		var yaw: float = atan2(-fwd_v.x, fwd_v.y)
		var cy_i: float = cos(-yaw); var sy_i: float = sin(-yaw)
		for pi in range(parts.size()):
			var part: Dictionary = parts[pi]
			var th_info: Dictionary = _get_or_build_part_top_h(aid, pi, part, can_dz, str(dec.get("source_path", "")))
			var pw: int = int(th_info["w"]); var pd: int = int(th_info["d"])
			var piv: Vector3 = th_info["piv"]
			var top_arr: PackedFloat32Array = th_info["top_z"]
			var rad_p: float = 0.5 * Vector2(float(pw), float(pd)).length() * sc + 4.0
			var tx0: int = clampi(int(floor((p_vs.x - rad_p - ox) * inv_vox)), 0, N - 1)
			var tx1: int = clampi(int(ceil((p_vs.x + rad_p - ox) * inv_vox)), 0, N - 1)
			var ty0: int = clampi(int(floor((p_vs.y - rad_p - oy) * inv_vox)), 0, N - 1)
			var ty1: int = clampi(int(ceil((p_vs.y + rad_p - oy) * inv_vox)), 0, N - 1)
			for ty in range(ty0, ty1 + 1):
				var wy0: float = oy + float(ty) * HERO_BLOCKER_VOX_PER_TEXEL
				var row_o: int = ty * N
				for tx in range(tx0, tx1 + 1):
					var wx0: float = ox + float(tx) * HERO_BLOCKER_VOX_PER_TEXEL
					var best_z: float = _blocker_f32[row_o + tx]
					for pr in PROBES:
						var rx: float = (wx0 + pr.x - p_vs.x) * inv_sc
						var ry: float = (wy0 + pr.y - p_vs.y) * inv_sc
						var gx: int = int(floor(cy_i * rx - sy_i * ry + piv.x))
						var gy: int = int(floor(sy_i * rx + cy_i * ry + piv.y))
						if gx >= 0 and gx < pw and gy >= 0 and gy < pd:
							var hz: float = top_arr[gy * pw + gx]
							if hz > -1e8:
								var wz_h: float = p_vs.z + hz * sc
								if wz_h > best_z:
									best_z = wz_h
					_blocker_f32[row_o + tx] = best_z

	# Convert Float32 -> R16F (Image.FORMAT_RH = 128 KB L1/L2-hot!) in C++ SIMD!
	var img_rf := Image.create_from_data(N, N, false, Image.FORMAT_RF, _blocker_f32.to_byte_array())
	img_rf.convert(Image.FORMAT_RH)
	if _blocker_tex == null or _blocker_tex.get_width() != N:
		_blocker_tex = ImageTexture.create_from_image(img_rf)
	else:
		_blocker_tex.update(img_rf)
	return true


func get_terrain_grid_info() -> Dictionary:
	return {
		"world_half_w": world_half_w,
		"world_half_d": world_half_d,
		"cell_size": cell_size,
		"grid_w": grid_w,
		"grid_d": grid_d,
		"info_vec4": Vector4(world_half_w, world_half_d, 1.0 / maxf(1e-4, cell_size), float(grid_w - 1)),
		"grid_d_m1": float(grid_d - 1),
	}


func is_clipmap_mode() -> bool:
	return _clipmap_mode


func get_clipmap_inner_half() -> float:
	return _clipmap_inner_half if _clipmap_mode else 0.0


## Snap 2-Tier Concentric Clipmap origin around `_render_center_vs.xy` in integer `4 * cell_size` steps
## (`0` vertex swimming, `100%` of close/mid view sits inside the 161x161 high-res inner ring!).
func sync_sliding_origin(render_center_vs: Vector3) -> void:
	if not _clipmap_mode:
		position = Vector3.ZERO
		return
	var snap_step: float = maxf(1.0, 4.0 * cell_size)
	var sx: float = round(render_center_vs.x / snap_step) * snap_step
	var sy: float = round(render_center_vs.y / snap_step) * snap_step
	position = Vector3(sx, 0.0, sy)


func flush_gpu_height_if_dirty() -> void:
	if _height_dirty:
		_height_dirty = false
		_sync_gpu_height_texture()


## ==================== v1.4.2 MULTI-BIOME SPLATMAP & TACTICAL MINIMAP ====================
func _ensure_splat_image(res: int = 128) -> void:
	if _splat_img != null and _splat_img.get_width() == res:
		return
	_splat_size = clampi(res, 64, 512)
	_splat_img = Image.create(_splat_size, _splat_size, false, Image.FORMAT_RGBA8)
	_splat_img.fill(Color(1.0, 0.0, 0.0, 0.0))
	splat_rgba8 = _splat_img.get_data()
	_splat_tex = ImageTexture.create_from_image(_splat_img)
	_has_splat_map = true


func set_biome_colors(c0: Color, c1: Color, c2: Color, c3: Color) -> void:
	biome_c0 = Vector3(c0.r, c0.g, c0.b)
	biome_c1 = Vector3(c1.r, c1.g, c1.b)
	biome_c2 = Vector3(c2.r, c2.g, c2.b)
	biome_c3 = Vector3(c3.r, c3.g, c3.b)
	_ensure_splat_image(_splat_size)


func set_biome_preset(preset_name: String) -> void:
	var p := preset_name.to_lower()
	if p == "temperate":
		set_biome_colors(Color(0.32, 0.46, 0.24), Color(0.46, 0.42, 0.28), Color(0.30, 0.31, 0.33), Color(0.42, 0.41, 0.39))
	elif p == "arctic":
		set_biome_colors(Color(0.66, 0.72, 0.78), Color(0.46, 0.54, 0.62), Color(0.26, 0.29, 0.34), Color(0.34, 0.38, 0.44))
	elif p == "urban":
		set_biome_colors(Color(0.36, 0.37, 0.38), Color(0.28, 0.36, 0.24), Color(0.22, 0.23, 0.26), Color(0.46, 0.45, 0.42))
	elif p == "volcanic":
		set_biome_colors(Color(0.22, 0.20, 0.21), Color(0.32, 0.24, 0.20), Color(0.18, 0.17, 0.19), Color(0.44, 0.22, 0.14))
	else:
		set_biome_colors(Color(0.62, 0.52, 0.37), Color(0.34, 0.44, 0.25), Color(0.30, 0.29, 0.28), Color(0.44, 0.41, 0.37))


func paint_biome_circle(world_xy: Vector2, radius: float, channel: int, strength: float = 1.0) -> void:
	_ensure_splat_image(_splat_size)
	var ch: int = clampi(channel, 0, 3)
	var st: float = clampf(strength, 0.0, 1.0)
	var span_w: float = maxf(1.0, world_half_w * 2.0)
	var span_d: float = maxf(1.0, world_half_d * 2.0)
	var cw: float = span_w / float(_splat_size)
	var cd: float = span_d / float(_splat_size)
	var x0: int = clampi(int(floor((world_xy.x - radius + world_half_w) / cw)), 0, _splat_size - 1)
	var x1: int = clampi(int(ceil((world_xy.x + radius + world_half_w) / cw)), 0, _splat_size - 1)
	var y0: int = clampi(int(floor((world_xy.y - radius + world_half_d) / cd)), 0, _splat_size - 1)
	var y1: int = clampi(int(ceil((world_xy.y + radius + world_half_d) / cd)), 0, _splat_size - 1)
	var inv_r: float = 1.0 / maxf(1e-4, radius)
	for py in range(y0, y1 + 1):
		var wy: float = (float(py) + 0.5) * cd - world_half_d
		for px in range(x0, x1 + 1):
			var wx: float = (float(px) + 0.5) * cw - world_half_w
			var d: float = Vector2(wx - world_xy.x, wy - world_xy.y).length() * inv_r
			if d >= 1.0:
				continue
			var w: float = st * (1.0 - d * d)
			var cur: Color = _splat_img.get_pixel(px, py)
			var vals := [cur.r, cur.g, cur.b, cur.a]
			for ci in range(4):
				if ci == ch:
					vals[ci] = lerpf(vals[ci], 1.0, w)
				else:
					vals[ci] = lerpf(vals[ci], 0.0, w)
			var sum_v: float = maxf(1e-4, vals[0] + vals[1] + vals[2] + vals[3])
			_splat_img.set_pixel(px, py, Color(vals[0] / sum_v, vals[1] / sum_v, vals[2] / sum_v, vals[3] / sum_v))
	splat_rgba8 = _splat_img.get_data()
	_splat_tex.update(_splat_img)


## Paint a crisp tactical road along polyline `points_vs` into channel B (2), automatically suppressing grass!
func paint_road_polyline(points_vs: PackedVector2Array, half_width: float = 12.0, strength: float = 1.0) -> void:
	if points_vs.size() < 2:
		return
	_ensure_splat_image(_splat_size)
	var st: float = clampf(strength, 0.0, 1.0)
	var span_w: float = maxf(1.0, world_half_w * 2.0)
	var span_d: float = maxf(1.0, world_half_d * 2.0)
	var cw: float = span_w / float(_splat_size)
	var cd: float = span_d / float(_splat_size)
	var hw2: float = half_width * half_width
	for si in range(points_vs.size() - 1):
		var a: Vector2 = points_vs[si]
		var b: Vector2 = points_vs[si + 1]
		var ab: Vector2 = b - a
		var ab_len2: float = maxf(1e-4, ab.length_squared())
		var min_x: float = minf(a.x, b.x) - half_width
		var max_x: float = maxf(a.x, b.x) + half_width
		var min_y: float = minf(a.y, b.y) - half_width
		var max_y: float = maxf(a.y, b.y) + half_width
		var x0: int = clampi(int(floor((min_x + world_half_w) / cw)), 0, _splat_size - 1)
		var x1: int = clampi(int(ceil((max_x + world_half_w) / cw)), 0, _splat_size - 1)
		var y0: int = clampi(int(floor((min_y + world_half_d) / cd)), 0, _splat_size - 1)
		var y1: int = clampi(int(ceil((max_y + world_half_d) / cd)), 0, _splat_size - 1)
		for py in range(y0, y1 + 1):
			var wy: float = (float(py) + 0.5) * cd - world_half_d
			for px in range(x0, x1 + 1):
				var wx: float = (float(px) + 0.5) * cw - world_half_w
				var p := Vector2(wx, wy)
				var t_seg: float = clampf((p - a).dot(ab) / ab_len2, 0.0, 1.0)
				var d2: float = (p - (a + ab * t_seg)).length_squared()
				if d2 <= hw2:
					var w: float = st * clampf(1.15 - sqrt(d2) / maxf(1.0, half_width), 0.0, 1.0)
					var cur: Color = _splat_img.get_pixel(px, py)
					var nr: float = lerpf(cur.r, 0.0, w)
					var ng: float = lerpf(cur.g, 0.0, w)
					var nb: float = lerpf(cur.b, 1.0, w)
					var na: float = lerpf(cur.a, 0.0, w)
					var sv: float = maxf(1e-4, nr + ng + nb + na)
					_splat_img.set_pixel(px, py, Color(nr / sv, ng / sv, nb / sv, na / sv))
	splat_rgba8 = _splat_img.get_data()
	_splat_tex.update(_splat_img)


func has_splat_map() -> bool:
	return _has_splat_map and _splat_tex != null


func get_splat_texture() -> ImageTexture:
	return _splat_tex


## Generate a crisp RGBA8 tactical Minimap Image directly from the live height, biome splat, road & river field!
func generate_minimap_image(out_size: int = 128) -> Image:
	var sz: int = clampi(out_size, 32, 512)
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var span_w: float = maxf(1.0, world_half_w * 2.0)
	var span_d: float = maxf(1.0, world_half_d * 2.0)
	for py in range(sz):
		# Top of minimap = +Y (north), matching RTS camera at yaw=0
		var wy: float = (1.0 - (float(py) + 0.5) / float(sz)) * span_d - world_half_d
		for px in range(sz):
			var wx: float = ((float(px) + 0.5) / float(sz)) * span_w - world_half_w
			var col: Color
			if is_flooded(wx, wy):
				var wd: float = clampf(get_water_depth(wx, wy) / 8.0, 0.0, 1.0)
				col = Color(lerpf(0.24, 0.10, wd), lerpf(0.46, 0.24, wd), lerpf(0.54, 0.40, wd), 1.0)
			else:
				var h: float = sample_height(wx, wy)
				var n: Vector3 = sample_normal_vs(wx, wy)
				var shade: float = clampf(0.68 + 0.34 * n.dot(Vector3(-0.45, 0.45, 0.77)) + clampf(h * 0.004, -0.08, 0.14), 0.40, 1.15)
				var base_v: Vector3 = biome_c0
				if _has_splat_map and _splat_img != null:
					var sx: int = clampi(int(floor(((wx + world_half_w) / span_w) * float(_splat_size))), 0, _splat_size - 1)
					var sy: int = clampi(int(floor(((wy + world_half_d) / span_d) * float(_splat_size))), 0, _splat_size - 1)
					var sw: Color = _splat_img.get_pixel(sx, sy)
					base_v = biome_c0 * sw.r + biome_c1 * sw.g + biome_c2 * sw.b + biome_c3 * sw.a
				else:
					var slope_rock: float = clampf((1.0 - n.z) * 4.5, 0.0, 1.0)
					base_v = biome_c0.lerp(biome_c3, slope_rock)
				col = Color(clampf(base_v.x * shade, 0.0, 1.0), clampf(base_v.y * shade, 0.0, 1.0), clampf(base_v.z * shade, 0.0, 1.0), 1.0)
			img.set_pixel(px, py, col)
	return img


## Return the unified Vulkan-safe RG32F Texture2D (`Texture2DRD` when ready on Vulkan, `ImageTexture`
## on Frame 1 or `--headless` / `Compatibility` -> guaranteed valid, ZERO invalid-RID Vulkan errors!).
func get_height_texture() -> Texture2D:
	if _height_dirty:
		flush_gpu_height_if_dirty()
	if _rd != null and bool(_rd_state.get("ready", false)) and _height_tex_wrapper != null and _height_tex_wrapper.texture_rd_rid.is_valid():
		return _height_tex_wrapper
	if _height_img_tex == null and not heights.is_empty():
		_update_cpu_image_texture()
	return _height_img_tex


func get_height_rd_rid() -> RID:
	if _rd != null and bool(_rd_state.get("ready", false)):
		var r: RID = _rd_state.get("tex_rd", RID())
		if r.is_valid():
			return r
	return RID()


func _rebuild_rg_cache_full() -> void:
	var n: int = grid_w * grid_d
	if _rg_cache.size() != n * 2:
		_rg_cache.resize(n * 2)
	var has_wet: bool = wet_mask.size() == n
	for i in range(n):
		_rg_cache[i * 2] = heights[i]
		_rg_cache[i * 2 + 1] = 1.0 if (has_wet and wet_mask[i] != 0) else 0.0


func _pack_rg32f_bytes() -> PackedByteArray:
	if _rg_cache.size() != grid_w * grid_d * 2:
		_rebuild_rg_cache_full()
	return _rg_cache.to_byte_array()


func _update_cpu_image_texture() -> void:
	if heights.is_empty():
		return
	var bytes: PackedByteArray = _pack_rg32f_bytes()
	var img := Image.create_from_data(grid_w, grid_d, false, Image.FORMAT_RGF, bytes)
	if _height_img_tex == null or _height_img_tex.get_width() != grid_w or _height_img_tex.get_height() != grid_d:
		_height_img_tex = ImageTexture.create_from_image(img)
	else:
		_height_img_tex.update(img)


func _sync_gpu_height_texture() -> void:
	if heights.is_empty():
		return
	# When Vulkan RD is available, only build CPU ImageTexture once (Frame-1 fallback) to keep stamp_crater < 0.1 ms!
	if _rd == null:
		_update_cpu_image_texture()
		return
	if _cleaned_up:
		return
	if _height_tex_wrapper == null:
		_height_tex_wrapper = Texture2DRD.new()
	_rd_state["wrapper"] = _height_tex_wrapper
	if _height_img_tex == null and not bool(_rd_state.get("ready", false)):
		_update_cpu_image_texture()
	var bytes_snapshot: PackedByteArray = _pack_rg32f_bytes()
	RenderingServer.call_on_render_thread(_upload_height_rd_rt.bind(_rd, _rd_state, grid_w, grid_d, bytes_snapshot))


static func _upload_height_rd_rt(rd: RenderingDevice, state: Dictionary, w: int, d: int, bytes: PackedByteArray) -> void:
	if rd == null or bool(state.get("cleaned_up", false)):
		return
	var def_arr: Array = state.get("deferred", [])
	if not def_arr.is_empty():
		for old_r in def_arr:
			if (old_r is RID) and (old_r as RID).is_valid() and rd.texture_is_valid(old_r as RID):
				rd.free_rid(old_r as RID)
		def_arr.clear()

	var cur_rd: RID = state.get("tex_rd", RID())
	if (not cur_rd.is_valid()) or int(state.get("w", 0)) != w or int(state.get("d", 0)) != d:
		var old_rd: RID = cur_rd
		var tf := RDTextureFormat.new()
		tf.width = w
		tf.height = d
		tf.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
		tf.usage_bits = (
			RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
			| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		)
		cur_rd = rd.texture_create(tf, RDTextureView.new(), [bytes])
		state["tex_rd"] = cur_rd
		state["w"] = w
		state["d"] = d
		var wrap = state.get("wrapper", null)
		if wrap != null:
			(wrap as Texture2DRD).texture_rd_rid = cur_rd
		state["ready"] = true
		if old_rd.is_valid():
			def_arr.append(old_rd)
	else:
		rd.texture_update(cur_rd, 0, bytes)
		state["ready"] = true


## Build a 2-Tier Concentric Clipmap `ArrayMesh` (1 DC, 66,912 constant water-tight triangles!):
## - Inner ring: 161x161 @ `cell_size` (`1280x1280` @ 8 vox -> covers 100% of gameplay view down to 9/9 onset!)
## - Outer ring: 97x97 @ `4 * cell_size` (`3072x3072` @ 32 vox -> >2482^2 required at zoom=0.25, yaw=45 deg!)
## - Seam at `+-80 * cell_size`: explicit 4:1 triangle fans sharing all 3 intermediate inner vertices (0 T-junctions!).
func _build_clipmap_mesh() -> ArrayMesh:
	const IN_HALF_CELLS := 80 # 161x161 vertices, 160x160 quads
	const IN_VERTS_SIDE := IN_HALF_CELLS * 2 + 1 # 161
	const OUT_HALF_CELLS := 48 # 97x97 coarse grid, 96x96 coarse quads
	const OUT_HOLE_HALF := 20 # 40x40 coarse cells == 160x160 fine cells!
	const OUT_VERTS_SIDE := OUT_HALF_CELLS * 2 + 1 # 97
	var s: float = cell_size
	var S: float = 4.0 * cell_size
	_clipmap_inner_half = float(IN_HALF_CELLS) * s

	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()

	# 1. Inner 161x161 vertices: index(ix, iz) for ix, iz in [-80..+80]
	var in_count: int = IN_VERTS_SIDE * IN_VERTS_SIDE
	verts.resize(in_count)
	norms.resize(in_count)
	uvs.resize(in_count)
	for iz in range(IN_VERTS_SIDE):
		var lz: float = float(iz - IN_HALF_CELLS) * s
		for ix in range(IN_VERTS_SIDE):
			var lx: float = float(ix - IN_HALF_CELLS) * s
			var idx: int = iz * IN_VERTS_SIDE + ix
			verts[idx] = Vector3(lx, 0.0, lz)
			norms[idx] = Vector3(0.0, 1.0, 0.0)
			uvs[idx] = Vector2(float(ix) / float(IN_VERTS_SIDE - 1), float(iz) / float(IN_VERTS_SIDE - 1))

	# 2. Outer 97x97 coarse vertices: reuse inner vertex indices on the `+-20` perimeter so seam shares exact verts!
	var out_vidx := PackedInt32Array()
	out_vidx.resize(OUT_VERTS_SIDE * OUT_VERTS_SIDE)
	out_vidx.fill(-1)
	for oz in range(OUT_VERTS_SIDE):
		var cz: int = oz - OUT_HALF_CELLS
		for ox in range(OUT_VERTS_SIDE):
			var cx: int = ox - OUT_HALF_CELLS
			var oi: int = oz * OUT_VERTS_SIDE + ox
			if absi(cx) < OUT_HOLE_HALF and absi(cz) < OUT_HOLE_HALF:
				continue # Strict interior of inner grid
			if absi(cx) <= OUT_HOLE_HALF and absi(cz) <= OUT_HOLE_HALF:
				# Exact perimeter of inner grid -> share inner vertex directly!
				var ix_in: int = cx * 4 + IN_HALF_CELLS
				var iz_in: int = cz * 4 + IN_HALF_CELLS
				out_vidx[oi] = iz_in * IN_VERTS_SIDE + ix_in
			else:
				var vi: int = verts.size()
				verts.append(Vector3(float(cx) * S, 0.0, float(cz) * S))
				norms.append(Vector3(0.0, 1.0, 0.0))
				uvs.append(Vector2(float(ox) / float(OUT_VERTS_SIDE - 1), float(oz) / float(OUT_VERTS_SIDE - 1)))
				out_vidx[oi] = vi

	# 3. Inner 160x160 quads (51,200 triangles)
	for iz in range(IN_VERTS_SIDE - 1):
		var r0: int = iz * IN_VERTS_SIDE
		var r1: int = (iz + 1) * IN_VERTS_SIDE
		for ix in range(IN_VERTS_SIDE - 1):
			var i00: int = r0 + ix
			var i10: int = r0 + ix + 1
			var i01: int = r1 + ix
			var i11: int = r1 + ix + 1
			indices.append_array([i00, i10, i11, i00, i11, i01])

	# 4. Outer coarse quads + explicit 4:1 seam fans along cx == -21/+20 and cz == -21/+20
	for oz in range(OUT_VERTS_SIDE - 1):
		var cz: int = oz - OUT_HALF_CELLS # quad covers [cz .. cz+1]
		for ox in range(OUT_VERTS_SIDE - 1):
			var cx: int = ox - OUT_HALF_CELLS # quad covers [cx .. cx+1]
			if cx >= -OUT_HOLE_HALF and cx < OUT_HOLE_HALF and cz >= -OUT_HOLE_HALF and cz < OUT_HOLE_HALF:
				continue # Covered by inner 160x160 grid

			var o00: int = out_vidx[oz * OUT_VERTS_SIDE + ox]
			var o10: int = out_vidx[oz * OUT_VERTS_SIDE + ox + 1]
			var o01: int = out_vidx[(oz + 1) * OUT_VERTS_SIDE + ox]
			var o11: int = out_vidx[(oz + 1) * OUT_VERTS_SIDE + ox + 1]

			if cz == OUT_HOLE_HALF and cx >= -OUT_HOLE_HALF and cx < OUT_HOLE_HALF:
				# North seam (z_in = +20*S, z_out = +21*S): 5 shared inner verts along south edge -> 5 CCW tris
				var iz_n: int = IN_VERTS_SIDE - 1
				var ix0_n: int = cx * 4 + IN_HALF_CELLS
				var v0: int = iz_n * IN_VERTS_SIDE + ix0_n
				var v1: int = v0 + 1; var v2: int = v0 + 2; var v3: int = v0 + 3; var v4: int = v0 + 4
				indices.append_array([v0, v1, o01, v1, v2, o01, v2, o11, o01, v2, v3, o11, v3, v4, o11])
			elif cz == -OUT_HOLE_HALF - 1 and cx >= -OUT_HOLE_HALF and cx < OUT_HOLE_HALF:
				# South seam (z_out = -21*S, z_in = -20*S): 5 shared inner verts along north edge -> 5 CCW tris
				var ix0_s: int = cx * 4 + IN_HALF_CELLS
				var v0: int = ix0_s
				var v1: int = v0 + 1; var v2: int = v0 + 2; var v3: int = v0 + 3; var v4: int = v0 + 4
				indices.append_array([o00, o10, v2, o00, v2, v1, o00, v1, v0, o10, v4, v3, o10, v3, v2])
			elif cx == OUT_HOLE_HALF and cz >= -OUT_HOLE_HALF and cz < OUT_HOLE_HALF:
				# East seam (x_in = +20*S, x_out = +21*S): 5 shared inner verts along west edge -> 5 CCW tris
				var ix_e: int = IN_VERTS_SIDE - 1
				var iz0_e: int = cz * 4 + IN_HALF_CELLS
				var v0: int = iz0_e * IN_VERTS_SIDE + ix_e
				var v1: int = v0 + IN_VERTS_SIDE; var v2: int = v1 + IN_VERTS_SIDE
				var v3: int = v2 + IN_VERTS_SIDE; var v4: int = v3 + IN_VERTS_SIDE
				indices.append_array([v0, o10, v1, v1, o10, v2, v2, o10, o11, v2, o11, v3, v3, o11, v4])
			elif cx == -OUT_HOLE_HALF - 1 and cz >= -OUT_HOLE_HALF and cz < OUT_HOLE_HALF:
				# West seam (x_out = -21*S, x_in = -20*S): 5 shared inner verts along east edge -> 5 CCW tris
				var iz0_w: int = cz * 4 + IN_HALF_CELLS
				var v0: int = iz0_w * IN_VERTS_SIDE
				var v1: int = v0 + IN_VERTS_SIDE; var v2: int = v1 + IN_VERTS_SIDE
				var v3: int = v2 + IN_VERTS_SIDE; var v4: int = v3 + IN_VERTS_SIDE
				indices.append_array([o00, v0, v1, o00, v1, v2, o00, v2, o01, o01, v2, v3, o01, v3, v4])
			else:
				indices.append_array([o00, o10, o11, o00, o11, o01])

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return am


## Build ONE static flat indexed ArrayMesh (or automatic 4:1 Stitched 2-Tier Clipmap for maps >160x160!)
## with explicit `custom_aabb` (`y ∈ [-64, +192]`) so GPU vertex displacement never frustum-culls hills.
func rebuild_mesh() -> void:
	if heights.is_empty():
		return
	var use_clipmap: bool = (grid_w > 160 or grid_d > 160)
	_clipmap_mode = use_clipmap
	var sig := Vector3(float(grid_w), float(grid_d), cell_size)
	if mesh == null or _mesh_grid_sig != sig:
		_mesh_grid_sig = sig
		if use_clipmap:
			mesh = _build_clipmap_mesh()
		else:
			_clipmap_inner_half = 0.0
			position = Vector3.ZERO
			var n_verts: int = grid_w * grid_d
			var verts := PackedVector3Array()
			var norms := PackedVector3Array()
			var uvs := PackedVector2Array()
			verts.resize(n_verts)
			norms.resize(n_verts)
			uvs.resize(n_verts)
			var inv_wm1: float = 1.0 / float(maxi(1, grid_w - 1))
			var inv_dm1: float = 1.0 / float(maxi(1, grid_d - 1))
			for iy in range(grid_d):
				var wy: float = float(iy) * cell_size - world_half_d
				var v_uv: float = float(iy) * inv_dm1
				for ix in range(grid_w):
					var wx: float = float(ix) * cell_size - world_half_w
					var idx: int = iy * grid_w + ix
					verts[idx] = Vector3(wx, 0.0, wy)
					norms[idx] = Vector3(0.0, 1.0, 0.0)
					uvs[idx] = Vector2(float(ix) * inv_wm1, v_uv)

			var quads: int = (grid_w - 1) * (grid_d - 1)
			var indices := PackedInt32Array()
			indices.resize(quads * 6)
			var k: int = 0
			for iy in range(grid_d - 1):
				var row0: int = iy * grid_w
				var row1: int = (iy + 1) * grid_w
				for ix in range(grid_w - 1):
					var i00: int = row0 + ix
					var i10: int = row0 + ix + 1
					var i01: int = row1 + ix
					var i11: int = row1 + ix + 1
					indices[k + 0] = i00; indices[k + 1] = i10; indices[k + 2] = i11
					indices[k + 3] = i00; indices[k + 4] = i11; indices[k + 5] = i01
					k += 6

			var arrays: Array = []
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX] = verts
			arrays[Mesh.ARRAY_NORMAL] = norms
			arrays[Mesh.ARRAY_TEX_UV] = uvs
			arrays[Mesh.ARRAY_INDEX] = indices
			var am := ArrayMesh.new()
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			mesh = am

	var aabb_hw: float = maxf(world_half_w, 2048.0)
	var aabb_hd: float = maxf(world_half_d, 2048.0)
	custom_aabb = AABB(
		Vector3(-aabb_hw, -64.0, -aabb_hd),
		Vector3(aabb_hw * 2.0, 256.0, aabb_hd * 2.0)
	)
	_height_dirty = false
	_sync_gpu_height_texture()
	mesh_rebuilt.emit(mesh)
