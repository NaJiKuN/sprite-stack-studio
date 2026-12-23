@tool
class_name HeightMapTerrain
extends MeshInstance3D

## VoxelStack Studio v1.0 — Analytical O(1) HeightMap Terrain (Zero PhysicsServer Raycasts!)
##
## Stores a compact `PackedFloat32Array` height field in VoxelStack Z-up world coordinates
## (`[-half_w..+half_w] × [-half_d..+half_d]`) providing O(1) bilinear `sample_height(x, y)`
## for 4-point vehicle suspension sampling, plus a matching Godot Y-up `ArrayMesh` that
## depth-intersects cleanly with Path B voxels and `GPUParticles3D`.

signal mesh_rebuilt(new_mesh: ArrayMesh)

@export var grid_w: int = 129
@export var grid_d: int = 129
@export var cell_size: float = 8.0
@export var auto_generate_demo_hills: bool = true

var heights: PackedFloat32Array = PackedFloat32Array()
var world_half_w: float = 512.0
var world_half_d: float = 512.0


func _init() -> void:
	build_demo_terrain()


func _ready() -> void:
	if heights.is_empty():
		build_demo_terrain()
	rebuild_mesh()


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


## Replace terrain height field from a custom grid (`new_w * new_d` floats in VoxelStack Z-up)
## and automatically rebuild the 3D mesh + emit `mesh_rebuilt` for `VoxelViewportRig` sync.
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
	rebuild_mesh()
	return true


## Load terrain elevation from a grayscale/RGB Godot `Image` (`pixel.r` mapped to `[min_z, max_z]`)
## and automatically rebuild the 3D mesh + sync `VoxelViewportRig`'s EntityID mirror.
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


## Strictly O(1) bilinear height sample in VoxelStack Z-up world coordinates (zero raycasts!).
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


## Generate Godot 3D Y-up ArrayMesh (`(x, z_height, y_front)`) matching VoxelWorldBatch3D exactly.
func rebuild_mesh() -> void:
	if heights.is_empty():
		return
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	for iy in range(grid_d - 1):
		var wy0: float = float(iy) * cell_size - world_half_d
		var wy1: float = float(iy + 1) * cell_size - world_half_d
		for ix in range(grid_w - 1):
			var wx0: float = float(ix) * cell_size - world_half_w
			var wx1: float = float(ix + 1) * cell_size - world_half_w
			var z00: float = heights[iy * grid_w + ix]
			var z10: float = heights[iy * grid_w + (ix + 1)]
			var z01: float = heights[(iy + 1) * grid_w + ix]
			var z11: float = heights[(iy + 1) * grid_w + (ix + 1)]

			var p00 := Vector3(wx0, z00, wy0)
			var p10 := Vector3(wx1, z10, wy0)
			var p01 := Vector3(wx0, z01, wy1)
			var p11 := Vector3(wx1, z11, wy1)

			var n00: Vector3 = sample_normal_vs(wx0, wy0)
			var n10: Vector3 = sample_normal_vs(wx1, wy0)
			var n01: Vector3 = sample_normal_vs(wx0, wy1)
			var n11: Vector3 = sample_normal_vs(wx1, wy1)

			# Triangle 1
			st.set_normal(Vector3(n00.x, n00.z, n00.y)); st.add_vertex(p00)
			st.set_normal(Vector3(n10.x, n10.z, n10.y)); st.add_vertex(p10)
			st.set_normal(Vector3(n11.x, n11.z, n11.y)); st.add_vertex(p11)
			# Triangle 2
			st.set_normal(Vector3(n00.x, n00.z, n00.y)); st.add_vertex(p00)
			st.set_normal(Vector3(n11.x, n11.z, n11.y)); st.add_vertex(p11)
			st.set_normal(Vector3(n01.x, n01.z, n01.y)); st.add_vertex(p01)

	mesh = st.commit()
	mesh_rebuilt.emit(mesh)
