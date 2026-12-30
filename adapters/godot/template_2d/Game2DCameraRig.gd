extends Camera2D

## 2D Voxel-Like Starter Template — 360° Pixel Camera Rig.
## Uses built-in Godot types only (no SDK `class_name` annotations) so the
## template boots cleanly in both the repo and a clean-room SDK project.

signal camera_changed(center_vs: Vector2, yaw_deg: float, pitch_deg: float, pixel_scale: float)

@export_range(0.0, 360.0, 0.5) var orbit_deg: float = 0.0
@export_range(15.0, 80.0, 0.5) var pitch_deg: float = 42.8
@export_range(1.0, 8.0, 1.0) var pixel_scale: float = 2.0
@export var pan_speed_vox: float = 240.0
@export var orbit_speed_deg: float = 90.0
@export var pitch_speed_deg: float = 48.0
@export var drag_orbit_deg_per_px: float = 0.35

var terrain: Node2D = null
var center_vs: Vector2 = Vector2.ZERO
var _orbit_dragging: bool = false
var _last_applied_center: Vector2 = Vector2(1e9, 1e9)
var _last_applied_yaw: float = -999.0
var _last_applied_pitch: float = -999.0
var _last_applied_scale: float = -1.0


func _ready() -> void:
	position = Vector2.ZERO
	zoom = Vector2.ONE
	enabled = true
	make_current()
	set_process(true)
	set_process_unhandled_input(true)


func setup(terrain_node: Node2D) -> void:
	terrain = terrain_node
	position = Vector2.ZERO
	zoom = Vector2.ONE
	apply_to_terrain(true)


func set_camera_state(new_center: Vector2, new_yaw_deg: float, new_pitch_deg: float, new_pixel_scale: float) -> void:
	if is_finite(new_center.x) and is_finite(new_center.y):
		center_vs = new_center
	if is_finite(new_yaw_deg):
		orbit_deg = fposmod(new_yaw_deg, 360.0)
	if is_finite(new_pitch_deg):
		pitch_deg = clampf(new_pitch_deg, 15.0, 80.0)
	if is_finite(new_pixel_scale):
		pixel_scale = clampf(roundf(new_pixel_scale), 1.0, 8.0)
	apply_to_terrain(true)


func sync_from_terrain() -> void:
	if terrain == null or not is_instance_valid(terrain):
		return
	var cv: Variant = terrain.get("camera_center_vs")
	if cv is Vector2:
		center_vs = cv as Vector2
	var yd: Variant = terrain.get("camera_yaw_deg")
	if yd != null:
		orbit_deg = fposmod(float(yd), 360.0)
	var pd: Variant = terrain.get("pitch_deg")
	if pd != null:
		pitch_deg = clampf(float(pd), 15.0, 80.0)
	var ps: Variant = terrain.get("pixel_scale")
	if ps != null:
		pixel_scale = clampf(float(ps), 1.0, 8.0)
	_last_applied_center = center_vs
	_last_applied_yaw = orbit_deg
	_last_applied_pitch = pitch_deg
	_last_applied_scale = pixel_scale
	camera_changed.emit(center_vs, orbit_deg, pitch_deg, pixel_scale)


func apply_to_terrain(force: bool = false) -> void:
	if terrain == null or not is_instance_valid(terrain):
		return
	var changed: bool = (
		force
		or not center_vs.is_equal_approx(_last_applied_center)
		or absf(orbit_deg - _last_applied_yaw) > 1e-4
		or absf(pitch_deg - _last_applied_pitch) > 1e-4
		or absf(pixel_scale - _last_applied_scale) > 1e-4
	)
	if not changed:
		return
	terrain.set("camera_center_vs", center_vs)
	terrain.set("camera_yaw_deg", orbit_deg)
	terrain.set("pitch_deg", pitch_deg)
	terrain.set("pixel_scale", pixel_scale)
	_last_applied_center = center_vs
	_last_applied_yaw = orbit_deg
	_last_applied_pitch = pitch_deg
	_last_applied_scale = pixel_scale
	camera_changed.emit(center_vs, orbit_deg, pitch_deg, pixel_scale)


