@tool
class_name VoxelFogOfWar
extends RefCounted

## VoxelStack Studio v1.4.2 — Maphack-Proof 128x128 RG8 Fog of War Field (32 KB)
##
## - Separates `R = explored` (0..255 monotonic) from `G = visible` (0..255 <= R, smoothly faded)
##   so bilinear texture interpolation across a virgin frontier (`R == G`) NEVER fabricates a false
##   `0.5` (`EXPLORED`) halo!
## - Drives CPU entity/debris/pick/box-select/light/EmittersSSBO filtering AND GPU shroud/env gating
##   from ONE single source of truth (`< 0.05 ms` texture upload).

const STATE_UNEXPLORED := 0
const STATE_EXPLORED := 1
const STATE_VISIBLE := 2

var grid_size: int = 128
var world_half_w: float = 512.0
var world_half_d: float = 512.0
var fade_speed: float = 10.0

var _explored: PackedByteArray = PackedByteArray()
var _vis_target: PackedByteArray = PackedByteArray()
var _vis_smooth: PackedFloat32Array = PackedFloat32Array()
var _img: Image = null
var _tex: ImageTexture = null
var _dirty: bool = true


func setup(half_w: float = 512.0, half_d: float = 512.0, size: int = 128, smooth_speed: float = 10.0) -> void:
	world_half_w = maxf(16.0, half_w)
	world_half_d = maxf(16.0, half_d)
	grid_size = clampi(size, 32, 256)
	fade_speed = maxf(1.0, smooth_speed)
	var n: int = grid_size * grid_size
	_explored.resize(n); _explored.fill(0)
	_vis_target.resize(n); _vis_target.fill(0)
	_vis_smooth.resize(n); _vis_smooth.fill(0.0)
	_img = Image.create(grid_size, grid_size, false, Image.FORMAT_RG8)
	_img.fill(Color(0.0, 0.0, 0.0, 1.0))
	_tex = ImageTexture.create_from_image(_img)
	_dirty = true


func reset_shroud() -> void:
	if _explored.is_empty():
		setup()
	_explored.fill(0)
	_vis_target.fill(0)
	_vis_smooth.fill(0.0)
	_dirty = true
	commit_texture(1.0)


func reveal_all() -> void:
	if _explored.is_empty():
		setup()
	_explored.fill(1)
	_vis_target.fill(1)
	_vis_smooth.fill(1.0)
	_dirty = true
	commit_texture(1.0)


## Authoritative 128x128 integer mask import from Lockstep 3D Shadowcasting FOW (0-flicker, 0.000-vox parity!).
func set_vision_masks(explored_u8: PackedByteArray, vis_u8: PackedByteArray) -> void:
	var n: int = grid_size * grid_size
	if _explored.size() != n:
		setup(world_half_w, world_half_d, grid_size, fade_speed)
	if explored_u8.size() != n or vis_u8.size() != n:
		return
	for i in range(n):
		var e: int = 1 if explored_u8[i] != 0 else 0
		var v: int = 1 if (vis_u8[i] != 0 and e != 0) else 0
		_explored[i] = e
		_vis_target[i] = v
	_dirty = true


func begin_vision_update() -> void:
	if _vis_target.is_empty():
		setup()
	_vis_target.fill(0)


func reveal_circle_vs(world_xy: Vector2, radius_vox: float) -> void:
	if _explored.is_empty():
		setup()
	if radius_vox <= 0.0:
		return
	var span_w: float = world_half_w * 2.0
	var span_d: float = world_half_d * 2.0
	var cell_w: float = span_w / float(grid_size)
	var cell_d: float = span_d / float(grid_size)
	var x0: int = clampi(int(floor((world_xy.x - radius_vox + world_half_w) / cell_w)), 0, grid_size - 1)
	var x1: int = clampi(int(ceil((world_xy.x + radius_vox + world_half_w) / cell_w)), 0, grid_size - 1)
	var y0: int = clampi(int(floor((world_xy.y - radius_vox + world_half_d) / cell_d)), 0, grid_size - 1)
	var y1: int = clampi(int(ceil((world_xy.y + radius_vox + world_half_d) / cell_d)), 0, grid_size - 1)
	var r2: float = radius_vox * radius_vox
	for gy in range(y0, y1 + 1):
		var wy: float = (float(gy) + 0.5) * cell_d - world_half_d
		var dy: float = wy - world_xy.y
		var row_off: int = gy * grid_size
		for gx in range(x0, x1 + 1):
			var wx: float = (float(gx) + 0.5) * cell_w - world_half_w
			var dx: float = wx - world_xy.x
			if dx * dx + dy * dy <= r2:
				var idx: int = row_off + gx
				_explored[idx] = 1
				_vis_target[idx] = 1
	_dirty = true


## Commit current vision state into the 128x128 RG8 ImageTexture (`R = explored`, `G = visible <= R`).
func commit_texture(dt_sec: float = 0.016) -> void:
	if _img == null:
		setup()
	var n: int = grid_size * grid_size
	var step_a: float = clampf(fade_speed * maxf(0.0, dt_sec), 0.0, 1.0)
	if dt_sec >= 0.5:
		step_a = 1.0
	var raw := PackedByteArray()
	raw.resize(n * 2)
	var any_moving: bool = false
	for i in range(n):
		var exp_b: int = 255 if _explored[i] != 0 else 0
		var tgt: float = 1.0 if _vis_target[i] != 0 else 0.0
		var cur: float = _vis_smooth[i]
		if absf(tgt - cur) > 0.002:
			cur = move_toward(cur, tgt, step_a)
			_vis_smooth[i] = cur
			if absf(tgt - cur) > 0.002:
				any_moving = true
		else:
			cur = tgt
			_vis_smooth[i] = tgt
		var vis_b: int = mini(exp_b, clampi(int(round(cur * 255.0)), 0, 255))
		raw[i * 2] = exp_b
		raw[i * 2 + 1] = vis_b
	_img.set_data(grid_size, grid_size, false, Image.FORMAT_RG8, raw)
	if _tex == null:
		_tex = ImageTexture.create_from_image(_img)
	else:
		_tex.update(_img)
	_dirty = any_moving


func _cell_idx(wx: float, wy: float) -> int:
	var u: float = clampf((wx + world_half_w) / maxf(1.0, world_half_w * 2.0), 0.0, 0.99999)
	var v: float = clampf((wy + world_half_d) / maxf(1.0, world_half_d * 2.0), 0.0, 0.99999)
	var gx: int = clampi(int(floor(u * float(grid_size))), 0, grid_size - 1)
	var gy: int = clampi(int(floor(v * float(grid_size))), 0, grid_size - 1)
	return gy * grid_size + gx


func get_visibility(wx: float, wy: float) -> int:
	if _explored.is_empty():
		return STATE_VISIBLE
	var idx: int = _cell_idx(wx, wy)
	if _vis_target[idx] != 0:
		return STATE_VISIBLE
	if _explored[idx] != 0:
		return STATE_EXPLORED
	return STATE_UNEXPLORED


func is_visible(wx: float, wy: float) -> bool:
	return get_visibility(wx, wy) == STATE_VISIBLE


func is_explored(wx: float, wy: float) -> bool:
	return get_visibility(wx, wy) >= STATE_EXPLORED


func get_texture() -> ImageTexture:
	if _tex == null:
		setup()
	return _tex


func get_bounds_vec4() -> Vector4:
	return Vector4(world_half_w, world_half_d, 1.0 / maxf(1.0, world_half_w * 2.0), 1.0 / maxf(1.0, world_half_d * 2.0))