func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	var moved: bool = false

	# Q / E orbit
	var yaw_dir: float = 0.0
	if Input.is_physical_key_pressed(KEY_Q):
		yaw_dir -= 1.0
	if Input.is_physical_key_pressed(KEY_E):
		yaw_dir += 1.0
	if absf(yaw_dir) > 0.0:
		orbit_deg = fposmod(orbit_deg + yaw_dir * orbit_speed_deg * delta, 360.0)
		moved = true

	# Z / X pitch (15..80 deg)
	var pitch_dir: float = 0.0
	if Input.is_physical_key_pressed(KEY_Z):
		pitch_dir -= 1.0
	if Input.is_physical_key_pressed(KEY_X):
		pitch_dir += 1.0
	if absf(pitch_dir) > 0.0:
		pitch_deg = clampf(pitch_deg + pitch_dir * pitch_speed_deg * delta, 15.0, 80.0)
		moved = true

	# WASD camera-aligned pan (matches VoxelTerrainCanvas2D.world_to_canvas_pos rotation)
	var pan_x: float = 0.0
	var pan_y: float = 0.0
	if Input.is_physical_key_pressed(KEY_A):
		pan_x -= 1.0
	if Input.is_physical_key_pressed(KEY_D):
		pan_x += 1.0
	if Input.is_physical_key_pressed(KEY_W):
		pan_y += 1.0
	if Input.is_physical_key_pressed(KEY_S):
		pan_y -= 1.0
	if absf(pan_x) > 0.0 or absf(pan_y) > 0.0:
		var yaw_rad: float = deg_to_rad(orbit_deg)
		var cos_y: float = cos(yaw_rad)
		var sin_y: float = sin(yaw_rad)
		var right_xy := Vector2(cos_y, -sin_y)
		var up_xy := Vector2(-sin_y, -cos_y)
		var move_dir: Vector2 = (right_xy * pan_x + up_xy * pan_y).normalized()
		var scale_factor: float = 2.0 / maxf(1.0, pixel_scale)
		center_vs += move_dir * pan_speed_vox * scale_factor * delta
		center_vs.x = clampf(center_vs.x, -512.0, 512.0)
		center_vs.y = clampf(center_vs.y, -512.0, 512.0)
		moved = true

	if moved:
		apply_to_terrain(false)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			_orbit_dragging = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			pixel_scale = clampf(pixel_scale + 1.0, 1.0, 8.0)
			apply_to_terrain(false)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			pixel_scale = clampf(pixel_scale - 1.0, 1.0, 8.0)
			apply_to_terrain(false)
	elif event is InputEventMouseMotion and _orbit_dragging:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
		orbit_deg = fposmod(orbit_deg + mm.relative.x * drag_orbit_deg_per_px, 360.0)
		apply_to_terrain(false)


## Convert viewport screen position into voxel world coordinates via terrain raymarch.
func pick_world_pos(screen_pos: Vector2) -> Vector3:
	if terrain == null or not is_instance_valid(terrain):
		return Vector3.ZERO
	var canvas_pos: Vector2 = screen_pos
	if is_inside_tree():
		var inv_canvas: Transform2D = get_canvas_transform().affine_inverse()
		var world_2d: Vector2 = inv_canvas * screen_pos
		canvas_pos = terrain.get_global_transform().affine_inverse() * world_2d
	if terrain.has_method("canvas_to_world_pos"):
		return terrain.call("canvas_to_world_pos", canvas_pos) as Vector3
	return Vector3.ZERO


func get_camera_summary() -> Dictionary:
	return {
		"center_vs": center_vs,
		"yaw_deg": orbit_deg,
		"pitch_deg": pitch_deg,
		"pixel_scale": pixel_scale,
	}
